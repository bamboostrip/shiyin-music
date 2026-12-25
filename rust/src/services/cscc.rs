//! CSCC lite 真实播放事件上报 —— 1:1 对齐 .NET `RawReportApi` 的
//! `ReportListenEventAsync` / `CreateCsccSessionAsync` / `SendCsccRequestAsync` /
//! `BuildCsccPostPacket` / `NormalizeCsccUuid` 及校验辅助函数。
//!
//! 协议链路（`http://d.kugou.com`）：
//! 1. `POST /v3/qrydid`：握手取 `data.deviceid`；
//! 2. `GET  /v2/gen`：RSA(PKCS#1 v1.5) 加密 `uuid\tfield2\tnowMs\tdeviceId`，
//!    响应 `data` 为 base64 密文，用 `field2`/`uuid[..16]` 做 AES-256-CBC 解密得到
//!    `{cookie, clienttime, serverstr}`；
//! 3. `POST /v2/post`：组装事件报文（zlib → AES-256-CBC），连同签名 query 上报。
//!
//! 会话按 (uuid, mid, userid, token, deviceModel, systemVersion, screenWidth,
//! screenHeight) 的 md5 缓存 30 分钟（最多 256 条，先清过期再 FIFO 淘汰）。
//! 与 .NET 的差异：.NET 把 in-flight `Task<CsccSession>` 放进缓存以合并并发握手；
//! 这里只缓存**已完成**的握手（不做 in-flight 合并），并发首报可能各自握手一次，
//! 失败可接受；`/v2/post` 被拒绝或任一阶段异常时使该 key 失效。

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::net::IpAddr;

use base64::Engine;
use std::sync::{Mutex, MutexGuard, OnceLock};

use serde_json::{json, Map, Value};

use crate::error::AppResult;
use crate::kugou::{
    config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    transport,
};
use crate::services::report::resolve_device_identity;

const CSCC_BASE_URL: &str = "http://d.kugou.com";
const CSCC_APP_ID: &str = config::APP_ID;
const CSCC_APP_KEY: &str = config::LITE_SALT;
const CSCC_VERSION: &str = "10597";
const CSCC_QRYDID_APP_ID: &str = "and02";
/// `.NET CsccQryDidSalt`（注意其中 `{` 是字面字符，不是格式占位符）。
const CSCC_QRYDID_SALT: &str = "pbKC7zn{4U*ydo2M1Rir";
const CSCC_MAX_CACHED_SESSIONS: usize = 256;
const CSCC_SESSION_TTL_SECONDS: i64 = 30 * 60;
const CSCC_SCREEN_WIDTH: i64 = 1920;
const CSCC_SCREEN_HEIGHT: i64 = 1080;
const CSCC_DEFAULT_DEVICE_MODEL: &str = "KuGouMusicApi";
const CSCC_DEFAULT_SYSTEM_VERSION: &str = "9";
const CSCC_DEFAULT_LOCAL_IP: &str = "0.0.0.0";
const CSCC_DEFAULT_STATE: &str = "完整播放";
/// line1 末尾的 36 个 `0`（逐字对齐 .NET `BuildCsccPostPacket` 的字面量）。
const CSCC_LINE1_ZERO_PAD: &str = "000000000000000000000000000000000000";

/// CSCC 正常会话（`/v2/gen` 解密结果 + 生成它的 `field2`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CsccSession {
    pub cookie: String,
    pub client_time: String,
    pub server_str: String,
    pub field2: String,
}

/// CSCC 上报结果（对应 .NET `CsccListenReportResult`），统一输出 camelCase JSON。
#[derive(Debug, Clone, PartialEq)]
pub struct CsccResult {
    pub accepted: bool,
    pub stage: String,
    pub status: Option<i64>,
    pub error_code: Option<i64>,
    pub message: Option<String>,
    pub raw: Option<Value>,
}

impl CsccResult {
    fn new(
        accepted: bool,
        stage: impl Into<String>,
        status: Option<i64>,
        error_code: Option<i64>,
        message: Option<&str>,
        raw: Option<Value>,
    ) -> Self {
        Self {
            accepted,
            stage: stage.into(),
            status,
            error_code,
            message: message.map(str::to_string),
            raw,
        }
    }

    fn validate_error(message: &str) -> Self {
        Self::new(false, "validate", Some(400), Some(400), Some(message), None)
    }

    fn stage_error(stage: &str, message: impl Into<String>, raw: Option<Value>) -> Self {
        let message = message.into();
        Self::new(false, stage, Some(502), None, Some(message.as_str()), raw)
    }

    /// 输出结果 JSON：`{accepted, stage, status, errorCode, message, raw}`。
    pub fn to_json(&self) -> Value {
        json!({
            "accepted": self.accepted,
            "stage": self.stage.clone(),
            "status": self.status,
            "errorCode": self.error_code,
            "message": self.message.clone(),
            "raw": self.raw.clone(),
        })
    }
}

/// 构造 `/v2/post` 报文的全部输入（替代 .NET 的 15 个位置参数，便于测试）。
pub struct CsccPostParams<'a> {
    pub uuid: &'a str,
    pub mid: &'a str,
    pub userid: &'a str,
    pub mix_song_id: i64,
    pub event_type: &'a str,
    pub duration_ms: Option<i64>,
    pub state: &'a str,
    pub device_model: &'a str,
    pub system_version: &'a str,
    pub local_ip: &'a str,
    pub now_ms: i64,
    pub now_sec: i64,
    /// 测试注入固定 `ss3`；生产传 `None`（md5(随机 UUID)）。
    pub ss3_override: Option<&'a str>,
}

// ===== 纯校验 / 规范化辅助（对齐 RawReportApi 静态方法）=====

/// `RawReportApi.NormalizeCsccUuid`：去连字符后必须恰为 32 位 ASCII 字母/数字。
pub fn normalize_uuid(raw: Option<&str>) -> Option<String> {
    let raw = raw?;
    if raw.trim().is_empty() {
        return None;
    }
    let cleaned = raw.trim().replace('-', "");
    if cleaned.chars().count() != 32 {
        return None;
    }
    if !cleaned.chars().all(|ch| ch.is_ascii_alphanumeric()) {
        return None;
    }
    Some(cleaned)
}

/// `RawReportApi.IsCleanCsccField`：非空且不含 `&` / `\t` / `\r` / `\n`。
pub fn is_clean_field(value: &str) -> bool {
    if value.is_empty() {
        return false;
    }
    !value
        .chars()
        .any(|ch| matches!(ch, '&' | '\t' | '\r' | '\n'))
}

/// `RawReportApi.IsCleanCsccDeviceModel`：clean field、长度 <= 128、无控制字符。
pub fn is_clean_device_model(value: &str) -> bool {
    if !is_clean_field(value) || value.chars().count() > 128 {
        return false;
    }
    !value.chars().any(|ch| (ch as u32) < 0x20 || ch == '\u{7f}')
}

/// `RawReportApi.IsValidSystemVersion`：非空、长度 <= 16、点分隔的纯数字段。
pub fn is_valid_system_version(value: &str) -> bool {
    if value.is_empty() || value.chars().count() > 16 {
        return false;
    }
    let mut prev_dot = true;
    for ch in value.chars() {
        if ch == '.' {
            if prev_dot {
                return false;
            }
            prev_dot = true;
            continue;
        }
        if !ch.is_ascii_digit() {
            return false;
        }
        prev_dot = false;
    }
    !prev_dot
}

fn is_valid_ip(value: &str) -> bool {
    value.parse::<IpAddr>().is_ok()
}

// ===== 报文构造 =====

fn new_ss3() -> String {
    crypto::md5_str(&uuid::Uuid::new_v4().to_string())
}

fn random_field2() -> String {
    (0..16)
        .map(|_| format!("{:02x}", rand::random_range(0..=255u8)))
        .collect()
}

fn md5_hex_bytes(data: &[u8]) -> String {
    use digest::Digest;
    let mut hasher = md5::Md5::new();
    hasher.update(data);
    hex::encode(hasher.finalize())
}

