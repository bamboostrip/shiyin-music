import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart'
    show MediaItem, PlaybackState;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:just_audio/just_audio.dart';
// 桌面（Windows/Linux）播放器是 just_audio_media_kit 的平台实现，音效
// 滤镜链经 MediaKitPlayer.setAudioEffectFilters 透传给 mpv（Task 5）。
// 注意：顶层 just_audio_media_kit.dart 不导出 MediaKitPlayer，须引
// mediakit_player.dart；just_audio 0.10.x 也不公开 AudioPlayer.platform，
// 桌面实例经 MediaKitPlayer.activeInstances 在册登记表触达。
import 'package:just_audio_media_kit/mediakit_player.dart'
    show MediaKitPlayer;
import 'package:shared_preferences/shared_preferences.dart';

// 音效预设/档案的类与数据表拆到 models 层（issue #2）：import 供本库与
// part 分片引用类型，export 维持既有消费方「经 player_controller.dart
// 引用 AudioEffectPreset/AudioEffectProfile」的写法零改动。
import '../models/audio_effect_presets.dart';
import '../models/music_models.dart';
import '../services/audio_effects_service.dart';
import '../services/cache_service.dart';
import '../services/app_log_service.dart';
import '../services/bluetooth_lyrics_service.dart';
import '../services/car_media_center_service.dart';
import '../services/desktop_audio_filters.dart';
import '../services/desktop_lyrics_service.dart';
import '../services/loudness_service.dart';
import '../services/local_audio_formats.dart';
import '../services/local_artwork_service.dart';
import '../services/local_lyrics_service.dart';
import '../services/lrc_formatter.dart';
import '../services/lyric_cache_service.dart';
import '../services/media_key_service.dart';
import '../services/music_api.dart';
import '../services/music_audio_handler.dart';
import '../services/network_monitor.dart';
import '../services/audio_route_monitor.dart';
import '../services/playback_guard.dart';
import '../services/playback_quality_status.dart';
import '../services/quality_policy.dart';
import '../services/url_warm_cache.dart';
import '../services/playback_history_service.dart';
import '../services/playback_report_service.dart';
import '../services/playback_stats_service.dart';
import '../services/status_bar_lyrics_service.dart';
import '../services/super_lyric_service.dart';
import '../services/vip_background_task.dart';
import '../services/voice_search_service.dart';
import '../ui/form_factor.dart';
import '../ui/widgets/toast.dart';
import 'download_controller.dart';
import 'local_music_controller.dart';
import 'player_logic.dart';
import 'player_voice_search_logic.dart';
import 'shuffle_queue.dart';

export '../models/audio_effect_presets.dart'
    show AudioEffectPreset, AudioEffectProfile;

part 'player_controller.playback.dart';
part 'player_controller.network_recovery.dart';
part 'player_controller.queue.dart';
part 'player_controller.personalfm.dart';
part 'player_controller.lyrics.dart';
part 'player_controller.effects.dart';
part 'player_controller.desktop.dart';
part 'player_controller.settings.dart';
part 'player_controller.carmc.dart';
part 'player_controller.voice_search.dart';

enum PlaybackMode { playlistLoop, shuffle, singleLoop }

/// 连续播放失败达到该次数后自动跳到下一首（见 [_PlayerPlayback._registerPlaybackFailure]）。
/// 库级常量：静态成员不能经实例访问，而该逻辑在 part 文件的 mixin 内。
///
/// 只约束「可能只是一时不行」的失败（网络/解码/服务端）。确定性无音源
/// （[NoPlayableSourceException]）不走这个阈值，一次即判跳过——见
/// [_kMaxNoSourceSkipsPerStreak]。
const int _kAutoSkipFailureThreshold = 3;

/// 单轮失败 streak 内自动跳过的次数上限（与队列长度取小）：连续多首失败
/// 基本是网络/服务端问题，早点停下报错，避免长队列下的跳歌风暴。
const int _kMaxAutoSkipsPerStreak = 5;

/// 单轮 streak 内「确定性无音源」自动跳过的次数上限（与队列长度取小）。
///
/// 比 [_kMaxAutoSkipsPerStreak] 宽松得多：无音源是已经确定的结论（地址解析
/// 成功但为空），单首只耗一次地址解析、不再等 2s 重试，而收藏/歌单里连续
/// 几十首下架并不罕见——上限太小用户仍要手动一首首点（issue #25）。
/// 仍按队列长度封顶：整单都无效时不至于无限循环空转。
const int _kMaxNoSourceSkipsPerStreak = 30;

/// 单轮失败 streak 自动跳过的墙钟预算：每次跳过仍要完整走一遍地址解析
/// （弱网下单首可达 15-20s），仅按次数限制时长队列最坏要 2-3 分钟才停。
/// 超预算即停止跳转、落错误态，与次数上限双保险。
const Duration _kAutoSkipWallClockBudget = Duration(seconds: 60);

/// 中途解码/断流错误距曲尾小于该时长时，按「已播完」处理并自动切下一首。
///
/// 部分 CDN/FLAC 在最后一两帧损坏（invalid sync code），用户已完整听完，
/// 不应再对当前歌弹「暂无可播放音源」。阈值取 1.5s：覆盖坏尾帧即可；
/// 更大（如 3s）会把尾部真实断网也静默吞掉。最后 1.5s 即使是真断网，
/// 重试也只能补这 1.5s，直接进下一首是更好的 UX，故不按错误类型分流。
const Duration _kNearEndDecodeErrorThreshold = Duration(milliseconds: 1500);

/// 曲末停滞 watchdog：兜底 timer 到点后引擎位置仍冻结时的复检间隔与次数。
/// 首次检查在兜底 timer 回调内同步执行，不另耗时间；连续
/// [_kTailStallMaxChecks] 次仍停滞即强制按播完推进（总静默 ≈ 曲末
/// 兜底 delay（remaining≤750ms＋180ms）＋ 3×1.5s ≈ 4.7~5.4s——
/// 比它更短的重缓冲不会被误判）。
const int _kTailStallMaxChecks = 3;
const Duration _kTailStallRecheckInterval = Duration(milliseconds: 1500);

/// 「起播请求」平台确认的结果（见 [_PlayerControllerBase._requestPlayback]）。
enum PlayConfirm {
  /// 平台在限时内回执确认。
  confirmed,

  /// 超时但引擎侧已在播（Android `play(Result)` 拖到曲末的已知行为），
  /// 等同成功：清失败计数、记历史。
  timeoutPlaying,

  /// 超时且引擎侧静默（会话被抢/未 ready 又不抛错的未来路径），
  /// 调用方不得按成功记账：不清失败计数、不记历史不做缓存。
  timeoutSilent,

  /// 起播被状态机拒绝：企图次已过期（用户暂停/切歌/断连），
  /// 或断连保护生效、或打断期间要求暂停。
  ///
  /// 与 [timeoutSilent] 分开是因为处置不同——这不是引擎异常，
  /// 而是「本来就不该播」：既不记失败、也不该打错误日志、更不重试。
  blocked,
}

/// 「VIP 领取后重试」的结果（见 [_PlayerPlayback._tryClaimVipAndRetry]）。
enum VipRetryOutcome {
  /// 已领取并重新起播（未 await），调用方直接收手。
  resumed,

  /// 领取成功/今日已领，但接口仍然不给地址：本曲确定不可播，按「无音源」
  /// 立即跳到下一首，不再计入连续失败。
  noSource,

  /// 领取本身失败（未登录/配额/网络/正在领取中）：可能只是暂时不行，
  /// 按普通失败计数，让重试与阈值的保守策略继续兜住。
  failed,
}

// PlayerController 的私有设置键/常量（原类内 static const，拆分后提升为库级常量，
// 仅同库可见，引用方式不变）。
const _listenTimeSettingKey = 'settings.add_listening_time_enabled';
// 未满一个上报周期的听歌时长（毫秒，int）：跨会话累计，正常退出/进程被杀
// 都不丢这段时长。恢复见 _PlayerSettings._restoreSettings，落盘见
// _PlayerSettings._savePendingListenTime（reset 时显式写 0）。
const _pendingListenTimeMsKey = 'settings.pending_listen_time_ms';
const _audioQualitySettingKey = 'settings.audio_quality';
const _equalizerEnabledSettingKey = 'settings.equalizer_enabled';
const _equalizerLevelsSettingKey = 'settings.equalizer_levels';
const _equalizerPresetSettingKey = 'settings.equalizer_preset';
const _bassBoostEnabledSettingKey = 'settings.bass_boost_enabled';
const _bassBoostStrengthSettingKey = 'settings.bass_boost_strength';
// 环绕开关/强度与低音增强同范式落盘（见 _applySurround 与 _restoreSettings）。
const _surroundEnabledSettingKey = 'settings.surround_enabled';
const _surroundStrengthSettingKey = 'settings.surround_strength';
const _audioInterruptionEnabledSettingKey =
    'settings.audio_interruption_enabled';
const _autoResumeAfterInterruptionSettingKey =
    'settings.auto_resume_after_interruption';
const _autoPauseOnDeviceDisconnectSettingKey =
    'settings.auto_pause_on_device_disconnect';
const _playbackSpeedSettingKey = 'settings.playback_speed';
const _userVolumeSettingKey = 'settings.user_volume';
const _desktopLyricsEnabledSettingKey = 'settings.desktop_lyrics_enabled';
const _desktopLyricsSettingsKey = 'settings.desktop_lyrics_settings';
// 桌面歌词设置版本号：v2 起默认透明悬浮（opacity 0.0/字号 24）。
// 老版本持久化的是旧默认值（0.8/16），不做迁移会盖掉代码新默认，
// 表现为“样式改了但重启无效”。版本对不上时丢弃旧值，用代码默认。
const _desktopLyricsSettingsVersionKey =
    'settings.desktop_lyrics_settings_version';
const _desktopLyricsSettingsVersion = 2;
// 对齐方式一次性迁移标记：新增 split（左右分离）取值时，历史版本里
// alignment 对双行**完全无效**（双行恒为左右分离），所以存量 'center'
// 不可能是用户为双行做的选择，而单行下 split 与 center 渲染一致 ——
// 把 center 改写成 split 是行为等价的重写，避免升级后双行观感从
// "对角交错"突变成"两行居中"。
const _desktopLyricsAlignmentMigratedKey =
    'settings.desktop_lyrics_alignment_migrated';
const _smartQualitySettingKey = 'settings.smart_quality_enabled';
const _adaptiveQualitySettingKey = 'settings.adaptive_quality_enabled';
const _allowLosslessOnBluetoothSettingKey =
    'settings.allow_lossless_on_bluetooth';
const _allowCellularPrecacheSettingKey = 'settings.allow_cellular_precache';
const _autoPlayOnStartupSettingKey = 'settings.auto_play_on_startup';
// 语音点歌的播放策略（系统助手/车机语音说「播放稻香」）：
// all = 搜索结果整体替换播放队列（默认，连着试听更顺）；
// first = 只播搜到的第一首，插到当前曲目之后、不动正在听的歌单。
const _voiceSearchModeSettingKey = 'settings.voice_search_mode';
const _autoPlayOnDeviceConnectedSettingKey =
    'settings.auto_play_on_device_connected';
// 跨重启「因断连暂停」挂起标记：断连暂停后杀进程/开机自启
// 不得在扬声器上自动恢复，只有 App 内用户显式播放才能解除。
const _disconnectPauseKey = 'playback.paused_by_disconnect';
const _bluetoothLyricsEnabledSettingKey = 'settings.bluetooth_lyrics_enabled';
// 状态栏悬浮歌词（issue #45）：整份设置序列化成 JSON，一次读写。
const _statusBarLyricsSettingsKey = 'settings.status_bar_lyrics_settings';
// 手环/AVRCP 歌词标题同步（上游 3.3.0 #134）：开启后系统媒体会话的 title
// 变成当前歌词行，供只能读 AVRCP 标题的手环/手表/车机仪表盘显示。仅在
// 车载蓝牙歌词开启时可见/生效（合成开关见 _PlayerLyrics 的
// _applyBluetoothLyricsTitleSyncSetting），默认关闭。
const _bluetoothLyricsTitleSyncSettingKey =
    'settings.bluetooth_lyrics_title_sync_enabled';
// 蓝牙歌词行内心跳节流（issue #22）：同一歌词行内按此时长补发一次带
// position 的 metachanged 广播，供车机端按进度滚动；1s 与 positionStream
// 的 ~200ms tick 解耦，避免每秒 5 次 × 5 个 action 的广播风暴。
const _kBluetoothLyricHeartbeat = Duration(seconds: 1);
// 歌词进度偏移：全局基准（所有歌曲生效）+ 逐曲增量（按 song.hash 保存毫秒），
// 正 = 歌词提前。实际生效值见 lyricOffset / lyricPosition。
const _lyricOffsetsSettingKey = 'settings.lyric_offset_per_song';
const _lyricGlobalOffsetSettingKey = 'settings.lyric_offset_global';
const _keepScreenOnSettingKey = 'settings.keep_screen_on';
// 歌词页切歌键（issue #3）：默认关 = QQ 音乐原版底栏，用户可在 设置-播放 打开。
const _lyricPageSkipButtonsSettingKey = 'settings.lyric_page_skip_buttons';
// 播放页歌词动效样式（issue #26）：默认 standard（现有样式，性能最好）；
// lively = Apple Music 风（当前句弹性放大 + 上下行模糊渐隐）。
const _lyricMotionStyleSettingKey = 'settings.lyric_motion_style';
// 播放页歌词外观（issue #42）：字重|对齐|行距 三合一，默认 = 标准档。
const _lyricAppearanceSettingKey = 'settings.lyric_appearance';
// 车机播放页版式（issue #42）：默认沉浸（大封面 + 全屏歌词），可切回分栏。
const _carPlayerLayoutSettingKey = 'settings.car_player_layout';
// 启动播放来源（issue #43）：默认上次播放，可指定歌单/榜单/每日推荐/猜你喜欢。
const _startupPlaySelectionKey = 'settings.startup_play_selection';
// 搜索点歌替换播放队列（issue #6-3）：默认关 = 只把该曲插入当前队列播放
// （不摧毁正在听的歌单）；打开 = 用搜索结果整体替换队列（旧行为）。
const _searchPlayReplaceQueueSettingKey = 'settings.search_play_replace_queue';
// 显示已下架/无版权歌曲：默认关 = 歌单/专辑列表里过滤掉这些歌（保持现状）；
// 打开 = 置灰显示、不可点击播放，让用户知道歌单里原有这些曲目。
const _showUnavailableSongsSettingKey = 'settings.show_unavailable_songs';
const _playbackStateKey = 'playback_state';
const _playbackStateMaxQueueSize = 200;

/// 播放进度（全局单点：最后在播的那一首 + 位置）。
///
/// **不并进 [_playbackStateKey]**：快照里带整条队列（最多 200 首），
/// 而进度需要每几秒写一次；PC 端 SharedPreferences 每次 set 都要把整张 map
/// 重编码并同步落盘（实测文件约 1.5MB），5 秒重写一次整队列是明显的性能倒退。
/// 单独一个只有几十字节的小键，代价恒定。
const _currentPositionKey = 'playback.current_position';

