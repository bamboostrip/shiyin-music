use std::collections::BTreeMap;

use serde_json::Value;

use crate::error::{AppError, AppResult};
use crate::kugou::{
    config, crypto,
    request::{KgRequest, SignatureType},
    session::KgSession,
    signer, transport,
};

const CODE_SONG: &str = config::COMMENT_SONG_CODE;
const CODE_PLAYLIST: &str = config::COMMENT_PLAYLIST_CODE;
const CODE_ALBUM: &str = config::COMMENT_ALBUM_CODE;

/// 评论/回复最大字数（对应 .NET `CommentClient.MaxCommentLength`）。
const MAX_COMMENT_LENGTH: usize = 200;
/// 评论写接口的 x-router（评论服务宿主）。
const COMMENT_SERVICE_HOST: &str = "m.comment.service.kugou.com";
/// 评论排行（热度/最新）接口的 BaseUrl。
const COMMENT_RANK_BASE_URL: &str = "http://m.comment.service.kugou.com";
/// 发送主评论的 Content-Type（charset 大小写与 .NET 保持一致）。
const SEND_COMMENT_CONTENT_TYPE: &str = "application/json; charset=UTF-8";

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

/// 取 trim 后非空的字符串切片。
fn trim_non_empty(value: &str) -> Option<&str> {
    let trimmed = value.trim();
    (!trimmed.is_empty()).then_some(trimmed)
}

/// 取 `Option<&str>` 中 trim 后非空的部分。
fn opt_trim_non_empty(value: Option<&str>) -> Option<&str> {
    value.and_then(trim_non_empty)
}

/// 评论业务 code：非空白用传入值（不裁剪），否则回退歌曲评论 code。
/// 对应 .NET `string.IsNullOrWhiteSpace(code) ? SongCommentCode : code`。
fn resolve_code(code: Option<&str>) -> &str {
    match code {
        Some(value) if !value.trim().is_empty() => value,
        _ => CODE_SONG,
    }
}

