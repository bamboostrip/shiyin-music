//! 听歌识曲 —— 上传 8000Hz/16bit/单声道 PCM 到酷狗指纹服务,返回候选歌曲。
//!
//! 协议 1:1 对齐 .NET `RawSongApi.GetAudioMatchAsync`(KugouMusic.NET):
//! - `POST /fingerprint.service/v1/music_trackid_mulit`(默认网关);
//! - 使用正式版 Android 身份(appid=1005, clientver=20489),`clear_default_params`
//!   后显式携带全部 11 个参数(dfid/mid/uuid/clienttime/fpid/...);
//! - body 为**裸 PCM**(`application/octet-stream`),自定义 `user-agent`
//!   (`KuGou/11490 (Android)`)覆盖默认 UA;未清空默认头,transport 仍会注入
//!   dfid/mid/clienttime/kg-* 等默认头;
//! - 签名策略 `SignatureType::OfficialAndroid`:transport 对 binary_body +
//!   OfficialAndroid 自动用 `OFFICIAL_SALT` 计算二进制签名
//!   (md5(salt + 排序k=v + PCM + salt));
//! - 响应形状对齐 .NET `AudioMatchResponse`:根对象 `data` 可能是候选数组、
//!   单条对象、空对象、`""` 或 `null`;`transport::send` 成功时会提升 `data`
//!   (数组 → 根数组,单条对象 → 根对象),失败时返回原始信封。
//!   候选 `dist` 越小越匹配,置信度 = 1 - dist。

use std::time::{SystemTime, UNIX_EPOCH};

use reqwest::Method;
use serde_json::{Map, Value};

use crate::error::AppResult;
use crate::kugou::config;
use crate::kugou::crypto;
use crate::kugou::request::{KgRequest, SignatureType};
use crate::kugou::session::KgSession;
use crate::kugou::transport;

/// 识曲接口专用 UA(.NET `RawSongApi.GetAudioMatchAsync` 显式覆盖默认 UA,
/// 照抄不得改动)。
const IDENTIFY_UA: &str = "KuGou/11490 (Android)";

/// 酷狗指纹识别路径(默认网关)。
const IDENTIFY_PATH: &str = "/fingerprint.service/v1/music_trackid_mulit";

/// 兜底容器对象里可能包裹候选数组的字段名(.NET 响应模型主字段是 `data`)。
const WRAPPER_ARRAY_KEYS: [&str; 5] = ["lists", "songs", "list", "items", "info"];

/// 单条识曲候选(字段名与酷狗指纹接口对齐,经别名兜底后为非空缺省)。
pub struct IdentifyCandidate {
    pub name: String,
    pub singer: String,
    /// 可播放主 hash(128k)
    pub hash: String,
    pub album_audio_id: String,
    pub album_id: String,
    pub album_name: String,
    pub cover: String,
    pub duration_ms: i64,
    /// 匹配距离(0~1,越小越准)
    pub dist: f64,
    pub hash_320: String,
    pub hash_flac: String,
}