/// 进度落盘节奏。移动端（尤其车机）熄火即断电，5 秒一存；
/// 桌面不建周期定时器，靠暂停落盘 + 退出/退后台 flush 兜住（见
/// [_startPositionSaving] 注释：PC 的 prefs 是整文件同步写盘）。
const _positionSaveIntervalMobile = Duration(seconds: 5);
// 听歌时长上报周期/检查周期：对齐上游 3.3.0（e9dde17 #151）由 30min/1min
// 收紧为 5min/15s，缩短服务端同步延迟；未满周期的余量跨会话持久化见
// [_pendingListenTimeMsKey] 与 _PlayerSettings._savePendingListenTime。
const _listenTimeReportInterval = Duration(minutes: 5);
const _listenTimeCheckInterval = Duration(seconds: 15);
/// 本地听歌统计写盘节流：15s tick 只做内存累计，累计满该间隔才落一次
/// SharedPreferences（移动端 prefs 由平台异步写，60s 足够）。
const _statsListenFlushInterval = Duration(seconds: 60);
/// 桌面端 SharedPreferences 是纯 Dart 实现：每次 setX 都要整张 map 重编码
/// 并同步写盘（本项目实测文件约 1.5MB），因此比移动端更保守，沿用旧的
/// 5 分钟节奏；暂停/切歌/关闭开关仍会立即结清。
const _statsListenFlushIntervalDesktop = Duration(minutes: 5);
/// 两次听歌心跳之间允许的最大间隔：超过即认为这段时间进程根本没被调度
/// （合盖休眠、UI 线程长卡顿、调试断点、系统时钟跳变）。听歌时长靠 15s
/// 心跳采样墙钟差，休眠期间定时器不跑、恢复后墙钟却前进了数十分钟，
/// 一次结算就会把整段空档算成听歌时长（本地统计能多出小时级）。
const _listenTimeStallThreshold = Duration(minutes: 2);
const _defaultEqualizerLevels = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

/// 歌词进度调节步进（一次点按的调整量，主流播放器惯例 0.5 秒）。
const Duration kLyricOffsetStep = Duration(milliseconds: 500);

/// 歌词进度偏移上下限：±20 秒。再大就不只是"歌词有点偏差"，
/// 整段都会错位，钳住可避免用户长按连点后歌词飞出十万八千里。
const Duration kLyricOffsetLimit = Duration(seconds: 20);

/// 逐曲偏移的持久化条数上限：超出按插入序淘汰最旧（更新即置为最新）。
const int kLyricOffsetStoreLimit = 200;

/// 偏移落盘连调合并窗口（见 _PlayerLyrics._scheduleLyricOffsetPersist）。
const Duration _kLyricOffsetPersistWindow = Duration(milliseconds: 500);

/// 解析磁盘上保存的播放进度（纯函数，便于单测）。
///
/// 新格式 `{"hash": "...", "ms": 12345}`：**只有 hash 与 [songHash] 一致才采用**，
/// 否则返回 null——退出前若是别的歌在播，套用它的位置会把新歌拉到几分钟处。
/// 兼容旧格式（裸 int 毫秒）。
Duration? parseSavedPosition(Object? raw, String? songHash) {
  // 没有可归属的 hash（空 hash 歌/未知歌）时一律不恢复：磁盘上这条记录必然
  // 属于别的歌，套用只会把新歌拉到无关位置。
  if (songHash == null || songHash.isEmpty) return null;
  if (raw is int) {
    return raw > 0 ? Duration(milliseconds: raw) : null;
  }
  if (raw is! String || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final hash = decoded['hash'];
    final ms = decoded['ms'];
    if (ms is! int || ms <= 0) return null;
    if (hash != songHash) {
      return null;
    }
    return Duration(milliseconds: ms);
  } catch (_) {
    return null;
  }
}

/// 播放器控制器：状态拆分见 [_PlayerControllerBase]，职责分片见各 part 文件。
class PlayerController extends _PlayerControllerBase
    with
        _PlayerPlayback,
        _PlayerNetworkRecovery,
        _PlayerQueue,
        _PlayerPersonalFm,
        _PlayerLyrics,
        _PlayerEffects,
        _PlayerDesktop,
        _PlayerSettings,
        _PlayerCarMediaCenter,
        _PlayerVoiceSearch {
  /// EQ 预设表（16 项）与音效档案表（6 项）已拆到 models 层集中维护
  /// （曲线与调法注释见 audio_effect_presets.dart），此处保留原静态入口
  /// 签名，既有消费方零改动。
  static const equalizerPresets = kEqualizerPresets;
  static const audioEffectProfiles = kAudioEffectProfiles;

  /// 上次运行是否因耳机/蓝牙断开而暂停（首页开机自启前据此禁止自动外放）。
  static Future<bool> isPausedByDisconnect() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_disconnectPauseKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 车机方向盘媒体键前台兜底（issue #15）：部分车机把方控 KeyEvent 直接
  /// 派发到前台 Activity，audio_service 的 MediaSession 收不到。原生侧
  /// 经 MethodChannel 下发，这里转成播控动作；非 Android 平台内部 no-op。
  final MediaKeyService _mediaKeyService = MediaKeyService();

  PlayerController(
    super.api,
    super.audioHandler, {
    super.audioSessionProvider,
    super.playbackReportService,
  }) {
    // 两路启动恢复都挂 whenComplete：恢复内部的提前 return（无持久化
    // 状态）与异常路径都不能漏放行等待方（见 [startupRestored]）。
    unawaited(
      _restoreSettings()
          .whenComplete(() {
            if (!_settingsRestored.isCompleted) _settingsRestored.complete();
          })
          // 恢复内部若把异常抛出来（prefs 平台异常），不能让它变成未处理的
          // 异步错误：startupRestored 的等待方只看「完成」信号。
          .catchError((Object error) {
            debugPrint('[时音][player] 设置恢复失败（忽略）: $error');
          }),
    );
    unawaited(
      _restorePlaybackState()
          .whenComplete(() {
            if (!_playbackStateRestored.isCompleted) {
              _playbackStateRestored.complete();
            }
          })
          .catchError((Object error) {
            debugPrint('[时音][player] 播放状态恢复失败（忽略）: $error');
          }),
    );
    // 车机切网（WiFi ↔ 蜂窝 ↔ 离线）后恢复网络时，若上一首因断网停在
    // 错误态，自动重播一次；isRetry 防止失败后再次触发形成循环。
    //
    // 断点优先取 watchdog 记录的中断位置：旧实现这里不带定位，等于「断在
    // 3:20 也从头再听一遍」。注意隧道场景大多**没有**这条 connectivity
    // 跃迁（链路全程报有网），那条路靠 _armNetworkRecovery 的周期探测兜底，
    // 两路共用同一个断点字段。
    _networkRestoredSub = NetworkMonitor.instance.onConnectivityRestored.listen(
      (_) {
        if (isPreparing || errorMessage == null || _tailSkipExhausted) return;
        final song = currentSong;
        if (song == null) return;
        // 断点只对同一首歌有效：用户已切歌时套用旧位置会把新歌拉到几分钟处。
        // 用身份比较而不是 hash 相等：云盘/边缘来源的 hash 可能是空串，
        // 不同歌会互相当成同一首。
        final resumeAt = _isSameSongIdentity(currentSong, _networkRecoverySong)
            ? _networkRecoveryPosition
            : Duration.zero;
        // 链路真断这条路由本钩子负责，watchdog 该收手——两路同时续播会
        // 互相打断（后发起的那次会顶掉前一次的加载）。
        _cancelNetworkRecovery();
        debugPrint('[时音][player] 网络已恢复，自动重播: ${song.title}');
        // 自动重播是流程续跑，不是新的用户意图：不能借它解除
        // 「蓝牙断开停止播放」的保护，否则断网重连后会自己播到扬声器。
        // 走 _playAutomaticRecovery 而不是裸 playSong：这条路径的失败同样
        // 不能计入用户可见的失败 streak（否则会连锁触发自动跳过）。
        unawaited(
          _playAutomaticRecovery(
            song,
            // 从 0 秒重播（旧行为）改为断点续播。
            initialPosition: resumeAt > Duration.zero ? resumeAt : null,
          ),
        );
      },
    );
    // 系统媒体会话（通知栏/锁屏/耳机线控/车机 AVRCP）：全部按
    // PlayOrigin.systemMedia 过闸门，绝不走 _handleManualPlay——
    // 断连挂起态下媒体键 PLAY 不得解除保护、从扬声器外放。
    _audioHandler.attachTransportControls(
      onNext: () => nextWithOrigin(PlayOrigin.systemMedia),
      onPrevious: () => previousWithOrigin(PlayOrigin.systemMedia),
      onPlay: () => togglePlayWithOrigin(PlayOrigin.systemMedia),
      onPause: _handleExternalPause,
    );
    // 语音点歌（系统助手/车机语音）的**媒体会话热路径**：系统对 MediaSession
    // 发 onPlayFromSearch 时 audio_service 调 handler.playFromSearch，这里把
    // 它接到与 UI 同一条 voiceSearchPlay 上。Activity 冷/热启动的 intent 走
    // VoiceSearchService（main.dart 接线），两条入口最终同源。
    _audioHandler.attachVoiceSearch(onVoiceSearch: voiceSearchPlay);
    // 车机方控前台兜底：原生只发标准媒体键，这里映射到与通知栏/媒体键
    // 同一套播控。控制器没有独立 play/pause/stop，按当前 isPlaying 走
    // togglePlay，避免「暂停键在已暂停时反而起播」这类双触发。
    // 走 carControlGate（车机广播可能与系统媒体键路由双投递），闸门键在
    // 计算时把 togglePlay 归一成 play/pause——否则「前台 togglePlay + EAS
    // play」两个键名各放行一次，双触发恰好抵消成死键。
    _mediaKeyService.attach(
      onTogglePlay: () => carGated(
        isPlaying ? 'pause' : 'play',
        () => togglePlayWithOrigin(PlayOrigin.systemMedia),
      ),
      onPlay: () => carGated(
        'play',
        () async {
          if (!isPlaying) {
            await togglePlayWithOrigin(PlayOrigin.systemMedia);
          }
        },
      ),
      onPause: () => carGated(
        'pause',
        () async {
          if (isPlaying) {
            await togglePlayWithOrigin(PlayOrigin.systemMedia);
          }
        },
      ),
      onNext: () => carGated(
        'next',
        () => nextWithOrigin(PlayOrigin.systemMedia),
      ),
      onPrevious: () => carGated(
        'previous',
        () => previousWithOrigin(PlayOrigin.systemMedia),
      ),
      onStop: () => carGated(
        'stop',
        () async {
          if (isPlaying) {
            await togglePlayWithOrigin(PlayOrigin.systemMedia);
          }
        },
      ),
    );
    // Flyme Auto（ECARX）媒体中心接入（issue #15）：方向盘按键经私有
    // EAS 媒体中心 Binder 回调下发；EAS 回调与媒体键兜底两条「车机侧」
    // 输入共用 carControlGate 去重（同一次按键双路由时折叠）。
    attachCarMediaCenter(
      onNext: () => nextWithOrigin(PlayOrigin.systemMedia),
      onPrevious: () => previousWithOrigin(PlayOrigin.systemMedia),
      onPlay: () async {
        if (!isPlaying) {
          await togglePlayWithOrigin(PlayOrigin.systemMedia);
        }
      },
      onPause: () async {
        if (isPlaying) {
          await togglePlayWithOrigin(PlayOrigin.systemMedia);
        }
      },
    );
    _setupDesktopLyricsListeners();
    _positionSub = audioPlayer.positionStream.listen((value) {
      if (_pendingInitialPosition != null) {
        // 音频正在加载且指定了起播偏移量，忽略底层引擎加载音频源时的初始 0 秒回调，
        // 防止进度条与歌词闪回 0 秒
        return;
      }
      if (!_isSeeking && _shouldAdoptEnginePosition()) {
        _setPositionBase(value, playing: isPlaying);
      }
      _maybeCompleteFromPosition(value);
      _maybeStopClimaxPreview(value);
      _maybePrecacheNext(value);
      _maybeSyncDesktopLyricFromPosition();
      _syncSuperLyricFromPosition();
      _syncBluetoothLyricsFromPosition();
      _syncStatusBarLyricsFromPosition();
      // 进度只通知 positionListenable，避免整页 AnimatedBuilder(player) 每 tick 重建。
      _emitPosition();
    });
    // Send timing anchors; Android animates karaoke progress at display refresh.
    SchedulerBinding.instance.addPersistentFrameCallback((_) {
      // 控制器销毁后持久帧回调仍会被调度，直接跳过避免访问已释放状态。
      if (_disposed) return;
      if (_shouldShowDesktopLyrics &&
          isPlaying &&
          lyrics.isNotEmpty &&
          !_isScrubbing) {
        _syncDesktopKaraokeProgress();
      }
    });
    _durationSub = audioPlayer.durationStream.listen((value) {
      // 恢复占位保护：引擎无音频源时的 null 回调不清空歌曲元数据占位时长，
      // 真实音频加载后非 null 值会正常覆盖。
      if (value == null) return;
      duration = value;
      _emitPosition();
      notifyListeners();
    });
    _stateSub = audioPlayer.playerStateStream.listen((value) {
      // completed 视为未在播：PC 端适配层已在 EOF 把 playing 回写为 false，
      // 但移动端原生实现不会（just_audio 只在 play/pause/stop 里改它），
      // 若直接采信 playing，播完瞬间的迟到引擎错误会被
      // _handleMidPlaybackError 当成「播放中出错」，Toast 挂在刚播完的歌上。
      final engineWasPlaying = isPlaying;
      isPlaying =
          value.playing &&
          value.processingState != ProcessingState.completed;
      // CSCC 真实播放事件：引擎真实起播 / 停播（暂停、播完、停止）时上报，
      // 同一会话由 PlaybackReportService 去重；失败静默不影响播放。
      if (!engineWasPlaying && isPlaying) {
        final startedSong = currentSong;
        if (startedSong != null) {
          unawaited(_playbackReport.onEnginePlaybackStarted(startedSong));
        }
      } else if (engineWasPlaying && !isPlaying) {
        unawaited(_playbackReport.onPlaybackEnded());
      }
      // 引擎在无本应用暂停请求的情况下突然停住：MIUI 等 ROM 拔耳机/
      // 断蓝牙既不发 becomingNoisy、设备事件也可能缺席，这里做最后一道
      // 归因兜底（查权威路由：外部输出→无外部输出即判断连并持久化）。
      if (!value.playing && engineWasPlaying) {
        if (value.processingState == ProcessingState.completed) {
          _guard.recordPause(PauseCause.completion, _currentRouteSnapshot());
        } else {
          unawaited(_detectUnexpectedEnginePause());
        }
      }
      // 桌面滤镜链重放：系统停止（audio_service stop）/播放错误转 idle
      // 会让 just_audio 销毁并重建平台实例（setPlatform → 全新
      // MediaKitPlayer），新实例的 mpv af 从零开始，音效链静默丢失；Android
      // 有 sessionId 重挂钩子，桌面没有。趁每次真实起播（false→true 跃迁）
      // 幂等补写整链——_applyDesktopAudioFilters 内部按桌面门+在册实例自
      // 守卫，重复写同一条 af 无副作用。
      if (isPlaying && !_isPlayingForDesktopFilters) {
        unawaited(_applyDesktopAudioFilters());
      }
      _isPlayingForDesktopFilters = isPlaying;
      // 「重新出声作废完成去重」：系统播放键（通知栏/锁屏/耳机媒体键）曲末
      // 重播不经 togglePlay/_resetCompletionLatchForReplay（应用内入口会自
      // 己清），若不随这轮真实起播作废上一轮的完成标记，这首第二次播完的
      // completed 会被 [_willHandleCompletion] 去重吞掉，队列再次停在曲尾。
      // 完成标记只在「同一首歌的新一轮真出声」时命中：切歌后标记与新歌
      // hash 不等，天然不命中；完成流程在途由 _isHandlingCompletion 单独
      // 把关，不受影响。
      // 曲末耗尽态（[_tailSkipExhausted]）必须单独覆盖：预算耗尽路径
      // （曲末错误/watchdog 强推）在 _handleCompleted 之前就返回，
      // _completedSongHash 保持 null——上面的 hash 判定天然不命中，但残留
      // 的持久错误横幅与「抑制网络恢复自动重播」同样要随重新出声清掉。
      final invalidatesCompletionLatch =
          _completedSongHash != null &&
          _completedSongHash == currentSong?.hash;
      final clearsTailSkipExhaustion =
          _tailSkipExhausted && errorMessage != null && currentSong != null;
      if (value.playing &&
          value.processingState != ProcessingState.completed &&
          (invalidatesCompletionLatch || clearsTailSkipExhaustion)) {
        // 同应用内重播语义：新一轮真出声是全新尝试，连带清掉曲末跳过
        // 耗尽态与持久错误（否则残留横幅不消失、网络恢复自动重播被抑制），
        // 并取消上一轮的曲末兜底/watchdog timer（同曲同 hash 下旧 timer
        // 会在新一轮内开火）。
        _resetCompletionLatchForReplay();
        _nextLog('重新出声 → 作废上一轮完成去重/耗尽态: ${currentSong?.title}');
      }
      // 诊断：引擎上报的状态变化（实机排查"completed 到底有没有来"的第一手
      // 证据）。只在组合变化时记，避免每 tick 刷屏。
      final stateTrace = '${value.playing}/${value.processingState.name}';
      if (stateTrace != _lastStateTrace) {
        _lastStateTrace = stateTrace;
        _nextLog(
          '引擎状态 playing=${value.playing} '
          'processing=${value.processingState.name} → ctrlPlaying=$isPlaying',
        );
      }
      isBuffering =
          value.processingState == ProcessingState.loading ||
          value.processingState == ProcessingState.buffering;
      // 与 positionStream 同理：指定起播偏移量的加载过程中，引擎 position 归 0，
      // 此时不能用引擎位置重建平滑基线，否则歌词与进度条先闪回开头再跳回目标。
      if (!_isSeeking &&
          _pendingInitialPosition == null &&
          _shouldAdoptEnginePosition()) {
        _setPositionBase(audioPlayer.position, playing: isPlaying);
      }
      _syncListeningTimeTracker();
      _syncDesktopPlayState();
      _syncSuperLyricFromPosition();
      _syncBluetoothLyricsFromPosition();
      _syncStatusBarLyricsFromPosition();
      _emitPosition();
      notifyListeners();
    });
    _processingStateSub = audioPlayer.processingStateStream.distinct().listen((
      state,
    ) {
      if (state == ProcessingState.completed) {
        // 自然播完才重置曲末跳过预算，且必须是“会推进”的真完成：
        // - 承重的是 `!_isChangingSource`：兜底 timer 抢跑 → `_handleCompleted`
        //   → `playSong`（depth>0）后到达的迟到 completed 不推进任何东西，
        //   也不应白清预算（此时 `_completedSongHash` 已被 playSong 清空，
        //   `_willHandleCompletion` 为 true，拦不住）；
        // - `_willHandleCompletion` 覆盖 playSong 已返回后的同曲重复 completed。
        // 两个都留，但窄窗口下实际承重的是前者；误删前者会让系统性坏尾预算永不清零失效。
        final song = currentSong;
        final willHandle = song != null && _willHandleCompletion(song);
        if (song == null || _isChangingSource || !willHandle) {
          // 诊断：completed 到达却没推进 —— 必须能从日志直接看出是哪道守卫
          // 挡的（changingSource / 去重标记 / 完成流程仍在途）。
          _nextLog(
            'completed 到达但未推进 ← 守卫拦截: song=${song?.title ?? '-'} '
            'changingSource=$_isChangingSource(depth=$_changingSourceDepth) '
            'willHandleCompletion=$willHandle '
            'completedHash=$_completedSongHash '
            'handling=$_isHandlingCompletion handlingHash=$_handlingCompletedHash '
            '| ${_nextSnapshot()}',
          );
        } else {
          _nextLog('completed 到达 → 进入完成处理: song=${song.title} | ${_nextSnapshot()}');
        }
        if (song != null &&
            !_isChangingSource &&
            willHandle) {
          _consecutiveNearEndSkips = 0;
          _nearEndSkipStreakSince = null;
          _tailSkipExhausted = false;
          unawaited(_handleCompleted());
        }
      }
    });
    // 播放中的中途错误（断流/解码失败等）：此时 load 早已成功、playSong 已
    // 返回，错误不会经过其 catch——不接的话 isPlaying 恒为 true、进度继续
    // 外推，界面"假播放"到曲尾且无任何提示与自愈。加载期（isPreparing/
    // 换源深度>0）的错误仍由 playSong 的失败路径处理，这里只兜中途失败。
    _errorSub = audioPlayer.errorStream.listen(_handleMidPlaybackError);
    _androidAudioSessionSub = audioPlayer.androidAudioSessionIdStream.listen((
      sessionId,
    ) {
      _androidAudioSessionId = sessionId;
      unawaited(_refreshEqualizerConfig());
      unawaited(_applyEqualizer());
      unawaited(_applyBassBoost());
      unawaited(_applySurround());
      unawaited(_applyLoudnessGain());
    });
    unawaited(_setupAudioSessionListeners());
    unawaited(_loudness.init());
    unawaited(_superLyric.registerPublisher());
  }

  Duration? get climaxEndTime => _climaxEndTime;

  bool get isBluetoothLyricsSupported =>
      BluetoothLyricsService.isSupportedPlatform;

  bool get isScrubbing => _isScrubbing;

  /// 当前是否处于私人 FM（酷狗官方「猜你喜欢」）会话中。
  bool get isPersonalFmActive => _isPersonalFmActive;

  /// 私人 FM 推荐拉取中（首播/续批都算）。
  bool get isLoadingPersonalFm => _isLoadingPersonalFm;

  /// 账号切换后退出私人 FM 会话（**只退化会话，不打断正在播的歌**）。
  ///
  /// 私人 FM 是「按某个人口味」生成的：会话若在切号后继续活着，
  /// 1. 队列播到末尾时 [_loadNextPersonalFmBatch] 会拿**新账号的 token** 续拉
  ///    一批推荐并追加进**旧账号的队列**——前几首是 A 的口味、后面突然变成 B，
  ///    而 `previous()` 还能退回 A 的歌；
  /// 2. 首页「猜你喜欢」卡片优先展示 `isPersonalFmActive ? currentSong : 预览`，
  ///    于是切到 B 之后卡片上仍是 A 正在播的那首、并显示「私人 FM 播放中」，
  ///    点按还会 `togglePlay()` 继续 A 的会话。
  ///
  /// 队列 / currentIndex / 播放状态一律不动：切号不该把正在听的歌掐掉，
  /// 只是把它降级成普通队列（与 `playSong` 换队列时退出会话的语义一致，
  /// 见 player_controller.playback.dart 的 preservePersonalFmSession 分支）。
  void resetPersonalFmForAccountSwitch() {
    // 预热地址带账号签名，切号后旧账号的地址不能继续复用（90s TTL 内
    // 命中会直接跳过解析，拿旧账号 URL 去请求新会话）。
    _warmCache.clear();
    // 作废在途预取：切号瞬间可能已有 _api.songUrl 请求在飞，其响应带着旧
    // 账号签名；仅 clear 缓存挡不住它返回后再 store 写进新会话。递增代次，
    // 让 _scheduleNextPrefetch 在 store 前比对并丢弃过期结果。
    _prefetchSerial++;
    // 作废在途批次：响应回来时 serial 对不上，不会把新账号的推荐追加进旧队列。
    _personalFmRequestSerial++;
    final wasActive = _isPersonalFmActive;
    final wasLoading = _isLoadingPersonalFm;
    _isPersonalFmActive = false;
    _isLoadingPersonalFm = false;
    // 旧账号登记的「起播意图」必须作废：`_pendingPlaybackIntent` 若残留且等于
    // 当前意图代次，打断结束/断连恢复会把「本来就要播」判成真，切号后凭空
    // 自动恢复播放。completed 标记同理（属于旧会话的自然播完事件）。
    _pendingPlaybackIntent = null;
    _completedSongHash = null;
    // 但代次只在**确有 FM 会话在途**时推进：推进代次会把「此刻正在加载的
    // 起播」一并判死（[_requestPlayback] 的「企图已过期」）。
    //
    // 冷启动时身份恢复普遍晚于播放状态恢复 100~200ms，正好落在「开机自启
    // 续播」的音源解析/加载窗口里；身份一落地就无条件推进代次，于是那次
    // 起播被判过期 → 自启一声都不出（issue #41 第二层：修掉 Future.timeout
    // 的 TypeError 之后仍不播，日志表现为 completed 前的「起播被拒绝:
    // 企图已过期」）。
    //
    // FM 会话在途时照旧推进：那是「旧账号的推荐批次/起播」必须拦住的对象，
    // 与普通歌的续播无关（后者切号后本来就允许继续播）。
    if (wasActive || wasLoading) {
      _playbackIntentSerial++;
    }
    // 注意：**不清** _isPersonalFmQueue —— 队列还是那批 FM 歌，音源解析仍要
    // hash-only，否则保留下来的队列换音质/重试会解析失败。
    if (wasActive || wasLoading) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_playbackReport.onPlaybackEnded());
    // 启动恢复的等待方（首页自启播放的 await）不能因控制器销毁而永久挂起：
    // 恢复内部越过 dispose 后会提前 return，whenComplete 仍会放行；这里兜底
    // 「dispose 之后才有人开始 await」的情形。
    if (!_settingsRestored.isCompleted) _settingsRestored.complete();
    if (!_playbackStateRestored.isCompleted) _playbackStateRestored.complete();
    // 使在途的响度分析结果失效：cancelAnalysis 只能阻断后续进度，
    // 拦不住已在回调队列里的中途/最终值，不递增 serial 的话它们会在
    // dispose 完成后 notifyListeners 并对已释放的 AudioPlayer 应用增益。
    _loudnessSerial++;
    _pauseListeningTimeTracker();
    _flushPendingVolumePersist();
    _flushPendingLyricOffsetPersist();
    _networkRestoredSub?.cancel();
    // 断网自动恢复 watchdog：不取消的话周期 timer 会继续在已释放的控制器上
    // 探测/起播（测试里直接表现为 "A Timer is still pending"）。
    _cancelNetworkRecovery();
    // 代次一并推进：排队的自动恢复回调可能已越过 cancel（await 之后），
    // 只有代次比对能拦住它在 dispose 后起播。
    _cancelAutomaticResume();
    _stopPositionSaving();
    _sleepTimer?.cancel();
    _playCacheTimer?.cancel();
    _positionSub.cancel();
    _durationSub.cancel();
    _stateSub.cancel();
    _processingStateSub.cancel();
    _errorSub.cancel();
    _androidAudioSessionSub.cancel();
    _interruptionSub?.cancel();
    _routeChangeSub?.cancel();
    _routeMonitor.dispose();
    _completionFallbackTimer?.cancel();
    _nearEndStallRecheck?.cancel();
    _saveStateTimer?.cancel();
    _desktopLyrics.setVisibilityChangedHandler(null);
    _desktopLyrics.setPlaybackActionHandler(null);
    _desktopLyrics.setLockChangedHandler(null);
    _desktopLyrics.setSettingsChangedHandler(null);
    _desktopLyrics.setOpenSettingsHandler(null);
    _desktopLyrics.setLikeToggleHandler(null);
    positionListenable.dispose();
    openLyricsSettingsRequest.dispose();
    openSongDetailRequest.dispose();
    unawaited(
      _audioEffects.configureEqualizer(
        audioSessionId:
            _androidAudioSessionId ?? audioPlayer.androidAudioSessionId,
        enabled: false,
        levels: equalizerLevels,
      ),
    );
    unawaited(
      _audioEffects.configureBassBoost(
        audioSessionId:
            _androidAudioSessionId ?? audioPlayer.androidAudioSessionId,
        enabled: false,
        strength: bassBoostStrength,
      ),
    );
    // 环绕同理：dispose 必须显式释放，否则释放sessionId 后效果器仍挂着
    // 已销毁会话，下次创建会话时系统可能复用旧强度（与低音增强同范式）。
    unawaited(
      _audioEffects.configureVirtualizer(
        audioSessionId:
            _androidAudioSessionId ?? audioPlayer.androidAudioSessionId,
        enabled: false,
        strength: surroundStrength,
      ),
    );
    // 桌面端清空 mpv 滤镜链（Android 走上面的通道 disable）。just_audio
    // 不公开平台实例，经在册登记表触达（见 mediakit_player.dart 补丁）。
    for (final player in MediaKitPlayer.activeInstances) {
      unawaited(player.setAudioEffectFilters(const []));
    }
    unawaited(_loudness.cancelAnalysis());
    unawaited(_loudness.releaseNative());
    unawaited(_superLyric.unregisterPublisher());
    _audioHandler.detachTransportControls();
    _audioHandler.detachVoiceSearch();
    _mediaKeyService.detach();
    disposeCarMediaCenter();
    unawaited(_audioHandler.close());
    unawaited(_desktopLyrics.hide());
    super.dispose();
  }
}

