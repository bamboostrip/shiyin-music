use std::collections::HashMap;
use std::sync::RwLock;

use base64::Engine as _;
use serde_json::{json, Value};

use crate::error::{AppError, AppResult};
use crate::kugou::session::KgSession;
use crate::kugou::session_store::FileSessionStore;
use crate::services::{
    album, artist, comment, discover, external_playlist, fm, identify, login, lyric, media_catalog,
    playlist, rank, register, report, search, song, user, youth,
};

/// 登录态等可变部分。读写均经 [`KugouEngine::state`] 的短锁完成，
/// 锁从不跨网络 await 持有（见结构体注释）。
struct EngineState {
    session: KgSession,
    store: FileSessionStore,
}

/// 登录类响应里真正可用的凭证。解析失败返回 `None`，调用方不得拿旧会话
/// 假装刷新成功再重放（业务失败信封同样是 `Ok(Value)`）。
#[derive(Debug, Clone, PartialEq, Eq)]
struct LoginAuthUpdate {
    userid: String,
    token: String,
    vip_type: String,
    vip_token: String,
    t1: String,
}

impl LoginAuthUpdate {
    fn from_response(resp: &Value) -> Option<Self> {
        let status = resp.get("status").and_then(Value::as_i64);
        let err_code = resp
            .get("err_code")
            .and_then(Value::as_i64)
            .or_else(|| resp.get("error_code").and_then(Value::as_i64))
            .or_else(|| resp.get("errcode").and_then(Value::as_i64));
        // status=4 为二维码轮询成功态（data.status 提升为根 status），
        // 后续仍会校验 userid/token 非空，等待扫码/待确认态不会误写会话。
        let success =
            matches!(status, Some(1) | Some(200) | Some(4)) && matches!(err_code, None | Some(0));
        if !success {
            return None;
        }
        let userid = resp.get("userid").map(value_to_string).unwrap_or_default();
        if userid.is_empty() || userid == "0" {
            return None;
        }
        let token = resp
            .get("token")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())?
            .to_string();
        let vip_type = resp
            .get("vip_type")
            .map(value_to_string)
            .filter(|s| !s.is_empty())
            .or_else(|| {
                resp.get("is_vip").and_then(|v| match v {
                    Value::Bool(b) => Some(if *b { "1" } else { "0" }.to_string()),
                    other => Some(value_to_string(other)).filter(|s| !s.is_empty()),
                })
            })
            .unwrap_or_else(|| "0".to_string());
        let vip_token = resp
            .get("vip_token")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let t1 = resp
            .get("t1")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        Some(Self {
            userid,
            token,
            vip_type,
            vip_token,
            t1,
        })
    }
}

pub struct KugouEngine {
    client: reqwest::Client,
    /// 内部可变的会话状态：FRB 对 opaque 类型的调用会按参数可变性加
    /// 读/写锁并跨整个 await 持有。此前 `&mut Engine` 让所有请求（含
    /// 耗时 2-15s 的识曲上传）串行在一把写锁上，识别期间搜索/歌单/
    /// 自动下一曲全部排队。改为 `&self` + 内部 RwLock 后 FRB 只拿读锁
    /// （读读并存），登录态写入只占毫秒级同步段落。
    state: RwLock<EngineState>,
    /// 串行化“会话失效后的自动刷新”：并发请求同时撞上 20xxx 时只让第一个
    /// 真正调用 `/login/token`，其余等锁后复用刷新后的会话重放。
    refresh_gate: tokio::sync::Mutex<()>,
}

impl KugouEngine {
    pub async fn new(data_dir: String) -> Self {
        let _ = rustls::crypto::ring::default_provider().install_default();

        let client = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(15))
            .pool_max_idle_per_host(3)
            .pool_idle_timeout(std::time::Duration::from_secs(10))
            .gzip(true)
            .build()
            .expect("failed to build reqwest client");

        let store = FileSessionStore::new(&data_dir);
        let mut session = store.load().unwrap_or_default();
        session.normalize();
        store.save(&session);