/// 构造识曲请求(纯函数便于单测),严格对齐 .NET `RawSongApi.GetAudioMatchAsync`。
///
/// 签名与默认 header 注入由 transport 层完成,此处只带业务参数、专用 UA 与
/// `OfficialAndroid` 签名策略。
pub fn build_identify_request(session: &KgSession, pcm: Vec<u8>) -> KgRequest {
    // .NET: string.IsNullOrWhiteSpace(session.Dfid) ? "-" : session.Dfid
    let dfid = if session.dfid.trim().is_empty() {
        "-".to_string()
    } else {
        session.dfid.clone()
    };
    let mid = crypto::calc_new_mid(&dfid);
    let uuid = crypto::md5_str(&format!("{dfid}{mid}"));
    // .NET: string.IsNullOrWhiteSpace(session.UserId) ? "0" : session.UserId
    // (默认会话 userid 即 "0",未登录时保留 "0")
    let useid = if session.userid.trim().is_empty() {
        "0".to_string()
    } else {
        session.userid.trim().to_string()
    };

    // .NET 分两次取当前时间: clienttime 秒 / fpid 毫秒
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let clienttime = now.as_secs().to_string();
    let fpid = now.as_millis().to_string();

    let mut req = KgRequest::get(IDENTIFY_PATH)
        .method(Method::POST)
        .clear_default_params()
        .signature_type(SignatureType::OfficialAndroid)
        .param("appid", config::OFFICIAL_APP_ID)
        .param("clientver", config::OFFICIAL_CLIENT_VER)
        .param("dfid", dfid)
        .param("mid", mid)
        .param("uuid", uuid)
        .param("clienttime", clienttime)
        .param("fpid", fpid)
        .param("area_code", "1")
        .param("include_unpublish", "1")
        // 官方客户端即此拼写(非 userid);未登录传 0
        .param("useid", useid)
        .param("multi_result", "1")
        // .NET CustomHeaders = { ["user-agent"] = "KuGou/11490 (Android)" }
        .custom_header("user-agent", IDENTIFY_UA);
    req.binary_body = Some(pcm);
    req.content_type = "application/octet-stream".into();
    req
}

/// 上传 PCM 并透传上游响应(status!=1 时 transport 已原样返回根 JSON,
/// 由 [`parse_candidates`] 兜底为空列表)。
pub async fn identify_music(
    client: &reqwest::Client,
    session: &KgSession,
    pcm: Vec<u8>,
) -> AppResult<Value> {
    println!(
        "[Identify] 发送识曲网络请求: PCM 大小 = {} 字节 (时长约 {:.2} 秒), userid = \"{}\"",
        pcm.len(),
        pcm.len() as f64 / 16000.0,
        session.userid
    );
    let req = build_identify_request(session, pcm);
    let resp = transport::send(client, session, &req).await;
    match &resp {
        Ok(v) => {
            let count = candidate_items(v).len();
            // transport::send 成功时: data 为数组 → 根数组;data 为单条对象 →
            // 根对象(api_response 会补 status=1);data 缺失但成功 → 根信封 status=1。
            // 失败时返回原始信封(status!=1/200 或 error_code!=0)。
            let is_success_shape = !v.is_object()
                || count > 0
                || matches!(v.get("status").and_then(Value::as_i64), Some(1) | Some(200));
            if is_success_shape {
                println!("[Identify] 酷狗服务端返回成功: 识别到 {} 个候选条目", count);
            } else {
                let status = v.get("status").and_then(|s| s.as_i64()).unwrap_or(-1);
                let errcode = v
                    .get("error_code")
                    .or_else(|| v.get("errcode"))
                    .and_then(|e| e.as_i64())
                    .unwrap_or(-1);
                let error = v.get("error").and_then(|e| e.as_str()).unwrap_or("");
                println!(
                    "[Identify] 酷狗服务端返回: status = {}, error_code = {}, error = \"{}\"",
                    status, errcode, error
                );
            }
        }
        Err(e) => {
            eprintln!("[Identify] 酷狗识曲网络请求失败: {e}");
        }
    }
    resp
}

