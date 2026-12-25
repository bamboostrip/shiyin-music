use base64::Engine;
use serde_json::{json, Value};

use crate::error::AppResult;
use crate::kugou::{
    crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    transport,
};

const LYRIC_HOST: &str = "https://lyrics.kugou.com";

pub async fn search_lyric(
    client: &reqwest::Client,
    session: &KgSession,
    hash: Option<&str>,
    album_audio_id: Option<&str>,
    keyword: Option<&str>,
    man: Option<&str>,
) -> AppResult<Value> {
    let req = KgRequest::get("/v1/search")
        .base_url(LYRIC_HOST)
        .param("album_audio_id", album_audio_id.unwrap_or("0"))
        .param("duration", "0")
        .param("hash", hash.unwrap_or(""))
        .param("keyword", keyword.unwrap_or(""))
        .param("lrctxt", "1")
        .param("man", man.unwrap_or("no"))
        .signature_type(SignatureType::Default);
    let result = transport::send(client, session, &req).await?;

    // /v1/search 对部分直连 IP 返回 200 + 空响应（IP 风控），此时回退到老接口 /search。
    // 老接口需同样携带 lrctxt=1，否则仅包含 LRC/纯文本歌词的曲目会返回空候选。
    if has_candidates(&result) {
        return Ok(result);
    }
    let legacy = legacy_search_request(hash, keyword);
    transport::send(client, session, &legacy).await
}

/// 对齐 .NET RawLyricApi.HasCandidates：仅对象且 `candidates` 为非空数组时视为有候选。
fn has_candidates(v: &Value) -> bool {
    v.as_object()
        .and_then(|obj| obj.get("candidates"))
        .and_then(|c| c.as_array())
        .is_some_and(|arr| !arr.is_empty())
}

/// 对齐 .NET RawLyricApi.BuildLegacySearchRequest：老接口 /search 的固定参数集。
fn legacy_search_request(hash: Option<&str>, keyword: Option<&str>) -> KgRequest {
    KgRequest::get("/search")
        .base_url(LYRIC_HOST)
        .param("ver", "1")
        .param("man", "yes")
        .param("client", "pc")
        .param("duration", "0")
        .param("hash", hash.unwrap_or(""))
        .param("keyword", keyword.unwrap_or(""))
        .param("lrctxt", "1")
        .signature_type(SignatureType::Default)
}

pub async fn get_lyric(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
    accesskey: &str,
    fmt: &str,
    decode: bool,
) -> AppResult<Value> {
    let req = KgRequest::get("/download")
        .base_url(LYRIC_HOST)
        .param("ver", "1")
        .param("client", "android")
        .param("id", id)
        .param("accesskey", accesskey)
        .param("fmt", fmt)
        .param("charset", "utf8")
        .signature_type(SignatureType::Default);
    let raw = transport::send(client, session, &req).await?;

    let raw_content = raw
        .get("content")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let (decoded_content, decoded_trans) = if decode {
        let content_type = raw.get("contenttype").and_then(|v| v.as_i64()).unwrap_or(0);
        let decoded_content = raw_content.as_deref().and_then(|b64| {
            if b64.is_empty() {
                None
            } else if fmt == "lrc" || content_type != 0 {
                base64_decode_utf8(b64).ok()
            } else {
                Some(crypto::decode_lyrics(b64))
            }
        });
        let decoded_trans = raw
            .get("trans")
            .and_then(|v| v.as_str())
            .and_then(|s| base64_decode_utf8(s).ok());
        (decoded_content, decoded_trans)
    } else {
        (None, None)
    };

    Ok(json!({
        "raw_content": raw_content,
        "rawContent": raw_content,
        "decoded_content": decoded_content,
        "decodedContent": decoded_content,
        "decoded_translation": decoded_trans,
        "decodedTranslation": decoded_trans,
        "raw": raw,
        "rawJson": raw,
    }))
}

fn base64_decode_utf8(s: &str) -> Result<String, ()> {
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(s)
        .map_err(|_| ())?;
    String::from_utf8(bytes).map_err(|_| ())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn has_candidates_checks_object_non_empty_array() {
        assert!(has_candidates(&json!({ "candidates": [{ "id": "1" }] })));
        assert!(!has_candidates(&json!({ "candidates": [] })));
        assert!(!has_candidates(&json!({ "candidates": {} })));
        assert!(!has_candidates(&json!({ "candidates": null })));
        assert!(!has_candidates(&json!({ "candidates": "x" })));
        assert!(!has_candidates(&json!({})));
        assert!(!has_candidates(&json!([{ "candidates": [1] }])));
        assert!(!has_candidates(&json!("candidates")));
        assert!(!has_candidates(&Value::Null));
    }

    #[test]
    fn legacy_search_request_matches_dotnet_params() {
        let req = legacy_search_request(Some("HASH123"), Some("周杰伦"));
        assert_eq!(LYRIC_HOST, "https://lyrics.kugou.com");
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/search");
        assert_eq!(req.base_url.as_deref(), Some(LYRIC_HOST));
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert_eq!(req.params.len(), 7);
        assert_eq!(req.params.get("ver").map(String::as_str), Some("1"));
        assert_eq!(req.params.get("man").map(String::as_str), Some("yes"));
        assert_eq!(req.params.get("client").map(String::as_str), Some("pc"));
        assert_eq!(req.params.get("duration").map(String::as_str), Some("0"));
        assert_eq!(req.params.get("hash").map(String::as_str), Some("HASH123"));
        assert_eq!(
            req.params.get("keyword").map(String::as_str),
            Some("周杰伦")
        );
        assert_eq!(req.params.get("lrctxt").map(String::as_str), Some("1"));

        // 缺省 hash/keyword 走空串（对齐 .NET ?? ""）
        let req = legacy_search_request(None, None);
        assert_eq!(req.params.get("hash").map(String::as_str), Some(""));
        assert_eq!(req.params.get("keyword").map(String::as_str), Some(""));
        assert_eq!(req.params.get("man").map(String::as_str), Some("yes"));
        assert_eq!(req.params.get("lrctxt").map(String::as_str), Some("1"));
    }
}
