use serde_json::json;
use serde_json::Value;

use crate::error::{AppError, AppResult};
use crate::kugou::{
    crypto,
    models::{SearchResultData, SongInfo},
    request::{KgRequest, SignatureType},
    session::KgSession,
    transport,
};

/// `SearchClient.SearchAlbumAsync` / `SearchAuthorAsync` / `SearchSpecialAsync`
/// 底层 `RawSearchApi.SearchAsync(keyword, page, 30, type)` 固定 pageSize = 30。
const TYPED_SEARCH_PAGE_SIZE: i64 = 30;

/// 构造 `RawSearchApi.SearchAsync` 请求：`type == "song"` 走 `/v3/search/song`，
/// 其余（`album` / `author` / `special` / `lyric` ...）一律走 `/v1/search/{type}`。
fn build_search_request(keyword: &str, page: i64, pagesize: i64, search_type: &str) -> KgRequest {
    let version = if search_type == "song" { "v3" } else { "v1" };
    KgRequest::get(format!("/{version}/search/{search_type}"))
        .param("keyword", keyword)
        .param("page", page.to_string())
        .param("pagesize", pagesize.to_string())
        .param("platform", "AndroidFilter")
        .param("iscorrection", "1")
        .router("complexsearch.kugou.com")
        .signature_type(SignatureType::Default)
}

pub async fn search_raw(
    client: &reqwest::Client,
    session: &KgSession,
    keyword: &str,
    page: i64,
    pagesize: i64,
    search_type: &str,
) -> AppResult<Value> {
    let req = build_search_request(keyword, page, pagesize, search_type);
    transport::send(client, session, &req).await
}

/// 搜索专辑（对齐 .NET `SearchClient.SearchAlbumAsync` →
/// `RawSearchApi.SearchAsync(keyword, page, 30, "album")`，返回原始搜索 JSON）。
pub async fn search_album(
    client: &reqwest::Client,
    session: &KgSession,
    keyword: &str,
    page: i64,
) -> AppResult<Value> {
    search_raw(
        client,
        session,
        keyword,
        page,
        TYPED_SEARCH_PAGE_SIZE,
        "album",
    )
    .await
}

/// 搜索歌手（对齐 .NET `SearchClient.SearchAuthorAsync` →
/// `RawSearchApi.SearchAsync(keyword, page, 30, "author")`，返回原始搜索 JSON）。
pub async fn search_author(
    client: &reqwest::Client,
    session: &KgSession,
    keyword: &str,
    page: i64,
) -> AppResult<Value> {
    search_raw(
        client,
        session,
        keyword,
        page,
        TYPED_SEARCH_PAGE_SIZE,
        "author",
    )
    .await
}

/// 搜索歌单（对齐 .NET `SearchClient.SearchSpecialAsync` →
/// `RawSearchApi.SearchAsync(keyword, page, 30, "special")`，返回原始搜索 JSON）。
pub async fn search_special(
    client: &reqwest::Client,
    session: &KgSession,
    keyword: &str,
    page: i64,
) -> AppResult<Value> {
    search_raw(
        client,
        session,
        keyword,
        page,
        TYPED_SEARCH_PAGE_SIZE,
        "special",
    )
    .await
}

/// 类型化单曲搜索（.NET SearchClient.SearchAsync）：返回解析后的 SongInfo 列表。
///
/// 当前 `/search` 虚拟路由保持透传 Raw 搜索 JSON（Dart 端既有契约），未走此函数；
/// 保留该高层封装与 .NET 客户端能力对齐，供后续类型化调用。
#[allow(dead_code)]
pub async fn search_songs(
    client: &reqwest::Client,
    session: &KgSession,
    keyword: &str,
    page: i64,
    pagesize: i64,
) -> AppResult<Vec<SongInfo>> {
    let v = search_raw(client, session, keyword, page, pagesize, "song").await?;
    let data: SearchResultData = serde_json::from_value(v)
        .map_err(|e| AppError::Internal(format!("解析搜索结果失败: {e}")))?;
    Ok(data.songs)
}

pub async fn search_hot(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_search_hot_request();
    transport::send(client, session, &req).await
}

fn build_search_hot_request() -> KgRequest {
    KgRequest::get("/api/v3/search/hot_tab")
        .param("navid", "1")
        .param("plat", "2")
        .router("msearch.kugou.com")
        .signature_type(SignatureType::Default)
}

