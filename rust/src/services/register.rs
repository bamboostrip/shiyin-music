//! 设备注册（V2 风控接口）—— 1:1 对应 .NET `Protocol/Raw/RawDeviceApi.cs` 的
//! `RegisterDevAsync` 与 `Clients/RegisterClient.cs` 的 `InitDeviceAsync` /
//! `RegisterDeviceAsync`。
//!
//! 流程：
//! 1. 构造虚拟硬件信息 JSON（字段/顺序/类型与 .NET `JsonObject` 完全一致）；
//! 2. `crypto::playlist_aes_encrypt`（AES-128-CBC，base64 密文，随机 6 位小写 temp_key）；
//! 3. `p` = RSA PKCS#1 v1.5（Lite 公钥）加密紧凑 JSON
//!    `{"aes":temp_key,"uid":userid,"token":token}` 后转大写；
//! 4. `POST https://userservice.kugou.com/risk/v2/r_register_dev`，
//!    `Content-Type: text/plain`，dfid 固定 `-`，**走默认签名（不 not_signature）**；
//! 5. `transport::send_bytes` 取原始字节，先用 temp_key 做 AES 响应解密，
//!    失败则回退 `parse_json_or_wrap_raw_response`。

use serde_json::Value;

use crate::error::AppResult;
use crate::kugou::{
    config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    transport,
};

/// 注册成功后由调用方写回 `KgSession` 的设备身份三元组。
///
/// `init_device` 不直接改 `session`（入参为只读引用）：引擎接线时若拿到
/// `Some(device)`，需自行写入 `session.dfid / session.mid / session.uuid` 并持久化
/// （对应 .NET `RegisterClient.RegisterDeviceAsync` 里的 `_sessionManager.Persist()`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RegisteredDevice {
    pub dfid: String,
    pub mid: String,
    pub uuid: String,
}

/// 用 serde_json 转义一个字符串为 JSON 字面量（含引号）。
fn json_string(value: &str) -> String {
    serde_json::to_string(value).expect("字符串 JSON 转义不会失败")
}

/// 虚拟硬件信息 JSON：31 个字段（13 个基础字段 + 9 组传感器各 false/""），
/// 字段顺序、数值类型与 .NET `RawDeviceApi.RegisterDevAsync` 的 `hardwareInfo`
/// 逐项一致；`imei` 与 `uuid` 均为 `session.install_guid`。
fn build_hardware_json(install_guid: &str) -> String {
    let guid = json_string(install_guid);
    format!(
        concat!(
            r#"{{"availableRamSize":4983533568,"availableRomSize":48114719,"availableSDSize":48114717,"#,
            r#""basebandVer":"","batteryLevel":100,"batteryStatus":3,"brand":"Redmi","buildSerial":"unknown","#,
            r#""device":"marble","imei":{guid},"imsi":"","manufacturer":"Xiaomi","uuid":{guid},"#,
            r#""accelerometer":false,"accelerometerValue":"","gravity":false,"gravityValue":"","#,
            r#""gyroscope":false,"gyroscopeValue":"","light":false,"lightValue":"","#,
            r#""magnetic":false,"magneticValue":"","orientation":false,"orientationValue":"","#,
            r#""pressure":false,"pressureValue":"","step_counter":false,"step_counterValue":"","#,
            r#""temperature":false,"temperatureValue":""}}"#
        ),
        guid = guid
    )
}

/// `p` 载荷明文：键顺序固定为 `aes` / `uid` / `token`，字符串用 serde_json 转义。
fn build_p_payload(temp_key: &str, uid: &str, token: &str) -> String {
    format!(
        r#"{{"aes":{},"uid":{},"token":{}}}"#,
        json_string(temp_key),
        json_string(uid),
        json_string(token)
    )
}

/// 构造注册请求（纯函数，`client_time` 可注入便于单测）。
fn build_register_dev_request(
    session: &KgSession,
    enc: &crypto::AesEncryptResult,
    client_time: i64,
) -> KgRequest {
    let p_payload = build_p_payload(&enc.temp_key, &session.userid, &session.token);
    let p = crypto::rsa_encrypt_pkcs1(&p_payload, true).to_uppercase();
    let mut req = KgRequest::get("/risk/v2/r_register_dev")
        .method(reqwest::Method::POST)
        .base_url("https://userservice.kugou.com")
        .param("part", "1")
        .param("platid", "1")
        .param("p", p)
        .param("clientver", config::CLIENT_VER)
        .param("clienttime", client_time.to_string())
        .param("appid", config::APP_ID)
        .raw_body(enc.cipher_text.clone())
        // 对齐 .NET：SignatureType.Default，且不设置 NotSignature（默认参与签名）
        .signature_type(SignatureType::Default)
        // 注册时还没有 DFID，header 里的 dfid 固定为 "-"
        .specific_dfid("-");
    req.content_type = "text/plain".into();
    req
}

