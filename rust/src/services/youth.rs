use serde_json::{json, Value};

use crate::error::{AppError, AppResult};
use crate::kugou::{
    request::{KgRequest, SignatureType},
    session::KgSession,
    transport,
};

fn require_login(session: &KgSession) -> AppResult<()> {
    if !session.is_logged_in() {
        return Err(AppError::Unauthorized("此接口需要登录".into()));
    }
    Ok(())
}

fn today_str() -> String {
    chrono::Local::now().format("%Y-%m-%d").to_string()
}

fn build_channel_all_request(page: i64, pagesize: i64) -> KgRequest {
    KgRequest::get("/youth/v2/channel/channel_all_list")
        .method(reqwest::Method::GET)
        .param("page", page.to_string())
        .param("pagesize", pagesize.to_string())
        .param("type", "1")
        .signature_type(SignatureType::Default)
}

pub async fn channel_all(
    client: &reqwest::Client,
    session: &KgSession,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_channel_all_request(page, pagesize);
    transport::send(client, session, &req).await
}

fn build_channel_amway_request(global_collection_id: &str) -> KgRequest {
    KgRequest::get("/youth/api/amway/v2/index")
        .method(reqwest::Method::GET)
        .param("global_collection_id", global_collection_id)
        .signature_type(SignatureType::Default)
}

pub async fn channel_amway(
    client: &reqwest::Client,
    session: &KgSession,
    global_collection_id: &str,
) -> AppResult<Value> {
    let req = build_channel_amway_request(global_collection_id);
    transport::send(client, session, &req).await
}

fn build_channel_detail_request(global_collection_ids: &str) -> KgRequest {
    let data: Vec<Value> = global_collection_ids
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|id| json!({ "global_collection_id": id }))
        .collect();
    KgRequest::get("/youth/api/channel/v1/channel_list_by_id")
        .method(reqwest::Method::POST)
        .json_body(json!({ "data": data }))
        .signature_type(SignatureType::Default)
}

pub async fn channel_detail(
    client: &reqwest::Client,
    session: &KgSession,
    global_collection_ids: &str,
) -> AppResult<Value> {
    let req = build_channel_detail_request(global_collection_ids);
    transport::send(client, session, &req).await
}

fn build_channel_similar_request(session: &KgSession, channel_id: &str) -> KgRequest {
    let vip_type: i64 = session.vip_type.parse().unwrap_or(0);
    KgRequest::get("/youth/v1/channel/get_friendly_channel")
        .method(reqwest::Method::POST)
        .param("channel_id", channel_id)
        .json_body(json!({
            "area_code": 1,
            "playlist_ver": 2,
            "vip_type": vip_type,
            "platform": "ios",
        }))
        .signature_type(SignatureType::Default)
}

pub async fn channel_similar(
    client: &reqwest::Client,
    session: &KgSession,
    channel_id: &str,
) -> AppResult<Value> {
    let req = build_channel_similar_request(session, channel_id);
    transport::send(client, session, &req).await
}

fn build_channel_songs_request(global_collection_id: &str, page: i64, pagesize: i64) -> KgRequest {
    KgRequest::get("/youth/api/channel/v1/channel_get_song_audit_passed")
        .method(reqwest::Method::GET)
        .param("global_collection_id", global_collection_id)
        .param("pagesize", pagesize.to_string())
        .param("page", page.to_string())
        .param("is_filter", "0")
        .signature_type(SignatureType::Default)
}

pub async fn channel_songs(
    client: &reqwest::Client,
    session: &KgSession,
    global_collection_id: &str,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_channel_songs_request(global_collection_id, page, pagesize);
    transport::send(client, session, &req).await
}

fn build_channel_song_detail_request(global_collection_id: &str, fileid: &str) -> KgRequest {
    KgRequest::get("/youth/v2/post/get_song_detail")
        .method(reqwest::Method::GET)
        .param("global_collection_id", global_collection_id)
        .param("fileid", fileid)
        .signature_type(SignatureType::Default)
}

