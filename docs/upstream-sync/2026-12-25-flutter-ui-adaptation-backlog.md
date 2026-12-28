# Flutter UI 适配清单（.NET 协议全量对齐后续任务）

> 日期：2026-12-25  
> 代码基线：`feat/lyric-browse-android-widget` 分支 `204733dc`（`feat(upstream): 对齐 .NET Raw/WebApi 全量接口并补齐 Flutter API 层`）  
> 关联文档：[2026-12-24-dotnet-rust-protocol-gap-audit.md](./2026-12-24-dotnet-rust-protocol-gap-audit.md)  
> 用途：Rust 协议层与 Dart `MusicApi` 已补齐全部接口，本文档列出后续可在 Flutter 侧适配的 UI 功能、可复用接口、涉及文件与验收要点，供后续开发直接领取任务。

---

## 0. 现状速览

- **Rust 服务层**：.NET Raw API 159 条路径全部覆盖（`/openapi/v1/ip/{normalizedType}` 为占位符命名等价）。`media_catalog.rs`、`register.rs` 已启用；新增 `cscc.rs`。
- **Rust engine 路由**：170 条路由分支，覆盖 .NET WebApi 155/157（仅排除 `/mobile/app/versions`、`/mobile/app/versions/latest` 两条 WebApi 宿主 EF Core 本地数据库接口，不走酷狗上游）。
- **Flutter `MusicApi`**：新增 101 个方法（4 个新 mixin：`_MusicApiMedia/Audio/Discover/Youth` + 既有 domain mixin 扩展），覆盖 engine 全部 170 条路由分支（167 个唯一路径 + 3 条别名共用处理器）。
- **验证状态**：`cargo clippy --all-targets -- -D warnings` 零警告；`cargo test` 314 passed / 3 ignored；`flutter analyze` 全量无问题；受影响 Flutter 测试全部通过。
- **已有 UI（本轮已落地，不需重做）**：
  - 评论：排序（默认/最热/最新）、发主评论、回复主评论、删除本人评论（`comment_list_view.dart` / `comment_page.dart`，`currentUserId` 已透传到歌曲详情页、桌面底栏、海报播放器、全屏歌词页）。
  - 歌手页：关注/取关按钮（含竞态与 `identityRevision` 处理）。
  - 听歌时长：协议修复在 Rust 侧，Dart `listeningGradeSeconds()` 支持 `d_sec` 缺失时回退 `duration×60`。

---

## 1. 实现前须知（通用约定）

1. **接口入口统一走 `MusicApi`**（`lib/services/music_api.dart` 及其 `music_api_*.dart` part）。新方法多为 Raw 透传：读接口大多返回 `Future<Map<String, dynamic>>`（`asMap(raw)`）或 `List<dynamic>`，**上游字段未逐一建模**，UI 层需容错解析（字段可能为字符串/数字混用；可参照 `lib/models/cloud_history.dart` 的容错写法）。
2. **失败信封**：
   - 写操作（`sendMusicComment` / `replyMusicComment` / `deleteMusicComment` / `artistFollow` / `artistUnfollow` / `uploadPlayHistory` / `youthChannelSub` / `youthListenSong` / `youthVip`）走 `postEnvelope + _ensureWriteSuccess`，业务失败会抛 `ApiException`；`youthPlayHistory` 也已对失败信封抛 `ApiException`。
   - 其余透传读接口在 Rust 失败时可能返回原始失败信封（含 `status` / `err_code` / `error` 等），不会抛异常。新增页面若需要区分「空数据」和「失败」，请校验 `status == 1/200` 且 `err_code/error_code/errcode == 0/缺省`（参考 `music_api.dart` 中 `_rawErrorCode` 口径）。
   - 结果模型：`YouthPlayHistoryUploadResult`、`CsccListenReportResult`、`CloudPlayHistoryPage` 已兼容 camelCase/snake_case 与 `err_code` 优先。