/// 从 transport 返回中定位候选条目列表(不校验 hash,由 [`parse_candidates`] 过滤)。
///
/// `transport::send` 成功时已把 `data` 提升到根:
/// - `data` 为数组 → 根是数组;
/// - `data` 为单条对象 → 根是对象(可能被补上 status/error_code);
/// - `data` 为 `""`/`{}`/`null` 或缺失 → 无候选。
///
/// 失败时返回原始信封对象(`data` 仍嵌在对象内)。这里对两种形态都兼容,
/// 并把非空根对象兜底视作单条候选(无 hash 的条目会在解析时被过滤掉)。
fn candidate_items(v: &Value) -> Vec<&Value> {
    match v {
        Value::Array(arr) => arr.iter().collect(),
        Value::Object(obj) => {
            if let Some(data) = obj.get("data") {
                return match data {
                    Value::Array(arr) => arr.iter().collect(),
                    // .NET AudioMatchItemListJsonConverter: StartObject 视为单条;
                    // 若是被提升的包裹对象(内含候选数组),优先取数组字段。
                    Value::Object(inner) if !inner.is_empty() => match wrapper_array(inner) {
                        Some(arr) => arr.iter().collect(),
                        None => vec![data],
                    },
                    // null / "" / 空对象 / 标量:未识别到歌曲
                    _ => Vec::new(),
                };
            }
            if let Some(arr) = wrapper_array(obj) {
                return arr.iter().collect();
            }
            vec![v]
        }
        // 成功但 data 为 "" 等标量:无候选
        _ => Vec::new(),
    }
}

/// 在容器对象里找候选数组字段(优先 `data`,其次常见包裹字段)。
fn wrapper_array(obj: &Map<String, Value>) -> Option<&Vec<Value>> {
    if let Some(arr) = obj.get("data").and_then(Value::as_array) {
        return Some(arr);
    }
    WRAPPER_ARRAY_KEYS
        .iter()
        .find_map(|key| obj.get(*key).and_then(Value::as_array))
}

/// 取 `album` / `authors` 等可能为数组、单对象、空对象/null 的字段的首项。
fn first_entry<'a>(item: &'a Value, key: &str) -> Option<&'a Value> {
    let entry = item.get(key)?;
    match entry {
        Value::Array(arr) => arr.first(),
        Value::Object(obj) if !obj.is_empty() => Some(entry),
        _ => None,
    }
}

/// 字符串/数字双兜底取值(酷狗字段类型在不同端点间不稳定),空串视为缺失。
fn get_field(item: &Value, keys: &[&str]) -> String {
    for key in keys {
        let Some(field) = item.get(*key) else {
            continue;
        };
        if let Some(s) = field.as_str() {
            if !s.is_empty() {
                return s.to_string();
            }
        } else if let Some(n) = field.as_i64() {
            return n.to_string();
        } else if let Some(n) = field.as_u64() {
            return n.to_string();
        }
    }
    String::new()
}

/// 先取条目顶层字段,为空则从兜底对象(如 album/authors 首项)取。
fn field_with_fallback(
    item: &Value,
    keys: &[&str],
    fallback: Option<&Value>,
    fallback_keys: &[&str],
) -> String {
    let direct = get_field(item, keys);
    if !direct.is_empty() {
        return direct;
    }
    fallback
        .map(|v| get_field(v, fallback_keys))
        .unwrap_or_default()
}

/// 解析数字或数字字符串(非法值 / 非有限值返回 None)。
fn parse_f64(v: &Value) -> Option<f64> {
    let parsed = match v {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.trim().parse::<f64>().ok(),
        _ => None,
    };
    parsed.filter(|f| f.is_finite())
}

/// 时长(毫秒):兼容整数、浮点(服务端偶发返回小数)与数字字符串。
fn duration_ms(item: &Value) -> i64 {
    for key in ["timelength", "timelength_128", "duration"] {
        let Some(raw) = item.get(key) else { continue };
        if let Some(n) = raw.as_i64() {
            return n;
        }
        if let Some(n) = raw.as_u64().and_then(|u| i64::try_from(u).ok()) {
            return n;
        }
        if let Some(f) = parse_f64(raw) {
            return f.round() as i64;
        }
    }
    0
}

/// 匹配距离(0~1,越小越准);缺失/非法按最差 1.0 处理。
fn parse_dist(item: &Value) -> f64 {
    item.get("dist")
        .and_then(parse_f64)
        .unwrap_or(1.0)
        .clamp(0.0, 1.0)
}