/// 是否远端音源（http/https）。本地文件虽然也经本机代理加载，但语义上
/// 仍是「本地」，两条路径的失败判定完全不同。
///
/// 库级函数（原 playback 分片内的 mixin 静态成员提升）：mixin 体访问
/// on 约束类的静态成员必须限定类名，而 playback/settings 两个分片都要
/// 用它做分流，提升到库级后引用方式不变（与本文件顶部「原类内 static
/// const 拆分后提升为库级常量」同一处理）。
bool _isRemoteAudioUrl(String url) =>
    url.startsWith('http://') || url.startsWith('https://');

/// PlayerController 的可变状态基座：全部字段与状态派生的基础成员集中于此，
/// 供同库 part 文件中的职责 mixin（on 本类）与 PlayerController 自身直接访问
/// （同库私有，零可见性改动）。
/// 跨分片引用的方法在此声明为抽象契约，由各职责 mixin 提供实现。
abstract class _PlayerControllerBase extends ChangeNotifier {
  _PlayerControllerBase(
    this._api,
    this._audioHandler, {
    Future<AudioSession> Function()? audioSessionProvider,
    PlaybackReportService? playbackReportService,
  })  : _audioSessionProvider =
            audioSessionProvider ?? (() => AudioSession.instance),
        _routeMonitor = AudioRouteMonitor(
          sessionProvider: audioSessionProvider ?? (() => AudioSession.instance),
        ),
        _playbackReport =
            playbackReportService ?? PlaybackReportService.instance {
    _playbackReport.attachApi(_api);
  }

  /// AudioSession 获取入口（可注入）。
  ///
  /// 打断/断连策略从 just_audio 收归控制器后（上游 3.3.0 `9426621`），
  /// 这段逻辑就成了「暂停/恢复」的唯一出处，必须能被单测观察与伪造事件；
  /// 直接写 `AudioSession.instance` 时测试只能走平台通道，无法断言。
  final Future<AudioSession> Function() _audioSessionProvider;

  /// 下载控制器（由 main.dart 在创建后注入，供 UI 访问下载功能）。
  DownloadController? downloadController;

  /// 缓存服务（由 main.dart 在创建后注入，用于歌词等缓存）。
  CacheService? cacheService;

  /// 本地音乐控制器（由 main.dart 在创建后注入，用于读取内嵌歌词等）。
  LocalMusicController? localMusic;

  /// VIP 领取任务（由 main.dart 在创建后注入，用于播放时按需领取 VIP）。
  VipBackgroundTask? vipClaim;

  final MusicApi _api;
  final MusicAudioHandler _audioHandler;
  final AudioEffectsService _audioEffects = AudioEffectsService();
  final DesktopLyricsService _desktopLyrics = DesktopLyricsService();
  final PlaybackHistoryService _historyService = PlaybackHistoryService();
  final PlaybackStatsService _statsService = PlaybackStatsService();
  final PlaybackReportService _playbackReport;

  /// 下一首播放地址预热（音质策略 P2）：切歌时直接命中，省一次解析往返。
  final UrlWarmCache _warmCache = UrlWarmCache();

  /// 正在预取的歌曲 key，避免同一首重复发起。
  final Set<String> _prefetching = <String>{};