3. **登录态**：`AuthController.isLoggedIn` / `currentUserId` / `identityRevision`。现有测试里的 Fake AuthController 可能未实现这些字段，页面读取请沿用现有防御式写法（`try/catch` 兜底为未登录 / null）。写操作与依赖账号的读接口（云端历史、关注、喜欢/收藏列表等）需在未登录时引导登录。
4. **主评论回复 vs 二级回复**：普通主评论回复（`pid: '0'`）**不要**传 `replyUserName` / `replyContent`，否则 Rust 会按 .NET 规则在正文追加 `//@用户:原评论`；仅当实现「楼中楼回复某条回复」（`pid != '0'`）时才传这两个字段。
5. **真机/联网验证**：全部协议对齐基于 .NET 源码与离线单测，未做真实账号抓包。新 UI 联调时重点验证：FM 接口（`fm.rs` 已按 .NET `RawFmApi` 切回 Lite 身份，旧注释曾称只对 Official 返回数据）、评论发送风控、CSCC 播放事件上报、听歌时长累计、设备注册 `/register/dev`、`/album/sub` 缺歌手 id 时传 `"0"` 的服务端行为。
6. **接口变更提示**：`/search/suggest` 默认分组计数已对齐 .NET 控制器为 `10/10/10/10`（Dart `searchSuggest` 只传 `keywords`，返回的专辑/纠错/MV 分组会比旧版多）；`/collect_album` 未知歌手 id 改为发送 `list_create_userid="0"`。
7. **不要破坏既有测试**：大量测试替身 `implements MusicApi` 依赖 `noSuchMethod` 兜底，新增 API 方法不会破坏编译；修改已有方法签名/返回值时需同步更新测试。

---

## 2. 适配任务清单

### P0（优先建议：与已对齐协议形成完整闭环）

#### UI-01 云端播放记录 / 听歌时光机页面 + 同步开关
- **目标**：登录用户可查看酷狗云端播放历史（按时间回顾、分页加载、删除云端记录）；设置中提供「同步播放记录」开关；播放器在起播/结束/切歌时上报真实播放事件与听歌时长。
- **可用接口**：
  - 读：`youthPlayHistory({String? bp, int deviceType = 1})` → `GET /youth/playhistory`（返回 `CloudPlayHistoryPage`，含 `cursor`、`hasMore`、`items`；自动过滤/标记 `op=0` 墓碑用 `item.isTombstone`）；`youthListenRank({int type = 0})` → `GET /youth/listen/rank`（0 周榜 / 1 总榜）；`youthListenRankTotal()` → `GET /youth/listen/rank/total`；`userPlayHistory({String? bp})` → `GET /user/history`（旧版 `/playhistory/v1/get_songs`）。
  - 写：`removeYouthPlayHistory(String mixSongId, {int? operatedAt})`、`uploadYouthPlayHistory({required String mixSongId, int? operatedAt, int playCount = 1, int operation = 1})` → `POST /youth/playhistory/upload`（Rust 端单条接口，批量分批逻辑在服务层；结果 `YouthPlayHistoryUploadResult` 含 `accepted/uploadedMixSongIds/failedMixSongIds/errorMessage`）；`reportListenEvent({required String event /* start|end */, required String mixSongId, int? durationMs, String? state})` → `POST /user/listen/report`（CSCC 真实播放事件，`accepted=false` 时看 `stage/status/errorCode/message`）；`uploadPlayHistory(mixSongId, timestamp?, playCount)` → `POST /playhistory/upload`（旧版）；`listeningGradeSeconds()` / `reportListeningTime(baselineSeconds, deltaSeconds)`（`POST /listen/timeadd` 已修复为新版协议）。
  - 模型：`lib/models/cloud_history.dart`（`CloudPlayHistoryPage` / `CloudPlayHistoryItem` / `CloudPlayHistorySongInfo` / `CloudHistorySinger` / `YouthPlayHistoryUploadResult` / `CsccListenReportResult`）。
- **涉及文件/入口**：
  - 新页面 `lib/ui/pages/cloud_history_page.dart`（可参考未合并分支 `feat/time-machine` 的 `time_machine_page.dart` 交互，但其数据源改为上述 youth 接口与 `CloudPlayHistoryPage`）。
  - 入口：设置页/个人页/播放统计页（`lib/ui/pages/playback_stats_page.dart` 或 `settings_page.dart`）。
  - 控制器：`lib/controllers/player_controller*.dart` 里起播成功、暂停/结束/切歌/退出时调用上报；建议做频控与去重（CSCC `start`/`end` 不自动重试，失败静默/日志，避免重复记账）。
  - 设置开关：`lib/ui/settings/playback_settings_section.dart`（默认关闭更稳妥，参照 `feat/time-machine` 的开关设计），并持久化。
- **实现要点**：未登录显示登录引导；分页以 `cursor`（`bp`）+ `hasMore` 驱动（注意 `hasMore` 已要求 cursor 非空）；墓碑 `op=0` 不在列表展示；删除后本地刷新；`reportListenEvent` 的 `event` 只允许 `start` / `end`（Dart 层会抛 `ArgumentError`），`end` 需带非负 `durationMs` 与 `state`（默认「完整播放」）。
- **验收**：登录后可看到云端记录列表、继续加载下一页、删除后消失；开关开启后播放行为产生上报请求且失败不影响播放；未登录不崩溃并提示登录；单元/widget 测试覆盖分页、墓碑过滤、开关与失败路径。

