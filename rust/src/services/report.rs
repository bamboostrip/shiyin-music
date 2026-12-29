//! 上报 / 云端播放历史 / 听歌排行 / 听歌等级（grade info）服务层。
//!
//! 对齐 .NET 参考仓库：RawReportApi / RawUserApi / ReportClient / UserClient /
//! YouthPlayHistoryUploadParser。CSCC 真实播放事件上报的实现放在同目录 cscc.rs，
//! 本模块通过 report_listen_event 暴露同名入口。

use std::collections::{HashMap, HashSet};

use serde_json::{json, Map, Value};

use crate::error::{AppError, AppResult};
use crate::kugou::{
    config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};
use crate::services::cscc;

/// 概念版云端听歌历史单批上限（对齐 .NET YouthPlayHistoryMaxBatchSize）。
const YOUTH_PLAY_HISTORY_MAX_BATCH_SIZE: usize = 100;

/// 登录校验（对齐 .NET ReportClient.IsLoggedIn / UserClient.IsLoggedIn）。
fn require_login(session: &KgSession) -> AppResult<()> {
    if !session.is_logged_in() {
        return Err(AppError::Unauthorized("此接口需要登录".into()));
    }
    Ok(())
}

// ===== 设备身份解析 =====

/// ReportClient.ResolveDeviceIdentity 的解析结果。
pub(crate) struct DeviceIdentity {
    pub mid: String,
    pub uuid: String,
    pub dfid: String,
    pub device_model: String,
}

/// dfid / mid 解析（对齐 ReportClient.ResolveDeviceIdentity 与 UserClient 的
/// GetYouthPlayHistoryAsync / GetYouthListenRankAsync 等）：
/// - dfid 空白 → "-"；
/// - mid 空白或 "-" → CalcNewMid(dfid)，否则保留 session.mid。
fn resolve_mid_dfid(session: &KgSession) -> (String, String) {
    let dfid = if session.dfid.trim().is_empty() {
        "-".to_string()
    } else {
        session.dfid.clone()
    };
    let mid = if session.mid.trim().is_empty() || session.mid == "-" {
        crypto::calc_new_mid(&dfid)
    } else {
        session.mid.clone()
    };
    (mid, dfid)
}

/// 对齐 .NET ReportClient.ResolveDeviceIdentity：
/// - dfid = session.dfid（空白则 "-"）；
/// - mid = session.mid（空白或 "-" 则 CalcNewMid(dfid)）；
/// - uuid = Normalize(session.uuid) ?? Normalize(session.install_guid)
///   ?? (uuid 非空白且 != "-" ? uuid : install_guid 非空白 ? install_guid : "-")；
/// - device_model = install_dev 非空白 ? install_dev : "KuGouMusicApi"。
pub(crate) fn resolve_device_identity(session: &KgSession) -> DeviceIdentity {
    let (mid, dfid) = resolve_mid_dfid(session);
    let uuid = cscc::normalize_uuid(Some(&session.uuid))
        .or_else(|| cscc::normalize_uuid(Some(&session.install_guid)))
        .unwrap_or_else(|| {
            if !session.uuid.trim().is_empty() && session.uuid != "-" {
                session.uuid.clone()
            } else if !session.install_guid.trim().is_empty() {
                session.install_guid.clone()
            } else {
                "-".to_string()
            }
        });
    let device_model = if session.install_dev.trim().is_empty() {
        "KuGouMusicApi".to_string()
    } else {
        session.install_dev.clone()
    };
    DeviceIdentity {
        mid,
        uuid,
        dfid,
        device_model,
    }
}

// ===== 旧版播放历史 / 最近播放 =====

