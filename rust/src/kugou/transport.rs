//! 上游传输层 —— 对应 .NET 的 `KgSignatureHandler`（注入逻辑）+ `KgHttpTransport`（发送）。
//!
//! 这是整个代理的"心脏"：把一个 [`KgRequest`]（描述要怎么打酷狗）加上
//! **设备身份 / 默认参数 / 签名 / 反风控 header**，真正发出去并拿回 JSON。
//!
//! 注入顺序严格对齐 .NET（错一步签名就废）：
//! 1. 解析设备身份 dfid → mid → uuid（dfid 优先级：override > specific > session）
//! 2. 注入默认参数 appid/clientver/dfid/mid/uuid/userid/clienttime/token（除非 clear_default_params）
//! 3. V5 端点额外加 `key` 参数（md5(hash+V5KeySalt+AppId+mid+userid)）
//! 4. 重建 POST body（JSON / raw / binary）作为签名输入
//! 5. 按 SignatureType 计算签名，写入 params["signature"]
//! 6. 用合并后的参数重写查询串
//! 7. 注入 header：x-router / User-Agent / dfid / mid / clienttime / kg-rc / kg-thash / kg-rec / kg-rf
//! 8. 发送，读响应字节，解析为 JSON

use std::collections::BTreeMap;
use std::time::{SystemTime, UNIX_EPOCH};

use reqwest::{Client, Method, StatusCode};

use crate::error::{AppError, AppResult};
use crate::kugou::{
    api_response, config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer,
};

/// 当前 Unix 秒。供注入 clienttime（秒）用。
pub fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// 把合并后的参数编码为查询串：`k1=v1&k2=v2`，value 做 RFC3986 转义。
/// .NET 用 `Uri.EscapeDataString`，等价 reqwest 的 percent-encoding（默认即 RFC3986）。
fn build_query(params: &BTreeMap<String, String>) -> String {
    params
        .iter()
        .map(|(k, v)| {
            format!(
                "{}={}",
                percent_encode_rfc3986(k),
                percent_encode_rfc3986(v)
            )
        })
        .collect::<Vec<_>>()
        .join("&")
}

/// RFC3986 percent-encoding：未保留字符 [A-Za-z0-9-._~] 不转义，其余全部 %HH。
/// 等价 .NET `Uri.EscapeDataString`。
fn percent_encode_rfc3986(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for &b in s.as_bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                out.push(b as char);
            }
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

/// custom_headers 中是否存在名为 `header_name` 的 header（大小写不敏感）。
fn has_custom_header(req: &KgRequest, header_name: &str) -> bool {
    req.custom_headers
        .as_ref()
        .is_some_and(|h| h.keys().any(|k| k.eq_ignore_ascii_case(header_name)))
}

/// 是否应注入某个默认 header（对齐 .NET SignatureHandler）：
/// - `clear_default_headers == true`：一律不注入（含 Cookie）；
/// - 否则仅当 custom_headers 中不存在同名 header（大小写不敏感）时注入。
fn default_header_enabled(req: &KgRequest, header_name: &str) -> bool {
    !req.clear_default_headers && !has_custom_header(req, header_name)
}

/// 对齐 .NET `HttpResponseMessage.EnsureSuccessStatusCode()`：
/// 仅 2xx 视为成功，其余状态返回包含状态码的 `AppError::Upstream`。
fn ensure_success_status(status: StatusCode) -> AppResult<()> {
    if status.is_success() {
        Ok(())
    } else {
        Err(AppError::Upstream(format!(
            "上游 HTTP 状态异常: {}",
            status.as_u16()
        )))
    }
}