#### UI-02 评论楼层回复 / 分类 / 热词
- **目标**：在现有评论列表基础上支持展开某条主评论的楼层回复、按评论分类筛选、按热词筛选，以及补充评论数刷新入口。
- **可用接口**：
  - `commentFloor({String? specialId, required String tid, String? mixsongid, String resourceType = 'song', int page = 1, int pageSize = 30, int showClassify = 1, int showHotwordList = 1, String? code})` → `GET /comment/floor`；
  - `musicCommentClassify(String mixsongid, String typeId, {int page = 1, int pageSize = 30, int sort = 1})` → `GET /comment/music/classify`；
  - `musicCommentHotword(String mixsongid, String hotWord, {int page = 1, int pageSize = 30})` → `GET /comment/music/hotword`；
  - `commentCount({String? hash, String? specialId})` → `GET /comment/count`；`playlistComments` / `albumComments` → `GET /comment/playlist|album`；`musicMainComments` → `GET /comment/music/main`。
- **涉及文件**：`lib/ui/pages/comment_list_view.dart`、`comment_page.dart`、`lib/models/comment.dart`。
- **实现要点**：主评论行增加「展开回复」入口（点 `comment.replyNum > 0` 或行尾按钮），调用 `commentFloor` 展示楼层列表并支持分页/重试；**二级回复**（回复楼层里的某条回复）才传 `pid=目标回复 id`、`replyUserName`、`replyContent` 并让 Rust 追加 `//@` 引用；主评论回复仍不传引用字段。分类/热词返回的 chips 可作为筛选态重新请求对应接口；注意旧列表接口与分类/热词接口返回结构差异，解析需容错。
- **验收**：主评论可展开/收起楼层回复；二级回复内容与引用正确；分类/热词筛选可用且切换排序/筛选不串数据；现有评论测试全部通过并新增楼层/分类测试。

#### UI-03 歌曲详情 / 播放页增强（版本、MV、成绩单、K 歌、图片、特权）
- **目标**：歌曲「更多版本」切换、MV 播放入口、歌曲成绩单（榜单）展示、K 歌数/伴奏信息、歌曲/歌手图片、特权信息与新版取链。
- **可用接口**：`audioRelated(albumAudioId, {page = 1, pageSize = 30, sort = 'all', type = 0, showType = 0, showDetail = true})` → `GET /audio/related`；`kmrAudioMv(albumAudioIds, fields?)` → `GET /kmr/audio/mv`；`videoDetail(id)` → `GET /video/detail`、`videoUrl(hash)` → `GET /video/url`；`songRanking(albumAudioId)` → `GET /song/ranking`、`songRankingFilter(albumAudioId, page, pageSize)` → `GET /song/ranking/filter`；`audioKtvTotal({songId, songHash, singerName})` → `GET /audio/ktv/total`；`audioAccompanyMatching({hash, mixId, fileName})` → `GET /audio/accompany/matching`；`privilegeLite(hash, albumIds?)` → `GET /privilege/lite`；`songImages(hash, ...)` → `GET /images`、`audioImages(hash, ...)` → `GET /images/audio`；`songUrlNew(hash, albumAudioId?, freePart?)` → `GET /song/url/new`；`audioInfo(hash)` → `GET /audio`、`kmrAudio(albumAudioIds, fields?)` → `GET /kmr/audio`。
- **涉及文件**：`lib/ui/pages/song_detail_page.dart`、播放页操作菜单（`lib/ui/player/`）、新建 MV/视频播放页、`lib/models/song.dart`。
- **实现要点**：`showDetail=1` 返回总数，`showDetail=0` 返回分页列表（`audioRelated`）；「更多版本」弹窗使用 `sort`（all/hot/new）与 `type` 过滤；MV 优先用 `kmrAudioMv` 查是否有 MV 及封面/时长，再用 `videoUrl(hash)` 取播放地址；歌曲成绩单/打榜作为详情 tab 或卡片；K 歌/伴奏信息按需展示；`songUrlNew` 作为可选播放入口（当前主播放链路 `songUrl` 保持不变）；`privilegeLite` 可用于音质/试听标识。
- **验收**：更多版本列表可切换播放；有 MV 的歌曲出现入口并可播放；成绩单与 K 歌信息在详情页展示；失败/无数据静默降级不影响主播放。

