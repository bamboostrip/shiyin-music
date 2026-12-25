use serde_json::{json, Value};

use crate::error::AppResult;
use crate::kugou::{
    config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};

/// 对齐 .NET `RawFmApi.SignedBody`：
/// fm.service.kugou.com 系列接口使用 **Lite 身份**（appid=3116 / clientver=11440）、
/// `KgSigner.CalcLoginKey(clienttimeMs)`（LiteSalt）与 Default 签名；
/// mid 由 session.dfid 用 `CalcNewMid` 现算。
fn fm_signed_body(session: &KgSession, now_ms: i64, mut body: Value) -> Value {
    if let Value::Object(ref mut map) = body {
        map.insert("appid".into(), json!(config::APP_ID));
        map.insert("clienttime".into(), json!(now_ms));
        map.insert("clientver".into(), json!(config::CLIENT_VER));
        map.insert("key".into(), json!(signer::calc_login_key(now_ms)));
        map.insert("mid".into(), json!(crypto::calc_new_mid(&session.dfid)));
    }
    body
}

fn build_fm_recommend_request(session: &KgSession, now_ms: i64) -> KgRequest {
    let body = fm_signed_body(
        session,
        now_ms,
        json!({
            "rcmdsongcount": 1,
            "level": 0,
            "area_code": 1,
            "get_tracker": 1,
            "uid": 0
        }),
    );
    KgRequest::get("/v1/rcmd_list")
        .method(reqwest::Method::POST)
        .router("fm.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

pub async fn fm_recommend(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_fm_recommend_request(session, chrono::Utc::now().timestamp_millis());
    transport::send(client, session, &req).await
}

fn build_fm_songs_request(
    session: &KgSession,
    fm_ids: &str,
    fmtype: i64,
    offset: i64,
    size: i64,
    now_ms: i64,
) -> KgRequest {
    let data: Vec<Value> = fm_ids
        .split(',')
        .filter(|s| !s.trim().is_empty())
        .map(|id| {
            json!({
                "fmid": id.trim(),
                "fmtype": fmtype,
                "offset": offset,
                "size": size,
                "singername": ""
            })
        })
        .collect();

    let body = fm_signed_body(
        session,
        now_ms,
        json!({
            "area_code": 1,
            "data": data,
            "get_tracker": 1,
            "uid": session.userid
        }),
    );
    KgRequest::get("/v1/app_song_list_offset")
        .method(reqwest::Method::POST)
        .router("fm.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

pub async fn fm_songs(
    client: &reqwest::Client,
    session: &KgSession,
    fm_ids: &str,
    fmtype: i64,
    offset: i64,
    size: i64,
) -> AppResult<Value> {
    let req = build_fm_songs_request(
        session,
        fm_ids,
        fmtype,
        offset,
        size,
        chrono::Utc::now().timestamp_millis(),
    );
    transport::send(client, session, &req).await
}

fn build_fm_class_request(session: &KgSession, now_ms: i64) -> KgRequest {
    let body = fm_signed_body(
        session,
        now_ms,
        json!({
            "kguid": session.userid,
            "platform": "android",
            "uid": session.userid,
            "get_tracker": 1
        }),
    );
    KgRequest::get("/v1/class_fm_song")
        .method(reqwest::Method::POST)
        .router("fm.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

pub async fn fm_class(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let req = build_fm_class_request(session, chrono::Utc::now().timestamp_millis());
    transport::send(client, session, &req).await
}

fn build_fm_image_request(session: &KgSession, fm_ids: &str, now_ms: i64) -> KgRequest {
    let data: Vec<Value> = fm_ids
        .split(',')
        .filter(|s| !s.trim().is_empty())
        .map(|id| {
            json!({
                "fields": "imgUrl100,imgUrl50",
                "fmid": id.trim(),
                "fmtype": 2
            })
        })
        .collect();

    let body = fm_signed_body(
        session,
        now_ms,
        json!({
            "data": data,
            "dfid": session.dfid
        }),
    );
    KgRequest::get("/v1/fm_info")
        .method(reqwest::Method::POST)
        .router("fm.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

pub async fn fm_image(
    client: &reqwest::Client,
    session: &KgSession,
    fm_ids: &str,
) -> AppResult<Value> {
    let req = build_fm_image_request(session, fm_ids, chrono::Utc::now().timestamp_millis());
    transport::send(client, session, &req).await
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW_MS: i64 = 1_700_000_000_000;

    fn test_session() -> KgSession {
        KgSession {
            userid: "10086".into(),
            dfid: "dfid-abc".into(),
            ..Default::default()
        }
    }

    fn assert_lite_signed_body(body: &Value, session: &KgSession) {
        // .NET RawFmApi.SignedBody：Lite 身份 + CalcLoginKey(now) + CalcNewMid(dfid)。
        assert_eq!(body["appid"], json!(config::APP_ID));
        assert!(body["appid"].is_string());
        assert_eq!(body["clientver"], json!(config::CLIENT_VER));
        assert!(body["clientver"].is_string());
        assert_eq!(body["appid"], json!("3116"));
        assert_eq!(body["clientver"], json!("11440"));
        assert_eq!(body["clienttime"], json!(NOW_MS));
        assert_eq!(body["key"], json!(signer::calc_login_key(NOW_MS)));
        assert_ne!(
            body["key"],
            json!(signer::calc_official_key(NOW_MS)),
            "不得使用 OfficialAndroid 身份 key"
        );
        assert_eq!(body["mid"], json!(crypto::calc_new_mid(&session.dfid)));
    }

    #[test]
    fn fm_recommend_request_matches_dotnet() {
        let session = test_session();
        let req = build_fm_recommend_request(&session, NOW_MS);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v1/rcmd_list");
        assert_eq!(req.specific_router.as_deref(), Some("fm.service.kugou.com"));
        assert!(req.base_url.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.params.is_empty());
        let body = req.body.as_ref().unwrap();
        assert_lite_signed_body(body, &session);
        assert_eq!(body["rcmdsongcount"], json!(1));
        assert_eq!(body["level"], json!(0));
        assert_eq!(body["area_code"], json!(1));
        assert_eq!(body["get_tracker"], json!(1));
        assert_eq!(body["uid"], json!(0));
    }

    #[test]
    fn fm_songs_request_matches_dotnet() {
        let session = test_session();
        let req = build_fm_songs_request(&session, " 111, ,222 ", 2, -1, 20, NOW_MS);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v1/app_song_list_offset");
        assert_eq!(req.specific_router.as_deref(), Some("fm.service.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.params.is_empty());
        let body = req.body.as_ref().unwrap();
        assert_lite_signed_body(body, &session);
        assert_eq!(body["area_code"], json!(1));
        assert_eq!(body["get_tracker"], json!(1));
        assert_eq!(body["uid"], json!("10086"));
        assert!(body["uid"].is_string());
        assert_eq!(
            body["data"],
            json!([
                { "fmid": "111", "fmtype": 2, "offset": -1, "size": 20, "singername": "" },
                { "fmid": "222", "fmtype": 2, "offset": -1, "size": 20, "singername": "" }
            ])
        );
    }

    #[test]
    fn fm_class_request_matches_dotnet() {
        let session = test_session();
        let req = build_fm_class_request(&session, NOW_MS);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v1/class_fm_song");
        assert_eq!(req.specific_router.as_deref(), Some("fm.service.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::Default);
        let body = req.body.as_ref().unwrap();
        assert_lite_signed_body(body, &session);
        assert_eq!(body["kguid"], json!("10086"));
        assert_eq!(body["platform"], json!("android"));
        assert_eq!(body["uid"], json!("10086"));
        assert_eq!(body["get_tracker"], json!(1));
    }

    #[test]
    fn fm_image_request_matches_dotnet() {
        let session = test_session();
        let req = build_fm_image_request(&session, "333,444", NOW_MS);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v1/fm_info");
        assert_eq!(req.specific_router.as_deref(), Some("fm.service.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::Default);
        let body = req.body.as_ref().unwrap();
        assert_lite_signed_body(body, &session);
        assert_eq!(body["dfid"], json!("dfid-abc"));
        assert_eq!(
            body["data"],
            json!([
                { "fields": "imgUrl100,imgUrl50", "fmid": "333", "fmtype": 2 },
                { "fields": "imgUrl100,imgUrl50", "fmid": "444", "fmtype": 2 }
            ])
        );
    }
}