/// 构造与 .NET `BuildCsccPostPacket` 逐字节一致的 `(query, encrypted_body)`。
///
/// - `query` 含 `cookie` / `length` / `appid` / `_t` / `sign`（`sign` 为
///   `md5(按 key 字节序拼接 k+v（无分隔符） + CsccAppKey + 密文字节)`）；
/// - `encrypted_body` 为 `AES-256-CBC(zlib(header + zlib(eventBuffer)))`。
pub fn build_post_packet(
    session: &CsccSession,
    params: &CsccPostParams<'_>,
) -> (BTreeMap<String, String>, Vec<u8>) {
    let mut fields: Vec<String> = if params.event_type == "start" {
        vec![
            "type_id=20431".to_string(),
            "action=play".to_string(),
            "fo3=3878,4320,4326,5747,5749,7229,7289,7863".to_string(),
            "spt=0".to_string(),
            "sty=手动".to_string(),
            format!("mixsongid={}", params.mix_song_id),
            "source=46".to_string(),
            "ivar1=1".to_string(),
            "fo=/专辑播放页".to_string(),
        ]
    } else {
        vec![
            "type_id=4".to_string(),
            "action=play".to_string(),
            "fo3=3878,4320,4326,5747,5749,7229,7289,7863".to_string(),
            format!("duration={}", params.duration_ms.unwrap_or(0)),
            "svar3=0".to_string(),
            "svar2=0".to_string(),
            "fo=我的音乐/主态/自建歌单/RU".to_string(),
            "sty=手动".to_string(),
            format!("state={}", params.state),
            format!("mixsongid={}", params.mix_song_id),
            "source=46".to_string(),
            "ivar3=0".to_string(),
            "type=1".to_string(),
            "fs=1.0".to_string(),
            "ivar1=1".to_string(),
        ]
    };

    let ss3 = params
        .ss3_override
        .map(str::to_string)
        .unwrap_or_else(new_ss3);
    fields.push(format!("mid={}", params.mid));
    fields.push(format!("uuid={}", params.uuid));
    fields.push("ss1=1".to_string());
    fields.push("ss2=1".to_string());
    fields.push(format!("sys={}", params.system_version));
    fields.push(format!("mod={}", params.device_model));
    fields.push("channelid=18".to_string());
    fields.push(format!("ip={}", params.local_ip));
    fields.push("net=1".to_string());
    fields.push(format!("ver={CSCC_VERSION}"));
    fields.push("gitversion=7aa8a76".to_string());
    fields.push(format!("time={}", params.now_ms));
    fields.push(format!("userid={}", params.userid));
    fields.push(format!("ss3={ss3}"));

    let event_buffer = fields.join("&").into_bytes();
    let line1 = [
        "4",
        "1",
        params.uuid,
        "0",
        CSCC_APP_ID,
        CSCC_VERSION,
        "18",
        params.system_version,
        params.device_model,
        params.uuid,
        params.mid,
        "0",
        CSCC_LINE1_ZERO_PAD,
    ]
    .join("\t");
    let line2 = [
        event_buffer.len().to_string(),
        "10048".to_string(),
        "0".to_string(),
        params.now_sec.to_string(),
        "1".to_string(),
        params.userid.to_string(),
        "0".to_string(),
        "0".to_string(),
    ]
    .join("\t");

    let mut plain = Vec::with_capacity(event_buffer.len() + 64);
    plain.extend_from_slice(format!("{line1}\r\n{line2}\r\n").as_bytes());
    plain.extend_from_slice(&crypto::zlib_compress(&event_buffer));

    let key_hex = crypto::md5_str(&format!(
        "{}{}{}{}",
        params.uuid, session.client_time, session.field2, session.server_str
    ));
    let compressed_plain = crypto::zlib_compress(&plain);
    let iv = params
        .uuid
        .as_bytes()
        .get(..16)
        .expect("CSCC uuid 规范化后应恰为 32 位 ASCII，可截取前 16 字节作 IV");
    let encrypted = crypto::aes256_cbc_encrypt_bytes(&compressed_plain, key_hex.as_bytes(), iv)
        .expect("md5 key 为 32 字节、uuid 前 16 字节为 IV，AES-256-CBC 加密不会失败");

    let mut query: BTreeMap<String, String> = BTreeMap::new();
    query.insert("cookie".to_string(), session.cookie.clone());
    query.insert("length".to_string(), plain.len().to_string());
    query.insert("appid".to_string(), CSCC_APP_ID.to_string());
    query.insert("_t".to_string(), params.now_sec.to_string());

    let mut prefix = String::new();
    for (key, value) in &query {
        prefix.push_str(key);
        prefix.push_str(value);
    }
    prefix.push_str(CSCC_APP_KEY);

    let mut sign_buffer = Vec::with_capacity(prefix.len() + encrypted.len());
    sign_buffer.extend_from_slice(prefix.as_bytes());
    sign_buffer.extend_from_slice(&encrypted);
    query.insert("sign".to_string(), md5_hex_bytes(&sign_buffer));

    (query, encrypted)
}

// ===== 响应解析 =====

fn read_optional_int(value: Option<&Value>) -> Option<i64> {
    let value = value?;
    match value {
        Value::Number(number) => number
            .as_i64()
            .and_then(|v| i32::try_from(v).ok())
            .map(i64::from),
        Value::String(text) => text.trim().parse::<i32>().ok().map(i64::from),
        _ => None,
    }
}

fn read_json_string_or_number(obj: &Map<String, Value>, key: &str) -> Option<String> {
    match obj.get(key)? {
        Value::String(text) => Some(text.clone()),
        Value::Number(number) => Some(number.to_string()),
        _ => None,
    }
}

fn pick_cscc_error_message(obj: &Map<String, Value>) -> Option<String> {
    for key in ["msg", "message", "errmsg", "error", "reason"] {
        if let Some(value) =
            read_json_string_or_number(obj, key).filter(|text| !text.trim().is_empty())
        {
            return Some(value);
        }
    }
    None
}

/// `RawReportApi.SendCsccRequestAsync` 的响应判定部分（纯函数，便于单测）。
///
/// - 空字节 / 非 JSON 明文：HTTP 200 视为成功（`raw = null`）；
/// - JSON 非对象：成功（`raw = body`）；
/// - JSON 对象：`status == 0` 或 `error_code/errcode != 0` 视为被拒绝：
///   `accepted=false, status=502, errorCode=errCode??0, message=首个错误文案`；
///   否则 `accepted=true, status=status??200, errorCode=errCode??0`。
pub fn parse_cscc_response(path: &str, bytes: &[u8]) -> CsccResult {
    if bytes.is_empty() {
        return CsccResult::new(true, path, Some(200), Some(0), None, None);
    }
    let Ok(body) = serde_json::from_slice::<Value>(bytes) else {
        // 非 JSON 明文且 HTTP 200（参考 request.js 兜底语义）
        return CsccResult::new(true, path, Some(200), Some(0), None, None);
    };
    let Some(obj) = body.as_object() else {
        return CsccResult::new(true, path, Some(200), Some(0), None, Some(body));
    };

    let status = read_optional_int(obj.get("status"));
    let err_code =
        read_optional_int(obj.get("error_code")).or_else(|| read_optional_int(obj.get("errcode")));
    let rejected = status == Some(0) || err_code.is_some_and(|code| code != 0);
    let message = if rejected {
        pick_cscc_error_message(obj)
    } else {
        None
    };
    let result_status = if rejected { 502 } else { status.unwrap_or(200) };
    CsccResult::new(
        !rejected,
        path,
        Some(result_status),
        Some(err_code.unwrap_or(0)),
        message.as_deref(),
        Some(body),
    )
}

fn extract_device_id(root: Option<&Value>) -> Option<String> {
    let obj = root?.as_object()?;
    let data = obj.get("data")?.as_object()?;
    read_json_string_or_number(data, "deviceid")
}

fn extract_string_data(root: Option<&Value>) -> Option<String> {
    let obj = root?.as_object()?;
    obj.get("data")?.as_str().map(str::to_string)
}