/// 发送一个 [`KgRequest`]，返回上游**原始响应字节**（不解析 JSON、不做 api_response 解包）。
///
/// 对应 .NET 的 `KgHttpTransport.SendBytesAsync` + `KgSignatureHandler.SendAsync` 合体。
/// `client` 是共享的 reqwest 连接池，`session` 是当前调用方的会话。
pub async fn send_bytes(
    client: &Client,
    session: &KgSession,
    req: &KgRequest,
) -> AppResult<Vec<u8>> {
    let now = now_secs();

    // ===== 步骤 1：解析设备身份 =====
    let dfid = req
        .session_overrides
        .as_ref()
        .and_then(|o| o.get("dfid"))
        .cloned()
        .or_else(|| req.specific_dfid.clone())
        .unwrap_or_else(|| session.dfid.clone());
    let (mid, uuid) = KgSession::derive_device_identity(&dfid);

    let userid = req
        .session_overrides
        .as_ref()
        .and_then(|o| o.get("userid"))
        .cloned()
        .unwrap_or_else(|| session.userid.clone());
    let token = req
        .session_overrides
        .as_ref()
        .and_then(|o| o.get("token"))
        .cloned()
        .unwrap_or_else(|| session.token.clone());

    // ===== 步骤 2：合并参数 + 注入默认参数 =====
    let mut merged: BTreeMap<String, String> = req.params.clone();
    if !req.clear_default_params {
        merged
            .entry("appid".into())
            .or_insert_with(|| config::APP_ID.into());
        merged
            .entry("clientver".into())
            .or_insert_with(|| config::CLIENT_VER.into());
        merged.entry("dfid".into()).or_insert(dfid.clone());
        merged.entry("mid".into()).or_insert(mid.clone());
        merged.entry("uuid".into()).or_insert(uuid.clone());
        merged.entry("userid".into()).or_insert(userid.clone());
        merged
            .entry("clienttime".into())
            .or_insert_with(|| now.to_string());
        if !token.is_empty() {
            merged.entry("token".into()).or_insert(token.clone());
        }
    }

    // ===== 步骤 3：V5 额外 key 参数 =====
    if req.signature_type == SignatureType::V5 && merged.contains_key("hash") {
        let param_mid = merged.get("mid").cloned().unwrap_or_else(|| mid.clone());
        let param_userid = merged
            .get("userid")
            .cloned()
            .unwrap_or_else(|| userid.clone());
        let hash = merged.get("hash").cloned().unwrap_or_default();
        merged.insert(
            "key".into(),
            signer::calc_v5_key(&hash, &param_userid, &param_mid),
        );
    }

    // ===== 步骤 4：重建 body 作为签名输入 =====
    let json_body: String = if let Some(raw) = &req.raw_body {
        raw.clone()
    } else if let Some(bin) = &req.binary_body {
        use base64::Engine;
        base64::engine::general_purpose::STANDARD.encode(bin)
    } else if let Some(body) = &req.body {
        serde_json::to_string(body).unwrap_or_default()
    } else {
        String::new()
    };

    // ===== 步骤 5：签名 =====
    if !req.not_signature && req.signature_type != SignatureType::None {
        let salt = if req.signature_type == SignatureType::OfficialAndroid {
            config::OFFICIAL_SALT
        } else {
            config::LITE_SALT
        };
        let signature = if req.signature_type == SignatureType::Web {
            signer::calc_web_qr_signature(&merged)
        } else if req.binary_body.is_some() {
            let bin = req.binary_body.as_ref().unwrap();
            signer::calc_post_signature_binary(&merged, bin, salt)
        } else {
            signer::calc_post_signature(&merged, &json_body, salt)
        };
        if !signature.is_empty() {
            merged.insert("signature".into(), signature);
        }
    }

    // ===== 步骤 6：构建 URL =====
    let base = req
        .base_url
        .clone()
        .unwrap_or_else(|| config::DEFAULT_GATEWAY.to_string());
    let base = base.trim_end_matches('/');
    let path = req.path.trim_start_matches('/');
    let query = build_query(&merged);
    let url = format!("{}/{}?{}", base, path, query);

    // ===== 步骤 7：构建请求 + header =====
    // 对齐 .NET KgHttpTransport：按请求描述的实际 HTTP 方法发送（含 DELETE 等，
    // 例如 youth 频道取消订阅使用 DELETE），不得把非 GET 一律降级为 POST。
    let method = req.method.clone();
    let mut builder = client.request(method, &url);

    // x-router 保持现有逻辑：clear_default_headers 为 true 时也仅在显式指定时注入
    if let Some(router) = &req.specific_router {
        builder = builder.header("x-router", router);
    }
    if default_header_enabled(req, "User-Agent") {
        builder = builder.header("User-Agent", config::USER_AGENT);
    }
    if default_header_enabled(req, "dfid") {
        builder = builder.header("dfid", &dfid);
    }
    if default_header_enabled(req, "mid") {
        builder = builder.header("mid", &mid);
    }
    if let Some(ct) = merged.get("clienttime") {
        if default_header_enabled(req, "clienttime") {
            builder = builder.header("clienttime", ct);
        }
    }
    if default_header_enabled(req, "kg-rc") {
        builder = builder.header("kg-rc", config::KG_RC);
    }
    if default_header_enabled(req, "kg-thash") {
        builder = builder.header("kg-thash", config::KG_THASH);
    }
    if default_header_enabled(req, "kg-rec") {
        builder = builder.header("kg-rec", config::KG_REC);
    }
    if default_header_enabled(req, "kg-rf") {
        builder = builder.header("kg-rf", config::KG_RF);
    }
    if default_header_enabled(req, "Cookie") {
        let cookie = format!(
            "userid={uid}; token={tok}; vip_type={vt}; vip_token={vtt}",
            uid = session.userid,
            tok = session.token,
            vt = session.vip_type,
            vtt = session.vip_token,
        );
        builder = builder.header("Cookie", cookie);
    }

    if let Some(custom) = &req.custom_headers {
        for (k, v) in custom {
            builder = builder.header(k, v);
        }
    }

    if req.method != Method::GET {
        if let Some(bin) = &req.binary_body {
            builder = builder
                .header("Content-Type", &req.content_type)
                .body(bin.clone());
        } else if let Some(raw) = &req.raw_body {
            builder = builder
                .header("Content-Type", &req.content_type)
                .body(raw.clone());
        } else if let Some(body) = &req.body {
            builder = builder
                .header("Content-Type", &req.content_type)
                .body(serde_json::to_vec(body).unwrap_or_default());
        }
    }

    // ===== 步骤 8：发送 =====
    let resp = builder
        .send()
        .await
        .map_err(|e| AppError::Upstream(format!("HTTP 发送失败: {e}")))?;

    // 对齐 .NET SendOnceAsync / SendBytesOnceAsync 的 EnsureSuccessStatusCode()
    let status = resp.status();
    ensure_success_status(status)?;

    let bytes = resp
        .bytes()
        .await
        .map_err(|e| AppError::Upstream(format!("读取响应失败: {e}")))?;

    Ok(bytes.to_vec())
}

