use serde_json::{json, Value};

use crate::error::AppResult;
use crate::kugou::{
    config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};

const FAKE_M_PERSONAL: &str = "ca981cfc583a4c37f28d2d49000013c16a0a";
const FAKE_M_CARD: &str = "60f7ebf1f812edbac3c63a7310001701760f";

/// 对齐 .NET `string.IsNullOrWhiteSpace(mid) ? "-" : mid`。
fn resolve_mid(mid: &str) -> &str {
    if mid.trim().is_empty() {
        "-"
    } else {
        mid
    }
}

pub async fn recommend_playlists(
    client: &reqwest::Client,
    session: &KgSession,
    category_id: i64,
    page: i64,
) -> AppResult<Value> {
    let client_time = chrono::Utc::now().timestamp();
    let body = json!({
        "appid": config::APP_ID,
        "mid": crypto::md5_str(if session.dfid.is_empty() { "-" } else { &session.dfid }),
        "clientver": config::CLIENT_VER,
        "platform": "android", "clienttime": client_time,
        "userid": session.userid, "module_id": 1, "page": page, "pagesize": 30,
        "key": signer::calc_login_key(client_time),
        "special_recommend": {
            "withtag": 1, "withsong": 0, "sort": 1, "ugc": 1, "is_selected": 0,
            "withrecommend": 1, "area_code": 1, "categoryid": category_id
        },
        "req_multi": 1, "retrun_min": 5, "return_special_falg": 1
    });
    let req = KgRequest::get("/v2/special_recommend")
        .method(reqwest::Method::POST)
        .router("specialrec.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

pub async fn new_songs(
    client: &reqwest::Client,
    session: &KgSession,
    rank_id: i64,
    page: i64,
) -> AppResult<Value> {
    let body = json!({
        "rank_id": rank_id, "userid": session.userid, "page": page, "pagesize": 30, "tags": []
    });
    let req = KgRequest::get("/musicadservice/container/v1/newsong_publish")
        .method(reqwest::Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

pub async fn recommend_songs(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let body = json!({ "platform": "android", "userid": session.userid });
    let req = KgRequest::get("/everyday_song_recommend")
        .method(reqwest::Method::POST)
        .router("everydayrec.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

pub async fn recommend_style(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let body = json!({ "platform": "android" });
    let req = KgRequest::get("/everydayrec.service/everyday_style_recommend")
        .method(reqwest::Method::POST)
        .param("tagids", "")
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

fn build_ai_recommend_request(
    session: &KgSession,
    album_audio_ids: &str,
    client_time_ms: i64,
) -> KgRequest {
    let rec_source: Vec<Value> = album_audio_ids
        .split(',')
        .filter(|s| !s.trim().is_empty())
        .filter_map(|id| id.trim().parse::<i64>().ok().map(|i| json!({ "ID": i })))
        .collect();
    let body = json!({
        "platform": "ios", "clientver": config::CLIENT_VER, "clienttime": client_time_ms,
        "userid": session.userid, "client_playlist": [], "source_type": 2, "playlist_ver": 2,
        "area_code": 1, "appid": config::APP_ID,
        "key": signer::calc_login_key(client_time_ms),
        "mid": resolve_mid(&session.mid),
        "recommend_source": rec_source
    });
    KgRequest::get("/recommend")
        .method(reqwest::Method::POST)
        .router("songlistairec.kugou.com")
        .clear_default_params()
        .json_body(body)
        .signature_type(SignatureType::Default)
}

pub async fn ai_recommend(
    client: &reqwest::Client,
    session: &KgSession,
    album_audio_ids: &str,
) -> AppResult<Value> {
    let req = build_ai_recommend_request(
        session,
        album_audio_ids,
        chrono::Utc::now().timestamp_millis(),
    );
    transport::send(client, session, &req).await
}

pub async fn yueku(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = KgRequest::get("/v1/yueku/recommend_v2")
        .router("service.mobile.kugou.com")
        .param("operator", "7")
        .param("plat", "0")
        .param("type", "11")
        .param("area_code", "1")
        .param("req_multi", "1")
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

pub async fn yueku_banner(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let body = json!({
        "plat": 0, "channel": 201, "operator": 7, "networktype": 2,
        "userid": session.userid, "vip_type": 0, "m_type": 0, "tags": [],
        "apiver": 5, "ability": 2, "mode": "normal"
    });
    let req = KgRequest::get("/ads.gateway/v3/listen_banner")
        .method(reqwest::Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

pub async fn yueku_fm(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = KgRequest::get("/v1/time_fm_info")
        .router("fm.service.kugou.com")
        .param("operator", "7")
        .param("plat", "0")
        .param("type", "11")
        .param("area_code", "1")
        .param("req_multi", "1")
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

pub async fn top_album(
    client: &reqwest::Client,
    session: &KgSession,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let body = json!({
        "apiver": 20, "token": session.token, "page": page, "pagesize": pagesize, "withpriv": 1
    });
    let req = KgRequest::get("/musicadservice/v1/mobile_newalbum_sp")
        .method(reqwest::Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

fn build_top_card_request(session: &KgSession, card_id: i64, client_time_ms: i64) -> KgRequest {
    let body = json!({
        "appid": config::APP_ID, "clientver": config::CLIENT_VER, "platform": "android",
        "clienttime": client_time_ms, "userid": session.userid,
        "key": signer::calc_login_key(client_time_ms), "fakem": FAKE_M_CARD,
        "area_code": 1, "mid": resolve_mid(&session.mid),
        "uuid": "-", "client_playlist": [], "u_info": "a0c35cd40af564444b5584c2754dedec"
    });
    KgRequest::get("/singlecardrec.service/v1/single_card_recommend")
        .method(reqwest::Method::POST)
        .param("card_id", card_id.to_string())
        .param("fakem", FAKE_M_CARD)
        .param("area_code", "1")
        .param("platform", "ios")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

pub async fn top_card(
    client: &reqwest::Client,
    session: &KgSession,
    card_id: i64,
) -> AppResult<Value> {
    let req = build_top_card_request(session, card_id, chrono::Utc::now().timestamp_millis());
    transport::send(client, session, &req).await
}

fn build_top_card_youth_request(card_id: i64, page_size: i64, tag_id: Option<&str>) -> KgRequest {
    let body = json!({
        "tagid": tag_id.unwrap_or(""),
        "u_info": "",
        "source_mixsong": ""
    });
    KgRequest::get("/youth/v1/song/single_card_recommend")
        .method(reqwest::Method::POST)
        .param("card_id", card_id.to_string())
        .param("area_code", "1")
        .param("platform", "ops")
        .param("module_id", "1")
        .param("ver", "v2")
        .param("pagesize", page_size.to_string())
        .json_body(body)
        .signature_type(SignatureType::Default)
}

/// 对齐 .NET `RawDiscoveryApi.GetTopCardYouthAsync`。
pub async fn top_card_youth(
    client: &reqwest::Client,
    session: &KgSession,
    card_id: i64,
    page_size: i64,
    tag_id: Option<&str>,
) -> AppResult<Value> {
    let req = build_top_card_youth_request(card_id, page_size, tag_id);
    transport::send(client, session, &req).await
}

fn build_top_ip_request() -> KgRequest {
    KgRequest::get("/v1/daily_recommend")
        .method(reqwest::Method::POST)
        .base_url("http://musicadservice.kugou.com")
        .param("clientver", "12349")
        .param("area_code", "1")
        .json_body(json!({ "tags": {} }))
        .signature_type(SignatureType::Default)
}

/// 对齐 .NET `RawDiscoveryApi.AddIpIdFromInnerUrl`：
/// 仅当 `status == 1` 时遍历 `list`，把每条 `extra.inner_url` 里**最后一个** `ip_id`
/// 之后（按 .NET `innerUrl[(index + 6)..]` 跳过 "ip_id" 及紧随其后的 1 个分隔字符）
/// 能解析为整数的值写回 `extra.ip_id`。
///
/// Rust `transport::send` 成功时已把 `data` 提升到顶层，因此这里处理提升后的
/// 顶层 `list`；同时兼容未提升的 `data.list` 形状。失败信封原样返回。
fn inject_ip_ids_from_inner_url(mut value: Value) -> Value {
    if value.get("status").and_then(Value::as_i64) != Some(1) {
        return value;
    }
    let list = if value.get("list").is_some_and(Value::is_array) {
        value.get_mut("list").and_then(Value::as_array_mut)
    } else {
        value
            .get_mut("data")
            .and_then(|data| data.get_mut("list"))
            .and_then(Value::as_array_mut)
    };
    let Some(list) = list else {
        return value;
    };
    for item in list.iter_mut() {
        let Some(obj) = item.as_object_mut() else {
            continue;
        };
        let Some(extra) = obj.get_mut("extra").and_then(Value::as_object_mut) else {
            continue;
        };
        let Some(inner_url) = extra.get("inner_url").and_then(Value::as_str) else {
            continue;
        };
        if inner_url.trim().is_empty() {
            continue;
        }
        let Some(index) = inner_url.rfind("ip_id") else {
            continue;
        };
        let Some(ip_id_text) = inner_url.get(index + 6..) else {
            continue;
        };
        let Ok(ip_id) = ip_id_text.trim().parse::<i32>() else {
            continue;
        };
        extra.insert("ip_id".to_string(), json!(ip_id));
    }
    value
}

pub async fn top_ip(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_top_ip_request();
    let response = transport::send(client, session, &req).await?;
    Ok(inject_ip_ids_from_inner_url(response))
}

pub async fn pc_diantai(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let body = json!({ "isvip": 0, "userid": session.userid, "vipType": 0 });
    let req = KgRequest::get("/v3/pc_diantai")
        .method(reqwest::Method::POST)
        .base_url("https://adservice.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

fn build_brush_request(
    session: &KgSession,
    song_pool_id: i64,
    mode: &str,
    client_time_ms: i64,
) -> KgRequest {
    let pr = json!({
        "userid": session.userid, "appid": config::APP_ID, "playlist_ver": 2,
        "clienttime": client_time_ms,
        "mid": resolve_mid(&session.mid),
        "new_sync_point": client_time_ms, "module_id": 1, "action": "login",
        "vip_type": session.vip_type.parse::<i64>().unwrap_or(0), "vip_flags": 3,
        "recommend_source_locked": 0, "song_pool_id": song_pool_id, "callerid": 0,
        "m_type": 1, "kguid": session.userid, "platform": "ios", "area_code": 1,
        "fakem": FAKE_M_PERSONAL, "clientver": 11850, "mode": mode, "active_swtich": "on",
        "key": signer::calc_login_key(client_time_ms)
    });
    let body = json!({
        "behaviors": [],
        "abtest": { "abtest": { "shuashua": { "commentcard": 2 } } },
        "personal_recommend_params": pr
    });
    KgRequest::get("/genesisapi/v1/newepoch_song_rec/feed")
        .method(reqwest::Method::POST)
        .param("sort_type", "1")
        .param("platform", "ios")
        .param("page", "1")
        .param("content_ver", "4")
        .param("clientver", "11850")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

pub async fn brush(
    client: &reqwest::Client,
    session: &KgSession,
    song_pool_id: i64,
    mode: &str,
) -> AppResult<Value> {
    let req = build_brush_request(
        session,
        song_pool_id,
        mode,
        chrono::Utc::now().timestamp_millis(),
    );
    transport::send(client, session, &req).await
}

fn build_everyday_friend_request() -> KgRequest {
    let body = json!({
        "list": [{
            "user_id": 853927886_i64,
            "mixsong_ids": [
                290083753_i64, 251724346, 571554587, 250126644, 208831644, 40328518,
                250504076, 581706850, 318347675, 585258401, 288481998, 407414475,
                28239430, 280584633, 291957521, 64556644, 243149863, 488725103,
                32114153, 39951172, 29019580, 40397606, 327507651, 32029382,
                32218359, 340353127, 276448762, 177071956, 100031397, 249251602
            ]
        }]
    });
    KgRequest::get("/sing7/relation/json/v3/friend_rec_by_using_song_list")
        .method(reqwest::Method::POST)
        .base_url("https://acsing.service.kugou.com")
        .param("channel", "130")
        .param("isteen", "0")
        .param("platform", "2")
        .param("usemkv", "1")
        .json_body(body)
        .custom_header("pid", "126556797")
        .signature_type(SignatureType::Default)
}

/// 对齐 .NET `RawDiscoveryApi.GetEverydayFriendAsync`。
pub async fn everyday_friend(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_everyday_friend_request();
    transport::send(client, session, &req).await
}

fn build_everyday_history_request(
    mode: &str,
    platform: &str,
    history_name: Option<&str>,
    date: Option<&str>,
) -> KgRequest {
    let mut req = KgRequest::get("/everyday/api/v1/get_history")
        .method(reqwest::Method::POST)
        .param("mode", mode)
        .param("platform", platform)
        .router("everydayrec.service.kugou.com")
        .signature_type(SignatureType::Default);
    if let Some(h) = history_name.filter(|s| !s.trim().is_empty()) {
        req = req.param("history_name", h);
    }
    if let Some(d) = date.filter(|s| !s.trim().is_empty()) {
        req = req.param("date", d);
    }
    req
}

pub async fn everyday_history(
    client: &reqwest::Client,
    session: &KgSession,
    mode: &str,
    platform: &str,
    history_name: Option<&str>,
    date: Option<&str>,
) -> AppResult<Value> {
    let req = build_everyday_history_request(mode, platform, history_name, date);
    transport::send(client, session, &req).await
}

#[allow(clippy::too_many_arguments)]
fn build_personal_fm_request(
    session: &KgSession,
    hash: Option<&str>,
    songid: Option<&str>,
    playtime: Option<i64>,
    action: &str,
    mode: &str,
    song_pool_id: i64,
    is_overplay: bool,
    remain_song_cnt: i64,
    client_time_ms: i64,
) -> KgRequest {
    let mut body = json!({
        "appid": config::APP_ID, "clienttime": client_time_ms,
        "mid": if session.mid.is_empty() { "-".to_string() } else { session.mid.clone() },
        "action": action, "recommend_source_locked": 0, "song_pool_id": song_pool_id,
        "callerid": 0, "m_type": 1, "platform": "android", "area_code": 1,
        "remain_songcnt": remain_song_cnt, "clientver": config::CLIENT_VER,
        "is_overplay": if is_overplay { 1 } else { 0 }, "mode": mode,
        "fakem": FAKE_M_PERSONAL, "key": signer::calc_login_key(client_time_ms)
    });
    if !session.userid.is_empty() && session.userid != "0" {
        body["userid"] = json!(session.userid);
        body["kguid"] = json!(session.userid);
    }
    if !session.token.is_empty() {
        body["token"] = json!(session.token);
    }
    if !session.vip_type.is_empty() {
        body["vip_type"] = json!(session.vip_type);
    }
    if let Some(h) = hash.filter(|s| !s.is_empty()) {
        body["hash"] = json!(h);
    }
    if let Some(s) = songid.filter(|s| !s.is_empty()) {
        body["songid"] = json!(s);
    }
    if let Some(p) = playtime {
        body["playtime"] = json!(p);
    }
    KgRequest::get("/v2/personal_recommend")
        .method(reqwest::Method::POST)
        .router("persnfm.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

#[allow(clippy::too_many_arguments)]
pub async fn personal_fm(
    client: &reqwest::Client,
    session: &KgSession,
    hash: Option<&str>,
    songid: Option<&str>,
    playtime: Option<i64>,
    action: &str,
    mode: &str,
    song_pool_id: i64,
    is_overplay: bool,
    remain_song_cnt: i64,
) -> AppResult<Value> {
    let req = build_personal_fm_request(
        session,
        hash,
        songid,
        playtime,
        action,
        mode,
        song_pool_id,
        is_overplay,
        remain_song_cnt,
        chrono::Utc::now().timestamp_millis(),
    );
    transport::send(client, session, &req).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    fn param<'a>(req: &'a KgRequest, key: &str) -> Option<&'a str> {
        req.params.get(key).map(String::as_str)
    }

    #[test]
    fn top_card_youth_request_matches_dotnet() {
        let req = build_top_card_youth_request(3005, 30, None);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/youth/v1/song/single_card_recommend");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.base_url.is_none());
        assert!(req.specific_router.is_none());
        assert!(req.custom_headers.is_none());
        assert_eq!(req.params.len(), 6);
        assert_eq!(param(&req, "card_id"), Some("3005"));
        assert_eq!(param(&req, "area_code"), Some("1"));
        assert_eq!(param(&req, "platform"), Some("ops"));
        assert_eq!(param(&req, "module_id"), Some("1"));
        assert_eq!(param(&req, "ver"), Some("v2"));
        assert_eq!(param(&req, "pagesize"), Some("30"));
        assert_eq!(
            req.body.as_ref().unwrap(),
            &json!({ "tagid": "", "u_info": "", "source_mixsong": "" })
        );

        let tagged = build_top_card_youth_request(123, 10, Some("tag-x"));
        assert_eq!(param(&tagged, "card_id"), Some("123"));
        assert_eq!(param(&tagged, "pagesize"), Some("10"));
        assert_eq!(
            tagged.body.as_ref().unwrap()["tagid"],
            json!("tag-x"),
            "tag_id 应写入 body.tagid"
        );
    }

    #[test]
    fn everyday_friend_request_matches_dotnet() {
        let req = build_everyday_friend_request();
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://acsing.service.kugou.com")
        );
        assert_eq!(
            req.path,
            "/sing7/relation/json/v3/friend_rec_by_using_song_list"
        );
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert_eq!(req.params.len(), 4);
        assert_eq!(param(&req, "channel"), Some("130"));
        assert_eq!(param(&req, "isteen"), Some("0"));
        assert_eq!(param(&req, "platform"), Some("2"));
        assert_eq!(param(&req, "usemkv"), Some("1"));
        let headers = req.custom_headers.as_ref().expect("pid 自定义头");
        assert_eq!(headers.len(), 1);
        assert_eq!(headers.get("pid").map(String::as_str), Some("126556797"));

        let body = req.body.as_ref().expect("everyday_friend 应有 JSON body");
        let list = body["list"].as_array().expect("list 数组");
        assert_eq!(list.len(), 1);
        assert_eq!(list[0]["user_id"], json!(853927886_i64));
        let ids = list[0]["mixsong_ids"].as_array().expect("mixsong_ids 数组");
        assert_eq!(ids.len(), 30);
        let expected: Vec<i64> = vec![
            290083753, 251724346, 571554587, 250126644, 208831644, 40328518, 250504076, 581706850,
            318347675, 585258401, 288481998, 407414475, 28239430, 280584633, 291957521, 64556644,
            243149863, 488725103, 32114153, 39951172, 29019580, 40397606, 327507651, 32029382,
            32218359, 340353127, 276448762, 177071956, 100031397, 249251602,
        ];
        let actual: Vec<i64> = ids
            .iter()
            .map(|v| v.as_i64().expect("mixsong_id 为数字"))
            .collect();
        assert_eq!(actual, expected);
    }

    #[test]
    fn top_ip_request_matches_dotnet() {
        let req = build_top_ip_request();
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v1/daily_recommend");
        assert_eq!(
            req.base_url.as_deref(),
            Some("http://musicadservice.kugou.com")
        );
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert_eq!(req.params.len(), 2);
        assert_eq!(param(&req, "clientver"), Some("12349"));
        assert_eq!(param(&req, "area_code"), Some("1"));
        assert_eq!(req.body.as_ref().unwrap(), &json!({ "tags": {} }));
    }

    #[test]
    fn top_ip_injects_ip_id_into_promoted_list_items() {
        // transport 成功后的提升形状：data.list -> 顶层 list，并带 status/error_code。
        let input = json!({
            "status": 1,
            "error_code": 0,
            "list": [
                { "id": 1, "extra": { "inner_url": "https://x.example/a?ip_id=123" } },
                { "id": 2, "extra": { "inner_url": "https://x.example/ip_id/456" } },
                { "id": 3, "extra": { "inner_url": "https://x.example/a?foo=1" } },
                { "id": 4, "extra": { "inner_url": "" } },
                { "id": 5, "extra": { "inner_url": "   " } },
                { "id": 6, "extra": { "ip_id": 99 } },
                { "id": 7, "no_extra": true },
                { "id": 8, "extra": { "inner_url": 12345 } },
                { "id": 9, "extra": { "inner_url": "https://x/a?ip_id=111&next=1&ip_id=222" } },
                { "id": 10, "extra": { "inner_url": "https://x/a?ip_id=333&after=1" } }
            ]
        });
        let out = inject_ip_ids_from_inner_url(input);
        let list = out["list"].as_array().unwrap();
        assert_eq!(list[0]["extra"]["ip_id"], json!(123));
        assert_eq!(list[0]["id"], json!(1), "原有字段应保留");
        assert_eq!(list[1]["extra"]["ip_id"], json!(456));
        assert!(list[2]["extra"].get("ip_id").is_none());
        assert!(list[3]["extra"].get("ip_id").is_none());
        assert!(list[4]["extra"].get("ip_id").is_none());
        assert_eq!(
            list[5]["extra"]["ip_id"],
            json!(99),
            "无 inner_url 时保持已有 ip_id"
        );
        assert!(list[6].get("extra").is_none());
        assert!(list[7]["extra"].get("ip_id").is_none());
        // 多段 ip_id：取最后一个；其后无多余字符时才能解析成功。
        assert_eq!(list[8]["extra"]["ip_id"], json!(222));
        // ip_id 后还有其它内容：.NET int.TryParse 会失败，不应写入。
        assert!(list[9]["extra"].get("ip_id").is_none());
    }

    #[test]
    fn top_ip_leaves_failure_envelope_untouched() {
        let failure = json!({
            "status": 0,
            "error_code": 9001,
            "data": {
                "list": [
                    { "extra": { "inner_url": "https://x.example/a?ip_id=123" } }
                ]
            }
        });
        let out = inject_ip_ids_from_inner_url(failure.clone());
        assert_eq!(out, failure, "失败信封必须原样返回");

        // 已是提升形状但 status 不为 1 时同样不处理。
        let promoted_non_success = json!({
            "status": 0,
            "list": [
                { "extra": { "inner_url": "https://x.example/a?ip_id=123" } }
            ]
        });
        let out = inject_ip_ids_from_inner_url(promoted_non_success.clone());
        assert_eq!(out, promoted_non_success);
    }

    #[test]
    fn top_ip_supports_unpromoted_data_list_shape() {
        let raw = json!({
            "status": 1,
            "error_code": 0,
            "data": {
                "list": [
                    { "extra": { "inner_url": "https://x.example/a?ip_id=77" } }
                ]
            }
        });
        let out = inject_ip_ids_from_inner_url(raw);
        assert_eq!(out["data"]["list"][0]["extra"]["ip_id"], json!(77));
    }

    #[test]
    fn top_ip_handles_missing_list_and_non_object_items() {
        let no_list = json!({ "status": 1, "error_code": 0 });
        assert_eq!(inject_ip_ids_from_inner_url(no_list.clone()), no_list);

        let mixed = json!({
            "status": 1,
            "list": [
                "not-an-object",
                { "extra": null },
                { "extra": { "inner_url": "x/ip_id=" } },
                { "extra": { "inner_url": "x/ip_id=7 " } }
            ]
        });
        let out = inject_ip_ids_from_inner_url(mixed);
        let list = out["list"].as_array().unwrap();
        assert_eq!(list[0], json!("not-an-object"));
        assert!(list[1]["extra"].is_null());
        assert!(list[2]["extra"].get("ip_id").is_none());
        assert_eq!(list[3]["extra"]["ip_id"], json!(7), "TryParse 允许首尾空白");
    }

    #[test]
    fn personal_fm_body_uses_string_identity_fields() {
        let session = KgSession {
            userid: "10086".into(),
            token: "tk".into(),
            vip_type: "2".into(),
            mid: "mid-1".into(),
            ..Default::default()
        };
        let req = build_personal_fm_request(
            &session,
            Some("HASH"),
            Some("song-1"),
            Some(4200),
            "play",
            "normal",
            7,
            true,
            3,
            1_700_000_000_000,
        );
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v2/personal_recommend");
        assert_eq!(
            req.specific_router.as_deref(),
            Some("persnfm.service.kugou.com")
        );
        assert_eq!(req.signature_type, SignatureType::Default);
        let body = req.body.as_ref().unwrap();
        // .NET RawDiscoveryApi.GetPersonalRecommendAsync：userid/kguid/vip_type 均以字符串写入。
        assert_eq!(body["userid"], json!("10086"));
        assert!(body["userid"].is_string());
        assert_eq!(body["kguid"], json!("10086"));
        assert!(body["kguid"].is_string());
        assert_eq!(body["token"], json!("tk"));
        assert_eq!(body["vip_type"], json!("2"));
        assert!(body["vip_type"].is_string());
        assert_eq!(body["hash"], json!("HASH"));
        assert_eq!(body["songid"], json!("song-1"));
        assert_eq!(body["playtime"], json!(4200));
        assert_eq!(body["mid"], json!("mid-1"));
        assert_eq!(body["appid"], json!(config::APP_ID));
        assert_eq!(body["clienttime"], json!(1_700_000_000_000_i64));
        assert_eq!(body["action"], json!("play"));
        assert_eq!(body["mode"], json!("normal"));
        assert_eq!(body["song_pool_id"], json!(7));
        assert_eq!(body["is_overplay"], json!(1));
        assert_eq!(body["remain_songcnt"], json!(3));
        assert_eq!(body["fakem"], json!(FAKE_M_PERSONAL));
        assert_eq!(
            body["key"],
            json!(signer::calc_login_key(1_700_000_000_000))
        );
    }

    #[test]
    fn personal_fm_omits_anonymous_identity_and_blank_optionals() {
        let session = KgSession {
            vip_type: String::new(),
            ..Default::default()
        };
        let req = build_personal_fm_request(
            &session,
            Some(""),
            None,
            None,
            "play",
            "normal",
            0,
            false,
            0,
            1_700_000_000_000,
        );
        let body = req.body.as_ref().unwrap();
        assert!(body.get("userid").is_none(), "userid=0 时不应写入");
        assert!(body.get("kguid").is_none());
        assert!(body.get("token").is_none());
        assert!(body.get("vip_type").is_none());
        assert!(body.get("hash").is_none());
        assert!(body.get("songid").is_none());
        assert!(body.get("playtime").is_none());
        assert_eq!(body["is_overplay"], json!(0));
        assert_eq!(body["mid"], json!("-"));
    }

    #[test]
    fn everyday_history_skips_blank_optional_params() {
        let req = build_everyday_history_request("list", "ios", Some("   "), Some(""));
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/everyday/api/v1/get_history");
        assert_eq!(
            req.specific_router.as_deref(),
            Some("everydayrec.service.kugou.com")
        );
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.params.len(), 2);
        assert_eq!(param(&req, "mode"), Some("list"));
        assert_eq!(param(&req, "platform"), Some("ios"));
        assert!(!req.params.contains_key("history_name"));
        assert!(!req.params.contains_key("date"));

        let req = build_everyday_history_request("list", "ios", Some("h1"), Some("2024-01-01"));
        assert_eq!(param(&req, "history_name"), Some("h1"));
        assert_eq!(param(&req, "date"), Some("2024-01-01"));
    }

    #[test]
    fn resolve_mid_trims_whitespace_to_dash() {
        assert_eq!(resolve_mid(""), "-");
        assert_eq!(resolve_mid("   "), "-");
        assert_eq!(resolve_mid("123456"), "123456");
    }

    #[test]
    fn ai_recommend_request_matches_dotnet() {
        let session = KgSession {
            userid: "10086".into(),
            mid: "  ".into(),
            ..Default::default()
        };
        let req = build_ai_recommend_request(&session, " 11, abc ,22, ", 1_700_000_000_000);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/recommend");
        assert_eq!(
            req.specific_router.as_deref(),
            Some("songlistairec.kugou.com")
        );
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.clear_default_params);
        let body = req.body.as_ref().unwrap();
        assert_eq!(body["platform"], json!("ios"));
        assert_eq!(body["clientver"], json!(config::CLIENT_VER));
        assert_eq!(body["appid"], json!(config::APP_ID));
        assert_eq!(body["userid"], json!("10086"));
        assert_eq!(body["client_playlist"], json!([]));
        assert_eq!(body["source_type"], json!(2));
        assert_eq!(body["playlist_ver"], json!(2));
        assert_eq!(body["area_code"], json!(1));
        assert_eq!(body["mid"], json!("-"), "IsNullOrWhiteSpace 应回退 '-'");
        assert_eq!(
            body["key"],
            json!(signer::calc_login_key(1_700_000_000_000))
        );
        assert_eq!(
            body["recommend_source"],
            json!([{ "ID": 11 }, { "ID": 22 }])
        );
    }

    #[test]
    fn top_card_request_matches_dotnet_and_resolves_blank_mid() {
        let session = KgSession {
            userid: "10086".into(),
            mid: "   ".into(),
            ..Default::default()
        };
        let req = build_top_card_request(&session, 5, 1_700_000_000_000);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/singlecardrec.service/v1/single_card_recommend");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(param(&req, "card_id"), Some("5"));
        assert_eq!(param(&req, "fakem"), Some(FAKE_M_CARD));
        assert_eq!(param(&req, "area_code"), Some("1"));
        assert_eq!(param(&req, "platform"), Some("ios"));
        let body = req.body.as_ref().unwrap();
        assert_eq!(body["mid"], json!("-"));
        assert_eq!(body["fakem"], json!(FAKE_M_CARD));
        assert_eq!(body["u_info"], json!("a0c35cd40af564444b5584c2754dedec"));
        assert_eq!(body["uuid"], json!("-"));
        assert_eq!(body["client_playlist"], json!([]));
        assert_eq!(body["clienttime"], json!(1_700_000_000_000_i64));
        assert_eq!(
            body["key"],
            json!(signer::calc_login_key(1_700_000_000_000))
        );
    }

    #[test]
    fn brush_request_matches_dotnet() {
        let session = KgSession {
            userid: "10086".into(),
            vip_type: "2".into(),
            mid: "  ".into(),
            ..Default::default()
        };
        let req = build_brush_request(&session, 9, "normal", 1_700_000_000_000);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/genesisapi/v1/newepoch_song_rec/feed");
        assert_eq!(req.signature_type, SignatureType::Default);
        let expected_params: BTreeMap<String, String> = [
            ("sort_type", "1"),
            ("platform", "ios"),
            ("page", "1"),
            ("content_ver", "4"),
            ("clientver", "11850"),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
        assert_eq!(req.params, expected_params);
        let body = req.body.as_ref().unwrap();
        assert_eq!(body["behaviors"], json!([]));
        assert_eq!(
            body["abtest"],
            json!({ "abtest": { "shuashua": { "commentcard": 2 } } })
        );
        let pr = &body["personal_recommend_params"];
        assert_eq!(pr["userid"], json!("10086"));
        assert_eq!(pr["kguid"], json!("10086"));
        assert_eq!(pr["appid"], json!(config::APP_ID));
        assert_eq!(pr["vip_type"], json!(2));
        assert_eq!(pr["mid"], json!("-"));
        assert_eq!(pr["clienttime"], json!(1_700_000_000_000_i64));
        assert_eq!(pr["new_sync_point"], json!(1_700_000_000_000_i64));
        assert_eq!(pr["song_pool_id"], json!(9));
        assert_eq!(pr["mode"], json!("normal"));
        assert_eq!(pr["action"], json!("login"));
        assert_eq!(pr["active_swtich"], json!("on"));
        assert_eq!(pr["fakem"], json!(FAKE_M_PERSONAL));
        assert_eq!(pr["key"], json!(signer::calc_login_key(1_700_000_000_000)));
    }
}
