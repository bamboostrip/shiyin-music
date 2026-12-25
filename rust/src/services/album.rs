use serde_json::{json, Value};

use crate::error::AppResult;
use crate::kugou::{
    config,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};

pub async fn album_shop(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_album_shop_request();
    transport::send(client, session, &req).await
}

/// 专辑信息（支持逗号分隔的多个专辑 ID，`fields` 为空串表示默认字段）。
///
/// 对应 .NET `RawAlbumApi.GetAlbumAsync`：`mid` 与 `dfid` 都是字面量 `"-"`
/// （不是 `CalcNewMid`），`key = CalcLoginKey(clienttime 毫秒)`。
pub async fn album_info(
    client: &reqwest::Client,
    session: &KgSession,
    album_ids: &str,
    fields: Option<&str>,
) -> AppResult<Value> {
    let client_time_ms = chrono::Utc::now().timestamp_millis();
    let req = build_album_info_request(album_ids, fields, client_time_ms);
    transport::send(client, session, &req).await
}

/// 专辑详情（歌曲信息页：专辑名 / 发行时间 / 简介 / 语种）。
pub async fn album_detail(
    client: &reqwest::Client,
    session: &KgSession,
    album_id: &str,
) -> AppResult<Value> {
    let req = build_album_detail_request(album_id);
    transport::send(client, session, &req).await
}

pub async fn album_songs(
    client: &reqwest::Client,
    session: &KgSession,
    album_id: &str,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_album_songs_request(album_id, page, pagesize);
    transport::send(client, session, &req).await
}

fn build_album_shop_request() -> KgRequest {
    KgRequest::get("/zhuanjidata/v3/album_shop_v2/get_classify_data")
        .signature_type(SignatureType::Default)
}