  /// 预取代次：切号时递增，作废切号前发起、切号后才返回的在途预热地址
  /// （带旧账号签名，不得写进新会话的 [_warmCache]）。
  int _prefetchSerial = 0;
  final LoudnessService _loudness = LoudnessService();
  final SuperLyricService _superLyric = SuperLyricService();
  final BluetoothLyricsService _bluetoothLyrics = BluetoothLyricsService();
  final StatusBarLyricsService _statusBarLyrics = StatusBarLyricsService();
  double? _pendingGainDb; // 当前歌曲分析得到的待应用增益(dB)
  // 切歌竞态守卫:每次发起分析递增,回调比对序号,不一致则丢弃旧结果。
  int _loudnessSerial = 0;
  // 当前歌曲实际播放 URL,供"开关开启时分析当前歌曲"复用,避免重新解析。
  String? _currentLoudnessUrl;
  // 渡口效应缓解:分析开始后前 3s(墙钟时间)的中途增益做 EMA 低通滤波。
  // 问题:渡口等歌前奏安静,初步 LUFS 偏低 → 增益被推到 +6dB 极限,
  // 随分析推进 LUFS 回升 → 增益砸回 +1.69dB,用户听到大幅跳变。
  // 方案:墙钟时间 3s 内的中途增益做 EMA(α=0.3),平滑掉前奏导致的剧烈跳变。
  // 用墙钟而非音频时长:解码 27x 快,3s 音频 ~110ms 就解码完,按音频时长滤波
  // 窗口在用户听到第一个进度时就已关闭。按墙钟则覆盖用户实际听到的前 3 秒。
  // 最终值(isFinal)不滤波,保证精度。
  // _emaGainDb 为 null 表示尚未初始化(首次中途值直接采用,不滤波)。
  double? _emaGainDb;
  // 分析开始的墙钟时间戳,用于判断是否在 EMA 滤波窗口内。
  DateTime? _emaStartWallTime;

  late final StreamSubscription<Duration> _positionSub;
  late final StreamSubscription<Duration?> _durationSub;
  late final StreamSubscription<PlayerState> _stateSub;
  late final StreamSubscription<ProcessingState> _processingStateSub;
  late final StreamSubscription<PlayerException> _errorSub;
  late final StreamSubscription<int?> _androidAudioSessionSub;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;
  StreamSubscription<void>? _networkRestoredSub;
  StreamSubscription<AudioRouteChange>? _routeChangeSub;

  /// 音频断连/外放安全闸门的单点裁决核心（替代四个散落布尔）。
  final PlaybackGuard _guard = PlaybackGuard();

  /// becomingNoisy 快通道 + 设备增删兜底双源路由监听。
  final AudioRouteMonitor _routeMonitor;

  /// 仅测试注入的权威路由覆盖（桌面/AudioSession 不可用测试无法伪造插件）。
  @visibleForTesting
  AudioRouteSnapshot? testRouteSnapshot;

  /// 本应用最近一次主动暂停的时刻（[_detectUnexpectedEnginePause] 据此
  /// 排除自己发出的 pause 与迟到的 playerState 回调）。
  DateTime? _lastSelfPauseAt;

  final Stopwatch _positionClock = Stopwatch();
  // 平滑位置的上一次取值：用于过滤位置流的小幅倒退（音频缓冲/时钟抖动），
  // 避免歌词高亮和卡拉OK进度出现回跳。seek/换歌的大跨度回退会重建基线。
  Duration _lastSmoothPosition = Duration.zero;
  final _shuffleQueue = ShuffleQueue();

  /// 「下一首播放」待播段长度：队列中紧接当前曲（`currentIndex`）之后的
  /// `_pendingCount` 项是通过 [addSongsToQueue]/[insertNext]/[addToQueue]
  /// 排入的待播歌曲。连续多批插入都追加在该段末尾（FIFO），下一首先消费段首。
  ///
  /// 不变式（`currentIndex >= 0` 时）：`0 <= _pendingCount <=
  /// queue.length - 1 - currentIndex`；无当前曲时为 0。所有改变当前曲/队列
  /// 布局的路径（[playSong]、[replaceQueue]、[addSongsToQueue]、恢复队列）
  /// 都必须同步维护，详见各处注释。
  int _pendingCount = 0;

  /// 洗牌模式下本轮已由待播段播放过的队列下标：洗牌抽到它们时跳过，
  /// 避免待播项同轮重复。队列/洗牌重建或离开随机模式时清空。
  final Set<int> _shuffleSkippedIndices = <int>{};

  /// 当前「下一首播放」待播段长度（测试观察边界维护用）。
  @visibleForTesting
  int get pendingCount => _pendingCount;

  /// 高潮试听结束时间（播放到该时间自动暂停）。
  Duration? _climaxEndTime;

  /// 当前歌曲的高潮片段时间（用于进度条标记），可能为 null。
  SongClimax? climax;
  Timer? _completionFallbackTimer;

  /// 兜底 timer 建立时刻的引擎位置：曲末停滞 watchdog（playback 分片的
  /// [_PlayerPlayback._checkTailStall]）以它为基准判定「位置是否原地冻结」。
  Duration? _fallbackTimerBuiltAtPosition;

  /// 曲末停滞已复检次数与复检 timer（见 _checkTailStall）。
  int _nearEndStallChecks = 0;
  Timer? _nearEndStallRecheck;
  Timer? _listenTimeTimer;

  /// 播放缓存的延迟调度 timer：稳定播放 15s 后才落盘音频，避免快速切歌
  /// 反复下载浪费流量（切歌/换源/dispose 时取消，见 [_PlayerPlayback._schedulePlayCache]）。
  Timer? _playCacheTimer;
  DateTime? _listenTimeStartedAt;
  Duration _pendingListenTime = Duration.zero;
  /// 上次把听歌时长写入本地统计的锚点：按平台节流后增量累计（移动端
  /// [_statsListenFlushInterval]、桌面 [_statsListenFlushIntervalDesktop]），
  /// 彻底与服务端上报解耦（未登录/上报失败也照常统计，上游 c113193）。
  ///
  /// 不做节流的话，15s 检查间隔会变成「每 15s 重写一次 SharedPreferences」；
  /// Windows 端每次写都要整文件重编码，长会话下会造成周期性卡顿。
  DateTime? _statsListenAnchor;
  /// 最后一次心跳时刻：定时器每 15s 刷新，用来识别「两个采样点之间隔了
  /// 数倍心跳周期」的未观测空档（见 _PlayerSettings._absorbListenTimeStall）。
  DateTime? _listenTimeHeartbeat;
  /// 最后一次心跳时的播放位置：用来区分「进程没被调度，音频也停了」和
  /// 「进程没被调度，但音频一直在放」（后台长播时 Dart 侧被系统冻结、UI
  /// 线程被断点卡住）。只有后者才该把整段空档算成听歌时长。
  Duration? _listenTimeHeartbeatPosition;
  /// 听歌时长的时间源：默认墙钟；测试注入假时钟来模拟休眠/时钟跳变
  /// （sleep 30 分钟无法真实等待，见 `setListenClockForTest`）。
  DateTime Function() _listenClock = DateTime.now;
  bool _isReportingListenTime = false;

  /// 听歌等级上报的本地账本（单调递增基线，秒）及其所属会话标识。
  int _gradeLedgerSeconds = 0;
  String? _gradeLedgerSession;
  int _seekSerial = 0;
  bool _isSeeking = false;
  bool _isScrubbing = false;
  bool _isHandlingCompletion = false;
  String? _completedSongHash;

  // 私人 FM（酷狗官方「猜你喜欢」）会话状态：active 时队列末尾自动续批，
  // 且单曲循环/随机模式不改变 FM 的线性推荐语义（见 personalfm 分片）。
  bool _isPersonalFmActive = false;
  bool _isLoadingPersonalFm = false;
  int _personalFmRequestSerial = 0;
  /// 当前队列是否是「私人 FM 推荐批次」（与 [_isPersonalFmActive] 解耦）。
  ///
  /// FM 歌只带 hash，`Song.fromPersonalFm` 填的 album_id/album_audio_id 在
  /// 服务端查不到音源，所以解析播放地址必须走 `hashOnly`。切号时
  /// [resetPersonalFmForAccountSwitch] 会退出会话但**保留队列**（不打断正在
  /// 播的歌）——此时会话标记已是 false，若仍用 [_isPersonalFmActive] 决定
  /// hashOnly，这批歌换音质/重试/下一首就会解析失败。队列来源标记因此独立：
  /// 换队列时清、新 FM 会话开始时置。
  bool _isPersonalFmQueue = false;
  // 完成处理锁绑定的歌曲 hash：不同歌的完成互不吞（旧歌处理中，新歌
  // 又播完时放行新歌，旧流程靠 playSong 的 hash 自弃收敛）
  String? _handlingCompletedHash;
  String? _precachedForSongHash;
  bool _isPrecaching = false;
  bool _isAppForeground = true;
  bool _desktopLyricsPreviewVisible = false;
  /// 本次运行中用户在悬浮窗点了「关闭」：只在移动端临时隐藏，不写死持久化
  /// 开关；回前台或重新开启功能后恢复（上游 166e84b / issue #160）。
  bool _desktopLyricsUserDismissed = false;
  Duration? _pendingIdlePosition;
  Duration? _pendingInitialPosition;
  bool _disposed = false;

  /// 进行中的歌词拉取（按歌曲 hash 去重），防止进页兜底与并发触发重复请求。
  String? _lyricsFetchInFlightHash;

  /// 当前歌曲实际生效的歌词进度偏移（正 = 歌词提前，负 = 歌词延后）。
  ///
  /// 等于「全局基准 [globalLyricOffset] + 本曲增量」夹取到 ±[kLyricOffsetLimit]。
  /// 调节入口：移动端播放页「详情」弹层的「歌词进度」（另支持长按歌词行），
  /// PC 端封面开关列 `调` 按钮 / 歌词列表右键 / 桌面歌词悬浮窗快捷菜单；
  /// 全局基准在「设置 → 歌词设置 → 全局歌词偏移」调节。
  /// 实际生效位置是 [lyricPosition] —— 歌词定位与卡拉OK逐字进度必须同源，
  /// 否则会"换行已提前、扫字仍延后"。
  Duration lyricOffset = Duration.zero;

  /// 全局歌词进度偏移基准（正 = 歌词提前），对所有歌曲生效。
  ///
  /// 单曲调整保存的是相对本基准的增量（见 [_lyricOffsets]），因此调全局后
  /// 已单独校过的歌会一起平移，仍保留各自相对差。
  Duration globalLyricOffset = Duration.zero;

  /// 本次会话是否已调整过全局偏移：启动恢复是异步的，内存里用户刚调的
  /// 值优先于磁盘旧值（与逐曲映射的 putIfAbsent 同口径）。
  bool _globalLyricOffsetTouched = false;

  /// 逐曲偏移的持久化镜像（song.hash → 相对全局基准的增量毫秒）。
  ///
  /// 只在内存里维护，落盘见 [_persistLyricOffsets]，启动恢复见 [_restoreSettings]。
  final Map<String, int> _lyricOffsets = <String, int>{};

  Song? currentSong;
  List<Song> queue = const [];
  List<LyricLine> lyrics = const [];
  PlaybackMode playbackMode = PlaybackMode.playlistLoop;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;

  /// 播放进度专用通知（高频）。UI 进度条应监听此对象，勿依赖 [notifyListeners]。
  final ValueNotifier<Duration> positionListenable = ValueNotifier<Duration>(
    Duration.zero,
  );

  /// 请求主界面打开桌面歌词设置页（悬浮窗工具栏点击设置触发）。
  final ValueNotifier<bool> openLyricsSettingsRequest = ValueNotifier<bool>(
    false,
  );

  /// 请求主界面打开歌曲详情页（全屏播放页内嵌底栏点歌名/评论触发，
  /// 内嵌处拿不到内容区 Navigator，走 shell 统一消费）。
  /// shell 消费后置回 null；commentsTab 为 true 时落「评论」tab。
  final ValueNotifier<({Song song, bool commentsTab})?>
  openSongDetailRequest = ValueNotifier(null);

  /// 外部界面可注册该回调或者监听 [openLyricsSettingsRequest]。
  VoidCallback? onOpenDesktopLyricsSettings;

  /// 桌面歌词红心被点（主窗已校验点击的仍是当前歌曲）：由 main 执行
  /// 收藏切换与失败提示。收藏态查询/同步由 main 直接经
  /// [syncDesktopLyricsLikeState] 下发（main 同时握着 AuthController 与
  /// PlayerController，PlayerController 不依赖 AuthController）。
  Future<void> Function(Song song)? onDesktopLyricsToggleLike;

  bool isPlaying = false;
  bool isBuffering = false;
  bool isPreparing = false;

  /// 上一事件周期的播放态副本，专供桌面滤镜链重放判跃迁（见 _stateSub
  /// 监听里的 false→true 钩子）：isPlaying 在监听入口已被本事件覆盖，
  /// 不能拿它当历史态。
  bool _isPlayingForDesktopFilters = false;

  /// 换源深度计数（并发 playSong 各自持有 +1/-1）。
  ///
  /// 曾经是共享 bool：快速连点切歌时，先启动的 playSong 在 await 中被
  /// 后启动者抢先，其 finally 会把后者仍需的"换源中"状态提前清除，
  /// completed 守卫失效。计数化后状态只在最后一个在途加载结束时归零。
  int _changingSourceDepth = 0;

  /// 连续「网络/解码类」播放失败次数（任一曲成功起播即归零）。
  ///
  /// 只统计 [_kAutoSkipFailureThreshold] 关心的那一类失败：确定性无音源
  /// （[NoPlayableSourceException]）不进这个计数——它不能作为「网络好不好」
  /// 的证据，混进来会给随后的网络失败白送次数、把 3 次的保守阈值提前打满。
  int _consecutivePlayFailures = 0;

  /// 本轮失败 streak 内已自动跳过的曲数：上限为队列长度——整轮都失败就
  /// 停下报错，不做无限循环（坏源/断网时"跳一次失败一次"会瞬间扫光队列）。
  int _autoSkippedInStreak = 0;

  /// 本轮 streak 内因「确定性无音源」已自动跳过的曲数（与
  /// [_autoSkippedInStreak] 分账，见 [_kMaxNoSourceSkipsPerStreak]）。
  int _autoSkippedNoSourceInStreak = 0;

  /// 本轮失败 streak 内是否已为「本地文件不存在」触发过重扫。
  ///
  /// 一次失败往往连跳好几首（整个目录被挪走），逐首重扫会让扫描器被反复
  /// 抢占；这里只在首首失败时触发一次，成功起播后重新放开。
  bool _localRescanRequested = false;

  /// 本地文件存在性探测（单测注入点，默认走真实异步 IO）。
  ///
  /// 生产实现必须是异步 [File.exists]：桌面 NAS/UNC 失联路径的一次探测
  /// 可能秒级阻塞，绝不能同步 `existsSync` 压主 isolate。单测跑在
  /// FakeAsync 里，真实磁盘 IO 的 Future 永远等不到完成（见
  /// player_local_source_failure_test 既有注释），注入假实现才能确定
  /// 性驱动各分支——与本类 `bluetoothLyricNow` 同款注入范式。
  @visibleForTesting
  Future<bool> Function(String path) localFileExistsProbe =
      (path) => File(path).exists();

  /// 本地音源确定性失败时触发一次本地库重扫（每次失败 streak 只触发一次）。
  ///
  /// 只对「文件不存在」触发：格式不支持与库内容无关，重扫纯属白跑；
  /// 而文件消失往往意味着整个目录被挪走，重扫能把整片失效条目收敛掉，
  /// 用户不用手动去设置里点扫描。
  ///
  /// 放在基类：除了失败收尾（playback 分片的 _registerPlaybackFailure），
  /// [_resolveLocalSourceUrl] 的陈旧条目兜底命中也要触发（原 playback
  /// 分片成员上移，语义不变）。
  void _scheduleLocalRescanAfterMissing() {
    if (_localRescanRequested) return;
    final controller = localMusic;
    if (controller == null) return;
    _localRescanRequested = true;
    _nextLog('本地文件缺失，触发本地库重扫');
    unawaited(controller.scanLocalMusic());
  }