/// 对应 .NET `RawDeviceApi.TryDecryptResponse`：
/// 先按 AES 解密响应为 JSON；失败则回退为原始响应（JSON 原样解析，非 JSON 包装 base64）。
fn decrypt_register_response(response_bytes: &[u8], temp_key: &str) -> Value {
    match crypto::playlist_aes_decrypt_response(response_bytes, temp_key) {
        Some(v) => v,
        None => {
            tracing::warn!("[device] 注册响应 AES 解密失败，回退为原始响应解析");
            crypto::parse_json_or_wrap_raw_response(response_bytes)
        }
    }
}

/// 对应 `RegisterClient.InitDeviceAsync` 的守卫：
/// `!string.IsNullOrEmpty(session.Dfid) && session.Dfid != "-"`（此处按任务要求先 trim 判空）。
fn has_registered_dfid(dfid: &str) -> bool {
    !dfid.trim().is_empty() && dfid != "-"
}

/// 对应 `RegisterClient.RegisterDeviceAsync` 的响应解析：
/// `status == 1` 且 `data.dfid` 为非空字符串才算成功；随后派生 mid / uuid。
fn parse_registered_device(resp: &Value) -> Option<RegisteredDevice> {
    if resp.get("status").and_then(Value::as_i64) != Some(1) {
        return None;
    }
    let dfid = resp
        .get("data")?
        .get("dfid")?
        .as_str()
        .filter(|s| !s.is_empty())?;
    let mid = crypto::calc_new_mid(dfid);
    let uuid = crypto::md5_str(&format!("{dfid}{mid}"));
    Some(RegisteredDevice {
        dfid: dfid.to_string(),
        mid,
        uuid,
    })
}

/// 调用注册接口并返回解密后的响应 JSON（对应 .NET `RawDeviceApi.RegisterDevAsync`）。
///
/// 注意：返回值是**解密后的根 JSON**（未做 `api_response` 的 data 提升），
/// 与 .NET 直接返回 `PlaylistAesDecryptResponse` 结果一致。
pub async fn register_dev(client: &reqwest::Client, session: &KgSession) -> AppResult<Value> {
    let client_time = chrono::Utc::now().timestamp();
    let hardware_json = build_hardware_json(&session.install_guid);
    let enc = crypto::playlist_aes_encrypt(&hardware_json);
    let req = build_register_dev_request(session, &enc, client_time);
    let bytes = transport::send_bytes(client, session, &req).await?;
    Ok(decrypt_register_response(&bytes, &enc.temp_key))
}

