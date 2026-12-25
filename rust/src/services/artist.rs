use serde_json::{json, Value};

use crate::error::{AppError, AppResult};
use crate::kugou::{
    config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};

pub async fn artist_lists(
    client: &reqwest::Client,
    session: &KgSession,
    musician: i64,
    sextype: i64,
    r#type: i64,
    hotsize: i64,
) -> AppResult<Value> {
    let req = build_artist_lists_request(musician, sextype, r#type, hotsize);
    transport::send(client, session, &req).await
}

/// 歌手列表（`/singer/list`）。
///
/// 对齐 .NET `ArtistController.GetSingerList`：底层复用
/// `RawArtistApi.GetListsAsync(0, sextype, type, hotsize)`，因此同样带
/// `musician=0` 与 `showtype=2`。
pub async fn singer_list(
    client: &reqwest::Client,
    session: &KgSession,
    sextype: i64,
    r#type: i64,
    hotsize: i64,
) -> AppResult<Value> {
    let req = build_singer_list_request(sextype, r#type, hotsize);
    transport::send(client, session, &req).await
}

pub async fn artist_videos(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
    page: i64,
    pagesize: i64,
    tag: &str,
) -> AppResult<Value> {
    let req = build_artist_videos_request(id, page, pagesize, tag);
    transport::send(client, session, &req).await
}

/// 歌手详情（对齐 `RawArtistApi.GetDetailAsync` 与 `RawSearchApi.GetSingerDetailAsync`，两者一致）。
pub async fn artist_detail(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
) -> AppResult<Value> {
    let req = build_artist_detail_request(id);
    transport::send(client, session, &req).await
}

pub async fn artist_audios(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
    page: i64,
    pagesize: i64,
    sort: &str,
) -> AppResult<Value> {
    let client_time = chrono::Utc::now().timestamp();
    let req = build_artist_audios_request(&session.dfid, id, page, pagesize, sort, client_time);
    transport::send(client, session, &req).await
}

pub async fn artist_albums(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
    page: i64,
    pagesize: i64,
    sort: &str,
) -> AppResult<Value> {
    let req = build_artist_albums_request(id, page, pagesize, sort);
    transport::send(client, session, &req).await
}

pub async fn artist_honour(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let req = build_artist_honour_request(id, page, pagesize);
    transport::send(client, session, &req).await
}

/// 歌手写真（对齐 .NET `RawArtistApi.GetExtendImagesAsync`）。
///
/// GET `https://openapicdnretry.kugou.com/kmr/v1/author/extend`：
/// - 不签名（`SignatureType::None`）；
/// - 不注入默认参数（`clear_default_params`）；
/// - .NET 未设置 `ClearDefaultHeaders`，默认 header 仍会注入，
///   因此 Rust 侧不调用 `clear_default_headers`。
pub async fn artist_extend_images(
    client: &reqwest::Client,
    session: &KgSession,
    author_id: &str,
) -> AppResult<Value> {
    let req = build_artist_extend_images_request(author_id);
    transport::send(client, session, &req).await
}

/// 关注歌手（对齐 .NET RawArtistApi.FollowAsync）。
pub async fn follow_singer(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
) -> AppResult<Value> {
    let singer_id = parse_singer_id(id)?;
    let client_time = chrono::Utc::now().timestamp();
    let encrypt_data = follow_encrypt_data(singer_id, &session.token);
    let enc = crypto::aes_encrypt(&encrypt_data, None, None);
    let req = build_follow_request(session, id, client_time, &enc)?;
    transport::send(client, session, &req).await
}

/// 取消关注歌手（对齐 .NET RawArtistApi.UnfollowAsync）。
pub async fn unfollow_singer(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
) -> AppResult<Value> {
    let id = id.trim();
    if id.is_empty() {
        return Err(AppError::Validation("歌手 ID 无效".into()));
    }
    let client_time = chrono::Utc::now().timestamp();
    let encrypt_data = unfollow_encrypt_data(id, &session.token);
    let enc = crypto::aes_encrypt(&encrypt_data, None, None);
    let req = build_unfollow_request(session, id, client_time, &enc)?;
    transport::send(client, session, &req).await
}

/// 关注歌手的新歌/新专辑列表（对齐 .NET RawArtistApi.GetFollowNewSongsAsync）。
pub async fn artist_follow_newsongs(
    client: &reqwest::Client,
    session: &KgSession,
    last_album_id: i64,
    page_size: i64,
    opt_sort: i64,
) -> AppResult<Value> {
    let req = build_follow_newsongs_request(last_album_id, page_size, opt_sort);
    transport::send(client, session, &req).await
}

fn build_artist_lists_request(musician: i64, sextype: i64, r#type: i64, hotsize: i64) -> KgRequest {
    KgRequest::get("/ocean/v6/singer/list")
        .param("musician", musician.to_string())
        .param("sextype", sextype.to_string())
        .param("showtype", "2")
        .param("type", r#type.to_string())
        .param("hotsize", hotsize.to_string())
        .signature_type(SignatureType::Default)
}

fn build_singer_list_request(sextype: i64, r#type: i64, hotsize: i64) -> KgRequest {
    build_artist_lists_request(0, sextype, r#type, hotsize)
}

fn artist_video_tag_idx(tag: &str) -> &'static str {
    match tag {
        "official" => "18",
        "live" => "20",
        "fan" => "23",
        "artist" => "42419",
        _ => "",
    }
}

fn build_artist_videos_request(id: &str, page: i64, pagesize: i64, tag: &str) -> KgRequest {
    KgRequest::get("/kmr/v1/author/videos")
        .base_url("https://openapicdn.kugou.com")
        .param("author_id", id)
        .param("is_fanmade", "")
        .param("tag_idx", artist_video_tag_idx(tag))
        .param("pagesize", pagesize.to_string())
        .param("page", page.to_string())
        .signature_type(SignatureType::Default)
}

fn build_artist_detail_request(id: &str) -> KgRequest {
    let body = json!({ "author_id": id });
    KgRequest::get("/kmr/v3/author")
        .method(reqwest::Method::POST)
        .router("openapi.kugou.com")
        .json_body(body)
        .custom_header("kg-tid", "36")
        .signature_type(SignatureType::Default)
}

/// 构造歌手歌曲请求。
///
/// `client_time` 必须是**秒**：`clienttime` 与 `key = CalcLoginKey(client_time)` 共用同一时间戳；
/// 误用毫秒会让 `key` 与 `clienttime` 不一致（.NET `RawArtistApi.GetAudiosAsync` 与
/// `RawSearchApi.GetSingerSongsAsync` 均为秒级 `clienttime`）。
fn build_artist_audios_request(
    dfid: &str,
    id: &str,
    page: i64,
    pagesize: i64,
    sort: &str,
    client_time: i64,
) -> KgRequest {
    let body = json!({
        "appid": config::APP_ID,
        "clientver": config::CLIENT_VER,
        "mid": crypto::calc_new_mid(dfid),
        "clienttime": client_time,
        "key": signer::calc_login_key(client_time),
        "author_id": id,
        "pagesize": pagesize,
        "page": page,
        "sort": if sort == "hot" { 1 } else { 2 },
        "area_code": "all"
    });
    KgRequest::get("/kmr/v1/audio_group/author")
        .method(reqwest::Method::POST)
        .base_url("https://openapi.kugou.com")
        .router("openapi.kugou.com")
        .json_body(body)
        .custom_header("kg-tid", "220")
        .signature_type(SignatureType::Default)
}

fn build_artist_albums_request(id: &str, page: i64, pagesize: i64, sort: &str) -> KgRequest {
    let body = json!({
        "author_id": id,
        "pagesize": pagesize,
        "page": page,
        "sort": if sort == "hot" { 3 } else { 1 },
        "category": 1,
        "area_code": "all"
    });
    KgRequest::get("/kmr/v1/author/albums")
        .method(reqwest::Method::POST)
        .router("openapi.kugou.com")
        .json_body(body)
        .custom_header("kg-tid", "36")
        .signature_type(SignatureType::Default)
}

fn build_artist_honour_request(id: &str, page: i64, pagesize: i64) -> KgRequest {
    KgRequest::get("/v1/query_singer_honour_detail")
        .method(reqwest::Method::POST)
        .base_url("http://h5activity.kugou.com")
        .param("singer_id", id)
        .param("pagesize", pagesize.to_string())
        .param("page", page.to_string())
        .signature_type(SignatureType::Default)
}

fn build_artist_extend_images_request(author_id: &str) -> KgRequest {
    KgRequest::get("/kmr/v1/author/extend")
        .base_url("https://openapicdnretry.kugou.com")
        .param("fields_pack", "allimages")
        .param("authorimg_type", "2,3")
        .param("entity_id", author_id)
        .clear_default_params()
        .signature_type(SignatureType::None)
}

fn parse_singer_id(id: &str) -> AppResult<i64> {
    id.trim()
        .parse::<i64>()
        .map_err(|_| AppError::Validation("歌手 ID 无效".into()))
}

/// FollowAsync 的 AES 明文：严格保持 `singerid`（数字）在前、`token`（转义字符串）在后。
fn follow_encrypt_data(singer_id: i64, token: &str) -> String {
    let token_json = serde_json::to_string(token).expect("token JSON 转义不会失败");
    format!(r#"{{"singerid":{singer_id},"token":{token_json}}}"#)
}

/// UnfollowAsync 的 AES 明文：`singerid` 为 JSON 字符串。
fn unfollow_encrypt_data(id: &str, token: &str) -> String {
    let id_json = serde_json::to_string(id).expect("singerid JSON 转义不会失败");
    let token_json = serde_json::to_string(token).expect("token JSON 转义不会失败");
    format!(r#"{{"singerid":{id_json},"token":{token_json}}}"#)
}

/// p 载荷：严格保持 `clienttime` 在前、`key` 在后的紧凑 JSON。
fn build_p_payload(client_time: i64, temp_key: &str) -> String {
    let key_json = serde_json::to_string(temp_key).expect("key JSON 转义不会失败");
    format!(r#"{{"clienttime":{client_time},"key":{key_json}}}"#)
}

fn build_follow_request(
    session: &KgSession,
    id: &str,
    client_time: i64,
    enc: &crypto::AesEncryptResult,
) -> AppResult<KgRequest> {
    let singer_id = parse_singer_id(id)?;
    let p = crypto::rsa_encrypt_pkcs1(&build_p_payload(client_time, &enc.temp_key), true);
    let body = json!({
        "plat": 0,
        "userid": session.userid.trim().parse::<i64>().unwrap_or(0),
        "singerid": singer_id,
        "source": 7,
        "p": p,
        "params": enc.cipher_text,
    });
    Ok(KgRequest::get("/followservice/v3/follow_singer")
        .method(reqwest::Method::POST)
        .param("clienttime", client_time.to_string())
        .json_body(body)
        .signature_type(SignatureType::Default))
}

fn build_unfollow_request(
    session: &KgSession,
    id: &str,
    client_time: i64,
    enc: &crypto::AesEncryptResult,
) -> AppResult<KgRequest> {
    let id = id.trim();
    if id.is_empty() {
        return Err(AppError::Validation("歌手 ID 无效".into()));
    }
    let p = crypto::rsa_encrypt_pkcs1(&build_p_payload(client_time, &enc.temp_key), true);
    let body = json!({
        "plat": 0,
        "userid": session.userid,
        "singerid": id,
        "source": 7,
        "p": p,
        "params": enc.cipher_text,
    });
    Ok(KgRequest::get("/followservice/v3/unfollow_singer")
        .method(reqwest::Method::POST)
        .json_body(body)
        .signature_type(SignatureType::Default))
}

fn build_follow_newsongs_request(last_album_id: i64, page_size: i64, opt_sort: i64) -> KgRequest {
    let sort = if opt_sort == 2 { 2 } else { 1 };
    KgRequest::get("/feed/v1/follow/newsong_album_list")
        .method(reqwest::Method::POST)
        .param("last_album_id", last_album_id.to_string())
        .param("page_size", page_size.to_string())
        .param("opt_sort", sort.to_string())
        .json_body(json!({ "last_album_id": last_album_id }))
        .signature_type(SignatureType::Default)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_session() -> KgSession {
        KgSession {
            userid: "9876543210".into(),
            token: "tok\"en\\x".into(),
            ..Default::default()
        }
    }

    fn fixed_aes() -> crypto::AesEncryptResult {
        crypto::AesEncryptResult {
            cipher_text: "00112233445566778899aabbccddeeff".into(),
            temp_key: "abcdef0123456789".into(),
        }
    }

    fn assert_lower_hex_256(s: &str) {
        assert_eq!(s.len(), 256, "128 字节 RSA 密文应为 256 位 hex");
        assert!(
            s.chars().all(|c| matches!(c, '0'..='9' | 'a'..='f')),
            "p 应为小写 hex，实际: {s}"
        );
    }

    #[test]
    fn artist_lists_request_matches_dotnet() {
        let req = build_artist_lists_request(1, 2, 3, 30);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/ocean/v6/singer/list");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_eq!(req.params.len(), 5);
        assert_eq!(req.params.get("musician").map(String::as_str), Some("1"));
        assert_eq!(req.params.get("sextype").map(String::as_str), Some("2"));
        assert_eq!(req.params.get("showtype").map(String::as_str), Some("2"));
        assert_eq!(req.params.get("type").map(String::as_str), Some("3"));
        assert_eq!(req.params.get("hotsize").map(String::as_str), Some("30"));
    }

    #[test]
    fn singer_list_request_reuses_lists_with_zero_musician_and_showtype() {
        // /singer/list → GetListsAsync(0, sextype, type, hotsize)
        let req = build_singer_list_request(1, 4, 200);
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/ocean/v6/singer/list");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert_eq!(req.params.len(), 5);
        assert_eq!(req.params.get("musician").map(String::as_str), Some("0"));
        assert_eq!(req.params.get("sextype").map(String::as_str), Some("1"));
        assert_eq!(req.params.get("showtype").map(String::as_str), Some("2"));
        assert_eq!(req.params.get("type").map(String::as_str), Some("4"));
        assert_eq!(req.params.get("hotsize").map(String::as_str), Some("200"));
    }

    #[test]
    fn artist_videos_request_matches_dotnet_and_maps_tags() {
        for (tag, expected_idx) in [
            ("official", "18"),
            ("live", "20"),
            ("fan", "23"),
            ("artist", "42419"),
            ("all", ""),
            ("unknown", ""),
            ("", ""),
        ] {
            let req = build_artist_videos_request("123", 2, 30, tag);
            assert_eq!(req.method, reqwest::Method::GET);
            assert_eq!(req.path, "/kmr/v1/author/videos");
            assert_eq!(
                req.base_url.as_deref(),
                Some("https://openapicdn.kugou.com")
            );
            assert!(req.specific_router.is_none());
            assert_eq!(req.signature_type, SignatureType::Default);
            assert!(req.body.is_none());
            assert_eq!(req.params.len(), 5);
            assert_eq!(req.params.get("author_id").map(String::as_str), Some("123"));
            assert_eq!(req.params.get("is_fanmade").map(String::as_str), Some(""));
            assert_eq!(
                req.params.get("tag_idx").map(String::as_str),
                Some(expected_idx),
                "tag={tag}"
            );
            assert_eq!(req.params.get("pagesize").map(String::as_str), Some("30"));
            assert_eq!(req.params.get("page").map(String::as_str), Some("2"));
        }
    }

    #[test]
    fn artist_detail_request_matches_dotnet() {
        let req = build_artist_detail_request("456");
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/kmr/v3/author");
        assert!(req.base_url.is_none());
        assert_eq!(req.specific_router.as_deref(), Some("openapi.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(
            req.custom_headers
                .as_ref()
                .and_then(|h| h.get("kg-tid"))
                .map(String::as_str),
            Some("36")
        );
        assert!(req.params.is_empty());
        assert_eq!(req.body.as_ref(), Some(&json!({ "author_id": "456" })));
    }

    #[test]
    fn artist_audios_request_uses_seconds_clienttime_for_body_and_key() {
        let req = build_artist_audios_request("-", "789", 2, 30, "hot", 1_700_000_000);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/kmr/v1/audio_group/author");
        assert_eq!(req.base_url.as_deref(), Some("https://openapi.kugou.com"));
        assert_eq!(req.specific_router.as_deref(), Some("openapi.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(
            req.custom_headers
                .as_ref()
                .and_then(|h| h.get("kg-tid"))
                .map(String::as_str),
            Some("220")
        );
        assert!(req.params.is_empty());
        assert!(!req.clear_default_params);

        let body = req.body.as_ref().expect("artist_audios 请求应带 JSON body");
        assert_eq!(body["appid"].as_str(), Some("3116"));
        assert_eq!(body["clientver"].as_str(), Some("11440"));
        assert_eq!(
            body["mid"].as_str(),
            Some("68358509610070717889884130747296293671"),
            "mid 应为 CalcNewMid(dfid=-)"
        );
        assert_eq!(
            body["mid"].as_str(),
            Some(crypto::calc_new_mid("-").as_str())
        );
        assert_eq!(body["clienttime"].as_i64(), Some(1_700_000_000));
        assert_eq!(
            body["key"].as_str(),
            Some("bad0ee207bf429bd91402b77fc8f7a5b"),
            "key 必须用秒级 clienttime 计算：md5(3116+盐+11440+1700000000)"
        );
        assert_ne!(
            body["key"].as_str(),
            Some("d0ea4884a9807886a7c7e582cda713fa"),
            "不能误用毫秒时间戳计算 key"
        );
        assert_eq!(
            body["key"].as_str(),
            Some(signer::calc_login_key(1_700_000_000).as_str())
        );
        assert_eq!(body["author_id"].as_str(), Some("789"));
        assert_eq!(body["pagesize"].as_i64(), Some(30));
        assert_eq!(body["page"].as_i64(), Some(2));
        assert_eq!(body["sort"].as_i64(), Some(1), "sort=hot 映射为 1");
        assert_eq!(body["area_code"].as_str(), Some("all"));
    }

    #[test]
    fn artist_audios_request_maps_sort_and_mid_from_dfid() {
        for (sort, expected) in [("hot", 1), ("new", 2), ("HOT", 2), ("", 2), ("other", 2)] {
            let req = build_artist_audios_request("some-dfid", "1", 1, 30, sort, 1_700_000_000);
            let body = req.body.as_ref().unwrap();
            assert_eq!(body["sort"].as_i64(), Some(expected), "sort={sort}");
            assert_eq!(
                body["mid"].as_str(),
                Some(crypto::calc_new_mid("some-dfid").as_str())
            );
        }
    }

    #[test]
    fn artist_albums_request_matches_dotnet_and_maps_sort() {
        let req = build_artist_albums_request("789", 2, 30, "new");
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/kmr/v1/author/albums");
        assert!(req.base_url.is_none());
        assert_eq!(req.specific_router.as_deref(), Some("openapi.kugou.com"));
        assert_eq!(req.signature_type, SignatureType::Default);
        assert_eq!(
            req.custom_headers
                .as_ref()
                .and_then(|h| h.get("kg-tid"))
                .map(String::as_str),
            Some("36")
        );
        assert_eq!(
            req.body.as_ref(),
            Some(&json!({
                "author_id": "789",
                "pagesize": 30,
                "page": 2,
                "sort": 1,
                "category": 1,
                "area_code": "all"
            }))
        );

        for (sort, expected) in [("hot", 3), ("new", 1), ("HOT", 1), ("", 1), ("x", 1)] {
            let body = build_artist_albums_request("789", 1, 30, sort)
                .body
                .expect("body");
            assert_eq!(body["sort"].as_i64(), Some(expected), "sort={sort}");
        }
    }

    #[test]
    fn artist_honour_request_matches_dotnet() {
        let req = build_artist_honour_request("321", 2, 30);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/v1/query_singer_honour_detail");
        assert_eq!(req.base_url.as_deref(), Some("http://h5activity.kugou.com"));
        assert!(req.specific_router.is_none());
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_eq!(req.params.len(), 3);
        assert_eq!(req.params.get("singer_id").map(String::as_str), Some("321"));
        assert_eq!(req.params.get("pagesize").map(String::as_str), Some("30"));
        assert_eq!(req.params.get("page").map(String::as_str), Some("2"));
    }

    #[test]
    fn artist_extend_images_request_matches_dotnet() {
        let req = build_artist_extend_images_request("456");
        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/kmr/v1/author/extend");
        assert_eq!(
            req.base_url.as_deref(),
            Some("https://openapicdnretry.kugou.com")
        );
        assert!(req.specific_router.is_none());
        assert!(
            req.clear_default_params,
            "必须 clear_default_params：不注入 appid/dfid/mid/... 默认参数"
        );
        assert!(
            !req.clear_default_headers,
            "不得 clear_default_headers：.NET 未设置 ClearDefaultHeaders，默认 header 仍注入"
        );
        assert_eq!(req.signature_type, SignatureType::None);
        assert!(!req.not_signature);
        assert!(req.body.is_none());
        assert!(req.custom_headers.is_none());
        assert_eq!(req.params.len(), 3);
        assert_eq!(
            req.params.get("fields_pack").map(String::as_str),
            Some("allimages")
        );
        assert_eq!(
            req.params.get("authorimg_type").map(String::as_str),
            Some("2,3")
        );
        assert_eq!(req.params.get("entity_id").map(String::as_str), Some("456"));
    }

    #[test]
    fn follow_encrypt_data_keeps_order_and_escapes_token() {
        let data = follow_encrypt_data(123456, "a\"b\\c");
        assert_eq!(data, r#"{"singerid":123456,"token":"a\"b\\c"}"#);
        let v: Value = serde_json::from_str(&data).unwrap();
        assert!(v["singerid"].is_i64());
        assert_eq!(v["singerid"].as_i64(), Some(123456));
        assert_eq!(v["token"].as_str(), Some("a\"b\\c"));
    }

    #[test]
    fn unfollow_encrypt_data_uses_string_singerid_and_order() {
        let data = unfollow_encrypt_data("123456", "a\"b");
        assert_eq!(data, r#"{"singerid":"123456","token":"a\"b"}"#);
        let v: Value = serde_json::from_str(&data).unwrap();
        assert!(v["singerid"].is_string());
        assert_eq!(v["singerid"].as_str(), Some("123456"));
    }

    #[test]
    fn p_payload_keeps_strict_key_order() {
        let payload = build_p_payload(1700000000, "abcdef0123456789");
        assert_eq!(
            payload,
            r#"{"clienttime":1700000000,"key":"abcdef0123456789"}"#
        );
    }

    #[test]
    fn build_follow_request_matches_dotnet_protocol() {
        let session = test_session();
        let enc = fixed_aes();
        let req = build_follow_request(&session, " 123456 ", 1700000000, &enc).unwrap();
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/followservice/v3/follow_singer");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert_eq!(req.params.len(), 1);
        assert_eq!(
            req.params.get("clienttime").map(String::as_str),
            Some("1700000000")
        );

        let body = req.body.as_ref().expect("follow 请求应带 JSON body");
        assert!(body["plat"].is_number());
        assert_eq!(body["plat"].as_i64(), Some(0));
        assert!(body["userid"].is_number());
        assert_eq!(body["userid"].as_i64(), Some(9_876_543_210));
        assert!(body["singerid"].is_number());
        assert_eq!(body["singerid"].as_i64(), Some(123456));
        assert!(body["source"].is_number());
        assert_eq!(body["source"].as_i64(), Some(7));
        assert_eq!(body["params"].as_str(), Some(enc.cipher_text.as_str()));
        let p = body["p"].as_str().expect("p 应为字符串");
        assert_lower_hex_256(p);
    }

    #[test]
    fn build_follow_request_falls_back_userid_to_zero_and_validates_id() {
        let mut session = test_session();
        session.userid = "not-a-number".into();
        let enc = fixed_aes();
        let req = build_follow_request(&session, "123", 1, &enc).unwrap();
        assert_eq!(req.body.as_ref().unwrap()["userid"].as_i64(), Some(0));

        let err = build_follow_request(&session, "  ", 1, &enc).unwrap_err();
        assert!(
            matches!(err, AppError::Validation(ref m) if m == "歌手 ID 无效"),
            "实际: {err:?}"
        );
        let err = build_follow_request(&session, "12abc", 1, &enc).unwrap_err();
        assert!(
            matches!(err, AppError::Validation(ref m) if m == "歌手 ID 无效"),
            "实际: {err:?}"
        );
    }

    #[test]
    fn build_unfollow_request_matches_dotnet_protocol() {
        let session = test_session();
        let enc = fixed_aes();
        let req = build_unfollow_request(&session, " 123456 ", 1700000000, &enc).unwrap();
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/followservice/v3/unfollow_singer");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert!(req.params.is_empty(), "unfollow 不应额外加显式 query");

        let body = req.body.as_ref().expect("unfollow 请求应带 JSON body");
        assert_eq!(body["plat"].as_i64(), Some(0));
        assert!(body["userid"].is_string(), "unfollow userid 保持原始字符串");
        assert_eq!(body["userid"].as_str(), Some(session.userid.as_str()));
        assert!(body["singerid"].is_string(), "unfollow singerid 为字符串");
        assert_eq!(body["singerid"].as_str(), Some("123456"));
        assert_eq!(body["source"].as_i64(), Some(7));
        assert_eq!(body["params"].as_str(), Some(enc.cipher_text.as_str()));
        assert_lower_hex_256(body["p"].as_str().expect("p 应为字符串"));

        let err = build_unfollow_request(&session, "   ", 1, &enc).unwrap_err();
        assert!(matches!(err, AppError::Validation(ref m) if m == "歌手 ID 无效"));
    }

    #[test]
    fn build_follow_newsongs_request_maps_sort_and_fields() {
        let req = build_follow_newsongs_request(42, 30, 2);
        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/feed/v1/follow/newsong_album_list");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(req.base_url.is_none());
        assert_eq!(
            req.params.get("last_album_id").map(String::as_str),
            Some("42")
        );
        assert_eq!(req.params.get("page_size").map(String::as_str), Some("30"));
        assert_eq!(req.params.get("opt_sort").map(String::as_str), Some("2"));
        let body = req.body.as_ref().expect("body");
        assert!(body["last_album_id"].is_number());
        assert_eq!(body["last_album_id"].as_i64(), Some(42));

        for (opt_sort, expected) in [(1, "1"), (2, "2"), (3, "1"), (0, "1")] {
            let req = build_follow_newsongs_request(0, 30, opt_sort);
            assert_eq!(
                req.params.get("opt_sort").map(String::as_str),
                Some(expected),
                "opt_sort={opt_sort} 应映射为 {expected}"
            );
        }
    }
}