  /// 本地音源起播前的确定性检查，返回真正交给引擎的地址。
  ///
  /// 抛出的两类异常都由调用方（playSong / _reloadCurrentSongForQuality）
  /// 的 catch 收口，走「一次即判跳过」：
  /// - [LocalAudioFormatException]：当前内核没有该后缀的解析器（Android 上的
  ///   APE/WMA/AIFF 等），交给引擎只会换来一句 `Failed to open`；
  /// - [LocalAudioMissingException]：裸路径读不到、也没有可回退的媒体库地址。
  ///
  /// 注意三点：
  /// 1. **格式检查排在可读性之前**——格式不支持时文件通常是在的；
  /// 2. 存在性检查用异步 [File.exists]：桌面 NAS/UNC 失联路径的一次探测
  ///    可能秒级阻塞，不能压主 isolate（旧实现是 existsSync）；
  /// 3. 裸路径读不到时的回退顺序：`song.localContentUri` →
  ///    [LocalMusicController.contentUriForPath]（升级前的陈旧条目）。
  ///    分区存储下 Android 10 只有 content URI 能读，交给引擎时由
  ///    `MusicAudioHandler` 直接透传（不进本地文件代理）。
  Future<String> _resolveLocalSourceUrl(Song song, String path) async {
    final reason = unsupportedLocalAudioReason(path);
    if (reason != null) {
      _nextLog('本地音源格式不支持: ${song.title} → $reason');
      throw LocalAudioFormatException('《${song.title}》$reason');
    }
    if (await localFileExistsProbe(path)) return path;
    final fromEntry = song.localContentUri;
    if (fromEntry != null && fromEntry.isNotEmpty) {
      _nextLog('本地路径不可读，回退条目媒体库地址: ${song.title} → $fromEntry');
      return fromEntry;
    }
    final fromLibrary = localMusic?.contentUriForPath(path);
    if (fromLibrary != null && fromLibrary.isNotEmpty) {
      _nextLog('本地路径不可读，回退媒体库地址(库内查找): ${song.title} → $fromLibrary');
      // 陈旧条目兜底命中说明队列里的裸路径已落后于库状态（升级前落盘的
      // 条目没有 localContentUri）：顺手触发一次重扫收敛库，后续条目
      // 重新序列化时就会带上地址（条目自带地址的上一分支则无需重扫）。
      _scheduleLocalRescanAfterMissing();
      return fromLibrary;
    }
    _nextLog('本地音源文件缺失: ${song.title} → $path');
    throw LocalAudioMissingException(path);
  }

  /// 无音源跳过这一路自己的墙钟起点：与 [_autoSkipStreakSince] 分开，
  /// 否则一条 streak 被另一类跳过提前起算/超时，误伤另一类的预算。
  DateTime? _noSourceSkipStreakSince;

  /// 连续「曲末停滞 watchdog 强制推进」次数（[_tryConsumeNearEndSkipBudget]）。
  ///
  /// 不随 playSong 成功清零（那会让系统性坏尾每首起播成功就重置预算、
  /// 无限静默跳歌），只在自然 completed、或「引擎已到真实 EOF 的曲末解码
  /// 错误」时重置——后者是正常播完，见 [_handleMidPlaybackError]。
  int _consecutiveNearEndSkips = 0;

  /// 曲末跳过这一路自己的墙钟起点，与 [_autoSkipStreakSince] 分开：[_autoSkipStreakSince]
  /// 会被 playSong 起播成功清空，而曲末跳过后必然跟一次成功的 playSong——共用
  /// 字段会让墙钟预算每次都被重置、永远判不出「超预算」。
  /// 本字段同样在起播成功时重新起算（playSong），只累计同一首歌内的重试风暴；
  /// 跨曲的坏尾爆发由 [_consecutiveNearEndSkips] 的次数上限兜住——两者若一起
  /// 只在自然 completed 清，就会在「曲末失败」这条路上永远清不掉而锁死预算。
  DateTime? _nearEndSkipStreakSince;

  /// 本轮 streak 第一次自动跳过的时刻：与 [_kAutoSkipWallClockBudget]
  /// 一起限制整轮跳过的墙钟时长（次数上限之外的另一道保险）。
  DateTime? _autoSkipStreakSince;
  bool addListeningTimeEnabled = true;

  /// 播放页是否保持屏幕常亮（仅 Android 生效，其余平台无原生实现）。
  ///
  /// 真实生效条件是 [keepScreenOnEnabled] **且** [isPlaying]：暂停/停播时
  /// 交回系统休眠。历史上是无条件常亮，导致暂停后停在播放页仍在烧屏。
  bool keepScreenOnEnabled = true;

  /// 歌词页底部是否显示上一首/下一首切歌键（issue #3）。
  ///
  /// 默认 false = QQ 音乐原版底栏观感；仅移动端歌词页消费（竖屏及非车机
  /// 横屏；桌面/车机分栏布局自带完整控制区），设置入口在 设置-播放
  /// （仅手机/平板形态展示，PC 与车机隐藏）。
  bool lyricPageSkipButtonsEnabled = false;

  /// 播放页歌词动效样式（issue #26）。
  ///
  /// 默认 [LyricMotionStyle.standard]（现有样式，性能最好）；
  /// [LyricMotionStyle.lively] = Apple Music 风，当前句弹性放大、上下行
  /// 轻微模糊渐隐。移动端歌词页与 PC 播放页共用；桌面歌词悬浮窗与车机
  /// flutter_lyric 视图暂不跟进。
  LyricMotionStyle lyricMotionStyle = LyricMotionStyle.standard;

  /// 播放页歌词外观：字重 / 对齐 / 行距（issue #42）。
  ///
  /// 默认 [LyricAppearance.defaults] = 标准档（900/700），与改动前不完全
  /// 相同：车机分栏非当前行 800→700，译文/音译跟随非当前行字重。车机分栏
  /// 歌词面板与移动端歌词列表共同消费，落盘见 [_lyricAppearanceSettingKey]。
  LyricAppearance lyricAppearance = LyricAppearance.defaults;

  /// 车机播放页版式（issue #42 第三条）：沉浸（md3Music 风）或分栏。
  ///
  /// 只影响「车机模式 + 横屏」的播放页；PC 播放页与手机竖屏不受影响。
  /// 默认 [CarPlayerLayout.immersive] —— issue 里作者贴的就是这套版式。
  CarPlayerLayout carPlayerLayout = CarPlayerLayout.immersive;

  /// 启动播放来源（issue #43）：默认 [StartupPlaySource.lastSession]
  /// 保持旧行为（有上次快照就续播，否则播每日推荐）。
  StartupPlaySelection startupPlaySelection = const StartupPlaySelection();

  /// 搜索点歌时是否用搜索结果替换整个播放队列（issue #6-3）。
  ///
  /// 默认 false = 只把点中的歌插入当前播放队列并立即起播（不打断正在听的
  /// 歌单）；true = 旧行为，把整页搜索结果当作新播放队列。
  /// 只影响搜索页单曲点击；听歌识曲恒为插入语义，不受此开关影响。
  bool searchPlayReplaceQueue = false;

  /// 语音点歌（系统助手/车机语音）的播放策略，见
  /// [_voiceSearchModeSettingKey] 与 _PlayerVoiceSearch.voiceSearchPlay。
  ///
  /// `'all'`（默认）= 搜索结果整体替换播放队列；
  /// `'first'` = 只播首曲，插到当前曲目之后、不动正在听的歌单。
  /// 归一化只认 `'first'`，其余一律回落 `'all'`（见 setVoiceSearchMode）。
  String voiceSearchMode = 'all';

  /// 是否在歌单/专辑歌曲列表中显示已下架/无版权（hash 为空）的歌曲。
  ///
  /// 默认 false = 隐藏（当前行为，仅在列表上方提示数量）；
  /// true = 按原始顺序置灰显示、不可播放，方便用户找其他版本。
  bool showUnavailableSongs = false;

  /// 默认 320K（高品音质）：
  /// 128K 起播体验差，320K 在正常网络下起播速度差异可忽略。
  /// 已设置过的用户从持久化读取，不受此默认值影响。
  AudioQuality audioQuality = AudioQuality.high;

  /// 按曲记忆本会话内「上次成功起播的档位」（音质策略 P0）。
  /// key = song.hash（空则 id）。同曲重播直接用有效档，不再重复试探降级链。
  /// 仅内存不落盘：跨会话网络/版权状况可能变化，旧记忆可能已失效。
  final _effectiveQuality = <String, AudioQuality>{};

  /// 当前歌曲服务端实际返回的码率（null = 接口未提供/本地音源）。
  int? get currentActualBr => PlaybackQualityStatus.instance.actualBr;

  /// 当前歌曲服务端实际返回的格式（"mp3"/"flac"，null = 未知）。
  String? get currentActualFormat => PlaybackQualityStatus.instance.actualFormat;

  /// 当前歌曲实际音质标签：仅在服务端实际档位低于设置档位时非空
  /// （如请求 FLAC 实际 320K），用于音质菜单展示「假无损」。
  String get currentActualQualityLabel =>
      PlaybackQualityStatus.instance.labelFor(audioQuality);

  /// 刷新当前歌曲的实际码率/格式（本地音源传 null 清空）。
  void _setActualQuality({int? br, String? format}) {
    PlaybackQualityStatus.instance.update(br: br, format: format);
  }

  /// 是否开启音质智能切换（播放失败时自动降级重试）。
  /// 默认开启：首次失败的降级自动生效。
  /// 已设置过的用户从持久化读取，不受此默认值影响。
  bool smartQualityEnabled = true;

  /// 自适应降档（音质策略 P1）：移动网络或蓝牙输出时把无损自动降到 320K。
  /// 只降不升，Wi-Fi + 有线/扬声器下始终按用户设置原样生效。
  bool adaptiveQualityEnabled = true;

  /// 蓝牙输出时仍然请求无损。默认关闭：A2DP 链路本身有损，
  /// 无损经蓝牙传输没有实际收益，还会增加缓冲与弱网卡顿。
  bool allowLosslessOnBluetooth = false;

  /// 移动数据下是否允许后台缓存（下一首预缓存 + 播后缓存）。
  ///
  /// 默认 false = 仅 WiFi/有线/未知网络预缓存，蜂窝网络只预取歌词
  /// （歌词几 KB 不计），不下载音频（几十 MB），避免移动流量翻倍。
  bool allowCellularPrecache = false;

  /// 当前网络是否允许后台下载音频（预缓存 + 播后缓存）。
  ///
  /// 默认仅 WiFi/有线/未知网络允许；蜂窝网络需用户显式放行
  /// （[allowCellularPrecache]）。未知网络（单测/桌面无 NM 环境）
  /// 按放行处理，避免误杀。
  bool get isAudioPrecacheAllowed =>
      allowCellularPrecache || !NetworkMonitor.instance.isCellular;
  bool autoPlayOnStartupEnabled = false;
  bool hasRestoredPlaybackState = false;
  double playbackSpeed = 1.0;
  bool equalizerEnabled = false;
  List<int> equalizerLevels = List<int>.of(_defaultEqualizerLevels);
  String equalizerPresetName = '平直';
  EqualizerConfig equalizerConfig = EqualizerConfig.fallback(
    _defaultEqualizerLevels,
  );
  bool bassBoostEnabled = false;
  double bassBoostStrength = 0.45;
  bool surroundEnabled = false;
  double surroundStrength = 0.6;
  bool audioInterruptionEnabled = true;
  bool autoResumeAfterInterruption = false;
  bool autoPlayOnDeviceConnected = false;

  /// 蓝牙/耳机断开（becomingNoisy）时是否立即停止播放，防止误外放。
  ///
  /// 默认 **true**：Android 在蓝牙掉线/拔耳机时会把音频改路由到扬声器继续播，
  /// 车机熄火、走出车外就变成手机外放（上游 3.3.0 `56d0c9f` 修的就是这个）。
  /// 关闭后回到旧行为：断开时按 [autoResumeAfterInterruption] 决定是否恢复。
  bool autoPauseOnDeviceDisconnect = true;
  bool bluetoothLyricsEnabled = false;

  /// 手环/AVRCP 歌词标题同步：开启后 MediaSession 的 title 为当前歌词行
  /// （见 [MusicAudioHandler.setBluetoothLyricsTitleSync]）。
  ///
  /// 仅在 [bluetoothLyricsEnabled] 为真时在设置页可见、也才真正生效：
  /// 下发 handler 的是两者的合成开关（关闭车载蓝牙歌词后 title 立即回落
  /// 歌名，不会因为开关被隐藏而无法关闭）。默认开启：普通蓝牙车机/手环
  /// 多只读 AVRCP 标题，不开主开关时合成开关为假、不会下发，只有打开
  /// 车载蓝牙歌词后标题同步才自动生效。
  bool bluetoothLyricsTitleSyncEnabled = true;
  bool desktopLyricsEnabled = false;

  /// 状态栏悬浮歌词设置（issue #45，Android）：贴状态栏的独立悬浮层，
  /// 与 [desktopLyricsSettings] 互不影响。
  StatusBarLyricsSettings statusBarLyricsSettings =
      const StatusBarLyricsSettings();

  // 平台出厂默认：桌面透明双行两端对齐 / 移动（Android）半透双行。
  // 不能用 const 默认构造——移动端首启即应是 50% 背景（构造默认透明度 0 是桌面值）。
  DesktopLyricsSettings desktopLyricsSettings =
      DesktopLyricsSettings.platformDefault(isDesktop: isDesktopFormFactor);

  /// 用户音量（0..1）：UI 滑杆/快捷键的唯一真相源。
  /// 引擎实际音量 = 用户音量 × 响度系数（见 _applyLoudnessGain），
  /// 两通道分开后互不覆盖，滑块不再自己跳。
  double userVolume = 1.0;

  /// 音量落盘防抖（见 _PlayerPlayback.setUserVolume）与最近落盘值。
  Timer? _volumePersistDebounce;
  double _persistedUserVolume = 1.0;

  /// 歌词偏移落盘防抖（见 _PlayerLyrics.setLyricOffset）：`− / +`
  /// 长按连调 130ms 一步，直接落盘的话 20 秒长按≈150 次磁盘写。
  /// 首调立即写（单击语义不变），窗口内后调合并为一次尾写。
  Timer? _lyricOffsetPersistDebounce;
  bool _lyricOffsetPersistDirty = false;

  // SuperLyric/蓝牙歌词同步状态
  int _lastSuperLyricIndex = -1;
  bool _lastSuperLyricPlaying = false;
  int _lastBluetoothLyricIndex = -1;
  bool _lastBluetoothPlaying = false;

  /// 上一条蓝牙 metachanged 广播的发送时刻（行变化广播与行内心跳共用）。
  ///
  /// 心跳节流以它为基准：同一歌词行内车机端需要连续 position 才能滚动
  /// （issue #22），但行变化广播刚发过就直接复用其时间戳，避免背靠背
  /// 重复发送；null 表示从未发送/切歌后待发。
  DateTime? _lastBluetoothBroadcastAt;

  /// 心跳节流时钟（[DateTime.now]）。仅测试可覆盖，避免真实等待 1s。
  @visibleForTesting
  DateTime Function() bluetoothLyricNow = DateTime.now;

  int _lastDesktopLyricIndex = -1;

  // 状态栏歌词同步状态（见 _PlayerLyrics._syncStatusBarLyricsFromPosition）：
  // 是否已上屏、上次文本、上次歌曲身份（切歌要刷新）。
  bool _statusBarLyricsShown = false;
  String? _lastStatusBarLyricText;
  String? _lastStatusBarLyricSongIdentity;

  // 系统媒体会话歌词（LyricInfo/extras）同步状态。与蓝牙广播是两条独立
  // 通道（系统歌词不依赖蓝牙歌词开关），逻辑见
  // _PlayerLyrics._syncMediaSessionLyricFromPosition。
  /// 上一条歌词元数据所属的歌曲身份（切歌判定，见 `_songIdentity`）。
  String? _mediaSessionLyricSongIdentity;