#### UI-04 歌手页增强（关注新歌、写真、视频、荣誉、歌手列表）
- **目标**：现有歌手详情页新增「关注新歌」列表/提醒、写真图集、视频 tab、荣誉列表；新增歌手分类/列表浏览页；
- **可用接口**：`artistFollowNewsongs({lastAlbumId = 0, pageSize = 30, optSort = 1})`（`POST /artist/follow/newsongs`）；`artistExtendImages(authorId)` → `GET /artist/extend`；`artistVideos(id, {page, pageSize, tag})` → `GET /artist/videos`；`artistHonour(id, {page, pageSize})` → `POST /artist/honour`；`artistLists({musician, sexType, type, hotSize})` → `GET /artist/lists`；`singerList({sexType, type, hotSize})` → `GET /singer/list`。
- **涉及文件**：`lib/ui/pages/artist_detail_page.dart`、新 `lib/ui/pages/artist_list_page.dart`、`lib/models/music_models.dart`（`ArtistDetail` 等）。
- **实现要点**：关注新歌以 `lastAlbumId`（上一页返回的 `last_album_id`）作为游标，`optSort` 1=时间、2=亲密度；未登录时提示登录；`artistExtendImages` 返回 `status/data` 包装（作者写真列表）；视频按 tag（official/live/fan/artist）分页；荣誉分页。
- **验收**：已关注歌手可查看新歌并继续加载；写真可左右滑动预览；视频可进入播放；未登录时不显示/提示；新增页不影响既有歌手页测试。

#### UI-05 搜索页增强（多类型搜索与建议分组）
- **目标**：搜索页支持「单曲 / 歌手 / 专辑 / 歌单」分类结果与综合搜索；默认搜索词展示；搜索建议区展示专辑/MV 等分组。
- **可用接口**：`searchAlbum(keyword, {page})` → `GET /search/album`；`searchAuthor(keyword, {page})` → `GET /search/author`；`searchSpecial(keyword, {page})` → `GET /search/special`；`searchMixed(keyword)` → `GET /search/mixed`；`searchComplex(keywords, {page, pagesize})` → `GET /search/complex`；`searchDefault()` → `GET /search/default`；既有 `searchSongs` / `searchHot` / `searchSuggest`（建议默认计数已对齐为 10/10/10/10）。
- **涉及文件**：`lib/ui/pages/search_page.dart`、`lib/ui/pages/search_song_results.dart`、`lib/models/search_models.dart`（或 `music_models.dart`）。
- **实现要点**：新接口是 Raw 搜索 JSON 透传，字段与现有 `searchSongs` 的类型化模型不同，需新增容错解析或先在 `MusicApi` 内解析为模型；`searchDefault` 用返回词填充搜索框占位符/默认词；`searchSuggest` 返回分组（专辑/纠错/MV/单曲）需解析新分组字段。
- **验收**：四个分类 tab 可分别搜索并翻页；综合搜索可用；建议列表显示分组且点击可搜索；空结果/失败有重试态。

### P1（内容与入口扩展）

#### UI-06 发现 / 首页新板块
- **目标**：在首页或「发现」分区新增板块：悦库（含 Banner、FM）、每日风格推荐、AI 推荐、PC 电台、每日好友推荐、历史推荐、Top IP / 青春卡片、新碟上架（`topAlbums`）、刷刷（`brush`）。
- **可用接口**：`yueku()`、`yuekuBanner()`、`yuekuFm()`、`everydayStyleRecommend()`、`aiRecommend({albumAudioIds})`、`pcDiantai()`、`everydayFriend()`、`everydayHistory({mode, platform, historyName, date})`、`topIp()`、`topCardYouth({cardId = 3005, pageSize = 30, tagId})`、`topAlbums({page, pageSize})`、`brush({songPoolId, mode})`。
- **涉及文件**：`lib/ui/pages/home_page.dart`、`recommended_playlists_page.dart`、新发现页组件。
- **实现要点**：这些接口返回上游原始 JSON，字段随上游变动较大，建议每个板块独立解析 + 失败/空态降级，不影响首页其他板块加载；`everydayHistory` 为 POST 但属查询型（不校验失败信封）。
- **验收**：各板块可独立加载/重试/隐藏；点击歌曲可进入播放；`flutter analyze` 与既有首页测试通过。

#### UI-07 歌单广场 / 曲谱 / 音效歌单
- **目标**：歌单分类筛选（标签）、音效歌单页、曲谱合集（列表/详情/热门/歌曲清单）。
- **可用接口**：`playlistTags()` → `GET /playlist/tags`；`playlistEffect({page, pageSize})` → `GET /playlist/effect`；`sheetCollection({position = 2})` → `GET /sheet/collection`；`sheetCollectionDetail(collectionId, {page})` → `GET /sheet/collection/detail`；`sheetDetail(id, {source})` → `GET /sheet/detail`；`sheetHot({opernType = 1})` → `GET /sheet/hot`；`sheetList({albumAudioId, opernType = 0, page, pageSize})` → `GET /sheet/list`。
- **涉及文件**：`lib/ui/pages/playlist_detail_page.dart` 或新曲谱页、推荐/歌单广场入口。
- **验收**：标签切换可筛选；曲谱合集可打开详情与歌曲列表；空/失败态正常。