/// 旧版播放历史上传（POST /playhistory/v1/upload_songs，对齐
/// RawReportApi.UploadPlayHistoryAsync + ReportClient.UploadPlayHistoryAsync）。
pub async fn upload_play_history(
    client: &reqwest::Client,
    session: &KgSession,
    mix_song_id: i64,
    timestamp: Option<i64>,
    play_count: i64,
) -> AppResult<Value> {
    require_login(session)?;
    let body = json!({
        // 对齐 .NET RawReportApi.UploadPlayHistoryAsync：单条上传 pc 至少为 1（Math.Max(1, playCount)）
        "songs": [{ "mxid": mix_song_id, "op": 1, "ot": timestamp.filter(|t| *t > 0).unwrap_or_else(|| chrono::Utc::now().timestamp()), "pc": play_count.max(1) }],
        "token": session.token, "userid": session.userid
    });
    let req = KgRequest::get("/playhistory/v1/upload_songs")
        .method(reqwest::Method::POST)
        .param("plat", "3")
        .json_body(body)
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

/// 最近播放列表（POST /playque/devque/v1/get_latest_songs，对齐
/// RawReportApi.GetLatestSongsAsync + ReportClient.GetLatestSongsAsync）。
pub async fn latest_songs(
    client: &reqwest::Client,
    session: &KgSession,
    pagesize: i64,
) -> AppResult<Value> {
    require_login(session)?;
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

// ===== 听歌等级（/v2/get_grade_info）=====

/// 查询 / 上报听歌等级与累计时长（对齐 .NET ReportClient.AddListenTimeAsync →
/// RawReportApi.SendGradeInfoRequestAsync）。
///
/// params 中 d_sec 与 diff_sec 同时存在且均可解析为整数时进入上报模式
/// （y_type / m_type 可选，默认 0）；否则为查询模式。
pub async fn listen_time_add(
    client: &reqwest::Client,
    session: &KgSession,
    params: &HashMap<String, String>,
) -> AppResult<Value> {
    require_login(session)?;
    let client_time = chrono::Utc::now().timestamp();
    let t_hash = format!("{:07x}", rand::random_range(0..0x1000_0000u32));
    let req = build_grade_info_request(session, params, client_time, &t_hash);
    transport::send(client, session, &req).await
}

enum GradeInfoMode {
    Query,
    Report {
        d_sec: i64,
        diff_sec: i64,
        y_type: i64,
        m_type: i64,
    },
}

fn parse_optional_i64(params: &HashMap<String, String>, key: &str) -> i64 {
    params
        .get(key)
        .and_then(|value| value.trim().parse::<i64>().ok())
        .unwrap_or(0)
}

fn parse_grade_info_mode(params: &HashMap<String, String>) -> GradeInfoMode {
    let d_sec = params
        .get("d_sec")
        .and_then(|value| value.trim().parse::<i64>().ok());
    let diff_sec = params
        .get("diff_sec")
        .and_then(|value| value.trim().parse::<i64>().ok());
    match (d_sec, diff_sec) {
        (Some(d_sec), Some(diff_sec)) => GradeInfoMode::Report {
            d_sec,
            diff_sec,
            y_type: parse_optional_i64(params, "y_type"),
            m_type: parse_optional_i64(params, "m_type"),
        },
        _ => GradeInfoMode::Query,
    }
}

/// 上报模式 p 明文：{"token":"...","md5":"..."}（键顺序 token 在前，
/// token 经 serde_json 正确转义）。
fn build_grade_info_report_payload(token: &str, md5: &str) -> String {
    format!("{{\"token\":{},\"md5\":{}}}", json!(token), json!(md5))
}

/// 查询模式 p 明文：{"clienttime":<clientTime>,"userid":<uid>}。
fn build_grade_info_query_payload(client_time: i64, uid: i64) -> String {
    format!("{{\"clienttime\":{client_time},\"userid\":{uid}}}")
}

/// 构造 /v2/get_grade_info 请求（纯函数，便于单测）。
fn build_grade_info_request(
    session: &KgSession,
    params: &HashMap<String, String>,
    client_time: i64,
    t_hash: &str,
) -> KgRequest {
    let DeviceIdentity {
        mid, uuid, dfid, ..
    } = resolve_device_identity(session);
    let uid = session.userid.trim().parse::<i64>().unwrap_or(0);
    let resolved_uuid = if uuid.trim().is_empty() {
        "-".to_string()
    } else {
        uuid
    };
    let resolved_dfid = if dfid.trim().is_empty() {
        "-".to_string()
    } else {
        dfid
    };

    let mut body = Map::new();
    body.insert("mid".to_string(), Value::String(mid.clone()));
    body.insert("type".to_string(), json!(1));
    body.insert("uuid".to_string(), Value::String(resolved_uuid));
    body.insert("userid".to_string(), json!(uid));

    let p = match parse_grade_info_mode(params) {
        GradeInfoMode::Report {
            d_sec,
            diff_sec,
            y_type,
            m_type,
        } => {
            let md5 = crypto::md5_str(&format!("{d_sec}{diff_sec}{y_type}{m_type}"));
            let payload = build_grade_info_report_payload(&session.token, &md5);
            let p = crypto::rsa_encrypt_no_padding(&payload, true).to_uppercase();
            body.insert("d_sec".to_string(), json!(d_sec));
            body.insert("diff_sec".to_string(), json!(diff_sec));
            body.insert("y_type".to_string(), json!(y_type));
            body.insert("m_type".to_string(), json!(m_type));
            p
        }
        GradeInfoMode::Query => {
            let payload = build_grade_info_query_payload(client_time, uid);
            crypto::rsa_encrypt_no_padding(&payload, true).to_uppercase()
        }
    };

    body.insert("p".to_string(), Value::String(p));
    body.insert(
        "appid".to_string(),
        Value::String(config::APP_ID.to_string()),
    );
    body.insert(
        "clientver".to_string(),
        Value::String(config::GRADE_INFO_CLIENT_VER.to_string()),
    );
    body.insert("clienttime".to_string(), json!(client_time));
    body.insert(
        "key".to_string(),
        Value::String(signer::calc_login_key_with_ver(
            client_time,
            config::GRADE_INFO_CLIENT_VER,
        )),
    );

    let user_agent = format!(
        "Android15-1070-{}-201-0-get_user_grade_info-wifi",
        config::GRADE_INFO_CLIENT_VER
    );
    let mut req = KgRequest::get("/v2/get_grade_info")
        .method(reqwest::Method::POST)
        .base_url("http://userinfo.user.kugou.com")
        .param("dfid", resolved_dfid.as_str())
        .json_body(Value::Object(body))
        .clear_default_params()
        .not_signature()
        .signature_type(SignatureType::None)
        .custom_header("User-Agent", user_agent)
        .custom_header("mid", mid)
        .custom_header("dfid", resolved_dfid.as_str())
        .custom_header("KG-THash", t_hash)
        .custom_header("KG-Rec", "1")
        .custom_header("KG-RC", "1");
    req.content_type = "text/plain; charset=ISO-8859-1".to_string();
    req
}

// ===== 概念版云端听歌历史：拉取 =====

/// 概念版听歌历史拉取（GET /playhistory/youth/v1/get_songs，对齐
/// UserClient.GetYouthPlayHistoryAsync → RawUserApi.GetYouthPlayHistoryAsync）。
pub async fn youth_play_history(
    client: &reqwest::Client,
    session: &KgSession,
    bp: Option<&str>,
    device_type: i64,
) -> AppResult<Value> {
    require_login(session)?;
    let now = chrono::Utc::now().timestamp();
    let req = build_youth_play_history_request(session, bp, device_type, now);
    transport::send(client, session, &req).await
}

fn build_youth_play_history_request(
    session: &KgSession,
    bp: Option<&str>,
    device_type: i64,
    client_time: i64,
) -> KgRequest {
    let (mid, dfid) = resolve_mid_dfid(session);
    let user_agent = format!(
        "Android16-1070-{}-130-0-HistoryFetchProtocol",
        config::CONCEPT_CLIENT_VER
    );
    let mut req = KgRequest::get("/playhistory/youth/v1/get_songs")
        .base_url("https://gateway.kugou.com")
        .param("dfid", dfid.as_str())
        .param("appid", config::APP_ID)
        .param("mid", mid.as_str())
        .param("clientver", config::CONCEPT_CLIENT_VER)
        .param("type", device_type.to_string())
        .param("clienttime", client_time.to_string())
        .param("userid", session.userid.as_str())
        .param("uuid", "-")
        .param("token", session.token.as_str())
        .clear_default_params()
        .signature_type(SignatureType::Default)
        .custom_header("User-Agent", user_agent)
        .custom_header("mid", mid)
        .custom_header("dfid", dfid);
    if let Some(bp) = bp.filter(|value| !value.trim().is_empty()) {
        req = req.param("bp", bp);
    }
    req
}

// ===== 概念版云端听歌历史：上传 / 删除 =====

/// 概念版云端听歌历史单条上传 / 删除条目（对齐 .NET PlayHistoryUploadEntry）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PlayHistoryUploadEntry {
    pub mix_song_id: i64,
    pub played_at_unix_seconds: i64,
    pub play_count: i64,
    pub operation: i64,
}

/// YouthPlayHistoryUploadResult 的 camelCase JSON 输出。
fn youth_upload_result_json(
    accepted: bool,
    next_cursor: Option<&str>,
    uploaded_mix_song_ids: &[i64],
    failed_mix_song_ids: &[i64],
    error_message: Option<&str>,
    raw: Option<&Value>,
) -> Value {
    json!({
        "accepted": accepted,
        "nextCursor": next_cursor,
        "uploadedMixSongIds": uploaded_mix_song_ids,
        "failedMixSongIds": failed_mix_song_ids,
        "errorMessage": error_message,
        "raw": raw,
    })
}

/// 规范化待上传条目：跳过 mxid <= 0；op 仅接受 0/1（其余归 1）；ot <= 0 用当前秒；
/// pc 下限 0。
fn normalize_youth_upload_entries(
    entries: &[PlayHistoryUploadEntry],
    fallback_now: i64,
) -> Vec<PlayHistoryUploadEntry> {
    entries
        .iter()
        .filter(|entry| entry.mix_song_id > 0)
        .map(|entry| PlayHistoryUploadEntry {
            mix_song_id: entry.mix_song_id,
            played_at_unix_seconds: if entry.played_at_unix_seconds > 0 {
                entry.played_at_unix_seconds
            } else {
                fallback_now
            },
            play_count: entry.play_count.max(0),
            operation: if entry.operation == 0 || entry.operation == 1 {
                entry.operation
            } else {
                1
            },
        })
        .collect()
}

struct YouthUploadParseResult {
    accepted: bool,
    next_cursor: Option<String>,
    uploaded_mix_song_ids: Vec<i64>,
    failed_mix_song_ids: Vec<i64>,
    error_message: Option<String>,
}

/// 与 .NET YouthPlayHistoryUploadParser.ReadNullableInt 等价（Number 须可转 i32，
/// String 先 trim 再按 i32 解析）。
fn read_nullable_int(obj: &Map<String, Value>, key: &str) -> Option<i64> {
    match obj.get(key)? {
        Value::Number(number) => number
            .as_i64()
            .and_then(|value| i32::try_from(value).ok())
            .map(i64::from),
        Value::String(text) => text.trim().parse::<i32>().ok().map(i64::from),
        _ => None,
    }
}

/// ReadString：仅接受 JSON 字符串并 trim（空串保留为 Some("")）。
fn read_string_trimmed(obj: &Map<String, Value>, key: &str) -> Option<String> {
    obj.get(key)
        .and_then(Value::as_str)
        .map(|text| text.trim().to_string())
}

/// YouthPlayHistoryUploadParser.PickMessage：首个非空白字符串。
fn pick_youth_message(obj: &Map<String, Value>) -> Option<String> {
    for key in [
        "error_message",
        "err_message",
        "error",
        "message",
        "msg",
        "errmsg",
    ] {
        if let Some(value) = read_string_trimmed(obj, key).filter(|text| !text.trim().is_empty()) {
            return Some(value);
        }
    }
    None
}

/// ExtractMixSongId：数字 / 数字字符串直接取值；对象按固定 key 顺序递归查找。
fn extract_mix_song_id(elem: &Value) -> i64 {
    match elem {
        Value::Number(number) => number.as_i64().filter(|value| *value > 0).unwrap_or(0),
        Value::String(text) => text
            .trim()
            .parse::<i64>()
            .ok()
            .filter(|value| *value > 0)
            .unwrap_or(0),
        Value::Object(map) => {
            for key in [
                "mxid",
                "mixid",
                "mix_song_id",
                "album_audio_id",
                "audio_id",
                "id",
            ] {
                if let Some(prop) = map.get(key) {
                    let nested = extract_mix_song_id(prop);
                    if nested > 0 {
                        return nested;
                    }
                }
            }
            0
        }
        _ => 0,
    }
}

/// IsItemFailure：布尔标志 → 错误码 → result/status → 非空非 "0" message。
fn is_youth_upload_item_failure(record: &Map<String, Value>) -> bool {
    for flag_key in ["success", "ok", "accepted"] {
        match record.get(flag_key) {
            Some(Value::Bool(false)) => return true,
            Some(Value::Bool(true)) => return false,
            _ => {}
        }
    }

    let code = read_nullable_int(record, "error_code")
        .or_else(|| read_nullable_int(record, "err_code"))
        .or_else(|| read_nullable_int(record, "errcode"))
        .or_else(|| read_nullable_int(record, "code"));
    if code.is_some_and(|value| value != 0) {
        return true;
    }

    for status_key in ["result", "status"] {
        let Some(value) = read_nullable_int(record, status_key) else {
            continue;
        };
        if value == 0 || value >= 400 {
            return true;
        }
        if value == 1 || value == 200 {
            return false;
        }
    }

    pick_youth_message(record).is_some_and(|message| !message.trim().is_empty() && message != "0")
}

/// 等价 .NET YouthPlayHistoryUploadParser.Parse（raw 由调用方从响应持有）。
fn parse_youth_upload_response(
    root: &Value,
    expected_mix_song_ids: &[i64],
    require_per_item_confirmation: bool,
) -> YouthUploadParseResult {
    let Some(root_obj) = root.as_object() else {
        return YouthUploadParseResult {
            accepted: false,
            next_cursor: None,
            uploaded_mix_song_ids: Vec::new(),
            failed_mix_song_ids: expected_mix_song_ids.to_vec(),
            error_message: Some("上游响应格式无效".to_string()),
        };
    };

    let status = read_nullable_int(root_obj, "status");
    let error_code = read_nullable_int(root_obj, "error_code")
        .or_else(|| read_nullable_int(root_obj, "err_code"))
        .or_else(|| read_nullable_int(root_obj, "errcode"));
    let error_message = pick_youth_message(root_obj);
    if status.is_some_and(|value| value != 1 && value != 200)
        || error_code.is_some_and(|value| value != 0)
    {
        let message = error_message.unwrap_or_else(|| {
            format!(
                "上传失败 (status={}, error_code={})",
                status.map(|value| value.to_string()).unwrap_or_default(),
                error_code
                    .map(|value| value.to_string())
                    .unwrap_or_default()
            )
        });
        return YouthUploadParseResult {
            accepted: false,
            next_cursor: None,
            uploaded_mix_song_ids: Vec::new(),
            failed_mix_song_ids: expected_mix_song_ids.to_vec(),
            error_message: Some(message),
        };
    }

    let data_obj = root_obj
        .get("data")
        .and_then(Value::as_object)
        .unwrap_or(root_obj);
    let next_cursor = read_string_trimmed(data_obj, "bp");

    let mut requested: Vec<i64> = Vec::with_capacity(expected_mix_song_ids.len());
    let mut requested_set: HashSet<i64> = HashSet::new();
    for &id in expected_mix_song_ids {
        if id > 0 && requested_set.insert(id) {
            requested.push(id);
        }
    }
    if requested.is_empty() {
        return YouthUploadParseResult {
            accepted: true,
            next_cursor,
            uploaded_mix_song_ids: Vec::new(),
            failed_mix_song_ids: Vec::new(),
            error_message: None,
        };
    }

    let uploaded_prop = data_obj
        .get("uploaded_mix_ids")
        .filter(|value| value.is_array());
    let result_prop = data_obj
        .get("upload_result")
        .filter(|value| value.is_array());
    if uploaded_prop.is_none() && result_prop.is_none() {
        if require_per_item_confirmation {
            let message = error_message.unwrap_or_else(|| "上游未返回逐条确认结果".to_string());
            return YouthUploadParseResult {
                accepted: false,
                next_cursor,
                uploaded_mix_song_ids: Vec::new(),
                failed_mix_song_ids: requested,
                error_message: Some(message),
            };
        }
        return YouthUploadParseResult {
            accepted: true,
            next_cursor,
            uploaded_mix_song_ids: requested,
            failed_mix_song_ids: Vec::new(),
            error_message: None,
        };
    }

    let mut accepted_set: HashSet<i64> = HashSet::new();
    let mut failed_map: HashMap<i64, Option<String>> = HashMap::new();

    if let Some(items) = uploaded_prop.and_then(Value::as_array) {
        for elem in items {
            let id = extract_mix_song_id(elem);
            if id > 0 {
                accepted_set.insert(id);
            }
        }
    }

    if let Some(items) = result_prop.and_then(Value::as_array) {
        for elem in items {
            let Some(record) = elem.as_object() else {
                let id = extract_mix_song_id(elem);
                if id > 0 {
                    accepted_set.insert(id);
                }
                continue;
            };
            let id_from_obj = extract_mix_song_id(elem);
            if is_youth_upload_item_failure(record) {
                if id_from_obj > 0 {
                    failed_map.insert(id_from_obj, pick_youth_message(record));
                    accepted_set.remove(&id_from_obj);
                }
                continue;
            }
            if id_from_obj > 0 && !failed_map.contains_key(&id_from_obj) {
                accepted_set.insert(id_from_obj);
            }
        }
    }

    let mut uploaded_ids: Vec<i64> = Vec::with_capacity(requested.len());
    let mut failed_ids: Vec<i64> = Vec::new();
    let mut first_failure_msg: Option<String> = None;
    for id in requested {
        if accepted_set.contains(&id) && !failed_map.contains_key(&id) {
            uploaded_ids.push(id);
        } else {
            failed_ids.push(id);
            if first_failure_msg.is_none() {
                if let Some(Some(message)) = failed_map.get(&id) {
                    if !message.trim().is_empty() {
                        first_failure_msg = Some(message.clone());
                    }
                }
            }
        }
    }

    let all_accepted = failed_ids.is_empty();
    let message = if all_accepted {
        None
    } else {
        Some(
            first_failure_msg
                .or(error_message)
                .unwrap_or_else(|| "部分曲目未获云端确认".to_string()),
        )
    };
    YouthUploadParseResult {
        accepted: all_accepted,
        next_cursor,
        uploaded_mix_song_ids: uploaded_ids,
        failed_mix_song_ids: failed_ids,
        error_message: message,
    }
}

fn build_youth_upload_request(
    token: &str,
    uid: i64,
    mid: &str,
    dfid: &str,
    batch: &[PlayHistoryUploadEntry],
    device_type: i64,
    client_time: i64,
) -> KgRequest {
    let songs: Vec<Value> = batch
        .iter()
        .map(|item| {
            json!({
                "mxid": item.mix_song_id,
                "ot": item.played_at_unix_seconds,
                "pc": item.play_count,
                "op": item.operation,
            })
        })
        .collect();
    let body = json!({
        "songs": songs,
        "userid": uid,
        "token": token,
        "type": device_type,
    });
    let user_agent = format!(
        "Android16-1070-{}-130-0-HistoryCloudUploadSongsProtocol",
        config::CONCEPT_CLIENT_VER
    );
    let mut req = KgRequest::get("/playhistory/youth/v1/upload_songs")
        .method(reqwest::Method::POST)
        .base_url("https://gateway.kugou.com")
        .param("dfid", dfid)
        .param("appid", config::APP_ID)
        .param("mid", mid)
        .param("clientver", config::CONCEPT_CLIENT_VER)
        .param("clienttime", client_time.to_string())
        .param("uuid", "-")
        .json_body(body)
        .clear_default_params()
        .signature_type(SignatureType::Default)
        .custom_header("User-Agent", user_agent)
        .custom_header("mid", mid)
        .custom_header("dfid", dfid);
    req.content_type = "application/json; charset=utf-8".to_string();
    req
}

/// 概念版云端听歌历史上传 / 删除（POST /playhistory/youth/v1/upload_songs，
/// 对齐 RawReportApi.UploadYouthPlayHistoryAsync + YouthPlayHistoryUploadParser）。
///
/// 校验失败 / 部分失败均以结果 JSON 返回；仅传输层失败（网络 / 非 2xx）向上抛 Err。
pub async fn upload_youth_play_history(
    client: &reqwest::Client,
    session: &KgSession,
    entries: &[PlayHistoryUploadEntry],
    device_type: i64,
    require_per_item_confirmation: bool,
) -> AppResult<Value> {
    let uid = session
        .userid
        .trim()
        .parse::<i64>()
        .ok()
        .filter(|value| *value > 0);
    let Some(uid) = uid.filter(|_| !session.token.trim().is_empty()) else {
        return Ok(youth_upload_result_json(
            false,
            None,
            &[],
            &[],
            Some("缺少有效的 userid / token。"),
            None,
        ));
    };

    if device_type < 0 {
        return Ok(youth_upload_result_json(
            false,
            None,
            &[],
            &[],
            Some("deviceType 必须是非负整数。"),
            None,
        ));
    }

    let fallback_now = chrono::Utc::now().timestamp();
    let normalized = normalize_youth_upload_entries(entries, fallback_now);
    if normalized.is_empty() {
        return Ok(youth_upload_result_json(
            false,
            None,
            &[],
            &[],
            Some("缺少有效的听歌记录（mxid 必须为正整数）。"),
            None,
        ));
    }

    let identity = resolve_device_identity(session);
    let mid = identity.mid;
    let dfid = identity.dfid;

    let mut uploaded_ids: Vec<i64> = Vec::with_capacity(normalized.len());
    let mut failed_ids: Vec<i64> = Vec::new();
    let mut next_cursor: Option<String> = None;
    let mut first_error: Option<String> = None;
    let mut last_raw: Option<Value> = None;

    let mut offset = 0usize;
    while offset < normalized.len() {
        let count = YOUTH_PLAY_HISTORY_MAX_BATCH_SIZE.min(normalized.len() - offset);
        let batch = &normalized[offset..offset + count];
        let expected_ids: Vec<i64> = batch.iter().map(|item| item.mix_song_id).collect();
        let now = chrono::Utc::now().timestamp();
        let req =
            build_youth_upload_request(&session.token, uid, &mid, &dfid, batch, device_type, now);
        let response = transport::send(client, session, &req).await?;
        last_raw = Some(response.clone());

        let batch_result =
            parse_youth_upload_response(&response, &expected_ids, require_per_item_confirmation);
        if let Some(cursor) = batch_result
            .next_cursor
            .as_deref()
            .filter(|cursor| !cursor.trim().is_empty())
        {
            next_cursor = Some(cursor.to_string());
        }
        uploaded_ids.extend(batch_result.uploaded_mix_song_ids.iter().copied());
        failed_ids.extend(batch_result.failed_mix_song_ids.iter().copied());
        if !batch_result.accepted && first_error.is_none() {
            first_error = batch_result.error_message.clone();
        }

        // 若整批业务被上游拒绝（且没有任何条目被确认），后续批次停止发送以免断点乱序。
        if !batch_result.accepted && batch_result.uploaded_mix_song_ids.is_empty() {
            failed_ids.extend(
                normalized[offset + count..]
                    .iter()
                    .map(|item| item.mix_song_id),
            );
            break;
        }
        offset += count;
    }

    let all_accepted = failed_ids.is_empty() && !uploaded_ids.is_empty();
    Ok(youth_upload_result_json(
        all_accepted,
        next_cursor.as_deref(),
        &uploaded_ids,
        &failed_ids,
        first_error.as_deref(),
        last_raw.as_ref(),
    ))
}

/// 概念版云端播放历史单条上传（起播即报，对齐
/// ReportClient.UploadYouthPlayHistoryAsync）。
///
/// 单条 upload_songs 实测只返回 status/error_code/bp，不带逐条确认列表；
/// status=1 且 error_code=0 即视为操作成功（业务失败仍由两者判定）。
pub async fn upload_youth_play_history_single(
    client: &reqwest::Client,
    session: &KgSession,
    mix_song_id: i64,
    played_at_unix_seconds: Option<i64>,
    play_count: i64,
    operation: i64,
    device_type: i64,
) -> AppResult<Value> {
    if !session.is_logged_in() || mix_song_id <= 0 {
        let failed_ids: Vec<i64> = if mix_song_id > 0 {
            vec![mix_song_id]
        } else {
            Vec::new()
        };
        return Ok(youth_upload_result_json(
            false,
            None,
            &[],
            &failed_ids,
            Some("未登录或曲目 ID 无效。"),
            None,
        ));
    }
    let ot = played_at_unix_seconds.unwrap_or_else(|| chrono::Utc::now().timestamp());
    let entry = PlayHistoryUploadEntry {
        mix_song_id,
        played_at_unix_seconds: ot,
        play_count: play_count.max(0),
        operation,
    };
    upload_youth_play_history(
        client,
        session,
        &[entry],
        device_type,
        false,
    )
    .await
}

// ===== 概念版听歌排行（v3）=====

/// 概念版听歌排行列表（POST listenservice.kugou.com/v3/get_list，
/// list_type：0=最近一周榜，1=累计总榜）。
pub async fn youth_listen_rank(
    client: &reqwest::Client,
    session: &KgSession,
    list_type: i64,
) -> AppResult<Value> {
    require_login(session)?;
    let now = chrono::Utc::now().timestamp();
    let req = build_youth_listen_rank_request(session, "/v3/get_list", list_type, now);
    transport::send(client, session, &req).await
}

/// 概念版听歌排行总数与顶部封面（POST listenservice.kugou.com/v3/get_listen_total，
/// list_type 固定 1）。
pub async fn youth_listen_rank_total(
    client: &reqwest::Client,
    session: &KgSession,
) -> AppResult<Value> {
    require_login(session)?;
    let now = chrono::Utc::now().timestamp();
    let req = build_youth_listen_rank_request(session, "/v3/get_listen_total", 1, now);
    transport::send(client, session, &req).await
}

fn build_youth_listen_rank_request(
    session: &KgSession,
    path: &str,
    list_type: i64,
    client_time: i64,
) -> KgRequest {
    let (mid, dfid) = resolve_mid_dfid(session);
    let uid = session.userid.trim().parse::<i64>().unwrap_or(0);
    let p_payload = format!(
        "{{\"clienttime\":{},\"token\":{}}}",
        client_time,
        json!(session.token)
    );
    let p = crypto::rsa_encrypt_no_padding(&p_payload, true).to_uppercase();
    let body = json!({
        "userid": uid,
        "t_userid": uid,
        "p": p,
        "area_code": "1",
        "list_type": list_type,
        "cover": 2,
        "concept": "1",
    });
    let user_agent = format!(
        "Android16-1070-{}-130-0-RecentPlayRankProtocol",
        config::CONCEPT_CLIENT_VER
    );
    let mut req = KgRequest::get(path)
        .method(reqwest::Method::POST)
        .base_url("https://listenservice.kugou.com")
        .param("dfid", dfid.as_str())
        .param("appid", config::APP_ID)
        .param("mid", mid.as_str())
        .param("clientver", config::CONCEPT_CLIENT_VER)
        .param("plat", "1070")
        .param("clienttime", client_time.to_string())
        .param("uuid", "-")
        .json_body(body)
        .clear_default_params()
        .signature_type(SignatureType::Default)
        .custom_header("User-Agent", user_agent)
        .custom_header("mid", mid)
        .custom_header("dfid", dfid)
        .custom_header("KG-RC", "1")
        .custom_header("KG-Rec", "1")
        .custom_header("KG-FAKE", uid.to_string());
    req.content_type = "application/json; charset=utf-8".to_string();
    req
}

// ===== CSCC 真实播放事件上报（实现见 cscc.rs）=====

/// CSCC lite 真实播放事件上报（start / end，对齐 ReportClient.ReportListenEventAsync）。
/// 未登录 / 校验失败 / 上游失败均以结果 JSON 返回（不抛 Err）。
pub async fn report_listen_event(
    client: &reqwest::Client,
    session: &KgSession,
    event_type: &str,
    mix_song_id: i64,
    duration_ms: Option<i64>,
    state: &str,
) -> AppResult<Value> {
    cscc::report_listen_event(client, session, event_type, mix_song_id, duration_ms, state).await
}

#[cfg(test)]
mod tests {
    use super::*;

    fn session_fixture() -> KgSession {
        KgSession {
            userid: "123456".into(),
            token: "tok-value".into(),
            dfid: "0123456789abcdef0123456789abcdef".into(),
            mid: "12345678901234567890123456789012".into(),
            uuid: "11111111-2222-3333-4444-555555555555".into(),
            install_guid: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa".into(),
            install_dev: "Pixel 8".into(),
            ..KgSession::default()
        }
    }

    fn parse_upload(root: Value, expected: &[i64], require: bool) -> YouthUploadParseResult {
        parse_youth_upload_response(&root, expected, require)
    }

    // ===== 登录校验 / 设备身份 =====

    #[test]
    fn require_login_rejects_anonymous_session() {
        let err = require_login(&KgSession::default()).unwrap_err();
        assert!(matches!(err, AppError::Unauthorized(_)));
        assert_eq!(err.to_string(), "Unauthorized: 此接口需要登录");

        let mut logged_in = KgSession::default();
        logged_in.update_auth("123", "tok", "0", "", "");
        assert!(require_login(&logged_in).is_ok());

        // 有 userid 但 token 为空 → 未登录
        let no_token = KgSession {
            userid: "123".into(),
            token: String::new(),
            ..KgSession::default()
        };
        assert!(require_login(&no_token).is_err());
        // userid 为 "0" → 未登录
        let zero_uid = KgSession {
            userid: "0".into(),
            token: "tok".into(),
            ..KgSession::default()
        };
        assert!(require_login(&zero_uid).is_err());
    }

    #[test]
    fn resolve_device_identity_matches_report_client() {
        // 默认 session：dfid/mid/uuid 均为 "-"，install_guid 为空
        let identity = resolve_device_identity(&KgSession::default());
        assert_eq!(identity.dfid, "-");
        assert_eq!(identity.mid, crypto::calc_new_mid("-"));
        assert_eq!(identity.uuid, "-");
        assert_eq!(identity.device_model, "KuGouMusicApi");

        // install_guid 可规范化为 uuid（优先于非法 uuid）；安装设备名作为 device_model
        let session = KgSession {
            dfid: "  ".into(),
            mid: "-".into(),
            uuid: "not-a-uuid".into(),
            install_guid: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE".into(),
            install_dev: "Xiaomi 14".into(),
            ..KgSession::default()
        };
        let identity = resolve_device_identity(&session);
        assert_eq!(identity.dfid, "-");
        assert_eq!(identity.mid, crypto::calc_new_mid("-"));
        assert_eq!(identity.uuid, "AAAAAAAABBBBCCCCDDDDEEEEEEEEEEEE");
        assert_eq!(identity.device_model, "Xiaomi 14");

        // session.uuid 合法时优先于 install_guid；自定义 mid 保留
        let identity = resolve_device_identity(&session_fixture());
        assert_eq!(identity.mid, "12345678901234567890123456789012");
        assert_eq!(identity.uuid, "11111111222233334444555555555555");
        assert_eq!(identity.dfid, "0123456789abcdef0123456789abcdef");
        assert_eq!(identity.device_model, "Pixel 8");

        // uuid 无法规范化且 install_guid 为空 → 保留原始 uuid（非空白且 != "-"）
        let session = KgSession {
            mid: "custom-mid".into(),
            uuid: "abc".into(),
            install_guid: String::new(),
            ..KgSession::default()
        };
        let identity = resolve_device_identity(&session);
        assert_eq!(identity.mid, "custom-mid");
        assert_eq!(identity.uuid, "abc");
        assert_eq!(identity.device_model, "KuGouMusicApi");

        // dfid 非空白时保留原值，mid 缺失时按该 dfid 派生
        let session = KgSession {
            dfid: "dfid-1".into(),
            ..KgSession::default()
        };
        let identity = resolve_device_identity(&session);
        assert_eq!(identity.dfid, "dfid-1");
        assert_eq!(identity.mid, crypto::calc_new_mid("dfid-1"));

        // install_dev 仅空白 → 回退 KuGouMusicApi
        let session = KgSession {
            install_dev: "   ".into(),
            ..KgSession::default()
        };
        assert_eq!(
            resolve_device_identity(&session).device_model,
            "KuGouMusicApi"
        );
    }

    // ===== 听歌等级 /v2/get_grade_info =====

    #[test]
    fn build_grade_info_request_query_mode_matches_dotnet() {
        let session = session_fixture();
        let params = HashMap::new();
        let client_time = 1_700_000_000i64;
        let req = build_grade_info_request(&session, &params, client_time, "abc1234");

        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v2/get_grade_info");
        assert_eq!(
            req.base_url.as_deref(),
            Some("http://userinfo.user.kugou.com")
        );
        // query 仅 dfid；d_sec / diff_sec 绝不进 query
        assert_eq!(req.params.len(), 1);
        assert_eq!(
            req.params.get("dfid").map(String::as_str),
            Some("0123456789abcdef0123456789abcdef")
        );
        assert_eq!(req.signature_type, SignatureType::None);
        assert!(req.not_signature);
        assert!(req.clear_default_params);
        // 对齐 .NET：未设置 ClearDefaultHeaders，transport 仍会补 custom_headers 未覆盖的
        // 默认头（如 kg-rf）；同名自定义头（KG-THash/KG-Rec/KG-RC/mid/dfid/User-Agent）覆盖默认值。
        assert!(!req.clear_default_headers);
        assert_eq!(req.content_type, "text/plain; charset=ISO-8859-1");

        let body = req
            .body
            .as_ref()
            .and_then(Value::as_object)
            .expect("body 应为对象");
        assert_eq!(body.len(), 9);
        assert_eq!(
            body["mid"].as_str(),
            Some("12345678901234567890123456789012")
        );
        assert_eq!(body["type"].as_i64(), Some(1));
        assert_eq!(
            body["uuid"].as_str(),
            Some("11111111222233334444555555555555")
        );
        assert_eq!(body["userid"].as_i64(), Some(123456));
        // 字段值类型严格
        assert!(body["type"].is_number());
        assert!(body["userid"].is_number());
        assert!(body["clienttime"].is_number());
        assert!(body["mid"].is_string());
        assert!(body["uuid"].is_string());
        assert!(body["p"].is_string());
        assert!(body["appid"].is_string());
        assert!(body["clientver"].is_string());
        assert!(body["key"].is_string());

        let expected_p =
            crypto::rsa_encrypt_no_padding(r#"{"clienttime":1700000000,"userid":123456}"#, true)
                .to_uppercase();
        assert_eq!(body["p"].as_str(), Some(expected_p.as_str()));
        assert_eq!(body["appid"].as_str(), Some("3116"));
        assert_eq!(body["clientver"].as_str(), Some("10597"));
        assert_eq!(body["clienttime"].as_i64(), Some(client_time));
        let expected_key = signer::calc_login_key_with_ver(client_time, "10597");
        assert_eq!(body["key"].as_str(), Some(expected_key.as_str()));
        for key in ["d_sec", "diff_sec", "y_type", "m_type"] {
            assert!(!body.contains_key(key), "查询模式不应有 {key}");
            assert!(!req.params.contains_key(key), "query 不应有 {key}");
        }

        let headers = req.custom_headers.as_ref().expect("custom headers");
        assert_eq!(headers.len(), 6);
        assert_eq!(
            headers.get("User-Agent").map(String::as_str),
            Some("Android15-1070-10597-201-0-get_user_grade_info-wifi")
        );
        assert_eq!(
            headers.get("mid").map(String::as_str),
            Some("12345678901234567890123456789012")
        );
        assert_eq!(
            headers.get("dfid").map(String::as_str),
            Some("0123456789abcdef0123456789abcdef")
        );
        assert_eq!(headers.get("KG-THash").map(String::as_str), Some("abc1234"));
        assert_eq!(headers.get("KG-Rec").map(String::as_str), Some("1"));
        assert_eq!(headers.get("KG-RC").map(String::as_str), Some("1"));
        // custom_headers 中不应显式出现这些默认头（默认头由 transport 按缺失项注入）
        for absent in [
            "Cookie",
            "clienttime",
            "kg-rc",
            "kg-thash",
            "kg-rec",
            "kg-rf",
        ] {
            assert!(!headers.contains_key(absent), "不应注入默认头 {absent}");
        }
    }

    #[test]
    fn build_grade_info_request_report_mode_matches_dotnet() {
        let session = session_fixture();
        let params = HashMap::from([
            ("d_sec".to_string(), "900".to_string()),
            ("diff_sec".to_string(), "45".to_string()),
            ("y_type".to_string(), "2".to_string()),
            ("m_type".to_string(), "3".to_string()),
        ]);
        let req = build_grade_info_request(&session, &params, 1_700_000_000, "0000abc");
        assert_eq!(req.params.len(), 1);
        assert_eq!(
            req.params.get("dfid").map(String::as_str),
            Some("0123456789abcdef0123456789abcdef")
        );

        let body = req
            .body
            .as_ref()
            .and_then(Value::as_object)
            .expect("body 应为对象");
        assert_eq!(body.len(), 13);
        assert_eq!(body["d_sec"].as_i64(), Some(900));
        assert_eq!(body["diff_sec"].as_i64(), Some(45));
        assert_eq!(body["y_type"].as_i64(), Some(2));
        assert_eq!(body["m_type"].as_i64(), Some(3));
        for key in ["d_sec", "diff_sec", "y_type", "m_type"] {
            assert!(body[key].is_number(), "{key} 应为数字");
            assert!(!req.params.contains_key(key), "{key} 不应进 query");
        }
        // md5 = md5("900" + "45" + "2" + "3")
        let md5 = crypto::md5_str("9004523");
        let payload = format!(r#"{{"token":"tok-value","md5":"{md5}"}}"#);
        let expected_p = crypto::rsa_encrypt_no_padding(&payload, true).to_uppercase();
        assert_eq!(body["p"].as_str(), Some(expected_p.as_str()));
        assert_eq!(body["userid"].as_i64(), Some(123456));
        assert_eq!(body["type"].as_i64(), Some(1));
        assert_eq!(
            body["mid"].as_str(),
            Some("12345678901234567890123456789012")
        );
    }

    #[test]
    fn build_grade_info_request_report_mode_defaults_types_to_zero() {
        let session = session_fixture();
        let params = HashMap::from([
            ("d_sec".to_string(), "100".to_string()),
            ("diff_sec".to_string(), "5".to_string()),
        ]);
        let req = build_grade_info_request(&session, &params, 1_700_000_000, "abc0000");
        let body = req.body.as_ref().and_then(Value::as_object).expect("body");
        assert_eq!(body["y_type"].as_i64(), Some(0));
        assert_eq!(body["m_type"].as_i64(), Some(0));
        let md5 = crypto::md5_str("100500");
        let payload = format!(r#"{{"token":"tok-value","md5":"{md5}"}}"#);
        let expected_p = crypto::rsa_encrypt_no_padding(&payload, true).to_uppercase();
        assert_eq!(body["p"].as_str(), Some(expected_p.as_str()));
    }

    #[test]
    fn grade_info_mode_requires_both_parsable_d_sec_and_diff_sec() {
        let only_d = HashMap::from([("d_sec".to_string(), "100".to_string())]);
        assert!(matches!(
            parse_grade_info_mode(&only_d),
            GradeInfoMode::Query
        ));
        let only_diff = HashMap::from([("diff_sec".to_string(), "5".to_string())]);
        assert!(matches!(
            parse_grade_info_mode(&only_diff),
            GradeInfoMode::Query
        ));
        let bad_diff = HashMap::from([
            ("d_sec".to_string(), "100".to_string()),
            ("diff_sec".to_string(), "x".to_string()),
        ]);
        assert!(matches!(
            parse_grade_info_mode(&bad_diff),
            GradeInfoMode::Query
        ));
        let bad_d = HashMap::from([
            ("d_sec".to_string(), "1.5".to_string()),
            ("diff_sec".to_string(), "2".to_string()),
        ]);
        assert!(matches!(
            parse_grade_info_mode(&bad_d),
            GradeInfoMode::Query
        ));
        let ok = HashMap::from([
            ("d_sec".to_string(), " 7 ".to_string()),
            ("diff_sec".to_string(), "8".to_string()),
            ("y_type".to_string(), "not-a-number".to_string()),
        ]);
        match parse_grade_info_mode(&ok) {
            GradeInfoMode::Report {
                d_sec,
                diff_sec,
                y_type,
                m_type,
            } => assert_eq!((d_sec, diff_sec, y_type, m_type), (7, 8, 0, 0)),
            GradeInfoMode::Query => panic!("应为上报模式"),
        }
    }

    #[test]
    fn report_p_payload_escapes_token_in_token_first_order() {
        assert_eq!(
            build_grade_info_report_payload("tok", "abc"),
            r#"{"token":"tok","md5":"abc"}"#
        );
        assert_eq!(
            build_grade_info_report_payload("a\"b\\c", "m"),
            r#"{"token":"a\"b\\c","md5":"m"}"#
        );
        assert_eq!(
            build_grade_info_report_payload("酷狗\n", "m"),
            r#"{"token":"酷狗\n","md5":"m"}"#
        );
        let payload = build_grade_info_report_payload("x", "m");
        assert!(payload.starts_with(r#"{"token":"#));
        assert!(payload.ends_with(r#"","md5":"m"}"#));
    }

    #[test]
    fn grade_info_request_non_numeric_userid_falls_back_to_zero() {
        let session = KgSession {
            userid: "abc".into(),
            token: "t".into(),
            ..KgSession::default()
        };
        let req = build_grade_info_request(&session, &HashMap::new(), 1_700_000_000, "abcdef0");
        let body = req.body.as_ref().and_then(Value::as_object).expect("body");
        assert_eq!(body["userid"].as_i64(), Some(0));
        assert!(body["userid"].is_number());
        let expected_p =
            crypto::rsa_encrypt_no_padding(r#"{"clienttime":1700000000,"userid":0}"#, true)
                .to_uppercase();
        assert_eq!(body["p"].as_str(), Some(expected_p.as_str()));
        // mid 回退 CalcNewMid("-")，uuid 回退 "-"
        let expected_mid = crypto::calc_new_mid("-");
        assert_eq!(body["mid"].as_str(), Some(expected_mid.as_str()));
        assert_eq!(body["uuid"].as_str(), Some("-"));
        let headers = req.custom_headers.as_ref().expect("headers");
        assert_eq!(
            headers.get("mid").map(String::as_str),
            Some(expected_mid.as_str())
        );
        assert_eq!(headers.get("dfid").map(String::as_str), Some("-"));
        assert_eq!(req.params.get("dfid").map(String::as_str), Some("-"));
    }

    #[test]
    fn grade_info_t_hash_is_7_lower_hex_digits() {
        for _ in 0..32 {
            let t_hash = format!("{:07x}", rand::random_range(0..0x1000_0000u32));
            assert_eq!(t_hash.len(), 7);
            assert!(t_hash
                .chars()
                .all(|ch| ch.is_ascii_hexdigit() && !ch.is_ascii_uppercase()));
        }
    }

    // ===== 概念版云端听歌历史：拉取 =====

    #[test]
    fn build_youth_play_history_request_matches_dotnet() {
        let session = session_fixture();
        let req = build_youth_play_history_request(&session, Some("cursor-1"), 1, 1_700_000_000);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.base_url.as_deref(), Some("https://gateway.kugou.com"));
        assert_eq!(req.path, "/playhistory/youth/v1/get_songs");
        assert!(req.body.is_none());
        assert_eq!(req.params.len(), 10);
        assert_eq!(
            req.params.get("dfid").map(String::as_str),
            Some("0123456789abcdef0123456789abcdef")
        );
        assert_eq!(req.params.get("appid").map(String::as_str), Some("3116"));
        assert_eq!(
            req.params.get("mid").map(String::as_str),
            Some("12345678901234567890123456789012")
        );
        assert_eq!(
            req.params.get("clientver").map(String::as_str),
            Some("11621")
        );
        assert_eq!(req.params.get("type").map(String::as_str), Some("1"));
        assert_eq!(
            req.params.get("clienttime").map(String::as_str),
            Some("1700000000")
        );
        assert_eq!(req.params.get("userid").map(String::as_str), Some("123456"));
        assert_eq!(req.params.get("uuid").map(String::as_str), Some("-"));
        assert_eq!(
            req.params.get("token").map(String::as_str),
            Some("tok-value")
        );
        assert_eq!(req.params.get("bp").map(String::as_str), Some("cursor-1"));
        assert!(req.clear_default_params);
        assert!(!req.not_signature);
        assert_eq!(req.signature_type, SignatureType::Default);
        let headers = req.custom_headers.as_ref().expect("headers");
        assert_eq!(headers.len(), 3);
        assert_eq!(
            headers.get("User-Agent").map(String::as_str),
            Some("Android16-1070-11621-130-0-HistoryFetchProtocol")
        );
        assert_eq!(
            headers.get("mid").map(String::as_str),
            Some("12345678901234567890123456789012")
        );
        assert_eq!(
            headers.get("dfid").map(String::as_str),
            Some("0123456789abcdef0123456789abcdef")
        );

        // bp 为空白时不透传；device_type 透传为字符串
        let req = build_youth_play_history_request(&session, Some("   "), 2, 1_700_000_000);
        assert!(!req.params.contains_key("bp"));
        assert_eq!(req.params.get("type").map(String::as_str), Some("2"));
        let req = build_youth_play_history_request(&session, None, 1, 1_700_000_000);
        assert_eq!(req.params.len(), 9);
    }

    #[test]
    fn youth_play_history_request_falls_back_for_missing_mid_dfid() {
        let session = KgSession::default();
        let req = build_youth_play_history_request(&session, None, 1, 1_700_000_000);
        let expected_mid = crypto::calc_new_mid("-");
        assert_eq!(req.params.get("dfid").map(String::as_str), Some("-"));
        assert_eq!(
            req.params.get("mid").map(String::as_str),
            Some(expected_mid.as_str())
        );
        assert_eq!(req.params.get("userid").map(String::as_str), Some("0"));
        assert_eq!(req.params.get("token").map(String::as_str), Some(""));
        let headers = req.custom_headers.as_ref().expect("headers");
        assert_eq!(
            headers.get("mid").map(String::as_str),
            Some(expected_mid.as_str())
        );
        assert_eq!(headers.get("dfid").map(String::as_str), Some("-"));
    }

    // ===== 概念版云端听歌历史：上传 =====

    #[test]
    fn youth_upload_result_json_shape_is_camel_case() {
        let raw = json!({ "status": 1 });
        let v = youth_upload_result_json(true, Some("bp-1"), &[11, 12], &[], None, Some(&raw));
        assert_eq!(
            v,
            json!({
                "accepted": true,
                "nextCursor": "bp-1",
                "uploadedMixSongIds": [11, 12],
                "failedMixSongIds": [],
                "errorMessage": null,
                "raw": { "status": 1 },
            })
        );
        assert_eq!(v.as_object().map(Map::len), Some(6));

        let v = youth_upload_result_json(false, None, &[], &[5], Some("bad"), None);
        assert_eq!(v["accepted"], json!(false));
        assert_eq!(v["nextCursor"], Value::Null);
        assert_eq!(v["uploadedMixSongIds"], json!([]));
        assert_eq!(v["failedMixSongIds"], json!([5]));
        assert_eq!(v["errorMessage"], json!("bad"));
        assert_eq!(v["raw"], Value::Null);
    }

    #[test]
    fn normalize_youth_entries_skips_invalid_and_clamps_fields() {
        let entries = [
            PlayHistoryUploadEntry {
                mix_song_id: 0,
                played_at_unix_seconds: 10,
                play_count: 1,
                operation: 1,
            },
            PlayHistoryUploadEntry {
                mix_song_id: -5,
                played_at_unix_seconds: 10,
                play_count: 1,
                operation: 1,
            },
            PlayHistoryUploadEntry {
                mix_song_id: 7,
                played_at_unix_seconds: 0,
                play_count: -3,
                operation: 9,
            },
            PlayHistoryUploadEntry {
                mix_song_id: 8,
                played_at_unix_seconds: -1,
                play_count: 4,
                operation: 0,
            },
            PlayHistoryUploadEntry {
                mix_song_id: 9,
                played_at_unix_seconds: 123,
                play_count: 0,
                operation: 1,
            },
        ];
        let normalized = normalize_youth_upload_entries(&entries, 5_000);
        assert_eq!(
            normalized,
            vec![
                PlayHistoryUploadEntry {
                    mix_song_id: 7,
                    played_at_unix_seconds: 5_000,
                    play_count: 0,
                    operation: 1,
                },
                PlayHistoryUploadEntry {
                    mix_song_id: 8,
                    played_at_unix_seconds: 5_000,
                    play_count: 4,
                    operation: 0,
                },
                PlayHistoryUploadEntry {
                    mix_song_id: 9,
                    played_at_unix_seconds: 123,
                    play_count: 0,
                    operation: 1,
                },
            ]
        );
    }

    #[test]
    fn build_youth_upload_request_matches_dotnet() {
        let batch = [
            PlayHistoryUploadEntry {
                mix_song_id: 111,
                played_at_unix_seconds: 1_700_000_111,
                play_count: 2,
                operation: 1,
            },
            PlayHistoryUploadEntry {
                mix_song_id: 222,
                played_at_unix_seconds: 1_700_000_222,
                play_count: 0,
                operation: 0,
            },
        ];
        let req =
            build_youth_upload_request("tok", 123456, "mid-1", "dfid-1", &batch, 1, 1_700_000_999);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.base_url.as_deref(), Some("https://gateway.kugou.com"));
        assert_eq!(req.path, "/playhistory/youth/v1/upload_songs");
        assert_eq!(req.params.len(), 6);
        assert_eq!(req.params.get("dfid").map(String::as_str), Some("dfid-1"));
        assert_eq!(req.params.get("appid").map(String::as_str), Some("3116"));
        assert_eq!(req.params.get("mid").map(String::as_str), Some("mid-1"));
        assert_eq!(
            req.params.get("clientver").map(String::as_str),
            Some("11621")
        );
        assert_eq!(
            req.params.get("clienttime").map(String::as_str),
            Some("1700000999")
        );
        assert_eq!(req.params.get("uuid").map(String::as_str), Some("-"));
        assert!(req.clear_default_params);
        assert!(!req.not_signature);
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.content_type, "application/json; charset=utf-8");

        let headers = req.custom_headers.as_ref().expect("headers");
        assert_eq!(headers.len(), 3);
        assert_eq!(
            headers.get("User-Agent").map(String::as_str),
            Some("Android16-1070-11621-130-0-HistoryCloudUploadSongsProtocol")
        );
        assert_eq!(headers.get("mid").map(String::as_str), Some("mid-1"));
        assert_eq!(headers.get("dfid").map(String::as_str), Some("dfid-1"));

        let body = req.body.as_ref().and_then(Value::as_object).expect("body");
        assert_eq!(body.len(), 4);
        assert_eq!(body["userid"].as_i64(), Some(123456));
        assert!(body["userid"].is_number());
        assert_eq!(body["token"].as_str(), Some("tok"));
        assert!(body["token"].is_string());
        assert_eq!(body["type"].as_i64(), Some(1));
        assert!(body["type"].is_number());
        let songs = body["songs"].as_array().expect("songs");
        assert_eq!(songs.len(), 2);
        assert_eq!(
            songs[0],
            json!({ "mxid": 111, "ot": 1_700_000_111i64, "pc": 2, "op": 1 })
        );
        assert_eq!(
            songs[1],
            json!({ "mxid": 222, "ot": 1_700_000_222i64, "pc": 0, "op": 0 })
        );
        for key in ["mxid", "ot", "pc", "op"] {
            assert!(songs[0][key].is_number(), "songs[0].{key} 应为数字");
        }
    }

    // ===== YouthPlayHistoryUploadParser 等价解析器 =====

    #[test]
    fn youth_parser_rejects_non_object_root() {
        for root in [json!([]), json!("x"), json!(1), json!(null), json!(true)] {
            let r = parse_upload(root, &[10, 20], true);
            assert!(!r.accepted);
            assert_eq!(r.next_cursor, None);
            assert!(r.uploaded_mix_song_ids.is_empty());
            assert_eq!(r.failed_mix_song_ids, vec![10, 20]);
            assert_eq!(r.error_message.as_deref(), Some("上游响应格式无效"));
        }
    }

    #[test]
    fn youth_parser_handles_failure_envelopes() {
        let r = parse_upload(
            json!({ "status": 0, "error_code": 5, "message": "bad" }),
            &[10],
            true,
        );
        assert!(!r.accepted);
        assert!(r.uploaded_mix_song_ids.is_empty());
        assert_eq!(r.failed_mix_song_ids, vec![10]);
        assert_eq!(r.next_cursor, None);
        assert_eq!(r.error_message.as_deref(), Some("bad"));

        // err_code 别名；无 message 时用默认拼接文案
        let r = parse_upload(json!({ "status": 0, "err_code": 7 }), &[10], true);
        assert!(!r.accepted);
        assert_eq!(
            r.error_message.as_deref(),
            Some("上传失败 (status=0, error_code=7)")
        );

        // errcode 别名 + errmsg
        let r = parse_upload(json!({ "errcode": 9, "errmsg": "e" }), &[10], false);
        assert!(!r.accepted);
        assert_eq!(r.error_message.as_deref(), Some("e"));

        // 仅 error_code 无 status：status 渲染为空
        let r = parse_upload(json!({ "error_code": 3 }), &[10], true);
        assert!(!r.accepted);
        assert_eq!(
            r.error_message.as_deref(),
            Some("上传失败 (status=, error_code=3)")
        );

        // error_code 存在（哪怕为 0）时不回退 err_code / errcode
        let r = parse_upload(json!({ "error_code": 0, "errcode": 4 }), &[10], true);
        assert!(!r.accepted); // 仅因为缺少逐条确认列表
        assert_eq!(r.error_message.as_deref(), Some("上游未返回逐条确认结果"));

        // 无 error_code 时才回退 err_code
        let r = parse_upload(json!({ "err_code": 4 }), &[10], true);
        assert!(!r.accepted);
        assert_eq!(
            r.error_message.as_deref(),
            Some("上传失败 (status=, error_code=4)")
        );

        // message 优先级 error_message > err_message > error > message > msg > errmsg
        let r = parse_upload(
            json!({ "status": 2, "error_message": "a", "message": "b", "msg": "c" }),
            &[10],
            true,
        );
        assert_eq!(r.error_message.as_deref(), Some("a"));
        let r = parse_upload(json!({ "status": 2, "msg": "c" }), &[10], true);
        assert_eq!(r.error_message.as_deref(), Some("c"));
        // 空白文案跳过，取下一个非空
        let r = parse_upload(
            json!({ "status": 2, "msg": "   ", "message": "b" }),
            &[10],
            true,
        );
        assert_eq!(r.error_message.as_deref(), Some("b"));

        // status 字符串 "1" / 200 为成功；2 为失败
        let ok = parse_upload(
            json!({ "status": "1", "uploaded_mix_ids": [10] }),
            &[10],
            true,
        );
        assert!(ok.accepted);
        assert_eq!(ok.uploaded_mix_song_ids, vec![10]);
        let ok200 = parse_upload(
            json!({ "status": 200, "uploaded_mix_ids": [10] }),
            &[10],
            true,
        );
        assert!(ok200.accepted);
        let fail_status = parse_upload(
            json!({ "status": 2, "uploaded_mix_ids": [10] }),
            &[10],
            true,
        );
        assert!(!fail_status.accepted);
    }

    #[test]
    fn youth_parser_confirms_from_uploaded_mix_ids_with_dedup_and_cursor() {
        let root = json!({
            "status": 1,
            "data": {
                "bp": " next-cursor ",
                "uploaded_mix_ids": [30, "10", { "mxid": 20 }, { "mixid": { "id": 30 } }, 0, -1, "abc", null],
            }
        });
        let r = parse_upload(root, &[10, 20, 30, 10, 0, -2], true);
        assert!(r.accepted);
        assert!(r.error_message.is_none());
        assert_eq!(r.next_cursor.as_deref(), Some("next-cursor"));
        assert_eq!(r.uploaded_mix_song_ids, vec![10, 20, 30]);
        assert!(r.failed_mix_song_ids.is_empty());
    }

    #[test]
    fn youth_parser_uses_root_as_data_when_data_not_object() {
        let root = json!({ "status": 1, "bp": " c2 ", "uploaded_mix_ids": ["5"] });
        let r = parse_upload(root, &[5], true);
        assert!(r.accepted);
        assert_eq!(r.next_cursor.as_deref(), Some("c2"));
        assert_eq!(r.uploaded_mix_song_ids, vec![5]);

        // data 为数组时回退 root
        let root = json!({ "status": 1, "data": [1, 2], "bp": "r", "uploaded_mix_ids": [5] });
        let r = parse_upload(root, &[5], true);
        assert!(r.accepted);
        assert_eq!(r.next_cursor.as_deref(), Some("r"));
        assert_eq!(r.uploaded_mix_song_ids, vec![5]);
    }

    #[test]
    fn youth_parser_missing_confirmation_lists_depends_on_require_flag() {
        let root = json!({ "status": 1, "bp": "c1" });
        let r = parse_upload(root.clone(), &[1, 2, 1], true);
        assert!(!r.accepted);
        assert_eq!(r.next_cursor.as_deref(), Some("c1"));
        assert!(r.uploaded_mix_song_ids.is_empty());
        assert_eq!(r.failed_mix_song_ids, vec![1, 2]);
        assert_eq!(r.error_message.as_deref(), Some("上游未返回逐条确认结果"));

        // 根上 message 作为默认错误文案
        let r = parse_upload(json!({ "status": 1, "message": "上游说不行" }), &[1], true);
        assert_eq!(r.error_message.as_deref(), Some("上游说不行"));

        let r = parse_upload(root, &[1, 2, 1], false);
        assert!(r.accepted);
        assert_eq!(r.next_cursor.as_deref(), Some("c1"));
        assert_eq!(r.uploaded_mix_song_ids, vec![1, 2]);
        assert!(r.failed_mix_song_ids.is_empty());
        assert!(r.error_message.is_none());
    }

    #[test]
    fn youth_parser_confirms_from_upload_result_items() {
        let root = json!({
            "status": 1,
            "data": {
                "upload_result": [
                    1,
                    "2",
                    { "mxid": 3, "success": true },
                    { "mxid": 4, "ok": true },
                    { "mxid": 5, "accepted": true },
                    { "mxid": 6, "status": 1 },
                    { "mxid": 7, "status": 200 },
                    { "mxid": 8, "result": 1, "message": "0" }
                ]
            }
        });
        let r = parse_upload(root, &[1, 2, 3, 4, 5, 6, 7, 8], true);
        assert!(r.accepted);
        assert_eq!(r.uploaded_mix_song_ids, vec![1, 2, 3, 4, 5, 6, 7, 8]);
        assert!(r.failed_mix_song_ids.is_empty());
        assert!(r.error_message.is_none());
    }

    #[test]
    fn youth_parser_detects_upload_result_item_failures() {
        let root = json!({
            "status": 1,
            "data": {
                "uploaded_mix_ids": [1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
                "upload_result": [
                    { "mxid": 1, "success": false, "message": "item-1 denied" },
                    { "mxid": 2, "ok": false, "error_message": "item-2 denied" },
                    { "mxid": 3, "accepted": false },
                    { "mxid": 4, "error_code": 1001 },
                    { "mxid": 5, "err_code": 1, "msg": "e5" },
                    { "mxid": 6, "errcode": 2 },
                    { "mxid": 7, "code": 3 },
                    { "mxid": 8, "result": 0 },
                    { "mxid": 9, "status": 500 },
                    { "mxid": 10, "message": "boom" }
                ]
            }
        });
        let r = parse_upload(root, &[1, 2, 3, 4, 5, 6, 7, 8, 9, 10], true);
        assert!(!r.accepted);
        assert!(r.uploaded_mix_song_ids.is_empty());
        assert_eq!(r.failed_mix_song_ids, (1..=10).collect::<Vec<i64>>());
        assert_eq!(r.error_message.as_deref(), Some("item-1 denied"));
    }

    #[test]
    fn youth_parser_reports_unconfirmed_items_with_fallback_messages() {
        // 没有任何确认列表项命中 → 全部失败，默认文案
        let r = parse_upload(json!({ "status": 1, "upload_result": [] }), &[1, 2], true);
        assert!(!r.accepted);
        assert_eq!(r.failed_mix_song_ids, vec![1, 2]);
        assert_eq!(r.error_message.as_deref(), Some("部分曲目未获云端确认"));

        // 根上错误文案作为兜底
        let r = parse_upload(
            json!({ "status": 1, "message": "root-msg", "upload_result": [] }),
            &[1],
            true,
        );
        assert_eq!(r.error_message.as_deref(), Some("root-msg"));

        // 部分失败：失败项带 message 优先于根文案
        let root = json!({
            "status": 1,
            "message": "root-msg",
            "data": {
                "uploaded_mix_ids": [1, 2],
                "upload_result": [{ "mxid": 2, "success": false, "msg": "item-2 bad" }]
            }
        });
        let r = parse_upload(root, &[1, 2, 3], true);
        assert!(!r.accepted);
        assert_eq!(r.uploaded_mix_song_ids, vec![1]);
        assert_eq!(r.failed_mix_song_ids, vec![2, 3]);
        assert_eq!(r.error_message.as_deref(), Some("item-2 bad"));

        // 失败项无 message 且根无文案 → 默认文案
        let root = json!({
            "status": 1,
            "data": {
                "uploaded_mix_ids": [1],
                "upload_result": [{ "mxid": 2, "success": false }]
            }
        });
        let r = parse_upload(root, &[1, 2], true);
        assert!(!r.accepted);
        assert_eq!(r.uploaded_mix_song_ids, vec![1]);
        assert_eq!(r.failed_mix_song_ids, vec![2]);
        assert_eq!(r.error_message.as_deref(), Some("部分曲目未获云端确认"));
    }

    #[test]
    fn youth_parser_empty_requested_returns_accepted() {
        let root = json!({ "status": 1, "data": { "bp": "c", "uploaded_mix_ids": [] } });
        let r = parse_upload(root, &[0, -3], true);
        assert!(r.accepted);
        assert_eq!(r.next_cursor.as_deref(), Some("c"));
        assert!(r.uploaded_mix_song_ids.is_empty());
        assert!(r.failed_mix_song_ids.is_empty());
        assert!(r.error_message.is_none());

        // 即使没有确认列表，requested 为空也直接接受
        let r = parse_upload(json!({ "status": 1 }), &[0], true);
        assert!(r.accepted);
        assert!(r.uploaded_mix_song_ids.is_empty());
        assert!(r.failed_mix_song_ids.is_empty());
        assert!(r.error_message.is_none());
    }

    #[test]
    fn youth_parser_flag_and_status_precedence() {
        // success=true 优先于非 0 错误码与 message
        let root = json!({
            "status": 1,
            "data": { "upload_result": [{ "mxid": 1, "success": true, "error_code": 5, "message": "x" }] }
        });
        let r = parse_upload(root, &[1], true);
        assert!(r.accepted);
        assert_eq!(r.uploaded_mix_song_ids, vec![1]);

        // success=false 优先于 status=1
        let root = json!({
            "status": 1,
            "data": { "upload_result": [{ "mxid": 1, "success": false, "status": 1, "msg": "denied" }] }
        });
        let r = parse_upload(root, &[1], true);
        assert!(!r.accepted);
        assert_eq!(r.error_message.as_deref(), Some("denied"));

        // ok/accepted 仅识别布尔；字符串不短路，继续走后续判定
        let root = json!({
            "status": 1,
            "data": { "upload_result": [{ "mxid": 1, "ok": "false", "result": 1 }] }
        });
        let r = parse_upload(root, &[1], true);
        assert!(r.accepted);
        assert_eq!(r.uploaded_mix_song_ids, vec![1]);

        // result=1 短路后续 message 判定
        let root = json!({
            "status": 1,
            "data": { "upload_result": [{ "mxid": 1, "result": 1, "error": "ignored" }] }
        });
        assert!(parse_upload(root, &[1], true).accepted);

        // status 400 失败 / 200 成功 / 3 落到 message 判定
        let root =
            json!({ "status": 1, "data": { "upload_result": [{ "mxid": 1, "status": 400 }] } });
        assert!(!parse_upload(root, &[1], true).accepted);
        let root =
            json!({ "status": 1, "data": { "upload_result": [{ "mxid": 1, "status": 200 }] } });
        assert!(parse_upload(root, &[1], true).accepted);
        let root =
            json!({ "status": 1, "data": { "upload_result": [{ "mxid": 1, "status": 3 }] } });
        assert!(parse_upload(root, &[1], true).accepted);
        let root = json!({
            "status": 1,
            "data": { "upload_result": [{ "mxid": 1, "status": 3, "msg": "weird" }] }
        });
        let r = parse_upload(root, &[1], true);
        assert!(!r.accepted);
        assert_eq!(r.error_message.as_deref(), Some("weird"));
        assert_eq!(r.failed_mix_song_ids, vec![1]);

        // message 为 "0"（含空白）视为成功
        let root = json!({
            "status": 1,
            "data": { "upload_result": [{ "mxid": 1, "message": " 0 " }] }
        });
        assert!(parse_upload(root, &[1], true).accepted);

        // 失败对象无 id：不记入 failedMap，但目标曲目因未被确认而失败
        let root = json!({
            "status": 1,
            "data": { "upload_result": [{ "success": false, "msg": "global" }] }
        });
        let r = parse_upload(root, &[1], true);
        assert!(!r.accepted);
        assert_eq!(r.failed_mix_song_ids, vec![1]);
        assert_eq!(r.error_message.as_deref(), Some("部分曲目未获云端确认"));

        // 已确认曲目之外的多余失败 id 不影响结果
        let root = json!({
            "status": 1,
            "data": {
                "uploaded_mix_ids": [1],
                "upload_result": [{ "mxid": 99, "success": false, "msg": "other" }]
            }
        });
        let r = parse_upload(root, &[1], true);
        assert!(r.accepted);
        assert_eq!(r.uploaded_mix_song_ids, vec![1]);
        assert!(r.failed_mix_song_ids.is_empty());
    }

    #[test]
    fn youth_parser_cursor_edge_cases() {
        // bp 为空字符串：保留 Some("")（外层编排会过滤空白 cursor）
        let root = json!({ "status": 1, "data": { "bp": "", "uploaded_mix_ids": [1] } });
        assert_eq!(
            parse_upload(root, &[1], true).next_cursor.as_deref(),
            Some("")
        );

        // bp 为数字不识别
        let root = json!({ "status": 1, "data": { "bp": 123, "uploaded_mix_ids": [1] } });
        assert_eq!(parse_upload(root, &[1], true).next_cursor, None);

        // data.bp 优先于 root.bp
        let root = json!({
            "status": 1,
            "bp": "root-bp",
            "data": { "bp": "data-bp", "uploaded_mix_ids": [1] }
        });
        assert_eq!(
            parse_upload(root, &[1], true).next_cursor.as_deref(),
            Some("data-bp")
        );

        // data 是对象但无 bp 时不回退 root.bp
        let root = json!({ "status": 1, "bp": "root-bp", "data": { "uploaded_mix_ids": [1] } });
        assert_eq!(parse_upload(root, &[1], true).next_cursor, None);
    }

    #[test]
    fn youth_parser_extracts_nested_mix_song_ids() {
        let root = json!({
            "status": 1,
            "data": {
                "upload_result": [
                    { "mixid": { "id": "7" } },
                    { "album_audio_id": 8 },
                    { "audio_id": "9" },
                    { "id": 10 },
                    { "mix_song_id": 11 }
                ]
            }
        });
        let r = parse_upload(root, &[7, 8, 9, 10, 11], true);
        assert!(r.accepted);
        assert_eq!(r.uploaded_mix_song_ids, vec![7, 8, 9, 10, 11]);
    }

    // ===== 概念版听歌排行 =====

    #[test]
    fn build_youth_listen_rank_request_matches_dotnet() {
        let session = session_fixture();
        let req = build_youth_listen_rank_request(&session, "/v3/get_list", 0, 1_700_000_000);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://listenservice.kugou.com")
        );
        assert_eq!(req.path, "/v3/get_list");
        assert_eq!(req.params.len(), 7);
        assert_eq!(
            req.params.get("dfid").map(String::as_str),
            Some("0123456789abcdef0123456789abcdef")
        );
        assert_eq!(req.params.get("appid").map(String::as_str), Some("3116"));
        assert_eq!(
            req.params.get("mid").map(String::as_str),
            Some("12345678901234567890123456789012")
        );
        assert_eq!(
            req.params.get("clientver").map(String::as_str),
            Some("11621")
        );
        assert_eq!(req.params.get("plat").map(String::as_str), Some("1070"));
        assert_eq!(
            req.params.get("clienttime").map(String::as_str),
            Some("1700000000")
        );
        assert_eq!(req.params.get("uuid").map(String::as_str), Some("-"));
        assert!(req.clear_default_params);
        assert!(!req.not_signature);
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.content_type, "application/json; charset=utf-8");

        let headers = req.custom_headers.as_ref().expect("headers");
        assert_eq!(headers.len(), 6);
        assert_eq!(
            headers.get("User-Agent").map(String::as_str),
            Some("Android16-1070-11621-130-0-RecentPlayRankProtocol")
        );
        assert_eq!(
            headers.get("mid").map(String::as_str),
            Some("12345678901234567890123456789012")
        );
        assert_eq!(
            headers.get("dfid").map(String::as_str),
            Some("0123456789abcdef0123456789abcdef")
        );
        assert_eq!(headers.get("KG-RC").map(String::as_str), Some("1"));
        assert_eq!(headers.get("KG-Rec").map(String::as_str), Some("1"));
        assert_eq!(headers.get("KG-FAKE").map(String::as_str), Some("123456"));

        let body = req.body.as_ref().and_then(Value::as_object).expect("body");
        assert_eq!(body.len(), 7);
        assert_eq!(body["userid"].as_i64(), Some(123456));
        assert_eq!(body["t_userid"].as_i64(), Some(123456));
        assert!(body["userid"].is_number());
        assert!(body["t_userid"].is_number());
        assert_eq!(body["area_code"].as_str(), Some("1"));
        assert_eq!(body["list_type"].as_i64(), Some(0));
        assert!(body["list_type"].is_number());
        assert_eq!(body["cover"].as_i64(), Some(2));
        assert_eq!(body["concept"].as_str(), Some("1"));
        let expected_p = crypto::rsa_encrypt_no_padding(
            r#"{"clienttime":1700000000,"token":"tok-value"}"#,
            true,
        )
        .to_uppercase();
        assert_eq!(body["p"].as_str(), Some(expected_p.as_str()));

        // 总榜路由：list_type 固定 1
        let total =
            build_youth_listen_rank_request(&session, "/v3/get_listen_total", 1, 1_700_000_001);
        assert_eq!(total.path, "/v3/get_listen_total");
        assert_eq!(total.body.as_ref().unwrap()["list_type"].as_i64(), Some(1));
    }

    #[test]
    fn youth_listen_rank_non_numeric_userid_falls_back_to_zero() {
        let session = KgSession {
            userid: "abc".into(),
            token: "t".into(),
            ..KgSession::default()
        };
        let req = build_youth_listen_rank_request(&session, "/v3/get_list", 1, 1_700_000_000);
        let body = req.body.as_ref().and_then(Value::as_object).expect("body");
        assert_eq!(body["userid"].as_i64(), Some(0));
        assert_eq!(body["t_userid"].as_i64(), Some(0));
        assert_eq!(body["list_type"].as_i64(), Some(1));
        let expected_p =
            crypto::rsa_encrypt_no_padding(r#"{"clienttime":1700000000,"token":"t"}"#, true)
                .to_uppercase();
        assert_eq!(body["p"].as_str(), Some(expected_p.as_str()));
        let headers = req.custom_headers.as_ref().expect("headers");
        assert_eq!(headers.get("KG-FAKE").map(String::as_str), Some("0"));
        // mid / dfid 缺省回退
        let expected_mid = crypto::calc_new_mid("-");
        assert_eq!(req.params.get("dfid").map(String::as_str), Some("-"));
        assert_eq!(
            req.params.get("mid").map(String::as_str),
            Some(expected_mid.as_str())
        );
    }
}
