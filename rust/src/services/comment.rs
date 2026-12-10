use std::collections::BTreeMap;

use serde_json::{json, Value};

use crate::error::{AppError, AppResult};
use crate::kugou::{
    config,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};

const CODE_SONG: &str = config::COMMENT_SONG_CODE;
#[allow(dead_code)]
const CODE_PLAYLIST: &str = config::COMMENT_PLAYLIST_CODE;
#[allow(dead_code)]
const CODE_ALBUM: &str = config::COMMENT_ALBUM_CODE;

fn official(mut params: BTreeMap<String, String>) -> BTreeMap<String, String> {
    params.insert("appid".into(), config::OFFICIAL_APP_ID.into());
    params.insert("clientver".into(), config::OFFICIAL_CLIENT_VER.into());
    params
}

macro_rules! params {
    ($($k:expr => $v:expr),* $(,)?) => {{
        let mut m: BTreeMap<String, String> = BTreeMap::new();
        $( m.insert(($k).into(), ($v).into()); )*
        m
    }};
}

pub async fn music_comments(
    client: &reqwest::Client,
    session: &KgSession,
    mixsongid: &str,
    page: i64,
    pagesize: i64,
    show_classify: i64,
    show_hotword_list: i64,
) -> AppResult<Value> {
    let params = official(params! {
        "mixsongid" => mixsongid,
        "need_show_image" => "1",
        "p" => page.to_string(),
        "pagesize" => pagesize.to_string(),
        "show_classify" => show_classify.to_string(),
        "show_hotword_list" => show_hotword_list.to_string(),
        "extdata" => "0",
        "code" => CODE_SONG,
    });
    send_comment_list(client, session, "/mcomment/v1/cmtlist", params).await
}

/// 发送歌曲评论（issue #47）。
///
/// 走 `commentsv3/add`：key 不是常规 signature，而是
/// `md5(appid + salt + clientver + clienttime + mid + body)`
/// （KuGouMusicApi 的 `signParamsKey`），其余表单参数与评论列表同一套。
///
/// 身份必须用**概念版**（appid 3116 / clientver 11440 + LITE salt）：
/// 本 App 的登录 token 由概念版签发，用官方身份（1005/20489）调用时上游
/// 会在内容校验之后回 err_code=10000「请登录后发送」。
/// 返回上游原始信封，status/error_code 由 Dart 侧判定。
pub async fn music_comment_send(
    client: &reqwest::Client,
    session: &KgSession,
    content: &str,
    special_id: &str,
    name: &str,
    mixsongid: &str,
) -> AppResult<Value> {
    if !session.is_logged_in() {
        return Err(AppError::Unauthorized("登录后才能发表评论".into()));
    }
    let content = content.trim();
    if content.is_empty() {
        return Err(AppError::Validation("评论内容不能为空".into()));
    }
    if content.chars().count() > 200 {
        return Err(AppError::Validation("评论最多 200 字".into()));
    }

    let (special_id, name) =
        resolve_comment_target(client, session, special_id, name, mixsongid).await?;

    let client_time = chrono::Utc::now().timestamp();
    let body = json!({
        "data": {
            "content": content,
            "album_audio_id": mixsongid,
            "images": Vec::<String>::new(),
        }
    })
    .to_string();
    // 与 transport 注入的 mid 同源：都按 dfid 现算（header 与参数一致）。
    let mid = KgSession::derive_device_identity(&session.dfid).0;
    // 用「概念版」身份（appid 3116 / clientver 11440 + LITE 盐）签名：
    // 本 App 的登录 token 就是概念版签发的，用官方身份（1005/20489）会被
    // 评论服务判成「请登录后发送」（err 10000）。
    let key = signer::calc_lite_data_key(&format!("{client_time}{mid}{body}"));

    let params = params! {
        "r" => "commentsv3/add",
        "code" => CODE_SONG,
        "childrenid" => special_id,
        "childrenname" => name,
        "kugouid" => session.userid.as_str(),
        "ver" => "6",
        "clienttoken" => session.token.as_str(),
        "appid" => config::APP_ID,
        "clientver" => config::CLIENT_VER,
        "clienttime" => client_time.to_string(),
        "key" => key,
    };

    // 不签名（评论端点用 key 而非 signature），默认参数仍由 transport 注入。
    let mut req = KgRequest::get("/index.php")
        .method(reqwest::Method::POST)
        .router("m.comment.service.kugou.com")
        .not_signature()
        .raw_body(body);
    for (k, v) in params {
        req = req.param(k, v);
    }
    transport::send(client, session, &req).await
}