  /// 上一条推送的歌词行索引（-1 = 已清空/从未发布）。
  int _mediaSessionLyricIndex = -1;

  /// 上一次同步时的播放态：false→true 视为恢复播放，需重推当前行。
  bool _mediaSessionLyricPlaying = false;

  /// 上一次同步的歌词列表（identity 比较：列表换新才需要重推/重新取值）。
  List<LyricLine>? _mediaSessionLyricLines;

  /// 偏移变更后需要强制重推一次媒体会话歌词（整首 LRC 时间轴已重排，
  /// 但当前行号可能没变）。不能直接清空 `_mediaSessionLyricIndex`：
  /// 切歌时它也走偏移重载，提前置 -1 会跳过「清空上一首歌词」分支。
  bool _mediaSessionLyricRefreshPending = false;

  /// 整首 LRC 缓存及其来源列表：只在歌词列表换新时格式化一次，
  /// 不随位置 tick 重复拼接（见 _PlayerLyrics 的 `_mediaSessionFullLrc`）。
  List<LyricLine>? _mediaSessionFullLrcSource;
  /// 缓存对应的歌词偏移：偏移变化后整首 LRC 的时间轴也要重排，
  /// 否则车机按全量 LRC + 原始进度滚动时会忽略用户的延迟补偿。
  Duration _mediaSessionFullLrcOffset = Duration.zero;
  String? _mediaSessionFullLrcCache;

  /// 已下发给 handler 的「车载蓝牙歌词 && 手环标题同步」合成开关值，
  /// 用于避免设置恢复/重复 set 时无意义地跨对象调用（也保证默认关闭
  /// 时不触碰 handler）。
  bool _bluetoothLyricsTitleSyncApplied = false;

  Timer? _autoResumeTimer;

  // ---- 音频打断 / 断连保护状态 --------------------------------------------
  //
  // 焦点阶段、暂停原因、断连挂起与路由一致性统一由 [_guard] 裁决；
  // 控制器只保留企图代次、自动恢复代次与被动暂停探测时间戳。

  /// 自动恢复定时器代次：重启定时器或用户手动操作时递增，
  /// 使已排队的旧回调自行失效（定时器本身 cancel 不足以覆盖 await 之后）。
  int _autoResumeSerial = 0;

  /// 播放意图代次：**每次用户显式操作播放**（点歌/播放键/上一首下一首）递增。
  ///
  /// 意图在任何网络或音源加载**之前**登记；加载完成时比对代次，不一致就
  /// 放弃起播。这是「加载完成不得授予新权限」的唯一判据——用户的暂停、
  /// 断连都体现为代次推进，在途请求自然作废。
  int _playbackIntentSerial = 0;

  /// 仍在途的起播意图（用于判断「要不要在打断结束后恢复」）。
  int? _pendingPlaybackIntent;

  // ---- 播放进度持久化（全局单点：最后在播那首 + 位置）--------------------

  /// 从磁盘恢复出来、尚未作用到音频引擎上的进度。
  ///
  /// 恢复时音源还没加载，此刻 seek 无效；由 [resumePlayback] 在第一次
  /// `playSong` 时作为 `initialPosition` 带进去，用过即清。
  ///
  /// **同时它也是「恢复位置的内存真相」**：冷启动后引擎无音源（idle），
  /// 任何一次空载回调上报的 position 都是 0，一旦采信就会把恢复出来的
  /// 位置冲掉——界面立刻变 00:00，用户点播放也从头开始。见
  /// [_shouldAdoptEnginePosition]。
  Duration? _resumePosition;

  /// 是否有待应用的恢复进度（即「恢复出来的位置还没交给引擎」）。
  ///
  /// 现状：**只有回归用例在读**（上游 `c113193` 引入后同样没有任何 UI 调用方）。
  /// 它描述的是恢复链的内部时刻，不是产品状态；若将来要做「上次听到 03:12」
  /// 这类提示，直接接这个 getter 即可，无需再推算。
  bool get hasPendingResumePosition => _resumePosition != null;

  /// 引擎上报的位置此刻能否采信为 UI 基准。
  ///
  /// 引擎 idle 意味着**根本没有装载音源**，此时上报的 position 恒为 0，
  /// 它不是用户听到的位置。两类场景都会踩到：
  /// - 冷启动恢复：恢复进度还在 [_resumePosition]，尚未交给引擎；
  /// - 系统回收前台服务 / 主动 stop：本轮听到的位置还在内存 [position] 里。
  ///
  /// 音频服务绑定、通知栏媒体键、后台服务重建等任何一次空载回调，都会走
  /// positionStream/playerStateStream 监听里的 `_setPositionBase(...)`；
  /// 一旦采信这个 0，界面立刻变 00:00，用户点播放也从 0 起播（见
  /// [togglePlay] 的 idle 分支）。
  ///
  /// 车机之所以「看起来正常」：开机自播走 [resumePlayback]，恢复位置从
  /// [_resumePosition] 直接进引擎，不经过内存里的 position；手机没有自播、
  /// 由用户点播放时才暴露成「从头播」。
  ///
  /// 所以：引擎 idle 且内存里还有非零基准（待恢复进度或本轮位置）时，
  /// 不接受引擎上报。
  bool _shouldAdoptEnginePosition() {
    if (audioPlayer.processingState != ProcessingState.idle) return true;
    if (_resumePosition != null) return false;
    return position <= Duration.zero;
  }

  /// 引擎里**当前实际持有**的那首歌的 hash（`loadSong` 成功后才更新）。
  ///
  /// 切歌时 [currentSong] 会先变，音源要等网络解析完才换；这个窗口里
  /// `audioPlayer.position` 仍属于上一首。写进度前必须比对它，否则会把
  /// 旧歌位置记到新歌 hash 上（弱网切歌 + 退后台立即落盘最容易踩）。
  String? _positionOwnerHash;

  Timer? _positionSaveTimer;

  Duration? sleepTimerRemaining;
  Timer? _sleepTimer;
  Timer? _saveStateTimer;
  DateTime? _sleepTimerEnd;
  bool _sleepFinishCurrentSong = false;
  bool _sleepFinishCurrentSongOption = false;
  String? errorMessage;

  /// 控制器最近一次播放失败已弹出（或即将弹出）的友好 Toast 文案。
  ///
  /// [errorMessage] 保存的是原始异常（`error.toString()`），页面层无法据此
  /// 判断控制器是否已经给出「《歌名》暂无可播放音源」这类友好提示；若页面
  /// 再用原始异常弹一次 Toast，单例 Toast 会把友好文案直接盖掉。
  /// 本字段由 `_registerPlaybackFailure` 等失败收尾写入，页面（如歌单页
  /// `_showPlaybackErrorIfNeeded`）据此跳过重复提示；每轮 playSong 起播时
  /// 清空，成功起播后保持为 null。
  String? lastPlaybackFailureToast;

  /// 曲末跳过预算耗尽标记：与 [errorMessage] 同设不同命。
  ///
  /// 耗尽态沿用 errorMessage 做移动端持久提示，但它不是“可重试的网络错误”——
  /// 网络恢复钩子（[_networkRestoredSub]）必须跳过它，否则任何一次切网都会把
  /// 停在曲尾的歌从头重播（playSong 不带定位 → 回 0）。只在新起播/自然播完清。
  bool _tailSkipExhausted = false;
  int? _androidAudioSessionId;

  /// 当前这次起播是不是「自动恢复」发起的（watchdog / 网络恢复钩子）。
  ///
  /// 播放中断发生在起播之后，`_handleMidPlaybackError` 无法从参数知道这次
  /// 播放的来源，只能靠起播时记下的标记：自动恢复的失败不能计进用户可见的
  /// 失败 streak（否则每 5s 一次重试会在 10s 内打满阈值，把队列静默推走）。
  bool _currentPlaybackIsAutomatic = false;

  /// 「下一次 playSong 是自动恢复发起」的登记位（由 [_playAutomaticRecovery]
  /// 置位、playSong 进门即消费）。见上面两个字段的注释。
  bool _nextPlaybackIsAutomatic = false;

  /// 自动恢复专用起播入口：mark 一下来源再走正常 playSong。
  ///
  /// 不给 playSong 加参数，是因为仓库里有十几份 `implements PlayerController`
  /// 的测试替身写了显式签名，加可选参数会让它们全部编译失败。
  Future<void> _playAutomaticRecovery(
    Song song, {
    Duration? initialPosition,
  }) async {
    _nextPlaybackIsAutomatic = true;
    try {
      await playSong(
        song,
        isRetry: true,
        initialPosition: initialPosition,
        userInitiated: false,
      );
    } finally {
      _nextPlaybackIsAutomatic = false;
    }
  }

  /// 诊断日志去重：上一次已记录的「引擎 playing/processingState」组合。
  String? _lastStateTrace;

  /// 诊断日志去重：已记录过曲尾判定的歌曲 hash（每首歌只记一次）。
  String? _endOfSongLoggedForHash;

  bool get _isChangingSource => _changingSourceDepth > 0;

  /// 构造函数两路 unawaited 启动恢复（设置 / 播放状态）的完成信号。
  ///
  /// 启动消费方（首页开机自启播放，见 HomePageState._checkAndAutoPlay）在
  /// 触发播放前必须 `await startupRestored`：冷启动磁盘繁忙时
  /// SharedPreferences 首次加载可能慢于首页首帧，若每日推荐先起播、
  /// [_PlayerSettings._restorePlaybackState] 晚到，恢复会用上次队列整队
  /// 覆盖在播会话，在途的地址解析/曲末切歌落地时又被 playSong 的「已切歌」
  /// 守卫放弃 —— 表现为开机自启静默失败、或播完第一首就停在曲尾。
  final Completer<void> _settingsRestored = Completer<void>();
  final Completer<void> _playbackStateRestored = Completer<void>();

  /// 两路启动恢复是否都已收尾（含「无持久化状态」的空恢复与读取失败）。
  ///
  /// 只用 `whenComplete` 放行、不在恢复内部自己 complete：恢复方法里有多处
  /// 提前 return，逐个补 complete 迟早漏一个，等待方会永久挂起。
  ///
  /// **必须用 `async` 包一层，不能直接 `=> Future.wait([...])`。**
  /// `Future.wait` 的返回类型是 `Future<List<void>>`，而 `void` 是 top type，
  /// 它能静默赋给 `Future<void>`，编译期毫无提示；但调用方在 `Future<void>`
  /// 静态视角下写 `.timeout(.., onTimeout: () {})` 时，运行期泛型实参取自
  /// 接收者的 reified 类型 `List<void>`，于是要校验 `() => FutureOr<List<void>>`，
  /// `() => Null` 不满足 → 抛 `TypeError`（报错原文里 onTimeout 的形参类型是
  /// `(() => FutureOr<List<void>>)?`）。该异常在 await 处直接抛出，首页自启
  /// （issue #41）会连一次都不播。
  Future<void> get startupRestored async {
    await Future.wait<void>([
      _settingsRestored.future,
      _playbackStateRestored.future,
    ]);
  }

  /// 曲末自动切歌诊断日志。实机排查「播完不跳下一首」时唯一需要过滤的通道：
  ///
  ///   adb logcat -s flutter | findstr shiyin
  ///
  /// 覆盖链路：引擎状态上报 → 接近曲尾/兜底 timer 是否建立 → completed 是否
  /// 到达、被哪道守卫拦截 → 完成处理选了哪个分支 → playSong 是否真的起播。
  /// 日志量按每首歌个位数行控制（状态变化才记、每首歌只记一次曲尾判定）。
  void _nextLog(String message) {
    debugPrint('[shiyin][next] $message');
  }

  /// 诊断快照：一次打印推进判定所需的关键字段。
  String _nextSnapshot() {
    return 'song=${currentSong?.title ?? '-'} '
        'enginePos=${audioPlayer.position.inMilliseconds}ms '
        'uiPos=${position.inMilliseconds}ms dur=${duration.inMilliseconds}ms '
        'ctrlPlaying=$isPlaying enginePlaying=${audioPlayer.playing} '
        'state=${audioPlayer.processingState.name} '
        'preparing=$isPreparing chgDepth=$_changingSourceDepth';
  }

  /// 「起播请求」等待平台确认的上限。
  ///
  /// Android 原生 just_audio 的 `play(Result)` 只在两种情况下回执：playWhenReady
  /// 本已为真，或曲目走到 STATE_ENDED（见 just_audio AudioPlayer.java:971-986，
  /// playResult 只在 STATE_ENDED/dispose 处 complete）。而本工程起播前刚
  /// pause 过（playSong 切新歌会先暂停旧歌），于是 `AudioPlayer.play()` 的
  /// Future 会一直挂到曲末——实机日志已经证实：`playSong 起播成功` 与
  /// `completed` 落在同一毫秒。
  ///
  /// 挂起本身不影响出声（Java 侧已 setPlayWhenReady(true)），但 await 它会把
  /// 调用方的收尾拖到曲末（playSong 的 finally → [_changingSourceDepth] 保持 1）：
  /// 1. completed 分支被 `!_isChangingSource` 整条挡掉，自动下一首只能靠曲末
  ///    兜底推进（3.0.3 兜底被 isPlaying 判活关掉 → 手机"播完不跳下一首"）；
  /// 2. [_handleMidPlaybackError] 同样被挡，播放中断流/解码失败被静默吞掉
  ///    （界面假播放、无提示、不自动跳过）；
  /// 3. 单曲循环重播、切音质重载的收尾同样被拖到曲末。
  ///
  /// 故统一给「平台确认」设上限：超时按"已起播"处理（引擎侧确实已在播，
  /// 当失败处理会误伤正常播放）。超时后额外复核一次引擎侧 `playing`：
  /// 若引擎静默（会话被抢/未 ready 又不抛错的未来路径），返回
  /// [PlayConfirm.timeoutSilent]，调用方不清失败计数、不记历史。
  static const Duration _kPlayConfirmTimeout = Duration(seconds: 2);

