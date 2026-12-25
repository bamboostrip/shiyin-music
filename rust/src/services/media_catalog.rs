//! 媒体目录 raw 接口 —— 1:1 对应 .NET `Protocol/Raw/RawMediaCatalogApi.cs`。
//!
//! 共 24 个端点：视频详情、长音频（专辑详情/曲目/推荐）、IP 资源/专区、
//! 场景（列表/曲目/合集/模块/推荐/视频）、主题（音乐/歌单/详情/曲目）。
//!
//! 每个端点的请求构造拆成纯函数 `build_*_request`（涉及时间的注入 `now`），
//! 便于离线单测逐项断言 method / path / router / 自定义 header / params /
//! body 字段与类型 / 签名策略；公开异步函数只负责取当前时间并交给 `transport::send`。

use chrono::Utc;
use reqwest::Method;
use serde_json::{json, Value};

use crate::error::AppResult;
use crate::kugou::{
    config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};

/// 与 .NET `ids.Split(',', RemoveEmptyEntries | TrimEntries)` 一致：
/// 按逗号切分、逐项 trim，再丢弃空项。
fn split_ids(ids: &str) -> impl Iterator<Item = &str> {
    ids.split(',').map(str::trim).filter(|s| !s.is_empty())
}

// ===== 请求构造（纯函数）=====