/// 评论资源定位：`childrenid` 缺失时按 mixsongid 拉 1 条评论反查
/// （与 KuGouMusicApi `comment_music_send` 的兜底一致）。
async fn resolve_comment_target(
    client: &reqwest::Client,
    session: &KgSession,
    special_id: &str,
    name: &str,
    mixsongid: &str,
) -> AppResult<(String, String)> {
    let name = name.trim();
    if !special_id.trim().is_empty() {
        return Ok((special_id.trim().to_string(), name.to_string()));
    }
    if mixsongid.trim().is_empty() {
        return Err(AppError::Validation("缺少评论资源 id".into()));
    }
    let resp = music_comments(client, session, mixsongid.trim(), 1, 1, 0, 0).await?;
    let first_item = || {
        resp.get("list")
            .and_then(Value::as_array)
            .and_then(|items| items.first())
    };
    let id = scalar_string(resp.get("childrenid"))
        .or_else(|| first_item().and_then(|item| scalar_string(item.get("special_child_id"))))
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| AppError::Upstream("无法解析评论资源 id".into()))?;
    let resolved_name = if name.is_empty() {
        first_item()
            .and_then(|item| {
                scalar_string(item.get("special_child_name"))
                    .or_else(|| scalar_string(item.get("song_show_text")))
            })
            .unwrap_or_default()
    } else {
        name.to_string()
    };
    Ok((id, resolved_name))
}

/// `childrenid` 有时是字符串、有时是数字，统一转字符串。
fn scalar_string(value: Option<&Value>) -> Option<String> {
    match value? {
        Value::String(s) => Some(s.clone()),
        Value::Number(n) => Some(n.to_string()),
        _ => None,
    }
}

#[allow(dead_code)]
pub async fn playlist_comments(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
    page: i64,
    pagesize: i64,
    show_classify: i64,
    show_hotword_list: i64,
) -> AppResult<Value> {
    let params = official(params! {
        "childrenid" => id,
        "need_show_image" => "1",
        "p" => page.to_string(),
        "pagesize" => pagesize.to_string(),
        "show_classify" => show_classify.to_string(),
        "show_hotword_list" => show_hotword_list.to_string(),
        "code" => CODE_PLAYLIST,
        "content_type" => "0",
        "tag" => "5",
    });
    send_comment_list(client, session, "/m.comment.service/v1/cmtlist", params).await
}

#[allow(dead_code)]
pub async fn album_comments(
    client: &reqwest::Client,
    session: &KgSession,
    id: &str,
    page: i64,
    pagesize: i64,
    show_classify: i64,
    show_hotword_list: i64,
) -> AppResult<Value> {
    let params = official(params! {
        "childrenid" => id,
        "need_show_image" => "1",
        "p" => page.to_string(),
        "pagesize" => pagesize.to_string(),
        "show_classify" => show_classify.to_string(),
        "show_hotword_list" => show_hotword_list.to_string(),
        "code" => CODE_ALBUM,
    });
    send_comment_list(client, session, "/m.comment.service/v1/cmtlist", params).await
}

#[allow(dead_code)]
pub async fn comment_count(
    client: &reqwest::Client,
    session: &KgSession,
    hash: Option<&str>,
    special_id: Option<&str>,
) -> AppResult<Value> {
    let mut params = params! {
        "appid" => config::OFFICIAL_APP_ID,
        "clientver" => config::OFFICIAL_CLIENT_VER,
        "r" => "comments/getcommentsnum",
        "code" => CODE_SONG,
    };
    if let Some(h) = hash.filter(|s| !s.trim().is_empty()) {
        params.insert("hash".into(), h.into());
    } else if let Some(s) = special_id.filter(|s| !s.trim().is_empty()) {
        params.insert("childrenid".into(), s.into());
    }
    let req = KgRequest::get("/index.php")
        .router("sum.comment.service.kugou.com")
        .signature_type(SignatureType::Web);
    let mut req = req;
    for (k, v) in params {
        req = req.param(k, v);
    }
    transport::send(client, session, &req).await
}