/// 解密 `/v2/gen` 的 base64 会话密文并提取 `{cookie, clienttime, serverstr}`。
fn decode_cscc_session(
    encrypted_base64: &str,
    field2: &str,
    uuid: &str,
) -> Result<CsccSession, String> {
    let cleaned: String = encrypted_base64
        .chars()
        .filter(|ch| !ch.is_whitespace())
        .collect();
    let cipher = base64::engine::general_purpose::STANDARD
        .decode(cleaned)
        .map_err(|_| "base64 解码失败".to_string())?;
    let iv = uuid
        .as_bytes()
        .get(..16)
        .ok_or_else(|| "uuid 长度不足 16".to_string())?;
    let plain = crypto::aes256_cbc_decrypt_bytes(&cipher, field2.as_bytes(), iv)
        .ok_or_else(|| "AES 解密失败".to_string())?;
    let session_json: Value =
        serde_json::from_slice(&plain).map_err(|_| "JSON 解析失败".to_string())?;
    let Some(obj) = session_json.as_object() else {
        return Err("CSCC session missing required fields.".to_string());
    };
    let cookie = read_json_string_or_number(obj, "cookie");
    let client_time = read_json_string_or_number(obj, "clienttime");
    let server_str = read_json_string_or_number(obj, "serverstr");
    match (cookie, client_time, server_str) {
        (Some(cookie), Some(client_time), Some(server_str))
            if !cookie.is_empty() && !client_time.is_empty() && !server_str.is_empty() =>
        {
            Ok(CsccSession {
                cookie,
                client_time,
                server_str,
                field2: field2.to_string(),
            })
        }
        _ => Err("CSCC session missing required fields.".to_string()),
    }
}

// ===== 会话缓存（30 分钟 TTL / 256 条上限 / 先清过期再 FIFO 淘汰）=====

#[derive(Debug, Clone)]
struct CachedCsccSession {
    session: CsccSession,
    expires_at: i64,
}

#[derive(Debug, Default)]
struct CsccSessionCache {
    entries: HashMap<String, CachedCsccSession>,
    order: VecDeque<String>,
}

fn cscc_session_cache() -> &'static Mutex<CsccSessionCache> {
    static CACHE: OnceLock<Mutex<CsccSessionCache>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(CsccSessionCache::default()))
}

fn lock_cscc_cache() -> MutexGuard<'static, CsccSessionCache> {
    cscc_session_cache()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// 与 .NET `PruneExpiredSessionsLocked` 一致：只从字典移除过期项，`order` 惰性出队。
fn prune_expired_sessions(cache: &mut CsccSessionCache, now: i64) {
    if cache.entries.is_empty() {
        return;
    }
    cache.entries.retain(|_, entry| entry.expires_at > now);
}

fn cache_lookup(cache: &mut CsccSessionCache, cache_key: &str, now: i64) -> Option<CsccSession> {
    prune_expired_sessions(cache, now);
    cache
        .entries
        .get(cache_key)
        .filter(|entry| entry.expires_at > now)
        .map(|entry| entry.session.clone())
}

fn cache_store(cache: &mut CsccSessionCache, cache_key: &str, session: CsccSession, now: i64) {
    prune_expired_sessions(cache, now);
    while cache.entries.len() >= CSCC_MAX_CACHED_SESSIONS && !cache.order.is_empty() {
        if let Some(oldest_key) = cache.order.pop_front() {
            cache.entries.remove(&oldest_key);
        }
    }
    cache.order.push_back(cache_key.to_string());
    cache.entries.insert(
        cache_key.to_string(),
        CachedCsccSession {
            session,
            expires_at: now + CSCC_SESSION_TTL_SECONDS,
        },
    );
}

fn invalidate_cscc_session(cache_key: &str) {
    let mut cache = lock_cscc_cache();
    cache.entries.remove(cache_key);
}

// ===== 请求描述与握手 =====

/// 一次 CSCC 调用的设备维度输入，同时决定会话缓存 key（对齐 .NET `BuildCsccCacheKey`）。
struct CsccDeviceContext<'a> {
    uuid: &'a str,
    mid: &'a str,
    userid: &'a str,
    token: &'a str,
    device_model: &'a str,
    system_version: &'a str,
    screen_width: i64,
    screen_height: i64,
}

impl CsccDeviceContext<'_> {
    /// `md5(JsonSerializer.Serialize([uuid, mid, userid, token, deviceModel,
    /// systemVersion, screenWidth, screenHeight]))`（紧凑 JSON，顺序固定）。
    fn cache_key(&self) -> String {
        let arr = json!([
            self.uuid,
            self.mid,
            self.userid,
            self.token,
            self.device_model,
            self.system_version,
            self.screen_width,
            self.screen_height,
        ]);
        crypto::md5_str(&serde_json::to_string(&arr).unwrap_or_default())
    }
}

struct CsccSendRequest {
    path: &'static str,
    method: reqwest::Method,
    query: BTreeMap<String, String>,
    binary_body: Option<Vec<u8>>,
    /// `Gen` 或 `Post`，决定 User-Agent 里的 `Cscc{kind}`。
    kind: &'static str,
}

/// `RawReportApi.SendCsccRequestAsync`：发送原始字节请求并在业务拒绝/传输失败时
/// 返回 `Err(结果)` 供上层按 stage 直接回传。
async fn send_cscc_request(
    client: &reqwest::Client,
    session: &KgSession,
    system_version: &str,
    request: CsccSendRequest,
) -> Result<CsccResult, CsccResult> {
    let CsccSendRequest {
        path,
        method,
        query,
        binary_body,
        kind,
    } = request;
    let mut req = KgRequest::get(path)
        .method(method)
        .base_url(CSCC_BASE_URL)
        .clear_default_params()
        .clear_default_headers()
        .not_signature()
        .signature_type(SignatureType::None);
    for (key, value) in query {
        req = req.param(key, value);
    }
    if let Some(body) = binary_body {
        req = req.binary_body(body);
    }
    req.content_type = "application/octet-stream".to_string();
    if path != "/v3/qrydid" {
        let user_agent =
            format!("Android{system_version}-1070-{CSCC_VERSION}-18-0-Cscc{kind}-wifi");
        req = req
            .custom_header("KG-Rec", "1")
            .custom_header("User-Agent", user_agent);
    }
    match transport::send_bytes(client, session, &req).await {
        Ok(bytes) => Ok(parse_cscc_response(path, &bytes)),
        Err(error) => Err(CsccResult::stage_error(path, error.to_string(), None)),
    }
}

fn build_qrydid_body(ctx: &CsccDeviceContext<'_>) -> String {
    format!(
        "{{\"machine\":{},\"mid\":{},\"uuid\":{},\"wh\":[{},{}]}}",
        json!(ctx.device_model),
        json!(ctx.mid),
        json!(ctx.uuid),
        ctx.screen_width,
        ctx.screen_height,
    )
}