  /// 发起播放，只在有界时间内等待平台确认（理由见 [_kPlayConfirmTimeout]）。
  ///
  /// 返回值区分四种结局：平台确认成功、超时但引擎已在播（等同成功）、
  /// 超时且引擎静默（调用方不应按成功记账）、被状态机拒绝（同上）。
  /// 复核必须同时看 `playing` 和 `processingState`：just_audio 在调用 play()
  /// 后立刻把 playing 置 true（loading/idle 也一样），只看 playing 会把
  /// “还在加载”或“加载报错回到 idle”误判成已起播。只有 ready/buffering 且
  /// playing=true 才算真正接受播放；缓冲中 playing 仍为 true，慢网不受影响。
  ///
  /// [expectedIntent]：调用方在**进入网络/音源加载之前**登记的企图代次。
  /// 加载期间用户可能暂停、切歌或断开蓝牙，那些操作都会推进
  /// [_playbackIntentSerial]；代次对不上就说明这次起播已经失去授权，
  /// 直接返回 [PlayConfirm.blocked] 而不出声。这是「加载完成不得授予新权限」
  /// 的唯一执行点（上游 3.3.0 `9426621`）。
  ///
  /// [origin]：播放来源，所有出声请求都经 [_guard.decide] 单点裁决。
  /// 默认 automatic：内部流程（自动恢复/切歌/重载）不得借机解除断连挂起。
  ///
  /// [allowDuringInterruption]：只有「阻止打断」模式下的主动对抗恢复才为真。
  Future<PlayConfirm> _requestPlayback({
    int? expectedIntent,
    PlayOrigin origin = PlayOrigin.automatic,
    bool allowDuringInterruption = false,
  }) async {
    // 冷启动过闸竞态：playback.paused_by_disconnect 由 _restoreSettings 读回后
    // 才写入 _guard.lastPause；系统媒体 PLAY / 深链若早于设置恢复到达，闸门
    // 看到 lastPause==null 就会放行外放并清掉磁盘标记。仅当「设置未恢复且
    // 内存尚无暂停归因」这一真正竞态窗口，外部来源才按首页开机自启同一口径
    // 有界等待启动恢复；userTap 与内部自动流程不等（也不让设置恢复自身
    // 的恢复播放自死锁），已有内存归因时亦无需额外异步跨越。
    if ((origin == PlayOrigin.systemMedia ||
            origin == PlayOrigin.externalLink) &&
        _guard.lastPause == null &&
        !_settingsRestored.isCompleted) {
      try {
        await startupRestored.timeout(
          const Duration(seconds: 3),
          onTimeout: () {},
        );
      } catch (error) {
        debugPrint('[时音][gate] 等待启动恢复异常（继续裁决）: $error');
      }
    }
    // 企图代次与焦点闩锁是全局闸门：即使调用方没传 expectedIntent
    // （旧入口如切音质重载）也不得绕过。焦点/断连/路由一致性由 _guard 裁决。
    final staleIntent =
        expectedIntent != null && expectedIntent != _playbackIntentSerial;
    // I4：前置焦点闩锁只拦非 userTap 来源。userTap 在 permanent 下允许通过
    // _handleManualPlay 重新申请焦点自愈；transient 下由 _guard.decide 单点
    // 裁决为 defer，避免闩锁与 decide 冲突导致「点播无反应」。
    final focusBlocked = origin != PlayOrigin.userTap &&
        _guard.focus != InterruptionPhase.none &&
        !allowDuringInterruption;
    if (staleIntent || focusBlocked) {
      _nextLog(
        '起播被拒绝: ${staleIntent ? '企图已过期' : ''}'
        '${focusBlocked ? ' 打断待恢复' : ''}',
      );
      return PlayConfirm.blocked;
    }
    final decision = _guard.decide(origin, _currentRouteSnapshot());
    if (decision != PlayDecision.allow) {
      _nextLog(
        '起播被闸门拒绝: ${origin.name} → ${decision.name} '
        'route=${_currentRouteSnapshot().short} guard=$_guard',
      );
      return PlayConfirm.blocked;
    }
    // userTap 已获准起播（permanent 焦点下 I4 放行）：清掉可能在加载期间
    // 才到达的陈旧焦点归因。否则焦点一直停在 permanent，本曲播完后自动
    // 切歌（origin=automatic）会被前置 focusBlocked 拦下，音乐停在曲末。
    if (origin == PlayOrigin.userTap) {
      _guard.clearFocus();
    }
    try {
      await _audioHandler.play(userInitiated: false).timeout(_kPlayConfirmTimeout);
      _confirmPlaybackStarted(
        systemMedia:
            origin == PlayOrigin.systemMedia || origin == PlayOrigin.externalLink,
      );
      // 真正出声后才需要周期存进度（只加载/只准备不建定时器）。
      _startPositionSaving();
      return PlayConfirm.confirmed;
    } on TimeoutException {
      // 读引擎侧真相，不读 controller 的 isPlaying（后者是 UI 真相源，
      // 见 togglePlay 注释；这里要判断的是引擎有没有接受播放）。
      final state = audioPlayer.processingState;
      final enginePlaying =
          audioPlayer.playing &&
          (state == ProcessingState.ready ||
              state == ProcessingState.buffering);
      _nextLog(
        '起播确认 ${_kPlayConfirmTimeout.inSeconds}s 内未回执 → '
        'enginePlaying=$enginePlaying state=${state.name} '
        '${enginePlaying ? '按已起播继续（Android play(Result) 拖到曲末才回执，属已知平台行为）' : '引擎静默，不按成功记账，起播异常'}',
      );
      // 超时但引擎确实在播（Android play(Result) 拖到曲末的已知行为）：
      // 等同起播成功，周期存进度照常启动。
      if (enginePlaying) {
        _confirmPlaybackStarted(
          systemMedia: origin == PlayOrigin.systemMedia ||
              origin == PlayOrigin.externalLink,
        );
        _startPositionSaving();
      }
      return enginePlaying
          ? PlayConfirm.timeoutPlaying
          : PlayConfirm.timeoutSilent;
    }
  }

  AudioPlayer get audioPlayer => _audioHandler.audioPlayer;

  /// 确认已真实起播：清掉「上一次为何停下」的非阻塞归因与断连持久化标记。
  void _confirmPlaybackStarted({bool systemMedia = false}) {
    // 系统媒体入口直接起播（不经过应用内手动点歌入口）时，旧的用户暂停
    // 不应继续阻止下次来电恢复和自然切歌。
    if (systemMedia && _guard.lastPause == PauseCause.user) {
      _guard.recordUserPlay();
    }
    _guard.markPlaybackStarted();
    if (_guard.lastPause == PauseCause.disconnect) {
      _guard.resolveDisconnectHold();
    }
    _persistDisconnectPause(false);
  }

  /// 作废所有「自动恢复」意图，并推进企图代次。
  ///
  /// 定时器取消只是第一层，[Timer] 回调里已经越过 await 的部分只能靠
  /// 代次比对拦下（[_scheduleAutomaticResume] 与 [_requestPlayback] 各检一次）。
  ///
  /// 放在基类而不是 `_PlayerDesktop`：播放/队列/私人 FM 各分片都要调用它，
  /// 兄弟 mixin 之间互相看不见。
  void _cancelAutomaticResume() {
    _autoResumeTimer?.cancel();
    _autoResumeTimer = null;
    _autoResumeSerial++;
    _playbackIntentSerial++;
  }

  /// 非用户来源的外部播控入口：作废自动恢复与断网恢复，但**不得**解除
  /// 断连挂起或清焦点（只有 userTap 能越过安全闸门）。
  void _cancelExternalResumeIntent() {
    _cancelAutomaticResume();
    _cancelNetworkRecovery();
  }

  /// 用户显式发起播放：作废自动恢复，并解除断连保护。
  ///
  /// 断连保护「只能由 App 内用户显式播放解除」是这套机制的要点——否则
  /// 断开瞬间排在队里的自动恢复或系统媒体键 PLAY 会把声音放到扬声器上。
  /// 同时清焦点自愈：部分 ROM / 通话被打断的路径会漏发 end 事件，用户
  /// 显式播放是更强的意图信号，不能因此永久失效（保留 fork 闩锁自愈语义）。
  void _handleManualPlay() {
    _cancelAutomaticResume();
    // 用户显式播放/切歌即「我不需要你替我续播了」：收掉断网恢复 watchdog。
    _cancelNetworkRecovery();
    _guard.recordUserPlay();
    _guard.clearFocus();
    _persistDisconnectPause(false);
  }

  /// 系统媒体会话/外部入口的暂停：等同用户暂停，阻断此后所有自动恢复；
  /// 若 5 秒内发生真实断连，[PlaybackGuard.recordPause] 允许断连覆盖。
  void _handleExternalPause() {
    _cancelAutomaticResume();
    _guard.recordPause(PauseCause.user, _currentRouteSnapshot());
  }

  /// 排一次自动恢复（打断结束 / 设备接入）。
  ///
  /// [enabled] 在定时器真正到点时复查：延迟窗口内用户关掉了对应开关就
  /// 不再起播。
  void _scheduleAutomaticResume(
    Duration delay, {
    required bool Function() enabled,
    bool allowDuringInterruption = false,
  }) {
    _autoResumeTimer?.cancel();
    final serial = ++_autoResumeSerial;
    final intentSerial = _playbackIntentSerial;
    _autoResumeTimer = Timer(delay, () async {
      if (_disposed ||
          serial != _autoResumeSerial ||
          !enabled() ||
          audioPlayer.playing ||
          isPreparing ||
          _isChangingSource ||
          currentSong == null) {
        return;
      }
      await _requestPlayback(
        expectedIntent: intentSerial,
        origin: PlayOrigin.automatic,
        allowDuringInterruption: allowDuringInterruption,
      );
    });
  }

  /// 统一的引擎暂停出口：打上「本应用主动暂停」时间戳，
  /// 供 [_detectUnexpectedEnginePause] 区分系统被动暂停。
  Future<void> _enginePause({bool userInitiated = true}) async {
    _lastSelfPauseAt = DateTime.now();
    await _audioHandler.pause(userInitiated: userInitiated);
  }

  /// 当前媒体路由快照（桌面/AudioSession 不可用时为 unknown，闸门不拦截）。
  AudioRouteSnapshot _currentRouteSnapshot() =>
      testRouteSnapshot ?? _routeMonitor.current;

  int _disconnectPauseWriteSerial = 0;

  /// 持久化/清除「因断连暂停」标记（跨重启防外放）。
  ///
  /// 连续「断连置 true → 用户点播置 false」时，两次 getInstance() 的完成
  /// 顺序不保证与调用顺序一致；按写代次只让最新意图落盘，防止旧 true 晚到
  /// 把已解除的挂起重新写回磁盘。
  void _persistDisconnectPause(bool paused) {
    final serial = ++_disconnectPauseWriteSerial;
    unawaited(
      SharedPreferences.getInstance()
          .then((prefs) {
            if (serial == _disconnectPauseWriteSerial) {
              return prefs.setBool(_disconnectPauseKey, paused);
            }
            return true;
          })
          .catchError((Object error) {
            debugPrint('[时音][gate] persist disconnect failed: $error');
            return false;
          }),
    );
  }

  /// 引擎在无本应用暂停请求的情况下突然停住（MIUI 拔蓝牙不发
  /// becomingNoisy、设备事件也可能缺席，AudioTrack 被系统直接停掉）。
  ///
  /// 主动查权威路由；只有「外部输出 → 无外部输出」才归因断连并持久化。
  Future<void> _detectUnexpectedEnginePause() async {
    if (audioPlayer.processingState == ProcessingState.completed) return;
    if (_guard.lastPause != null) return;
    final selfPauseAt = _lastSelfPauseAt;
    if (selfPauseAt != null &&
        DateTime.now().difference(selfPauseAt) < const Duration(seconds: 3)) {
      return;
    }
    final routeBefore = _currentRouteSnapshot();
    final intentSerial = _playbackIntentSerial;
    debugPrint('[时音][gate] unexpected engine pause; probing route');
    final snapshot = await _routeMonitor.refresh();
    if (_disposed ||
        intentSerial != _playbackIntentSerial ||
        audioPlayer.playing ||
        audioPlayer.processingState == ProcessingState.completed ||
        _guard.lastPause != null) {
      debugPrint('[时音][gate] pause probe superseded; skip');
      return;
    }
    final lostExternal = routeBefore.known &&
        routeBefore.hasExternalOutput &&
        snapshot.known &&
        !snapshot.hasExternalOutput;
    if (lostExternal) {
      _cancelAutomaticResume();
      _guard.recordPause(PauseCause.disconnect, snapshot);
      _persistDisconnectPause(true);
    }
  }