#### UI-08 用户消息 / 视频收藏 / 计数 / 校时
- **目标**：关注消息列表、收藏视频/喜欢的视频列表、喜欢/收藏数量展示、服务器时间校准。
- **可用接口**：`userFollowMessage(artistId, {pageSize = 30})` → `GET /user/follow/message`；`userVideoCollect({page, pageSize})` → `GET /user/video/collect`；`userVideoLove({pageSize})` → `GET /user/video/love`；`favoriteCount({mixSongIds})` → `GET /favorite/count`；`serverNow()` → `POST /server/now`。
- **涉及文件**：消息/个人中心入口、`library_page.dart` 或收藏页、`auth_controller`（可选时间校准）。
- **验收**：登录后可查看消息和视频收藏列表；`favoriteCount` 在喜欢按钮或列表显示数量；未登录隐藏或提示。

#### UI-09 排行榜往期 / 专辑信息 / 新碟上架
- **目标**：排行榜支持切换往期期数；专辑页展示完整专辑信息；新碟上架列表页。
- **可用接口**：`rankVol({rankId, rankCid})` → `GET /rank/vol`；`rankInfo({rankId, rankCid, albumImg})` → `GET /rank/info`；`rankTop()` → `GET /rank/top`；`albumInfo(albumId, {fields})` → `GET /album`；`albumShop()` → `GET /album/shop`。
- **涉及文件**：`lib/ui/pages/rank_page.dart`、`artist_albums_page.dart` / 新专辑详情补充、新碟入口。
- **验收**：榜单期数选择后可加载对应期数歌曲；专辑信息字段完整展示；新碟页可进入专辑。

### P2（新内容/新形态，可按产品节奏排期）

#### UI-10 媒体目录（视频 / 长音频 / IP / 场景 / 主题）
- **可用接口**：
  - 视频：`videoDetail(ids)`、`videoUrl(hash)`；
  - 长音频：`longAudioAlbumDetail(albumId)`、`longAudioAlbumAudios(albumId, {page, pageSize})`、`longAudioDailyRecommend({page, pageSize})`、`longAudioRankRecommend()`、`longAudioVipRecommend()`、`longAudioWeekRecommend()`；
  - IP：`ipResources(id, {type = 'audios', page, pageSize})` → `GET /ip`；`ipDetail(id)` → `GET /ip/detail`；`ipPlaylist(id, {page, pageSize})` → `GET /ip/playlist`；`ipZone()` → `GET /ip/zone`；`ipZoneHome(id)` → `GET /ip/zone/home`；
  - 场景：`sceneLists()`、`sceneAudioList(sceneId, {moduleId, tag, page, pageSize})`、`sceneCollectionList({tagId, page, pageSize})`、`sceneListsV2(sceneId, {page, pageSize, sort = 'rec'})`、`sceneModule(sceneId)`、`sceneModuleInfo(sceneId, moduleId)`、`sceneMusic(sceneId, {page, pageSize})`、`sceneVideoList({tagId, page, pageSize})`；
  - 主题：`themeMusic(ids)`、`themePlaylists()`、`themeMusicDetail(id)`、`themePlaylistTrack(themeId)`。
- **建议**：作为首页频道/新「媒体库」页；所有接口均为 Raw 透传，按板块独立解析，注意 `{size}` 占位符会被 Rust 统一替换为 400。
- **验收**：长音频/IP/场景/主题任一板块可浏览并可播放其中的歌曲/视频；不破坏现有首页加载性能与测试。

#### UI-11 青春（youth）频道与动态
- **可用接口**：`youthChannelAll({page, pageSize})`、`youthChannelAmway(globalCollectionId)`、`youthChannelDetail(globalCollectionIds)`、`youthChannelSimilar(channelId)`、`youthChannelSongs(globalCollectionId, {page, pageSize})`、`youthChannelSongDetail(globalCollectionId, fileid)`、`youthChannelSub(globalCollectionId, {t = 1})`（写校验）、`youthDynamic()`、`youthDynamicRecent()`、`youthListenSong({mixSongId = 666075191})`（写校验）、`youthUnionVip()`、`youthUserSongs({userId, page, pageSize, listType})`、`youthVip()`（写校验）。
- **建议**：新「青春/概念版」频道页，需要登录态的接口（订阅、动态、上报）未登录时提示登录；订阅/取消订阅成功后本地刷新状态。
- **验收**：频道列表→频道详情/歌曲→播放闭环；订阅状态切换正确；动态与用户歌曲可展示。