#[allow(dead_code)]
pub struct FloorCommentsParams<'a> {
    pub special_id: Option<&'a str>,
    pub tid: &'a str,
    pub mixsongid: Option<&'a str>,
    pub resource_type: &'a str,
    pub page: i64,
    pub pagesize: i64,
    pub show_classify: i64,
    pub show_hotword_list: i64,
    pub code: Option<&'a str>,
}

#[allow(dead_code)]
pub async fn floor_comments(
    client: &reqwest::Client,
    session: &KgSession,
    p: &FloorCommentsParams<'_>,
) -> AppResult<Value> {
    let normalized = p.resource_type.to_lowercase();
    let resolved_code =
        p.code
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(match normalized.as_str() {
                "playlist" => CODE_PLAYLIST,
                "album" => CODE_ALBUM,
                _ => CODE_SONG,
            });
    let use_service = normalized == "playlist"
        || normalized == "album"
        || resolved_code == CODE_PLAYLIST
        || resolved_code == CODE_ALBUM;
    let path = if use_service {
        "/m.comment.service/v1/hot_replylist"
    } else {
        "/mcomment/v1/hot_replylist"
    };

    let mut params = official(params! {
        "childrenid" => p.special_id.unwrap_or(""),
        "need_show_image" => "1",
        "p" => p.page.to_string(),
        "pagesize" => p.pagesize.to_string(),
        "show_classify" => p.show_classify.to_string(),
        "show_hotword_list" => p.show_hotword_list.to_string(),
        "code" => resolved_code,
        "tid" => p.tid,
    });
    if let Some(m) = p.mixsongid.filter(|s| !s.trim().is_empty()) {
        params.insert("mixsongid".into(), m.into());
    }

    let mut req = KgRequest::get(path)
        .method(reqwest::Method::POST)
        .signature_type(SignatureType::OfficialAndroid);
    for (k, v) in params {
        req = req.param(k, v);
    }
    transport::send(client, session, &req).await
}

#[allow(dead_code)]
pub async fn music_comment_classify(
    client: &reqwest::Client,
    session: &KgSession,
    mixsongid: &str,
    type_id: &str,
    page: i64,
    pagesize: i64,
    sort: i64,
) -> AppResult<Value> {
    let params = official(params! {
        "mixsongid" => mixsongid,
        "need_show_image" => "1",
        "page" => page.to_string(),
        "pagesize" => pagesize.to_string(),
        "type_id" => type_id,
        "extdata" => "0",
        "code" => CODE_SONG,
        "sort_method" => if sort == 2 { "2" } else { "1" },
    });
    send_comment_list(client, session, "/mcomment/v1/cmt_classify_list", params).await
}

#[allow(dead_code)]
pub async fn music_comment_hotword(
    client: &reqwest::Client,
    session: &KgSession,
    mixsongid: &str,
    hot_word: &str,
    page: i64,
    pagesize: i64,
) -> AppResult<Value> {
    let params = official(params! {
        "mixsongid" => mixsongid,
        "need_show_image" => "1",
        "p" => page.to_string(),
        "pagesize" => pagesize.to_string(),
        "hot_word" => hot_word,
        "extdata" => "0",
        "code" => CODE_SONG,
    });
    send_comment_list(client, session, "/mcomment/v1/get_hot_word", params).await
}

async fn send_comment_list(
    client: &reqwest::Client,
    session: &KgSession,
    path: &str,
    params: BTreeMap<String, String>,
) -> AppResult<Value> {
    let mut req = KgRequest::get(path)
        .method(reqwest::Method::POST)
        .signature_type(SignatureType::OfficialAndroid);
    for (k, v) in params {
        req = req.param(k, v);
    }
    transport::send(client, session, &req).await
}
