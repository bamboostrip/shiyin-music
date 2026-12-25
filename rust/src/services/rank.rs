use serde_json::{json, Value};

use crate::error::AppResult;
use crate::kugou::request::{KgRequest, SignatureType};
use crate::kugou::session::KgSession;
use crate::kugou::transport;

pub async fn rank_list(
    client: &reqwest::Client,
    session: &KgSession,
    withsong: i64,
) -> AppResult<Value> {
    let req = build_rank_list_request(withsong);
    transport::send(client, session, &req).await
}

pub async fn rank_info(
    client: &reqwest::Client,
    session: &KgSession,
    rankid: i64,
    rank_cid: i64,
    album_img: i64,
    zone: &str,
) -> AppResult<Value> {
    let req = build_rank_info_request(rankid, rank_cid, album_img, zone);
    transport::send(client, session, &req).await
}

pub async fn rank_audio(
    client: &reqwest::Client,
    session: &KgSession,
    rankid: i64,
    rank_cid: i64,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_rank_audio_request(rankid, rank_cid, page, pagesize);
    transport::send(client, session, &req).await
}

pub async fn rank_top(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_rank_top_request();
    transport::send(client, session, &req).await
}

/// 排行榜往期列表（对齐 .NET `RawRankApi.GetRankVolAsync`）。
///
/// GET `/ocean/v6/rank/vol`；`rank_cid` 为 `None` 时按 `0` 发送，
/// 其余固定参数 `ranktype=0` / `type=0` / `plat=2`。
pub async fn rank_vol(
    client: &reqwest::Client,
    session: &KgSession,
    rank_id: i64,
    rank_cid: Option<i64>,
) -> AppResult<Value> {
    let req = build_rank_vol_request(rank_id, rank_cid);
    transport::send(client, session, &req).await
}

fn build_rank_list_request(withsong: i64) -> KgRequest {
    KgRequest::get("/ocean/v6/rank/list")
        .param("plat", "2")
        .param("withsong", withsong.to_string())
        .param("parentid", "0")
        .signature_type(SignatureType::Default)
}

fn build_rank_info_request(rankid: i64, rank_cid: i64, album_img: i64, zone: &str) -> KgRequest {
    KgRequest::get("/ocean/v6/rank/info")
        .param("rank_cid", rank_cid.to_string())
        .param("rankid", rankid.to_string())
        .param("with_album_img", album_img.to_string())
        .param("zone", zone)
        .signature_type(SignatureType::Default)
}

fn build_rank_audio_request(rankid: i64, rank_cid: i64, page: i64, pagesize: i64) -> KgRequest {
    let body = json!({
        "show_portrait_mv": 1,
        "show_type_total": 1,
        "filter_original_remarks": 1,
        "area_code": 1,
        "pagesize": pagesize,
        "rank_cid": rank_cid,
        "type": 1,
        "page": page,
        "rank_id": rankid
    });
    KgRequest::get("/openapi/kmr/v2/rank/audio")
        .method(reqwest::Method::POST)
        .json_body(body)
        .custom_header("kg-tid", "369")
        .signature_type(SignatureType::Default)
}

fn build_rank_top_request() -> KgRequest {
    KgRequest::get("/mobileservice/api/v5/rank/rec_rank_list")
        .signature_type(SignatureType::Default)
}

fn build_rank_vol_request(rank_id: i64, rank_cid: Option<i64>) -> KgRequest {
    KgRequest::get("/ocean/v6/rank/vol")
        .param("rank_cid", rank_cid.unwrap_or(0).to_string())
        .param("rank_id", rank_id.to_string())
        .param("ranktype", "0")
        .param("type", "0")
        .param("plat", "2")
        .signature_type(SignatureType::Default)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rank_list_request_matches_dotnet() {
        let req = build_rank_list_request(1);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/ocean/v6/rank/list");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_eq!(req.params.len(), 3);
        assert_eq!(req.params.get("plat").map(String::as_str), Some("2"));
        assert_eq!(req.params.get("withsong").map(String::as_str), Some("1"));
        assert_eq!(req.params.get("parentid").map(String::as_str), Some("0"));

        // withsong 显式传值原样透传（0 不会被替换成 1）
        let req = build_rank_list_request(0);
        assert_eq!(req.params.get("withsong").map(String::as_str), Some("0"));
    }

    #[test]
    fn rank_info_request_matches_dotnet() {
        let req = build_rank_info_request(8888, 42, 1, "");
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/ocean/v6/rank/info");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert!(req.body.is_none());
        assert_eq!(req.params.len(), 4);
        assert_eq!(req.params.get("rank_cid").map(String::as_str), Some("42"));
        assert_eq!(req.params.get("rankid").map(String::as_str), Some("8888"));
        assert_eq!(
            req.params.get("with_album_img").map(String::as_str),
            Some("1")
        );
        assert_eq!(req.params.get("zone").map(String::as_str), Some(""));

        let req = build_rank_info_request(1, 0, 0, "zoneA");
        assert_eq!(req.params.get("rank_cid").map(String::as_str), Some("0"));
        assert_eq!(
            req.params.get("with_album_img").map(String::as_str),
            Some("0")
        );
        assert_eq!(req.params.get("zone").map(String::as_str), Some("zoneA"));
    }

    #[test]
    fn rank_audio_request_matches_dotnet() {
        let req = build_rank_audio_request(8888, 7, 2, 30);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/openapi/kmr/v2/rank/audio");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert!(req.params.is_empty(), "rank/audio 的参数都在 body 里");
        assert_eq!(
            req.custom_headers
                .as_ref()
                .and_then(|h| h.get("kg-tid"))
                .map(String::as_str),
            Some("369")
        );
        assert_eq!(
            req.body.as_ref(),
            Some(&json!({
                "show_portrait_mv": 1,
                "show_type_total": 1,
                "filter_original_remarks": 1,
                "area_code": 1,
                "pagesize": 30,
                "rank_cid": 7,
                "type": 1,
                "page": 2,
                "rank_id": 8888
            }))
        );
        let body = req.body.as_ref().unwrap();
        assert!(body["type"].is_i64());
        assert_eq!(body["type"].as_i64(), Some(1), "type 是数字 1");
    }

    #[test]
    fn rank_top_request_matches_dotnet() {
        let req = build_rank_top_request();
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/mobileservice/api/v5/rank/rec_rank_list");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.params.is_empty());
        assert!(req.body.is_none());
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert!(req.custom_headers.is_none());
    }

    #[test]
    fn rank_vol_request_matches_dotnet() {
        let req = build_rank_vol_request(8888, None);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/ocean/v6/rank/vol");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_eq!(req.params.len(), 5);
        assert_eq!(req.params.get("rank_cid").map(String::as_str), Some("0"));
        assert_eq!(req.params.get("rank_id").map(String::as_str), Some("8888"));
        assert_eq!(req.params.get("ranktype").map(String::as_str), Some("0"));
        assert_eq!(req.params.get("type").map(String::as_str), Some("0"));
        assert_eq!(req.params.get("plat").map(String::as_str), Some("2"));

        let req = build_rank_vol_request(123, Some(45));
        assert_eq!(req.params.get("rank_cid").map(String::as_str), Some("45"));
        assert_eq!(req.params.get("rank_id").map(String::as_str), Some("123"));

        let req = build_rank_vol_request(123, Some(0));
        assert_eq!(req.params.get("rank_cid").map(String::as_str), Some("0"));
    }
}
