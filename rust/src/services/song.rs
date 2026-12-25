use std::collections::BTreeMap;

use reqwest::Method;
use serde_json::{json, Value};

use crate::error::AppResult;
use crate::kugou::{
    config, crypto,
    models::PlayUrlData,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};

const MAGIC_QUALITIES: &[&str] = &["piano", "acappella", "subwoofer", "ancient", "dj", "surnay"];

/// 伴奏匹配 / KTV 数量接口 `sign` 参数的固定后缀（.NET RawSongApi 内联字面量）。
const ACCOMPANY_SIGN_SUFFIX: &str = "*s&iN#G70*";

/// GetPrivilegeLite 请求的 qualities 列表（.NET 内联数组，顺序照抄）。
const PRIVILEGE_LITE_QUALITIES: &[&str] = &[
    "128",
    "320",
    "flac",
    "high",
    "viper_atmos",
    "viper_tape",
    "viper_clear",
    "super",
    "multitrack",
];

/// GetUrlNew 请求的 qualities 列表（.NET 内联数组，顺序照抄）。
const URL_NEW_QUALITIES: &[&str] = &[
    "128",
    "320",
    "flac",
    "high",
    "multitrack",
    "viper_atmos",
    "viper_tape",
    "viper_clear",
    "super",
];

/// 当前 Unix 毫秒（对应 .NET `DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()`）。
fn now_millis() -> i64 {
    chrono::Utc::now().timestamp_millis()
}

/// 音质归一化（对应 .NET RawSongApi.GetUrlAsync）。
///
/// 只有 `None` 回退到默认 128；特殊音质加 `magic_` 前缀；其余（含空串）
/// 原样透传——.NET 是 `quality ?? AudioQuality.Default`，空串不会被当成缺省。
fn normalize_quality(quality: Option<&str>) -> String {
    match quality {
        Some(q) if MAGIC_QUALITIES.contains(&q) => format!("magic_{q}"),
        Some(q) => q.to_string(),
        None => "128".to_string(),
    }
}

/// 逗号分割 + 逐项 trim + 去空项（对应 .NET `Split(',', RemoveEmptyEntries | TrimEntries)`）。
fn split_comma(value: &str) -> Vec<&str> {
    value
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect()
}

/// 可缺省输入版的 [`split_comma`]（`None` 等价空串）。
fn split_comma_opt(value: Option<&str>) -> Vec<&str> {
    value.map(split_comma).unwrap_or_default()
}

/// 对应 .NET RawSongApi.BuildSortedParamString：
/// 按 key 字节序（等价 `StringComparer.Ordinal`）排序后，用 `separator` 连接 `k=v`。
fn build_sorted_param_string(params: &BTreeMap<String, String>, separator: &str) -> String {
    params
        .iter()
        .map(|(k, v)| format!("{k}={v}"))
        .collect::<Vec<_>>()
        .join(separator)
}

/// 对应 .NET RawSongApi.CalcJoinedSignature：
/// `md5(salt + BuildSortedParamString(params, separator) + salt)`。
fn calc_joined_signature(params: &BTreeMap<String, String>, salt: &str, separator: &str) -> String {
    let joined = build_sorted_param_string(params, separator);
    crypto::md5_str(&format!("{salt}{joined}{salt}"))
}

/// 对应 .NET RawSongApi.CalcAndroidRawSignature：
/// `md5(LiteSalt + 无分隔符排序串 + LiteSalt)`。
fn calc_android_raw_signature(params: &BTreeMap<String, String>) -> String {
    calc_joined_signature(params, config::LITE_SALT, "")
}

/// 伴奏匹配 / KTV 数量接口的 `sign`：
/// `md5("&" 连接的排序串 + "*s&iN#G70*")[8..24]`（十六进制小写第 9~24 个字符）。
fn calc_accompany_sign(params: &BTreeMap<String, String>) -> String {
    let joined = build_sorted_param_string(params, "&");
    let digest = crypto::md5_str(&format!("{joined}{ACCOMPANY_SIGN_SUFFIX}"));
    digest[8..24].to_string()
}

// ===== 获取播放地址（GetUrlAsync）=====

fn build_get_play_url_request(
    session: &KgSession,
    hash: &str,
    quality: Option<&str>,
    album_id: Option<&str>,
    album_audio_id: Option<&str>,
    free_part: bool,
) -> KgRequest {
    let dfid = if session.dfid.trim().is_empty() || session.dfid == "-" {
        crypto::random_string(24)
    } else {
        session.dfid.clone()
    };
    let normalized_quality = normalize_quality(quality);

    KgRequest::get("/v5/url")
        .param("album_id", album_id.unwrap_or("0"))
        .param("area_code", "1")
        .param("hash", hash.to_lowercase())
        .param("ssa_flag", "is_fromtrack")
        .param("version", "11430")
        .param("page_id", "967177915")
        .param("quality", normalized_quality)
        .param("album_audio_id", album_audio_id.unwrap_or("0"))
        .param("behavior", "play")
        .param("pid", "411")
        .param("cmd", "26")
        .param("pidversion", "3001")
        .param("IsFreePart", if free_part { "1" } else { "0" })
        // .NET RawSongApi.GetUrlAsync 的 ppageId 缺省/空白值（SongClient 默认传
        // "356753938"，但服务层按 Raw 透传语义保留 Raw 的默认）。
        .param("ppage_id", "356753938,823673182,967485191")
        .param("cdnBackup", "1")
        .param("module", "")
        .param("clientver", "11430")
        .router("trackercdn.kugou.com")
        .signature_type(SignatureType::V5)
        .specific_dfid(dfid)
}

pub async fn get_play_url(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
    quality: Option<&str>,
    album_id: Option<&str>,
    album_audio_id: Option<&str>,
    free_part: bool,
) -> AppResult<Value> {
    let req =
        build_get_play_url_request(session, hash, quality, album_id, album_audio_id, free_part);
    transport::send(client, session, &req).await
}

// ===== 获取音乐详情（GetAudioAsync）=====