pub async fn channel_song_detail(
    client: &reqwest::Client,
    session: &KgSession,
    global_collection_id: &str,
    fileid: &str,
) -> AppResult<Value> {
    let req = build_channel_song_detail_request(global_collection_id, fileid);
    transport::send(client, session, &req).await
}

fn build_channel_subscription_request(global_collection_id: &str, subscribe: bool) -> KgRequest {
    let path = if subscribe {
        "/youth/v1/channel_subscribe"
    } else {
        "/youth/v1/channel_unsubscribe"
    };
    let method = if subscribe {
        reqwest::Method::POST
    } else {
        reqwest::Method::DELETE
    };
    KgRequest::get(path)
        .method(method)
        .param("global_collection_id", global_collection_id)
        .param("source", "1")
        .signature_type(SignatureType::Default)
}

pub async fn channel_subscription(
    client: &reqwest::Client,
    session: &KgSession,
    global_collection_id: &str,
    subscribe: bool,
) -> AppResult<Value> {
    require_login(session)?;
    let req = build_channel_subscription_request(global_collection_id, subscribe);
    transport::send(client, session, &req).await
}

fn build_dynamic_request() -> KgRequest {
    KgRequest::get("/youth/v3/user/get_dynamic")
        .method(reqwest::Method::GET)
        .signature_type(SignatureType::Default)
}

pub async fn dynamic(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    require_login(session)?;
    let req = build_dynamic_request();
    transport::send(client, session, &req).await
}

fn build_dynamic_recent_request() -> KgRequest {
    KgRequest::get("/youth/v3/user/recent_dynamic")
        .method(reqwest::Method::GET)
        .signature_type(SignatureType::Default)
}

pub async fn dynamic_recent(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    require_login(session)?;
    let req = build_dynamic_recent_request();
    transport::send(client, session, &req).await
}

fn build_report_listen_song_request(mixsongid: i64) -> KgRequest {
    KgRequest::get("/youth/v2/report/listen_song")
        .method(reqwest::Method::POST)
        .param("clientver", "10566")
        .json_body(json!({ "mixsongid": mixsongid }))
        .custom_header(
            "user-agent",
            "Android13-1070-10566-201-0-ReportPlaySongToServerProtocol-wifi",
        )
        .signature_type(SignatureType::Default)
}

/// 对齐 .NET `RawUserApi.ReportYouthListenSongAsync(long mixSongId = 666075191)`；
/// Rust 无默认参数，调用方未显式指定时传 `666075191`。
pub async fn report_listen_song(
    client: &reqwest::Client,
    session: &KgSession,
    mixsongid: i64,
) -> AppResult<Value> {
    require_login(session)?;
    let req = build_report_listen_song_request(mixsongid);
    transport::send(client, session, &req).await
}

fn build_union_vip_request() -> KgRequest {
    KgRequest::get("/v1/get_union_vip")
        .method(reqwest::Method::GET)
        .base_url("https://kugouvip.kugou.com")
        .param("busi_type", "concept")
        .param("opt_product_types", "dvip,qvip")
        .param("product_type", "svip")
        .signature_type(SignatureType::Default)
}

pub async fn union_vip(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_union_vip_request();
    transport::send(client, session, &req).await
}

/// 对齐 .NET `UserClient.GetYouthUserSongsAsync`：
/// `string.IsNullOrWhiteSpace(userid) ? session.UserId : userid`。
fn resolve_user_songs_uid<'a>(session: &'a KgSession, userid: Option<&'a str>) -> &'a str {
    userid
        .filter(|s| !s.trim().is_empty())
        .unwrap_or(&session.userid)
}

fn build_user_songs_request(uid: &str, page: i64, pagesize: i64, list_type: i64) -> KgRequest {
    KgRequest::get("/youth/v1/get_user_song_public")
        .method(reqwest::Method::GET)
        .param("filter_video", "0")
        .param("type", list_type.to_string())
        .param("userid", uid)
        .param("pagesize", pagesize.to_string())
        .param("page", page.to_string())
        .param("is_filter", "0")
        .signature_type(SignatureType::Default)
}