/// `RawReportApi.CreateCsccSessionAsync`：`/v3/qrydid` → `/v2/gen` → 解密会话。
async fn create_cscc_session(
    client: &reqwest::Client,
    session: &KgSession,
    ctx: &CsccDeviceContext<'_>,
) -> Result<CsccSession, CsccResult> {
    // ---- /v3/qrydid ----
    let t1 = chrono::Utc::now().timestamp();
    let qry_body = build_qrydid_body(ctx);
    let qry_sign = crypto::md5_str(&format!(
        "_t{t1}appid{CSCC_QRYDID_APP_ID}{CSCC_QRYDID_SALT}{qry_body}"
    ));
    let mut qry_query = BTreeMap::new();
    qry_query.insert("appid".to_string(), CSCC_QRYDID_APP_ID.to_string());
    qry_query.insert("_t".to_string(), t1.to_string());
    qry_query.insert("sign".to_string(), qry_sign);

    let device_result = send_cscc_request(
        client,
        session,
        ctx.system_version,
        CsccSendRequest {
            path: "/v3/qrydid",
            method: reqwest::Method::POST,
            query: qry_query,
            binary_body: Some(qry_body.into_bytes()),
            kind: "Gen",
        },
    )
    .await?;
    if !device_result.accepted {
        return Err(device_result);
    }

    let device_raw = device_result.raw;
    let device_id = extract_device_id(device_raw.as_ref()).filter(|value| !value.trim().is_empty());
    let Some(device_id) = device_id else {
        return Err(CsccResult::stage_error(
            "/v3/qrydid",
            "CSCC 未返回 deviceid。",
            device_raw,
        ));
    };

    // ---- /v2/gen ----
    let field2 = random_field2();
    let now = chrono::Utc::now();
    let now_ms = now.timestamp_millis();
    let s_plain = format!("{}\t{field2}\t{now_ms}\t{device_id}", ctx.uuid);
    let s = crypto::rsa_encrypt_pkcs1_base64(s_plain.as_bytes(), true);
    let t2 = now.timestamp();
    let gen_sign = crypto::md5_str(&format!("_t{t2}appid{CSCC_APP_ID}s{s}{CSCC_APP_KEY}"));
    let mut gen_query = BTreeMap::new();
    gen_query.insert("s".to_string(), s);
    gen_query.insert("appid".to_string(), CSCC_APP_ID.to_string());
    gen_query.insert("_t".to_string(), t2.to_string());
    gen_query.insert("sign".to_string(), gen_sign);

    let gen_result = send_cscc_request(
        client,
        session,
        ctx.system_version,
        CsccSendRequest {
            path: "/v2/gen",
            method: reqwest::Method::GET,
            query: gen_query,
            binary_body: None,
            kind: "Gen",
        },
    )
    .await?;
    if !gen_result.accepted {
        return Err(gen_result);
    }

    let gen_raw = gen_result.raw;
    let encrypted_session_base64 =
        extract_string_data(gen_raw.as_ref()).filter(|value| !value.trim().is_empty());
    let Some(encrypted_session_base64) = encrypted_session_base64 else {
        return Err(CsccResult::stage_error(
            "/v2/gen",
            "CSCC 会话响应缺少密文 data。",
            gen_raw,
        ));
    };

    decode_cscc_session(&encrypted_session_base64, &field2, ctx.uuid).map_err(|reason| {
        CsccResult::stage_error(
            "/v2/gen",
            format!("CSCC 会话响应无效: {reason}"),
            gen_raw.clone(),
        )
    })
}

/// 取缓存会话；未命中则完整握手并在成功后写回缓存。
///
/// 不做 in-flight 合并：并发首报可能各自握手一次（可接受，见模块注释）。
async fn get_or_create_cscc_session(
    client: &reqwest::Client,
    session: &KgSession,
    cache_key: &str,
    ctx: &CsccDeviceContext<'_>,
) -> Result<CsccSession, CsccResult> {
    if let Some(cached) = cache_lookup(
        &mut lock_cscc_cache(),
        cache_key,
        chrono::Utc::now().timestamp(),
    ) {
        return Ok(cached);
    }
    let created = create_cscc_session(client, session, ctx).await?;
    cache_store(
        &mut lock_cscc_cache(),
        cache_key,
        created.clone(),
        chrono::Utc::now().timestamp(),
    );
    Ok(created)
}

// ===== 对外入口 =====

/// CSCC lite 真实播放事件上报（`start`/`end`）—— 对应 `ReportClient.ReportListenEventAsync`
/// + `RawReportApi.ReportListenEventAsync`。
///
/// 未登录、参数校验失败、上游拒绝或传输异常均以结果 JSON 返回（不抛 Err）：
/// `{accepted, stage, status, errorCode, message, raw}`。
pub async fn report_listen_event(
    client: &reqwest::Client,
    session: &KgSession,
    event_type: &str,
    mix_song_id: i64,
    duration_ms: Option<i64>,
    state: &str,
) -> AppResult<Value> {
    Ok(
        report_listen_event_result(client, session, event_type, mix_song_id, duration_ms, state)
            .await
            .to_json(),
    )
}