#### UI-12 设备初始化与识曲统一
- **设备初始化**：`registerDev()` → `GET /register/dev`（返回 bool，Rust 内部会把新 `dfid/mid/uuid` 写回并持久化会话）。建议在登录成功后或首次启动检测用户信息前调用一次；已有有效 dfid 时直接返回 true。
- **听歌识曲**：现有识曲页走 FRB `identifyMusic`（协议已按 .NET `RawSongApi.GetAudioMatchAsync` 对齐：OfficialAndroid 签名 + 11 参数，UA `KuGou/11490 (Android)`）；如希望统一经 engine 调用，可使用 `audioMatch(List<int> pcm)` → `POST /audio/match`（Dart 自动 base64 编码进 query `pcm`，engine 解码后调用同一识曲服务）。

---

## 3. 附录：本轮新增/变更的 Dart API 速查（按文件）

> 既有方法未全部列出；以下为本轮新增或重点变更的方法。完整定义见 `lib/services/music_api*.dart`。

### `music_api_auth.dart`
- `serverNow()` → POST `/server/now`
- `registerDev()` → GET `/register/dev`（`Future<bool>`）

### `music_api_report.dart`
- `youthPlayHistory({bp, deviceType})` → GET `/youth/playhistory`（失败抛 `ApiException`）
- `uploadYouthPlayHistory({mixSongId, operatedAt, playCount, operation})` → POST `/youth/playhistory/upload`
- `removeYouthPlayHistory(mixSongId, {operatedAt})` → POST `/youth/playhistory/upload`（op=0）
- `youthListenRank({type})` → GET `/youth/listen/rank`
- `youthListenRankTotal()` → GET `/youth/listen/rank/total`
- `reportListenEvent({event, mixSongId, durationMs, state})` → POST `/user/listen/report`（`event` 仅 `start`/`end`）
- `uploadPlayHistory(mixSongId, {timestamp, playCount})` → POST `/playhistory/upload`
- `userPlayHistory({bp})` → GET `/user/history`
- `userListenRank({type})` → GET `/user/listen`
- `userFollowMessage(String artistId, {int pageSize = 30})` → GET `/user/follow/message`
- `userVideoCollect({int page = 1, int pageSize = 30})` → GET `/user/video/collect`
- `userVideoLove({int pageSize = 30})` → GET `/user/video/love`
- `favoriteCount({String mixSongIds = ''})` → GET `/favorite/count`
- `latestSongsListen({int pageSize = 30})` → POST `/lastest/songs/listen`

### `music_api_search.dart`
- `searchDefault()` → GET `/search/default`
- `searchSpecial(String keywords, {int page = 1})` → GET `/search/special`
- `searchAlbum(String keywords, {int page = 1})` → GET `/search/album`
- `searchAuthor(String keywords, {int page = 1})` → GET `/search/author`
- `searchMixed(String keyword)` → GET `/search/mixed`
- `searchComplex(String keywords, {int page = 1, int pageSize = 30})` → GET `/search/complex`

### `music_api_artist.dart`
- `artistHonour(String id, {int page = 1, int pageSize = 30})` → POST `/artist/honour`
- `artistLists({int musician = 0, int sexType = 0, int type = 0, int hotSize = 30})` → GET `/artist/lists`
- `singerList({int sexType = 0, int type = 0, int hotSize = 200})` → GET `/singer/list`
- `artistVideos(String id, {int page = 1, int pageSize = 30, String tag = 'all'})` → GET `/artist/videos`
- `artistExtendImages(authorId)` → GET `/artist/extend`
- `albumShop()` → GET `/album/shop`
- `artistFollowNewsongs({lastAlbumId, pageSize, optSort})` → POST `/artist/follow/newsongs`（上轮新增）