pub async fn user_songs(
    client: &reqwest::Client,
    session: &KgSession,
    userid: Option<&str>,
    page: i64,
    pagesize: i64,
    list_type: i64,
) -> AppResult<Value> {
    let uid = resolve_user_songs_uid(session, userid);
    let req = build_user_songs_request(uid, page, pagesize, list_type);
    transport::send(client, session, &req).await
}

fn build_report_vip_ad_play_request(time_ms: i64) -> KgRequest {
    KgRequest::get("/youth/v1/ad/play_report")
        .method(reqwest::Method::POST)
        .json_body(json!({
            "ad_id": 12307537187_i64,
            "play_end": time_ms,
            "play_start": time_ms - 30000,
        }))
        .signature_type(SignatureType::Default)
}

pub async fn report_vip_ad_play(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    require_login(session)?;
    let req = build_report_vip_ad_play_request(chrono::Utc::now().timestamp_millis());
    transport::send(client, session, &req).await
}

fn build_receive_one_day_vip_request(receive_day: &str) -> KgRequest {
    KgRequest::get("/youth/v1/recharge/receive_vip_listen_song")
        .method(reqwest::Method::POST)
        .param("source_id", "90139")
        .param("receive_day", receive_day)
        .signature_type(SignatureType::Default)
}

pub async fn receive_one_day_vip(
    client: &reqwest::Client,
    session: &KgSession,
) -> AppResult<Value> {
    require_login(session)?;
    let req = build_receive_one_day_vip_request(&today_str());
    transport::send(client, session, &req).await
}

fn build_upgrade_vip_request(userid: &str) -> KgRequest {
    KgRequest::get("/youth/v1/listen_song/upgrade_vip_reward")
        .method(reqwest::Method::POST)
        .param("kugouid", userid)
        .param("ad_type", "1")
        .signature_type(SignatureType::Default)
}

pub async fn upgrade_vip(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    require_login(session)?;
    let req = build_upgrade_vip_request(&session.userid);
    transport::send(client, session, &req).await
}

fn build_month_vip_record_request() -> KgRequest {
    KgRequest::get("/youth/v1/activity/get_month_vip_record")
        .method(reqwest::Method::GET)
        .param("latest_limit", "100")
        .signature_type(SignatureType::Default)
}