/// 发送一个 [`KgRequest`]，返回上游响应 JSON（已做 data 提升的透传语义）。
///
/// 对应 .NET 的 `KgHttpTransport.SendAsync`：原始字节由 [`send_bytes`] 取回，
/// JSON 解析失败时按 `{"__raw_base64__": ...}` 包装，再走 `api_response::parse`。
pub async fn send(
    client: &Client,
    session: &KgSession,
    req: &KgRequest,
) -> AppResult<serde_json::Value> {
    let bytes = send_bytes(client, session, req).await?;
    let root = crypto::parse_json_or_wrap_raw_response(&bytes);

    Ok(match api_response::parse(root) {
        api_response::ParsedResponse::Success(v) => v,
        api_response::ParsedResponse::Failure {
            status,
            err_code,
            root,
        } => {
            tracing::warn!(
                path = %req.path,
                status = ?status,
                err_code = ?err_code,
                "上游酷狗返回非成功状态"
            );
            root
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rfc3986_encoding_matches_uri_escapedatastring() {
        assert_eq!(percent_encode_rfc3986("abc-_."), "abc-_.");
        assert_eq!(percent_encode_rfc3986("a b"), "a%20b");
        assert_eq!(percent_encode_rfc3986("a&b"), "a%26b");
        assert_eq!(percent_encode_rfc3986("中"), "%E4%B8%AD");
    }

    #[test]
    fn build_query_sorts_and_encodes() {
        let mut m = BTreeMap::new();
        m.insert("q".into(), "周杰伦".into());
        m.insert("page".into(), "1".into());
        let q = build_query(&m);
        assert_eq!(q, "page=1&q=%E5%91%A8%E6%9D%B0%E4%BC%A6");
    }

    const DEFAULT_HEADERS: [&str; 9] = [
        "User-Agent",
        "dfid",
        "mid",
        "clienttime",
        "kg-rc",
        "kg-thash",
        "kg-rec",
        "kg-rf",
        "Cookie",
    ];

    #[test]
    fn clear_default_headers_disables_every_default_header() {
        let req = KgRequest::get("/v3/search/song").clear_default_headers();
        assert!(req.clear_default_headers);
        for name in DEFAULT_HEADERS {
            assert!(
                !default_header_enabled(&req, name),
                "{name} 在 clear_default_headers 下不应注入"
            );
        }
    }

    #[test]
    fn default_headers_enabled_when_not_cleared() {
        let req = KgRequest::get("/v3/search/song");
        assert!(!req.clear_default_headers);
        for name in DEFAULT_HEADERS {
            assert!(default_header_enabled(&req, name), "{name} 应默认注入");
        }
    }

    #[test]
    fn custom_headers_override_defaults_case_insensitively() {
        let req = KgRequest::get("/v3/search/song")
            .custom_header("user-agent", "custom-ua")
            .custom_header("DFID", "custom-dfid")
            .custom_header("Kg-Rf", "custom-rf")
            .custom_header("COOKIE", "custom-cookie");
        // 被自定义头覆盖（大小写不敏感）的默认头不注入
        assert!(!default_header_enabled(&req, "User-Agent"));
        assert!(!default_header_enabled(&req, "dfid"));
        assert!(!default_header_enabled(&req, "kg-rf"));
        assert!(!default_header_enabled(&req, "Cookie"));
        // 未被覆盖的默认头仍然注入
        for name in ["mid", "clienttime", "kg-rc", "kg-thash", "kg-rec"] {
            assert!(default_header_enabled(&req, name), "{name} 应仍注入");
        }
    }

    #[test]
    fn clear_default_headers_wins_over_custom_headers() {
        let req = KgRequest::get("/x")
            .custom_header("user-agent", "custom-ua")
            .clear_default_headers();
        for name in DEFAULT_HEADERS {
            assert!(!default_header_enabled(&req, name));
        }
    }

    #[test]
    fn ensure_success_status_accepts_2xx_and_rejects_non_2xx() {
        for status in [
            StatusCode::OK,
            StatusCode::CREATED,
            StatusCode::NO_CONTENT,
            StatusCode::from_u16(299).unwrap(),
        ] {
            assert!(ensure_success_status(status).is_ok(), "{status} 应视为成功");
        }
        for status in [
            StatusCode::MOVED_PERMANENTLY,
            StatusCode::BAD_REQUEST,
            StatusCode::NOT_FOUND,
            StatusCode::INTERNAL_SERVER_ERROR,
            StatusCode::BAD_GATEWAY,
        ] {
            let result = ensure_success_status(status);
            let Err(err) = result else {
                panic!("{status} 应返回 Err");
            };
            let msg = err.to_string();
            assert!(
                msg.contains(&status.as_u16().to_string()),
                "错误文案应包含状态码，实际: {msg}"
            );
        }
    }
}