### `music_api_song.dart`
- `musicMainComments(mixsongid, {hash, page, pageSize})` → GET `/comment/music/main`
- `musicTopLikedComments(mixsongid, {hash, childrenId, page, pageSize})` → GET `/comment/music/topliked`（`childrenId` 对应上游排行接口必填的评论池 `childrenid`；未传时由 Rust 复用旧版评论列表接口兜底解析）
- `musicNewestComments(mixsongid, {hash, childrenId, page, pageSize})` → GET `/comment/music/newest`（`childrenId` 同上）
- `sendMusicComment({mixsongid, content, name})` → POST `/comment/music/send`
- `replyMusicComment({mixsongid, tid, content, pid, replyUserName, replyContent, name})` → POST `/comment/reply`
- `deleteMusicComment({mixsongid, commentId, tid})` → POST `/comment/delete`
- `playlistComments(id, {page, pageSize})` → GET `/comment/playlist`
- `albumComments(id, {page, pageSize})` → GET `/comment/album`
- `commentCount({String? hash, String? specialId})` → GET `/comment/count`
- `commentFloor(String tid, {String? specialId, String? mixsongid, String resourceType = 'song', int page = 1, int pageSize = 30, int showClassify = 1, int showHotwordList = 1, String? code})` → GET `/comment/floor`
- `musicCommentClassify(String mixsongid, {String? typeId, int page = 1, int pageSize = 30, int sort = 1})` → GET `/comment/music/classify`
- `musicCommentHotword(String mixsongid, {String? hotWord, int page = 1, int pageSize = 30})` → GET `/comment/music/hotword`

### `music_api_playlist.dart`
- `sheetCollection({position = 2})` → GET `/sheet/collection`
- `sheetCollectionDetail(collectionId, {page})` → GET `/sheet/collection/detail`
- `sheetDetail(id, {source})` → GET `/sheet/detail`
- `sheetHot({opernType = 1})` → GET `/sheet/hot`
- `sheetList({albumAudioId, opernType = 0, page, pageSize})` → GET `/sheet/list`
- `playlistTags()` → GET `/playlist/tags`
- `playlistEffect({page, pageSize})` → GET `/playlist/effect`

### `music_api_media.dart`（`_MusicApiMedia`）
- 视频：`videoDetail(String id)` → GET `/video/detail`；`videoUrl(String hash)` → GET `/video/url`
- 长音频：`longAudioAlbumDetail(String albumId)`、`longAudioAlbumAudios(String albumId, {int page = 1, int pageSize = 30})`、`longAudioDailyRecommend({int page = 1, int pageSize = 30})`、`longAudioRankRecommend()`、`longAudioVipRecommend()`、`longAudioWeekRecommend()`
- IP：`ipResources(String id, {String type = 'audios', int page = 1, int pageSize = 30})` → GET `/ip`；`ipDetail(String id)` → GET `/ip/detail`；`ipPlaylist(String id, {int page = 1, int pageSize = 30})` → GET `/ip/playlist`；`ipZone()` → GET `/ip/zone`；`ipZoneHome(String id)` → GET `/ip/zone/home`
- 场景：`sceneLists()`、`sceneAudioList(String sceneId, {String? moduleId, String? tag, int page = 1, int pageSize = 30})`、`sceneCollectionList({String? tagId, int page = 1, int pageSize = 30})`、`sceneListsV2(String sceneId, {int page = 1, int pageSize = 30, String sort = 'rec'})`、`sceneModule(String sceneId)`、`sceneModuleInfo(String sceneId, String moduleId)`、`sceneMusic(String sceneId, {int page = 1, int pageSize = 30})`、`sceneVideoList({String? tagId, int page = 1, int pageSize = 30})`
- 主题：`themeMusic(ids)`、`themePlaylists()`、`themeMusicDetail(id)`、`themePlaylistTrack(themeId)`

### `music_api_audio.dart`（`_MusicApiAudio`）
- `albumInfo(albumId, {fields})` → GET `/album`
- `rankInfo({rankId, rankCid, albumImg})` → GET `/rank/info`；`rankTop()` → GET `/rank/top`；`rankVol({rankId, rankCid})` → GET `/rank/vol`
- `audioInfo(String hash)` → GET `/audio`；`audioRelated(int albumAudioId, {int page = 1, int pageSize = 30, String sort = 'all', int type = 0, int showType = 0, bool showDetail = true})` → GET `/audio/related`
- `audioAccompanyMatching({hash, mixId, fileName})` → GET `/audio/accompany/matching`
- `audioMatch(List<int> pcm)` → POST `/audio/match`（自动 base64）
- `audioKtvTotal({songId, songHash, singerName})` → GET `/audio/ktv/total`
- `songRanking(albumAudioId)` → GET `/song/ranking`；`songRankingFilter(albumAudioId, {page, pageSize})` → GET `/song/ranking/filter`
- `kmrAudioMv(albumAudioIds, {fields})` → GET `/kmr/audio/mv`；`kmrAudio(albumAudioIds, {fields})` → GET `/kmr/audio`
- `privilegeLite(hash, {albumIds})` → GET `/privilege/lite`
- `songImages(hash, {albumIds, albumAudioIds, count})` → GET `/images`；`audioImages(hash, {audioIds, albumAudioIds, fileNames, count})` → GET `/images/audio`
- `songUrlNew(hash, {albumAudioId, freePart})` → GET `/song/url/new`