        Self {
            client,
            state: RwLock::new(EngineState { session, store }),
            refresh_gate: tokio::sync::Mutex::new(()),
        }
    }

    /// 当前会话快照（廉价克隆，纯字符串）。所有读路径拿快照后即刻放锁，
    /// 后续网络请求期间不持任何锁。
    fn session_snapshot(&self) -> KgSession {
        self.state
            .read()
            .expect("engine state lock poisoned")
            .session
            .clone()
    }

    /// 合并 query 与 body 参数：query 优先，body 只补充 query 里没有的键
    /// （兼容前端把参数放在 body 里传，例如 /login/cellphone 的 `userId`）。
    fn merge_request_params(query: &str, body: Option<&str>) -> HashMap<String, String> {
        let mut params: HashMap<String, String> = if query.is_empty() {
            HashMap::new()
        } else {
            serde_json::from_str(query).unwrap_or_default()
        };

        if let Some(body_str) = body {
            if let Ok(body_map) = serde_json::from_str::<HashMap<String, Value>>(body_str) {
                for (k, v) in body_map {
                    let val = match v {
                        Value::String(s) => s,
                        other => other.to_string(),
                    };
                    params.entry(k).or_insert(val);
                }
            }
        }
        params
    }

    pub async fn request(
        &self,
        method: &str,
        path: &str,
        query: &str,
        body: Option<&str>,
    ) -> AppResult<String> {
        let params = Self::merge_request_params(query, body);

        let session = self.session_snapshot();
        let result = self
            .dispatch_inner(&session, method, path, &params, body)
            .await?;

        // 会话失效（status=0 + 20xxx 错误码）时自动刷新 token 并重放一次。
        // 酷狗 token 会在长期未使用 / 多端登录后被上游作废，车机长时间待机后
        // 首次播放/加载歌单常命中此情况；此前只能靠用户手动重新登录恢复。
        // 只有真正拿到新凭证才重放原请求；刷新失败（网络异常或业务失败
        // 信封）返回原始失败响应，不得拿旧 token 空放一次还记成功日志。
        if !Self::is_session_invalid_response(&result)
            || path.starts_with("/login/")
            || path.starts_with("/captcha/")
        {
            return Self::encode_result(result);
        }
        let retry_session = self.refresh_after_session_invalid(&session, path).await;
        let result = match retry_session {
            Some(session) => {
                self.dispatch_inner(&session, method, path, &params, body)
                    .await?
            }
            None => result,
        };
        Self::encode_result(result)
    }

    /// 会话失效后取一个可用于重放的新会话；拿不到就返回 `None`，调用方
    /// 保持原失败响应。并发请求共享同一次刷新（single-flight）。
    async fn refresh_after_session_invalid(
        &self,
        failed_session: &KgSession,
        path: &str,
    ) -> Option<KgSession> {
        // 快路径：失败的请求在途期间，别的请求已经刷新成功了。
        let current = self.session_snapshot();
        if Self::session_credentials_changed(failed_session, &current) {
            tracing::info!(path, "会话已由并发请求刷新，使用新会话重试原请求");
            return Some(current);
        }

        let _guard = self.refresh_gate.lock().await;
        // 等锁期间可能已有并发请求完成刷新，复用它的结果，避免重复打
        // /login/token（重复刷新既浪费配额，也可能触发上游风控）。
        let current = self.session_snapshot();
        if Self::session_credentials_changed(failed_session, &current) {
            tracing::info!(path, "会话已由并发请求刷新，使用新会话重试原请求");
            return Some(current);
        }

        match login::refresh_token(&self.client, "", &current).await {
            Ok(resp) => match self.persist_login(&resp) {
                Some(session) => {
                    tracing::info!(path, "会话已失效，自动刷新 token 后重试原请求");
                    Some(session)
                }
                None => {
                    // 这里经常是业务失败信封（status=0 + 20xxx）。旧实现把
                    // 它当成功、返回旧 session 并重放，日志还写“刷新成功”。
                    tracing::warn!(path, "会话失效且 token 刷新响应缺少有效凭证，保持原响应");
                    None
                }
            },
            Err(e) => {
                tracing::warn!(path, error = %e, "会话失效且 token 刷新失败，保持原响应");
                None
            }
        }
    }

    fn session_credentials_changed(before: &KgSession, after: &KgSession) -> bool {
        before.token != after.token || before.userid != after.userid
    }

    fn encode_result(result: Value) -> AppResult<String> {
        serde_json::to_string(&result).map_err(|e| AppError::Internal(e.to_string()))
    }

    pub fn set_session_fields(&self, userid: &str, token: &str, t1: &str) {
        let mut state = self.state.write().expect("engine state lock poisoned");
        if userid.is_empty() || token.is_empty() {
            state.session.logout();
        } else {
            state.session.update_auth(userid, token, "", "", t1);
        }
        state.store.save(&state.session);
    }

    /// 登出：清会话并持久化（login/logout 端点用）。
    fn logout_internal(&self) {
        let mut state = self.state.write().expect("engine state lock poisoned");
        state.session.logout();
        state.store.save(&state.session);
    }

    /// 听歌识曲:上传 PCM,返回候选歌曲(JSON 透传,候选解析在 Dart 侧之外
    /// 统一走 identify::parse_candidates,见 api::identify_music)。
    pub async fn identify(&self, pcm: Vec<u8>) -> AppResult<Value> {
        let session = self.session_snapshot();
        identify::identify_music(&self.client, &session, pcm).await
    }

    /// 判断上游响应是否为"会话失效/需要登录"（status=0 + 20xxx 错误码）。
    ///
    /// 实测：/song/url 返回 `{"errcode":20028,"error":"本次请求需要验证","status":0}`，
    /// /user/playlist 返回 `{"error_code":20017,"status":0}`；20xxx 系列均为登录态类错误。
    fn is_session_invalid_response(v: &Value) -> bool {
        if v.get("status").and_then(|s| s.as_i64()) != Some(0) {
            return false;
        }
        let code = v
            .get("error_code")
            .and_then(|c| c.as_i64())
            .or_else(|| v.get("errcode").and_then(|c| c.as_i64()));
        matches!(code, Some(c) if (20000..20100).contains(&c))
    }

    /// 将登录类响应写入会话并持久化（登录/二维码/token 刷新端点共用）。
    ///
    /// 只在响应确实是成功信封且带有效 userid/token 时写入并返回 `Some`；
    /// 业务失败信封或缺失凭证返回 `None` 且**不改动**当前会话。
    fn persist_login(&self, resp: &Value) -> Option<KgSession> {
        let update = LoginAuthUpdate::from_response(resp)?;
        let mut state = self.state.write().expect("engine state lock poisoned");
        state.session.update_auth(
            &update.userid,
            &update.token,
            &update.vip_type,
            &update.vip_token,
            &update.t1,
        );
        state.store.save(&state.session);
        Some(state.session.clone())
    }

    /// 解析 `/login/cellphone` 的 userid 参数。前端按上游 HTTP API 契约传
    /// camelCase 的 `userId`（多账号登录第二步把选中的账号带回来）；同时
    /// 兼容小写 `userid` 写法。
    fn login_userid_param(params: &HashMap<String, String>) -> Option<&str> {
        params
            .get("userId")
            .or_else(|| params.get("userid"))
            .map(|s| s.as_str())
    }

    async fn dispatch_inner(
        &self,
        session: &KgSession,
        method: &str,
        path: &str,
        params: &HashMap<String, String>,
        body: Option<&str>,
    ) -> AppResult<Value> {
        let client = &self.client;

        match (method, path) {
            ("POST", "/captcha/sent") => {
                let mobile = params.get("mobile").map(|s| s.as_str()).unwrap_or("");
                login::send_sms_code(client, session, mobile).await
            }
            ("POST", "/login/cellphone") => {
                let mobile = params.get("mobile").map(|s| s.as_str()).unwrap_or("");
                let code = params.get("code").map(|s| s.as_str()).unwrap_or("");
                let userid = Self::login_userid_param(params);
                let resp =
                    login::login_by_mobile(client, "", session, mobile, code, userid).await?;
                let _ = self.persist_login(&resp);
                Ok(resp)
            }
            ("POST", "/login/token") => {
                let resp = login::refresh_token(client, "", session).await?;
                let _ = self.persist_login(&resp);
                Ok(resp)
            }
            ("POST", "/login/logout") => {
                login::logout(client, "", session).await;
                self.logout_internal();
                Ok(json!(null))
            }
            ("GET", "/login/qr/key") => login::get_qr_key(client, session).await,
            ("GET", "/login/qr/check") => {
                let key = params.get("key").map(|s| s.as_str()).unwrap_or("");
                let resp = login::check_qr_status(client, "", session, key).await?;
                let _ = self.persist_login(&resp);
                Ok(resp)
            }

            ("GET", "/search") => {
                let keyword = params
                    .get("keywords")
                    .or_else(|| params.get("keyword"))
                    .map(|s| s.as_str())
                    .unwrap_or("");
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                let pagesize = params
                    .get("pagesize")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(30i64);
                let search_type = params.get("type").map(|s| s.as_str()).unwrap_or("song");
                search::search_raw(client, session, keyword, page, pagesize, search_type).await
            }
            ("GET", "/search/hot") => search::search_hot(client, session).await,
            ("GET", "/search/default") => search::search_default(client, session).await,
            ("GET", "/search/special") => {
                let keywords = param_str(params, &["keywords", "keyword"], "");
                let page = param_i64(params, &["page"], 1);
                search::search_special(client, session, keywords, page).await
            }
            ("GET", "/search/album") => {
                let keywords = param_str(params, &["keywords", "keyword"], "");
                let page = param_i64(params, &["page"], 1);
                search::search_album(client, session, keywords, page).await
            }
            ("GET", "/search/author") => {
                let keywords = param_str(params, &["keywords", "keyword"], "");
                let page = param_i64(params, &["page"], 1);
                search::search_author(client, session, keywords, page).await
            }
            ("GET", "/search/mixed") => {
                let keyword = param_str(params, &["keyword", "keywords"], "");
                search::search_mixed(client, session, keyword).await
            }
            ("GET", "/search/complex") => {
                let keywords = param_str(params, &["keywords", "keyword"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                search::search_complex(client, session, keywords, page, pagesize).await
            }
            ("GET", "/search/suggest") => {
                let keyword = param_str(params, &["keywords", "keyword"], "");
                // 对齐控制器默认：四个提示计数均为 10。
                let album_tip = param_i64(params, &["albumTipCount", "album_tip_count"], 10);
                let correct_tip = param_i64(params, &["correctTipCount", "correct_tip_count"], 10);
                let mv_tip = param_i64(params, &["mvTipCount", "mv_tip_count"], 10);
                let music_tip = param_i64(params, &["musicTipCount", "music_tip_count"], 10);
                search::search_suggest(
                    client,
                    session,
                    keyword,
                    album_tip,
                    correct_tip,
                    mv_tip,
                    music_tip,
                )
                .await
            }

            ("GET", "/song/url") => {
                let hash = params.get("hash").map(|s| s.as_str()).unwrap_or("");
                let quality = params.get("quality").map(|s| s.as_str());
                let album_id = params.get("album_id").map(|s| s.as_str());
                let album_audio_id = params.get("album_audio_id").map(|s| s.as_str());
                let free_part = params
                    .get("free_part")
                    .map(|s| s == "1" || s == "true")
                    .unwrap_or(false);
                song::get_play_url(
                    client,
                    session,
                    hash,
                    quality,
                    album_id,
                    album_audio_id,
                    free_part,
                )
                .await
            }

            ("GET", "/song/climax") => {
                // 上游 Dart songClimax(hash) 传单个 hash；兼容逗号分隔多 hash
                let hash = params.get("hash").map(|s| s.as_str()).unwrap_or("");
                song::get_song_climax(client, session, hash).await
            }
            ("GET", "/audio") => {
                let hash = param_str(params, &["hash"], "");
                song::get_audio(client, session, hash).await
            }
            ("GET", "/audio/related") => {
                let album_audio_id =
                    param_i64(params, &["album_audio_id", "albumAudioId", "mixsongid"], 0);
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                let sort = param_str(params, &["sort"], "all");
                let kind = param_i64(params, &["type", "kind"], 0);
                let show_type = param_i64(params, &["show_type", "showType"], 0);
                let show_detail = param_bool(params, &["show_detail", "showDetail"], true);
                song::get_audio_related(
                    client,
                    session,
                    album_audio_id,
                    page,
                    pagesize,
                    sort,
                    kind,
                    show_type,
                    show_detail,
                )
                .await
            }
            ("GET", "/audio/accompany/matching") => {
                let hash = param_str(params, &["hash"], "");
                let mix_id = param_i64(params, &["mixId", "mix_id", "mixid"], 0);
                let file_name = param_opt_str(params, &["fileName", "file_name", "filename"]);
                song::get_audio_accompany_matching(client, session, hash, mix_id, file_name).await
            }
            ("POST", "/audio/match") => {
                // 文本协议无法传裸二进制：接收标准 base64 字符串 pcm / pcm_base64。
                let raw = param_opt_str(params, &["pcm", "pcm_base64"]).ok_or_else(|| {
                    AppError::Validation("audio/match 需要 base64 编码的 pcm".into())
                })?;
                let pcm = base64::engine::general_purpose::STANDARD
                    .decode(raw.trim())
                    .map_err(|_| {
                        AppError::Validation("audio/match 需要 base64 编码的 pcm".into())
                    })?;
                identify::identify_music(client, session, pcm).await
            }
            ("GET", "/audio/ktv/total") => {
                let song_id = param_i64(params, &["songId", "song_id", "songid"], 0);
                let song_hash = param_str(params, &["songHash", "song_hash", "hash"], "");
                let singer_name = param_str(params, &["singerName", "singer_name", "singer"], "");
                song::get_audio_ktv_total(client, session, song_id, song_hash, singer_name).await
            }
            ("GET", "/song/ranking") => {
                let album_audio_id = param_str(params, &["album_audio_id", "albumAudioId"], "");
                song::get_song_ranking(client, session, album_audio_id).await
            }
            ("GET", "/song/ranking/filter") => {
                let album_audio_id = param_str(params, &["album_audio_id", "albumAudioId"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                song::get_song_ranking_filter(client, session, album_audio_id, page, pagesize).await
            }
            ("GET", "/kmr/audio/mv") => {
                let album_audio_ids = param_str(
                    params,
                    &["album_audio_id", "album_audio_ids", "albumAudioIds"],
                    "",
                );
                let fields = param_opt_str(params, &["fields"]);
                song::get_kmr_audio_mv(client, session, album_audio_ids, fields).await
            }
            ("GET", "/kmr/audio") => {
                let album_audio_ids = param_str(
                    params,
                    &["album_audio_id", "album_audio_ids", "albumAudioIds"],
                    "",
                );
                let fields = param_opt_str(params, &["fields"]);
                song::get_kmr_audio(client, session, album_audio_ids, fields).await
            }
            ("GET", "/privilege/lite") => {
                let hash = param_str(params, &["hash"], "");
                let album_ids = param_opt_str(params, &["album_id", "album_ids", "albumIds"]);
                song::get_privilege_lite(client, session, hash, album_ids).await
            }
            ("GET", "/images") => {
                let hash = param_str(params, &["hash"], "");
                let album_ids = param_opt_str(params, &["album_id", "album_ids", "albumIds"]);
                let album_audio_ids = param_opt_str(
                    params,
                    &["album_audio_id", "album_audio_ids", "albumAudioIds"],
                );
                let count = param_i64(params, &["count"], 5);
                song::get_images(client, session, hash, album_ids, album_audio_ids, count).await
            }
            ("GET", "/images/audio") => {
                let hash = param_str(params, &["hash"], "");
                let audio_ids = param_opt_str(params, &["audio_id", "audio_ids", "audioIds"]);
                let album_audio_ids = param_opt_str(
                    params,
                    &["album_audio_id", "album_audio_ids", "albumAudioIds"],
                );
                let file_names = param_opt_str(
                    params,
                    &[
                        "filename",
                        "fileName",
                        "file_name",
                        "fileNames",
                        "file_names",
                    ],
                );
                let count = param_i64(params, &["count"], 5);
                song::get_audio_images(
                    client,
                    session,
                    hash,
                    audio_ids,
                    album_audio_ids,
                    file_names,
                    count,
                )
                .await
            }
            ("GET", "/song/url/new") => {
                let hash = param_str(params, &["hash"], "");
                let album_audio_id = param_opt_str(params, &["album_audio_id", "albumAudioId"]);
                let free_part = param_bool(params, &["free_part", "freePart"], false);
                song::get_url_new(client, session, hash, album_audio_id, free_part).await
            }
            ("GET", "/video/url") => {
                let hash = param_str(params, &["hash"], "");
                song::get_video_url(client, session, hash).await
            }
            ("GET", "/search/lyric") => {
                let hash = params.get("hash").map(|s| s.as_str());
                let album_audio_id = params.get("album_audio_id").map(|s| s.as_str());
                // 上游 Dart `_searchLyricCandidate` 关键字兜底传的是复数
                // `keywords`；酷狗接口参数为单数 `keyword`，这里做别名兼容，
                // 保持上游 Dart 代码可原样对照。
                let keyword = params
                    .get("keyword")
                    .or_else(|| params.get("keywords"))
                    .map(|s| s.as_str());
                let man = params.get("man").map(|s| s.as_str());
                lyric::search_lyric(client, session, hash, album_audio_id, keyword, man).await
            }
            ("GET", "/lyric") => {
                let id = params.get("id").map(|s| s.as_str()).unwrap_or("");
                let accesskey = params.get("accesskey").map(|s| s.as_str()).unwrap_or("");
                let fmt = params.get("fmt").map(|s| s.as_str()).unwrap_or("krc");
                let decode = params
                    .get("decode")
                    .map(|s| s != "0" && s != "false")
                    .unwrap_or(true);
                lyric::get_lyric(client, session, id, accesskey, fmt, decode).await
            }

            ("GET", "/user/detail") => user::user_detail(client, session).await,
            ("GET", "/user/playlist") => {
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                let pagesize = params
                    .get("pagesize")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(30i64);
                user::user_playlist(client, session, page, pagesize).await
            }
            ("GET", "/user/cloud") => {
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                let pagesize = params
                    .get("pagesize")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(30i64);
                user::user_cloud(client, session, page, pagesize).await
            }
            ("GET", "/user/cloud/url") => {
                let hash = params.get("hash").map(|s| s.as_str()).unwrap_or("");
                let album_audio_id = params.get("album_audio_id").map(|s| s.as_str());
                let audio_id = params.get("audio_id").map(|s| s.as_str());
                let name = params.get("name").map(|s| s.as_str());
                user::user_cloud_url(client, session, hash, album_audio_id, audio_id, name).await
            }
            ("GET", "/user/history") | ("GET", "/user/playhistory") => {
                let bp = param_opt_str(params, &["bp"]);
                user::user_history(client, session, bp).await
            }
            ("GET", "/user/follow") => user::user_follow(client, session).await,
            ("GET", "/user/listen") | ("GET", "/user/listenrank") => {
                let list_type = param_i64(params, &["type", "list_type"], 0);
                user::user_listen(client, session, list_type).await
            }

            ("GET", "/user/follow/message") => {
                // 控制器 query 名为 `id`；任务约定 artistId/artist_id，三者都兼容。
                let artist_id = param_str(params, &["artistId", "artist_id", "id"], "");
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                user::user_follow_message(client, session, artist_id, pagesize).await
            }
            ("GET", "/user/video/collect") => {
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                user::user_video_collect(client, session, page, pagesize).await
            }
            ("GET", "/user/video/love") => {
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                user::user_video_love(client, session, pagesize).await
            }
            ("GET", "/favorite/count") => {
                let mixsongids =
                    param_str(params, &["mixsongids", "mix_song_ids", "mixsongid"], "");
                user::favorite_count(client, session, mixsongids).await
            }
            ("POST", "/server/now") => user::server_now(client, session).await,
            ("GET", "/register/dev") => {
                // 已有有效 dfid 直接视为已注册；否则调用设备注册并写回会话。
                let dfid = session.dfid.trim();
                if !dfid.is_empty() && dfid != "-" {
                    return Ok(json!(true));
                }
                match register::init_device(client, session).await? {
                    Some(dev) => {
                        {
                            let mut state = self.state.write().expect("engine state lock poisoned");
                            state.session.dfid = dev.dfid;
                            state.session.mid = dev.mid;
                            state.session.uuid = dev.uuid;
                            state.store.save(&state.session);
                        }
                        Ok(json!(true))
                    }
                    None => Ok(json!(false)),
                }
            }

            ("GET", "/top/playlist") => {
                let category_id = params
                    .get("category_id")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(0i64);
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                discover::recommend_playlists(client, session, category_id, page).await
            }
            ("GET", "/top/song") => {
                // 上游 Dart topSongs() 传 `type`（默认 21608，对应酷狗新歌速递 rank_id，
                // .NET DiscoveryController.GetNewSong 直接把 type 透传为 body["rank_id"]）；
                // fork 旧 Dart 传 `rank_id`。两者都兼容，默认 21608 与上游一致。
                let rank_id = params
                    .get("type")
                    .or_else(|| params.get("rank_id"))
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(21608i64);
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                discover::new_songs(client, session, rank_id, page).await
            }
            ("GET", "/top/album") => {
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                let pagesize = params
                    .get("pagesize")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(30i64);
                discover::top_album(client, session, page, pagesize).await
            }
            // 首页「推荐歌曲」6 组横滑卡（上游 .NET DiscoveryController 的
            // /top/card，card_id 缺省 1）。
            ("GET", "/top/card") => {
                let card_id = params
                    .get("card_id")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                discover::top_card(client, session, card_id).await
            }
            ("GET", "/recommend/songs") => discover::recommend_songs(client, session).await,
            ("GET", "/ai/recommend") => {
                // 控制器原名 album_audio_id；兼容复数与 camelCase 写法。
                let album_audio_ids = param_str(
                    params,
                    &["album_audio_id", "album_audio_ids", "albumAudioIds"],
                    "",
                );
                discover::ai_recommend(client, session, album_audio_ids).await
            }
            ("GET", "/personal/fm") => {
                let hash = params.get("hash").map(|s| s.as_str());
                let songid = params.get("songid").map(|s| s.as_str());
                let playtime = params.get("playtime").and_then(|s| s.parse().ok());
                // 对齐 DiscoveryController / RawDiscoveryApi：默认 action="play"；
                // 控制器参数名为 songPoolId / isOverplay / remainSongCnt，兼容 snake_case。
                let action = params.get("action").map(|s| s.as_str()).unwrap_or("play");
                let mode = params.get("mode").map(|s| s.as_str()).unwrap_or("normal");
                let song_pool_id = param_i64(params, &["song_pool_id", "songPoolId"], 0);
                let is_overplay = param_bool(params, &["is_overplay", "isOverplay"], false);
                let remain_song_cnt = param_i64(params, &["remain_song_cnt", "remainSongCnt"], 0);
                discover::personal_fm(
                    client,
                    session,
                    hash,
                    songid,
                    playtime,
                    action,
                    mode,
                    song_pool_id,
                    is_overplay,
                    remain_song_cnt,
                )
                .await
            }

            ("GET", "/everyday/style/recommend") => {
                discover::recommend_style(client, session).await
            }
            ("GET", "/yueku") => discover::yueku(client, session).await,
            ("GET", "/yueku/banner") => discover::yueku_banner(client, session).await,
            ("GET", "/yueku/fm") => discover::yueku_fm(client, session).await,
            ("GET", "/top/card/youth") => {
                let card_id = param_i64(params, &["card_id", "cardId"], 3005);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                let tag_id = param_opt_str(params, &["tagid", "tag_id", "tagId"]);
                discover::top_card_youth(client, session, card_id, pagesize, tag_id).await
            }
            ("GET", "/top/ip") => discover::top_ip(client, session).await,
            ("GET", "/pc/diantai") => discover::pc_diantai(client, session).await,
            ("GET", "/brush") => {
                let song_pool_id = param_i64(params, &["song_pool_id", "songPoolId"], 0);
                let mode = param_str(params, &["mode"], "normal");
                discover::brush(client, session, song_pool_id, mode).await
            }
            ("POST", "/everyday/history") => {
                let mode = param_str(params, &["mode"], "list");
                let platform = param_str(params, &["platform"], "ios");
                let history_name = param_opt_str(params, &["history_name", "historyName"]);
                let date = param_opt_str(params, &["date"]);
                discover::everyday_history(client, session, mode, platform, history_name, date)
                    .await
            }
            ("POST", "/everyday/friend") => discover::everyday_friend(client, session).await,

            ("GET", "/rank/list") => {
                // 控制器默认 withsong=1（Dart 端始终显式传 withsong，行为不变）。
                let withsong = param_i64(params, &["withsong"], 1);
                rank::rank_list(client, session, withsong).await
            }
            ("GET", "/rank/info") => {
                let rankid = params
                    .get("rankid")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(0i64);
                let rank_cid = params
                    .get("rank_cid")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(0i64);
                let album_img = params
                    .get("album_img")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                let zone = params.get("zone").map(|s| s.as_str()).unwrap_or("");
                rank::rank_info(client, session, rankid, rank_cid, album_img, zone).await
            }
            ("GET", "/rank/audio") => {
                let rankid = params
                    .get("rankid")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(0i64);
                let rank_cid = params
                    .get("rank_cid")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(0i64);
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                let pagesize = params
                    .get("pagesize")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(30i64);
                rank::rank_audio(client, session, rankid, rank_cid, page, pagesize).await
            }
            ("GET", "/rank/top") => rank::rank_top(client, session).await,
            ("GET", "/rank/vol") => {
                // RawRankApi.GetRankVolAsync：rank_id 缺省 0，rank_cid 可选。
                let rank_id = param_i64(params, &["rank_id", "rankid"], 0);
                let rank_cid = param_opt_i64(params, &["rank_cid", "rankCid"]);
                rank::rank_vol(client, session, rank_id, rank_cid).await
            }

            ("GET", "/album") => {
                // 控制器：album_id 必填，fields 可选。
                let album_id = param_str(params, &["album_id"], "");
                let fields = param_opt_str(params, &["fields"]);
                album::album_info(client, session, album_id, fields).await
            }
            ("GET", "/album/shop") => album::album_shop(client, session).await,
            ("GET", "/album/detail") => {
                // 歌曲信息页：专辑名 / 发行时间 / 简介（与 /album/songs 同一套 id 契约）。
                let album_id = params
                    .get("album_id")
                    .or_else(|| params.get("id"))
                    .map(|s| s.as_str())
                    .unwrap_or("");
                album::album_detail(client, session, album_id).await
            }
            ("GET", "/album/songs") => {
                // Dart 侧契约参数为 id（旧服务器同款）；兼容 album_id 旧名。
                let album_id = params
                    .get("album_id")
                    .or_else(|| params.get("id"))
                    .map(|s| s.as_str())
                    .unwrap_or("");
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                let pagesize = params
                    .get("pagesize")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(30i64);
                album::album_songs(client, session, album_id, page, pagesize).await
            }
            ("POST", "/album/sub") => {
                // 收藏专辑（issue #47）：Dart 走 query/body: name + album_id。
                let body_val: Value =
                    serde_json::from_str(body.unwrap_or("{}")).unwrap_or_default();
                let name = first_str(&[&body_val], params, &["name"]).unwrap_or_default();
                let album_id =
                    first_str(&[&body_val], params, &["album_id", "id"]).unwrap_or_default();
                // 专辑收藏的 list_create_userid 是歌手 id（不是登录用户）。
                let singer_id = first_str(
                    &[&body_val],
                    params,
                    &["singer_id", "author_id", "list_create_userid"],
                )
                .unwrap_or_default();
                playlist::collect_album(client, session, &name, &album_id, &singer_id).await
            }

            ("GET", "/fm/recommend") => fm::fm_recommend(client, session).await,
            ("GET", "/fm/songs") => {
                // Dart 侧契约参数为 fmid/type（旧服务器同款）；兼容 fm_ids/fmtype
                let fm_ids = params
                    .get("fmid")
                    .or_else(|| params.get("fm_ids"))
                    .map(|s| s.as_str())
                    .unwrap_or("");
                let fmtype = params
                    .get("type")
                    .or_else(|| params.get("fmtype"))
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(2i64);
                // 对齐 FmController / RawFmApi 默认值：offset=-1、size=20。
                let offset = param_i64(params, &["offset"], -1);
                let size = param_i64(params, &["size"], 20);
                fm::fm_songs(client, session, fm_ids, fmtype, offset, size).await
            }
            ("GET", "/fm/class") => fm::fm_class(client, session).await,
            ("GET", "/fm/image") => {
                // Dart 侧契约参数为 fmid；兼容 fm_ids
                let fm_ids = params
                    .get("fmid")
                    .or_else(|| params.get("fm_ids"))
                    .map(|s| s.as_str())
                    .unwrap_or("");
                fm::fm_image(client, session, fm_ids).await
            }

            ("GET", "/playlist/similar") => {
                // ids 为 global_collection_id，逗号分隔多个
                let ids = params.get("ids").map(|s| s.as_str()).unwrap_or("");
                playlist::playlist_similar(client, session, ids).await
            }
            ("GET", "/playlist/detail") => {
                // Dart: ids；兼容 id
                let id = params
                    .get("ids")
                    .or_else(|| params.get("id"))
                    .map(|s| s.as_str())
                    .unwrap_or("");
                playlist::playlist_info(client, session, id).await
            }
            ("GET", "/playlist/track/all") => {
                let id = params.get("id").map(|s| s.as_str()).unwrap_or("");
                let pagesize = params
                    .get("pagesize")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(30i64);
                // 酷狗接口用 begin_idx（起始下标），.NET: beginIdx = (page-1)*pageSize
                // Dart 传 page；兼容直接传 begin_idx
                let begin_idx = params
                    .get("begin_idx")
                    .and_then(|s| s.parse().ok())
                    .or_else(|| {
                        params
                            .get("page")
                            .and_then(|s| s.parse::<i64>().ok())
                            .map(|page| {
                                let p = if page < 1 { 1 } else { page };
                                (p - 1) * pagesize
                            })
                    })
                    .unwrap_or(0i64);
                playlist::playlist_tracks(client, session, id, begin_idx, pagesize).await
            }
            // 自家歌单（云歌单）全量曲目：/playlist/track/all 对已下架/无版权曲目
            // 只下发 {fileid, shield:1}，没有名称/歌手；cloudlist 接口仍保留用户
            // 收藏时的原始文件名，Dart 展示层用它按 fileid 补全置灰行（issue #6）。
            ("GET", "/playlist/track/all/new") => {
                let listid = params
                    .get("listid")
                    .or_else(|| params.get("listId"))
                    .map(|s| s.as_str())
                    .unwrap_or("");
                let page = params
                    .get("page")
                    .and_then(|s| s.parse::<i64>().ok())
                    .unwrap_or(1);
                // 对齐 PlayListController.GetTrackAllNew 默认 pagesize=30（Dart 分页显式传 200）。
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                playlist::playlist_tracks_new(client, session, listid, page, pagesize).await
            }
            ("POST", "/playlist/external/parse") => {
                // Dart body: { sourceText };兼容 body 里的 SourceText / query 传参
                let body_val: Value =
                    serde_json::from_str(body.unwrap_or("{}")).unwrap_or_default();
                let source_text = first_str(
                    &[&body_val],
                    params,
                    &["sourceText", "SourceText", "source_text"],
                )
                .unwrap_or_default();
                let result = external_playlist::parse(client, &source_text).await?;
                serde_json::to_value(result)
                    .map_err(|e| AppError::Internal(format!("序列化解析结果失败: {e}")))
            }
            ("POST", "/playlist/create") => {
                // Dart 走 query: name / type；兼容 body: name / is_pri
                let body_val: Value =
                    serde_json::from_str(body.unwrap_or("{}")).unwrap_or_default();
                let name =
                    first_str(&[&body_val], params, &["name"]).unwrap_or_else(|| "新歌单".into());
                let is_pri = first_i64(&[&body_val], params, &["is_pri", "type"]).unwrap_or(0);
                playlist::create_playlist(client, session, &name, is_pri).await
            }
            ("POST", "/playlist/add") => {
                // Dart 走 query: name / list_create_gid
                let body_val: Value =
                    serde_json::from_str(body.unwrap_or("{}")).unwrap_or_default();
                let name = first_str(&[&body_val], params, &["name"]).unwrap_or_default();
                let global_collection_id = first_str(
                    &[&body_val],
                    params,
                    &["list_create_gid", "global_collection_id"],
                )
                .unwrap_or_default();
                playlist::collect_playlist(client, session, &name, &global_collection_id).await
            }
            ("POST", "/playlist/del") => {
                // Dart 走 query: listid
                let body_val: Value =
                    serde_json::from_str(body.unwrap_or("{}")).unwrap_or_default();
                let listid =
                    first_str(&[&body_val], params, &["listid", "listId"]).unwrap_or_default();
                playlist::delete_playlist(client, session, &listid).await
            }
            ("POST", "/playlist/tracks/add") => {
                // Dart body: { listId, songs: [{ name, hash, albumId, mixSongId }] }
                let body_val: Value =
                    serde_json::from_str(body.unwrap_or("{}")).unwrap_or_default();
                let listid =
                    first_str(&[&body_val], params, &["listId", "listid"]).unwrap_or_default();
                let songs = parse_add_songs(body_val.get("songs"));
                playlist::add_tracks(client, session, &listid, &songs).await
            }
            ("POST", "/playlist/tracks/del") => {
                // Dart: query listid + fileids（逗号分隔）；兼容 body listid + file_ids 数组
                let body_val: Value =
                    serde_json::from_str(body.unwrap_or("{}")).unwrap_or_default();
                let listid =
                    first_str(&[&body_val], params, &["listid", "listId"]).unwrap_or_default();
                let file_ids = parse_file_ids(&body_val, params);
                playlist::remove_tracks(client, session, &listid, &file_ids).await
            }
            ("GET", "/sheet/collection") => {
                let position = param_i64(params, &["position"], 2);
                playlist::sheet_collection(client, session, position).await
            }
            ("GET", "/sheet/collection/detail") => {
                let collection_id = param_str(params, &["collection_id", "collectionId"], "");
                let page = param_i64(params, &["page"], 1);
                playlist::sheet_collection_detail(client, session, collection_id, page).await
            }
            ("GET", "/sheet/detail") => {
                let id = param_str(params, &["id"], "");
                let source = param_str(params, &["source"], "");
                playlist::sheet_detail(client, session, id, source).await
            }
            ("GET", "/sheet/hot") => {
                let opern_type = param_i64(params, &["opern_type", "opernType", "operntype"], 1);
                playlist::sheet_hot(client, session, opern_type).await
            }
            ("GET", "/sheet/list") => {
                let album_audio_id = param_str(params, &["album_audio_id", "albumAudioId"], "");
                let opern_type = param_i64(params, &["opern_type", "opernType", "operntype"], 0);
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                playlist::sheet_list(client, session, album_audio_id, opern_type, page, pagesize)
                    .await
            }
            ("GET", "/playlist/tags") => playlist::playlist_tags(client, session).await,
            ("GET", "/playlist/effect") => {
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                playlist::playlist_effect(client, session, page, pagesize).await
            }

            ("GET", "/artist/detail") => {
                let id = params.get("id").map(|s| s.as_str()).unwrap_or("");
                artist::artist_detail(client, session, id).await
            }
            ("POST", "/artist/honour") => {
                let id = param_str(params, &["id"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                artist::artist_honour(client, session, id, page, pagesize).await
            }
            ("GET", "/artist/lists") => {
                let musician = param_i64(params, &["musician"], 0);
                // 控制器 query 名为小写 `sextypes`，同时兼容 sexTypes。
                let sextype = param_i64(params, &["sextypes", "sexTypes", "sex_type"], 0);
                let artist_type = param_i64(params, &["type"], 0);
                let hotsize = param_i64(params, &["hotsize"], 30);
                artist::artist_lists(client, session, musician, sextype, artist_type, hotsize).await
            }
            ("GET", "/singer/list") => {
                let sextype = param_i64(params, &["sextype", "sexType"], 0);
                let artist_type = param_i64(params, &["type"], 0);
                let hotsize = param_i64(params, &["hotsize"], 200);
                artist::singer_list(client, session, sextype, artist_type, hotsize).await
            }
            ("GET", "/artist/videos") => {
                let id = param_str(params, &["id"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                let tag = param_str(params, &["tag"], "all");
                artist::artist_videos(client, session, id, page, pagesize, tag).await
            }
            ("GET", "/artist/extend") => {
                // Raw 能力（RawArtistApi.GetExtendImagesAsync）：优先 author_id，兼容 entity_id/id。
                let author_id = param_str(params, &["author_id", "entity_id", "id"], "");
                artist::artist_extend_images(client, session, author_id).await
            }
            ("GET", "/artist/audios") => {
                let id = params.get("id").map(|s| s.as_str()).unwrap_or("");
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                let pagesize = params
                    .get("pagesize")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(30i64);
                // 对齐控制器默认 sort="new"（Dart 端始终显式传 sort，行为不变）。
                let sort = param_str(params, &["sort"], "new");
                artist::artist_audios(client, session, id, page, pagesize, sort).await
            }
            ("GET", "/artist/albums") => {
                // 上游 Dart artistAlbums(id, page, pageSize, sort: 'new')
                let id = params.get("id").map(|s| s.as_str()).unwrap_or("");
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                let pagesize = params
                    .get("pagesize")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(30i64);
                let sort = params.get("sort").map(|s| s.as_str()).unwrap_or("new");
                artist::artist_albums(client, session, id, page, pagesize, sort).await
            }
            ("POST", "/artist/follow") => {
                let id = param_str(params, &["id"], "");
                artist::follow_singer(client, session, id).await
            }
            ("POST", "/artist/unfollow") => {
                let id = param_str(params, &["id"], "");
                artist::unfollow_singer(client, session, id).await
            }
            ("POST", "/artist/follow/newsongs") => {
                let last_album_id = param_i64(params, &["last_album_id", "lastAlbumId"], 0);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                let opt_sort = param_i64(params, &["opt_sort", "optSort"], 1);
                artist::artist_follow_newsongs(client, session, last_album_id, pagesize, opt_sort)
                    .await
            }

            // ===== 媒体目录（MediaCatalogController）=====
            ("GET", "/video/detail") => {
                let id = param_str(params, &["id", "ids"], "");
                media_catalog::video_detail(client, session, id).await
            }
            ("GET", "/longaudio/album/detail") => {
                let album_ids = param_str(params, &["album_id", "album_ids", "id"], "");
                media_catalog::longaudio_album_detail(client, session, album_ids).await
            }
            ("GET", "/longaudio/album/audios") => {
                let album_id = param_str(params, &["album_id", "album_ids", "id"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                media_catalog::longaudio_album_audios(client, session, album_id, page, pagesize)
                    .await
            }
            ("GET", "/longaudio/daily/recommend") => {
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                media_catalog::longaudio_daily_recommend(client, session, page, pagesize).await
            }
            ("GET", "/longaudio/rank/recommend") => {
                media_catalog::longaudio_rank_recommend(client, session).await
            }
            ("GET", "/longaudio/vip/recommend") => {
                media_catalog::longaudio_vip_recommend(client, session).await
            }
            ("GET", "/longaudio/week/recommend") => {
                media_catalog::longaudio_week_recommend(client, session).await
            }
            ("GET", "/ip") => {
                let id = param_str(params, &["id", "ip_id", "ipId"], "");
                let ty = param_str(params, &["type", "ty"], "audios");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                media_catalog::ip_resources(client, session, id, ty, page, pagesize).await
            }
            ("GET", "/ip/detail") => {
                let ids = param_str(params, &["id", "ids"], "");
                media_catalog::ip_detail(client, session, ids).await
            }
            ("GET", "/ip/playlist") => {
                let id = param_str(params, &["id", "ip_id", "ipId"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                media_catalog::ip_playlist(client, session, id, page, pagesize).await
            }
            ("GET", "/ip/zone") => media_catalog::ip_zone(client, session).await,
            ("GET", "/ip/zone/home") => {
                let id = param_str(params, &["id"], "");
                media_catalog::ip_zone_home(client, session, id).await
            }
            ("GET", "/scene/lists") => media_catalog::scene_lists(client, session).await,
            ("GET", "/scene/audio/list") => {
                let scene_id = param_str(params, &["id", "scene_id", "sceneId"], "");
                let module_id = param_str(params, &["module_id", "moduleId"], "");
                let tag = param_str(params, &["tag", "tag_id", "tagId"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                media_catalog::scene_audios(
                    client, session, scene_id, module_id, tag, page, pagesize,
                )
                .await
            }
            ("GET", "/scene/collection/list") => {
                let tag_id = param_str(params, &["tag_id", "tagId"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                media_catalog::scene_collections(client, session, tag_id, page, pagesize).await
            }
            ("GET", "/scene/lists/v2") => {
                let scene_id = param_str(params, &["id", "scene_id", "sceneId"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                let sort = param_str(params, &["sort"], "rec");
                media_catalog::scene_lists_v2(client, session, scene_id, page, pagesize, sort).await
            }
            ("GET", "/scene/module") => {
                let scene_id = param_str(params, &["id", "scene_id", "sceneId"], "");
                media_catalog::scene_module(client, session, scene_id).await
            }
            ("GET", "/scene/module/info") => {
                let scene_id = param_str(params, &["id", "scene_id", "sceneId"], "");
                let module_id = param_str(params, &["module_id", "moduleId"], "");
                media_catalog::scene_module_info(client, session, scene_id, module_id).await
            }
            ("GET", "/scene/music") => {
                let scene_id = param_str(params, &["id", "scene_id", "sceneId"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                media_catalog::scene_music(client, session, scene_id, page, pagesize).await
            }
            ("GET", "/scene/video/list") => {
                let tag_id = param_str(params, &["tag_id", "tagId"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                media_catalog::scene_videos(client, session, tag_id, page, pagesize).await
            }
            ("GET", "/theme/music") => {
                let ids = param_str(params, &["ids", "id"], "");
                media_catalog::theme_music(client, session, ids).await
            }
            ("GET", "/theme/playlist") => media_catalog::theme_playlists(client, session).await,
            ("GET", "/theme/music/detail") => {
                let id = param_str(params, &["id"], "");
                media_catalog::theme_music_detail(client, session, id).await
            }
            ("GET", "/theme/playlist/track") => {
                let theme_id = param_str(params, &["theme_id", "themeId", "id"], "");
                media_catalog::theme_playlist_track(client, session, theme_id).await
            }

            ("GET", "/comment/music") => {
                let mixsongid = params.get("mixsongid").map(|s| s.as_str()).unwrap_or("");
                let page = params
                    .get("page")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                // 对齐 CommentController.GetMusicComments 默认 pagesize=30。
                let pagesize = params
                    .get("pagesize")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(30i64);
                let show_classify = params
                    .get("show_classify")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                let show_hotword_list = params
                    .get("show_hotword_list")
                    .and_then(|s| s.parse().ok())
                    .unwrap_or(1i64);
                comment::music_comments(
                    client,
                    session,
                    mixsongid,
                    page,
                    pagesize,
                    show_classify,
                    show_hotword_list,
                )
                .await
            }

            ("GET", "/comment/playlist") => {
                let id = param_str(params, &["id"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize"], 30);
                let show_classify = param_i64(params, &["show_classify"], 1);
                let show_hotword_list = param_i64(params, &["show_hotword_list"], 1);
                comment::playlist_comments(
                    client,
                    session,
                    id,
                    page,
                    pagesize,
                    show_classify,
                    show_hotword_list,
                )
                .await
            }
            ("GET", "/comment/album") => {
                let id = param_str(params, &["id"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize"], 30);
                let show_classify = param_i64(params, &["show_classify"], 1);
                let show_hotword_list = param_i64(params, &["show_hotword_list"], 1);
                comment::album_comments(
                    client,
                    session,
                    id,
                    page,
                    pagesize,
                    show_classify,
                    show_hotword_list,
                )
                .await
            }
            ("GET", "/comment/count") => {
                let hash = param_opt_str(params, &["hash"]);
                let special_id = param_opt_str(params, &["special_id", "specialId"]);
                comment::comment_count(client, session, hash, special_id).await
            }
            ("GET", "/comment/floor") => {
                let p = comment::FloorCommentsParams {
                    special_id: param_opt_str(params, &["special_id", "specialId"]),
                    tid: param_str(params, &["tid"], ""),
                    mixsongid: param_opt_str(params, &["mixsongid"]),
                    resource_type: param_str(params, &["resource_type"], "song"),
                    page: param_i64(params, &["page"], 1),
                    pagesize: param_i64(params, &["pagesize"], 30),
                    show_classify: param_i64(params, &["show_classify"], 1),
                    show_hotword_list: param_i64(params, &["show_hotword_list"], 1),
                    code: param_opt_str(params, &["code"]),
                };
                comment::floor_comments(client, session, &p).await
            }
            ("GET", "/comment/music/classify") => {
                let mixsongid = param_str(params, &["mixsongid"], "");
                let type_id = param_str(params, &["type_id", "typeId"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize"], 30);
                let sort = param_i64(params, &["sort"], 1);
                comment::music_comment_classify(
                    client, session, mixsongid, type_id, page, pagesize, sort,
                )
                .await
            }
            ("GET", "/comment/music/hotword") => {
                let mixsongid = param_str(params, &["mixsongid"], "");
                let hot_word = param_str(params, &["hot_word", "hotWord"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize"], 30);
                comment::music_comment_hotword(client, session, mixsongid, hot_word, page, pagesize)
                    .await
            }
            ("GET", "/comment/music/main") => {
                let mixsongid = param_str(params, &["mixsongid"], "");
                let hash = param_opt_str(params, &["hash"]);
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize"], 20);
                let show_classify = param_i64(params, &["show_classify"], 1);
                let show_hotword_list = param_i64(params, &["show_hotword_list"], 1);
                let code = param_opt_str(params, &["code"]);
                comment::music_main_comments(
                    client,
                    session,
                    mixsongid,
                    hash,
                    page,
                    pagesize,
                    show_classify,
                    show_hotword_list,
                    code,
                )
                .await
            }
            ("GET", "/comment/music/topliked") => {
                let mixsongid = param_str(params, &["mixsongid"], "");
                let childrenid = param_opt_non_empty(params, &["childrenid", "special_id"]);
                let hash = param_opt_str(params, &["hash"]);
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize"], 20);
                let code = param_opt_str(params, &["code"]);
                comment::music_topliked_comments(
                    client, session, mixsongid, childrenid, hash, page, pagesize, code,
                )
                .await
            }
            ("GET", "/comment/music/newest") => {
                let mixsongid = param_str(params, &["mixsongid"], "");
                let childrenid = param_opt_non_empty(params, &["childrenid", "special_id"]);
                let hash = param_opt_str(params, &["hash"]);
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize"], 20);
                let code = param_opt_str(params, &["code"]);
                comment::music_newest_comments(
                    client, session, mixsongid, childrenid, hash, page, pagesize, code,
                )
                .await
            }
            ("POST", "/comment/music/send") => {
                let mixsongid = param_str(params, &["mixsongid", "mix_song_id"], "");
                let special_id = param_opt_str(params, &["special_id", "childrenid"]);
                let content = param_str(params, &["content"], "");
                let name = param_opt_str(params, &["name", "song_name"]);
                let code = param_opt_str(params, &["code"]);
                comment::send_music_comment(
                    client, session, mixsongid, special_id, content, name, code,
                )
                .await
            }
            ("POST", "/comment/reply") => {
                let mixsongid = param_str(params, &["mixsongid"], "");
                let special_id = param_opt_str(params, &["special_id", "childrenid"]);
                let tid = param_str(params, &["tid"], "");
                let content = param_str(params, &["content"], "");
                let pid = param_opt_str(params, &["pid"]);
                let reply_user_name = param_opt_str(params, &["reply_user_name"]);
                let reply_content = param_opt_str(params, &["reply_content"]);
                let name = param_opt_str(params, &["name"]);
                let code = param_opt_str(params, &["code"]);
                comment::send_floor_reply(
                    client,
                    session,
                    mixsongid,
                    special_id,
                    tid,
                    content,
                    pid,
                    reply_user_name,
                    reply_content,
                    name,
                    code,
                )
                .await
            }
            ("POST", "/comment/delete") => {
                let mixsongid = param_str(params, &["mixsongid"], "");
                let special_id = param_opt_str(params, &["special_id", "childrenid"]);
                let comment_id = param_str(params, &["cid", "comment_id"], "");
                let tid = param_opt_str(params, &["tid"]);
                let code = param_opt_str(params, &["code"]);
                comment::delete_comment(
                    client, session, mixsongid, special_id, comment_id, tid, code,
                )
                .await
            }

            ("GET", "/user/vip/detail") => user::user_vip_detail(client, session).await,
            ("GET", "/youth/month/vip/record") => youth::month_vip_record(client, session).await,
            ("GET", "/youth/day/vip") => youth::receive_one_day_vip(client, session).await,
            ("GET", "/youth/day/vip/upgrade") => youth::upgrade_vip(client, session).await,
            ("GET", "/youth/channel/all") => {
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                youth::channel_all(client, session, page, pagesize).await
            }
            ("GET", "/youth/channel/amway") => {
                let global_collection_id =
                    param_str(params, &["global_collection_id", "globalCollectionId"], "");
                youth::channel_amway(client, session, global_collection_id).await
            }
            ("POST", "/youth/channel/detail") => {
                let global_collection_ids = param_str(
                    params,
                    &[
                        "global_collection_id",
                        "global_collection_ids",
                        "globalCollectionId",
                        "globalCollectionIds",
                    ],
                    "",
                );
                youth::channel_detail(client, session, global_collection_ids).await
            }
            ("POST", "/youth/channel/similar") => {
                let channel_id = param_str(params, &["channel_id", "channelId"], "");
                youth::channel_similar(client, session, channel_id).await
            }
            ("GET", "/youth/channel/song") => {
                let global_collection_id =
                    param_str(params, &["global_collection_id", "globalCollectionId"], "");
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                youth::channel_songs(client, session, global_collection_id, page, pagesize).await
            }
            ("GET", "/youth/channel/song/detail") => {
                let global_collection_id =
                    param_str(params, &["global_collection_id", "globalCollectionId"], "");
                let fileid = param_str(params, &["fileid", "file_id", "fileId"], "");
                youth::channel_song_detail(client, session, global_collection_id, fileid).await
            }
            ("POST", "/youth/channel/sub") => {
                let global_collection_id =
                    param_str(params, &["global_collection_id", "globalCollectionId"], "");
                // 控制器参数 `t`：1 订阅（默认），0 取消订阅；兼容 type/subscribe 写法。
                let subscribe = if params.contains_key("t") {
                    param_i64(params, &["t"], 1) != 0
                } else if params.contains_key("type") {
                    param_i64(params, &["type"], 1) != 0
                } else {
                    param_bool(params, &["subscribe"], true)
                };
                youth::channel_subscription(client, session, global_collection_id, subscribe).await
            }
            ("GET", "/youth/dynamic") => youth::dynamic(client, session).await,
            ("GET", "/youth/dynamic/recent") => youth::dynamic_recent(client, session).await,
            ("POST", "/youth/listen/song") => {
                // 控制器默认 mixsongid = 666075191。
                let mixsongid = param_i64(
                    params,
                    &["mixsongid", "mix_song_id", "mixSongId"],
                    666_075_191,
                );
                youth::report_listen_song(client, session, mixsongid).await
            }
            ("GET", "/youth/union/vip") => youth::union_vip(client, session).await,
            ("GET", "/youth/user/song") => {
                let userid = param_opt_str(params, &["userid", "user_id", "userId"]);
                let page = param_i64(params, &["page"], 1);
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                let list_type = param_i64(params, &["type", "list_type"], 0);
                youth::user_songs(client, session, userid, page, pagesize, list_type).await
            }
            ("POST", "/youth/vip") => youth::report_vip_ad_play(client, session).await,

            ("POST", "/listen/timeadd") => report::listen_time_add(client, session, params).await,
            ("POST", "/playhistory/upload") => {
                let mix_song_id = param_i64(
                    params,
                    &["mxid", "mixsongid", "mixSongId", "mix_song_id"],
                    0,
                );
                if mix_song_id <= 0 {
                    return Err(AppError::Validation(
                        "playhistory/upload 需要有效的 mxid".into(),
                    ));
                }
                let timestamp = param_opt_i64(params, &["time", "ot", "timestamp"]);
                let play_count = param_i64(params, &["pc", "play_count", "playCount"], 1);
                report::upload_play_history(client, session, mix_song_id, timestamp, play_count)
                    .await
            }
            ("POST", "/lastest/songs/listen") | ("POST", "/latest/songs/listen") => {
                let pagesize = param_i64(params, &["pagesize", "page_size"], 30);
                report::latest_songs(client, session, pagesize).await
            }
            ("GET", "/youth/playhistory") => {
                let bp = param_opt_str(params, &["bp"]);
                let device_type = param_i64(params, &["type", "device_type"], 1);
                report::youth_play_history(client, session, bp, device_type).await
            }
            ("POST", "/youth/playhistory/upload") => {
                let mxid = param_i64(
                    params,
                    &["mxid", "mixsongid", "mix_song_id", "mixSongId"],
                    0,
                );
                let ot = param_opt_i64(params, &["ot", "time", "operated_at"]);
                let pc = param_i64(params, &["pc", "play_count", "playCount"], 1);
                let op = param_i64(params, &["op", "operation"], 1);
                let device_type = param_i64(params, &["type", "device_type"], 1);
                report::upload_youth_play_history_single(
                    client,
                    session,
                    mxid,
                    ot,
                    pc,
                    op,
                    device_type,
                    // 起播新增对齐 .NET immediate upload（status 成功即接受）；
                    // 墓碑删除要求逐条确认，避免误报删除成功。
                    op != 1,
                )
                .await
            }
            ("GET", "/youth/listen/rank") => {
                let list_type = param_i64(params, &["type", "list_type"], 0);
                report::youth_listen_rank(client, session, list_type).await
            }
            ("GET", "/youth/listen/rank/total") => {
                report::youth_listen_rank_total(client, session).await
            }
            ("POST", "/user/listen/report") => {
                let event = param_str(params, &["event"], "");
                let mixsongid = param_i64(params, &["mixsongid", "mix_song_id", "mixSongId"], 0);
                let duration = param_opt_i64(params, &["duration", "duration_ms", "durationMs"]);
                let state = param_opt_str(params, &["state"]).unwrap_or("完整播放");
                report::report_listen_event(client, session, event, mixsongid, duration, state)
                    .await
            }

            _ => Err(AppError::Other(format!(
                "Unknown route: {} {}",
                method, path
            ))),
        }
    }
}

/// 读取字符串参数，按 keys 顺序取第一个存在的键；缺省返回 `default`。
fn param_str<'a>(params: &'a HashMap<String, String>, keys: &[&str], default: &'a str) -> &'a str {
    keys.iter()
        .find_map(|key| params.get(*key))
        .map(String::as_str)
        .unwrap_or(default)
}

/// 读取可选字符串参数，按 keys 顺序取第一个存在的键；缺省或空串返回 `None`。
fn param_opt_str<'a>(params: &'a HashMap<String, String>, keys: &[&str]) -> Option<&'a str> {
    keys.iter()
        .find_map(|key| params.get(*key))
        .map(String::as_str)
        .filter(|s| !s.is_empty())
}

/// 读取可选的非空白字符串参数，按 keys 顺序取第一个 trim 后非空的键。
fn param_opt_non_empty<'a>(params: &'a HashMap<String, String>, keys: &[&str]) -> Option<&'a str> {
    keys.iter()
        .filter_map(|key| params.get(*key))
        .map(String::as_str)
        .find(|s| !s.trim().is_empty())
}

/// 读取整数参数，按 keys 顺序取第一个可解析的键；缺省或解析失败返回 `default`。
fn param_i64(params: &HashMap<String, String>, keys: &[&str], default: i64) -> i64 {
    param_opt_i64(params, keys).unwrap_or(default)
}

/// 读取可选整数参数，按 keys 顺序取第一个可解析的键。
fn param_opt_i64(params: &HashMap<String, String>, keys: &[&str]) -> Option<i64> {
    keys.iter()
        .find_map(|key| params.get(*key).and_then(|s| s.parse::<i64>().ok()))
}

/// 读取布尔参数：`1`/`true`/`yes`/`on`（不区分大小写）视为真，其余视为假；
/// 缺省返回 `default`。
fn param_bool(params: &HashMap<String, String>, keys: &[&str], default: bool) -> bool {
    keys.iter()
        .find_map(|key| params.get(*key))
        .map(|s| {
            matches!(
                s.trim().to_ascii_lowercase().as_str(),
                "1" | "true" | "yes" | "on"
            )
        })
        .unwrap_or(default)
}

fn first_str(bodies: &[&Value], params: &HashMap<String, String>, keys: &[&str]) -> Option<String> {
    for key in keys {
        for body in bodies {
            if let Some(v) = body.get(*key) {
                if let Some(s) = v.as_str() {
                    if !s.is_empty() {
                        return Some(s.to_string());
                    }
                }
                if let Some(n) = v.as_i64() {
                    return Some(n.to_string());
                }
                if let Some(n) = v.as_u64() {
                    return Some(n.to_string());
                }
            }
        }
        if let Some(s) = params.get(*key) {
            if !s.is_empty() {
                return Some(s.clone());
            }
        }
    }
    None
}

fn first_i64(bodies: &[&Value], params: &HashMap<String, String>, keys: &[&str]) -> Option<i64> {
    for key in keys {
        for body in bodies {
            if let Some(v) = body.get(*key) {
                if let Some(n) = v.as_i64() {
                    return Some(n);
                }
                if let Some(s) = v.as_str() {
                    if let Ok(n) = s.parse::<i64>() {
                        return Some(n);
                    }
                }
            }
        }
        if let Some(s) = params.get(*key) {
            if let Ok(n) = s.parse::<i64>() {
                return Some(n);
            }
        }
    }
    None
}

/// 兼容 Dart camelCase payload 与 Rust snake_case 字段。
fn parse_add_songs(raw: Option<&Value>) -> Vec<playlist::AddSongItem> {
    let Some(arr) = raw.and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    arr.iter()
        .filter_map(|item| {
            let name = item
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            let hash = item
                .get("hash")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            if name.is_empty() || hash.is_empty() {
                return None;
            }
            let album_id = item
                .get("albumId")
                .or_else(|| item.get("album_id"))
                .map(value_to_string)
                .unwrap_or_default();
            let mix_song_id = item
                .get("mixSongId")
                .or_else(|| item.get("mixsongid"))
                .or_else(|| item.get("mix_song_id"))
                .map(value_to_string)
                .unwrap_or_default();
            Some(playlist::AddSongItem {
                name,
                hash,
                album_id,
                mix_song_id,
            })
        })
        .collect()
}

fn parse_file_ids(body: &Value, params: &HashMap<String, String>) -> Vec<i64> {
    if let Some(arr) = body
        .get("file_ids")
        .or_else(|| body.get("fileids"))
        .and_then(|v| v.as_array())
    {
        return arr
            .iter()
            .filter_map(|v| {
                v.as_i64()
                    .or_else(|| v.as_str().and_then(|s| s.parse().ok()))
            })
            .collect();
    }
    let raw = params
        .get("fileids")
        .or_else(|| params.get("file_ids"))
        .cloned()
        .or_else(|| {
            body.get("fileids")
                .or_else(|| body.get("file_ids"))
                .and_then(|v| v.as_str().map(|s| s.to_string()))
        })
        .unwrap_or_default();
    raw.split(',')
        .filter_map(|s| s.trim().parse::<i64>().ok())
        .collect()
}

fn value_to_string(v: &Value) -> String {
    if let Some(s) = v.as_str() {
        return s.to_string();
    }
    if let Some(n) = v.as_i64() {
        return n.to_string();
    }
    if let Some(n) = v.as_u64() {
        return n.to_string();
    }
    String::new()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn param_opt_non_empty_skips_blank_aliases() {
        let empty_first = HashMap::from([
            ("childrenid".to_string(), String::new()),
            ("special_id".to_string(), "  POOL-42  ".to_string()),
        ]);
        assert_eq!(
            param_opt_non_empty(&empty_first, &["childrenid", "special_id"]),
            Some("  POOL-42  ")
        );

        let blank_first = HashMap::from([
            ("childrenid".to_string(), "   ".to_string()),
            ("special_id".to_string(), "POOL-7".to_string()),
        ]);
        assert_eq!(
            param_opt_non_empty(&blank_first, &["childrenid", "special_id"]),
            Some("POOL-7")
        );

        let all_blank = HashMap::from([("childrenid".to_string(), "  ".to_string())]);
        assert_eq!(
            param_opt_non_empty(&all_blank, &["childrenid", "special_id"]),
            None
        );
    }

    #[test]
    fn session_invalid_detection() {
        // 实测形态：/song/url 用失效 token
        assert!(KugouEngine::is_session_invalid_response(&json!({
            "errcode": 20028, "error": "本次请求需要验证", "status": 0
        })));
        // 实测形态：/user/playlist 用失效 token
        assert!(KugouEngine::is_session_invalid_response(&json!({
            "error_code": 20017, "status": 0
        })));
        // 成功响应不应误判
        assert!(!KugouEngine::is_session_invalid_response(&json!({
            "status": 1, "error_code": 0, "url": "https://example.com/a.mp3"
        })));
        // 非登录类错误码不应触发刷新
        assert!(!KugouEngine::is_session_invalid_response(&json!({
            "status": 0, "error_code": 9001, "err": "缺参"
        })));
        // 缺 status 或 status 非 0 不应触发
        assert!(!KugouEngine::is_session_invalid_response(&json!({
            "error_code": 20017
        })));
        assert!(!KugouEngine::is_session_invalid_response(&json!({
            "status": 2, "error_code": 20017
        })));
        // 无错误码时不应触发
        assert!(!KugouEngine::is_session_invalid_response(&json!({
            "status": 0, "msg": "服务内部错误"
        })));
    }

    fn temp_session_dir(tag: &str) -> std::path::PathBuf {
        let nonce = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let dir = std::env::temp_dir().join(format!(
            "kugou_engine_{tag}_{}_{}",
            std::process::id(),
            nonce
        ));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn rejected_refresh_envelope_is_not_persisted_or_retried() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        let dir = temp_session_dir("rejected_refresh");
        let engine = rt.block_on(KugouEngine::new(dir.to_string_lossy().to_string()));
        engine.set_session_fields("1001", "old-token", "old-t1");

        // 业务失败信封、成功状态但带错误码、缺 token、userid=0：都不是有效刷新，
        // persist_login 必须返回 None 且不得改掉旧会话（旧实现返回旧会话，
        // 调用方据此把它当“刷新成功”再用旧 token 重放一次）。
        for resp in [
            json!({"status": 0, "error_code": 20018, "error": "登录已过期"}),
            json!({"status": 0, "errcode": 20028, "error": "本次请求需要验证"}),
            json!({"status": 1, "error_code": 20018, "userid": "1001", "token": "bad"}),
            json!({"status": 1, "userid": "1001"}),
            json!({"status": 1, "userid": "0", "token": "bad"}),
            json!({"status": 1, "userid": "1001", "token": ""}),
        ] {
            assert!(
                engine.persist_login(&resp).is_none(),
                "无效刷新响应必须判失败: {resp}"
            );
            let current = engine.session_snapshot();
            assert_eq!(current.userid, "1001");
            assert_eq!(current.token, "old-token");
            assert_eq!(current.t1, "old-t1");
        }
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn valid_refresh_updates_memory_and_persisted_session() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        let dir = temp_session_dir("valid_refresh");
        let engine = rt.block_on(KugouEngine::new(dir.to_string_lossy().to_string()));
        engine.set_session_fields("1001", "old-token", "old-t1");

        let refreshed = engine.persist_login(&json!({
            "status": 1,
            "error_code": 0,
            "userid": 1001,
            "token": "new-token",
            "vip_type": 1,
            "vip_token": "new-vip-token",
            "t1": "new-t1"
        }));
        let refreshed = refreshed.expect("成功信封且带凭证必须更新会话");
        assert_eq!(refreshed.userid, "1001");
        assert_eq!(refreshed.token, "new-token");
        assert_eq!(refreshed.vip_token, "new-vip-token");
        assert_eq!(refreshed.t1, "new-t1");

        // 换一个引擎实例从同一目录加载，确认新 token 已写盘（冷启动可复用）。
        let reloaded = rt.block_on(KugouEngine::new(dir.to_string_lossy().to_string()));
        let loaded = reloaded.session_snapshot();
        assert_eq!(loaded.token, "new-token");
        assert_eq!(loaded.t1, "new-t1");
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn concurrent_refresh_detection_only_reacts_to_credentials() {
        let before = KgSession {
            userid: "1001".into(),
            token: "old".into(),
            ..KgSession::default()
        };
        let same = KgSession {
            vip_type: "2".into(),
            t1: "other-t1".into(),
            ..before.clone()
        };
        assert!(!KugouEngine::session_credentials_changed(&before, &same));
        let new_token = KgSession {
            token: "new".into(),
            ..before.clone()
        };
        assert!(KugouEngine::session_credentials_changed(
            &before, &new_token
        ));
        let other_user = KgSession {
            userid: "1002".into(),
            ..before.clone()
        };
        assert!(KugouEngine::session_credentials_changed(
            &before,
            &other_user
        ));
    }

    #[test]
    fn login_auth_update_accepts_qr_status_and_is_vip_fallback() {
        // 二维码轮询成功态：data.status=4 提升为根 status，且携带 userid/token。
        let qr = LoginAuthUpdate::from_response(&json!({
            "status": 4,
            "userid": 10086,
            "token": "qr-token",
            "t1": "qr-t1"
        }))
        .expect("二维码成功态应可写入会话");
        assert_eq!(qr.userid, "10086");
        assert_eq!(qr.token, "qr-token");
        assert_eq!(qr.t1, "qr-t1");
        assert_eq!(qr.vip_type, "0");

        // 等待扫码/待确认等中间态不会被误判成功。
        assert!(LoginAuthUpdate::from_response(&json!({"status": 2})).is_none());
        assert!(LoginAuthUpdate::from_response(&json!({"status": 4})).is_none());

        // 刷新 token 响应用 is_vip 字段表示 VIP 类型（.NET RefreshTokenResponse.HasVip）。
        let refreshed = LoginAuthUpdate::from_response(&json!({
            "status": 1,
            "userid": "10086",
            "token": "new-token",
            "is_vip": 1
        }))
        .expect("刷新成功应可写入会话");
        assert_eq!(refreshed.vip_type, "1");
    }

    #[test]
    fn login_userid_param_accepts_camel_case_and_legacy_lowercase() {
        // 前端（含多账号二次登录）按上游契约传 camelCase userId。
        let params = HashMap::from([("userId".to_string(), "1002".to_string())]);
        assert_eq!(KugouEngine::login_userid_param(&params), Some("1002"));

        // 旧调用方 / 其他端可能仍用小写 userid。
        let params = HashMap::from([("userid".to_string(), "1003".to_string())]);
        assert_eq!(KugouEngine::login_userid_param(&params), Some("1003"));

        // 两者同时存在时优先 camelCase。
        let params = HashMap::from([
            ("userId".to_string(), "1002".to_string()),
            ("userid".to_string(), "1003".to_string()),
        ]);
        assert_eq!(KugouEngine::login_userid_param(&params), Some("1002"));

        assert_eq!(KugouEngine::login_userid_param(&HashMap::new()), None);
    }

    #[test]
    fn merge_request_params_puts_body_values_into_params() {
        // Dart 的 /login/cellphone 把 userId 放在 body 里，handler 从 params 读。
        let params = KugouEngine::merge_request_params(
            "",
            Some(r#"{"mobile":"13800138000","code":"123456","userId":"1002"}"#),
        );
        assert_eq!(params.get("userId").map(String::as_str), Some("1002"));
        assert_eq!(
            params.get("mobile").map(String::as_str),
            Some("13800138000")
        );

        // query 优先，body 里的同名键不覆盖。
        let params = KugouEngine::merge_request_params(
            r#"{"mobile":"query-mobile"}"#,
            Some(r#"{"mobile":"body-mobile"}"#),
        );
        assert_eq!(
            params.get("mobile").map(String::as_str),
            Some("query-mobile")
        );

        // 非字符串 body 值会转成字符串，handler 统一按 &str 读取。
        let params = KugouEngine::merge_request_params("", Some(r#"{"userid":1002}"#));
        assert_eq!(params.get("userid").map(String::as_str), Some("1002"));

        // 空 / 非法 body 不应 panic。
        assert!(KugouEngine::merge_request_params("", Some("not-json")).is_empty());
        assert!(KugouEngine::merge_request_params("", None).is_empty());
    }

    /// 联网探针：实测 /fm/recommend 与 /fm/songs 的真实返回结构。
    /// 仅手动运行：`cargo test --lib fm_live_probe -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn fm_live_probe() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        rt.block_on(async {
            let dir = std::env::temp_dir().join("fm_probe_session");
            std::fs::create_dir_all(&dir).unwrap();
            // 可选：通过 KG_SESSION_FILE 指定登录会话文件（复制到临时目录，不回写、不打印内容）
            if let Ok(path) = std::env::var("KG_SESSION_FILE") {
                let src = std::path::PathBuf::from(path);
                if src.exists() {
                    std::fs::copy(src, dir.join("kg_session.json")).unwrap();
                }
            }
            let engine = KugouEngine::new(dir.to_string_lossy().to_string()).await;

            let rec = engine
                .request("GET", "/fm/recommend", "{}", None)
                .await
                .expect("fm/recommend failed");
            let rec_v: serde_json::Value = serde_json::from_str(&rec).unwrap();
            println!(
                "== /fm/recommend 顶层键: {:?}",
                rec_v.as_object().map(|m| m.keys().collect::<Vec<_>>())
            );

            // 递归收集带 fmid 的对象作为电台候选
            fn collect_stations(v: &serde_json::Value, out: &mut Vec<serde_json::Value>) {
                match v {
                    serde_json::Value::Object(map) => {
                        if map.contains_key("fmid") {
                            out.push(v.clone());
                        }
                        for child in map.values() {
                            collect_stations(child, out);
                        }
                    }
                    serde_json::Value::Array(list) => {
                        for child in list {
                            collect_stations(child, out);
                        }
                    }
                    _ => {}
                }
            }
            let mut stations = Vec::new();
            collect_stations(&rec_v, &mut stations);
            println!("== 推荐电台数量: {}", stations.len());
            for s in stations.iter().take(3) {
                println!(
                    "== 电台: fmid={:?} fmname={:?} fmtype={:?} rcmdlist长度={:?}",
                    s.get("fmid"),
                    s.get("fmname"),
                    s.get("fmtype").or_else(|| s.get("type")),
                    s.get("rcmdlist")
                        .and_then(|l| l.as_array())
                        .map(|a| a.len())
                );
            }
            assert!(!stations.is_empty(), "推荐电台为空，结构可能变化");

            #[allow(dead_code)]
            fn count_songs(v: &serde_json::Value) -> (usize, Option<Vec<String>>) {
                match v {
                    serde_json::Value::Object(map) => {
                        if map.contains_key("hash") {
                            return (1, Some(map.keys().cloned().collect::<Vec<_>>()));
                        }
                        let mut total = 0;
                        let mut keys = None;
                        for child in map.values() {
                            let (n, k) = count_songs(child);
                            total += n;
                            keys = keys.or(k);
                        }
                        (total, keys)
                    }
                    serde_json::Value::Array(list) => {
                        let mut total = 0;
                        let mut keys = None;
                        for child in list {
                            let (n, k) = count_songs(child);
                            total += n;
                            keys = keys.or(k);
                        }
                        (total, keys)
                    }
                    _ => (0, None),
                }
            }

            // 对照实验：引擎路径不同 size 多次调用（FM 为随机歌单，需排除偶发性）
            let station = &stations[0];
            let fmid = station["fmid"].as_str().unwrap_or_default().to_string();
            let fmtype = station
                .get("fmtype")
                .or_else(|| station.get("type"))
                .and_then(|t| t.as_i64())
                .unwrap_or(2);
            fn count_songs_only(v: &serde_json::Value) -> usize {
                match v {
                    serde_json::Value::Object(map) => {
                        if map.contains_key("hash") {
                            return 1;
                        }
                        map.values().map(count_songs_only).sum()
                    }
                    serde_json::Value::Array(list) => list.iter().map(count_songs_only).sum(),
                    _ => 0,
                }
            }
            let mut max_count = 0usize;
            // 引擎完整链路（Dart 契约参数；值须为字符串，与 rust_api_client 的编码一致）
            for _ in 0..2 {
                let query = format!(
                    r#"{{"fmid":"{}","type":"{}","offset":"-1","size":"20"}}"#,
                    fmid, fmtype
                );
                let songs = engine
                    .request("GET", "/fm/songs", &query, None)
                    .await
                    .expect("fm/songs failed");
                let songs_v: serde_json::Value = serde_json::from_str(&songs).unwrap();
                let n = count_songs_only(&songs_v);
                println!("== /fm/songs size=20 => 歌曲数 {}", n);
                max_count = max_count.max(n);
            }
            assert!(
                max_count > 1,
                "电台歌曲应多于 1 首，实际最多 {} 首",
                max_count
            );

            // /fm/class：分类电台分组
            let class = engine
                .request("GET", "/fm/class", "{}", None)
                .await
                .expect("fm/class failed");
            let class_v: serde_json::Value = serde_json::from_str(&class).unwrap();
            let mut class_stations = Vec::new();
            collect_stations(&class_v, &mut class_stations);
            println!("== /fm/class 分类电台数量: {}", class_stations.len());

            // /fm/image（Dart 契约参数 fmid）
            let img_query = format!(r#"{{"fmid":"{}"}}"#, fmid);
            let img = engine
                .request("GET", "/fm/image", &img_query, None)
                .await
                .expect("fm/image failed");
            let img_v: serde_json::Value = serde_json::from_str(&img).unwrap();
            println!(
                "== /fm/image 返回: {}",
                &img_v.to_string()[..img_v.to_string().len().min(300)]
            );
        });
    }
}