/// 默认搜索关键词（对齐 .NET `SearchClient.SearchDefaultRawAsync`：
/// 无入参，使用 `session.UserId`；`vip_type` 固定为数字 `65530`）。
pub async fn search_default(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_search_default_request(&session.userid);
    transport::send(client, session, &req).await
}

fn build_search_default_request(userid: &str) -> KgRequest {
    let uid: i64 = userid.trim().parse().unwrap_or(0);
    let body = json!({
        "plat": 0,
        "userid": uid,
        "tags": "{}",
        "vip_type": 65530,
        "m_type": 0,
        "own_ads": {},
        "ability": "3",
        "sources": [],
        "bitmap": 2,
        "mode": "normal"
    });
    KgRequest::get("/searchnofocus/v1/search_no_focus_word")
        .method(reqwest::Method::POST)
        .param("clientver", "12329")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

#[allow(clippy::too_many_arguments)]
pub async fn search_suggest(
    client: &reqwest::Client,
    session: &KgSession,
    keyword: &str,
    album_tip: i64,
    correct_tip: i64,
    mv_tip: i64,
    music_tip: i64,
) -> AppResult<Value> {
    let req = build_search_suggest_request(keyword, album_tip, correct_tip, mv_tip, music_tip);
    transport::send(client, session, &req).await
}

fn build_search_suggest_request(
    keyword: &str,
    album_tip: i64,
    correct_tip: i64,
    mv_tip: i64,
    music_tip: i64,
) -> KgRequest {
    KgRequest::get("/v2/getSearchTip")
        .param("keyword", keyword)
        .param("AlbumTipCount", album_tip.to_string())
        .param("CorrectTipCount", correct_tip.to_string())
        .param("MVTipCount", mv_tip.to_string())
        .param("MusicTipCount", music_tip.to_string())
        .param("radiotip", "1")
        .router("searchtip.kugou.com")
        .signature_type(SignatureType::Default)
}

pub async fn search_mixed(
    client: &reqwest::Client,
    session: &KgSession,
    keyword: &str,
) -> AppResult<Value> {
    let time_ms = chrono::Utc::now().timestamp_millis();
    let req = build_search_mixed_request(keyword, time_ms);
    transport::send(client, session, &req).await
}

/// 综合搜索请求。
///
/// `requestid = md5("bdaa53d04e7475feb9024164a47032f9" + time_ms) + "_0"`，
/// 同一毫秒值写入 `kg-clienttimems` header；仅设 x-router，不设 base_url。
fn build_search_mixed_request(keyword: &str, time_ms: i64) -> KgRequest {
    let requestid = format!(
        "{}_0",
        crypto::md5_str(&format!("bdaa53d04e7475feb9024164a47032f9{time_ms}"))
    );

    KgRequest::get("/v3/search/mixed")
        .param("ab_tag", "0")
        .param("ability", "511")
        .param("albumhide", "0")
        .param("apiver", "22")
        .param("area_code", "1")
        .param("clientver", "20125")
        .param("cursor", "0")
        .param("is_gpay", "0")
        .param("iscorrection", "1")
        .param("keyword", keyword)
        .param("nocollect", "0")
        .param("osversion", "16.5")
        .param("platform", "IOSFilter")
        .param("recver", "2")
        .param("req_ai", "1")
        .param("requestid", requestid)
        .param("search_ability", "3")
        .param("sec_aggre", "1")
        .param("sec_aggre_bitmap", "0")
        .param("style_type", "3")
        .param("tag", "em")
        .router("complexsearch.kugou.com")
        .signature_type(SignatureType::Default)
        .custom_header("kg-clienttimems", time_ms.to_string())
}

pub async fn search_complex(
    client: &reqwest::Client,
    session: &KgSession,
    keyword: &str,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_search_complex_request(keyword, page, pagesize);
    transport::send(client, session, &req).await
}

fn build_search_complex_request(keyword: &str, page: i64, pagesize: i64) -> KgRequest {
    KgRequest::get("/v6/search/complex")
        .base_url("https://complexsearch.kugou.com")
        .param("platform", "AndroidFilter")
        .param("keyword", keyword)
        .param("page", page.to_string())
        .param("pagesize", pagesize.to_string())
        .param("cursor", "0")
        .signature_type(SignatureType::Default)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn assert_common_search_params(req: &KgRequest, keyword: &str, page: &str, pagesize: &str) {
        assert_eq!(req.params.len(), 5);
        assert_eq!(req.params.get("keyword").map(String::as_str), Some(keyword));
        assert_eq!(req.params.get("page").map(String::as_str), Some(page));
        assert_eq!(
            req.params.get("pagesize").map(String::as_str),
            Some(pagesize)
        );
        assert_eq!(
            req.params.get("platform").map(String::as_str),
            Some("AndroidFilter")
        );
        assert_eq!(
            req.params.get("iscorrection").map(String::as_str),
            Some("1")
        );
    }

    #[test]
    fn search_request_uses_v3_only_for_song() {
        let req = build_search_request("周杰伦", 2, 30, "song");
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/v3/search/song");
        assert_eq!(
            req.specific_router.as_deref(),
            Some("complexsearch.kugou.com")
        );
        assert!(req.base_url.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_common_search_params(&req, "周杰伦", "2", "30");
    }

    #[test]
    fn search_request_uses_v1_for_album_author_special_and_other_types() {
        for (ty, expected_path) in [
            ("album", "/v1/search/album"),
            ("author", "/v1/search/author"),
            ("special", "/v1/search/special"),
            ("lyric", "/v1/search/lyric"),
        ] {
            let req = build_search_request("kw", 1, 30, ty);
            assert_eq!(req.method, reqwest::Method::GET);
            assert_eq!(req.path, expected_path, "type={ty}");
            assert_eq!(
                req.specific_router.as_deref(),
                Some("complexsearch.kugou.com")
            );
            assert!(req.base_url.is_none());
            assert_eq!(req.signature_type, SignatureType::Default);
            assert_common_search_params(&req, "kw", "1", "30");
        }
    }

    #[test]
    fn typed_search_helpers_use_page_size_30() {
        assert_eq!(TYPED_SEARCH_PAGE_SIZE, 30);
        for ty in ["album", "author", "special"] {
            let req = build_search_request("kw", 3, TYPED_SEARCH_PAGE_SIZE, ty);
            assert_eq!(req.path, format!("/v1/search/{ty}"));
            assert_common_search_params(&req, "kw", "3", "30");
        }
    }

    #[test]
    fn search_hot_request_matches_dotnet() {
        let req = build_search_hot_request();
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/api/v3/search/hot_tab");
        assert_eq!(req.specific_router.as_deref(), Some("msearch.kugou.com"));
        assert!(req.base_url.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.body.is_none());
        assert_eq!(req.params.len(), 2);
        assert_eq!(req.params.get("navid").map(String::as_str), Some("1"));
        assert_eq!(req.params.get("plat").map(String::as_str), Some("2"));
    }

    #[test]
    fn search_default_request_matches_dotnet() {
        let req = build_search_default_request("9876543210");
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/searchnofocus/v1/search_no_focus_word");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert!(req.custom_headers.is_none());
        assert_eq!(req.params.len(), 1);
        assert_eq!(
            req.params.get("clientver").map(String::as_str),
            Some("12329")
        );

        let body = req
            .body
            .as_ref()
            .expect("search_default 请求应带 JSON body");
        assert_eq!(body["plat"].as_i64(), Some(0));
        assert!(body["userid"].is_i64(), "userid 是数字");
        assert_eq!(body["userid"].as_i64(), Some(9_876_543_210));
        assert_eq!(body["tags"].as_str(), Some("{}"));
        assert!(
            body["vip_type"].is_i64(),
            "vip_type 应为数字 65530，不是字符串"
        );
        assert_eq!(body["vip_type"].as_i64(), Some(65530));
        assert_eq!(body["m_type"].as_i64(), Some(0));
        assert_eq!(body["own_ads"], json!({}));
        assert_eq!(body["ability"].as_str(), Some("3"));
        assert_eq!(body["sources"], json!([]));
        assert_eq!(body["bitmap"].as_i64(), Some(2));
        assert_eq!(body["mode"].as_str(), Some("normal"));
    }

    #[test]
    fn search_default_request_falls_back_userid_to_zero() {
        for raw in ["", "   ", "not-a-number", "12abc", "0"] {
            let body = build_search_default_request(raw).body.expect("body");
            assert!(body["userid"].is_i64(), "raw={raw:?}");
            assert_eq!(body["userid"].as_i64(), Some(0), "raw={raw:?}");
        }
        let body = build_search_default_request(" 42 ").body.expect("body");
        assert_eq!(body["userid"].as_i64(), Some(42));
    }

    #[test]
    fn search_suggest_request_matches_dotnet() {
        let req = build_search_suggest_request("周杰伦", 10, 10, 10, 10);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/v2/getSearchTip");
        assert_eq!(req.specific_router.as_deref(), Some("searchtip.kugou.com"));
        assert!(req.base_url.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.body.is_none());
        assert_eq!(req.params.len(), 6);
        assert_eq!(
            req.params.get("keyword").map(String::as_str),
            Some("周杰伦")
        );
        assert_eq!(
            req.params.get("AlbumTipCount").map(String::as_str),
            Some("10")
        );
        assert_eq!(
            req.params.get("CorrectTipCount").map(String::as_str),
            Some("10")
        );
        assert_eq!(req.params.get("MVTipCount").map(String::as_str), Some("10"));
        assert_eq!(
            req.params.get("MusicTipCount").map(String::as_str),
            Some("10")
        );
        assert_eq!(req.params.get("radiotip").map(String::as_str), Some("1"));

        // 入参原样透传（大小写保持 .NET 参数名）
        let req = build_search_suggest_request("kw", 1, 2, 3, 4);
        assert_eq!(
            req.params.get("AlbumTipCount").map(String::as_str),
            Some("1")
        );
        assert_eq!(
            req.params.get("CorrectTipCount").map(String::as_str),
            Some("2")
        );
        assert_eq!(req.params.get("MVTipCount").map(String::as_str), Some("3"));
        assert_eq!(
            req.params.get("MusicTipCount").map(String::as_str),
            Some("4")
        );
    }

    #[test]
    fn search_mixed_request_matches_dotnet() {
        let time_ms = 1_700_000_000_000i64;
        let req = build_search_mixed_request("周杰伦", time_ms);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/v3/search/mixed");
        assert_eq!(
            req.specific_router.as_deref(),
            Some("complexsearch.kugou.com")
        );
        assert!(req.base_url.is_none(), "SearchMixedAsync 不设 base_url");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.body.is_none());
        assert_eq!(
            req.custom_headers
                .as_ref()
                .and_then(|h| h.get("kg-clienttimems"))
                .map(String::as_str),
            Some("1700000000000")
        );

        let expected: [(&str, &str); 21] = [
            ("ab_tag", "0"),
            ("ability", "511"),
            ("albumhide", "0"),
            ("apiver", "22"),
            ("area_code", "1"),
            ("clientver", "20125"),
            ("cursor", "0"),
            ("is_gpay", "0"),
            ("iscorrection", "1"),
            ("keyword", "周杰伦"),
            ("nocollect", "0"),
            ("osversion", "16.5"),
            ("platform", "IOSFilter"),
            ("recver", "2"),
            ("req_ai", "1"),
            ("requestid", "cfd34476158147efd051777dc245fe05_0"),
            ("search_ability", "3"),
            ("sec_aggre", "1"),
            ("sec_aggre_bitmap", "0"),
            ("style_type", "3"),
            ("tag", "em"),
        ];
        assert_eq!(req.params.len(), expected.len());
        for (k, v) in expected {
            assert_eq!(req.params.get(k).map(String::as_str), Some(v), "param {k}");
        }
        // requestid = md5("bdaa53d04e7475feb9024164a47032f9" + time_ms) + "_0"
        assert_eq!(
            req.params.get("requestid").map(String::as_str),
            Some("cfd34476158147efd051777dc245fe05_0")
        );

        // 换一个毫秒时间戳，requestid 与 header 同步变化
        let req = build_search_mixed_request("k", 1_700_000_000_123);
        assert_eq!(
            req.params.get("requestid").map(String::as_str),
            Some("5b9aab14be12a1ac6814a459e7135a49_0")
        );
        assert_eq!(
            req.custom_headers
                .as_ref()
                .and_then(|h| h.get("kg-clienttimems"))
                .map(String::as_str),
            Some("1700000000123")
        );
    }

    #[test]
    fn search_complex_request_matches_dotnet() {
        let req = build_search_complex_request("周杰伦", 2, 30);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/v6/search/complex");
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://complexsearch.kugou.com")
        );
        assert!(
            req.specific_router.is_none(),
            "SearchComplexAsync 只设 base_url，不设 x-router"
        );
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_eq!(req.params.len(), 5);
        assert_eq!(
            req.params.get("platform").map(String::as_str),
            Some("AndroidFilter")
        );
        assert_eq!(
            req.params.get("keyword").map(String::as_str),
            Some("周杰伦")
        );
        assert_eq!(req.params.get("page").map(String::as_str), Some("2"));
        assert_eq!(req.params.get("pagesize").map(String::as_str), Some("30"));
        assert_eq!(req.params.get("cursor").map(String::as_str), Some("0"));
    }
}