fn build_video_detail_request(session: &KgSession, ids: &str, now: i64) -> KgRequest {
    let mid = crypto::calc_new_mid(&session.dfid);
    let uuid = crypto::md5_str(&format!("{}{}", session.dfid, mid));
    let data: Vec<Value> = split_ids(ids).map(|id| json!({ "video_id": id })).collect();
    let body = json!({
        "appid": config::APP_ID,
        "clientver": config::CLIENT_VER,
        "clienttime": now,
        "mid": mid,
        "uuid": uuid,
        "dfid": session.dfid,
        "token": session.token,
        "key": signer::calc_login_key(now),
        "show_resolution": 1,
        "data": data
    });
    KgRequest::get("/v1/video")
        .method(Method::POST)
        .clear_default_params()
        .router("kmr.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_longaudio_album_detail_request(album_ids: &str) -> KgRequest {
    const FIELDS: &str = "album_name,album_id,category,authors,sizable_cover,intro,author_name,trans_param,album_tag,mix_intro,full_intro,is_publish";
    let data: Vec<Value> = split_ids(album_ids)
        .map(|id| json!({ "album_id": id }))
        .collect();
    let body = json!({
        "data": data,
        "show_album_tag": 1,
        "fields": FIELDS
    });
    KgRequest::get("/openapi/v2/broadcast")
        .method(Method::POST)
        .custom_header("kg-tid", "78")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_longaudio_album_audios_request(album_id: &str, page: i64, pagesize: i64) -> KgRequest {
    let body = json!({
        "album_id": album_id,
        "area_code": 1,
        "tagid": 0,
        "page": page,
        "pagesize": pagesize
    });
    KgRequest::get("/longaudio/v2/album_audios")
        .method(Method::POST)
        .router("openapi.kugou.com")
        .custom_header("kg-tid", "78")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_longaudio_daily_recommend_request(page: i64, pagesize: i64) -> KgRequest {
    KgRequest::get("/longaudio/v1/home_new/daily_recommend")
        .method(Method::POST)
        .param("module_id", "1")
        .param("size", pagesize.to_string())
        .param("page", page.to_string())
        .signature_type(SignatureType::Default)
}

fn build_longaudio_rank_recommend_request() -> KgRequest {
    KgRequest::get("/longaudio/v1/home_new/rank_card_recommend")
        .param("platform", "ios")
        .signature_type(SignatureType::Default)
}

fn build_longaudio_vip_recommend_request() -> KgRequest {
    KgRequest::get("/longaudio/v1/home_new/vip_select_recommend")
        .method(Method::POST)
        .param("position", "2")
        .param("clientver", "12329")
        .json_body(json!({ "album_playlist": [] }))
        .signature_type(SignatureType::Default)
}

fn build_longaudio_week_recommend_request() -> KgRequest {
    KgRequest::get("/longaudio/v1/home_new/week_new_albums_recommend")
        .method(Method::POST)
        .param("clientver", "12329")
        .json_body(json!({ "album_playlist": [] }))
        .signature_type(SignatureType::Default)
}

/// 与 .NET `type is "audios" or "albums" or "videos" or "author_list" ? type : "audios"` 一致。
fn normalize_ip_resource_type(ty: &str) -> &str {
    match ty {
        "audios" | "albums" | "videos" | "author_list" => ty,
        _ => "audios",
    }
}

fn build_ip_resources_request(id: &str, ty: &str, page: i64, pagesize: i64) -> KgRequest {
    let normalized = normalize_ip_resource_type(ty);
    let body = json!({
        "is_publish": 1,
        "ip_id": id,
        "sort": 3,
        "page": page,
        "pagesize": pagesize,
        "query": 1
    });
    KgRequest::get(format!("/openapi/v1/ip/{normalized}"))
        .method(Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_ip_detail_request(ids: &str) -> KgRequest {
    let data: Vec<Value> = split_ids(ids).map(|id| json!({ "ip_id": id })).collect();
    let body = json!({ "data": data, "is_publish": 1 });
    KgRequest::get("/openapi/v1/ip")
        .method(Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_ip_playlist_request(id: &str, page: i64, pagesize: i64) -> KgRequest {
    KgRequest::get("/ocean/v6/pubsongs/list_info_for_ip")
        .method(Method::POST)
        .param("ip", id)
        .param("page", page.to_string())
        .param("pagesize", pagesize.to_string())
        .signature_type(SignatureType::Default)
}

fn build_ip_zone_request() -> KgRequest {
    KgRequest::get("/v1/zone/index")
        .router("yuekucategory.kugou.com")
        .signature_type(SignatureType::Default)
}

fn build_ip_zone_home_request(id: &str) -> KgRequest {
    KgRequest::get("/v1/zone/home")
        .router("yuekucategory.kugou.com")
        .param("id", id)
        .param("share", "0")
        .signature_type(SignatureType::Default)
}

fn build_scene_lists_request() -> KgRequest {
    KgRequest::get("/scene/v1/scene/list").signature_type(SignatureType::Default)
}

fn build_scene_audios_request(
    session: &KgSession,
    scene_id: &str,
    module_id: &str,
    tag: &str,
    page: i64,
    page_size: i64,
) -> KgRequest {
    let body = json!({
        "appid": config::APP_ID,
        "clientver": config::CLIENT_VER,
        "token": session.token,
        "userid": session.userid
    });
    KgRequest::get("/scene/v1/scene/audio_list")
        .method(Method::POST)
        .param("scene_id", scene_id)
        .param("module_id", module_id)
        .param("tag", tag)
        .param("page", page.to_string())
        .param("page_size", page_size.to_string())
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_scene_collections_request(
    session: &KgSession,
    tag_id: &str,
    page: i64,
    page_size: i64,
) -> KgRequest {
    let body = json!({
        "appid": config::APP_ID,
        "clientver": config::CLIENT_VER,
        "token": session.token,
        "userid": session.userid,
        "tag_id": tag_id,
        "page": page,
        "page_size": page_size,
        "exposed_data": []
    });
    KgRequest::get("/scene/v1/distribution/collection_list")
        .method(Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default)
}

/// 与 .NET `sort switch { "hot" => "2", "new" => "3", _ => "1" }` 一致（默认 rec → 1）。
fn scene_sort_type(sort: &str) -> &'static str {
    match sort {
        "hot" => "2",
        "new" => "3",
        _ => "1",
    }
}

fn build_scene_lists_v2_request(
    session: &KgSession,
    scene_id: &str,
    page: i64,
    pagesize: i64,
    sort: &str,
) -> KgRequest {
    KgRequest::get("/scene/v1/scene/list_v2")
        .method(Method::POST)
        .param("scene_id", scene_id)
        .param("page", page.to_string())
        .param("pagesize", pagesize.to_string())
        .param("sort_type", scene_sort_type(sort))
        .param("kugouid", session.userid.as_str())
        .json_body(json!({ "exposure": [] }))
        .signature_type(SignatureType::Default)
}

fn build_scene_module_request(scene_id: &str) -> KgRequest {
    KgRequest::get("/scene/v1/scene/module")
        .method(Method::POST)
        .param("scene_id", scene_id)
        .signature_type(SignatureType::Default)
}

fn build_scene_module_info_request(scene_id: &str, module_id: &str) -> KgRequest {
    KgRequest::get("/scene/v1/scene/module_info")
        .param("scene_id", scene_id)
        .param("module_id", module_id)
        .signature_type(SignatureType::Default)
}

fn build_scene_music_request(scene_id: &str, page: i64, pagesize: i64) -> KgRequest {
    KgRequest::get("/genesisapi/v1/scene_music/rec_music")
        .method(Method::POST)
        .param("scene_id", scene_id)
        .param("page", page.to_string())
        .param("pagesize", pagesize.to_string())
        .json_body(json!({ "exposure": [] }))
        .signature_type(SignatureType::Default)
}

fn build_scene_videos_request(
    session: &KgSession,
    tag_id: &str,
    page: i64,
    page_size: i64,
) -> KgRequest {
    let body = json!({
        "appid": config::APP_ID,
        "clientver": config::CLIENT_VER,
        "token": session.token,
        "userid": session.userid,
        "tag_id": tag_id,
        "page": page,
        "page_size": page_size,
        "exposed_data": []
    });
    KgRequest::get("/scene/v1/distribution/video_list")
        .method(Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_theme_music_request(session: &KgSession, ids: &str, now: i64) -> KgRequest {
    let body = json!({
        "platform": "android",
        "clienttime": now,
        "show_theme_category_ids": ids,
        "userid": session.userid,
        "module_id": 508
    });
    KgRequest::get("/everydayrec.service/v1/mul_theme_category_recommend")
        .method(Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_theme_playlists_request(session: &KgSession, now_ms: i64) -> KgRequest {
    let body = json!({
        "platform": "android",
        "clientver": config::CLIENT_VER,
        "clienttime": now_ms,
        "area_code": 1,
        "module_id": 1,
        "userid": session.userid
    });
    KgRequest::get("/v2/getthemelist")
        .method(Method::POST)
        .router("everydayrec.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_theme_music_detail_request(session: &KgSession, id: &str, now: i64) -> KgRequest {
    let body = json!({
        "platform": "android",
        "clienttime": now,
        "theme_category_id": id,
        "show_theme_category_id": 0,
        "userid": session.userid,
        "module_id": 508
    });
    KgRequest::get("/everydayrec.service/v1/theme_category_recommend")
        .method(Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default)
}

fn build_theme_playlist_track_request(
    session: &KgSession,
    theme_id: &str,
    now_ms: i64,
) -> KgRequest {
    let body = json!({
        "platform": "android",
        "clientver": config::CLIENT_VER,
        "clienttime": now_ms,
        "area_code": 1,
        "module_id": 1,
        "userid": session.userid,
        "theme_id": theme_id
    });
    KgRequest::get("/v2/gettheme_songidlist")
        .method(Method::POST)
        .router("everydayrec.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

// ===== 公开接口（签名保持不变）=====

pub async fn video_detail(
    client: &reqwest::Client,
    session: &KgSession,
    ids: &str,
) -> AppResult<Value> {
    let req = build_video_detail_request(session, ids, Utc::now().timestamp());
    transport::send(client, session, &req).await
}

pub async fn longaudio_album_detail(
    client: &reqwest::Client,
    session: &KgSession,
    album_ids: &str,
) -> AppResult<Value> {
    let req = build_longaudio_album_detail_request(album_ids);
    transport::send(client, session, &req).await
}

pub async fn longaudio_album_audios(
    client: &reqwest::Client,
    session: &KgSession,
    album_id: &str,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_longaudio_album_audios_request(album_id, page, pagesize);
    transport::send(client, session, &req).await
}

pub async fn longaudio_daily_recommend(
    client: &reqwest::Client,
    session: &KgSession,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_longaudio_daily_recommend_request(page, pagesize);
    transport::send(client, session, &req).await
}

pub async fn longaudio_rank_recommend(
    client: &reqwest::Client,
    session: &KgSession,
) -> AppResult<Value> {
    let req = build_longaudio_rank_recommend_request();
    transport::send(client, session, &req).await
}

pub async fn longaudio_vip_recommend(
    client: &reqwest::Client,
    session: &KgSession,
) -> AppResult<Value> {
    let req = build_longaudio_vip_recommend_request();
    transport::send(client, session, &req).await
}

pub async fn longaudio_week_recommend(
    client: &reqwest::Client,
    session: &KgSession,
) -> AppResult<Value> {
    let req = build_longaudio_week_recommend_request();
    transport::send(client, session, &req).await
}

pub async fn ip_resources(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
    ty: &str,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_ip_resources_request(id, ty, page, pagesize);
    transport::send(client, session, &req).await
}

pub async fn ip_detail(
    client: &reqwest::Client,
    session: &KgSession,
    ids: &str,
) -> AppResult<Value> {
    let req = build_ip_detail_request(ids);
    transport::send(client, session, &req).await
}

pub async fn ip_playlist(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_ip_playlist_request(id, page, pagesize);
    transport::send(client, session, &req).await
}

pub async fn ip_zone(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_ip_zone_request();
    transport::send(client, session, &req).await
}

pub async fn ip_zone_home(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
) -> AppResult<Value> {
    let req = build_ip_zone_home_request(id);
    transport::send(client, session, &req).await
}

pub async fn scene_lists(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_scene_lists_request();
    transport::send(client, session, &req).await
}

pub async fn scene_audios(
    client: &reqwest::Client,
    session: &KgSession,
    scene_id: &str,
    module_id: &str,
    tag: &str,
    page: i64,
    page_size: i64,
) -> AppResult<Value> {
    let req = build_scene_audios_request(session, scene_id, module_id, tag, page, page_size);
    transport::send(client, session, &req).await
}

pub async fn scene_collections(
    client: &reqwest::Client,
    session: &KgSession,
    tag_id: &str,
    page: i64,
    page_size: i64,
) -> AppResult<Value> {
    let req = build_scene_collections_request(session, tag_id, page, page_size);
    transport::send(client, session, &req).await
}

pub async fn scene_lists_v2(
    client: &reqwest::Client,
    session: &KgSession,
    scene_id: &str,
    page: i64,
    pagesize: i64,
    sort: &str,
) -> AppResult<Value> {
    let req = build_scene_lists_v2_request(session, scene_id, page, pagesize, sort);
    transport::send(client, session, &req).await
}

pub async fn scene_module(
    client: &reqwest::Client,
    session: &KgSession,
    scene_id: &str,
) -> AppResult<Value> {
    let req = build_scene_module_request(scene_id);
    transport::send(client, session, &req).await
}

pub async fn scene_module_info(
    client: &reqwest::Client,
    session: &KgSession,
    scene_id: &str,
    module_id: &str,
) -> AppResult<Value> {
    let req = build_scene_module_info_request(scene_id, module_id);
    transport::send(client, session, &req).await
}

pub async fn scene_music(
    client: &reqwest::Client,
    session: &KgSession,
    scene_id: &str,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_scene_music_request(scene_id, page, pagesize);
    transport::send(client, session, &req).await
}

pub async fn scene_videos(
    client: &reqwest::Client,
    session: &KgSession,
    tag_id: &str,
    page: i64,
    page_size: i64,
) -> AppResult<Value> {
    let req = build_scene_videos_request(session, tag_id, page, page_size);
    transport::send(client, session, &req).await
}

pub async fn theme_music(
    client: &reqwest::Client,
    session: &KgSession,
    ids: &str,
) -> AppResult<Value> {
    let req = build_theme_music_request(session, ids, Utc::now().timestamp());
    transport::send(client, session, &req).await
}

pub async fn theme_playlists(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_theme_playlists_request(session, Utc::now().timestamp_millis());
    transport::send(client, session, &req).await
}

pub async fn theme_music_detail(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
) -> AppResult<Value> {
    let req = build_theme_music_detail_request(session, id, Utc::now().timestamp());
    transport::send(client, session, &req).await
}

pub async fn theme_playlist_track(
    client: &reqwest::Client,
    session: &KgSession,
    theme_id: &str,
) -> AppResult<Value> {
    let req = build_theme_playlist_track_request(session, theme_id, Utc::now().timestamp_millis());
    transport::send(client, session, &req).await
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_session() -> KgSession {
        KgSession {
            userid: "1234567890".into(),
            token: "tok-test".into(),
            dfid: "d5dfid-test".into(),
            ..Default::default()
        }
    }

    /// 除 video_detail（clear_default_params）与带 kg-tid header 的端点外，
    /// 所有端点都应满足的默认值。
    fn assert_common_defaults(req: &KgRequest) {
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.base_url.is_none());
        assert!(!req.not_signature);
        assert!(!req.clear_default_params);
        assert!(!req.clear_default_headers);
        assert!(req.raw_body.is_none());
        assert!(req.binary_body.is_none());
        assert!(req.specific_dfid.is_none());
        assert!(req.session_overrides.is_none());
        assert_eq!(req.content_type, "application/json");
    }

    fn assert_params(req: &KgRequest, expected: &[(&str, &str)]) {
        assert_eq!(
            req.params.len(),
            expected.len(),
            "params 数量不符: {:?}",
            req.params
        );
        for (k, v) in expected {
            assert_eq!(
                req.params.get(*k).map(String::as_str),
                Some(*v),
                "param `{k}` 不符"
            );
        }
    }

    fn assert_kg_tid_header(req: &KgRequest) {
        let headers = req
            .custom_headers
            .as_ref()
            .expect("应带 kg-tid 自定义 header");
        assert_eq!(headers.len(), 1, "只应带 kg-tid 一个自定义 header");
        assert_eq!(headers.get("kg-tid").map(String::as_str), Some("78"));
    }

    fn body(req: &KgRequest) -> &serde_json::Map<String, Value> {
        req.body
            .as_ref()
            .and_then(Value::as_object)
            .expect("body 应为 JSON 对象")
    }

    #[test]
    fn video_detail_matches_dotnet() {
        let session = test_session();
        let now = 1_700_000_000_i64;
        let req = build_video_detail_request(&session, " 101 , ,101_2, ", now);

        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/v1/video");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.clear_default_params, ".NET ClearDefaultParams = true");
        assert!(!req.not_signature);
        assert_eq!(
            req.specific_router.as_deref(),
            Some("kmr.service.kugou.com")
        );
        assert!(req.base_url.is_none());
        assert!(req.custom_headers.is_none());
        assert!(req.raw_body.is_none());
        assert!(req.binary_body.is_none());
        assert!(req.specific_dfid.is_none());
        assert!(req.session_overrides.is_none());
        assert!(req.params.is_empty(), "身份字段全在 body，query 不应再加参");
        assert_eq!(req.content_type, "application/json");

        let mid = crypto::calc_new_mid(&session.dfid);
        let expected_uuid = crypto::md5_str(&format!("{}{}", session.dfid, mid));
        let expected_key = signer::calc_login_key(now);
        let b = body(&req);
        assert_eq!(b.len(), 10, "body 应恰好 10 个字段");
        assert_eq!(b["appid"].as_str(), Some(config::APP_ID));
        assert_eq!(b["clientver"].as_str(), Some(config::CLIENT_VER));
        assert!(b["clienttime"].is_i64());
        assert_eq!(b["clienttime"].as_i64(), Some(now));
        assert_eq!(b["mid"].as_str(), Some(mid.as_str()));
        assert_eq!(b["uuid"].as_str(), Some(expected_uuid.as_str()));
        assert_eq!(b["dfid"].as_str(), Some(session.dfid.as_str()));
        assert_eq!(b["token"].as_str(), Some(session.token.as_str()));
        assert_eq!(b["key"].as_str(), Some(expected_key.as_str()));
        assert!(b["show_resolution"].is_i64());
        assert_eq!(b["show_resolution"].as_i64(), Some(1));
        assert_eq!(
            b["data"],
            json!([{ "video_id": "101" }, { "video_id": "101_2" }])
        );
        assert!(b["data"][0]["video_id"].is_string());
    }

    #[test]
    fn longaudio_album_detail_matches_dotnet() {
        let req = build_longaudio_album_detail_request(" 9001 ,,9002 ");
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/openapi/v2/broadcast");
        assert!(req.specific_router.is_none());
        assert_params(&req, &[]);
        assert_kg_tid_header(&req);

        let b = body(&req);
        assert_eq!(b.len(), 3);
        assert!(b["show_album_tag"].is_i64());
        assert_eq!(b["show_album_tag"].as_i64(), Some(1));
        assert_eq!(
            b["fields"].as_str(),
            Some("album_name,album_id,category,authors,sizable_cover,intro,author_name,trans_param,album_tag,mix_intro,full_intro,is_publish")
        );
        assert_eq!(
            b["data"],
            json!([{ "album_id": "9001" }, { "album_id": "9002" }])
        );
    }

    #[test]
    fn longaudio_album_audios_matches_dotnet() {
        let req = build_longaudio_album_audios_request("album-1", 7, 30);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/longaudio/v2/album_audios");
        assert_eq!(req.specific_router.as_deref(), Some("openapi.kugou.com"));
        assert_params(&req, &[]);
        assert_kg_tid_header(&req);

        let b = body(&req);
        assert_eq!(b.len(), 5);
        assert_eq!(b["album_id"].as_str(), Some("album-1"));
        assert_eq!(b["area_code"].as_i64(), Some(1));
        assert_eq!(b["tagid"].as_i64(), Some(0));
        assert!(b["page"].is_i64());
        assert_eq!(b["page"].as_i64(), Some(7));
        assert!(b["pagesize"].is_i64());
        assert_eq!(b["pagesize"].as_i64(), Some(30));
    }

    #[test]
    fn longaudio_daily_recommend_matches_dotnet() {
        let req = build_longaudio_daily_recommend_request(2, 30);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/longaudio/v1/home_new/daily_recommend");
        assert!(req.specific_router.is_none());
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[("module_id", "1"), ("size", "30"), ("page", "2")]);
    }

    #[test]
    fn longaudio_rank_recommend_matches_dotnet() {
        let req = build_longaudio_rank_recommend_request();
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::GET, ".NET HttpMethod.Get");
        assert_eq!(req.path, "/longaudio/v1/home_new/rank_card_recommend");
        assert!(req.specific_router.is_none());
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[("platform", "ios")]);
    }

    #[test]
    fn longaudio_vip_recommend_matches_dotnet() {
        let req = build_longaudio_vip_recommend_request();
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/longaudio/v1/home_new/vip_select_recommend");
        assert!(req.specific_router.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[("position", "2"), ("clientver", "12329")]);
        let b = body(&req);
        assert_eq!(b.len(), 1);
        assert_eq!(b["album_playlist"], json!([]));
        assert!(b["album_playlist"].is_array());
    }

    #[test]
    fn longaudio_week_recommend_matches_dotnet() {
        let req = build_longaudio_week_recommend_request();
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/longaudio/v1/home_new/week_new_albums_recommend");
        assert!(req.specific_router.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[("clientver", "12329")]);
        let b = body(&req);
        assert_eq!(b.len(), 1);
        assert_eq!(b["album_playlist"], json!([]));
    }

    #[test]
    fn ip_resources_matches_dotnet_and_normalizes_type() {
        for ty in ["audios", "albums", "videos", "author_list"] {
            let req = build_ip_resources_request("ip-1", ty, 3, 20);
            assert_common_defaults(&req);
            assert_eq!(req.method, Method::POST);
            assert_eq!(req.path, format!("/openapi/v1/ip/{ty}"));
            assert!(req.specific_router.is_none());
            assert!(req.custom_headers.is_none());
            assert_params(&req, &[]);

            let b = body(&req);
            assert_eq!(b.len(), 6);
            assert!(b["is_publish"].is_i64());
            assert_eq!(b["is_publish"].as_i64(), Some(1));
            assert_eq!(b["ip_id"].as_str(), Some("ip-1"));
            assert_eq!(b["sort"].as_i64(), Some(3));
            assert_eq!(b["page"].as_i64(), Some(3));
            assert_eq!(b["pagesize"].as_i64(), Some(20));
            assert_eq!(b["query"].as_i64(), Some(1));
        }
        // 未知/大小写不符的 type 回退 audios（.NET 模式匹配区分大小写）
        for ty in ["", "playlists", "Audios", "AUDIOS", "albums "] {
            let req = build_ip_resources_request("ip-1", ty, 1, 30);
            assert_eq!(req.path, "/openapi/v1/ip/audios", "ty={ty:?}");
        }
    }

    #[test]
    fn ip_detail_matches_dotnet() {
        let req = build_ip_detail_request(" 11 , ,22 ");
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/openapi/v1/ip");
        assert!(req.specific_router.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[]);

        let b = body(&req);
        assert_eq!(b.len(), 2);
        assert_eq!(b["is_publish"].as_i64(), Some(1));
        assert_eq!(b["data"], json!([{ "ip_id": "11" }, { "ip_id": "22" }]));
    }

    #[test]
    fn ip_playlist_matches_dotnet() {
        let req = build_ip_playlist_request("ip-9", 4, 15);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/ocean/v6/pubsongs/list_info_for_ip");
        assert!(req.specific_router.is_none());
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[("ip", "ip-9"), ("page", "4"), ("pagesize", "15")]);
    }

    #[test]
    fn ip_zone_matches_dotnet() {
        let req = build_ip_zone_request();
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/v1/zone/index");
        assert_eq!(
            req.specific_router.as_deref(),
            Some("yuekucategory.kugou.com")
        );
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[]);
    }

    #[test]
    fn ip_zone_home_matches_dotnet() {
        let req = build_ip_zone_home_request("zone-7");
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/v1/zone/home");
        assert_eq!(
            req.specific_router.as_deref(),
            Some("yuekucategory.kugou.com")
        );
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[("id", "zone-7"), ("share", "0")]);
    }

    #[test]
    fn scene_lists_matches_dotnet() {
        let req = build_scene_lists_request();
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/scene/v1/scene/list");
        assert!(req.specific_router.is_none());
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[]);
    }

    #[test]
    fn scene_audios_matches_dotnet() {
        let session = test_session();
        let req = build_scene_audios_request(&session, "scene-1", "mod-2", "tag-3", 5, 40);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/scene/v1/scene/audio_list");
        assert!(req.specific_router.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(
            &req,
            &[
                ("scene_id", "scene-1"),
                ("module_id", "mod-2"),
                ("tag", "tag-3"),
                ("page", "5"),
                ("page_size", "40"),
            ],
        );
        let b = body(&req);
        assert_eq!(b.len(), 4);
        assert_eq!(b["appid"].as_str(), Some(config::APP_ID));
        assert_eq!(b["clientver"].as_str(), Some(config::CLIENT_VER));
        assert_eq!(b["token"].as_str(), Some(session.token.as_str()));
        assert_eq!(b["userid"].as_str(), Some(session.userid.as_str()));
    }

    #[test]
    fn scene_collections_matches_dotnet() {
        let session = test_session();
        let req = build_scene_collections_request(&session, "tag-9", 2, 30);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/scene/v1/distribution/collection_list");
        assert!(req.specific_router.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[]);

        let b = body(&req);
        assert_eq!(b.len(), 8);
        assert_eq!(b["appid"].as_str(), Some(config::APP_ID));
        assert_eq!(b["clientver"].as_str(), Some(config::CLIENT_VER));
        assert_eq!(b["token"].as_str(), Some(session.token.as_str()));
        assert_eq!(b["userid"].as_str(), Some(session.userid.as_str()));
        assert_eq!(b["tag_id"].as_str(), Some("tag-9"));
        assert!(b["page"].is_i64());
        assert_eq!(b["page"].as_i64(), Some(2));
        assert!(b["page_size"].is_i64());
        assert_eq!(b["page_size"].as_i64(), Some(30));
        assert!(b["exposed_data"].is_array());
        assert_eq!(b["exposed_data"], json!([]));
    }

    #[test]
    fn scene_lists_v2_matches_dotnet_and_maps_sort() {
        let session = test_session();
        for (sort, expected_sort_type) in [
            ("rec", "1"),
            ("hot", "2"),
            ("new", "3"),
            ("", "1"),
            ("HOT", "1"),
        ] {
            let req = build_scene_lists_v2_request(&session, "scene-8", 3, 30, sort);
            assert_common_defaults(&req);
            assert_eq!(req.method, Method::POST);
            assert_eq!(req.path, "/scene/v1/scene/list_v2");
            assert!(req.specific_router.is_none());
            assert!(req.custom_headers.is_none());
            assert_params(
                &req,
                &[
                    ("scene_id", "scene-8"),
                    ("page", "3"),
                    ("pagesize", "30"),
                    ("sort_type", expected_sort_type),
                    ("kugouid", session.userid.as_str()),
                ],
            );
            let b = body(&req);
            assert_eq!(b.len(), 1);
            assert_eq!(b["exposure"], json!([]));
        }
    }

    #[test]
    fn scene_module_matches_dotnet() {
        let req = build_scene_module_request("scene-5");
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/scene/v1/scene/module");
        assert!(req.specific_router.is_none());
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[("scene_id", "scene-5")]);
    }

    #[test]
    fn scene_module_info_matches_dotnet() {
        let req = build_scene_module_info_request("scene-5", "module-6");
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/scene/v1/scene/module_info");
        assert!(req.specific_router.is_none());
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[("scene_id", "scene-5"), ("module_id", "module-6")]);
    }

    #[test]
    fn scene_music_matches_dotnet() {
        let req = build_scene_music_request("scene-2", 4, 25);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/genesisapi/v1/scene_music/rec_music");
        assert!(req.specific_router.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(
            &req,
            &[("scene_id", "scene-2"), ("page", "4"), ("pagesize", "25")],
        );
        let b = body(&req);
        assert_eq!(b.len(), 1);
        assert_eq!(b["exposure"], json!([]));
    }

    #[test]
    fn scene_videos_matches_dotnet() {
        let session = test_session();
        let req = build_scene_videos_request(&session, "tag-11", 6, 50);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/scene/v1/distribution/video_list");
        assert!(req.specific_router.is_none());
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[]);

        let b = body(&req);
        assert_eq!(b.len(), 8);
        assert_eq!(b["appid"].as_str(), Some(config::APP_ID));
        assert_eq!(b["clientver"].as_str(), Some(config::CLIENT_VER));
        assert_eq!(b["token"].as_str(), Some(session.token.as_str()));
        assert_eq!(b["userid"].as_str(), Some(session.userid.as_str()));
        assert_eq!(b["tag_id"].as_str(), Some("tag-11"));
        assert!(b["page"].is_i64());
        assert_eq!(b["page"].as_i64(), Some(6));
        assert!(b["page_size"].is_i64());
        assert_eq!(b["page_size"].as_i64(), Some(50));
        assert!(b["exposed_data"].is_array());
        assert_eq!(b["exposed_data"], json!([]));
    }

    #[test]
    fn theme_music_matches_dotnet() {
        let session = test_session();
        let now = 1_700_000_000_i64;
        let req = build_theme_music_request(&session, "1,2,3", now);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(
            req.path,
            "/everydayrec.service/v1/mul_theme_category_recommend"
        );
        assert!(req.specific_router.is_none(), ".NET 未指定 router");
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[]);

        let b = body(&req);
        assert_eq!(b.len(), 5);
        assert_eq!(b["platform"].as_str(), Some("android"));
        assert!(b["clienttime"].is_i64());
        assert_eq!(b["clienttime"].as_i64(), Some(now), "秒级时间戳");
        assert_eq!(b["show_theme_category_ids"].as_str(), Some("1,2,3"));
        assert_eq!(b["userid"].as_str(), Some(session.userid.as_str()));
        assert_eq!(b["module_id"].as_i64(), Some(508));
    }

    #[test]
    fn theme_playlists_matches_dotnet() {
        let session = test_session();
        let now_ms = 1_700_000_000_123_i64;
        let req = build_theme_playlists_request(&session, now_ms);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/v2/getthemelist");
        assert_eq!(
            req.specific_router.as_deref(),
            Some("everydayrec.service.kugou.com")
        );
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[]);

        let b = body(&req);
        assert_eq!(b.len(), 6);
        assert_eq!(b["platform"].as_str(), Some("android"));
        assert_eq!(b["clientver"].as_str(), Some(config::CLIENT_VER));
        assert!(b["clienttime"].is_i64());
        assert_eq!(b["clienttime"].as_i64(), Some(now_ms), "毫秒级时间戳");
        assert_eq!(b["area_code"].as_i64(), Some(1));
        assert_eq!(b["module_id"].as_i64(), Some(1));
        assert_eq!(b["userid"].as_str(), Some(session.userid.as_str()));
    }

    #[test]
    fn theme_music_detail_matches_dotnet() {
        let session = test_session();
        let now = 1_700_000_000_i64;
        let req = build_theme_music_detail_request(&session, "cat-42", now);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/everydayrec.service/v1/theme_category_recommend");
        assert!(req.specific_router.is_none(), ".NET 未指定 router");
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[]);

        let b = body(&req);
        assert_eq!(b.len(), 6);
        assert_eq!(b["platform"].as_str(), Some("android"));
        assert!(b["clienttime"].is_i64());
        assert_eq!(b["clienttime"].as_i64(), Some(now), "秒级时间戳");
        assert_eq!(b["theme_category_id"].as_str(), Some("cat-42"));
        assert_eq!(b["show_theme_category_id"].as_i64(), Some(0));
        assert_eq!(b["userid"].as_str(), Some(session.userid.as_str()));
        assert_eq!(b["module_id"].as_i64(), Some(508));
    }

    #[test]
    fn theme_playlist_track_matches_dotnet() {
        let session = test_session();
        let now_ms = 1_700_000_000_999_i64;
        let req = build_theme_playlist_track_request(&session, "theme-77", now_ms);
        assert_common_defaults(&req);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/v2/gettheme_songidlist");
        assert_eq!(
            req.specific_router.as_deref(),
            Some("everydayrec.service.kugou.com")
        );
        assert!(req.custom_headers.is_none());
        assert_params(&req, &[]);

        let b = body(&req);
        assert_eq!(b.len(), 7);
        assert_eq!(b["platform"].as_str(), Some("android"));
        assert_eq!(b["clientver"].as_str(), Some(config::CLIENT_VER));
        assert!(b["clienttime"].is_i64());
        assert_eq!(b["clienttime"].as_i64(), Some(now_ms), "毫秒级时间戳");
        assert_eq!(b["area_code"].as_i64(), Some(1));
        assert_eq!(b["module_id"].as_i64(), Some(1));
        assert_eq!(b["userid"].as_str(), Some(session.userid.as_str()));
        assert_eq!(b["theme_id"].as_str(), Some("theme-77"));
    }

    #[test]
    fn split_ids_trims_and_drops_empty_entries() {
        let ids: Vec<&str> = split_ids(" a , ,b,, c ").collect();
        assert_eq!(ids, vec!["a", "b", "c"]);
        assert!(split_ids("  ,  ").next().is_none());
    }
}