pub async fn month_vip_record(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_month_vip_record_request();
    transport::send(client, session, &req).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    const REPORT_SONG_UA: &str = "Android13-1070-10566-201-0-ReportPlaySongToServerProtocol-wifi";

    fn param<'a>(req: &'a KgRequest, key: &str) -> Option<&'a str> {
        req.params.get(key).map(String::as_str)
    }

    #[test]
    fn channel_all_and_amway_requests_match_dotnet() {
        let req = build_channel_all_request(2, 15);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/youth/v2/channel/channel_all_list");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.params.len(), 3);
        assert_eq!(param(&req, "page"), Some("2"));
        assert_eq!(param(&req, "pagesize"), Some("15"));
        assert_eq!(param(&req, "type"), Some("1"));

        let req = build_channel_amway_request("gid-1");
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/youth/api/amway/v2/index");
        assert_eq!(param(&req, "global_collection_id"), Some("gid-1"));
        assert_eq!(req.signature_type, SignatureType::Default);
    }

    #[test]
    fn channel_detail_request_matches_dotnet() {
        let req = build_channel_detail_request(" 111 , ,222,333 ");
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/youth/api/channel/v1/channel_list_by_id");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.params.is_empty());
        assert_eq!(
            req.body.as_ref().unwrap(),
            &json!({
                "data": [
                    { "global_collection_id": "111" },
                    { "global_collection_id": "222" },
                    { "global_collection_id": "333" }
                ]
            })
        );
    }

    #[test]
    fn channel_similar_request_uses_session_vip_type() {
        let session = KgSession {
            vip_type: "2".into(),
            ..Default::default()
        };
        let req = build_channel_similar_request(&session, "channel-9");
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/youth/v1/channel/get_friendly_channel");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(param(&req, "channel_id"), Some("channel-9"));
        assert_eq!(
            req.body.as_ref().unwrap(),
            &json!({
                "area_code": 1,
                "playlist_ver": 2,
                "vip_type": 2,
                "platform": "ios"
            })
        );

        let non_numeric = KgSession {
            vip_type: "abc".into(),
            ..Default::default()
        };
        let req = build_channel_similar_request(&non_numeric, "channel-9");
        assert_eq!(req.body.as_ref().unwrap()["vip_type"], json!(0));
    }

    #[test]
    fn channel_songs_and_song_detail_requests_match_dotnet() {
        let req = build_channel_songs_request("gid-1", 3, 40);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(
            req.path,
            "/youth/api/channel/v1/channel_get_song_audit_passed"
        );
        assert_eq!(req.params.len(), 4);
        assert_eq!(param(&req, "global_collection_id"), Some("gid-1"));
        assert_eq!(param(&req, "pagesize"), Some("40"));
        assert_eq!(param(&req, "page"), Some("3"));
        assert_eq!(param(&req, "is_filter"), Some("0"));
        assert_eq!(req.signature_type, SignatureType::Default);

        let req = build_channel_song_detail_request("gid-1", "file-7");
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/youth/v2/post/get_song_detail");
        assert_eq!(req.params.len(), 2);
        assert_eq!(param(&req, "global_collection_id"), Some("gid-1"));
        assert_eq!(param(&req, "fileid"), Some("file-7"));
        assert_eq!(req.signature_type, SignatureType::Default);
    }

    #[test]
    fn channel_subscription_request_uses_post_and_delete() {
        let sub = build_channel_subscription_request("gid-1", true);
        assert_eq!(sub.method, reqwest::Method::POST);
        assert_eq!(sub.path, "/youth/v1/channel_subscribe");
        assert_eq!(sub.params.len(), 2);
        assert_eq!(param(&sub, "global_collection_id"), Some("gid-1"));
        assert_eq!(param(&sub, "source"), Some("1"));
        assert_eq!(sub.signature_type, SignatureType::Default);

        let unsub = build_channel_subscription_request("gid-1", false);
        assert_eq!(unsub.method, reqwest::Method::DELETE);
        assert_eq!(unsub.path, "/youth/v1/channel_unsubscribe");
        assert_eq!(param(&unsub, "global_collection_id"), Some("gid-1"));
        assert_eq!(param(&unsub, "source"), Some("1"));
    }

    #[test]
    fn dynamic_requests_match_dotnet() {
        let req = build_dynamic_request();
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/youth/v3/user/get_dynamic");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.params.is_empty());
        assert!(req.body.is_none());

        let req = build_dynamic_recent_request();
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/youth/v3/user/recent_dynamic");
        assert_eq!(req.signature_type, SignatureType::Default);
    }

    #[test]
    fn report_listen_song_request_matches_dotnet() {
        let req = build_report_listen_song_request(666075191);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/youth/v2/report/listen_song");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.params.len(), 1);
        assert_eq!(param(&req, "clientver"), Some("10566"));
        assert_eq!(
            req.body.as_ref().unwrap(),
            &json!({ "mixsongid": 666075191_i64 })
        );
        let headers = req.custom_headers.as_ref().expect("user-agent 自定义头");
        assert_eq!(headers.len(), 1);
        assert_eq!(
            headers.get("user-agent").map(String::as_str),
            Some(REPORT_SONG_UA)
        );
    }

    #[test]
    fn union_vip_request_matches_dotnet() {
        let req = build_union_vip_request();
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/v1/get_union_vip");
        assert_eq!(req.base_url.as_deref(), Some("https://kugouvip.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::Default);
        let expected: BTreeMap<String, String> = [
            ("busi_type", "concept"),
            ("opt_product_types", "dvip,qvip"),
            ("product_type", "svip"),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
        assert_eq!(req.params, expected);
    }

    #[test]
    fn user_songs_request_matches_dotnet_and_blank_userid_falls_back() {
        let session = KgSession {
            userid: "10086".into(),
            ..Default::default()
        };
        assert_eq!(resolve_user_songs_uid(&session, None), "10086");
        assert_eq!(resolve_user_songs_uid(&session, Some("  ")), "10086");
        assert_eq!(resolve_user_songs_uid(&session, Some("")), "10086");
        assert_eq!(resolve_user_songs_uid(&session, Some("42")), "42");

        let req = build_user_songs_request("42", 2, 20, 1);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/youth/v1/get_user_song_public");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.params.len(), 6);
        assert_eq!(param(&req, "filter_video"), Some("0"));
        assert_eq!(param(&req, "type"), Some("1"));
        assert_eq!(param(&req, "userid"), Some("42"));
        assert_eq!(param(&req, "pagesize"), Some("20"));
        assert_eq!(param(&req, "page"), Some("2"));
        assert_eq!(param(&req, "is_filter"), Some("0"));
    }

    #[test]
    fn report_vip_ad_play_request_matches_dotnet() {
        let req = build_report_vip_ad_play_request(1_700_000_000_000);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/youth/v1/ad/play_report");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(
            req.body.as_ref().unwrap(),
            &json!({
                "ad_id": 12307537187_i64,
                "play_end": 1_700_000_000_000_i64,
                "play_start": 1_699_999_970_000_i64
            })
        );
    }

    #[test]
    fn receive_one_day_vip_and_upgrade_requests_match_dotnet() {
        let req = build_receive_one_day_vip_request("2024-05-06");
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/youth/v1/recharge/receive_vip_listen_song");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.params.len(), 2);
        assert_eq!(param(&req, "source_id"), Some("90139"));
        assert_eq!(param(&req, "receive_day"), Some("2024-05-06"));
        assert!(req.body.is_none());

        let req = build_upgrade_vip_request("10086");
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/youth/v1/listen_song/upgrade_vip_reward");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.params.len(), 2);
        assert_eq!(param(&req, "kugouid"), Some("10086"));
        assert_eq!(param(&req, "ad_type"), Some("1"));
        assert!(req.body.is_none());
    }

    #[test]
    fn month_vip_record_request_matches_dotnet() {
        let req = build_month_vip_record_request();
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/youth/v1/activity/get_month_vip_record");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.params.len(), 1);
        assert_eq!(param(&req, "latest_limit"), Some("100"));
    }

    #[test]
    fn youth_calls_requiring_login_are_rejected_before_network() {
        // .NET UserClient 对以下方法先判 IsLoggedIn()，未登录直接返回 null / 不请求。
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("tokio runtime");
        rt.block_on(async {
            let client = reqwest::Client::new();
            let session = KgSession::default();
            assert!(matches!(
                channel_subscription(&client, &session, "gid", true).await,
                Err(AppError::Unauthorized(_))
            ));
            assert!(matches!(
                dynamic(&client, &session).await,
                Err(AppError::Unauthorized(_))
            ));
            assert!(matches!(
                dynamic_recent(&client, &session).await,
                Err(AppError::Unauthorized(_))
            ));
            assert!(matches!(
                report_listen_song(&client, &session, 666075191).await,
                Err(AppError::Unauthorized(_))
            ));
            assert!(matches!(
                report_vip_ad_play(&client, &session).await,
                Err(AppError::Unauthorized(_))
            ));
            assert!(matches!(
                receive_one_day_vip(&client, &session).await,
                Err(AppError::Unauthorized(_))
            ));
            assert!(matches!(
                upgrade_vip(&client, &session).await,
                Err(AppError::Unauthorized(_))
            ));
        });
    }
}