fn build_album_info_request(
    album_ids: &str,
    fields: Option<&str>,
    client_time_ms: i64,
) -> KgRequest {
    let data: Vec<Value> = album_ids
        .split(',')
        .filter(|s| !s.trim().is_empty())
        .map(|id| json!({ "album_id": id.trim(), "album_name": "", "author_name": "" }))
        .collect();

    let body = json!({
        "appid": config::APP_ID,
        "clienttime": client_time_ms,
        "clientver": config::CLIENT_VER,
        "data": data,
        "dfid": "-",
        "fields": fields.unwrap_or(""),
        "key": signer::calc_login_key(client_time_ms),
        "mid": "-"
    });

    KgRequest::get("/v1/album")
        .method(reqwest::Method::POST)
        .base_url("http://kmr.service.kugou.com")
        .router("kmr.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_album_detail_request(album_id: &str) -> KgRequest {
    let body = json!({
        "data": [{ "album_id": album_id }],
        "is_buy": 0,
        "fields": "album_id,album_name,publish_date,sizable_cover,intro,language,is_publish,heat,type,quality,authors,exclusive,author_name,trans_param"
    });
    KgRequest::get("/kmr/v2/albums")
        .method(reqwest::Method::POST)
        .router("openapi.kugou.com")
        .json_body(body)
        .custom_header("kg-tid", "255")
        .signature_type(SignatureType::Default)
}

fn build_album_songs_request(album_id: &str, page: i64, pagesize: i64) -> KgRequest {
    let body = json!({
        "album_id": album_id,
        "is_buy": 0,
        "page": page,
        "pagesize": pagesize
    });
    KgRequest::get("/v1/album_audio/lite")
        .method(reqwest::Method::POST)
        .router("openapi.kugou.com")
        .json_body(body)
        .custom_header("kg-tid", "255")
        .signature_type(SignatureType::Default)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::kugou::crypto;

    #[test]
    fn album_shop_request_matches_dotnet() {
        let req = build_album_shop_request();
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/zhuanjidata/v3/album_shop_v2/get_classify_data");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.params.is_empty());
        assert!(req.body.is_none());
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert!(!req.clear_default_params);
        assert!(req.custom_headers.is_none());
    }

    #[test]
    fn album_info_request_uses_literal_dash_mid_and_login_key_ms() {
        let req = build_album_info_request(" 123, 456 ,, 789 ", None, 1_700_000_000_000);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v1/album");
        assert_eq!(
            req.base_url.as_deref(),
            Some("http://kmr.service.kugou.com")
        );
        assert_eq!(
            req.specific_router.as_deref(),
            Some("kmr.service.kugou.com")
        );
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.custom_headers.is_none());
        assert!(req.params.is_empty(), "album_info 的参数全部在 body 里");

        let body = req.body.as_ref().expect("album_info 请求应带 JSON body");
        assert_eq!(body["appid"].as_str(), Some("3116"));
        assert!(body["clienttime"].is_i64());
        assert_eq!(body["clienttime"].as_i64(), Some(1_700_000_000_000));
        assert_eq!(body["clientver"].as_str(), Some("11440"));
        assert_eq!(body["dfid"].as_str(), Some("-"));
        assert_eq!(body["fields"].as_str(), Some(""), "未传 fields 时为空串");
        // 关键：.NET GetAlbumAsync 的 mid 是字面量 "-"，不是 CalcNewMid("-")
        assert_eq!(body["mid"].as_str(), Some("-"));
        assert_ne!(
            body["mid"].as_str(),
            Some(crypto::calc_new_mid("-").as_str())
        );
        // key = CalcLoginKey(clienttime 毫秒)
        assert_eq!(
            body["key"].as_str(),
            Some("d0ea4884a9807886a7c7e582cda713fa"),
            "key 应为 md5(AppId+LiteSalt+ClientVer+clienttime_ms)"
        );
        assert_eq!(
            body["key"].as_str(),
            Some(signer::calc_login_key(1_700_000_000_000).as_str())
        );

        let data = body["data"].as_array().expect("data 应为数组");
        assert_eq!(data.len(), 3, "逗号分隔并去空/去空白后应为 3 项");
        assert_eq!(
            data[0],
            json!({ "album_id": "123", "album_name": "", "author_name": "" })
        );
        assert_eq!(
            data[1],
            json!({ "album_id": "456", "album_name": "", "author_name": "" })
        );
        assert_eq!(
            data[2],
            json!({ "album_id": "789", "album_name": "", "author_name": "" })
        );
        for item in data {
            assert!(item["album_name"].is_string());
            assert_eq!(
                item["album_id"].as_str().map(|s| s.trim().is_empty()),
                Some(false)
            );
        }
    }

    #[test]
    fn album_info_request_passes_fields_through() {
        let req = build_album_info_request("42", Some("album_name,author_name"), 1);
        let body = req.body.as_ref().expect("body");
        assert_eq!(body["fields"].as_str(), Some("album_name,author_name"));
        assert_eq!(
            body["data"].as_array().map(Vec::len),
            Some(1),
            "单个 id 也走 data 数组"
        );
        // key 与传入的 clienttime 毫秒严格对应
        assert_eq!(
            body["key"].as_str(),
            Some(signer::calc_login_key(1).as_str())
        );
    }

    #[test]
    fn album_detail_request_matches_dotnet() {
        let req = build_album_detail_request("123456");
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/kmr/v2/albums");
        assert!(req.base_url.is_none());
        assert_eq!(req.specific_router.as_deref(), Some("openapi.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(
            req.custom_headers
                .as_ref()
                .and_then(|h| h.get("kg-tid"))
                .map(String::as_str),
            Some("255")
        );
        assert!(req.params.is_empty());

        let body = req.body.as_ref().expect("album_detail 请求应带 JSON body");
        assert_eq!(
            body["fields"].as_str(),
            Some("album_id,album_name,publish_date,sizable_cover,intro,language,is_publish,heat,type,quality,authors,exclusive,author_name,trans_param")
        );
        assert_eq!(body["is_buy"].as_i64(), Some(0));
        assert_eq!(
            body["data"],
            json!([{ "album_id": "123456" }]),
            "data 为单个 {{album_id}} 对象数组"
        );
    }

    #[test]
    fn album_songs_request_matches_dotnet() {
        let req = build_album_songs_request("123456", 2, 30);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v1/album_audio/lite");
        assert!(req.base_url.is_none());
        assert_eq!(req.specific_router.as_deref(), Some("openapi.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(
            req.custom_headers
                .as_ref()
                .and_then(|h| h.get("kg-tid"))
                .map(String::as_str),
            Some("255")
        );
        assert!(req.params.is_empty());
        assert_eq!(
            req.body.as_ref(),
            Some(&json!({
                "album_id": "123456",
                "is_buy": 0,
                "page": 2,
                "pagesize": 30
            }))
        );
    }
}