async fn report_listen_event_result(
    client: &reqwest::Client,
    session: &KgSession,
    event_type: &str,
    mix_song_id: i64,
    duration_ms: Option<i64>,
    state: &str,
) -> CsccResult {
    let uid_positive = session
        .userid
        .trim()
        .parse::<i64>()
        .ok()
        .is_some_and(|uid| uid > 0);
    if !session.is_logged_in() || !uid_positive {
        return CsccResult::new(false, "auth", Some(401), Some(401), Some("未登录。"), None);
    }

    // ReportClient.ResolveDeviceIdentity：mid / uuid / deviceModel。
    let identity = resolve_device_identity(session);
    let normalized_uuid = normalize_uuid(Some(&identity.uuid));
    let resolved_model = if identity.device_model.trim().is_empty() {
        CSCC_DEFAULT_DEVICE_MODEL.to_string()
    } else {
        identity.device_model.trim().to_string()
    };
    let resolved_state = if state.trim().is_empty() {
        CSCC_DEFAULT_STATE.to_string()
    } else {
        state.trim().to_string()
    };
    // WebApi ReportController.ListenReport 固定参数（systemVersion=9 / 1920x1080 / 0.0.0.0）。
    let resolved_system_version = CSCC_DEFAULT_SYSTEM_VERSION.to_string();
    let resolved_local_ip = CSCC_DEFAULT_LOCAL_IP.to_string();
    let screen_width = CSCC_SCREEN_WIDTH;
    let screen_height = CSCC_SCREEN_HEIGHT;

    if !is_clean_device_model(&resolved_model)
        || !is_valid_system_version(&resolved_system_version)
        || !(1..=65535).contains(&screen_width)
        || !(1..=65535).contains(&screen_height)
        || !is_valid_ip(&resolved_local_ip)
    {
        return CsccResult::validate_error("CSCC 设备参数无效。");
    }

    if normalized_uuid.is_none()
        || !is_clean_field(&identity.mid)
        || session.token.trim().is_empty()
    {
        return CsccResult::validate_error("CSCC 需要有效的 token、userid、mid 和 32 位 uuid。");
    }
    let uuid = normalized_uuid.unwrap_or_default();

    if mix_song_id <= 0 || (event_type != "start" && event_type != "end") {
        return CsccResult::validate_error("CSCC 需要有效的 mixSongId 与 event=start|end。");
    }

    if event_type == "end"
        && (duration_ms.is_none()
            || duration_ms.is_some_and(|duration| duration < 0)
            || !is_clean_field(&resolved_state))
    {
        return CsccResult::validate_error("CSCC end 事件需要非负整数 durationMs 与有效 state。");
    }

    let ctx = CsccDeviceContext {
        uuid: &uuid,
        mid: &identity.mid,
        userid: &session.userid,
        token: &session.token,
        device_model: &resolved_model,
        system_version: &resolved_system_version,
        screen_width,
        screen_height,
    };
    let cache_key = ctx.cache_key();

    let cscc_session = match get_or_create_cscc_session(client, session, &cache_key, &ctx).await {
        Ok(created) => created,
        Err(result) => {
            invalidate_cscc_session(&cache_key);
            return result;
        }
    };

    let now = chrono::Utc::now();
    let params = CsccPostParams {
        uuid: &uuid,
        mid: &identity.mid,
        userid: &session.userid,
        mix_song_id,
        event_type,
        duration_ms,
        state: &resolved_state,
        device_model: &resolved_model,
        system_version: &resolved_system_version,
        local_ip: &resolved_local_ip,
        now_ms: now.timestamp_millis(),
        now_sec: now.timestamp(),
        ss3_override: None,
    };
    let (query, encrypted) = build_post_packet(&cscc_session, &params);
    let post_result = send_cscc_request(
        client,
        session,
        &resolved_system_version,
        CsccSendRequest {
            path: "/v2/post",
            method: reqwest::Method::POST,
            query,
            binary_body: Some(encrypted),
            kind: "Post",
        },
    )
    .await
    .unwrap_or_else(|result| result);

    if !post_result.accepted {
        invalidate_cscc_session(&cache_key);
    }
    post_result
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::Engine;
    use digest::Digest;
    use flate2::read::ZlibDecoder;
    use std::io::Read;

    const FIXED_UUID: &str = "0123456789abcdef0123456789abcdef";
    const FIXED_SS3: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const FIXED_MID: &str = "12345678901234567890123456789012";

    fn fixed_session() -> CsccSession {
        CsccSession {
            cookie: "cookie-value".to_string(),
            client_time: "1700000000".to_string(),
            server_str: "server-str".to_string(),
            field2: "0123456789abcdef0123456789abcdef".to_string(),
        }
    }

    fn zlib_decompress(data: &[u8]) -> Vec<u8> {
        let mut decoder = ZlibDecoder::new(data);
        let mut out = Vec::new();
        decoder.read_to_end(&mut out).expect("zlib 解压失败");
        out
    }

    /// 把 `plain = line1 \r\n line2 \r\n + zlib(eventBuffer)` 拆成 (header, event)。
    fn split_plain(plain: &[u8]) -> (String, String) {
        let first = plain
            .windows(2)
            .position(|window| window == b"\r\n")
            .expect("header 应有第一个 CRLF");
        let rest = &plain[first + 2..];
        let second = rest
            .windows(2)
            .position(|window| window == b"\r\n")
            .expect("header 应有第二个 CRLF");
        let header_end = first + 2 + second + 2;
        let header = String::from_utf8(plain[..header_end].to_vec()).expect("header 应为 UTF-8");
        let event =
            String::from_utf8(zlib_decompress(&plain[header_end..])).expect("event 应为 UTF-8");
        (header, event)
    }

    fn decrypt_post_body(session: &CsccSession, uuid: &str, encrypted: &[u8]) -> (String, String) {
        let key_hex = crypto::md5_str(&format!(
            "{uuid}{}{}{}",
            session.client_time, session.field2, session.server_str
        ));
        assert_eq!(key_hex.len(), 32);
        let compressed_plain =
            crypto::aes256_cbc_decrypt_bytes(encrypted, key_hex.as_bytes(), &uuid.as_bytes()[..16])
                .expect("密文应可用 keyHex/uuid[..16] 解密");
        let plain = zlib_decompress(&compressed_plain);
        split_plain(&plain)
    }

    // ===== normalize_uuid =====

    #[test]
    fn normalize_uuid_accepts_plain_and_hyphenated_forms() {
        assert_eq!(
            normalize_uuid(Some(FIXED_UUID)),
            Some(FIXED_UUID.to_string())
        );
        assert_eq!(
            normalize_uuid(Some("  11111111-2222-3333-4444-555555555555  ")),
            Some("11111111222233334444555555555555".to_string())
        );
        // 大写字母保留（.NET 不做大小写转换）
        assert_eq!(
            normalize_uuid(Some("ABCDEF0123456789ABCDEF0123456789")),
            Some("ABCDEF0123456789ABCDEF0123456789".to_string())
        );
    }

    #[test]
    fn normalize_uuid_rejects_invalid_inputs() {
        assert_eq!(normalize_uuid(None), None);
        assert_eq!(normalize_uuid(Some("")), None);
        assert_eq!(normalize_uuid(Some("   \t ")), None);
        assert_eq!(normalize_uuid(Some("-")), None);
        // 长度不对：31 / 33 / 去掉连字符后仍不足 32
        assert_eq!(
            normalize_uuid(Some("0123456789abcdef0123456789abcde")),
            None
        );
        assert_eq!(
            normalize_uuid(Some("0123456789abcdef0123456789abcdef0")),
            None
        );
        assert_eq!(
            normalize_uuid(Some("11111111-2222-3333-4444-55555555555")),
            None
        );
        // 非法字符
        assert_eq!(
            normalize_uuid(Some("0123456789abcdef0123456789abcde_")),
            None
        );
        assert_eq!(
            normalize_uuid(Some("0123456789abcdef0123456789abcde中")),
            None
        );
        assert_eq!(
            normalize_uuid(Some("0123456789abcdef0123456789abcde ")),
            None
        );
        // 中间夹空格（不是首尾空白）→ 去连字符后长度/字符校验失败
        assert_eq!(
            normalize_uuid(Some("0123456789abcdef 123456789abcdef")),
            None
        );
    }

    // ===== 校验函数边界 =====

    #[test]
    fn is_clean_field_boundaries() {
        assert!(!is_clean_field(""));
        assert!(is_clean_field("abc"));
        assert!(is_clean_field("  ")); // .NET IsNullOrEmpty 判空，不裁剪
        assert!(is_clean_field("中文 123 / -_."));
        for bad in ["a&b", "a\tb", "a\rb", "a\nb", "&", "\n"] {
            assert!(!is_clean_field(bad), "{bad:?} 应被拒绝");
        }
    }

    #[test]
    fn is_clean_device_model_boundaries() {
        assert!(!is_clean_device_model(""));
        assert!(is_clean_device_model("Pixel 8"));
        assert!(is_clean_device_model("Xiaomi 14 Ultra"));
        let len_128 = "a".repeat(128);
        let len_129 = "a".repeat(129);
        assert!(is_clean_device_model(&len_128));
        assert!(!is_clean_device_model(&len_129));
        assert!(!is_clean_device_model("a&b"));
        assert!(!is_clean_device_model("a\tb"));
        assert!(!is_clean_device_model("a\u{1f}b"));
        assert!(!is_clean_device_model("a\u{7f}b"));
        assert!(!is_clean_device_model("bad\u{0}model"));
        // 0x20（空格）不是控制字符
        assert!(is_clean_device_model(" "));
    }

    #[test]
    fn is_valid_system_version_boundaries() {
        for good in [
            "9",
            "15",
            "0",
            "9.0",
            "9.1.2",
            "14.0.0.1",
            "1234567890123456",
        ] {
            assert!(is_valid_system_version(good), "{good:?} 应合法");
        }
        for bad in [
            "",
            ".",
            "..",
            "9.",
            ".9",
            "9..1",
            "a",
            "9a",
            "9-1",
            "9 1",
            " 9",
            "9.0 ",
            "12345678901234567",
            "1.2.3.4.5.6.7.8.9",
        ] {
            assert!(!is_valid_system_version(bad), "{bad:?} 应非法");
        }
    }

    #[test]
    fn is_valid_ip_boundaries() {
        assert!(is_valid_ip("0.0.0.0"));
        assert!(is_valid_ip("192.168.1.10"));
        assert!(is_valid_ip("::1"));
        assert!(!is_valid_ip(""));
        assert!(!is_valid_ip("999.1.1.1"));
        assert!(!is_valid_ip("not-an-ip"));
    }

    // ===== build_post_packet =====

    #[test]
    fn cscc_line1_zero_pad_is_36_zeros() {
        assert_eq!(CSCC_LINE1_ZERO_PAD.len(), 36);
        assert!(CSCC_LINE1_ZERO_PAD.chars().all(|ch| ch == '0'));
    }

    #[test]
    fn build_post_packet_start_matches_dotnet_and_decrypts_back() {
        let session = fixed_session();
        let params = CsccPostParams {
            uuid: FIXED_UUID,
            mid: FIXED_MID,
            userid: "88888",
            mix_song_id: 987654321,
            event_type: "start",
            duration_ms: None,
            state: "完整播放",
            device_model: "Pixel 8",
            system_version: "9",
            local_ip: "0.0.0.0",
            now_ms: 1_700_000_000_123,
            now_sec: 1_700_000_000,
            ss3_override: Some(FIXED_SS3),
        };
        let (query, encrypted) = build_post_packet(&session, &params);

        let expected_event = [
            "type_id=20431",
            "action=play",
            "fo3=3878,4320,4326,5747,5749,7229,7289,7863",
            "spt=0",
            "sty=手动",
            "mixsongid=987654321",
            "source=46",
            "ivar1=1",
            "fo=/专辑播放页",
            "mid=12345678901234567890123456789012",
            "uuid=0123456789abcdef0123456789abcdef",
            "ss1=1",
            "ss2=1",
            "sys=9",
            "mod=Pixel 8",
            "channelid=18",
            "ip=0.0.0.0",
            "net=1",
            "ver=10597",
            "gitversion=7aa8a76",
            "time=1700000000123",
            "userid=88888",
            "ss3=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        ]
        .join("&");
        let line1 = [
            "4",
            "1",
            FIXED_UUID,
            "0",
            "3116",
            "10597",
            "18",
            "9",
            "Pixel 8",
            FIXED_UUID,
            FIXED_MID,
            "0",
            CSCC_LINE1_ZERO_PAD,
        ]
        .join("\t");
        let line2 = format!(
            "{}\t10048\t0\t1700000000\t1\t88888\t0\t0",
            expected_event.len()
        );
        let header = format!("{line1}\r\n{line2}\r\n");
        let mut expected_plain = header.clone().into_bytes();
        expected_plain.extend_from_slice(&crypto::zlib_compress(expected_event.as_bytes()));

        // query 键与值
        let keys: Vec<&str> = query.keys().map(String::as_str).collect();
        assert_eq!(keys, vec!["_t", "appid", "cookie", "length", "sign"]);
        assert_eq!(query["cookie"], "cookie-value");
        assert_eq!(query["length"], expected_plain.len().to_string());
        assert_eq!(query["appid"], "3116");
        assert_eq!(query["_t"], "1700000000");

        // sign = md5(sorted(k+v, no separator) + LiteSalt + encrypted bytes)
        let sign_prefix = format!(
            "_t1700000000appid3116cookiecookie-valuelength{}{}",
            expected_plain.len(),
            config::LITE_SALT
        );
        let mut sign_input = sign_prefix.into_bytes();
        sign_input.extend_from_slice(&encrypted);
        let mut hasher = md5::Md5::new();
        hasher.update(&sign_input);
        let expected_sign = hex::encode(hasher.finalize());
        assert_eq!(query["sign"], expected_sign);
        assert_eq!(query["sign"].len(), 32);
        assert!(query["sign"]
            .chars()
            .all(|ch| ch.is_ascii_hexdigit() && !ch.is_ascii_uppercase()));

        // 解密验证 plain 的 header 与 event 字段
        let (decoded_header, decoded_event) = decrypt_post_body(&session, FIXED_UUID, &encrypted);
        assert_eq!(decoded_header, header);
        assert_eq!(decoded_event, expected_event);
        // line2 首字段是 eventBuffer 的 UTF-8 字节长度（含中文多字节）
        let first_line2_field = line2.split('\t').next().unwrap_or_default();
        assert_eq!(first_line2_field, expected_event.len().to_string());
    }

    #[test]
    fn build_post_packet_end_matches_dotnet_and_uses_random_ss3_by_default() {
        let session = fixed_session();
        let params = CsccPostParams {
            uuid: FIXED_UUID,
            mid: FIXED_MID,
            userid: "88888",
            mix_song_id: 987654321,
            event_type: "end",
            duration_ms: Some(120_000),
            state: "完整播放",
            device_model: "Pixel 8",
            system_version: "9",
            local_ip: "0.0.0.0",
            now_ms: 1_700_000_000_123,
            now_sec: 1_700_000_000,
            ss3_override: None,
        };
        let (query_a, encrypted_a) = build_post_packet(&session, &params);
        let (query_b, encrypted_b) = build_post_packet(&session, &params);
        // ss3 随机 → 密文与签名不同
        assert_ne!(query_a["sign"], query_b["sign"]);
        assert_ne!(encrypted_a, encrypted_b);

        let (header_a, event_a) = decrypt_post_body(&session, FIXED_UUID, &encrypted_a);
        let fields: Vec<&str> = event_a.split('&').collect();
        assert_eq!(fields.len(), 29);
        assert_eq!(fields[0], "type_id=4");
        assert_eq!(fields[1], "action=play");
        assert_eq!(fields[2], "fo3=3878,4320,4326,5747,5749,7229,7289,7863");
        assert_eq!(fields[3], "duration=120000");
        assert_eq!(fields[4], "svar3=0");
        assert_eq!(fields[5], "svar2=0");
        assert_eq!(fields[6], "fo=我的音乐/主态/自建歌单/RU");
        assert_eq!(fields[7], "sty=手动");
        assert_eq!(fields[8], "state=完整播放");
        assert_eq!(fields[9], "mixsongid=987654321");
        assert_eq!(fields[10], "source=46");
        assert_eq!(fields[11], "ivar3=0");
        assert_eq!(fields[12], "type=1");
        assert_eq!(fields[13], "fs=1.0");
        assert_eq!(fields[14], "ivar1=1");
        assert_eq!(fields[15], format!("mid={FIXED_MID}"));
        assert_eq!(fields[16], format!("uuid={FIXED_UUID}"));
        assert_eq!(
            fields[17..=27].join("&"),
            "ss1=1&ss2=1&sys=9&mod=Pixel 8&channelid=18&ip=0.0.0.0&net=1&ver=10597&gitversion=7aa8a76&time=1700000000123&userid=88888"
        );
        let ss3 = fields[28].strip_prefix("ss3=").expect("最后一项应为 ss3");
        assert_eq!(ss3.len(), 32);
        assert!(ss3
            .chars()
            .all(|ch| ch.is_ascii_hexdigit() && !ch.is_ascii_uppercase()));

        // header：line1 以 	 分隔 13 段，line2 首段 = event 字节长度
        let mut header_lines = header_a.split("\r\n");
        let line1 = header_lines.next().expect("line1");
        let line2 = header_lines.next().expect("line2");
        assert_eq!(line1.split('\t').count(), 13);
        assert_eq!(line1.split('\t').next_back(), Some(CSCC_LINE1_ZERO_PAD));
        assert_eq!(
            line2,
            format!("{}\t10048\t0\t1700000000\t1\t88888\t0\t0", event_a.len())
        );
        // query.length 是 header+压缩事件（未二次压缩）的明文字节长度
        let plain_len: usize = query_a["length"].parse().expect("length 应为数字字符串");
        assert_eq!(
            plain_len,
            header_a.len() + crypto::zlib_compress(event_a.as_bytes()).len()
        );
    }

    #[test]
    fn build_post_packet_end_without_duration_writes_zero() {
        let session = fixed_session();
        let params = CsccPostParams {
            uuid: FIXED_UUID,
            mid: FIXED_MID,
            userid: "88888",
            mix_song_id: 5,
            event_type: "end",
            duration_ms: None,
            state: "跳过",
            device_model: "Pixel 8",
            system_version: "9",
            local_ip: "0.0.0.0",
            now_ms: 1,
            now_sec: 2,
            ss3_override: Some(FIXED_SS3),
        };
        let (_, encrypted) = build_post_packet(&session, &params);
        let (_, event) = decrypt_post_body(&session, FIXED_UUID, &encrypted);
        let fields: Vec<&str> = event.split('&').collect();
        assert_eq!(fields[3], "duration=0");
        assert_eq!(fields[8], "state=跳过");
        assert_eq!(fields[9], "mixsongid=5");
        assert_eq!(fields[28], format!("ss3={FIXED_SS3}"));
    }

    #[test]
    fn build_post_packet_changes_with_ss3_only() {
        let session = fixed_session();
        let make = |ss3: &'static str| CsccPostParams {
            uuid: FIXED_UUID,
            mid: FIXED_MID,
            userid: "88888",
            mix_song_id: 5,
            event_type: "start",
            duration_ms: None,
            state: "完整播放",
            device_model: "Pixel 8",
            system_version: "9",
            local_ip: "0.0.0.0",
            now_ms: 1_700_000_000_123,
            now_sec: 1_700_000_000,
            ss3_override: Some(ss3),
        };
        let (query_a, encrypted_a) = build_post_packet(&session, &make(FIXED_SS3));
        let (query_b, encrypted_b) =
            build_post_packet(&session, &make("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"));
        assert_ne!(query_a["sign"], query_b["sign"]);
        assert_ne!(encrypted_a, encrypted_b);
        // length 是 header + zlib(eventBuffer) 的字节数，随事件内容/压缩结果变化
        for query in [&query_a, &query_b] {
            let length: usize = query["length"].parse().expect("length 应为数字字符串");
            assert!(length > 0);
        }
    }

    // ===== parse_cscc_response =====

    #[test]
    fn parse_cscc_response_empty_and_non_json_are_accepted_without_raw() {
        let r = parse_cscc_response("/v2/post", b"");
        assert_eq!(
            r,
            CsccResult {
                accepted: true,
                stage: "/v2/post".to_string(),
                status: Some(200),
                error_code: Some(0),
                message: None,
                raw: None,
            }
        );
        let r = parse_cscc_response("/v3/qrydid", b"<html>ok</html>");
        assert!(r.accepted);
        assert_eq!(r.stage, "/v3/qrydid");
        assert_eq!(r.status, Some(200));
        assert_eq!(r.error_code, Some(0));
        assert!(r.message.is_none());
        assert!(r.raw.is_none());
    }

    #[test]
    fn parse_cscc_response_non_object_json_is_accepted_with_raw() {
        let r = parse_cscc_response("/v2/gen", b"[1,2,3]");
        assert!(r.accepted);
        assert_eq!(r.stage, "/v2/gen");
        assert_eq!(r.status, Some(200));
        assert_eq!(r.error_code, Some(0));
        assert!(r.message.is_none());
        assert_eq!(r.raw, Some(json!([1, 2, 3])));
    }

    #[test]
    fn parse_cscc_response_object_success_and_status_defaults() {
        // 无 status / error_code → 200 / 0
        let r = parse_cscc_response("/v3/qrydid", br#"{"data":{"deviceid":"dev"}}"#);
        assert!(r.accepted);
        assert_eq!(r.status, Some(200));
        assert_eq!(r.error_code, Some(0));
        assert!(r.message.is_none());
        assert_eq!(r.raw, Some(json!({"data": {"deviceid": "dev"}})));

        // status=1, error_code=0 → 保留 status 1
        let r = parse_cscc_response(
            "/v2/post",
            br#"{"status":1,"error_code":0,"msg":"ignored"}"#,
        );
        assert!(r.accepted);
        assert_eq!(r.status, Some(1));
        assert_eq!(r.error_code, Some(0));
        assert!(r.message.is_none());

        // status=200 → 200；非 0/非错误码的状态不拒绝
        let r = parse_cscc_response("/v2/post", br#"{"status":"200"}"#);
        assert!(r.accepted);
        assert_eq!(r.status, Some(200));
        let r = parse_cscc_response("/v2/post", br#"{"status":3}"#);
        assert!(r.accepted);
        assert_eq!(r.status, Some(3));
        assert_eq!(r.error_code, Some(0));
    }

    #[test]
    fn parse_cscc_response_object_rejections() {
        // status == 0 → 拒绝，status 归一为 502，errorCode 缺省 0
        let r = parse_cscc_response("/v2/post", br#"{"status":0,"errmsg":"bad post"}"#);
        assert!(!r.accepted);
        assert_eq!(r.stage, "/v2/post");
        assert_eq!(r.status, Some(502));
        assert_eq!(r.error_code, Some(0));
        assert_eq!(r.message.as_deref(), Some("bad post"));
        assert_eq!(r.raw, Some(json!({"status": 0, "errmsg": "bad post"})));

        // error_code != 0
        let r = parse_cscc_response(
            "/v2/post",
            br#"{"status":1,"error_code":5,"message":"nope"}"#,
        );
        assert!(!r.accepted);
        assert_eq!(r.status, Some(502));
        assert_eq!(r.error_code, Some(5));
        assert_eq!(r.message.as_deref(), Some("nope"));

        // errcode 别名 + 字符串数字
        let r = parse_cscc_response("/v2/gen", br#"{"errcode":"7","reason":"r"}"#);
        assert!(!r.accepted);
        assert_eq!(r.status, Some(502));
        assert_eq!(r.error_code, Some(7));
        assert_eq!(r.message.as_deref(), Some("r"));

        // error_code 优先于 errcode
        let r = parse_cscc_response("/v2/post", br#"{"error_code":0,"errcode":9}"#);
        assert!(r.accepted);
        assert_eq!(r.error_code, Some(0));

        // status 为字符串 "0" 同样拒绝；message 取首个非空（数字也可）
        let r = parse_cscc_response("/v2/post", br#"{"status":"0","msg":"","message":123}"#);
        assert!(!r.accepted);
        assert_eq!(r.status, Some(502));
        assert_eq!(r.message.as_deref(), Some("123"));

        // 被拒绝但没有任何错误文案 → message null
        let r = parse_cscc_response("/v2/post", br#"{"status":0}"#);
        assert!(!r.accepted);
        assert_eq!(r.message, None);

        // 文案优先级 msg > message > errmsg > error > reason
        let r = parse_cscc_response(
            "/v2/post",
            br#"{"status":0,"msg":"a","message":"b","errmsg":"c","error":"d","reason":"e"}"#,
        );
        assert_eq!(r.message.as_deref(), Some("a"));
        let r = parse_cscc_response(
            "/v2/post",
            br#"{"status":0,"errmsg":"c","error":"d","reason":"e"}"#,
        );
        assert_eq!(r.message.as_deref(), Some("c"));
        let r = parse_cscc_response("/v2/post", br#"{"status":0,"reason":"e"}"#);
        assert_eq!(r.message.as_deref(), Some("e"));
    }

    #[test]
    fn cscc_result_to_json_uses_camel_case_fields() {
        let r = CsccResult::new(false, "validate", Some(400), Some(400), Some("bad"), None);
        let v = r.to_json();
        assert_eq!(
            v,
            json!({
                "accepted": false,
                "stage": "validate",
                "status": 400,
                "errorCode": 400,
                "message": "bad",
                "raw": null,
            })
        );
        let ok = parse_cscc_response("/v2/post", b"");
        let v = ok.to_json();
        assert_eq!(v["accepted"], json!(true));
        assert_eq!(v["stage"], json!("/v2/post"));
        assert_eq!(v["status"], json!(200));
        assert_eq!(v["errorCode"], json!(0));
        assert_eq!(v["message"], Value::Null);
        assert_eq!(v["raw"], Value::Null);
        // 仅 6 个顶层键
        assert_eq!(v.as_object().map(Map::len), Some(6));
    }

    // ===== extract / decode =====

    #[test]
    fn extract_device_id_reads_string_or_number_only_from_data_object() {
        assert_eq!(
            extract_device_id(Some(&json!({"data": {"deviceid": "dev-1"}}))),
            Some("dev-1".to_string())
        );
        assert_eq!(
            extract_device_id(Some(&json!({"data": {"deviceid": 12345}}))),
            Some("12345".to_string())
        );
        assert_eq!(extract_device_id(Some(&json!({"data": {}}))), None);
        assert_eq!(extract_device_id(Some(&json!({"deviceid": "x"}))), None);
        assert_eq!(extract_device_id(Some(&json!({"data": "x"}))), None);
        assert_eq!(
            extract_device_id(Some(&json!({"data": {"deviceid": true}}))),
            None
        );
        assert_eq!(extract_device_id(Some(&json!([]))), None);
        assert_eq!(extract_device_id(None), None);
    }

    #[test]
    fn extract_string_data_requires_string_data_field() {
        assert_eq!(
            extract_string_data(Some(&json!({"data": "YWJj"}))),
            Some("YWJj".to_string())
        );
        assert_eq!(extract_string_data(Some(&json!({"data": 123}))), None);
        assert_eq!(extract_string_data(Some(&json!({"data": {"x": 1}}))), None);
        assert_eq!(extract_string_data(Some(&json!(["YWJj"]))), None);
        assert_eq!(extract_string_data(None), None);
    }

    #[test]
    fn decode_cscc_session_roundtrip_and_failures() {
        let field2 = "0123456789abcdef0123456789abcdef";
        let json = br#"{"cookie":"ck","clienttime":1700000000,"serverstr":"srv"}"#;
        let cipher =
            crypto::aes256_cbc_encrypt_bytes(json, field2.as_bytes(), &FIXED_UUID.as_bytes()[..16])
                .expect("加密");
        let b64 = base64::engine::general_purpose::STANDARD.encode(&cipher);

        let session = decode_cscc_session(&b64, field2, FIXED_UUID).expect("应解码成功");
        assert_eq!(session.cookie, "ck");
        assert_eq!(session.client_time, "1700000000");
        assert_eq!(session.server_str, "srv");
        assert_eq!(session.field2, field2);

        // .NET Convert.FromBase64String 忽略空白
        let wrapped = format!("  {b64}\n");
        assert!(decode_cscc_session(&wrapped, field2, FIXED_UUID).is_ok());

        // 非法 base64
        assert_eq!(
            decode_cscc_session("!!!not-base64!!!", field2, FIXED_UUID),
            Err("base64 解码失败".to_string())
        );

        // uuid 太短
        assert!(decode_cscc_session(&b64, field2, "short").is_err());

        // 错误 key（AES 解密失败或解出的明文非 JSON）
        let wrong_field2 = "ffffffffffffffffffffffffffffffff";
        assert!(decode_cscc_session(&b64, wrong_field2, FIXED_UUID).is_err());

        // 缺少必要字段
        let missing = br#"{"cookie":"ck","clienttime":"1"}"#;
        let cipher2 = crypto::aes256_cbc_encrypt_bytes(
            missing,
            field2.as_bytes(),
            &FIXED_UUID.as_bytes()[..16],
        )
        .expect("加密");
        let b64_2 = base64::engine::general_purpose::STANDARD.encode(cipher2);
        assert_eq!(
            decode_cscc_session(&b64_2, field2, FIXED_UUID),
            Err("CSCC session missing required fields.".to_string())
        );

        // 字段为空字符串同样视为缺失
        let empty_field = br#"{"cookie":"","clienttime":"1","serverstr":"s"}"#;
        let cipher3 = crypto::aes256_cbc_encrypt_bytes(
            empty_field,
            field2.as_bytes(),
            &FIXED_UUID.as_bytes()[..16],
        )
        .expect("加密");
        let b64_3 = base64::engine::general_purpose::STANDARD.encode(cipher3);
        assert!(decode_cscc_session(&b64_3, field2, FIXED_UUID).is_err());

        // 明文不是 JSON
        let not_json = b"not-json";
        let cipher4 = crypto::aes256_cbc_encrypt_bytes(
            not_json,
            field2.as_bytes(),
            &FIXED_UUID.as_bytes()[..16],
        )
        .expect("加密");
        let b64_4 = base64::engine::general_purpose::STANDARD.encode(cipher4);
        assert_eq!(
            decode_cscc_session(&b64_4, field2, FIXED_UUID),
            Err("JSON 解析失败".to_string())
        );
    }

    // ===== 缓存 key / TTL / 淘汰 =====

    #[test]
    fn cache_key_is_md5_of_compact_json_array_in_fixed_field_order() {
        let make = |width: i64, height: i64| CsccDeviceContext {
            uuid: FIXED_UUID,
            mid: "1234567890",
            userid: "88888",
            token: "tok",
            device_model: "Pixel 8",
            system_version: "9",
            screen_width: width,
            screen_height: height,
        };
        let literal =
            format!(r#"["{FIXED_UUID}","1234567890","88888","tok","Pixel 8","9",1920,1080]"#);
        let key = make(1920, 1080).cache_key();
        let expected = crypto::md5_str(&literal);
        assert_eq!(key, expected);
        assert_eq!(key.len(), 32);
        // 稳定可复现
        assert_eq!(key, make(1920, 1080).cache_key());
        // 数字不按字符串序列化
        let quoted =
            format!(r#"["{FIXED_UUID}","1234567890","88888","tok","Pixel 8","9","1920","1080"]"#);
        assert_ne!(key, crypto::md5_str(&quoted));
        // 任一字段变化 → key 变化
        assert_ne!(key, make(1920, 1081).cache_key());
        assert_ne!(key, make(1080, 1080).cache_key());
        let other_model = CsccDeviceContext {
            device_model: "Pixel 9",
            ..CsccDeviceContext {
                uuid: FIXED_UUID,
                mid: "1234567890",
                userid: "88888",
                token: "tok",
                device_model: "Pixel 8",
                system_version: "9",
                screen_width: 1920,
                screen_height: 1080,
            }
        };
        assert_ne!(key, other_model.cache_key());
    }

    fn test_session(tag: &str) -> CsccSession {
        CsccSession {
            cookie: format!("ck-{tag}"),
            client_time: "1700000000".to_string(),
            server_str: "srv".to_string(),
            field2: "0123456789abcdef0123456789abcdef".to_string(),
        }
    }

    #[test]
    fn cache_lookup_honors_ttl_and_prunes_expired_entries() {
        let mut cache = CsccSessionCache::default();
        cache_store(&mut cache, "k1", test_session("1"), 1_000);
        // TTL 内命中
        assert_eq!(
            cache_lookup(&mut cache, "k1", 1_000 + CSCC_SESSION_TTL_SECONDS - 1).map(|s| s.cookie),
            Some("ck-1".to_string())
        );
        // 恰好到 TTL 视为过期（ExpiresAt <= now）
        assert!(cache_lookup(&mut cache, "k1", 1_000 + CSCC_SESSION_TTL_SECONDS).is_none());
        // 清理只删字典，order 保留（惰性出队，对齐 .NET）
        assert!(cache.entries.is_empty());
        assert_eq!(cache.order.len(), 1);
        // 未命中不 panic
        assert!(cache_lookup(&mut cache, "missing", 1_000).is_none());
    }

    #[test]
    fn cache_store_evicts_oldest_fifo_when_full() {
        let mut cache = CsccSessionCache::default();
        for i in 0..CSCC_MAX_CACHED_SESSIONS {
            cache_store(
                &mut cache,
                &format!("key-{i}"),
                test_session(&i.to_string()),
                10_000,
            );
        }
        assert_eq!(cache.entries.len(), CSCC_MAX_CACHED_SESSIONS);
        assert!(cache_lookup(&mut cache, "key-0", 10_001).is_some());

        cache_store(&mut cache, "key-overflow", test_session("overflow"), 10_001);
        assert_eq!(cache.entries.len(), CSCC_MAX_CACHED_SESSIONS);
        assert!(!cache.entries.contains_key("key-0"));
        assert!(cache.entries.contains_key("key-1"));
        assert!(cache.entries.contains_key("key-overflow"));
        assert!(cache_lookup(&mut cache, "key-0", 10_002).is_none());
    }

    #[test]
    fn cache_store_prunes_expired_before_capacity_eviction() {
        let mut cache = CsccSessionCache::default();
        // 先塞满过期条目（t=0，TTL 1800）
        for i in 0..CSCC_MAX_CACHED_SESSIONS {
            cache_store(&mut cache, &format!("expired-{i}"), test_session("e"), 0);
        }
        // 在 t=2_000 插入：先清理全部过期项，无需淘汰新条目
        cache_store(&mut cache, "fresh", test_session("fresh"), 2_000);
        assert_eq!(cache.entries.len(), 1);
        assert!(cache.entries.contains_key("fresh"));
        // order 中残留的过期 key 不影响查询
        assert!(cache_lookup(&mut cache, "expired-0", 2_001).is_none());
        assert_eq!(
            cache_lookup(&mut cache, "fresh", 2_001).map(|s| s.cookie),
            Some("ck-fresh".to_string())
        );
    }

    #[test]
    fn invalidate_removes_global_cache_entry_without_panicking() {
        let key = "test-invalidate-key";
        cache_store(&mut lock_cscc_cache(), key, test_session("inv"), 50_000);
        assert!(cache_lookup(&mut lock_cscc_cache(), key, 50_001).is_some());
        invalidate_cscc_session(key);
        assert!(cache_lookup(&mut lock_cscc_cache(), key, 50_002).is_none());
        // 不存在的 key 也不 panic
        invalidate_cscc_session("test-invalidate-key-missing");
    }
}