  /// 写一次播放进度（全局单点：只记最后在播的那一首）。
  ///
  /// 三道闸，缺一条就会写脏数据：
  /// 1. **归属**：[currentSong] 已换成新歌、音源却还在解析时，
  ///    `audioPlayer.position` 仍是上一首的——必须等 [_positionOwnerHash] 对上；
  /// 2. **加载态**：归属刚建立、初始 seek 未完成时 position 可能还是 0，
  ///    此时写盘会抹掉刚恢复的进度；过了这一拍，合法的 0（用户拖回开头/
  ///    刚起播就暂停）必须如实写，否则还会恢复到上一次的旧位置；
  /// 3. **不抛错**：写盘失败只记日志（进度不是关键路径）。
  ///
  /// [allowWhilePreparing]：切音质重载在 `isPreparing` 仍为 true 时就已被
  /// 状态机拦下（还没走到 finally），但音源已归属且定位完成，这一拍必须落盘；
  /// 由该分支显式豁免加载态闸门，其他调用方保持默认。
  ///
  /// 返回 [Future] 是为了让 `flushPlaybackState()` **await**：桌面
  /// `quitGracefully` 在 await 完钩子后直接 `TerminateProcess`，fire-and-forget
  /// 的 prefs 写可能还没落地就被硬杀，等于退出钩子白刷。
  ///
  /// 放在基类：播放分片要调它（暂停/起播），设置分片也要（退出钩子）。
  Future<void> _saveCurrentPosition({bool allowWhilePreparing = false}) async {
    final song = currentSong;
    if (song == null || song.hash.isEmpty) return;
    if (_positionOwnerHash != song.hash) return;
    // 音源已归属但还在加载/定位：此刻的 0 是中间态，不是用户要的位置。
    if (!allowWhilePreparing &&
        (isPreparing || _pendingInitialPosition != null)) {
      return;
    }
    final ms = audioPlayer.position.inMilliseconds;
    if (ms < 0) return;
    // 引擎里已经没有任何音源（用户 stop / 前台服务被系统回收）时 position 恒为
    // 0，而 [_positionOwnerHash] 还留着上一轮的值：这一刻写盘只会把磁盘上真正的
    // 位置抹成 0，下次启动就「从头开始」——这是「手机重进 App 位置丢了」除了
    // [_shouldAdoptEnginePosition] 之外的第二条路径。与上游
    // `resolvePositionRecord`「音源未加载 → 不改写磁盘」同义。
    if (ms == 0 && audioPlayer.processingState == ProcessingState.idle) return;
    final payload = jsonEncode({'hash': song.hash, 'ms': ms});
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_currentPositionKey, payload);
    } catch (error) {
      debugPrint('[时音][player] 播放进度写盘失败（忽略）: $error');
    }
  }

  /// 起一个周期任务，播放中每隔一段时间存一次进度。
  ///
  /// **只在移动端（Android/iOS）启用。** 它要解决的只有一件事：车机熄火是
  /// **直接断电**，没有任何生命周期回调，只能靠周期把「最多丢一段」压小。
  ///
  /// 桌面刻意不建周期定时器：
  /// - PC 的 `shared_preferences` 每次 `set` 都要把整张 map 重编码并**同步写盘**
  ///   （这正是启动/切歌卡顿的来源，见 `PrefsCompaction`），周期写等于给自己
  ///   加一条每 20 秒一次的磁盘抖动；
  /// - 桌面已有 `DesktopWindow.quitGracefully → flushPlaybackState` 退出钩子
  ///   和暂停落盘兜底，主流桌面播放器（foobar2000）同样是「关闭时保存」，
  ///   崩溃/强杀丢进度是与之一致的既定语义，不值得为此常驻一个定时器。
  void _startPositionSaving() {
    final isMobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (!isMobile) return;
    _positionSaveTimer ??= Timer.periodic(_positionSaveIntervalMobile, (_) {
      // 暂停时位置不变，没必要写盘（暂停那一刻已单独存过）。
      if (!isPlaying) return;
      unawaited(_saveCurrentPosition());
    });
  }

  void _stopPositionSaving() {
    _positionSaveTimer?.cancel();
    _positionSaveTimer = null;
  }

  MusicApi get api => _api;

  /// 歌曲身份串：同一首歌在不同入口/接口返回里可能只有 hash 大小写差异，
  /// 云盘等来源还可能没有 hash。优先级与 [currentIndex] 的身份兜底一致：
  /// 非空 hash > 专辑音频 id > 歌曲 id；三者皆空返回空串（无法识别）。
  String _songIdentity(Song song) {
    if (song.hash.isNotEmpty) {
      return 'hash:${song.hash}';
    }
    if (song.albumAudioId?.isNotEmpty == true) {
      return 'audio:${song.albumAudioId}';
    }
    return song.id.isEmpty ? '' : 'id:${song.id}';
  }

  /// 两首歌是否同一首。
  ///
  /// hash 非空时仍按 hash 比较（与旧 `a.hash == b.hash` 逐字节等价，正常
  /// 歌曲行为不变）；hash 为空时退回 [_songIdentity] 的专辑音频 id/歌曲
  /// id，避免云盘/边缘接口的无 hash 歌被误判成同一首（旧实现两首空 hash
  /// 歌恒等，切歌时不会清歌词/进度、`playSongKeepingQueue` 也会把不同歌
  /// 当成当前歌而跳过重播）。
  bool _isSameSongIdentity(Song? a, Song? b) {
    if (a == null || b == null) return false;
    if (identical(a, b)) return true;
    return _songIdentity(a) == _songIdentity(b);
  }

  /// 当前歌曲在播放队列中的位置；不在队列返回 -1。
  ///
  /// 四段兜底（对齐上游 3.3.0，修复无 hash 歌曲定位丢失）：旧实现只按
  /// hash 查找，云盘等 `hash == ''` 的歌恒定位到队列里第一首空 hash 歌
  /// （或 -1），导致播放页队列高亮丢失、单曲循环/随机播放下上一首退化。
  /// 1. `identical`：队列里就是当前 Song 实例（最可靠，优先命中）；
  /// 2. 歌曲身份：hash 非空按 hash，否则专辑音频 id / 歌曲 id；
  /// 3. hash 相等（身份段已覆盖，保留与上游一致的显式兜底）；
  /// 4. 歌曲 id 相等。
  ///
  /// 全部是只读查找，不改变任何播放状态；正常歌曲（非空 hash）命中结果
  /// 与旧实现一致（同 hash 唯一时）。
  int get currentIndex {
    final song = currentSong;
    if (song == null) {
      return -1;
    }
    final identicalIndex = queue.indexWhere((item) => identical(item, song));
    if (identicalIndex >= 0) {
      return identicalIndex;
    }
    final identity = _songIdentity(song);
    if (identity.isNotEmpty) {
      final identityIndex = queue.indexWhere(
        (item) => _songIdentity(item) == identity,
      );
      if (identityIndex >= 0) {
        return identityIndex;
      }
    }
    if (song.hash.isNotEmpty) {
      final hashIndex = queue.indexWhere((item) => item.hash == song.hash);
      if (hashIndex >= 0) {
        return hashIndex;
      }
    }
    if (song.id.isNotEmpty) {
      final idIndex = queue.indexWhere((item) => item.id == song.id);
      if (idIndex >= 0) {
        return idIndex;
      }
    }
    return -1;
  }

  int get activeLyricIndex =>
      PlayerLyricLogic.activeIndex(lyrics, lyricPosition);

  /// 歌词定位/卡拉OK专用位置：真实平滑进度叠加 [lyricOffset]。
  ///
  /// 偏移为正即"歌词提前"——真实进度 10.0s 处显示 10.5s 那一句（与 QQ 音乐
  /// PC 的「歌词提前 0.5 秒」语义一致）。夹取到 `[0, duration]`：负偏移不能
  /// 让开头几句永远点不亮，正偏移也不该把进度推到曲尾之后。
  Duration get lyricPosition {
    var value = smoothPosition + lyricOffset;
    if (value < Duration.zero) {
      value = Duration.zero;
    } else if (duration > Duration.zero && value > duration) {
      value = duration;
    }
    return value;
  }

  /// 当前歌曲是否带有自己的歌词偏移增量（区别于"跟随全局偏移"）。
  bool get hasSongLyricOffset {
    final song = currentSong;
    return song != null && (_lyricOffsets[song.hash] ?? 0) != 0;
  }

  /// 当前歌曲是否带有非零实际偏移（入口据此显示"已调整"）。
  bool get hasLyricOffset => lyricOffset != Duration.zero;

  /// 偏移的中文描述：`歌词提前 0.5 秒` / `歌词延后 1 秒` / `无偏移`。
  String get lyricOffsetLabel => PlayerLyricOffsetLogic.describe(lyricOffset);

  Duration? _estimatedLineDuration(int index) =>
      PlayerLyricLogic.estimatedLineDuration(lyrics, duration, index);

  Duration get smoothPosition {
    final raw = _isScrubbing
        ? position
        : (!isPlaying ? position : position + _positionClock.elapsed);
    var value = raw;
    if (value < Duration.zero) {
      value = Duration.zero;
    } else if (duration > Duration.zero && value > duration) {
      value = duration;
    }
    if (_isScrubbing) {
      // 拖动进度条时位置必须严格跟随手指。
      _lastSmoothPosition = value;
      return value;
    }
    if (value < _lastSmoothPosition) {
      if (_lastSmoothPosition - value > const Duration(milliseconds: 250)) {
        // 明显回退：视为 seek 或切歌，直接重建基线。
        _lastSmoothPosition = value;
      }
    } else {
      _lastSmoothPosition = value;
    }
    return _lastSmoothPosition;
  }

  void _setPositionBase(Duration value, {required bool playing}) {
    position = _clampPosition(value);
    _positionClock
      ..stop()
      ..reset();
    if (playing) {
      _positionClock.start();
    }
  }

  void _emitPosition() {
    final next = smoothPosition;
    if (positionListenable.value != next) {
      positionListenable.value = next;
    }
  }

  Duration _clampPosition(Duration value) =>
      PlayerPositionLogic.clamp(value, duration);

  // ---- 跨职责分片的成员契约（由各 part 文件的职责 mixin 实现）----

  /// 播放一首歌。
  ///
  /// [expectedIntent]：调用方在**更早的网络等待之前**登记的播放企图代次
  /// （如私人 FM 拉取首批列表之前，与 `userInitiated: false` 搭配）；为空
  /// 时用进入本方法时的代次。传入后，等待期间用户的暂停/切歌/断连（默认
  /// 断连策略）或打断结束都会让本次起播作废，但加载仍会完成（队列与音源
  /// 就绪），用户显式播放即可续上。
  Future<void> playSong(
    Song song, {
    List<Song>? queue,
    bool isRetry = false,
    Duration? initialPosition,
    bool preserveClimax = false,
    bool preservePersonalFmSession = false,
    bool userInitiated = true,
    int? expectedIntent,
  });

  /// 以明确来源播放一首歌（深链/外部唤起等入口必须显式传 [PlayOrigin]）。
  ///
  /// 独立新方法而非给 [playSong] 增加命名参数：仓库有数十个
  /// `implements PlayerController` 的测试替身显式声明了 playSong 签名。
  Future<void> playSongWithOrigin(
    PlayOrigin origin,
    Song song, {
    List<Song>? queue,
    bool userInitiated = true,
  });

  /// [playSong] 的带来源实现，供各职责分片内部互调。
  Future<void> _playSongWithOrigin(
    Song song, {
    required PlayOrigin origin,
    List<Song>? queue,
    bool preservePersonalFmSession = false,
    bool userInitiated = true,
  });

  /// 启动私人 FM（酷狗官方「猜你喜欢」= 红心 Radio + 口味推荐）。
  ///
  /// [initialSongs] 传入首页已预取的预览批次，避免点按后再等一次网络；
  /// 为空时现拉一批。成功返回 true；正常情况下立即开播第一首，若拉取期间
  /// 用户已暂停/断连/打断结束（企图代次前进），则只预载队列与音源、等用户
  /// 显式播放；若其间用户已重新开始播放，则放弃本次启动、不打扰当前音频。
  /// 以上两种「被更晚动作接管」都不返回错误。
  ///
  Future<bool> startPersonalFm({List<Song>? initialSongs});

  /// 私人 FM 会话内队列播到末尾时续拉下一批（自然播完/手动下一首共用）。
  Future<void> _loadNextPersonalFmBatch({required bool isOverplay});

  /// 当前是否停在队列最后一首（私人 FM 续批的触发条件）。
  bool get _isAtQueueEnd;

  /// 两个队列是否内容等价（按歌曲 hash/音频 id 身份逐项比较；用于识别
  /// 「在同一队列里切歌」从而保持私人 FM 会话）。
  bool _isSameQueue(List<Song> a, List<Song> b);

  Future<void> togglePlay();

  /// 以明确来源切换播放/暂停（系统媒体入口、深链等外部来源走这里）。
  Future<void> togglePlayWithOrigin(PlayOrigin origin);

  Future<void> seek(Duration position);

  Future<void> next();

  /// 以明确来源切下一首（系统媒体 onNext/车机方控）。
  Future<void> nextWithOrigin(PlayOrigin origin);

  /// 队列内前进一首的**真正实现**（不含「用户显式切歌」的意图登记）。
  ///
  /// [next] 先登记用户意图再调用它；自动跳过等流程动作必须直接调这个，
  /// 否则会把断连/打断保护当成用户点了「下一首」解除掉。
  Future<void> _advanceToNext(PlayOrigin origin);

  Future<void> previous();

  /// 以明确来源切上一首（系统媒体 onPrevious/车机方控）。
  Future<void> previousWithOrigin(PlayOrigin origin);

  Song? _nextSong({bool peek = false}) {
    if (queue.isEmpty) {
      return currentSong;
    }

    final index = currentIndex;
    if (_isPersonalFmActive) {
      // 私人 FM 的「下一首」严格线性：不随机、不循环；已到末尾返回 null，
      // 由 next()/完成处理走 [_loadNextPersonalFmBatch] 续批。
      if (index >= 0 && index < queue.length - 1) {
        return queue[index + 1];
      }
      return null;
    }
    // 待播段优先：无论播放模式（含随机/循环回绕），待播项都按 FIFO 紧跟
    // 当前曲播放。peek 只观察不消费、不推进洗牌游标；真正的消费在
    // playSong 把当前曲切到待播项时更新 [_pendingCount]。
    if (_pendingCount > 0 && index >= 0 && index + 1 < queue.length) {
      return queue[index + 1];
    }
    if (playbackMode == PlaybackMode.shuffle) {
      if (queue.length == 1) return queue.first;
      final nextIndex = peek
          ? _peekNextShuffleIndex(queue.length)
          : _nextShuffleIndex(queue.length);
      if (nextIndex >= 0 && nextIndex < queue.length) {
        return queue[nextIndex];
      }
      return queue.first;
    }

    if (index >= 0 && index < queue.length - 1) {
      return queue[index + 1];
    }

    return queue.first;
  }

  /// 随机模式下一首（会推进游标）：跳过本轮已由待播段消费过的下标；
  /// 洗牌跨轮重建（generation 变化）时清空跳过集合。
  int _nextShuffleIndex(int length) {
    for (var attempt = 0; attempt <= length; attempt++) {
      final generation = _shuffleQueue.generation;
      final candidate = _shuffleQueue.next(length);
      if (_shuffleQueue.generation != generation) {
        _shuffleSkippedIndices.clear();
        return candidate;
      }
      if (!_shuffleSkippedIndices.contains(candidate)) {
        return candidate;
      }
    }
    return _shuffleQueue.next(length);
  }

  /// 随机模式下一首（不推进游标）：按当前乱序序列向前找第一个未跳过的
  /// 下标；若本轮剩余都被待播段消费，交给 [ShuffleQueue.peekNext] 近似
  /// 返回下一轮首项（与原有 peek 跨轮语义一致）。
  int _peekNextShuffleIndex(int length) {
    final indices = _shuffleQueue.indices;
    final cursor = _shuffleQueue.cursor;
    if (indices.length == length && cursor >= 0) {
      for (var step = 1; cursor + step < indices.length; step++) {
        final candidate = indices[cursor + step];
        if (!_shuffleSkippedIndices.contains(candidate)) {
          return candidate;
        }
      }
    }
    final generation = _shuffleQueue.generation;
    final candidate = _shuffleQueue.peekNext(length);
    if (_shuffleQueue.generation != generation) {
      _shuffleSkippedIndices.clear();
    }
    return candidate;
  }

  /// 把待播段边界迁移到本次 playSong 的新当前曲。
  ///
  /// - 队列整体被替换（[queueChanged]）或新当前曲不在队列：待播段清零；
  /// - 同一首歌（同下标）：保持待播段；
  /// - 顺序前进进入待播段（`newIndex - previousIndex <= 旧待播数`）：消费
  ///   经过的待播项，返回 `movedIntoPending = true` 与偏移 [offset]；
  /// - 跳到待播段之外（上一首 / 手动点别的歌）：待播段清零。
  ({bool movedIntoPending, int offset}) _applyPendingTransition({
    required int previousIndex,
    required int previousPending,
    required int newIndex,
    required bool queueChanged,
  }) {
    int clampPending(int value, int index) {
      if (index < 0) return 0;
      final maxPending = queue.length - 1 - index;
      if (maxPending <= 0 || value <= 0) return 0;
      return value > maxPending ? maxPending : value;
    }

    if (queueChanged ||
        newIndex < 0 ||
        previousIndex < 0 ||
        previousPending <= 0) {
      _pendingCount = 0;
      return (movedIntoPending: false, offset: 0);
    }
    if (newIndex == previousIndex) {
      _pendingCount = clampPending(previousPending, newIndex);
      return (movedIntoPending: false, offset: 0);
    }
    final offset = newIndex - previousIndex;
    if (offset > 0 && offset <= previousPending) {
      _pendingCount = clampPending(previousPending - offset, newIndex);
      return (movedIntoPending: true, offset: offset);
    }
    _pendingCount = 0;
    return (movedIntoPending: false, offset: offset);
  }

  Future<void> loadLyrics(Song song);

  // 歌词进度偏移（lyrics 分片实现；playback/settings/desktop 分片都要访问）。
  Future<void> adjustLyricOffset(Duration delta);

  Future<void> setLyricOffset(Duration value);

  Future<void> resetLyricOffset();

  /// 全局歌词偏移：作用于所有歌曲（单曲增量叠加在其上）。
  Future<void> adjustGlobalLyricOffset(Duration delta);

  Future<void> setGlobalLyricOffset(Duration value);

  Future<void> resetGlobalLyricOffset();

  void _loadLyricOffsetForSong(Song? song);

  void _restoreLyricOffsets(SharedPreferences prefs);

  void _syncDesktopLyrics();

  void _syncDesktopKaraokeProgress();

  Future<void> _syncDesktopLyricsVisibility();

  void _scheduleSavePlaybackState();

  /// 解析播放地址并返回实际取到的档位（音质策略 P2：预取/缓存按实际档位）。
  Future<({PlayUrl playUrl, AudioQuality quality})>
  _resolvePlayUrlWithQuality(Song song);

  /// 武装「出隧道自动续播」watchdog（network_recovery 分片实现）。
  ///
  /// 只在即将落错误态、且音源是远端时调用：本地文件的失败与网络无关，
  /// 探测成功也救不回来。断点 [at] 必须是**位置被复位之前**的播放位置。
  void _armNetworkRecovery(Song song, Duration at);

  /// 停掉断网恢复 watchdog（network_recovery 分片实现）。
  ///
  /// 只收手，不动次数预算：次数由该分片自己的「稳定播放 15s」计时归零。
  void _cancelNetworkRecovery();

  /// 起播成功后开始「稳定播放 15s」计时（network_recovery 分片实现）。
  ///
  /// 只有到点仍在放同一首，才把断网自动恢复的次数预算归零：归零放在起播
  /// 成功那一刻的话，「起播成功→几秒后再断流」这条隧道主路径永远撞不到上限。
  void _noteStablePlaybackStarted(Song song);

  Future<void> _loadClimax(Song song);

  /// 稳定播放 15s 后再后台缓存本次播放的网络音频（playback 分片实现，
  /// settings 的切音质路径复用）；下次切歌会取消未落盘的调度与在途传输。
  void _schedulePlayCache(Song song, AudioQuality quality, String networkUrl);

  /// VIP 过期领取后重试（playback 分片实现，settings 的切音质路径复用）。
  Future<VipRetryOutcome> _tryClaimVipAndRetry(
    Song song, {
    List<Song>? queue,
    Duration? initialPosition,
    bool preserveClimax,
    int? expectedIntent,
  });

  Future<void> _refreshEqualizerConfig();

  Future<void> _applyEqualizer();

  Future<void> _applyBassBoost();

  Future<void> _applySurround();

  Future<void> _analyzeAndApplyLoudness({
    required Song song,
    required String url,
  });

  Future<void> _applyLoudnessGain({bool instant = false});

  /// 切歌缓存未命中时中性化残留的旧响度增益（effects 分片实现）。
  void _resetStaleLoudnessGain();
}