fn fallback_dash(value: &str) -> &str {
    if value.trim().is_empty() {
        "-"
    } else {
        value
    }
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
        params.insert("hash".into(), h.trim().into());
    } else if let Some(s) = special_id.filter(|s| !s.trim().is_empty()) {
        params.insert("childrenid".into(), s.trim().into());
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
        "p" => p.page.max(1).to_string(),
        "pagesize" => p.pagesize.clamp(1, 50).to_string(),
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

// ===== 歌曲评论读接口（新版主评论 / 热度排行 / 最新排行）=====

/// 歌曲新版主评论列表（对应 .NET `RawCommentApi.GetMusicMainCommentsAsync`）。
///
/// GET `/commentmain/v1/cmtlist`，默认签名（Lite 身份 appid=3116/clientver=11440），
/// 不注入 OfficialAndroid 参数；登录态存在时附带 clienttoken/kugouid。
#[allow(clippy::too_many_arguments)]
pub async fn music_main_comments(
    client: &reqwest::Client,
    session: &KgSession,
    mixsongid: &str,
    hash: Option<&str>,
    page: i64,
    pagesize: i64,
    show_classify: i64,
    show_hotword_list: i64,
    code: Option<&str>,
) -> AppResult<Value> {
    let req = build_music_main_comments_request(
        session,
        mixsongid,
        hash,
        page,
        pagesize,
        show_classify,
        show_hotword_list,
        code,
    );
    transport::send(client, session, &req).await
}

/// 歌曲评论点赞排行（热度，对应 .NET `GetMusicTopLikedCommentsAsync`）。
#[allow(clippy::too_many_arguments)]
pub async fn music_topliked_comments(
    client: &reqwest::Client,
    session: &KgSession,
    mixsongid: &str,
    childrenid: Option<&str>,
    hash: Option<&str>,
    page: i64,
    pagesize: i64,
    code: Option<&str>,
) -> AppResult<Value> {
    let resolved_childrenid =
        resolve_music_rank_childrenid(client, session, mixsongid, childrenid).await?;
    let req = build_music_rank_request(
        "/r/v1/rank/topliked",
        session,
        mixsongid,
        Some(resolved_childrenid.as_str()),
        hash,
        page,
        pagesize,
        code,
    );
    transport::send(client, session, &req).await
}

/// 歌曲最新评论（时间排序，对应 .NET `GetMusicNewestCommentsAsync`）。
#[allow(clippy::too_many_arguments)]
pub async fn music_newest_comments(
    client: &reqwest::Client,
    session: &KgSession,
    mixsongid: &str,
    childrenid: Option<&str>,
    hash: Option<&str>,
    page: i64,
    pagesize: i64,
    code: Option<&str>,
) -> AppResult<Value> {
    let resolved_childrenid =
        resolve_music_rank_childrenid(client, session, mixsongid, childrenid).await?;
    let req = build_music_rank_request(
        "/r/v1/rank/newest",
        session,
        mixsongid,
        Some(resolved_childrenid.as_str()),
        hash,
        page,
        pagesize,
        code,
    );
    transport::send(client, session, &req).await
}

/// 构造新版主评论请求（对齐 .NET `GetMusicMainCommentsAsync`）。
#[allow(clippy::too_many_arguments)]
fn build_music_main_comments_request(
    session: &KgSession,
    mixsongid: &str,
    hash: Option<&str>,
    page: i64,
    pagesize: i64,
    show_classify: i64,
    show_hotword_list: i64,
    code: Option<&str>,
) -> KgRequest {
    let mut req = KgRequest::get("/commentmain/v1/cmtlist")
        .signature_type(SignatureType::Default)
        .param("code", resolve_code(code))
        .param("mixsongid", mixsongid)
        .param("tag", "5")
        .param("p", page.max(1).to_string())
        .param("pagesize", pagesize.clamp(1, 50).to_string())
        .param("ver", "10")
        .param("reply_version", "3")
        .param("hidden_cmt", "1")
        .param("ret_images", "1")
        .param("ret_relativity_label", "1")
        .param("ret_cmt_card_media_info", "1")
        .param("show_star_cmts", "1")
        .param("show_diversion", "1")
        .param("empty_local_cache", "1")
        .param("page_source", "1")
        .param("area_code", "1")
        .param("config_version", "1")
        .param("is_show_hot_word", show_hotword_list.to_string())
        .param("show_classify", show_classify.to_string())
        .param("show_subject", "1")
        .param("gitversion", "d7fd3be")
        .param("fakem", "47f1cb11c3d74985969f48b7100013916b04");
    if let Some(extdata) = opt_trim_non_empty(hash) {
        req = req.param("extdata", extdata);
    }
    append_read_identity_params(req, session)
}

/// 排行接口必须携带评论池 `childrenid`，否则上游返回 10002「参数错误」。
/// 调用方已带则直接使用；缺失时复用旧版歌曲评论接口（page=1, pageSize=1）
/// 解析一次评论池标识（与发送/删除评论的兜底解析同一来源）。
/// 读路径不吞异常：解析失败直接报错，既不丢失网络/超时原因，也不继续发送
/// 缺少必填参数的排行请求。
async fn resolve_music_rank_childrenid(
    client: &reqwest::Client,
    session: &KgSession,
    mixsongid: &str,
    childrenid: Option<&str>,
) -> AppResult<String> {
    if let Some(id) = opt_trim_non_empty(childrenid) {
        return Ok(id.to_string());
    }
    let Some(mix_id) = trim_non_empty(mixsongid) else {
        return Err(AppError::Validation(
            "无法解析该歌曲的评论池标识，暂时无法加载评论排行。".into(),
        ));
    };
    let value = music_comments(client, session, mix_id, 1, 1, 1, 1).await?;
    extract_comment_pool(&value).0.ok_or_else(|| {
        AppError::Validation("无法解析该歌曲的评论池标识，暂时无法加载评论排行。".into())
    })
}

/// 构造热度/最新排行请求（对齐 .NET `SendMusicCommentRankAsync`）。
#[allow(clippy::too_many_arguments)]
fn build_music_rank_request(
    path: &str,
    session: &KgSession,
    mixsongid: &str,
    childrenid: Option<&str>,
    hash: Option<&str>,
    page: i64,
    pagesize: i64,
    code: Option<&str>,
) -> KgRequest {
    let mut req = KgRequest::get(path)
        .base_url(COMMENT_RANK_BASE_URL)
        .signature_type(SignatureType::Default)
        .param("ver", "10")
        .param("code", resolve_code(code))
        .param("mixsongid", mixsongid)
        .param("p", page.max(1).to_string())
        .param("pagesize", pagesize.clamp(1, 50).to_string())
        .param("ret_relativity_label", "1")
        .param("ret_images", "1")
        .param("hidden_cmt", "1")
        .param("reply_version", "3");
    if let Some(trimmed_childrenid) = opt_trim_non_empty(childrenid) {
        req = req.param("childrenid", trimmed_childrenid);
    }
    if let Some(trimmed_hash) = opt_trim_non_empty(hash) {
        req = req
            .param("extdata", trimmed_hash)
            .param("schash", trimmed_hash);
    }
    append_read_identity_params(req, session)
}

/// 读接口按登录态附带 clienttoken / kugouid（对齐 .NET 原始判断：userid 非空白且 != "0"）。
fn append_read_identity_params(mut req: KgRequest, session: &KgSession) -> KgRequest {
    if let Some(token) = trim_non_empty(&session.token) {
        req = req.param("clienttoken", token);
    }
    if let Some(kugouid) = trim_non_empty(&session.userid).filter(|_| session.userid != "0") {
        req = req.param("kugouid", kugouid);
    }
    req
}

// ===== 评论写接口（发送主评论 / 楼层回复 / 删除评论）=====

/// 写接口身份解析结果（对齐 .NET `CommentClient.ResolveIdentity`）。
struct CommentIdentity {
    user_id: String,
    token: String,
    mid: String,
    dfid: String,
    uuid: String,
}

fn resolve_identity(session: &KgSession) -> CommentIdentity {
    let dfid = if session.dfid.trim().is_empty() {
        "-".to_string()
    } else {
        session.dfid.trim().to_string()
    };
    let mid = if session.mid.trim().is_empty() {
        crypto::calc_new_mid(&dfid)
    } else {
        session.mid.trim().to_string()
    };
    let uuid = if session.uuid.trim().is_empty() {
        crypto::md5_str(&format!("{dfid}{mid}"))
    } else {
        session.uuid.trim().to_string()
    };
    let user_id = if session.userid.trim().is_empty() || session.userid == "0" {
        String::new()
    } else {
        session.userid.trim().to_string()
    };
    CommentIdentity {
        user_id,
        token: session.token.trim().to_string(),
        mid,
        dfid,
        uuid,
    }
}

/// 写接口登录态判断：userid（trim 后）非空且不为 "0"，token（trim 后）非空。
fn has_login_identity(session: &KgSession) -> bool {
    let user_id = session.userid.trim();
    !user_id.is_empty() && user_id != "0" && !session.token.trim().is_empty()
}

/// 发送主评论的前置校验（内容空 / 超 200 字 / 未登录），通过时返回裁剪后的内容。
fn prepare_send_comment<'a>(session: &KgSession, content: &'a str) -> AppResult<&'a str> {
    let trimmed = content.trim();
    if trimmed.is_empty() {
        return Err(AppError::Validation("评论内容不能为空。".into()));
    }
    if trimmed.chars().count() > MAX_COMMENT_LENGTH {
        return Err(AppError::Validation(
            "评论最多 200 字，请精简后再发送。".into(),
        ));
    }
    if !has_login_identity(session) {
        return Err(AppError::Unauthorized(
            "请先登录酷狗账号后再发表评论。".into(),
        ));
    }
    Ok(trimmed)
}

/// 楼层回复的前置校验（内容空 / 超 200 字 / 未登录），通过时返回裁剪后的内容。
fn prepare_floor_reply<'a>(session: &KgSession, content: &'a str) -> AppResult<&'a str> {
    let trimmed = content.trim();
    if trimmed.is_empty() {
        return Err(AppError::Validation("回复内容不能为空。".into()));
    }
    if trimmed.chars().count() > MAX_COMMENT_LENGTH {
        return Err(AppError::Validation(
            "回复最多 200 字，请精简后再发送。".into(),
        ));
    }
    if !has_login_identity(session) {
        return Err(AppError::Unauthorized(
            "请先登录酷狗账号后再回复评论。".into(),
        ));
    }
    Ok(trimmed)
}

/// 删除评论的前置校验（评论 ID 空 / 未登录），通过时返回裁剪后的评论 ID。
fn prepare_delete_comment<'a>(session: &KgSession, comment_id: &'a str) -> AppResult<&'a str> {
    let trimmed = comment_id.trim();
    if trimmed.is_empty() {
        return Err(AppError::Validation("缺少评论 ID。".into()));
    }
    if !has_login_identity(session) {
        return Err(AppError::Unauthorized(
            "请先登录酷狗账号后再删除评论。".into(),
        ));
    }
    Ok(trimmed)
}