/// 对应 `RegisterClient.InitDeviceAsync` + `RegisterDeviceAsync`：
/// - 会话已有有效 dfid（非空、非 `-`）：不注册，返回 `Ok(None)`；
/// - 否则调用 `register_dev`，成功（`status == 1` 且 `data.dfid` 非空）返回
///   `Some(RegisteredDevice)`；失败返回 `Ok(None)`（错误详情已 warn 日志）。
///
/// 返回的 `RegisteredDevice` 需由调用方（engine）写回 session 并持久化。
pub async fn init_device(
    client: &reqwest::Client,
    session: &KgSession,
) -> AppResult<Option<RegisteredDevice>> {
    if has_registered_dfid(&session.dfid) {
        return Ok(None);
    }
    let resp = register_dev(client, session).await?;
    let device = parse_registered_device(&resp);
    match &device {
        Some(d) => tracing::info!(dfid = %d.dfid, "[device] 注册成功"),
        None => tracing::warn!(response = %resp, "[device] 注册失败，未能解析 dfid"),
    }
    Ok(device)
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::Engine;
    use serde_json::json;

    /// .NET `hardwareInfo` 的 31 个字段（13 基础 + 9 组传感器 × 2）。
    const HARDWARE_KEYS: [&str; 31] = [
        "availableRamSize",
        "availableRomSize",
        "availableSDSize",
        "basebandVer",
        "batteryLevel",
        "batteryStatus",
        "brand",
        "buildSerial",
        "device",
        "imei",
        "imsi",
        "manufacturer",
        "uuid",
        "accelerometer",
        "accelerometerValue",
        "gravity",
        "gravityValue",
        "gyroscope",
        "gyroscopeValue",
        "light",
        "lightValue",
        "magnetic",
        "magneticValue",
        "orientation",
        "orientationValue",
        "pressure",
        "pressureValue",
        "step_counter",
        "step_counterValue",
        "temperature",
        "temperatureValue",
    ];

    const SENSORS: [&str; 9] = [
        "accelerometer",
        "gravity",
        "gyroscope",
        "light",
        "magnetic",
        "orientation",
        "pressure",
        "step_counter",
        "temperature",
    ];

    fn test_session() -> KgSession {
        KgSession {
            userid: "88886666".into(),
            token: "tok\"en\\slash".into(),
            install_guid: "install-guid-abc123".into(),
            ..Default::default()
        }
    }

    fn fixed_aes() -> crypto::AesEncryptResult {
        crypto::AesEncryptResult {
            cipher_text: "YWJjZGVmZ2hpamtsbW5vcA==".into(),
            temp_key: "k3yabc".into(),
        }
    }

    #[test]
    fn hardware_json_matches_dotnet_exact_order_and_types() {
        let guid = "install-guid-abc123";
        let raw = build_hardware_json(guid);
        let expected = concat!(
            r#"{"availableRamSize":4983533568,"availableRomSize":48114719,"availableSDSize":48114717,"#,
            r#""basebandVer":"","batteryLevel":100,"batteryStatus":3,"brand":"Redmi","buildSerial":"unknown","#,
            r#""device":"marble","imei":"install-guid-abc123","imsi":"","manufacturer":"Xiaomi","uuid":"install-guid-abc123","#,
            r#""accelerometer":false,"accelerometerValue":"","gravity":false,"gravityValue":"","#,
            r#""gyroscope":false,"gyroscopeValue":"","light":false,"lightValue":"","#,
            r#""magnetic":false,"magneticValue":"","orientation":false,"orientationValue":"","#,
            r#""pressure":false,"pressureValue":"","step_counter":false,"step_counterValue":"","#,
            r#""temperature":false,"temperatureValue":""}"#
        );
        assert_eq!(
            raw, expected,
            "字段/顺序/类型必须与 .NET JsonObject 完全一致"
        );

        let v: Value = serde_json::from_str(&raw).expect("hardware JSON 必须可解析");
        let obj = v.as_object().expect("hardware 应为对象");
        let mut actual_keys: Vec<&str> = obj.keys().map(String::as_str).collect();
        actual_keys.sort_unstable();
        let mut expected_keys = HARDWARE_KEYS.to_vec();
        expected_keys.sort_unstable();
        assert_eq!(
            actual_keys, expected_keys,
            "字段集合必须一个不漏且无多余字段"
        );

        // 数值类型：容量是 i64 整数（不是字符串/浮点），电量/状态是整数
        for (key, expected_num) in [
            ("availableRamSize", 4_983_533_568_i64),
            ("availableRomSize", 48_114_719_i64),
            ("availableSDSize", 48_114_717_i64),
            ("batteryLevel", 100),
            ("batteryStatus", 3),
        ] {
            assert!(obj[key].is_i64(), "{key} 应为 JSON 整数");
            assert_eq!(obj[key].as_i64(), Some(expected_num), "{key} 数值不符");
        }
        for (key, expected_str) in [
            ("basebandVer", ""),
            ("brand", "Redmi"),
            ("buildSerial", "unknown"),
            ("device", "marble"),
            ("imei", guid),
            ("imsi", ""),
            ("manufacturer", "Xiaomi"),
            ("uuid", guid),
        ] {
            assert!(obj[key].is_string(), "{key} 应为 JSON 字符串");
            assert_eq!(obj[key].as_str(), Some(expected_str), "{key} 值不符");
        }
        for sensor in SENSORS {
            assert_eq!(obj[sensor], Value::Bool(false), "{sensor} 应为 false");
            let value_key = format!("{sensor}Value");
            assert_eq!(
                obj[value_key.as_str()],
                Value::String(String::new()),
                "{value_key} 应为空串"
            );
        }
    }

    #[test]
    fn hardware_json_escapes_install_guid_in_imei_and_uuid() {
        let guid = "a\"b\\c\n\u{4e2d}";
        let raw = build_hardware_json(guid);
        let v: Value = serde_json::from_str(&raw).expect("转义后仍是合法 JSON");
        assert!(v["imei"].is_string());
        assert!(v["uuid"].is_string());
        assert_eq!(v["imei"].as_str(), Some(guid));
        assert_eq!(v["uuid"].as_str(), Some(guid));
    }

    #[test]
    fn p_payload_keeps_dotnet_key_order_and_escapes_strings() {
        let payload = build_p_payload("abc123", "88886666", "tok\"en\\slash");
        // 键顺序必须是 aes → uid → token（紧凑 JSON，无空格）
        assert_eq!(
            payload,
            r#"{"aes":"abc123","uid":"88886666","token":"tok\"en\\slash"}"#
        );
        let v: Value = serde_json::from_str(&payload).expect("p 载荷应为合法 JSON");
        let obj = v.as_object().expect("p 载荷应为对象");
        assert_eq!(obj.len(), 3);
        assert!(obj["aes"].is_string());
        assert!(obj["uid"].is_string());
        assert!(obj["token"].is_string());
        assert_eq!(obj["aes"].as_str(), Some("abc123"));
        assert_eq!(obj["uid"].as_str(), Some("88886666"));
        assert_eq!(obj["token"].as_str(), Some("tok\"en\\slash"));
    }

    #[test]
    fn hardware_encrypts_with_6_char_lowercase_key_and_base64_cipher() {
        let hardware = build_hardware_json("guid-x");
        let enc = crypto::playlist_aes_encrypt(&hardware);
        assert_eq!(enc.temp_key.len(), 6, "temp_key 应为 6 位");
        assert!(
            enc.temp_key
                .chars()
                .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit()),
            "temp_key 应为小写字母/数字: {}",
            enc.temp_key
        );
        assert!(
            base64::engine::general_purpose::STANDARD
                .decode(&enc.cipher_text)
                .is_ok(),
            "密文应为标准 base64"
        );
        // 密文可用 temp_key 解回原 hardware JSON
        assert_eq!(
            crypto::playlist_aes_decrypt(&enc.cipher_text, &enc.temp_key),
            hardware
        );
    }

    #[test]
    fn register_dev_request_matches_dotnet_protocol() {
        let session = test_session();
        let enc = fixed_aes();
        let client_time = 1_700_000_000_i64;
        let req = build_register_dev_request(&session, &enc, client_time);

        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/risk/v2/r_register_dev");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(
            !req.not_signature,
            "对齐 .NET：注册接口走默认签名，不能 not_signature"
        );
        assert!(!req.clear_default_params);
        assert!(!req.clear_default_headers);
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://userservice.kugou.com")
        );
        assert_eq!(req.specific_dfid.as_deref(), Some("-"));
        assert_eq!(req.raw_body.as_deref(), Some(enc.cipher_text.as_str()));
        assert!(req.body.is_none(), "应走 raw_body，不是 JSON body");
        assert!(req.binary_body.is_none());
        assert_eq!(req.content_type, "text/plain");
        assert!(req.specific_router.is_none());
        assert!(req.custom_headers.is_none());
        assert!(req.session_overrides.is_none());

        assert_eq!(
            req.params.len(),
            6,
            "params 应为 part/platid/p/clientver/clienttime/appid 共 6 个（signature 由 transport 注入）"
        );
        assert_eq!(req.params.get("part").map(String::as_str), Some("1"));
        assert_eq!(req.params.get("platid").map(String::as_str), Some("1"));
        assert_eq!(
            req.params.get("clientver").map(String::as_str),
            Some(config::CLIENT_VER)
        );
        assert_eq!(
            req.params.get("clienttime").map(String::as_str),
            Some("1700000000")
        );
        assert_eq!(
            req.params.get("appid").map(String::as_str),
            Some(config::APP_ID)
        );
        assert!(
            !req.params.contains_key("signature"),
            "signature 应由 transport 注入"
        );

        let p = req.params.get("p").expect("应带 p 参数");
        assert_eq!(p.len(), 256, "1024 位 RSA PKCS1 密文 hex 应为 256 字符");
        assert!(
            p.chars()
                .all(|c| c.is_ascii_digit() || ('A'..='F').contains(&c)),
            "p 应为大写 hex: {p}"
        );
    }

    #[test]
    fn decrypt_register_response_handles_aes_envelope_and_raw_fallback() {
        let body = json!({ "status": 1, "data": { "dfid": "real-dfid" } });
        let enc = crypto::playlist_aes_encrypt(&body.to_string());
        let cipher_bytes = base64::engine::general_purpose::STANDARD
            .decode(&enc.cipher_text)
            .expect("base64");

        // 1) 直接密文字节
        assert_eq!(
            decrypt_register_response(&cipher_bytes, &enc.temp_key),
            body
        );
        // 2) {"data":"<b64 密文>"} 包裹
        let wrapped = json!({ "data": enc.cipher_text }).to_string();
        assert_eq!(
            decrypt_register_response(wrapped.as_bytes(), &enc.temp_key),
            body
        );
        // 3) 裸 base64 文本
        assert_eq!(
            decrypt_register_response(enc.cipher_text.as_bytes(), &enc.temp_key),
            body
        );
        // 4) 未加密的明文 JSON：AES 解密失败 → 回退 JSON 解析
        let plain_json = br#"{"status":0,"error":"bad"}"#;
        assert_eq!(
            decrypt_register_response(plain_json, &enc.temp_key),
            json!({ "status": 0, "error": "bad" })
        );
        // 5) 非 JSON 原始字节：包装为 {"__raw_base64__": ...}
        let raw = b"\xff\x00not-json";
        let wrapped_raw = decrypt_register_response(raw, &enc.temp_key);
        assert_eq!(
            wrapped_raw["__raw_base64__"].as_str(),
            Some(
                base64::engine::general_purpose::STANDARD
                    .encode(raw)
                    .as_str()
            )
        );
        // 6) 错误 key 的密文：解密失败后回退（乱码 base64 不合法 → 原始字节包装）
        let wrong_key_result = decrypt_register_response(&cipher_bytes, "wrong1");
        assert!(wrong_key_result.get("__raw_base64__").is_some());
    }

    #[test]
    fn parse_registered_device_success_derives_mid_and_uuid() {
        let resp = json!({
            "status": 1,
            "error_code": 0,
            "data": { "dfid": "d5-server-dfid", "other": 1 }
        });
        let dev = parse_registered_device(&resp).expect("status=1 且 data.dfid 非空应成功");
        let expected_mid = crypto::calc_new_mid("d5-server-dfid");
        assert_eq!(dev.dfid, "d5-server-dfid");
        assert_eq!(dev.mid, expected_mid);
        assert!(dev.mid.chars().all(|c| c.is_ascii_digit()));
        assert_eq!(
            dev.uuid,
            crypto::md5_str(&format!("{}{}", dev.dfid, dev.mid))
        );
        assert_eq!(dev.uuid.len(), 32);
    }

    #[test]
    fn parse_registered_device_rejects_all_failure_shapes() {
        let bad_cases = [
            json!({ "status": 0, "data": { "dfid": "x" } }),
            json!({ "status": 2, "data": { "dfid": "x" } }),
            json!({ "status": "1", "data": { "dfid": "x" } }),
            json!({ "data": { "dfid": "x" } }),
            json!({ "status": 1 }),
            json!({ "status": 1, "data": null }),
            json!({ "status": 1, "data": {} }),
            json!({ "status": 1, "data": { "dfid": "" } }),
            json!({ "status": 1, "data": { "dfid": null } }),
            json!({ "status": 1, "data": { "dfid": 12345 } }),
            json!({ "status": 1, "data": { "dfid": ["x"] } }),
            json!({ "status": 1, "data": { "dfid": { "v": "x" } } }),
            json!({ "__raw_base64__": "AAAA" }),
        ];
        for bad in bad_cases {
            assert!(
                parse_registered_device(&bad).is_none(),
                "不应解析成功: {bad}"
            );
        }
    }

    #[test]
    fn has_registered_dfid_matches_dotnet_guard() {
        assert!(!has_registered_dfid(""));
        assert!(!has_registered_dfid("   "));
        assert!(!has_registered_dfid("-"));
        assert!(has_registered_dfid("real-dfid"));
        assert!(has_registered_dfid("  real-dfid  "));
    }

    #[test]
    fn init_device_is_noop_when_session_already_has_dfid() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("构建 tokio runtime");
        let session = KgSession {
            dfid: "existing-dfid".into(),
            ..test_session()
        };
        let out = rt
            .block_on(async {
                let client = reqwest::Client::new();
                init_device(&client, &session).await
            })
            .expect("已有 dfid 时不应发请求也不应报错");
        assert!(out.is_none(), "已有 dfid 应返回 Ok(None)");
    }
}
