use std::collections::HashMap;

use serde_json::{json, Value};

use crate::error::AppResult;
use crate::kugou::{
    config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};

#[allow(dead_code)]
pub async fn upload_play_history(
    client: &reqwest::Client,
    session: &KgSession,
    mix_song_id: i64,
    timestamp: Option<i64>,
    play_count: i64,
) -> AppResult<Value> {
    let body = json!({
        "songs": [{ "mxid": mix_song_id, "op": 1, "ot": timestamp.unwrap_or_else(|| chrono::Utc::now().timestamp()), "pc": play_count }],
        "token": session.token, "userid": session.userid
    });
    let req = KgRequest::get("/playhistory/v1/upload_songs")
        .method(reqwest::Method::POST)
        .param("plat", "3")
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

#[allow(dead_code)]
pub async fn latest_songs(
    client: &reqwest::Client,
    session: &KgSession,
    pagesize: i64,
) -> AppResult<Value> {
    let body = json!({
        "area_code": "1", "sources": ["pc", "mobile", "tv", "car"],
        "userid": session.userid.parse::<i64>().unwrap_or(0), "ret_info": 1,
        "token": session.token, "pagesize": pagesize
    });
    let req = KgRequest::get("/playque/devque/v1/get_latest_songs")
        .method(reqwest::Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

/// 查询/上报听歌等级时长。
///
/// 不带 `d_sec`/`diff_sec` 为查询模式；两者同时传入才进入上报模式。
/// 参数经 `params` 透传进 KgRequest 的 query（参与签名），与服务端接口
/// `POST /listen/timeadd?d_sec=...&diff_sec=...` 一致。
pub async fn listen_time_add(
    client: &reqwest::Client,
    session: &KgSession,
    params: &HashMap<String, String>,
) -> AppResult<Value> {
    let req = listen_time_request(session, params);
    transport::send(client, session, &req).await
}

fn listen_time_request(session: &KgSession, params: &HashMap<String, String>) -> KgRequest {
    let client_time = chrono::Utc::now().timestamp();
    let p_data = json!({ "token": session.token, "clienttime_ms": client_time });
    let p = crypto::rsa_encrypt_no_padding(&p_data.to_string(), true).to_uppercase();
    let body = json!({
        "p": p, "appid": config::APP_ID, "mid": session.mid,
        "clientver": config::CLIENT_VER, "clienttime": client_time,
        "type": "1", "uuid": "", "userid": session.userid,
        "key": signer::calc_login_key(client_time)
    });
    let mut req = KgRequest::get("/v2/get_grade_info")
        .method(reqwest::Method::POST)
        .base_url("http://userinfo.user.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default);
    for key in ["d_sec", "diff_sec"] {
        if let Some(value) = params.get(key) {
            req = req.param(key, value);
        }
    }
    req
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn listen_time_request_forwards_baseline_and_delta_as_query_params() {
        let session = KgSession::default();
        let params = HashMap::from([
            ("d_sec".to_string(), "12345".to_string()),
            ("diff_sec".to_string(), "300".to_string()),
        ]);
        let req = listen_time_request(&session, &params);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v2/get_grade_info");
        assert_eq!(req.params.get("d_sec").map(String::as_str), Some("12345"));
        assert_eq!(req.params.get("diff_sec").map(String::as_str), Some("300"));
    }

    #[test]
    fn listen_time_request_query_mode_has_no_extra_params() {
        let session = KgSession::default();
        let req = listen_time_request(&session, &HashMap::new());
        assert!(req.params.is_empty());
    }
}