/// 构造发送主评论的原始 JSON body（对齐 .NET `BuildSendCommentPayload`）。
///
/// 紧凑无空格，键顺序固定：`data.content` → `data.album_audio_id`（仅当 mix_song_id
/// trim 后非空）→ `data.images`。字符串用 serde_json 转义（非 ASCII 原样、`/` 不转义、
/// 控制字符转义），与 System.Text.Json 的 `UnsafeRelaxedJsonEscaping` 等价。
fn build_send_comment_payload(content: &str, mix_song_id: Option<&str>) -> String {
    let mut payload = String::from("{\"data\":{\"content\":");
    payload.push_str(&json_string(content));
    if let Some(mix_id) = opt_trim_non_empty(mix_song_id) {
        payload.push_str(",\"album_audio_id\":");
        payload.push_str(&json_string(mix_id));
    }
    payload.push_str(",\"images\":[]}}");
    payload
}

fn json_string(value: &str) -> String {
    serde_json::to_string(value).unwrap_or_default()
}

/// 构造发送主评论请求（对齐 .NET `RawCommentApi.SendMusicCommentAsync`）。
fn build_send_comment_request(
    session: &KgSession,
    special_id: &str,
    content: &str,
    mix_song_id: Option<&str>,
    name: Option<&str>,
    code: Option<&str>,
    client_time: i64,
) -> KgRequest {
    let identity = resolve_identity(session);
    let ct = client_time.to_string();
    let raw_body = build_send_comment_payload(content, mix_song_id);
    let key = signer::calc_params_key(&format!("{ct}{}{raw_body}", identity.mid), None, None, None);

    let mut req = KgRequest::get("/index.php")
        .method(reqwest::Method::POST)
        .raw_body(raw_body)
        .router(COMMENT_SERVICE_HOST)
        .clear_default_params()
        .not_signature()
        .signature_type(SignatureType::None)
        .param("r", "commentsv3/add")
        .param("code", resolve_code(code))
        .param("childrenid", special_id)
        .param("kugouid", identity.user_id.as_str())
        .param("ver", "6")
        .param("clienttoken", identity.token.as_str())
        .param("appid", config::APP_ID)
        .param("clientver", config::CLIENT_VER)
        .param("mid", identity.mid.as_str())
        .param("clienttime", ct.as_str())
        .param("key", key)
        .param("uuid", fallback_dash(&identity.uuid))
        .param("dfid", fallback_dash(&identity.dfid));
    if let Some(children_name) = trim_non_empty(name.unwrap_or("")) {
        req = req.param("childrenname", children_name);
    }
    req.content_type = SEND_COMMENT_CONTENT_TYPE.to_string();
    req
}

/// 构造楼层回复请求（对齐 .NET `RawCommentApi.SendFloorReplyAsync`）。
///
/// pid 为空/空白时回落 "0"（此时 `is_t=1` 表示回复主评）；否则 `is_t=0`。
/// 同时给出 reply_user_name 与 reply_content 且正文尚未含 `//@` 时，追加
/// `//@{user}:{content}` 引用后缀。
#[allow(clippy::too_many_arguments)]
fn build_reply_request(
    session: &KgSession,
    special_id: &str,
    tid: &str,
    content: &str,
    pid: Option<&str>,
    reply_user_name: Option<&str>,
    reply_content: Option<&str>,
    name: Option<&str>,
    code: Option<&str>,
    client_time: i64,
) -> KgRequest {
    let identity = resolve_identity(session);
    let ct = client_time.to_string();
    let resolved_pid = opt_trim_non_empty(pid).unwrap_or("0");
    let is_t = if resolved_pid == "0" { "1" } else { "0" };
    let mut final_content = content.trim().to_string();
    if let (Some(user_name), Some(reply_text)) = (
        opt_trim_non_empty(reply_user_name),
        opt_trim_non_empty(reply_content),
    ) {
        if !final_content.contains("//@") {
            final_content.push_str(&format!("//@{user_name}:{reply_text}"));
        }
    }
    let key = signer::calc_params_key(&format!("{ct}{}", identity.mid), None, None, None);

    let mut req = KgRequest::get("/index.php")
        .method(reqwest::Method::POST)
        .router(COMMENT_SERVICE_HOST)
        .clear_default_params()
        .not_signature()
        .signature_type(SignatureType::None)
        .param("r", "commentsv2/reply")
        .param("code", resolve_code(code))
        .param("childrenid", special_id)
        .param("kugouid", identity.user_id.as_str())
        .param("ver", "6")
        .param("clienttoken", identity.token.as_str())
        .param("appid", config::APP_ID)
        .param("clientver", config::CLIENT_VER)
        .param("mid", identity.mid.as_str())
        .param("clienttime", ct.as_str())
        .param("key", key)
        .param("uuid", fallback_dash(&identity.uuid))
        .param("dfid", fallback_dash(&identity.dfid))
        .param("content", final_content.as_str())
        .param("tid", tid.trim())
        .param("is_t", is_t)
        .param("pid", resolved_pid);
    if let Some(children_name) = trim_non_empty(name.unwrap_or("")) {
        req = req.param("childrenname", children_name);
    }
    req
}

/// 构造删除评论请求（对齐 .NET `RawCommentApi.DeleteCommentAsync`，GET + 无 body）。
fn build_delete_request(
    session: &KgSession,
    special_id: &str,
    comment_id: &str,
    tid: Option<&str>,
    code: Option<&str>,
    client_time: i64,
) -> KgRequest {
    let identity = resolve_identity(session);
    let ct = client_time.to_string();
    let key = signer::calc_params_key(&format!("{ct}{}", identity.mid), None, None, None);

    let mut req = KgRequest::get("/index.php")
        .method(reqwest::Method::GET)
        .router(COMMENT_SERVICE_HOST)
        .clear_default_params()
        .not_signature()
        .signature_type(SignatureType::None)
        .param("r", "commentsv2/delcomment")
        .param("code", resolve_code(code))
        .param("childrenid", special_id)
        .param("cid", comment_id.trim())
        .param("kugouid", identity.user_id.as_str())
        .param("ver", "6")
        .param("clienttoken", identity.token.as_str())
        .param("appid", config::APP_ID)
        .param("clientver", config::CLIENT_VER)
        .param("mid", identity.mid.as_str())
        .param("clienttime", ct.as_str())
        .param("key", key)
        .param("uuid", fallback_dash(&identity.uuid))
        .param("dfid", fallback_dash(&identity.dfid));
    if let Some(tid) = opt_trim_non_empty(tid) {
        req = req.param("tid", tid);
    }
    req
}