/// 从上游响应提取候选列表并按 dist 升序(dist 小 = 匹配好)。
///
/// 兼容 transport::send 成功时的提升形态(根数组 / 单条根对象)与失败时
/// 未提升的原始信封(`data` 内嵌),以及 `data` 为空值/标量时的空结果。
pub fn parse_candidates(v: &Value) -> Vec<IdentifyCandidate> {
    let items = candidate_items(v);
    if items.is_empty() {
        println!("[Identify] 服务端未返回候选列表 (响应中无候选条目)");
        return Vec::new();
    }
    let mut out: Vec<IdentifyCandidate> = items
        .into_iter()
        .filter_map(|item| {
            let hash_320 = get_field(item, &["hash_320"]);
            let hash_flac = get_field(item, &["hash_flac"]);
            // .NET MapToSongItem 兜底顺序:Hash128 → Hash320 → HashFlac
            let direct_hash = get_field(item, &["hash", "hash_128", "FileHash"]);
            let hash = if !direct_hash.is_empty() {
                direct_hash
            } else if !hash_320.is_empty() {
                hash_320.clone()
            } else {
                hash_flac.clone()
            };
            if hash.is_empty() {
                return None;
            }

            // .NET AudioMatchItem 无顶层 albumname/album_id:从 album 首项取
            // (专辑字段偶发返回数组 / 单对象 / 空对象);顶层同名字段仍优先。
            let album = first_entry(item, "album");
            let album_name = field_with_fallback(
                item,
                &["albumname", "album_name"],
                album,
                &["albumname", "album_name"],
            );
            let album_id = field_with_fallback(
                item,
                &["album_id", "albumid"],
                album,
                &["albumid", "album_id"],
            );
            let cover = field_with_fallback(
                item,
                &["union_cover", "sizable_cover", "cover", "img"],
                album,
                &["img", "cover"],
            );
            let singer = field_with_fallback(
                item,
                &["singername", "singer_name", "author_name"],
                first_entry(item, "authors"),
                &["author_name", "author"],
            );

            Some(IdentifyCandidate {
                name: get_field(item, &["songname", "song_name", "filename", "name"]),
                singer,
                hash,
                album_audio_id: get_field(item, &["album_audio_id", "mixsongid", "audio_id"]),
                album_id,
                album_name,
                cover,
                duration_ms: duration_ms(item),
                dist: parse_dist(item),
                hash_320,
                hash_flac,
            })
        })
        .collect();
    out.sort_by(|a, b| {
        a.dist
            .partial_cmp(&b.dist)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    println!("[Identify] 解析出 {} 首候选歌曲", out.len());
    for (i, c) in out.iter().take(3).enumerate() {
        println!(
            "[Identify] 候选 #{}: \"{}\" - \"{}\" (置信度={:.1}%, dist={:.3}, hash={})",
            i + 1,
            c.name,
            c.singer,
            (1.0 - c.dist) * 100.0,
            c.dist,
            c.hash
        );
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const PCM: &[u8] = b"\x01\x02\x03\x04";

    fn custom_header_ci<'a>(req: &'a KgRequest, name: &str) -> Option<&'a str> {
        req.custom_headers
            .as_ref()?
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.as_str())
    }

    fn is_digits(s: &str) -> bool {
        !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit())
    }

    #[test]
    fn request_matches_net_get_audio_match() {
        let session = KgSession::default();
        let req = build_identify_request(&session, PCM.to_vec());

        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/fingerprint.service/v1/music_trackid_mulit");
        // 默认网关(不指定 base_url / router)
        assert!(req.base_url.is_none());
        assert!(req.specific_router.is_none());
        // 对齐 .NET: ClearDefaultParams=true,但未清空默认头、未关闭签名
        assert!(req.clear_default_params);
        assert!(!req.clear_default_headers);
        assert!(!req.not_signature);
        assert_eq!(req.signature_type, SignatureType::OfficialAndroid);
        // 裸 PCM body + octet-stream
        assert_eq!(req.binary_body.as_deref(), Some(PCM));
        assert_eq!(req.content_type, "application/octet-stream");
        // 自定义 UA 覆盖默认头(.NET custom header key 为小写 user-agent)
        assert_eq!(
            custom_header_ci(&req, "user-agent"),
            Some("KuGou/11490 (Android)")
        );
        assert_eq!(req.custom_headers.as_ref().map(|h| h.len()), Some(1));

        // 全部 11 个业务参数,一个不多一个不少(签名由 transport 追加)
        let expected_keys = [
            "appid",
            "clientver",
            "dfid",
            "mid",
            "uuid",
            "clienttime",
            "fpid",
            "area_code",
            "include_unpublish",
            "useid",
            "multi_result",
        ];
        assert_eq!(req.params.len(), expected_keys.len());
        for key in expected_keys {
            assert!(req.params.contains_key(key), "缺少参数 {key}");
        }

        assert_eq!(req.params.get("appid").map(String::as_str), Some("1005"));
        assert_eq!(
            req.params.get("appid").map(String::as_str),
            Some(config::OFFICIAL_APP_ID)
        );
        assert_eq!(
            req.params.get("clientver").map(String::as_str),
            Some("20489")
        );
        assert_eq!(
            req.params.get("clientver").map(String::as_str),
            Some(config::OFFICIAL_CLIENT_VER)
        );

        // 默认会话 dfid="-" → mid/uuid 由 "-" 派生,useid 保留默认 "0"
        let expected_mid = crypto::calc_new_mid("-");
        let expected_uuid = crypto::md5_str(&format!("-{expected_mid}"));
        assert_eq!(req.params.get("dfid").map(String::as_str), Some("-"));
        assert_eq!(
            req.params.get("mid").map(String::as_str),
            Some(expected_mid.as_str())
        );
        assert_eq!(
            req.params.get("uuid").map(String::as_str),
            Some(expected_uuid.as_str())
        );
        assert_eq!(req.params.get("useid").map(String::as_str), Some("0"));

        assert_eq!(req.params.get("area_code").map(String::as_str), Some("1"));
        assert_eq!(
            req.params.get("include_unpublish").map(String::as_str),
            Some("1")
        );
        assert_eq!(
            req.params.get("multi_result").map(String::as_str),
            Some("1")
        );

        // clienttime=当前秒,fpid=当前毫秒,均为纯数字字符串且同一时刻
        let clienttime = req.params.get("clienttime").expect("clienttime");
        let fpid = req.params.get("fpid").expect("fpid");
        assert!(is_digits(clienttime), "clienttime 应为数字: {clienttime}");
        assert!(is_digits(fpid), "fpid 应为数字: {fpid}");
        let clienttime_num: u128 = clienttime.parse().unwrap();
        let fpid_num: u128 = fpid.parse().unwrap();
        assert!(clienttime_num > 1_000_000_000, "clienttime 应为 Unix 秒");
        assert!(fpid_num >= clienttime_num * 1000);
        assert_eq!(
            fpid_num / 1000,
            clienttime_num,
            "fpid 与 clienttime 应属于同一秒"
        );
    }

    #[test]
    fn request_uses_session_dfid_and_userid() {
        let session = KgSession {
            dfid: "real-dfid-d5".into(),
            userid: "12345".into(),
            ..KgSession::default()
        };
        let req = build_identify_request(&session, PCM.to_vec());

        let expected_mid = crypto::calc_new_mid("real-dfid-d5");
        let expected_uuid = crypto::md5_str(&format!("real-dfid-d5{expected_mid}"));
        assert_eq!(
            req.params.get("dfid").map(String::as_str),
            Some("real-dfid-d5")
        );
        assert_eq!(
            req.params.get("mid").map(String::as_str),
            Some(expected_mid.as_str())
        );
        assert_eq!(
            req.params.get("uuid").map(String::as_str),
            Some(expected_uuid.as_str())
        );
        assert_eq!(req.params.get("useid").map(String::as_str), Some("12345"));
    }

    #[test]
    fn request_blank_identity_falls_back() {
        let session = KgSession {
            dfid: "   ".into(),
            userid: "  ".into(),
            ..KgSession::default()
        };
        let req = build_identify_request(&session, PCM.to_vec());
        let expected_mid = crypto::calc_new_mid("-");
        let expected_uuid = crypto::md5_str(&format!("-{expected_mid}"));
        assert_eq!(req.params.get("dfid").map(String::as_str), Some("-"));
        assert_eq!(
            req.params.get("mid").map(String::as_str),
            Some(expected_mid.as_str())
        );
        assert_eq!(
            req.params.get("uuid").map(String::as_str),
            Some(expected_uuid.as_str())
        );
        assert_eq!(req.params.get("useid").map(String::as_str), Some("0"));

        let empty_session = KgSession {
            dfid: String::new(),
            userid: String::new(),
            ..KgSession::default()
        };
        let req = build_identify_request(&empty_session, PCM.to_vec());
        assert_eq!(req.params.get("dfid").map(String::as_str), Some("-"));
        assert_eq!(req.params.get("useid").map(String::as_str), Some("0"));
    }

    #[test]
    fn parse_candidates_maps_fields_and_sorts_by_dist() {
        let resp = json!({
            "status": 1,
            "data": [
                {"hash": "aaa", "songname": "歌B", "singername": "歌手B",
                 "album_audio_id": 222, "album_id": "alb2", "albumname": "专辑B",
                 "sizable_cover": "http://c/b.jpg", "timelength": 210000,
                 "dist": "0.20", "hash_320": "aaa320", "hash_flac": "aaaf"},
                {"hash": "bbb", "songname": "歌A", "singername": "歌手A",
                 "mixsongid": 111, "dist": 0.1, "timelength": 180000},
                // 无 hash 的条目丢弃
                {"songname": "坏数据"},
            ]
        });
        let got = parse_candidates(&resp);
        assert_eq!(got.len(), 2);
        // dist 小的排前
        assert_eq!(got[0].hash, "bbb");
        assert_eq!(got[0].name, "歌A");
        assert_eq!(got[0].album_audio_id, "111");
        assert!((got[0].dist - 0.1).abs() < 1e-9);
        assert_eq!(got[1].hash, "aaa");
        assert_eq!(got[1].hash_flac, "aaaf");
        assert_eq!(got[1].duration_ms, 210000);
        // dist 是字符串也能解析
        assert!((got[1].dist - 0.2).abs() < 1e-9);
        assert_eq!(got[1].cover, "http://c/b.jpg");
    }

    #[test]
    fn parse_candidates_empty_or_missing_data() {
        assert!(parse_candidates(&json!({"status": 0})).is_empty());
        assert!(parse_candidates(&json!({"status": 1, "data": []})).is_empty());
        assert!(parse_candidates(&json!([])).is_empty());
        // .NET AudioMatchItemListJsonConverter: null / "" / {} 均视为无候选
        assert!(parse_candidates(&json!({"status": 1, "data": null})).is_empty());
        assert!(parse_candidates(&json!({"status": 1, "data": ""})).is_empty());
        assert!(parse_candidates(&json!({"status": 1, "data": {}})).is_empty());
        assert!(parse_candidates(&json!("")).is_empty());
        assert!(parse_candidates(&json!(null)).is_empty());
        // 条目缺 hash 被丢弃
        assert!(parse_candidates(&json!([{"songname": "无 hash"}])).is_empty());
    }

    #[test]
    fn parse_candidates_handles_promoted_array_with_net_shape() {
        let resp = json!([
            {
                "songid": 123,
                "mixsongid": 187870696,
                "audio_id": 456,
                "album_id": "999",
                "songname": "Da Da Da",
                "singername": "Tanir & Tyomcha",
                "authors": [{"author_id": 7, "author_name": "Tanir"}],
                "hash_128": "621E57A6478E41A63CBDF89D961FF8A0",
                "hash_320": "AAA320",
                "hash_flac": "AAAFLAC",
                "album": [{
                    "albumid": "888",
                    "albumname": "Da Da Da",
                    "img": "http://imge.kugou.com/album.jpg"
                }],
                "dist": "0.000",
                "timelength_128": 198034.0,
                "union_cover": "http://imge.kugou.com/cover.jpg"
            }
        ]);
        let got = parse_candidates(&resp);
        assert_eq!(got.len(), 1);
        let c = &got[0];
        assert_eq!(c.hash, "621E57A6478E41A63CBDF89D961FF8A0");
        assert_eq!(c.hash_320, "AAA320");
        assert_eq!(c.hash_flac, "AAAFLAC");
        assert_eq!(c.name, "Da Da Da");
        assert_eq!(c.singer, "Tanir & Tyomcha");
        // mixsongid 映射为 album_audio_id
        assert_eq!(c.album_audio_id, "187870696");
        // 顶层 album_id 优先于 album[0].albumid
        assert_eq!(c.album_id, "999");
        // 专辑名取自 album[0].albumname
        assert_eq!(c.album_name, "Da Da Da");
        assert_eq!(c.cover, "http://imge.kugou.com/cover.jpg");
        // double 时长落成毫秒整数
        assert_eq!(c.duration_ms, 198034);
        assert_eq!(c.dist, 0.0);
    }

    #[test]
    fn parse_candidates_handles_envelope_with_single_object_data() {
        // 原始信封(data 为单条对象,尚未被 transport 提升)
        let resp = json!({
            "status": 1,
            "error_code": 0,
            "server_time": 1700000000,
            "pcm_second": "8.00",
            "data": {
                "songname": "单曲",
                "singername": "歌手",
                "hash_128": "",
                "hash_320": "H320",
                "hash_flac": "HFLAC",
                "audio_id": 321,
                "album": {"albumid": "77", "albumname": "单对象专辑", "img": "album.jpg"},
                "timelength_128": "200000",
                "dist": "0.125"
            }
        });
        let got = parse_candidates(&resp);
        assert_eq!(got.len(), 1);
        let c = &got[0];
        // hash_128 为空时回退 hash_320(.NET MapToSongItem 兜底顺序)
        assert_eq!(c.hash, "H320");
        assert_eq!(c.hash_320, "H320");
        assert_eq!(c.hash_flac, "HFLAC");
        assert_eq!(c.album_audio_id, "321");
        // 单对象 album 取 albumid / albumname / img
        assert_eq!(c.album_id, "77");
        assert_eq!(c.album_name, "单对象专辑");
        assert_eq!(c.cover, "album.jpg");
        // 数字字符串时长
        assert_eq!(c.duration_ms, 200000);
        assert!((c.dist - 0.125).abs() < 1e-9);
    }

    #[test]
    fn parse_candidates_handles_promoted_single_object() {
        // transport 提升单条 data 对象后,api_response 会补 status/error_code
        let resp = json!({
            "status": 1,
            "error_code": 0,
            "songname": "提升单条",
            "singername": "歌手",
            "hash_128": "HASH-SINGLE",
            "mixsongid": 111,
            "album": [{"albumname": "专辑", "albumid": "5"}],
            "timelength_128": 180000,
            "dist": 0.25
        });
        let got = parse_candidates(&resp);
        assert_eq!(got.len(), 1);
        assert_eq!(got[0].hash, "HASH-SINGLE");
        assert_eq!(got[0].name, "提升单条");
        assert_eq!(got[0].album_audio_id, "111");
        assert_eq!(got[0].album_id, "5");
        assert_eq!(got[0].album_name, "专辑");
        assert_eq!(got[0].duration_ms, 180000);
        assert!((got[0].dist - 0.25).abs() < 1e-9);
    }

    #[test]
    fn parse_candidates_handles_object_wrapping_candidate_array() {
        let item = json!({"hash_128": "H-WRAP", "songname": "包裹", "dist": 0.3});
        let responses = [
            json!({"lists": [item.clone()]}),
            json!({"songs": [item.clone()]}),
            json!({"status": 1, "data": {"lists": [item.clone()]}}),
        ];
        for resp in &responses {
            let got = parse_candidates(resp);
            assert_eq!(got.len(), 1, "响应应解析出一条候选: {resp}");
            assert_eq!(got[0].hash, "H-WRAP");
            assert_eq!(got[0].name, "包裹");
        }
    }

    #[test]
    #[ignore = "requires local audio file in temp directory"]
    fn test_live_identify_response() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        rt.block_on(async {
            use std::fs::File;
            use symphonia::core::audio::SampleBuffer;
            use symphonia::core::codecs::DecoderOptions;
            use symphonia::core::formats::FormatOptions;
            use symphonia::core::io::MediaSourceStream;
            use symphonia::core::probe::Hint;

            let path = format!(
                "{}\\shiyin_play_cache\\Tanir & Tyomcha-Da Da Da.mp3",
                std::env::var("TEMP").unwrap()
            );
            let file = match File::open(&path) {
                Ok(f) => f,
                Err(e) => {
                    println!("Cannot open test mp3: {e}");
                    return;
                }
            };
            let mss = MediaSourceStream::new(Box::new(file), Default::default());
            let mut hint = Hint::new();
            hint.with_extension("mp3");
            let probed = symphonia::default::get_probe()
                .format(&hint, mss, &FormatOptions::default(), &Default::default())
                .expect("probe");
            let mut format = probed.format;
            let track = format
                .tracks()
                .iter()
                .find(|t| t.codec_params.codec != symphonia::core::codecs::CODEC_TYPE_NULL)
                .unwrap();
            let track_id = track.id;
            let mut decoder = symphonia::default::get_codecs()
                .make(&track.codec_params, &DecoderOptions::default())
                .unwrap();
            let src_rate = track.codec_params.sample_rate.unwrap();
            let channels = track.codec_params.channels.map(|c| c.count()).unwrap_or(2);

            let mut mono_samples = Vec::new();
            let target_samples = src_rate as usize * 8; // 8 seconds
            let mut sbuf = None;

            while mono_samples.len() < target_samples {
                let packet = match format.next_packet() {
                    Ok(p) => p,
                    Err(_) => break,
                };
                if packet.track_id() != track_id {
                    continue;
                }
                let decoded = match decoder.decode(&packet) {
                    Ok(d) => d,
                    Err(_) => continue,
                };
                let spec = *decoded.spec();
                let buf = sbuf.get_or_insert_with(|| {
                    SampleBuffer::<f32>::new(decoded.capacity() as u64, spec)
                });
                buf.copy_interleaved_ref(decoded);
                let samples = buf.samples();
                for frame in samples.chunks_exact(channels) {
                    let sum: f32 = frame.iter().sum();
                    mono_samples.push(sum / channels as f32);
                }
            }
            println!(
                "Decoded {} mono samples at {}Hz",
                mono_samples.len(),
                src_rate
            );

            let pcm =
                crate::services::audio_capture::desktop::mono_f32_to_pcm8k(&mono_samples, src_rate);
            println!(
                "Resampled PCM: {} bytes (duration: {:.2}s)",
                pcm.len(),
                pcm.len() as f32 / 16000.0
            );

            let client = reqwest::Client::new();
            let session = KgSession::default();

            let res = identify_music(&client, &session, pcm).await;
            println!("Result: {:?}", res);
            if let Ok(v) = &res {
                let c = parse_candidates(v);
                println!("Candidates: {}", c.len());
            }
        });
    }
}