fn build_get_audio_request(session: &KgSession, hash: &str, client_time_ms: i64) -> KgRequest {
    let dfid = if session.dfid.trim().is_empty() {
        "-".to_string()
    } else {
        session.dfid.clone()
    };
    // .NET: IsNullOrWhiteSpace(session.Mid) ? CalcNewMid(session.Dfid) : session.Mid
    // 注意传入的是原始 session.Dfid，而不是回退后的 "-"。
    let mid = if session.mid.trim().is_empty() {
        crypto::calc_new_mid(&session.dfid)
    } else {
        session.mid.clone()
    };
    // .NET 序列化含 null 字段，显式写 null 不省略。
    let token = if session.token.trim().is_empty() {
        Value::Null
    } else {
        json!(session.token)
    };
    let userid = if session.userid.trim().is_empty() || session.userid == "0" {
        Value::Null
    } else {
        json!(session.userid)
    };
    let data: Vec<Value> = split_comma(hash)
        .into_iter()
        .map(|h| json!({ "hash": h, "audio_id": 0 }))
        .collect();
    let body = json!({
        "appid": config::APP_ID,
        "clienttime": client_time_ms,
        "clientver": config::CLIENT_VER,
        "data": data,
        "dfid": dfid,
        "key": signer::calc_login_key(client_time_ms),
        "mid": mid,
        "token": token,
        "userid": userid,
    });

    KgRequest::get("/v1/audio/audio")
        .method(Method::POST)
        .base_url("http://kmr.service.kugou.com")
        .router("kmr.service.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

/// 获取音乐详情（对应 .NET RawSongApi.GetAudioAsync）。
pub async fn get_audio(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
) -> AppResult<Value> {
    let req = build_get_audio_request(session, hash, now_millis());
    transport::send(client, session, &req).await
}

// ===== 更多音乐版本（GetAudioRelatedAsync）=====

fn build_get_audio_related_request(
    album_audio_id: i64,
    page: i64,
    page_size: i64,
    sort: &str,
    kind: i64,
    show_type: i64,
    show_detail: bool,
) -> KgRequest {
    let mut params: BTreeMap<String, String> = BTreeMap::new();
    params.insert("album_audio_id".into(), album_audio_id.to_string());
    params.insert("appid".into(), "1005".into());
    params.insert("area_code".into(), "1".into());
    params.insert("clientver".into(), "12329".into());

    if !show_detail {
        params.insert("page".into(), page.to_string());
        params.insert("pagesize".into(), page_size.to_string());
        params.insert("show_input".into(), "1".into());
        params.insert("show_type".into(), show_type.to_string());
        let sort_value = match sort {
            "hot" => "2",
            "new" => "3",
            _ => "1",
        };
        params.insert("sort".into(), sort_value.into());
        params.insert("type".into(), kind.to_string());
    }

    params.insert("version".into(), "1".into());
    // 先算签名（不含 signature 本身），再作为普通 query 参数加入。
    let signature = calc_joined_signature(&params, config::OFFICIAL_SALT, "");
    params.insert("signature".into(), signature);

    let path = if show_detail {
        "/v2/audio_related/total"
    } else {
        "/v3/album_audio/related"
    };
    let mut req = KgRequest::get(path)
        .base_url("https://listkmrp3cdnretry.kugou.com")
        .clear_default_params()
        .not_signature()
        .signature_type(SignatureType::Default);
    req.params = params;
    req
}

/// 更多音乐版本（对应 .NET RawSongApi.GetAudioRelatedAsync）。
#[allow(clippy::too_many_arguments)]
pub async fn get_audio_related(
    client: &reqwest::Client,
    session: &KgSession,
    album_audio_id: i64,
    page: i64,
    page_size: i64,
    sort: &str,
    kind: i64,
    show_type: i64,
    show_detail: bool,
) -> AppResult<Value> {
    let req = build_get_audio_related_request(
        album_audio_id,
        page,
        page_size,
        sort,
        kind,
        show_type,
        show_detail,
    );
    transport::send(client, session, &req).await
}

// ===== 伴奏匹配（GetAudioAccompanyMatchingAsync）=====

fn build_get_audio_accompany_matching_request(
    hash: &str,
    mix_id: i64,
    file_name: Option<&str>,
) -> KgRequest {
    let mut params: BTreeMap<String, String> = BTreeMap::new();
    params.insert("isteen".into(), "0".into());
    params.insert("mixId".into(), mix_id.to_string());
    params.insert("usemkv".into(), "1".into());
    params.insert("platform".into(), "2".into());
    params.insert("fileName".into(), file_name.unwrap_or("").to_string());
    params.insert("hash".into(), hash.to_string());
    params.insert("version".into(), "12375".into());
    params.insert("appid".into(), config::APP_ID.into());

    let sign = calc_accompany_sign(&params);
    params.insert("sign".into(), sign);

    let mut req =
        KgRequest::get("/sing7/accompanywan/json/v2/cdn/optimal_matching_accompany_2_listen.do")
            .base_url("https://nsongacsing.kugou.com")
            .clear_default_params()
            .not_signature()
            .signature_type(SignatureType::Default);
    req.params = params;
    req
}

/// 获取伴奏匹配（对应 .NET RawSongApi.GetAudioAccompanyMatchingAsync）。
pub async fn get_audio_accompany_matching(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
    mix_id: i64,
    file_name: Option<&str>,
) -> AppResult<Value> {
    let req = build_get_audio_accompany_matching_request(hash, mix_id, file_name);
    transport::send(client, session, &req).await
}

// ===== KTV 数量（GetAudioKtvTotalAsync）=====

fn build_get_audio_ktv_total_request(
    song_id: i64,
    song_hash: &str,
    singer_name: &str,
) -> KgRequest {
    let mut params: BTreeMap<String, String> = BTreeMap::new();
    params.insert("isteen".into(), "0".into());
    params.insert("songId".into(), song_id.to_string());
    params.insert("usemkv".into(), "1".into());
    params.insert("platform".into(), "2".into());
    params.insert("singerName".into(), singer_name.to_string());
    params.insert("songHash".into(), song_hash.to_string());
    params.insert("version".into(), "12375".into());
    params.insert("appid".into(), config::APP_ID.into());

    let sign = calc_accompany_sign(&params);
    params.insert("sign".into(), sign);

    let mut req =
        KgRequest::get("/sing7/listenguide/json/v2/cdn/listenguide/get_total_opus_num_v02.do")
            .base_url("https://acsing.service.kugou.com")
            .clear_default_params()
            .not_signature()
            .signature_type(SignatureType::Default);
    req.params = params;
    req
}

/// 获取音乐 K 歌数量（对应 .NET RawSongApi.GetAudioKtvTotalAsync）。
pub async fn get_audio_ktv_total(
    client: &reqwest::Client,
    session: &KgSession,
    song_id: i64,
    song_hash: &str,
    singer_name: &str,
) -> AppResult<Value> {
    let req = build_get_audio_ktv_total_request(song_id, song_hash, singer_name);
    transport::send(client, session, &req).await
}

// ===== KMR 歌曲 MV（GetKmrAudioMvAsync）=====

fn build_get_kmr_audio_mv_request(album_audio_ids: &str, fields: Option<&str>) -> KgRequest {
    let data: Vec<Value> = split_comma(album_audio_ids)
        .into_iter()
        .map(|id| json!({ "album_audio_id": id }))
        .collect();
    let body = json!({
        "data": data,
        "fields": fields.unwrap_or(""),
    });

    KgRequest::get("/kmr/v1/audio/mv")
        .method(Method::POST)
        .router("openapi.kugou.com")
        .custom_header("KG-TID", "38")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

/// 获取歌曲 MV（对应 .NET RawSongApi.GetKmrAudioMvAsync）。
pub async fn get_kmr_audio_mv(
    client: &reqwest::Client,
    session: &KgSession,
    album_audio_ids: &str,
    fields: Option<&str>,
) -> AppResult<Value> {
    let req = build_get_kmr_audio_mv_request(album_audio_ids, fields);
    transport::send(client, session, &req).await
}

// ===== KMR 歌曲信息（GetKmrAudioAsync）=====

fn build_get_kmr_audio_request(album_audio_ids: &str, fields: Option<&str>) -> KgRequest {
    let data: Vec<Value> = split_comma(album_audio_ids)
        .into_iter()
        .map(|id| json!({ "entity_id": id.parse::<i64>().unwrap_or(0) }))
        .collect();
    let body = json!({
        "data": data,
        "fields": fields.unwrap_or("base"),
    });

    KgRequest::get("/kmr/v2/audio")
        .method(Method::POST)
        .router("openapi.kugou.com")
        .custom_header("KG-TID", "238")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

/// 获取音乐专辑/歌手信息（对应 .NET RawSongApi.GetKmrAudioAsync）。
pub async fn get_kmr_audio(
    client: &reqwest::Client,
    session: &KgSession,
    album_audio_ids: &str,
    fields: Option<&str>,
) -> AppResult<Value> {
    let req = build_get_kmr_audio_request(album_audio_ids, fields);
    transport::send(client, session, &req).await
}

// ===== 歌曲成绩单（GetSongRankingAsync / GetSongRankingFilterAsync）=====

fn build_get_song_ranking_request(album_audio_id: &str) -> KgRequest {
    KgRequest::get("/grow/v1/song_ranking/play_page/ranking_info")
        .param("album_audio_id", album_audio_id)
        .signature_type(SignatureType::Default)
}

/// 歌曲成绩单（对应 .NET RawSongApi.GetSongRankingAsync）。
pub async fn get_song_ranking(
    client: &reqwest::Client,
    session: &KgSession,
    album_audio_id: &str,
) -> AppResult<Value> {
    let req = build_get_song_ranking_request(album_audio_id);
    transport::send(client, session, &req).await
}

fn build_get_song_ranking_filter_request(
    album_audio_id: &str,
    page: i64,
    page_size: i64,
) -> KgRequest {
    KgRequest::get("/grow/v1/song_ranking/unlock/v2/ranking_filter")
        .param("album_audio_id", album_audio_id)
        .param("page", page.to_string())
        .param("pagesize", page_size.to_string())
        .signature_type(SignatureType::Default)
}

/// 歌曲成绩单详情（对应 .NET RawSongApi.GetSongRankingFilterAsync）。
pub async fn get_song_ranking_filter(
    client: &reqwest::Client,
    session: &KgSession,
    album_audio_id: &str,
    page: i64,
    page_size: i64,
) -> AppResult<Value> {
    let req = build_get_song_ranking_filter_request(album_audio_id, page, page_size);
    transport::send(client, session, &req).await
}

// ===== 音乐详情（GetPrivilegeLiteAsync）=====

fn build_get_privilege_lite_request(hash: &str, album_ids: Option<&str>) -> KgRequest {
    let hashes = split_comma(hash);
    let albums = split_comma_opt(album_ids);
    let resource: Vec<Value> = hashes
        .iter()
        .enumerate()
        .map(|(i, h)| {
            let album_id = albums.get(i).copied().unwrap_or("0");
            json!({
                "type": "audio",
                "page_id": 0,
                "hash": *h,
                "album_id": album_id,
            })
        })
        .collect();
    let body = json!({
        "appid": config::APP_ID,
        "area_code": 1,
        "behavior": "play",
        "clientver": config::CLIENT_VER,
        "need_hash_offset": 1,
        "relate": 1,
        "support_verify": 1,
        "resource": resource,
        "qualities": PRIVILEGE_LITE_QUALITIES,
    });

    KgRequest::get("/v2/get_res_privilege/lite")
        .method(Method::POST)
        .router("media.store.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
}

/// 获取音乐详情/权限（对应 .NET RawSongApi.GetPrivilegeLiteAsync）。
pub async fn get_privilege_lite(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
    album_ids: Option<&str>,
) -> AppResult<Value> {
    let req = build_get_privilege_lite_request(hash, album_ids);
    transport::send(client, session, &req).await
}

// ===== 歌手和专辑图片（GetImagesAsync）=====

fn build_image_resource_data(
    hash: &str,
    album_ids: Option<&str>,
    album_audio_ids: Option<&str>,
) -> String {
    let hashes = split_comma(hash);
    let albums = split_comma_opt(album_ids);
    let album_audios = split_comma_opt(album_audio_ids);
    let data: Vec<Value> = hashes
        .iter()
        .enumerate()
        .map(|(i, h)| {
            let album_id = albums.get(i).copied().unwrap_or("0");
            let album_audio_id = album_audios.get(i).copied().unwrap_or("0");
            json!({
                "album_id": album_id,
                "hash": *h,
                "album_audio_id": album_audio_id,
            })
        })
        .collect();
    serde_json::to_string(&data).unwrap_or_default()
}

fn build_get_images_request(
    hash: &str,
    album_ids: Option<&str>,
    album_audio_ids: Option<&str>,
    count: i64,
) -> KgRequest {
    let data = build_image_resource_data(hash, album_ids, album_audio_ids);
    let mut params: BTreeMap<String, String> = BTreeMap::new();
    params.insert("album_image_type".into(), "-3".into());
    params.insert("appid".into(), config::APP_ID.into());
    params.insert("clientver".into(), config::CLIENT_VER.into());
    params.insert("author_image_type".into(), "3,4,5".into());
    params.insert("count".into(), count.to_string());
    params.insert("data".into(), data);
    params.insert("isCdn".into(), "1".into());
    params.insert("publish_time".into(), "1".into());

    let signature = calc_android_raw_signature(&params);
    params.insert("signature".into(), signature);

    let mut req = KgRequest::get("/container/v2/image")
        .base_url("https://expendablekmr.kugou.com")
        .clear_default_params()
        .not_signature()
        .signature_type(SignatureType::Default);
    req.params = params;
    req
}

/// 获取歌手和专辑图片（对应 .NET RawSongApi.GetImagesAsync）。
pub async fn get_images(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
    album_ids: Option<&str>,
    album_audio_ids: Option<&str>,
    count: i64,
) -> AppResult<Value> {
    let req = build_get_images_request(hash, album_ids, album_audio_ids, count);
    transport::send(client, session, &req).await
}

// ===== 歌曲图片（GetAudioImagesAsync）=====

fn build_audio_image_resource_data(
    hash: &str,
    audio_ids: Option<&str>,
    album_audio_ids: Option<&str>,
    file_names: Option<&str>,
) -> String {
    let hashes = split_comma(hash);
    let audios = split_comma_opt(audio_ids);
    let album_audios = split_comma_opt(album_audio_ids);
    let names = split_comma_opt(file_names);
    let data: Vec<Value> = hashes
        .iter()
        .enumerate()
        .map(|(i, h)| {
            let audio_id = audios.get(i).copied().unwrap_or("0");
            let album_audio_id = album_audios.get(i).copied().unwrap_or("0");
            let filename = names.get(i).copied().unwrap_or("");
            json!({
                "audio_id": audio_id,
                "hash": *h,
                "album_audio_id": album_audio_id,
                "filename": filename,
            })
        })
        .collect();
    serde_json::to_string(&data).unwrap_or_default()
}

fn build_get_audio_images_request(
    hash: &str,
    audio_ids: Option<&str>,
    album_audio_ids: Option<&str>,
    file_names: Option<&str>,
    count: i64,
) -> KgRequest {
    let data = build_audio_image_resource_data(hash, audio_ids, album_audio_ids, file_names);
    let mut params: BTreeMap<String, String> = BTreeMap::new();
    params.insert("appid".into(), config::APP_ID.into());
    params.insert("clientver".into(), config::CLIENT_VER.into());
    params.insert("count".into(), count.to_string());
    params.insert("data".into(), data);
    params.insert("isCdn".into(), "1".into());
    params.insert("publish_time".into(), "1".into());
    params.insert("show_authors".into(), "1".into());

    let signature = calc_android_raw_signature(&params);
    params.insert("signature".into(), signature);

    let mut req = KgRequest::get("/v2/author_image/audio")
        .base_url("https://expendablekmr.kugou.com")
        .clear_default_params()
        .not_signature()
        .signature_type(SignatureType::Default);
    req.params = params;
    req
}

/// 获取歌曲图片（对应 .NET RawSongApi.GetAudioImagesAsync）。
pub async fn get_audio_images(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
    audio_ids: Option<&str>,
    album_audio_ids: Option<&str>,
    file_names: Option<&str>,
    count: i64,
) -> AppResult<Value> {
    let req = build_get_audio_images_request(hash, audio_ids, album_audio_ids, file_names, count);
    transport::send(client, session, &req).await
}

// ===== 新版播放链接（GetUrlNewAsync）=====

/// .NET: IsNullOrWhiteSpace(session.Dfid) || session.Dfid == "-" ? RandomString(24) : session.Dfid
fn resolve_url_new_dfid(session: &KgSession) -> String {
    if session.dfid.trim().is_empty() || session.dfid == "-" {
        crypto::random_string(24)
    } else {
        session.dfid.clone()
    }
}

fn build_get_url_new_request(
    session: &KgSession,
    hash: &str,
    album_audio_id: Option<&str>,
    free_part: bool,
    client_time_ms: i64,
    dfid: &str,
) -> KgRequest {
    let mid = crypto::calc_new_mid(dfid);
    let userid = if session.userid.trim().is_empty() {
        "0"
    } else {
        session.userid.as_str()
    };
    let body = json!({
        "area_code": "1",
        "behavior": "play",
        "qualities": URL_NEW_QUALITIES,
        "resource": {
            "album_audio_id": album_audio_id.unwrap_or(""),
            "collect_list_id": "3",
            "collect_time": client_time_ms,
            "hash": hash,
            "id": 0,
            "page_id": 1,
            "type": "audio",
        },
        "token": session.token,
        "tracker_param": {
            "all_m": 1,
            "auth": "",
            "is_free_part": if free_part { 1 } else { 0 },
            // KgUtils.Md5($"{hash}{V5KeySalt}{AppId}{mid}{userId}")
            "key": signer::calc_v5_key(hash, userid, &mid),
            "module_id": 0,
            "need_climax": 1,
            "need_xcdn": 1,
            "open_time": "",
            "pid": "411",
            "pidversion": "3001",
            "priv_vip_type": "6",
            "viptoken": session.vip_token,
        },
        "userid": userid,
        "vip": session.vip_type,
    });

    KgRequest::get("/v6/priv_url")
        .method(Method::POST)
        .base_url("http://tracker.kugou.com")
        .json_body(body)
        .signature_type(SignatureType::Default)
        .session_override("dfid", dfid)
}

/// 获取音乐 URL（新版，对应 .NET RawSongApi.GetUrlNewAsync）。
pub async fn get_url_new(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
    album_audio_id: Option<&str>,
    free_part: bool,
) -> AppResult<Value> {
    let dfid = resolve_url_new_dfid(session);
    let req = build_get_url_new_request(
        session,
        hash,
        album_audio_id,
        free_part,
        now_millis(),
        &dfid,
    );
    transport::send(client, session, &req).await
}

// ===== MV 播放地址（GetVideoUrlAsync）=====

fn build_get_video_url_request(hash: &str) -> KgRequest {
    KgRequest::get("/v2/interface/index")
        .param("backupdomain", "1")
        .param("cmd", "123")
        .param("ext", "mp4")
        .param("ismp3", "0")
        .param("hash", hash)
        .param("pid", "1")
        .param("type", "1")
        .router("trackermv.kugou.com")
        .signature_type(SignatureType::V5)
}

/// 获取 MV 播放地址（对应 .NET RawSongApi.GetVideoUrlAsync）。
pub async fn get_video_url(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
) -> AppResult<Value> {
    let req = build_get_video_url_request(hash);
    transport::send(client, session, &req).await
}

// ===== 试听高潮（GetSongClimaxAsync）=====

/// 试听高潮（对应 .NET RawSongApi.GetSongClimaxAsync）。
///
/// 上游接口：GET https://expendablekmrcdn.kugou.com/v1/audio_climax/audio
/// 参数 `data` 为 JSON 字符串数组，如 `[{"hash":"<hash1>"},{"hash":"<hash2>"}]`；
/// `hash` 支持逗号分隔传多个。返回上游原始 JSON 透传。
pub async fn get_song_climax(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
) -> AppResult<Value> {
    let data: Vec<Value> = hash
        .split(',')
        .filter(|s| !s.trim().is_empty())
        .map(|h| json!({ "hash": h.trim() }))
        .collect();
    let req = KgRequest::get("/v1/audio_climax/audio")
        .base_url("https://expendablekmrcdn.kugou.com")
        .param("data", serde_json::to_string(&data).unwrap_or_default())
        .signature_type(SignatureType::Default);
    transport::send(client, session, &req).await
}

// ===== 播放地址解析（SongClient.GetPlayInfoAsync）=====

/// 类型化播放地址解析（.NET SongClient.GetPlayInfoAsync）。
///
/// 当前 `/song/url` 虚拟路由保持透传 Raw 播放地址 JSON（Dart 端既有契约，
/// PlayUrlData 仅保留部分字段），因此保留该高层封装但暂未接线。
#[allow(dead_code)]
pub async fn get_play_info(
    client: &reqwest::Client,
    session: &KgSession,
    hash: &str,
    quality: Option<&str>,
    album_id: Option<&str>,
    album_audio_id: Option<&str>,
    free_part: bool,
) -> AppResult<PlayUrlData> {
    let v = get_play_url(
        client,
        session,
        hash,
        quality,
        album_id,
        album_audio_id,
        free_part,
    )
    .await?;
    let data: PlayUrlData = serde_json::from_value(v)
        .map_err(|e| crate::error::AppError::Internal(format!("解析播放链接结果失败: {e}")))?;
    Ok(data)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn map(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
        pairs
            .iter()
            .map(|(k, v)| ((*k).to_string(), (*v).to_string()))
            .collect()
    }

    fn logged_in_session() -> KgSession {
        KgSession {
            userid: "10086".into(),
            token: "tok123".into(),
            vip_type: "1".into(),
            vip_token: "viptok".into(),
            dfid: "device-dfid-01".into(),
            mid: String::new(),
            ..Default::default()
        }
    }

    fn is_random_dfid(s: &str) -> bool {
        s.len() == 24
            && s != "-"
            && s.chars()
                .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit())
    }

    // ===== 签名辅助函数 =====

    #[test]
    fn sorted_param_string_orders_by_key_bytes_and_joins_with_separator() {
        let params = map(&[("b", "2"), ("a", "1"), ("A", "3")]);
        assert_eq!(build_sorted_param_string(&params, "&"), "A=3&a=1&b=2");
        assert_eq!(build_sorted_param_string(&params, ""), "A=3a=1b=2");
        // 空分隔符下不同 key 直接首尾相接，不做额外转义
        let params = map(&[("isCdn", "1"), ("data", "[{\"h\":1}]")]);
        assert_eq!(
            build_sorted_param_string(&params, ""),
            "data=[{\"h\":1}]isCdn=1"
        );
        let empty: BTreeMap<String, String> = BTreeMap::new();
        assert_eq!(build_sorted_param_string(&empty, "&"), "");
    }

    #[test]
    fn joined_signature_matches_fixed_md5_vectors() {
        let params = map(&[("b", "2"), ("a", "1"), ("A", "3")]);
        // md5("S" + "A=3&a=1&b=2" + "S")
        assert_eq!(
            calc_joined_signature(&params, "S", "&"),
            "b3dc90cd9d88aecf88c54eb5f4adb5e3"
        );
        // md5("S" + "A=3a=1b=2" + "S")
        assert_eq!(
            calc_joined_signature(&params, "S", ""),
            "c2473502ad491d790d891657f428a36e"
        );
    }

    #[test]
    fn android_raw_signature_uses_lite_salt_on_both_ends() {
        let params = map(&[
            ("album_image_type", "-3"),
            ("appid", "3116"),
            ("author_image_type", "3,4,5"),
            ("clientver", "11440"),
            ("count", "5"),
            ("data", r#"[{"hash":"ABC"}]"#),
            ("isCdn", "1"),
            ("publish_time", "1"),
        ]);
        // md5(LiteSalt + 排序后无分隔符 k=v + LiteSalt)
        assert_eq!(
            calc_android_raw_signature(&params),
            "bbe8eb1b34a55500923fcc0c14ed890b"
        );
        assert_eq!(
            calc_android_raw_signature(&params),
            calc_joined_signature(&params, config::LITE_SALT, "")
        );
    }

    #[test]
    fn accompany_and_ktv_sign_slice_the_middle_16_hex_chars() {
        // 伴奏匹配：md5("appid=3116&fileName=test.flac&hash=ABCDEF&isteen=0&mixId=12345&platform=2&usemkv=1&version=12375*s&iN#G70*")[8..24]
        let accompany = map(&[
            ("isteen", "0"),
            ("mixId", "12345"),
            ("usemkv", "1"),
            ("platform", "2"),
            ("fileName", "test.flac"),
            ("hash", "ABCDEF"),
            ("version", "12375"),
            ("appid", "3116"),
        ]);
        assert_eq!(calc_accompany_sign(&accompany), "3fabea5196ff94b3");
        assert_eq!(
            crypto::md5_str(&format!(
                "{}*s&iN#G70*",
                build_sorted_param_string(&accompany, "&")
            )),
            "252e2ec33fabea5196ff94b37d917770"
        );
        assert_eq!(calc_accompany_sign(&accompany).len(), 16);

        // KTV 数量：md5("appid=3116&isteen=0&platform=2&singerName=周杰伦&songHash=ABCDEF&songId=987654&usemkv=1&version=12375*s&iN#G70*")[8..24]
        let ktv = map(&[
            ("isteen", "0"),
            ("songId", "987654"),
            ("usemkv", "1"),
            ("platform", "2"),
            ("singerName", "周杰伦"),
            ("songHash", "ABCDEF"),
            ("version", "12375"),
            ("appid", "3116"),
        ]);
        assert_eq!(calc_accompany_sign(&ktv), "bf939d5bec16cd85");
        assert_eq!(
            build_sorted_param_string(&ktv, "&"),
            "appid=3116&isteen=0&platform=2&singerName=周杰伦&songHash=ABCDEF&songId=987654&usemkv=1&version=12375"
        );
    }

    #[test]
    fn split_comma_trims_and_drops_empty_items() {
        assert_eq!(split_comma(" a , ,b,  "), vec!["a", "b"]);
        assert_eq!(split_comma(""), Vec::<&str>::new());
        assert_eq!(split_comma_opt(None), Vec::<&str>::new());
        assert_eq!(split_comma_opt(Some(" x ,, y ")), vec!["x", "y"]);
    }

    // ===== 既有 get_play_url（RawSongApi.GetUrlAsync）对齐 =====

    #[test]
    fn normalize_quality_matches_dotnet() {
        assert_eq!(normalize_quality(None), "128");
        // .NET 是 quality ?? AudioQuality.Default：仅 null 回退，空串原样透传
        assert_eq!(normalize_quality(Some("")), "");
        assert_eq!(normalize_quality(Some("128")), "128");
        assert_eq!(normalize_quality(Some("flac")), "flac");
        ok_quality();
        // 精确匹配魔改音质，大小写不归一
        assert_eq!(normalize_quality(Some("FLAC")), "FLAC");
    }

    fn ok_quality() {
        for q in MAGIC_QUALITIES {
            assert_eq!(normalize_quality(Some(q)), format!("magic_{q}"));
        }
    }

    #[test]
    fn build_get_play_url_request_matches_dotnet_defaults() {
        let session = KgSession {
            dfid: "reald5dfid".into(),
            ..Default::default()
        };
        let req = build_get_play_url_request(&session, "ABCDEF", None, None, None, false);
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/v5/url");
        assert_eq!(req.specific_router.as_deref(), Some("trackercdn.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::V5);
        assert!(req.base_url.is_none());
        assert_eq!(
            req.params,
            map(&[
                ("album_id", "0"),
                ("area_code", "1"),
                ("hash", "abcdef"),
                ("ssa_flag", "is_fromtrack"),
                ("version", "11430"),
                ("page_id", "967177915"),
                ("quality", "128"),
                ("album_audio_id", "0"),
                ("behavior", "play"),
                ("pid", "411"),
                ("cmd", "26"),
                ("pidversion", "3001"),
                ("IsFreePart", "0"),
                ("ppage_id", "356753938,823673182,967485191"),
                ("cdnBackup", "1"),
                ("module", ""),
                ("clientver", "11430"),
            ])
        );
        assert_eq!(req.specific_dfid.as_deref(), Some("reald5dfid"));

        // 显式参数：空 quality 原样透传（.NET 仅 null 回退）、album/album_audio_id 透传、free_part=1
        let req = build_get_play_url_request(
            &session,
            "ABCDEF",
            Some(""),
            Some("99"),
            Some("12345"),
            true,
        );
        assert_eq!(req.params.get("quality").map(String::as_str), Some(""));
        assert_eq!(req.params.get("album_id").map(String::as_str), Some("99"));
        assert_eq!(
            req.params.get("album_audio_id").map(String::as_str),
            Some("12345")
        );
        assert_eq!(req.params.get("IsFreePart").map(String::as_str), Some("1"));

        let req = build_get_play_url_request(&session, "ABCDEF", Some("piano"), None, None, false);
        assert_eq!(
            req.params.get("quality").map(String::as_str),
            Some("magic_piano")
        );
    }

    #[test]
    fn build_get_play_url_request_randomizes_missing_dfid() {
        for blank in ["-", "", "   "] {
            let session = KgSession {
                dfid: blank.into(),
                ..Default::default()
            };
            let req = build_get_play_url_request(&session, "ABC", None, None, None, false);
            let dfid = req.specific_dfid.expect("V5 播放链接必须带 specific_dfid");
            assert!(
                is_random_dfid(&dfid),
                "dfid={blank:?} 应生成 24 位随机值，实际 {dfid}"
            );
        }
    }

    // ===== get_audio =====

    #[test]
    fn build_get_audio_request_matches_dotnet_fields() {
        let session = logged_in_session();
        let req = build_get_audio_request(&session, " ABC , ,DEF ", 1_700_000_000_000);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/v1/audio/audio");
        assert_eq!(
            req.base_url.as_deref(),
            Some("http://kmr.service.kugou.com")
        );
        assert_eq!(
            req.specific_router.as_deref(),
            Some("kmr.service.kugou.com")
        );
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.params.is_empty());
        assert!(!req.clear_default_params);
        assert!(!req.not_signature);

        let body = req.body.as_ref().expect("get_audio 应带 JSON body");
        assert!(body["appid"].is_string());
        assert_eq!(body["appid"].as_str(), Some(config::APP_ID));
        assert!(body["clienttime"].is_i64());
        assert_eq!(body["clienttime"].as_i64(), Some(1_700_000_000_000));
        assert!(body["clientver"].is_string());
        assert_eq!(body["clientver"].as_str(), Some(config::CLIENT_VER));
        assert_eq!(
            body["data"],
            json!([
                { "hash": "ABC", "audio_id": 0 },
                { "hash": "DEF", "audio_id": 0 },
            ])
        );
        assert!(body["data"][0]["audio_id"].is_i64());
        assert_eq!(body["dfid"].as_str(), Some("device-dfid-01"));
        assert_eq!(
            body["key"].as_str(),
            Some("d0ea4884a9807886a7c7e582cda713fa")
        );
        let login_key = signer::calc_login_key(1_700_000_000_000);
        assert_eq!(body["key"].as_str(), Some(login_key.as_str()));
        // mid 缺失时用原始 session.dfid 现算（CalcNewMid），与 .NET 一致
        assert_eq!(
            body["mid"].as_str(),
            Some("26080537101199127303917260889365685027")
        );
        let derived_mid = crypto::calc_new_mid("device-dfid-01");
        assert_eq!(body["mid"].as_str(), Some(derived_mid.as_str()));
        assert_eq!(body["token"].as_str(), Some("tok123"));
        assert_eq!(body["userid"].as_str(), Some("10086"));
    }

    #[test]
    fn build_get_audio_request_blank_fields_fall_back_and_null_fields_stay_present() {
        let session = KgSession {
            userid: "  ".into(),
            token: "  ".into(),
            dfid: "  ".into(),
            mid: "  ".into(),
            ..Default::default()
        };
        let req = build_get_audio_request(&session, "H1", 1_700_000_000_000);
        let body = req.body.as_ref().unwrap();
        // dfid 空白 → "-"
        assert_eq!(body["dfid"].as_str(), Some("-"));
        // mid 空白 → CalcNewMid(原始 session.dfid)，不是 CalcNewMid("-")
        assert_eq!(
            body["mid"].as_str(),
            Some("47465664344631078542123352132901897903")
        );
        let raw_dfid_mid = crypto::calc_new_mid("  ");
        assert_eq!(body["mid"].as_str(), Some(raw_dfid_mid.as_str()));
        assert_ne!(
            body["mid"].as_str(),
            Some(crypto::calc_new_mid("-").as_str())
        );
        // token / userid 空白 → 字段存在且为 JSON null（不可省略）
        assert!(body.get("token").is_some());
        assert!(body["token"].is_null());
        assert!(body.get("userid").is_some());
        assert!(body["userid"].is_null());

        // userid == "0" 同样为 null；显式 mid 优先于现算；token 为空 → null
        let session = KgSession {
            userid: "0".into(),
            token: String::new(),
            dfid: "reald5".into(),
            mid: "123456789012345678901234567890".into(),
            ..Default::default()
        };
        let req = build_get_audio_request(&session, "H1", 1);
        let body = req.body.as_ref().unwrap();
        assert!(body["token"].is_null());
        assert!(body["userid"].is_null());
        assert_eq!(body["dfid"].as_str(), Some("reald5"));
        assert_eq!(body["mid"].as_str(), Some("123456789012345678901234567890"));

        // 默认会话（dfid="-"、mid="-"）原样透传，不当成空白
        let session = KgSession::default();
        let req = build_get_audio_request(&session, "H1", 1);
        let body = req.body.as_ref().unwrap();
        assert_eq!(body["dfid"].as_str(), Some("-"));
        assert_eq!(body["mid"].as_str(), Some("-"));
        assert!(body["token"].is_null());
        assert!(body["userid"].is_null());

        // 非法/空 hash → 空 data 数组（字段仍存在）
        let req = build_get_audio_request(&logged_in_session(), " , ", 1);
        assert_eq!(req.body.as_ref().unwrap()["data"], json!([]));
    }

    // ===== get_audio_related =====

    #[test]
    fn build_get_audio_related_request_show_detail_uses_total_path_and_minimal_params() {
        let req = build_get_audio_related_request(123, 2, 50, "hot", 3, 1, true);
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/v2/audio_related/total");
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://listkmrp3cdnretry.kugou.com")
        );
        assert!(req.specific_router.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.clear_default_params);
        assert!(req.not_signature);
        assert_eq!(
            req.params,
            map(&[
                ("album_audio_id", "123"),
                ("appid", "1005"),
                ("area_code", "1"),
                ("clientver", "12329"),
                ("version", "1"),
                // md5(OFFICIAL_SALT + "album_audio_id=123appid=1005area_code=1clientver=12329version=1" + OFFICIAL_SALT)
                ("signature", "ebef8e2850dcd9227f3877d8799b0d5b"),
            ])
        );
    }

    #[test]
    fn build_get_audio_related_request_list_adds_paging_sort_and_type() {
        let req = build_get_audio_related_request(42, 2, 50, "hot", 3, 1, false);
        assert_eq!(req.path, "/v3/album_audio/related");
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://listkmrp3cdnretry.kugou.com")
        );
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.clear_default_params);
        assert!(req.not_signature);
        assert_eq!(
            req.params,
            map(&[
                ("album_audio_id", "42"),
                ("appid", "1005"),
                ("area_code", "1"),
                ("clientver", "12329"),
                ("page", "2"),
                ("pagesize", "50"),
                ("show_input", "1"),
                ("show_type", "1"),
                ("sort", "2"),
                ("type", "3"),
                ("version", "1"),
                // md5(OFFICIAL_SALT + "album_audio_id=42appid=1005area_code=1clientver=12329page=2pagesize=50show_input=1show_type=1sort=2type=3version=1" + OFFICIAL_SALT)
                ("signature", "44bd00fe32f836099927a3a5c7f785b5"),
            ])
        );

        // sort 映射：hot→2，new→3，其余→1
        for (sort, expected) in [("hot", "2"), ("new", "3"), ("all", "1"), ("other", "1")] {
            let req = build_get_audio_related_request(42, 1, 30, sort, 0, 0, false);
            assert_eq!(
                req.params.get("sort").map(String::as_str),
                Some(expected),
                "sort={sort} 应映射为 {expected}"
            );
            // signature 必须等于对（不含 signature 的）参数表手算结果
            let mut without_signature = req.params.clone();
            without_signature.remove("signature");
            assert_eq!(
                req.params.get("signature"),
                Some(&calc_joined_signature(
                    &without_signature,
                    config::OFFICIAL_SALT,
                    ""
                ))
            );
        }
    }

    // ===== get_audio_accompany_matching =====

    #[test]
    fn build_get_audio_accompany_matching_request_matches_dotnet() {
        let req = build_get_audio_accompany_matching_request("ABCDEF", 12345, Some("test.flac"));
        assert_eq!(req.method, Method::GET);
        assert_eq!(
            req.path,
            "/sing7/accompanywan/json/v2/cdn/optimal_matching_accompany_2_listen.do"
        );
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://nsongacsing.kugou.com")
        );
        assert!(req.specific_router.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.clear_default_params);
        assert!(req.not_signature);
        assert_eq!(
            req.params,
            map(&[
                ("isteen", "0"),
                ("mixId", "12345"),
                ("usemkv", "1"),
                ("platform", "2"),
                ("fileName", "test.flac"),
                ("hash", "ABCDEF"),
                ("version", "12375"),
                ("appid", config::APP_ID),
                ("sign", "3fabea5196ff94b3"),
            ])
        );

        // fileName 缺省为空串；sign 按含 fileName="" 的参数表计算
        let req = build_get_audio_accompany_matching_request("ABCDEF", 12345, None);
        assert_eq!(req.params.get("fileName").map(String::as_str), Some(""));
        let mut without_sign = req.params.clone();
        without_sign.remove("sign");
        assert_eq!(
            req.params.get("sign"),
            Some(&calc_accompany_sign(&without_sign))
        );
        assert_eq!(req.params.get("sign").map(|s| s.len()), Some(16));
    }

    // ===== get_audio_ktv_total =====

    #[test]
    fn build_get_audio_ktv_total_request_matches_dotnet() {
        let req = build_get_audio_ktv_total_request(987654, "ABCDEF", "周杰伦");
        assert_eq!(req.method, Method::GET);
        assert_eq!(
            req.path,
            "/sing7/listenguide/json/v2/cdn/listenguide/get_total_opus_num_v02.do"
        );
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://acsing.service.kugou.com")
        );
        assert!(req.specific_router.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.clear_default_params);
        assert!(req.not_signature);
        assert_eq!(
            req.params,
            map(&[
                ("isteen", "0"),
                ("songId", "987654"),
                ("usemkv", "1"),
                ("platform", "2"),
                ("singerName", "周杰伦"),
                ("songHash", "ABCDEF"),
                ("version", "12375"),
                ("appid", config::APP_ID),
                ("sign", "bf939d5bec16cd85"),
            ])
        );
    }

    // ===== get_kmr_audio_mv / get_kmr_audio =====

    #[test]
    fn build_get_kmr_audio_mv_request_matches_dotnet() {
        let req = build_get_kmr_audio_mv_request(" 123 , ,456 ", None);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/kmr/v1/audio/mv");
        assert_eq!(req.specific_router.as_deref(), Some("openapi.kugou.com"));
        assert!(req.base_url.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(!req.clear_default_params);
        assert!(!req.not_signature);
        assert_eq!(
            req.custom_headers
                .as_ref()
                .and_then(|h| h.get("KG-TID"))
                .map(String::as_str),
            Some("38")
        );
        let body = req.body.as_ref().expect("kmr audio mv 应带 JSON body");
        assert_eq!(
            body["data"],
            json!([{ "album_audio_id": "123" }, { "album_audio_id": "456" }])
        );
        assert!(body["data"][0]["album_audio_id"].is_string());
        assert_eq!(body["fields"].as_str(), Some(""));
        assert!(body["fields"].is_string());

        let req = build_get_kmr_audio_mv_request("789", Some("mkv,tags"));
        assert_eq!(
            req.body.as_ref().unwrap()["fields"].as_str(),
            Some("mkv,tags")
        );
    }

    #[test]
    fn build_get_kmr_audio_request_matches_dotnet() {
        let req = build_get_kmr_audio_request("123, abc , ,456", None);
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/kmr/v2/audio");
        assert_eq!(req.specific_router.as_deref(), Some("openapi.kugou.com"));
        assert!(req.base_url.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(!req.clear_default_params);
        assert!(!req.not_signature);
        assert_eq!(
            req.custom_headers
                .as_ref()
                .and_then(|h| h.get("KG-TID"))
                .map(String::as_str),
            Some("238")
        );
        let body = req.body.as_ref().expect("kmr audio 应带 JSON body");
        assert_eq!(
            body["data"],
            json!([
                { "entity_id": 123 },
                { "entity_id": 0 },
                { "entity_id": 456 },
            ])
        );
        assert!(body["data"][0]["entity_id"].is_i64());
        assert!(body["data"][1]["entity_id"].is_i64());
        assert_eq!(body["fields"].as_str(), Some("base"));

        let req = build_get_kmr_audio_request("1", Some("base,authors"));
        assert_eq!(
            req.body.as_ref().unwrap()["fields"].as_str(),
            Some("base,authors")
        );
    }

    // ===== get_song_ranking / get_song_ranking_filter =====

    #[test]
    fn build_get_song_ranking_requests_match_dotnet() {
        let req = build_get_song_ranking_request("AID1");
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/grow/v1/song_ranking/play_page/ranking_info");
        assert!(req.base_url.is_none());
        assert!(req.specific_router.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(req.params, map(&[("album_audio_id", "AID1")]));

        let req = build_get_song_ranking_filter_request("AID1", 2, 50);
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/grow/v1/song_ranking/unlock/v2/ranking_filter");
        assert!(req.base_url.is_none());
        assert!(req.specific_router.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(
            req.params,
            map(&[
                ("album_audio_id", "AID1"),
                ("page", "2"),
                ("pagesize", "50"),
            ])
        );
    }

    // ===== get_privilege_lite =====

    #[test]
    fn build_get_privilege_lite_request_matches_dotnet() {
        let req = build_get_privilege_lite_request(" H1 , ,H2 ", Some(" A1 "));
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/v2/get_res_privilege/lite");
        assert_eq!(
            req.specific_router.as_deref(),
            Some("media.store.kugou.com")
        );
        assert!(req.base_url.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.custom_headers.is_none());
        assert!(req.params.is_empty());

        let body = req.body.as_ref().expect("privilege lite 应带 JSON body");
        assert!(body["appid"].is_string());
        assert_eq!(body["appid"].as_str(), Some(config::APP_ID));
        assert_eq!(body["area_code"].as_i64(), Some(1));
        assert_eq!(body["behavior"].as_str(), Some("play"));
        assert_eq!(body["clientver"].as_str(), Some(config::CLIENT_VER));
        assert_eq!(body["need_hash_offset"].as_i64(), Some(1));
        assert_eq!(body["relate"].as_i64(), Some(1));
        assert_eq!(body["support_verify"].as_i64(), Some(1));
        assert_eq!(
            body["resource"],
            json!([
                { "type": "audio", "page_id": 0, "hash": "H1", "album_id": "A1" },
                { "type": "audio", "page_id": 0, "hash": "H2", "album_id": "0" },
            ])
        );
        assert!(body["resource"][0]["type"].is_string());
        assert!(body["resource"][0]["page_id"].is_i64());
        assert!(body["resource"][0]["album_id"].is_string());
        assert_eq!(
            body["qualities"],
            json!([
                "128",
                "320",
                "flac",
                "high",
                "viper_atmos",
                "viper_tape",
                "viper_clear",
                "super",
                "multitrack"
            ])
        );

        // album_ids 缺省：每个 resource 的 album_id 回退 "0"
        let req = build_get_privilege_lite_request("H1,H2", None);
        let body = req.body.as_ref().unwrap();
        assert_eq!(
            body["resource"]
                .as_array()
                .unwrap()
                .iter()
                .map(|r| r["album_id"].as_str().unwrap())
                .collect::<Vec<_>>(),
            vec!["0", "0"]
        );
    }

    // ===== get_images =====

    #[test]
    fn build_get_images_request_matches_dotnet() {
        let req = build_get_images_request("H1, H2", Some("A1"), Some("AA1,AA2,AA3"), 5);
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/container/v2/image");
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://expendablekmr.kugou.com")
        );
        assert!(req.specific_router.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.clear_default_params);
        assert!(req.not_signature);
        let expected_data = r#"[{"album_audio_id":"AA1","album_id":"A1","hash":"H1"},{"album_audio_id":"AA2","album_id":"0","hash":"H2"}]"#;
        assert_eq!(
            req.params.get("data").map(String::as_str),
            Some(expected_data)
        );
        assert_eq!(
            req.params,
            map(&[
                ("album_image_type", "-3"),
                ("appid", config::APP_ID),
                ("author_image_type", "3,4,5"),
                ("clientver", config::CLIENT_VER),
                ("count", "5"),
                ("data", expected_data),
                ("isCdn", "1"),
                ("publish_time", "1"),
                // md5(LiteSalt + 排序后无分隔符 k=v（不含 signature）+ LiteSalt)
                ("signature", "52a2a578979d65f2bf5d1a231ed7c32d"),
            ])
        );
    }

    #[test]
    fn build_get_images_request_empty_inputs_fall_back_to_zero_fields() {
        let req = build_get_images_request("H1", None, None, 5);
        let expected_data = r#"[{"album_audio_id":"0","album_id":"0","hash":"H1"}]"#;
        assert_eq!(
            req.params.get("data").map(String::as_str),
            Some(expected_data)
        );
        let mut without_signature = req.params.clone();
        without_signature.remove("signature");
        assert_eq!(
            req.params.get("signature"),
            Some(&calc_android_raw_signature(&without_signature))
        );

        // 空 hash → data 为 "[]"
        let req = build_get_images_request(" , ", None, None, 5);
        assert_eq!(req.params.get("data").map(String::as_str), Some("[]"));
    }

    // ===== get_audio_images =====

    #[test]
    fn build_get_audio_images_request_matches_dotnet() {
        let req = build_get_audio_images_request("H1", Some("AU1"), Some("AA9"), Some("a.flac"), 3);
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/v2/author_image/audio");
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://expendablekmr.kugou.com")
        );
        assert!(req.specific_router.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.clear_default_params);
        assert!(req.not_signature);
        let expected_data =
            r#"[{"album_audio_id":"AA9","audio_id":"AU1","filename":"a.flac","hash":"H1"}]"#;
        assert_eq!(
            req.params.get("data").map(String::as_str),
            Some(expected_data)
        );
        assert_eq!(
            req.params,
            map(&[
                ("appid", config::APP_ID),
                ("clientver", config::CLIENT_VER),
                ("count", "3"),
                ("data", expected_data),
                ("isCdn", "1"),
                ("publish_time", "1"),
                ("show_authors", "1"),
                // md5(LiteSalt + 排序后无分隔符 k=v（不含 signature）+ LiteSalt)
                ("signature", "4dd998e1bc7ecb019138b3890540763a"),
            ])
        );

        // 可选参数全缺省：audio_id / album_audio_id 回退 "0"，filename 回退 ""
        let req = build_get_audio_images_request("H1, H2", None, None, None, 3);
        let expected_data = r#"[{"album_audio_id":"0","audio_id":"0","filename":"","hash":"H1"},{"album_audio_id":"0","audio_id":"0","filename":"","hash":"H2"}]"#;
        assert_eq!(
            req.params.get("data").map(String::as_str),
            Some(expected_data)
        );
        let mut without_signature = req.params.clone();
        without_signature.remove("signature");
        assert_eq!(
            req.params.get("signature"),
            Some(&calc_android_raw_signature(&without_signature))
        );
    }

    // ===== get_url_new =====

    #[test]
    fn build_get_url_new_request_matches_dotnet() {
        let mut session = logged_in_session();
        // session 自带的 dfid 与本次请求实际 dfid 不同，确认 body / override 用传入 dfid
        session.dfid = "session-dfid-ignored".into();
        let dfid = "DFID1234567890ABCDEFGHIJ";
        let req = build_get_url_new_request(
            &session,
            "ABCDEF",
            Some("999"),
            false,
            1_700_000_000_123,
            dfid,
        );
        assert_eq!(req.method, Method::POST);
        assert_eq!(req.path, "/v6/priv_url");
        assert_eq!(req.base_url.as_deref(), Some("http://tracker.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(!req.clear_default_params);
        assert!(!req.not_signature);
        assert!(req.params.is_empty());
        assert_eq!(
            req.session_overrides
                .as_ref()
                .and_then(|o| o.get("dfid"))
                .map(String::as_str),
            Some(dfid)
        );

        let body = req.body.as_ref().expect("url new 应带 JSON body");
        assert_eq!(body["area_code"].as_str(), Some("1"));
        assert_eq!(body["behavior"].as_str(), Some("play"));
        assert_eq!(
            body["qualities"],
            json!([
                "128",
                "320",
                "flac",
                "high",
                "multitrack",
                "viper_atmos",
                "viper_tape",
                "viper_clear",
                "super"
            ])
        );
        assert_eq!(
            body["resource"],
            json!({
                "album_audio_id": "999",
                "collect_list_id": "3",
                "collect_time": 1_700_000_000_123i64,
                "hash": "ABCDEF",
                "id": 0,
                "page_id": 1,
                "type": "audio",
            })
        );
        assert!(body["resource"]["collect_time"].is_i64());
        assert!(body["resource"]["id"].is_i64());
        assert!(body["resource"]["page_id"].is_i64());
        assert_eq!(body["token"].as_str(), Some("tok123"));

        let tracker = &body["tracker_param"];
        assert_eq!(tracker["all_m"].as_i64(), Some(1));
        assert_eq!(tracker["auth"].as_str(), Some(""));
        assert_eq!(tracker["is_free_part"].as_i64(), Some(0));
        // key = md5(hash + V5KeySalt + AppId + mid + userid)，mid = CalcNewMid(dfid)
        let mid = crypto::calc_new_mid(dfid);
        assert_eq!(mid, "9055852287778666239337244480643880684");
        assert_eq!(
            tracker["key"].as_str(),
            Some("a4cd35312c1c967ee7c353b1735280a3")
        );
        let expected_key = signer::calc_v5_key("ABCDEF", "10086", &mid);
        assert_eq!(tracker["key"].as_str(), Some(expected_key.as_str()));
        assert_eq!(tracker["module_id"].as_i64(), Some(0));
        assert_eq!(tracker["need_climax"].as_i64(), Some(1));
        assert_eq!(tracker["need_xcdn"].as_i64(), Some(1));
        assert_eq!(tracker["open_time"].as_str(), Some(""));
        assert_eq!(tracker["pid"].as_str(), Some("411"));
        assert_eq!(tracker["pidversion"].as_str(), Some("3001"));
        assert_eq!(tracker["priv_vip_type"].as_str(), Some("6"));
        assert_eq!(tracker["viptoken"].as_str(), Some("viptok"));
        assert_eq!(body["userid"].as_str(), Some("10086"));
        assert!(body["userid"].is_string());
        assert_eq!(body["vip"].as_str(), Some("1"));
    }

    #[test]
    fn build_get_url_new_request_defaults_for_anonymous_and_free_part() {
        // KgSession::default() 即匿名会话：dfid == "-"
        let anonymous = KgSession::default();
        let dfid = resolve_url_new_dfid(&anonymous);
        let req = build_get_url_new_request(&anonymous, "ABCDEF", None, true, 42, &dfid);
        assert_eq!(
            req.session_overrides.as_ref().and_then(|o| o.get("dfid")),
            Some(&dfid)
        );
        let body = req.body.as_ref().unwrap();
        assert_eq!(body["resource"]["album_audio_id"].as_str(), Some(""));
        assert_eq!(body["resource"]["collect_time"].as_i64(), Some(42));
        assert_eq!(body["token"].as_str(), Some(""));
        assert_eq!(body["userid"].as_str(), Some("0"));
        assert!(body["userid"].is_string());
        assert_eq!(body["vip"].as_str(), Some("0"));
        let tracker = &body["tracker_param"];
        assert_eq!(tracker["is_free_part"].as_i64(), Some(1));
        assert_eq!(tracker["viptoken"].as_str(), Some(""));
        let mid = crypto::calc_new_mid(&dfid);
        let expected_key = signer::calc_v5_key("ABCDEF", "0", &mid);
        assert_eq!(tracker["key"].as_str(), Some(expected_key.as_str()));

        // userid 空白同样回退 "0"
        let blank_user = KgSession {
            userid: "   ".into(),
            ..Default::default()
        };
        let req = build_get_url_new_request(&blank_user, "ABCDEF", None, false, 1, "d1");
        assert_eq!(req.body.as_ref().unwrap()["userid"].as_str(), Some("0"));
    }

    #[test]
    fn resolve_url_new_dfid_randomizes_blank_or_dash_and_keeps_real_value() {
        for blank in ["", "   ", "-"] {
            let session = KgSession {
                dfid: blank.into(),
                ..Default::default()
            };
            let dfid = resolve_url_new_dfid(&session);
            assert!(
                is_random_dfid(&dfid),
                "dfid={blank:?} 应生成 24 位随机 dfid，实际 {dfid}"
            );
        }
        let session = KgSession {
            dfid: "real-dfid-01".into(),
            ..Default::default()
        };
        assert_eq!(resolve_url_new_dfid(&session), "real-dfid-01");
    }

    // ===== get_video_url =====

    #[test]
    fn build_get_video_url_request_matches_dotnet() {
        let req = build_get_video_url_request("HASH_MV");
        assert_eq!(req.method, Method::GET);
        assert_eq!(req.path, "/v2/interface/index");
        assert_eq!(req.specific_router.as_deref(), Some("trackermv.kugou.com"));
        assert!(req.base_url.is_none());
        assert_eq!(req.signature_type, SignatureType::V5);
        assert!(!req.clear_default_params);
        assert!(!req.not_signature);
        assert!(req.custom_headers.is_none());
        assert_eq!(
            req.params,
            map(&[
                ("backupdomain", "1"),
                ("cmd", "123"),
                ("ext", "mp4"),
                ("ismp3", "0"),
                ("hash", "HASH_MV"),
                ("pid", "1"),
                ("type", "1"),
            ])
        );
    }
}