/// 从评论列表响应中容错提取评论池标识与展示名（对齐 MusicCommentParser 的容错风格）。
///
/// 依次检查根对象、未提升的 `data` 包络与 `list` 首条可解析项：
/// - 评论池标识：`childrenid` / `special_id` / `specialid`（列表项再兼容 `special_child_id`）
/// - 展示名：`specialname` / `special_name` / `childrenname`（列表项兼容 `special_child_name` / `song_show_text`）
///
/// 字段值为字符串或数字均可。
fn extract_comment_pool(value: &Value) -> (Option<String>, Option<String>) {
    let mut special_id = None;
    let mut special_name = None;

    for container in [Some(value), value.get("data")].into_iter().flatten() {
        if special_id.is_none() {
            special_id =
                first_field_as_string(container, &["childrenid", "special_id", "specialid"]);
        }
        if special_name.is_none() {
            special_name =
                first_field_as_string(container, &["specialname", "special_name", "childrenname"]);
        }

        let items = container
            .get("list")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or(&[]);
        for item in items {
            if special_id.is_none() {
                special_id = first_field_as_string(
                    item,
                    &["special_child_id", "special_id", "specialid", "childrenid"],
                );
            }
            if special_name.is_none() {
                special_name =
                    first_field_as_string(item, &["special_child_name", "song_show_text"]);
            }
            if special_id.is_some() && special_name.is_some() {
                break;
            }
        }

        if special_id.is_some() && special_name.is_some() {
            break;
        }
    }

    (special_id, special_name)
}

fn first_field_as_string(container: &Value, keys: &[&str]) -> Option<String> {
    for key in keys {
        if let Some(text) = container.get(*key).and_then(value_to_non_empty_string) {
            return Some(text);
        }
    }
    None
}

fn value_to_non_empty_string(value: &Value) -> Option<String> {
    match value {
        Value::String(text) => trim_non_empty(text).map(str::to_string),
        Value::Number(number) => Some(number.to_string()),
        _ => None,
    }
}

/// 调用旧版歌曲评论接口（page=1, pageSize=1，默认 showClassify=1 showHotwordList=1）
/// 解析评论池标识与展示名；查询失败时按缺失处理，由调用方给出明确的业务校验错误。
async fn lookup_comment_pool(
    client: &reqwest::Client,
    session: &KgSession,
    mix_song_id: &str,
) -> (Option<String>, Option<String>) {
    match music_comments(client, session, mix_song_id, 1, 1, 1, 1).await {
        Ok(value) => extract_comment_pool(&value),
        Err(_) => (None, None),
    }
}

/// 发送歌曲主评论（自动按 mixSongId 解析 special_id / 歌曲名，校验登录态与 200 字上限）。
///
/// 对齐 .NET `CommentClient.SendMusicCommentAsync` + `RawCommentApi.SendMusicCommentAsync`。
pub async fn send_music_comment(
    client: &reqwest::Client,
    session: &KgSession,
    mix_song_id: &str,
    special_id: Option<&str>,
    content: &str,
    name: Option<&str>,
    code: Option<&str>,
) -> AppResult<Value> {
    let trimmed = prepare_send_comment(session, content)?;

    let mut resolved_special_id = opt_trim_non_empty(special_id).map(str::to_string);
    let mut resolved_name = opt_trim_non_empty(name).map(str::to_string);
    let mix_id = mix_song_id.trim();
    if (resolved_special_id.is_none() || resolved_name.is_none()) && !mix_id.is_empty() {
        let (pool_id, pool_name) = lookup_comment_pool(client, session, mix_id).await;
        if resolved_special_id.is_none() {
            resolved_special_id = pool_id;
        }
        if resolved_name.is_none() {
            resolved_name = pool_name;
        }
    }

    let Some(resolved_special_id) = resolved_special_id else {
        return Err(AppError::Validation(
            "无法解析该歌曲的评论池标识，暂时无法发表评论。".into(),
        ));
    };

    let req = build_send_comment_request(
        session,
        &resolved_special_id,
        trimmed,
        Some(mix_song_id),
        resolved_name.as_deref(),
        code,
        transport::now_secs(),
    );
    transport::send(client, session, &req).await
}

/// 发送楼层回复（支持回复主评或楼中楼引用 `//@user:content`）。
///
/// 对齐 .NET `CommentClient.SendFloorReplyAsync` + `RawCommentApi.SendFloorReplyAsync`。
#[allow(clippy::too_many_arguments)]
pub async fn send_floor_reply(
    client: &reqwest::Client,
    session: &KgSession,
    mix_song_id: &str,
    special_id: Option<&str>,
    tid: &str,
    content: &str,
    pid: Option<&str>,
    reply_user_name: Option<&str>,
    reply_content: Option<&str>,
    name: Option<&str>,
    code: Option<&str>,
) -> AppResult<Value> {
    let trimmed = prepare_floor_reply(session, content)?;

    let mut resolved_special_id = opt_trim_non_empty(special_id).map(str::to_string);
    let mut resolved_name = opt_trim_non_empty(name).map(str::to_string);
    let mix_id = mix_song_id.trim();
    if (resolved_special_id.is_none() || resolved_name.is_none()) && !mix_id.is_empty() {
        let (pool_id, pool_name) = lookup_comment_pool(client, session, mix_id).await;
        if resolved_special_id.is_none() {
            resolved_special_id = pool_id;
        }
        if resolved_name.is_none() {
            resolved_name = pool_name;
        }
    }

    let tid_trimmed = tid.trim();
    if tid_trimmed.is_empty() {
        return Err(AppError::Validation(
            "缺少回复目标楼层信息，暂时无法回复。".into(),
        ));
    }
    let Some(resolved_special_id) = resolved_special_id else {
        return Err(AppError::Validation(
            "缺少回复目标楼层信息，暂时无法回复。".into(),
        ));
    };

    let req = build_reply_request(
        session,
        &resolved_special_id,
        tid_trimmed,
        trimmed,
        pid,
        reply_user_name,
        reply_content,
        resolved_name.as_deref(),
        code,
        transport::now_secs(),
    );
    transport::send(client, session, &req).await
}

