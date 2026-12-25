use serde_json::{json, Value};

use crate::error::{AppError, AppResult};
use crate::kugou::{
    config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};
use base64::Engine;

fn require_login(session: &KgSession) -> AppResult<()> {
    if !session.is_logged_in() {
        return Err(AppError::Unauthorized("此接口需要登录".into()));
    }
    Ok(())
}

pub async fn user_detail(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    require_login(session)?;
    let client_time = chrono::Utc::now().timestamp();
    let pk_data = json!({ "token": session.token, "clienttime": client_time });
    let pk = crypto::rsa_encrypt_no_padding(&pk_data.to_string(), true).to_uppercase();
    let body = json!({
        "visit_time": client_time, "usertype": 1, "p": pk,
        "userid": session.userid.parse::<i64>().unwrap_or(0)
    });
    let req = KgRequest::get("/v3/get_my_info")
        .method(reqwest::Method::POST)
        .base_url(config::DEFAULT_GATEWAY)
        .router("usercenter.kugou.com")
        .param("plat", "1")
        .param("clienttime", client_time.to_string())
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

pub async fn user_vip_detail(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = KgRequest::get("/v1/get_union_vip")
        .base_url("https://kugouvip.kugou.com")
        .param("busi_type", "concept")
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

pub async fn user_playlist(
    client: &reqwest::Client,
    session: &KgSession,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    require_login(session)?;
    let body = json!({
        "userid": session.userid, "token": session.token,
        "total_ver": 979, "type": 2, "page": page, "pagesize": pagesize
    });
    let req = KgRequest::get("/v7/get_all_list")
        .method(reqwest::Method::POST)
        .router("cloudlist.service.kugou.com")
        .param("plat", "1")
        .param("userid", &session.userid)
        .param("token", &session.token)
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

fn build_history_body(session: &KgSession, bp: Option<&str>) -> Value {
    let mut body = json!({
        "token": session.token, "userid": session.userid,
        "source_classify": "app", "to_subdivide_sr": 1
    });
    if let Some(bp) = bp.filter(|s| !s.is_empty()) {
        body["bp"] = json!(bp);
    }
    body
}

fn build_history_request(session: &KgSession, bp: Option<&str>) -> KgRequest {
    KgRequest::get("/playhistory/v1/get_songs")
        .method(reqwest::Method::POST)
        .json_body(build_history_body(session, bp))
        .signature_type(SignatureType::Default)
}

/// 获取听歌历史（对齐 .NET RawUserApi.GetPlayHistoryAsync，`bp` 为可选分页游标）。
pub async fn user_history(
    client: &reqwest::Client,
    session: &KgSession,
    bp: Option<&str>,
) -> AppResult<Value> {
    require_login(session)?;
    let req = build_history_request(session, bp);
    transport::send(client, session, &req).await
}

pub async fn user_listen(
    client: &reqwest::Client,
    session: &KgSession,
    list_type: i64,
) -> AppResult<Value> {
    require_login(session)?;
    let client_time = chrono::Utc::now().timestamp();
    let pk_data = json!({ "clienttime": client_time, "token": session.token });
    let p = crypto::rsa_encrypt_no_padding(&pk_data.to_string(), true).to_uppercase();
    let body = json!({
        "t_userid": session.userid, "userid": session.userid,
        "list_type": list_type, "area_code": 1, "cover": 2, "p": p
    });
    let req = KgRequest::get("/v2/get_list")
        .method(reqwest::Method::POST)
        .base_url("https://listenservice.kugou.com")
        .param("plat", "0")
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

pub async fn user_follow(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    require_login(session)?;
    let client_time = chrono::Utc::now().timestamp();
    let pk_data = json!({ "clienttime": client_time, "token": session.token });
    let p = crypto::rsa_encrypt_no_padding(&pk_data.to_string(), true).to_uppercase();
    let body = json!({
        "merge": 2, "need_iden_type": 1, "ext_params": "k_pic,jumptype,singerid,score",
        "userid": session.userid, "type": 0, "id_type": 0, "p": p
    });
    let req = KgRequest::get("/v4/follow_list")
        .method(reqwest::Method::POST)
        .router("relationuser.kugou.com")
        .param("plat", "1")
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

pub async fn user_cloud(
    client: &reqwest::Client,
    session: &KgSession,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    require_login(session)?;
    let client_time = chrono::Utc::now().timestamp();
    let body = json!({ "page": page, "pagesize": pagesize, "getkmr": 1 });
    let aes = crypto::playlist_aes_encrypt(&body.to_string());
    let p_data = json!({ "aes": aes.temp_key, "uid": session.userid, "token": session.token });
    let p = crypto::rsa_encrypt_pkcs1(&p_data.to_string(), true).to_uppercase();

    let mut req = KgRequest::get("/v1/get_list")
        .method(reqwest::Method::POST)
        .base_url("https://mcloudservice.kugou.com")
        .param("clienttime", client_time.to_string())
        .param("mid", &session.mid)
        .param("key", signer::calc_login_key(client_time))
        .param("clientver", config::CLIENT_VER)
        .param("appid", config::APP_ID)
        .param("p", p)
        .clear_default_params()
        .not_signature()
        .signature_type(SignatureType::Default);
    req.content_type = "application/octet-stream".to_string();

    let bin = base64::engine::general_purpose::STANDARD
        .decode(&aes.cipher_text)
        .map_err(|e| AppError::Internal(format!("云盘 body 解码失败: {e}")))?;
    let req = req.binary_body(bin);

    let bytes = transport::send_bytes(client, session, &req).await?;
    Ok(decode_playlist_aes_response(&bytes, &aes.temp_key))
}

/// 对齐 .NET GetCloudAsync / delete_list 的 8abd59d 响应解密封装：
/// 先尝试 PlaylistAesDecryptResponse，失败则按普通 JSON 解析或包装原始字节。
pub(crate) fn decode_playlist_aes_response(bytes: &[u8], key: &str) -> Value {
    match crypto::playlist_aes_decrypt_response(bytes, key) {
        Some(value) => value,
        None => crypto::parse_json_or_wrap_raw_response(bytes),
    }
}

pub async fn user_cloud_url(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
    album_audio_id: Option<&str>,
    audio_id: Option<&str>,
    name: Option<&str>,
) -> AppResult<Value> {
    let h = hash.to_lowercase();
    const PID: i64 = 20026;
    let req = KgRequest::get("/bsstrackercdngz/v2/query_musicclound_url")
        .param("hash", &h)
        .param("ssa_flag", "is_fromtrack")
        .param("version", "20102")
        .param("ssl", "0")
        .param("album_audio_id", album_audio_id.unwrap_or("0"))
        .param("pid", PID.to_string())
        .param("audio_id", audio_id.unwrap_or("0"))
        .param("kv_id", "2")
        .param("key", signer::calc_cloud_key(&h, PID))
        .param("bucket", "musicclound")
        .param("name", name.unwrap_or(""))
        .param("with_res_tag", "0")
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

fn build_follow_message_request(session: &KgSession, artist_id: &str, pagesize: i64) -> KgRequest {
    KgRequest::get("/msg.mobile/v3/msgtag/history")
        .param("filter", "1")
        .param("maxid", "0")
        .param("pagesize", pagesize.to_string())
        .param("tag", format!("chat:{}_{}", session.userid, artist_id))
        .signature_type(SignatureType::Default)
}

pub async fn user_follow_message(
    client: &reqwest::Client,
    session: &KgSession,
    artist_id: &str,
    pagesize: i64,
) -> AppResult<Value> {
    require_login(session)?;
    let req = build_follow_message_request(session, artist_id, pagesize);
    transport::send(client, session, &req).await
}

fn build_video_collect_request(session: &KgSession, page: i64, pagesize: i64) -> KgRequest {
    let body = json!({ "userid": session.userid, "token": session.token, "page": page, "pagesize": pagesize });
    KgRequest::get("/collectservice/v2/collect_list_mixvideo")
        .method(reqwest::Method::POST)
        .param("plat", "1")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

pub async fn user_video_collect(
    client: &reqwest::Client,
    session: &KgSession,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    require_login(session)?;
    let req = build_video_collect_request(session, page, pagesize);
    transport::send(client, session, &req).await
}

fn build_video_love_request(userid: &str, pagesize: i64) -> KgRequest {
    KgRequest::get("/m.comment.service/v1/get_user_like_video")
        .param("kugouid", userid)
        .param("pagesize", pagesize.to_string())
        .param("load_video_info", "1")
        .param("p", "1")
        .param("plat", "1")
        .signature_type(SignatureType::Default)
}

pub async fn user_video_love(
    client: &reqwest::Client,
    session: &KgSession,
    pagesize: i64,
) -> AppResult<Value> {
    require_login(session)?;
    let req = build_video_love_request(&session.userid, pagesize);
    transport::send(client, session, &req).await
}

fn build_favorite_count_request(mixsongids: &str) -> KgRequest {
    KgRequest::get("/count/v1/audio/mget_collect")
        .param("mixsongids", mixsongids)
        .signature_type(SignatureType::Default)
}

pub async fn favorite_count(
    client: &reqwest::Client,
    session: &KgSession,
    mixsongids: &str,
) -> AppResult<Value> {
    let req = build_favorite_count_request(mixsongids);
    transport::send(client, session, &req).await
}

fn build_server_now_request(session: &KgSession) -> KgRequest {
    let body = json!({ "token": session.token, "userid": session.userid });
    KgRequest::get("/v1/server_now")
        .method(reqwest::Method::POST)
        .param("plat", "3")
        .router("usercenter.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

pub async fn server_now(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_server_now_request(session);
    transport::send(client, session, &req).await
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_session() -> KgSession {
        KgSession {
            userid: "10086".into(),
            token: "test-token".into(),
            ..Default::default()
        }
    }

    #[test]
    fn user_history_request_body_with_and_without_bp() {
        let session = test_session();

        let req = build_history_request(&session, None);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/playhistory/v1/get_songs");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert!(req.params.is_empty());
        let body = req.body.as_ref().expect("history 请求应带 JSON body");
        assert_eq!(body["token"].as_str(), Some("test-token"));
        assert_eq!(body["userid"].as_str(), Some("10086"));
        assert_eq!(body["source_classify"].as_str(), Some("app"));
        assert_eq!(body["to_subdivide_sr"].as_i64(), Some(1));
        assert!(body.get("bp").is_none());

        // 空串 bp 不算有效游标（对齐 .NET string.IsNullOrEmpty）
        let req = build_history_request(&session, Some(""));
        assert!(req.body.as_ref().unwrap().get("bp").is_none());

        let req = build_history_request(&session, Some("bp-cursor-1"));
        let body = req.body.as_ref().unwrap();
        assert_eq!(body["bp"].as_str(), Some("bp-cursor-1"));
        assert_eq!(body["source_classify"].as_str(), Some("app"));
        assert_eq!(body["to_subdivide_sr"].as_i64(), Some(1));
    }

    #[test]
    fn decode_playlist_aes_response_decrypts_aes_payload() {
        let json = r#"{"status":1,"data":{"name":"云盘"}}"#;
        let enc = crypto::playlist_aes_encrypt(json);
        let bytes = base64::engine::general_purpose::STANDARD
            .decode(&enc.cipher_text)
            .expect("base64");
        let expected: Value = serde_json::from_str(json).unwrap();
        assert_eq!(
            decode_playlist_aes_response(&bytes, &enc.temp_key),
            expected
        );
    }

    #[test]
    fn decode_playlist_aes_response_passes_through_plain_json() {
        let v = decode_playlist_aes_response(br#"{"status":1}"#, "any-key");
        assert_eq!(v["status"], 1);
    }

    #[test]
    fn decode_playlist_aes_response_wraps_invalid_bytes() {
        let raw = b"\xff\x00not-json";
        let expected = base64::engine::general_purpose::STANDARD.encode(raw);
        let v = decode_playlist_aes_response(raw, "any-key");
        assert_eq!(v["__raw_base64__"].as_str(), Some(expected.as_str()));
    }

    fn param<'a>(req: &'a KgRequest, key: &str) -> Option<&'a str> {
        req.params.get(key).map(String::as_str)
    }

    #[test]
    fn follow_message_request_matches_dotnet() {
        let session = KgSession {
            userid: "10086".into(),
            ..Default::default()
        };
        let req = build_follow_message_request(&session, "42", 20);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/msg.mobile/v3/msgtag/history");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.base_url.is_none());
        assert!(req.specific_router.is_none());
        assert!(req.body.is_none());
        let expected: std::collections::BTreeMap<String, String> = [
            ("filter", "1"),
            ("maxid", "0"),
            ("pagesize", "20"),
            ("tag", "chat:10086_42"),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
        assert_eq!(req.params, expected);
    }

    #[test]
    fn video_collect_request_matches_dotnet() {
        let session = KgSession {
            userid: "10086".into(),
            token: "tk".into(),
            ..Default::default()
        };
        let req = build_video_collect_request(&session, 2, 15);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/collectservice/v2/collect_list_mixvideo");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert_eq!(req.params.len(), 1);
        assert_eq!(param(&req, "plat"), Some("1"));
        assert_eq!(
            req.body.as_ref().unwrap(),
            &json!({ "userid": "10086", "token": "tk", "page": 2, "pagesize": 15 })
        );
    }

    #[test]
    fn video_love_request_matches_dotnet() {
        let req = build_video_love_request("10086", 25);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/m.comment.service/v1/get_user_like_video");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.body.is_none());
        let expected: std::collections::BTreeMap<String, String> = [
            ("kugouid", "10086"),
            ("pagesize", "25"),
            ("load_video_info", "1"),
            ("p", "1"),
            ("plat", "1"),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
        assert_eq!(req.params, expected);
    }

    #[test]
    fn favorite_count_and_server_now_requests_match_dotnet() {
        let req = build_favorite_count_request("1,2,3");
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/count/v1/audio/mget_collect");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.params.len(), 1);
        assert_eq!(param(&req, "mixsongids"), Some("1,2,3"));
        assert!(req.body.is_none());

        let session = KgSession {
            userid: "10086".into(),
            token: "tk".into(),
            ..Default::default()
        };
        let req = build_server_now_request(&session);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v1/server_now");
        assert_eq!(req.specific_router.as_deref(), Some("usercenter.kugou.com"));
        assert!(req.base_url.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.params.len(), 1);
        assert_eq!(param(&req, "plat"), Some("3"));
        assert_eq!(
            req.body.as_ref().unwrap(),
            &json!({ "token": "tk", "userid": "10086" })
        );
    }

    #[test]
    fn user_video_and_message_calls_requiring_login_are_rejected_before_network() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("tokio runtime");
        rt.block_on(async {
            let client = reqwest::Client::new();
            let session = KgSession::default();
            assert!(matches!(
                user_follow_message(&client, &session, "42", 30).await,
                Err(AppError::Unauthorized(_))
            ));
            assert!(matches!(
                user_video_collect(&client, &session, 1, 30).await,
                Err(AppError::Unauthorized(_))
            ));
            assert!(matches!(
                user_video_love(&client, &session, 30).await,
                Err(AppError::Unauthorized(_))
            ));
        });
    }
}