### `music_api_discover.dart`（`_MusicApiDiscover`）
- `topAlbums({page, pageSize})` → GET `/top/album`；`aiRecommend({albumAudioIds})` → GET `/ai/recommend`
- `everydayStyleRecommend()` → GET `/everyday/style/recommend`
- `yueku()` → GET `/yueku`；`yuekuBanner()` → GET `/yueku/banner`；`yuekuFm()` → GET `/yueku/fm`
- `topCardYouth({cardId = 3005, pageSize = 30, tagId})` → GET `/top/card/youth`；`topIp()` → GET `/top/ip`
- `pcDiantai()` → GET `/pc/diantai`；`brush({songPoolId, mode})` → GET `/brush`
- `everydayHistory({mode, platform, historyName, date})` → POST `/everyday/history`；`everydayFriend()` → POST `/everyday/friend`

### `music_api_youth.dart`（`_MusicApiYouth`）
- `youthChannelAll({page, pageSize})` → GET `/youth/channel/all`
- `youthChannelAmway(globalCollectionId)` → GET `/youth/channel/amway`
- `youthChannelDetail(globalCollectionIds)` → POST `/youth/channel/detail`
- `youthChannelSimilar(channelId)` → POST `/youth/channel/similar`
- `youthChannelSongs(globalCollectionId, {page, pageSize})` → GET `/youth/channel/song`
- `youthChannelSongDetail(globalCollectionId, fileid)` → GET `/youth/channel/song/detail`
- `youthChannelSub(globalCollectionId, {t = 1})` → POST `/youth/channel/sub`（写校验）
- `youthDynamic()` → GET `/youth/dynamic`；`youthDynamicRecent()` → GET `/youth/dynamic/recent`
- `youthListenSong({mixSongId = 666075191})` → POST `/youth/listen/song`（写校验）
- `youthUnionVip()` → GET `/youth/union/vip`；`youthUserSongs({userId, page, pageSize, listType})` → GET `/youth/user/song`
- `youthVip()` → POST `/youth/vip`（写校验）

---

## 4. 测试与验证建议

- 每项 UI 任务新增对应 widget/单元测试，至少覆盖：正常数据、空态、加载失败/失败信封、未登录、分页与重复点击防抖。
- 修改后运行 `flutter analyze` 与相关 `flutter test`；如改动 `MusicApi` 层运行 `test/services/api_full_coverage_test.dart`（当前 164 项）与 `protocol_alignment_api_test.dart`。
- Rust 侧若需调整接口，务必运行 `cd rust && cargo clippy --all-targets -- -D warnings` 与 `cargo test`（当前基线 314 passed / 3 ignored）。
- 与协议相关的真机回归见第 1 节第 5 条。

---

## 5. 风险与已知偏差（移交说明）

1. **FM 身份**：`rust/src/services/fm.rs` 已按 .NET `RawFmApi` 对齐为 Lite 身份（appid=3116 / clientver=11440）+ `CalcLoginKey(ms)` + Default 签名；旧 Rust 注释曾记录 fm.service 只对 Official 身份返回数据，若真机出现空 data，需要对照 .NET 上游确认后再决定是否保留旧身份。
2. **`/search` 路由**：保持 Raw 搜索 JSON 透传（不返回 .NET 类型化 `List<SongInfo>`），对已知 type 也会透传 `pagesize`（Dart 默认 30 时无差异）；新 UI 解析需兼容该原始结构。
3. **`/song/url` 的 `ppage_id`**：沿用 Raw 默认多值 `356753938,823673182,967485191`（.NET WebApi 经 `SongClient` 默认单值 `356753938`），当前播放链路保持原行为未改。
4. **`collect_album`**：未知歌手 id 时按 .NET 发送 `list_create_userid="0"`（旧实现省略该字段）；若真机收藏专辑出现异常需回查该字段。
5. **`/login/qr/check`**：已支持扫码成功态 `status=4` 直接写回会话（原先依赖 Dart 端 `setSession` 兜底）；同时刷新登录兼容 `is_vip` 回退为 `vip_type`。
6. **保留的高层封装**：`search_songs`、`get_play_info`、`calc_official_key` 以 `#[allow(dead_code)]` 保留（未改既有路由返回结构），不属于未完成接线。

---

*编写：2026-12-25；基于提交 `204733dc` 与两轮独立复核结果整理。*