/// 删除本人评论或楼层回复（`commentsv2/delcomment`）。
///
/// 对齐 .NET `CommentClient.DeleteCommentAsync` + `RawCommentApi.DeleteCommentAsync`。
pub async fn delete_comment(
    client: &reqwest::Client,
    session: &KgSession,
    mix_song_id: &str,
    special_id: Option<&str>,
    comment_id: &str,
    tid: Option<&str>,
    code: Option<&str>,
) -> AppResult<Value> {
    let trimmed_id = prepare_delete_comment(session, comment_id)?;

    let mut resolved_special_id = opt_trim_non_empty(special_id).map(str::to_string);
    let mix_id = mix_song_id.trim();
    if resolved_special_id.is_none() && !mix_id.is_empty() {
        resolved_special_id = lookup_comment_pool(client, session, mix_id).await.0;
    }

    let Some(resolved_special_id) = resolved_special_id else {
        return Err(AppError::Validation(
            "无法解析该歌曲的评论池标识，暂时无法删除。".into(),
        ));
    };

    let req = build_delete_request(
        session,
        &resolved_special_id,
        trimmed_id,
        tid,
        code,
        transport::now_secs(),
    );
    transport::send(client, session, &req).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn resolve_music_rank_childrenid_uses_provided_value_without_lookup() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .build()
            .unwrap();
        let resolved = runtime
            .block_on(async {
                let client = reqwest::Client::new();
                let session = KgSession::default();
                resolve_music_rank_childrenid(&client, &session, "   ", Some("  pool-240542217  "))
                    .await
            })
            .unwrap();
        assert_eq!(resolved, "pool-240542217");
    }

    #[test]
    fn resolve_music_rank_childrenid_rejects_missing_identifiers() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .build()
            .unwrap();
        for (mixsongid, childrenid) in [("   ", None), ("", Some("  "))] {
            let err = runtime
                .block_on(async {
                    let client = reqwest::Client::new();
                    let session = KgSession::default();
                    resolve_music_rank_childrenid(&client, &session, mixsongid, childrenid).await
                })
                .unwrap_err();
            assert!(matches!(err, AppError::Validation(_)));
        }
    }

    fn logged_in_session() -> KgSession {
        KgSession {
            userid: " 10086 ".into(),
            token: " token-abc ".into(),
            dfid: " dfid-001 ".into(),
            mid: " mid-002 ".into(),
            uuid: " uuid-003 ".into(),
            ..KgSession::default()
        }
    }

    // ----- payload -----

    #[test]
    fn send_comment_payload_exact_string_with_album_audio_id() {
        let content = "你好\"酷狗\"\n/换行\\路径";
        let payload = build_send_comment_payload(content, Some(" mix-9 "));
        // 键顺序固定 content → album_audio_id → images；中文与 / 不转义，引号/换行/反斜杠转义
        assert_eq!(
            payload,
            "{\"data\":{\"content\":\"你好\\\"酷狗\\\"\\n/换行\\\\路径\",\"album_audio_id\":\"mix-9\",\"images\":[]}}"
        );
        let parsed: Value = serde_json::from_str(&payload).unwrap();
        assert_eq!(parsed["data"]["content"], content);
        assert_eq!(parsed["data"]["album_audio_id"], "mix-9");
        assert_eq!(parsed["data"]["images"], json!([]));
    }

    #[test]
    fn send_comment_payload_without_album_audio_id() {
        let payload = build_send_comment_payload("你好", None);
        assert_eq!(payload, "{\"data\":{\"content\":\"你好\",\"images\":[]}}");
        // mix_song_id 为纯空白时同样省略 album_audio_id
        assert_eq!(
            build_send_comment_payload("你好", Some("   ")),
            "{\"data\":{\"content\":\"你好\",\"images\":[]}}"
        );
        // 控制字符 \t 与 <&>' 保持 UnsafeRelaxedJsonEscaping 风格（不额外转义 <>&'）
        let relaxed = build_send_comment_payload("a\tb<&>'", None);
        assert_eq!(
            relaxed,
            "{\"data\":{\"content\":\"a\\tb<&>'\",\"images\":[]}}"
        );
    }

    // ----- identity -----

    #[test]
    fn resolve_identity_trims_and_falls_back() {
        let identity = resolve_identity(&logged_in_session());
        assert_eq!(identity.user_id, "10086");
        assert_eq!(identity.token, "token-abc");
        assert_eq!(identity.dfid, "dfid-001");
        assert_eq!(identity.mid, "mid-002");
        assert_eq!(identity.uuid, "uuid-003");

        let blank = KgSession {
            userid: " 42 ".into(),
            token: " tk ".into(),
            dfid: "   ".into(),
            mid: String::new(),
            uuid: "\t".into(),
            ..KgSession::default()
        };
        let identity = resolve_identity(&blank);
        assert_eq!(identity.dfid, "-");
        assert_eq!(identity.mid, crypto::calc_new_mid("-"));
        assert_eq!(
            identity.uuid,
            crypto::md5_str(&format!("-{}", identity.mid))
        );
        assert_eq!(identity.user_id, "42");
        assert_eq!(identity.token, "tk");

        // userid == "0" 时 ResolveIdentity 归一为空串
        let anonymous = KgSession::default();
        assert_eq!(resolve_identity(&anonymous).user_id, "");
    }

    #[test]
    fn login_identity_requires_non_zero_user_and_token() {
        assert!(has_login_identity(&logged_in_session()));
        let no_token = KgSession {
            userid: "10086".into(),
            token: "   ".into(),
            ..KgSession::default()
        };
        assert!(!has_login_identity(&no_token));
        let zero_user = KgSession {
            userid: " 0 ".into(),
            token: "token".into(),
            ..KgSession::default()
        };
        assert!(!has_login_identity(&zero_user));
        let empty_user = KgSession {
            userid: "".into(),
            token: "token".into(),
            ..KgSession::default()
        };
        assert!(!has_login_identity(&empty_user));
    }

    // ----- send comment request -----

    #[test]
    fn build_send_comment_request_matches_dotnet() {
        let session = logged_in_session();
        let ct: i64 = 1_700_000_000;
        let raw_body = build_send_comment_payload("你好，酷狗！", Some(" mix-9 "));
        let mid = "mid-002";
        let expected_key =
            signer::calc_params_key(&format!("{ct}{mid}{raw_body}"), None, None, None);

        let req = build_send_comment_request(
            &session,
            "pool-1",
            "你好，酷狗！",
            Some(" mix-9 "),
            Some(" 晴天 "),
            None,
            ct,
        );

        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/index.php");
        assert_eq!(req.specific_router.as_deref(), Some(COMMENT_SERVICE_HOST));
        assert!(req.clear_default_params);
        assert!(req.not_signature);
        assert_eq!(req.signature_type, SignatureType::None);
        assert_eq!(req.content_type, "application/json; charset=UTF-8");
        assert_eq!(req.raw_body.as_deref(), Some(raw_body.as_str()));
        assert!(req.base_url.is_none());
        assert!(req.body.is_none());

        assert_eq!(req.params["key"], expected_key);
        let expected = BTreeMap::from([
            ("r".to_string(), "commentsv3/add".to_string()),
            ("code".to_string(), CODE_SONG.to_string()),
            ("childrenid".to_string(), "pool-1".to_string()),
            ("kugouid".to_string(), "10086".to_string()),
            ("ver".to_string(), "6".to_string()),
            ("clienttoken".to_string(), "token-abc".to_string()),
            ("appid".to_string(), config::APP_ID.to_string()),
            ("clientver".to_string(), config::CLIENT_VER.to_string()),
            ("mid".to_string(), mid.to_string()),
            ("clienttime".to_string(), ct.to_string()),
            ("key".to_string(), expected_key),
            ("uuid".to_string(), "uuid-003".to_string()),
            ("dfid".to_string(), "dfid-001".to_string()),
            ("childrenname".to_string(), "晴天".to_string()),
        ]);
        assert_eq!(req.params, expected);
    }

    #[test]
    fn build_send_comment_request_optional_fields_and_custom_code() {
        let session = logged_in_session();
        let req = build_send_comment_request(
            &session,
            "pool-1",
            "hi",
            None,
            None,
            Some("custom-code"),
            10,
        );

        assert!(!req.params.contains_key("childrenname"));
        assert_eq!(req.params["code"], "custom-code");
        assert_eq!(req.params["clienttime"], "10");
        let raw_body = req.raw_body.as_deref().unwrap();
        assert_eq!(raw_body, "{\"data\":{\"content\":\"hi\",\"images\":[]}}");
        assert_eq!(
            req.params["key"],
            signer::calc_params_key(&format!("10mid-002{raw_body}"), None, None, None)
        );
        // 空白 code 回退歌曲 code
        let fallback =
            build_send_comment_request(&session, "pool-1", "hi", None, Some("  "), Some("  "), 10);
        assert_eq!(fallback.params["code"], CODE_SONG);
        assert!(!fallback.params.contains_key("childrenname"));
    }

    // ----- reply request -----

    #[test]
    fn build_reply_request_top_level_defaults() {
        let session = logged_in_session();
        let ct: i64 = 1_700_000_000;
        let expected_key = signer::calc_params_key(&format!("{ct}mid-002"), None, None, None);

        let req = build_reply_request(
            &session,
            "pool-1",
            " tid-9 ",
            "  楼中楼回复  ",
            None,
            None,
            None,
            None,
            None,
            ct,
        );

        assert_eq!(req.method, reqwest::Method::POST);
        assert_eq!(req.path, "/index.php");
        assert_eq!(req.specific_router.as_deref(), Some(COMMENT_SERVICE_HOST));
        assert!(req.clear_default_params);
        assert!(req.not_signature);
        assert_eq!(req.signature_type, SignatureType::None);
        assert_eq!(req.content_type, "application/json");
        assert!(req.raw_body.is_none());
        assert!(req.body.is_none());
        assert_eq!(req.params["key"], expected_key);

        let expected = BTreeMap::from([
            ("r".to_string(), "commentsv2/reply".to_string()),
            ("code".to_string(), CODE_SONG.to_string()),
            ("childrenid".to_string(), "pool-1".to_string()),
            ("kugouid".to_string(), "10086".to_string()),
            ("ver".to_string(), "6".to_string()),
            ("clienttoken".to_string(), "token-abc".to_string()),
            ("appid".to_string(), config::APP_ID.to_string()),
            ("clientver".to_string(), config::CLIENT_VER.to_string()),
            ("mid".to_string(), "mid-002".to_string()),
            ("clienttime".to_string(), ct.to_string()),
            ("key".to_string(), expected_key),
            ("uuid".to_string(), "uuid-003".to_string()),
            ("dfid".to_string(), "dfid-001".to_string()),
            ("content".to_string(), "楼中楼回复".to_string()),
            ("tid".to_string(), "tid-9".to_string()),
            ("is_t".to_string(), "1".to_string()),
            ("pid".to_string(), "0".to_string()),
        ]);
        assert_eq!(req.params, expected);
    }

    #[test]
    fn build_reply_request_pid_and_is_t_variants() {
        let session = logged_in_session();
        // pid 非 "0" → is_t=0，pid 去空白
        let nested = build_reply_request(
            &session,
            "pool-1",
            "tid-9",
            "同意",
            Some(" 123 "),
            None,
            None,
            None,
            None,
            100,
        );
        assert_eq!(nested.params["pid"], "123");
        assert_eq!(nested.params["is_t"], "0");

        // pid 显式 "0" / 纯空白 → 回落 "0" 且 is_t=1
        for pid in [Some("0"), Some("   "), None] {
            let top = build_reply_request(
                &session, "pool-1", "tid-9", "同意", pid, None, None, None, None, 100,
            );
            assert_eq!(top.params["pid"], "0");
            assert_eq!(top.params["is_t"], "1");
        }
    }

    #[test]
    fn build_reply_request_quote_suffix_rules() {
        let session = logged_in_session();
        let base = |content: &str, user: Option<&str>, text: Option<&str>| {
            build_reply_request(
                &session,
                "pool-1",
                "tid-9",
                content,
                Some("123"),
                user,
                text,
                Some(" 晴天 "),
                None,
                100,
            )
        };

        // 两参数齐备且正文未含 "//@" → 追加（各自 trim）
        let appended = base("同意", Some(" 小明 "), Some(" 原评论 "));
        assert_eq!(appended.params["content"], "同意//@小明:原评论");
        assert_eq!(appended.params["childrenname"], "晴天");

        // 正文已含 "//@" → 不重复追加
        let existing = base("已有//@引用", Some("小明"), Some("原评论"));
        assert_eq!(existing.params["content"], "已有//@引用");

        // 缺任一参数 → 不追加
        assert_eq!(base("同意", Some("小明"), None).params["content"], "同意");
        assert_eq!(base("同意", None, Some("原评论")).params["content"], "同意");
        assert_eq!(
            base("同意", Some("   "), Some("原评论")).params["content"],
            "同意"
        );
        assert_eq!(
            base("同意", Some("小明"), Some("   ")).params["content"],
            "同意"
        );
    }

    // ----- delete request -----

    #[test]
    fn build_delete_request_matches_dotnet() {
        let session = logged_in_session();
        let ct: i64 = 1_700_000_000;
        let expected_key = signer::calc_params_key(&format!("{ct}mid-002"), None, None, None);

        let req = build_delete_request(&session, "pool-1", " cid-77 ", Some(" tid-5 "), None, ct);

        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/index.php");
        assert_eq!(req.specific_router.as_deref(), Some(COMMENT_SERVICE_HOST));
        assert!(req.clear_default_params);
        assert!(req.not_signature);
        assert_eq!(req.signature_type, SignatureType::None);
        assert!(req.raw_body.is_none());
        assert!(req.body.is_none());
        assert_eq!(req.params["key"], expected_key);

        let expected = BTreeMap::from([
            ("r".to_string(), "commentsv2/delcomment".to_string()),
            ("code".to_string(), CODE_SONG.to_string()),
            ("childrenid".to_string(), "pool-1".to_string()),
            ("cid".to_string(), "cid-77".to_string()),
            ("kugouid".to_string(), "10086".to_string()),
            ("ver".to_string(), "6".to_string()),
            ("clienttoken".to_string(), "token-abc".to_string()),
            ("appid".to_string(), config::APP_ID.to_string()),
            ("clientver".to_string(), config::CLIENT_VER.to_string()),
            ("mid".to_string(), "mid-002".to_string()),
            ("clienttime".to_string(), ct.to_string()),
            ("key".to_string(), expected_key),
            ("uuid".to_string(), "uuid-003".to_string()),
            ("dfid".to_string(), "dfid-001".to_string()),
            ("tid".to_string(), "tid-5".to_string()),
        ]);
        assert_eq!(req.params, expected);
    }

    #[test]
    fn build_delete_request_tid_optional_and_custom_code() {
        let session = logged_in_session();
        for tid in [None, Some("   ")] {
            let req = build_delete_request(&session, "pool-1", "cid-77", tid, Some("custom"), 100);
            assert!(!req.params.contains_key("tid"));
            assert_eq!(req.params["code"], "custom");
            assert_eq!(
                req.params["key"],
                signer::calc_params_key("100mid-002", None, None, None)
            );
        }
    }

    // ----- read requests -----

    #[test]
    fn build_music_main_comments_request_defaults() {
        let session = KgSession::default(); // userid="0", token=""
        let req = build_music_main_comments_request(&session, "mix-100", None, 0, 999, 1, 1, None);

        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/commentmain/v1/cmtlist");
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.base_url.is_none());
        assert!(req.specific_router.is_none());
        assert!(!req.clear_default_params);
        assert!(!req.not_signature);

        let expected = BTreeMap::from([
            ("code".to_string(), CODE_SONG.to_string()),
            ("mixsongid".to_string(), "mix-100".to_string()),
            ("tag".to_string(), "5".to_string()),
            ("p".to_string(), "1".to_string()),
            ("pagesize".to_string(), "50".to_string()),
            ("ver".to_string(), "10".to_string()),
            ("reply_version".to_string(), "3".to_string()),
            ("hidden_cmt".to_string(), "1".to_string()),
            ("ret_images".to_string(), "1".to_string()),
            ("ret_relativity_label".to_string(), "1".to_string()),
            ("ret_cmt_card_media_info".to_string(), "1".to_string()),
            ("show_star_cmts".to_string(), "1".to_string()),
            ("show_diversion".to_string(), "1".to_string()),
            ("empty_local_cache".to_string(), "1".to_string()),
            ("page_source".to_string(), "1".to_string()),
            ("area_code".to_string(), "1".to_string()),
            ("config_version".to_string(), "1".to_string()),
            ("is_show_hot_word".to_string(), "1".to_string()),
            ("show_classify".to_string(), "1".to_string()),
            ("show_subject".to_string(), "1".to_string()),
            ("gitversion".to_string(), "d7fd3be".to_string()),
            (
                "fakem".to_string(),
                "47f1cb11c3d74985969f48b7100013916b04".to_string(),
            ),
        ]);
        assert_eq!(req.params, expected);
    }

    #[test]
    fn build_music_main_comments_request_with_identity_hash_and_overrides() {
        let session = logged_in_session();
        let req = build_music_main_comments_request(
            &session,
            "mix-100",
            Some("  hash-abc  "),
            2,
            0,
            0,
            0,
            Some("custom-code"),
        );

        assert_eq!(req.params["extdata"], "hash-abc");
        assert_eq!(req.params["clienttoken"], "token-abc");
        assert_eq!(req.params["kugouid"], "10086");
        assert_eq!(req.params["code"], "custom-code");
        assert_eq!(req.params["p"], "2");
        assert_eq!(req.params["pagesize"], "1");
        assert_eq!(req.params["show_classify"], "0");
        assert_eq!(req.params["is_show_hot_word"], "0");
        // 22 个固定参数 + extdata + clienttoken + kugouid
        assert_eq!(req.params.len(), 25);

        // 匿名/空白 hash 不注入可选字段
        let anonymous = build_music_main_comments_request(
            &KgSession::default(),
            "mix-100",
            Some("   "),
            1,
            20,
            1,
            1,
            Some("   "),
        );
        assert!(!anonymous.params.contains_key("extdata"));
        assert!(!anonymous.params.contains_key("clienttoken"));
        assert!(!anonymous.params.contains_key("kugouid"));
        assert_eq!(anonymous.params["code"], CODE_SONG);
        assert_eq!(anonymous.params["pagesize"], "20");
    }

    #[test]
    fn build_music_rank_request_defaults_and_clamps() {
        let session = KgSession::default();
        let req = build_music_rank_request(
            "/r/v1/rank/topliked",
            &session,
            "mix-100",
            None,
            None,
            -5,
            0,
            None,
        );

        assert_eq!(req.method, reqwest::Method::GET);
        assert_eq!(req.path, "/r/v1/rank/topliked");
        assert_eq!(
            req.base_url.as_deref(),
            Some("http://m.comment.service.kugou.com")
        );
        assert_eq!(req.signature_type, SignatureType::Default);
        assert!(req.specific_router.is_none());
        assert!(!req.clear_default_params);
        assert!(!req.not_signature);

        let expected = BTreeMap::from([
            ("ver".to_string(), "10".to_string()),
            ("code".to_string(), CODE_SONG.to_string()),
            ("mixsongid".to_string(), "mix-100".to_string()),
            ("p".to_string(), "1".to_string()),
            ("pagesize".to_string(), "1".to_string()),
            ("ret_relativity_label".to_string(), "1".to_string()),
            ("ret_images".to_string(), "1".to_string()),
            ("hidden_cmt".to_string(), "1".to_string()),
            ("reply_version".to_string(), "3".to_string()),
        ]);
        assert_eq!(req.params, expected);
        assert!(!req.params.contains_key("childrenid"));
    }

    #[test]
    fn build_music_rank_request_with_hash_identity_and_paths() {
        let session = logged_in_session();
        for path in ["/r/v1/rank/topliked", "/r/v1/rank/newest"] {
            let req = build_music_rank_request(
                path,
                &session,
                "mix-100",
                Some("  pool-240542217  "),
                Some("  hash-xyz  "),
                3,
                100,
                Some("pool-code"),
            );
            assert_eq!(req.path, path);
            assert_eq!(req.params["childrenid"], "pool-240542217");
            assert_eq!(req.params["extdata"], "hash-xyz");
            assert_eq!(req.params["schash"], "hash-xyz");
            assert_eq!(req.params["clienttoken"], "token-abc");
            assert_eq!(req.params["kugouid"], "10086");
            assert_eq!(req.params["code"], "pool-code");
            assert_eq!(req.params["p"], "3");
            assert_eq!(req.params["pagesize"], "50");
        }

        // userid == "0" 不注入 kugouid；空白 hash 不注入 extdata/schash
        let zero_user = KgSession {
            userid: "0".into(),
            token: "tk".into(),
            ..KgSession::default()
        };
        let req = build_music_rank_request(
            "/r/v1/rank/newest",
            &zero_user,
            "mix-100",
            Some("   "),
            Some("   "),
            1,
            20,
            None,
        );
        assert_eq!(req.params["clienttoken"], "tk");
        assert!(!req.params.contains_key("kugouid"));
        assert!(!req.params.contains_key("childrenid"));
        assert!(!req.params.contains_key("extdata"));
        assert!(!req.params.contains_key("schash"));
    }

    // ----- pool lookup parsing -----

    #[test]
    fn extract_comment_pool_reads_aliases_and_number_values() {
        let direct = json!({ "childrenid": "pool-a", "childrenname": "晴天" });
        assert_eq!(
            extract_comment_pool(&direct),
            (Some("pool-a".into()), Some("晴天".into()))
        );

        let wrapped = json!({
            "status": 1,
            "data": { "special_id": 12345, "special_name": "七里香" }
        });
        assert_eq!(
            extract_comment_pool(&wrapped),
            (Some("12345".into()), Some("七里香".into()))
        );

        let alias = json!({ "specialid": "pool-b", "childrenname": "夜曲" });
        assert_eq!(
            extract_comment_pool(&alias),
            (Some("pool-b".into()), Some("夜曲".into()))
        );

        let from_list = json!({
            "list": [{ "special_child_id": "pool-c", "special_child_name": "歌手说" }]
        });
        assert_eq!(
            extract_comment_pool(&from_list),
            (Some("pool-c".into()), Some("歌手说".into()))
        );

        let missing = json!({ "status": 0, "error_code": 9001, "msg": "err" });
        assert_eq!(extract_comment_pool(&missing), (None, None));
    }

    // ----- validation -----

    #[test]
    fn prepare_send_comment_validation() {
        let session = logged_in_session();

        let err = prepare_send_comment(&session, "   ").unwrap_err();
        assert!(matches!(&err, AppError::Validation(msg) if msg == "评论内容不能为空。"));

        let exactly_200 = "字".repeat(200);
        assert_eq!(
            prepare_send_comment(&session, &format!("  {exactly_200}  ")).unwrap(),
            exactly_200.as_str()
        );

        let over_200 = "字".repeat(201);
        let err = prepare_send_comment(&session, &over_200).unwrap_err();
        assert!(
            matches!(&err, AppError::Validation(msg) if msg == "评论最多 200 字，请精简后再发送。")
        );

        // 校验顺序：内容合法后才是登录校验
        let anonymous = KgSession::default();
        let err = prepare_send_comment(&anonymous, "你好").unwrap_err();
        assert!(
            matches!(&err, AppError::Unauthorized(msg) if msg == "请先登录酷狗账号后再发表评论。")
        );
        // 超长优先于未登录报错
        let err = prepare_send_comment(&anonymous, &over_200).unwrap_err();
        assert!(matches!(err, AppError::Validation(_)));
    }

    #[test]
    fn prepare_floor_reply_validation() {
        let session = logged_in_session();

        let err = prepare_floor_reply(&session, "").unwrap_err();
        assert!(matches!(&err, AppError::Validation(msg) if msg == "回复内容不能为空。"));

        let exactly_200 = "好".repeat(200);
        assert_eq!(
            prepare_floor_reply(&session, &exactly_200).unwrap(),
            exactly_200.as_str()
        );

        let over_200 = "好".repeat(201);
        let err = prepare_floor_reply(&session, &over_200).unwrap_err();
        assert!(
            matches!(&err, AppError::Validation(msg) if msg == "回复最多 200 字，请精简后再发送。")
        );

        let anonymous = KgSession::default();
        let err = prepare_floor_reply(&anonymous, "路过").unwrap_err();
        assert!(
            matches!(&err, AppError::Unauthorized(msg) if msg == "请先登录酷狗账号后再回复评论。")
        );
    }

    #[test]
    fn prepare_delete_comment_validation() {
        let session = logged_in_session();

        // comment_id 校验先于登录校验
        let err = prepare_delete_comment(&KgSession::default(), "  ").unwrap_err();
        assert!(matches!(&err, AppError::Validation(msg) if msg == "缺少评论 ID。"));
        let err = prepare_delete_comment(&session, "\t").unwrap_err();
        assert!(matches!(&err, AppError::Validation(msg) if msg == "缺少评论 ID。"));

        assert_eq!(prepare_delete_comment(&session, " 88 ").unwrap(), "88");

        let anonymous = KgSession::default();
        let err = prepare_delete_comment(&anonymous, "88").unwrap_err();
        assert!(
            matches!(&err, AppError::Unauthorized(msg) if msg == "请先登录酷狗账号后再删除评论。")
        );
    }
}
