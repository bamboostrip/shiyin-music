import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../config/app_config.dart';
import '../controllers/player_logic.dart';
import '../models/music_models.dart';
import 'local_artwork_service.dart';
import 'lrc_formatter.dart';
import 'notification_button_slots.dart';
import 'system_media_art.dart';

const _kgUserAgent = AppConfig.kugouUserAgent;

/// 代理向上游建连并拿到响应头的**总**时限：超时按网关故障处理（502），
/// 不让引擎在打开媒体源时无限悬挂。
///
/// 必须明显短于外层 [_engineLoadTimeout]：这样超时路径是代理先回 502、
/// ExoPlayer 把真实响应码交回播放器，而不是外层 Dart timeout 抢先把它
/// 盖成笼统的“音频加载超时”。
const Duration _upstreamHeaderTimeout = Duration(seconds: 12);

/// 单次 `setUrl` 的外层兜底时限。正常情况下上游错误会在
/// [_upstreamHeaderTimeout] 内由代理回传；这里只兜住事件循环/平台层异常挂死。
const Duration _engineLoadTimeout = Duration(seconds: 18);

/// 超时后停止原生加载的收尾时限：`stop()` 自身也可能被底层挂住，
/// 不能反过来无限阻塞重试链。
const Duration _engineStopTimeout = Duration(seconds: 2);

/// 代理转发上游数据流的「空闲」超时：相邻数据块间隔超过它视为上游断供。
///
/// 动机：CDN 尾部断供时这条响应会无限挂起——引擎等不到最后几百字节就
/// 到不了 EOF，completed 永远不触发，队列停在曲尾。Stream.timeout 判定
/// 的是事件间隔而非总时长：慢速但持续的传输（弱网听整首歌）不受影响；
/// 真断流超时后把错误注入响应，引擎收到的是截断错误而非无限等待，交给
/// 上层曲末/中途错误链路处置。
const Duration _upstreamIdleTimeout = Duration(seconds: 20);

/// 代理失败日志只保留错误类型与安全消息，避免把带签名/令牌的 URL 写进日志。
String _describeProxyError(Object error) {
  if (error is TimeoutException) return 'TimeoutException(${error.message})';
  if (error is SocketException) {
    final os = error.osError;
    return 'SocketException(${error.message}'
        '${os == null ? '' : ', os=${os.errorCode}:${os.message}'})';
  }
  if (error is HttpException) return 'HttpException(${error.message})';
  if (error is FormatException) return 'FormatException(${error.message})';
  return error.runtimeType.toString();
}

/// 单次 load 的代理路由：远端 URL 或本地文件二选一。
///
/// 按 seq（`/play/<seq>`）路由而非共享单槽：两次 loadSong 重叠（快速切歌、
/// 后端对同一 URL 的延迟 Range 补请求）时，单槽在"请求到达时刻"取值会
/// 让旧 load 的请求吃到新歌字节（时长/元数据与实际音频不一致，甚至
/// 标题 A 播出 B 的声音）。按 seq 隔离后每个请求拿到的是它自己的目标。
class _ProxyRoute {
  _ProxyRoute({this.url, this.localPath})
      : assert((url != null) != (localPath != null), 'url 与 localPath 二选一');

  final String? url;
  final String? localPath;
}

/// 进程内回环音频代理的服务器生命周期。
///
/// 历史实现把 `HttpServer` 和绑定中的 Future 直接放在 handler 字段里：
/// `_ensureProxy` 只要 `_proxy != null` 就直接复用，服务端 socket 被系统或
/// 异常关闭后也不会重建，之后所有加载都连向死端口，直到重启 App。这里把
/// 「绑定 / 监听流结束 / 加载失败探测 / 关闭」收口到一处：
/// - listen 流 `onDone`/`onError` 时丢弃当前 server，下次加载重绑；
/// - 加载报错后调用 [invalidateIfUnreachable]，本机端口连不上就作废重建；
/// - 绑定中的并发调用共享同一个 Future，失败时清掉以免后续永久等待。
class AudioProxyServer {
  HttpServer? _server;
  Future<HttpServer>? _binding;
  StreamSubscription<HttpRequest>? _subscription;

  int? get port => _server?.port;
  bool get isRunning => _server != null;

  Future<HttpServer> ensureStarted(
    void Function(HttpRequest request) onRequest,
  ) async {
    final existing = _server;
    if (existing != null) return existing;
    final binding = _binding;
    if (binding != null) return binding;
    final future = HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _binding = future;
    HttpServer? server;
    try {
      server = await future;
      final bound = server;
      _subscription = bound.listen(
        onRequest,
        onError: (Object error) {
          debugPrint('[AudioHandler] proxy error: $error');
          _forget(bound);
        },
        onDone: () => _forget(bound),
      );
      _server = bound;
      _binding = null;
      return bound;
    } catch (_) {
      _binding = null;
      final failed = server;
      if (failed != null) {
        unawaited(
          failed.close(force: true).then<void>(
            (_) {},
            onError: (Object _) {},
          ),
        );
      }
      rethrow;
    }
  }

  void _forget(HttpServer server) {
    if (!identical(_server, server)) return;
    _server = null;
    _subscription = null;
  }

  /// 加载失败后探测本机代理端口：连不上说明监听 socket 已死，作废当前实例
  /// （下次 [ensureStarted] 会重绑）。返回是否发生了作废。
  Future<bool> invalidateIfUnreachable({
    Duration timeout = const Duration(milliseconds: 300),
  }) async {
    final server = _server;
    if (server == null) return true;
    try {
      final probe = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
        timeout: timeout,
      );
      probe.destroy();
      return false;
    } catch (_) {
      if (!identical(_server, server)) return true;
      _server = null;
      final subscription = _subscription;
      _subscription = null;
      if (subscription != null) unawaited(subscription.cancel());
      unawaited(
        server.close(force: true).then<void>(
          (_) {},
          onError: (Object _) {},
        ),
      );
      return true;
    }
  }

  Future<void> close() async {
    final server = _server;
    final binding = _binding;
    final subscription = _subscription;
    _server = null;
    _binding = null;
    _subscription = null;
    await subscription?.cancel();
    if (server != null) {
      await server.close(force: true);
      return;
    }
    if (binding != null) {
      try {
        final pending = await binding;
        await pending.close(force: true);
      } catch (_) {}
    }
  }
}

/// 车机与手机通知渠道解析（车机使用专属静默渠道防弹窗，手机使用标准媒体渠道支持灵动岛与锁屏控制）。
///
/// 渠道 ID 与原生 MusicApplication.setupNotificationChannels 创建的渠道一一对应，
/// 改动需双端同步。渠道在启动时随 AudioServiceConfig 定向，运行时切换车机模式
/// 不会生效，需重启进程。
({String channelId, String channelName}) resolvePlaybackNotificationChannel({
  required bool isCarMode,
  required bool isAutomotiveDevice,
}) {
  final isCar = isCarMode || isAutomotiveDevice;
  return (
    channelId:
        isCar ? 'shiyin_music.playback_car' : 'shiyin_music.playback_phone',
    channelName: isCar ? '时音 车机播放控制' : '时音 播放控制',
  );
}

/// 「播放模式」通知按钮的当前模式（issue #34）。
///
/// 三个值与 PlayerController 的 PlaybackMode 一一对应，但图标与文案放在这
/// 里：handler 不必认识 PlayerController 的枚举（接线处做一次映射即可）。
enum NotificationPlayMode {
  playlistLoop(
    'drawable/ic_notification_repeat',
    '播放模式：歌单循环，点按切换',
  ),
  shuffle('drawable/ic_notification_shuffle', '播放模式：随机播放，点按切换'),
  singleLoop(
    'drawable/ic_notification_repeat_one',
    '播放模式：单曲循环，点按切换',
  );

  const NotificationPlayMode(this.androidIcon, this.label);

  /// 通知图标资源名；循环与单曲循环靠角标「1」区分，随机是交叉箭头。
  final String androidIcon;

  /// 无障碍文案（系统媒体卡片只显示图标，文案给读屏与 Android Auto 用）。
  final String label;
}

/// 通知卡片自定义按钮（收藏红心 / 桌面歌词 / 播放模式）的状态查询与动作回调。
///
/// AudioHandler 在 main() 里创建时 AuthController/PlayerController 还不存在，
/// 与 [MusicAudioHandler.attachTransportControls] 同构：由 main.dart 在控制器
/// 就绪后注入闭包，晚绑定。Android 13+ 系统媒体卡片的标准槽位只有
/// 上一首/播放/下一首 3 个，自定义动作用剩余的 4、5 槽，因此最多两个
/// 自定义按钮——左右各一，各放什么由 [NotificationButtonSlots] 决定。
class NotificationActionBridge {
  NotificationActionBridge({
    required this.canToggleLike,
    required this.isCurrentSongLiked,
    required this.onToggleLike,
    required this.desktopLyricsEnabled,
    required this.onToggleDesktopLyrics,
    required this.playbackMode,
    required this.onCyclePlaybackMode,
    required this.leftAction,
    required this.rightAction,
  });

  /// 左侧槽位（标准三键之前）放什么按钮；每次构建按钮时查询。
  final NotificationSlotAction Function() leftAction;

  /// 右侧槽位（标准三键之后）放什么按钮。
  final NotificationSlotAction Function() rightAction;

  /// 当前是否可收藏（已登录且有在播歌曲）；false 时通知卡片隐藏红心。
  final bool Function() canToggleLike;

  /// 当前歌曲是否已收藏（决定红心实心/空心图标）。
  final bool Function() isCurrentSongLiked;

  /// 通知卡片红心被点击（乐观收藏/取消收藏，与应用内同一入口）。
  final Future<void> Function() onToggleLike;

  /// 桌面歌词当前是否开启（决定歌词按钮图标）。
  final bool Function() desktopLyricsEnabled;

  /// 通知卡片桌面歌词按钮被点击。
  final Future<void> Function() onToggleDesktopLyrics;

  /// 当前播放模式（决定「播放模式」按钮的图标）。
  final NotificationPlayMode Function() playbackMode;

  /// 通知卡片「播放模式」按钮被点击（与应用内模式按钮同义：循环切换）。
  final Future<void> Function() onCyclePlaybackMode;
}

class MusicAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  MusicAudioHandler({
    bool enableNotificationActions = true,
    AudioPlayer? player,
  }) : audioPlayer = player ?? AudioPlayer(handleInterruptions: false) {
    // 注意：不能用 playbackEventStream.map(...).pipe(playbackState)。
    // audio_service 的 playbackState 是 rxdart Subject，addStream 开始后
    // （源流永不关闭）_isAddingStreamItems 恒为 true，此后任何手动
    // playbackState.add 都会抛 "You cannot add items while items are
    // being added from addStream"，导致收藏/歌词开关的手动重广播永远
    // 失败、通知图标永不换装（2026-09-17 线上问题根因，SYNOTIF 日志实锤）。
    // 改走显式 listen + 手动 add，播放事件与手动刷新统一经
    // [_safeBroadcastPlaybackEvent] 广播。
    _playbackEventsSubscription = audioPlayer.playbackEventStream.listen(
      _safeBroadcastPlaybackEvent,
      onError: (Object e) {
        debugPrint('[SYNOTIF][ERROR] 播放事件流异常: $e');
      },
    );
    // 车机（原生车机设备或用户开启车机模式）不注入自定义按钮：车机
    // 通知渠道为静默渠道，且车机系统对会话自定义操作的渲染不可控。
    // 与通知渠道一样只在启动时定向，运行时切换需重启进程。
    _notificationActionsEnabled = enableNotificationActions &&
        !kIsWeb &&
        Platform.isAndroid;
    debugPrint('[SYNOTIF] handler 创建：enableNotificationActions='
        '$enableNotificationActions kIsWeb=$kIsWeb '
        'Platform.android=${Platform.isAndroid} → '
        '_notificationActionsEnabled=$_notificationActionsEnabled');
  }

  /// 通知卡片自定义动作名（[customAction] 的 name 参数）。
  static const toggleLikeActionName = 'shiyin.toggle_like';
  static const toggleDesktopLyricsActionName = 'shiyin.toggle_desktop_lyrics';
  static const cyclePlaybackModeActionName = 'shiyin.cycle_playback_mode';

  /// 打断与断连策略**归 PlayerController 独占**（见
  /// `player_controller.desktop.dart` 的 `_setupAudioSessionListeners`）。
  ///
  /// 上游 3.3.0 `9426621` 的结论：just_audio 自带的打断处理会在焦点回来后
  /// 自行 `play()`，绕过用户主动暂停与「蓝牙断开停止播放」，表现就是
  /// 「暂停后接个电话，挂断自己开始播」。关掉它之后 pause/resume/duck
  /// 全部由控制器按显式意图决定，这也是 `play({userInitiated})` 存在的前提。
  final AudioPlayer audioPlayer;

  bool _notificationActionsEnabled = false;
  NotificationActionBridge? _notificationActions;

  /// 本进程是否向系统媒体会话投递过媒体（loadSong/setSongQueue）。
  /// 昨日通知按钮改动新增的恢复/开关监听会在冷启动（_restoreSettings/
  /// _restorePlaybackState 的 notifyListeners）触发 refreshPlaybackControls，
  /// 此时 handler 还没有任何 mediaItem：放行广播会让 audio_service 凭空
  /// 贴出媒体通知。未投递过直接跳过，等首播自然建立通知。
  bool _hasLoadedMedia = false;

  /// 是否允许重广播播放状态（纯决策，可单测）：只有向系统会话投递过
  /// 媒体后刷新才有意义，否则广播只会让 audio_service 凭空贴通知。
  @visibleForTesting
  static bool shouldRefreshPlaybackControls({required bool hasLoadedMedia}) =>
      hasLoadedMedia;

  /// 播放事件流订阅（替代已删除的 .pipe，见构造函数注释）。
  StreamSubscription<PlaybackEvent>? _playbackEventsSubscription;

  Future<void> Function()? _onNext;
  Future<void> Function()? _onPrevious;
  /// 用户发起的播放/暂停（通知栏、锁屏、耳机线控），见 [attachTransportControls]。
  void Function()? _onPlay;
  void Function()? _onPause;
  int _queueIndex = 0;

  /// 上报给系统的队列下标：蓝牙 AVRCP 标题歌词开启时不报（null）。
  ///
  /// AOSP 蓝牙栈 `MediaPlayerWrapper.isMetadataSynced()` 在
  /// `activeQueueItemId != -1` 时要求「队列当前项的 title/artist」与「会话
  /// metadata 的 title/artist」一致。标题歌词把 metadata.title 换成逐句歌词，
  /// 而队列项 title 始终是歌名，检查永远失败，只能等 2000ms 兜底超时
  /// （CALLBACK_TIMEOUT_MS），车机歌词因此固定慢约 2 秒。
  /// 不上报 queueIndex 即 activeQueueItemId=-1，蓝牙栈直接放行；队列本身
  /// 继续发布，Android Auto 浏览/点播不受影响，只是该模式下不再高亮
  /// 「当前队列项」——这是车载标题歌词模式可接受的取舍。
  int? get _reportedQueueIndex =>
      _bluetoothLyricsTitleSync ? null : _queueIndex;

  /// 媒体已投递后，把 PlaybackState 的 queueIndex 对齐到
  /// [_reportedQueueIndex]（切换标题歌词开关 / 换队列时立即生效，
  /// 不等下一次播放事件）。未投递过媒体时不广播，避免凭空贴通知。
  void _syncReportedQueueIndex() {
    if (!_hasLoadedMedia) return;
    final desired = _reportedQueueIndex;
    final state = playbackState.value;
    if (state.queueIndex == desired) return;
    playbackState.add(
      state.copyWith(
        queueIndex: desired,
        updatePosition: audioPlayer.position,
      ),
    );
  }

  /// 当前投递给系统媒体会话的歌曲：歌词元数据（LyricInfo/extras）重建
  /// MediaItem 时以它为基准，由 [loadSong]/[setSongQueue] 更新。
  Song? _currentSong;

  /// 系统媒体会话侧的本地封面（issue #34）：本地歌的 `localart://` 伪 URL
  /// 系统解析不了，先无图下发、落盘后带 `file://` URI 重发，时序见
  /// [SystemMediaArtResolver]。就绪回调直接重发当前 MediaItem。
  late final SystemMediaArtResolver _systemMediaArt = SystemMediaArtResolver(
    resolve: LocalArtworkService.systemArtUriFor,
    onReady: _pushCurrentMediaItem,
  );

  /// 手环/AVRCP 歌词标题同步：开启时 MediaItem.title = 当前歌词行，供只能
  /// 读 AVRCP 标题的手环、手表与车机仪表盘显示歌词（上游 3.3.0 #134）。
  /// 由控制器按「车载蓝牙歌词 && 手环标题同步」的合成开关下发，默认关闭。
  bool _bluetoothLyricsTitleSync = false;

  /// 开关手环/AVRCP 歌词标题同步（见 [_bluetoothLyricsTitleSync]）。
  ///
  /// 立即用最近一次歌词快照重建 MediaItem：开启时 title 马上变为当前歌词行
  /// （手环/车机仪表盘无需等下一句），关闭时立即回落歌名。快照为空（暂停/
  /// 未加载歌词）则只恢复歌名，不凭空造歌词行。
  void setBluetoothLyricsTitleSync(bool enabled) {
    if (_bluetoothLyricsTitleSync == enabled) return;
    _bluetoothLyricsTitleSync = enabled;
    _pushCurrentMediaItem();
    _syncReportedQueueIndex();
    debugPrint('[AudioHandler] 手环/AVRCP 歌词标题同步: $enabled');
  }

  /// 最近一次下发的歌词字段快照。
  ///
  /// 系统媒体会话的队列刷新（replaceQueue/addSongsToQueue 换队列但当前曲
  /// 不变）与标题开关切换都会重建 MediaItem，必须复用这份快照；否则已推送
  /// 的歌词与手环标题会被覆盖回纯歌名，直到下一句歌词才恢复。
  String? _lastLyricText;
  String? _lastTranslationText;
  String? _lastRomanizationText;
  String? _lastFullLyricLrc;

  /// 最近一次下发的播放进度快照（issue #22 二次排查）。
  ///
  /// 车机/锁屏歌词组件要自己滚动高亮时，除了整首 LRC 还必须有**连续的位置**；
  /// 它们不一定读 PlaybackState，因此把进度一并写进 metadata extras。队列
  /// 刷新/标题开关重建 MediaItem 时同样要复用这份快照，否则 position 会退回
  /// null、车机端高亮瞬间停在上一句。
  int? _lastPositionMs;
  int? _lastDurationMs;
  bool? _lastPlaying;

  /// 回环代理服务器生命周期（绑定/失效重绑/关闭集中管理，见 [AudioProxyServer]）。
  final AudioProxyServer _proxyServer = AudioProxyServer();
  final Map<int, _ProxyRoute> _proxyRoutes = {};
  int _loadSeq = 0;

  /// 控制器接线（由 main.dart 在创建后注入）。
  ///
  /// [onPlay] / [onPause] 只在**系统媒体会话发起**的播放/暂停时回调（通知栏、
  /// 锁屏、耳机线控、媒体键、车机方控），控制器统一按 `PlayOrigin.systemMedia`
  /// 过安全闸门——不视为 App 内用户显式点击，不能解除断连挂起。
  /// 控制器内部走 `play(userInitiated: false)` / `pause(userInitiated: false)`，
  /// 不会反过来把流程自己发的指令当成系统意图。
  void attachTransportControls({
    required Future<void> Function() onNext,
    required Future<void> Function() onPrevious,
    void Function()? onPlay,
    void Function()? onPause,
  }) {
    _onNext = onNext;
    _onPrevious = onPrevious;
    _onPlay = onPlay;
    _onPause = onPause;
  }

  void detachTransportControls() {
    _onNext = null;
    _onPrevious = null;
    _onPlay = null;
    _onPause = null;
  }

  /// 语音点歌回调（见 [attachVoiceSearch]）。
  Future<void> Function(String query)? _onVoiceSearch;

  /// 注入语音点歌回调（与 [attachTransportControls] 同构：handler 先于控制器
  /// 创建，回调只能在控制器就绪后晚绑定）。
  ///
  /// 覆盖的是**媒体会话热路径**：系统语音助手对回放用的 MediaSession 直接发
  /// onPlayFromSearch 时，audio_service 转成 [playFromSearch]，不再走 Activity
  /// 的 intent（那条路径见 VoiceSearchService）。
  void attachVoiceSearch({
    required Future<void> Function(String query) onVoiceSearch,
  }) {
    _onVoiceSearch = onVoiceSearch;
  }

  void detachVoiceSearch() {
    _onVoiceSearch = null;
  }

  /// 系统语音助手/车机语音的「说歌名就播」。
  ///
  /// 未接线时必须安全返回：媒体会话可能在控制器销毁之后仍收到系统派发，
  /// 在这里抛错会顺着 audio_service 的 method channel 回执变成一个没人处理的
  /// 平台异常。
  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    debugPrint('[AudioHandler][语音点歌] playFromSearch: "$query" extras=$extras');
    final handler = _onVoiceSearch;
    if (handler == null) {
      debugPrint('[AudioHandler][语音点歌] 未接线，忽略');
      return;
    }
    await handler(query);
  }

  /// 注入通知卡片自定义按钮的回调（见 [NotificationActionBridge]）。
  void attachNotificationActions(NotificationActionBridge bridge) {
    _notificationActions = bridge;
    debugPrint('[SYNOTIF] 桥接已注入：enabled=$_notificationActionsEnabled');
  }

  void detachNotificationActions() {
    _notificationActions = null;
    debugPrint('[SYNOTIF] 桥接已摘除');
  }

  /// 收藏/登录态/桌面歌词开关等非播放事件变化后，重广播一次播放状态，
  /// 让通知卡片按钮图标立即换装（audio_service 只在 playbackState 重发时
  /// 重建通知按钮，见 audio_service#1002）。
  void refreshPlaybackControls() {
    // 冷启动恢复阶段（尚无 mediaItem）跳过：此时广播只会凭空贴通知，
    // 没有可刷新的按钮。
    if (!shouldRefreshPlaybackControls(hasLoadedMedia: _hasLoadedMedia)) {
      debugPrint('[SYNOTIF] refreshPlaybackControls 跳过：本进程尚未投递媒体');
      return;
    }
    debugPrint('[SYNOTIF] refreshPlaybackControls：enabled='
        '$_notificationActionsEnabled bridge=${_notificationActions != null} '
        'playing=${audioPlayer.playing}');
    _safeBroadcastPlaybackEvent(audioPlayer.playbackEvent);
  }

  /// 播放事件与手动刷新共用的安全广播：永不向外抛错。
  ///
  /// listen 回调里抛出的未捕获异常只会上报 Zone，不会杀死订阅（此前的
  /// .pipe 方案里 map 抛错才会中断管道）；这里再包一层，极端情况下
  /// （如平台通道已关闭）也只落日志、不连累调用方。
  void _safeBroadcastPlaybackEvent(PlaybackEvent event) {
    try {
      playbackState.add(_playbackStateForEvent(event));
    } catch (e) {
      debugPrint('[SYNOTIF][ERROR] playbackState 广播失败: $e');
    }
  }

  /// 调试快照：当前按钮状态源的实时值（闭包抛错时记 unknown，不中断主流程）。
  String _notificationSourceSnapshot() {
    final bridge = _notificationActions;
    if (bridge == null) return 'bridge=null';
    String canLike = 'unknown', liked = 'unknown', lyrics = 'unknown';
    String mode = 'unknown', left = 'unknown', right = 'unknown';
    try {
      canLike = '${bridge.canToggleLike()}';
    } catch (e) {
      canLike = 'error:$e';
    }
    try {
      liked = '${bridge.isCurrentSongLiked()}';
    } catch (e) {
      liked = 'error:$e';
    }
    try {
      lyrics = '${bridge.desktopLyricsEnabled()}';
    } catch (e) {
      lyrics = 'error:$e';
    }
    try {
      mode = bridge.playbackMode().name;
    } catch (e) {
      mode = 'error:$e';
    }
    try {
      left = bridge.leftAction().name;
      right = bridge.rightAction().name;
    } catch (e) {
      left = right = 'error:$e';
    }
    return 'canLike=$canLike liked=$liked lyricsOn=$lyrics '
        'mode=$mode slots=$left/$right';
  }

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    debugPrint('[SYNOTIF] customAction 收到：name=$name '
        'bridge=${_notificationActions != null} before={${_notificationSourceSnapshot()}}');
    final bridge = _notificationActions;
    if (bridge == null) return null;
    switch (name) {
      case toggleLikeActionName:
        // 桥接回调抛错不得上浮到 audio_service：这里是系统媒体会话的调用，
        // 未捕获异常会污染会话状态。失败时记日志并继续走兜底重广播，
        // 把通知图标恢复到真实状态（回滚乐观换装）。
        try {
          await bridge.onToggleLike();
        } catch (e) {
          debugPrint('[SYNOTIF][ERROR] customAction 红心执行失败: $e');
        }
      case toggleDesktopLyricsActionName:
        try {
          await bridge.onToggleDesktopLyrics();
        } catch (e) {
          debugPrint('[SYNOTIF][ERROR] customAction 桌面歌词执行失败: $e');
        }
      case cyclePlaybackModeActionName:
        try {
          await bridge.onCyclePlaybackMode();
        } catch (e) {
          debugPrint('[SYNOTIF][ERROR] customAction 播放模式执行失败: $e');
        }
      default:
        debugPrint('[SYNOTIF] 未知 customAction：$name');
        return null;
    }
    debugPrint('[SYNOTIF] customAction 执行完毕：name=$name '
        'after={${_notificationSourceSnapshot()}}，兜底重广播');
    // 动作内部通常经 notifyListeners → refreshPlaybackControls 触发刷新，
    // 这里兜底再刷一次（如收藏请求失败回滚较慢时先按乐观状态换图标）。
    refreshPlaybackControls();
    return null;
  }

  /// 系统媒体会话队列上限（超长歌单只推送窗口，降低 MediaItem 堆积）。
  static const _maxSystemQueueSize = 80;

  Future<void> loadSong({
    required Song song,
    required String url,
    required List<Song> queueSongs,
    required int queueIndex,
  }) async {
    _hasLoadedMedia = true;
    // 同曲重载（切音质/失败重试/曲末重播）保留已发布的歌词快照：fork 在
    // 同一首歌重载时不会清空应用内歌词，锁屏歌词/手环标题也不该闪回歌名；
    // 真换歌才清空快照，避免上一首的句子带进新歌。
    final sameAsLoaded = _isSameSystemSong(_currentSong, song);
    _currentSong = song;
    if (!sameAsLoaded) {
      _resetLyricSnapshot();
    }
    // 同曲重载（切音质/失败重试）时解析器认得这个目标，不会重复落盘。
    _systemMediaArt.ensure(song);
    _queueIndex = queueIndex < 0 ? 0 : queueIndex;
    final items = _buildSystemQueue(queueSongs, _queueIndex);

    if (items.isNotEmpty) {
      queue.add(items);
    }
    if (sameAsLoaded) {
      _pushCurrentMediaItem();
    } else {
      mediaItem.add(_mediaItemFor(song, includeArt: true));
    }

    // 本地文件与远端 URL 统一经代理（Range/UA 处理一致），
    // 路由按 seq 注册见 [_loadViaProxy]。
    await _loadViaProxy(url);
  }

  Future<void> _ensureProxy() async {
    await _proxyServer.ensureStarted(_onProxyRequest);
  }

  void _onProxyRequest(HttpRequest req) async {
    // 按 URL 里的 seq 取本请求自己的路由；过期请求（旧 load 的迟到
    // Range 补发）直接 410，让后端重新走当前源。
    // 路径可能带音频后缀（`/play/7.flac`，见 [proxyPathFor]），解析时忽略。
    final seq = proxySeqFromPath(req.uri.path);
    final route = seq == null ? null : _proxyRoutes[seq];
    if (route == null) {
      req.response.statusCode = HttpStatus.gone;
      await req.response.close();
      return;
    }
    final localFile = route.localPath;
    if (localFile != null) {
      await _serveLocalFile(req, localFile);
      return;
    }
    final target = route.url;
    if (target == null) {
      req.response.statusCode = HttpStatus.serviceUnavailable;
      await req.response.close();
      return;
    }
    final client = HttpClient();
    final targetUri = Uri.tryParse(target);
    final host = (targetUri != null && targetUri.host.isNotEmpty)
        ? targetUri.host
        : '<invalid>';
    final stopwatch = Stopwatch()..start();
    var stage = 'connect';
    String? range;
    try {
      range = req.headers.value(HttpHeaders.rangeHeader);
      client.connectionTimeout = const Duration(seconds: 10);
      if (targetUri == null) {
        throw const FormatException('上游地址无法解析');
      }
      // 建连 + 发请求 + 等响应头共用一个总时限：连接慢时不会再把响应头
      // 等待时间额外叠加上去，整体最坏必然早于外层 _engineLoadTimeout。
      final resp = await () async {
        final upstream = await client.openUrl(req.method, targetUri);
        upstream.headers.set(HttpHeaders.userAgentHeader, _kgUserAgent);
        if (range != null) {
          upstream.headers.set(HttpHeaders.rangeHeader, range);
        }
        stage = 'responseHeaders';
        return upstream.close();
      }().timeout(
        _upstreamHeaderTimeout,
        onTimeout: () => throw TimeoutException(
          '上游 ${_upstreamHeaderTimeout.inSeconds}s 内未返回响应头',
          _upstreamHeaderTimeout,
        ),
      );
      stage = 'body';
      if (resp.statusCode >= HttpStatus.badRequest) {
        debugPrint('[AudioHandler] 代理上游响应异常: host=$host '
            'status=${resp.statusCode} '
            'elapsed=${stopwatch.elapsedMilliseconds}ms');
      }

      req.response.statusCode = resp.statusCode;
      String? upstreamContentType;
      resp.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        if (lower == HttpHeaders.contentTypeHeader ||
            lower == HttpHeaders.transferEncodingHeader) {
          // content-type 单独记录：iOS/macOS 的 AVPlayer 对 URL 只认这个
          // 头判断音频类型（扩展名只在本地文件场景生效），照抄 CDN 的
          // `application/octet-stream` 会让它直接判成打不开。
          if (lower == HttpHeaders.contentTypeHeader && values.isNotEmpty) {
            upstreamContentType = values.first;
          }
          return;
        }
        req.response.headers.set(name, values);
      });
      final resolvedContentType = resolveProxyContentType(
        extension: audioExtensionOf(target),
        upstream: upstreamContentType,
      );
      // 只在“纠正过”时留痕：真机排查 iOS 起播失败时，这一行能直接看出
      // CDN 到底把 flac 标成了什么。
      final upstreamTrimmed = upstreamContentType?.trim();
      final upstreamBase = upstreamTrimmed?.split(';').first.trim().toLowerCase();
      if (upstreamBase == null ||
          upstreamBase.isEmpty ||
          upstreamBase != resolvedContentType) {
        debugPrint('[AudioHandler] 代理纠正 Content-Type: '
            '${upstreamTrimmed ?? '<none>'} → $resolvedContentType');
      }
      req.response.headers.set(
        HttpHeaders.contentTypeHeader,
        resolvedContentType,
      );
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

      // 空闲超时注入错误结束响应：此时响应头多半已发出（502 写不进去，
      // 外层 catch 里的写状态码会被吞掉），连接被关闭后引擎侧表现为流
      // 截断错误——正是我们想要的「响亮失败」。
      final timedBody = resp.timeout(
        _upstreamIdleTimeout,
        onTimeout: (sink) {
          sink.addError(
            StateError('上游数据流停滞超 $_upstreamIdleTimeout'),
          );
          sink.close();
        },
      );

      // iOS/macOS 的 AVPlayer 起播前先发 `Range: bytes=0-1` 探测，并要求
      // 服务端真的按范围回 206；安卓 ExoPlayer / 桌面 mpv 对 200 是宽容的。
      // 酷狗 CDN 有节点会忽略 Range 直接回 200 全量（下载续传那边已踩过，
      // 见 DownloadService.resolveResumeOffset），所以不能把这条契约外包给
      // 上游：长度已知时在代理侧自己切出 206 片段。
      final requestedRange = parseByteRange(range);
      final totalLength = resp.headers.contentLength;
      final mustSlice = req.method == 'GET' &&
          range != null &&
          requestedRange != null &&
          resp.statusCode == HttpStatus.ok &&
          totalLength >= 0;
      if (mustSlice) {
        if (requestedRange.start >= totalLength) {
          req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          req.response.headers
              .set(HttpHeaders.contentRangeHeader, 'bytes */$totalLength');
          req.response.headers.contentLength = 0;
          await req.response.close();
          return;
        }
        final end = requestedRange.end == null
            ? totalLength - 1
            : math.min(requestedRange.end!, totalLength - 1);
        final length = end - requestedRange.start + 1;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${requestedRange.start}-$end/$totalLength',
        );
        req.response.headers.contentLength = length;
        debugPrint('[AudioHandler] 上游忽略 Range（$range → 200），'
            '本地切片 206: bytes ${requestedRange.start}-$end/$totalLength');
        await sliceByteStream(
          timedBody,
          skip: requestedRange.start,
          count: length,
        ).pipe(req.response);
        return;
      }
      if (range != null && resp.statusCode != HttpStatus.partialContent) {
        debugPrint('[AudioHandler][WARN] 上游未按 Range 返回且无法本地切片: '
            'range=$range status=${resp.statusCode} len=$totalLength '
            'ct=$upstreamContentType');
      }
      await timedBody.pipe(req.response);
    } catch (e) {
      // 只记录 host，不打印带签名/令牌的完整 URL。stage 能区分是建连卡死
      // 还是已连上但响应头迟迟不回；elapsed 与代理超时阈值可直接对照。
      debugPrint('[AudioHandler] 代理上游失败: stage=$stage host=$host '
          'elapsed=${stopwatch.elapsedMilliseconds}ms '
          'error=${_describeProxyError(e)}');
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    } finally {
      // 每请求一个 client，无论成功还是 seek/切歌导致的中止都必须关闭，
      // 否则每次中止都泄漏一个 socket。
      client.close(force: true);
    }
  }

  /// 代理路径：`/play/<seq>[.<ext>]`。
  ///
  /// 后缀有三个用处：① 给 mpv / ExoPlayer 这类会按扩展名挑 demuxer 的后端
  /// 一个明确提示；② 本地文件分支本来就按扩展名推断类型，远端与本地统一
  /// 后路径和 Content-Type 天然一致；③ 真机日志里一眼看出本次加载的容器。
  ///
  /// 注意 iOS 的真实机制：AVPlayer 对**远端 URL** 判音频类型只认响应头
  /// `Content-Type`（路径扩展名只在本地文件场景生效，见 just_audio 作者在
  /// SO 66292875 的答复），所以真正治病的是 [resolveProxyContentType] 对
  /// MIME 的纠正；这里带后缀是配套提示，不能只靠它。just_audio 自带的
  /// headers/缓存代理同样保留原始 path，理由相同。
  ///
  /// 只透传已知音频后缀，避免把 `.php`/`.json` 之类塞进路径。
  @visibleForTesting
  static String proxyPathFor(int seq, String location) {
    final ext = audioExtensionOf(location);
    return ext == null ? '/play/$seq' : '/play/$seq.$ext';
  }

  /// 从代理路径里取路由序号：`/play/7` 与 `/play/7.flac` 都是 7，其余 null。
  @visibleForTesting
  static int? proxySeqFromPath(String path) {
    final last = path.split('/').last;
    final dot = last.indexOf('.');
    return int.tryParse(dot < 0 ? last : last.substring(0, dot));
  }

  /// 认作音频文件的后缀白名单（小写、无点）。
  ///
  /// 只认这些，避免把路径/查询串里的其它点号误当文件后缀（如 `...&v=1.2`）。
  ///
  /// 与 [localAudioSupportedExtensions] 的并集对齐：本地扫描得到的格式
  /// 如果不在这个表里，代理路径就没有后缀、Content-Type 也会被打成
  /// `audio/mpeg`，后端按扩展名挑 demuxer 时会直接打不开（issue #32 里
  /// `.aiff` 就踩过这条：能列出、能扫描，就是放不出来）。
  static const Set<String> _audioExtensions = {
    'mp3',
    'flac',
    'm4a',
    'm4b',
    'mp4',
    'aac',
    'wav',
    'ogg',
    'oga',
    'opus',
    'ape',
    'wma',
    'caf',
    'aiff',
    'aif',
    'aifc',
    'wv',
    'tta',
    'mka',
    'dsf',
    'dff',
  };

  /// 从远端 URL 的 path 或本地文件路径里取音频后缀（小写、无点）；未知返回 null。
  ///
  /// 远端 URL **只看 path**：查询串里的 `.mp3` 不是文件后缀，不能拿来标记容器。
  @visibleForTesting
  static String? audioExtensionOf(String location) {
    var path = location;
    if (location.contains('://')) {
      path = Uri.tryParse(location)?.path ?? '';
    }
    final name = path.split(RegExp(r'[/\\]')).last;
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return null;
    final ext = name.substring(dot + 1).toLowerCase();
    return _audioExtensions.contains(ext) ? ext : null;
  }

  /// 音频后缀 → Content-Type；未知返回 null。
  @visibleForTesting
  static String? contentTypeForExtension(String? extension) {
    return switch (extension?.toLowerCase()) {
      'flac' => 'audio/flac',
      'mp3' => 'audio/mpeg',
      'm4a' || 'm4b' || 'mp4' || 'caf' => 'audio/mp4',
      'aac' => 'audio/aac',
      'wav' => 'audio/wav',
      'ogg' || 'oga' || 'opus' => 'audio/ogg',
      'ape' => 'audio/x-ape',
      'wma' => 'audio/x-ms-wma',
      'aiff' || 'aif' || 'aifc' => 'audio/aiff',
      'wv' => 'audio/x-wavpack',
      'tta' => 'audio/x-tta',
      'mka' => 'audio/x-matroska',
      'dsf' => 'audio/x-dsf',
      'dff' => 'audio/x-dff',
      _ => null,
    };
  }

  /// 代理响应的 Content-Type：**后缀优先**，其次上游，最后兜底 audio/mpeg。
  ///
  /// 后缀优先的原因：酷狗 tracker CDN 的 flac 直链常回
  /// `application/octet-stream`，个别节点甚至把 flac 标成 `audio/mpeg`；
  /// 前者让 AVFoundation 认不出容器，后者会诱导它按 MP3 解析，最终都是
  /// `(-11828) Cannot Open`。后缀取自我们自己的目标 URL，比 CDN 的声明可信；
  /// 上游类型仅在拿不到后缀（如重定向型外链）时使用。
  @visibleForTesting
  static String resolveProxyContentType({
    String? extension,
    String? upstream,
  }) {
    final byExtension = contentTypeForExtension(extension);
    if (byExtension != null) return byExtension;
    final trimmed = upstream?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    return 'audio/mpeg';
  }

  /// 本地文件路径推断音频 Content-Type（默认 audio/mpeg）。
  @visibleForTesting
  static String contentTypeForPath(String path) {
    return contentTypeForExtension(audioExtensionOf(path)) ?? 'audio/mpeg';
  }

  /// 单段字节范围的解析结果：`bytes=start-end` / `bytes=start-`。
  static final RegExp _byteRangePattern = RegExp(r'^bytes=(\d+)-(\d*)$');

  /// 解析 `Range: bytes=start[-end]`。
  ///
  /// 只认单段且格式严格的形态；畸形、多段、后缀式（`bytes=-500`）一律返回
  /// null，调用方按「上游自己处理」透传，不在代理侧猜测语义。
  @visibleForTesting
  static ({int start, int? end})? parseByteRange(String? header) {
    if (header == null) return null;
    final match = _byteRangePattern.firstMatch(header.trim());
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    if (start == null) return null;
    final endText = match.group(2) ?? '';
    if (endText.isEmpty) return (start: start, end: null);
    final end = int.tryParse(endText);
    if (end == null || end < start) return null;
    return (start: start, end: end);
  }

  /// 从字节流里切出 `[skip, skip + count)`；count 为 null 表示切到末尾。
  ///
  /// 只用于「上游忽略 Range 返回 200」的兜底：把全量流转成符合 206 语义的
  /// 片段。拿够 count 字节后 `return` 会取消上游订阅——AVPlayer 探测
  /// `bytes=0-1` 时只取前 2 字节，不会把整首歌拉完。
  @visibleForTesting
  static Stream<List<int>> sliceByteStream(
    Stream<List<int>> source, {
    required int skip,
    int? count,
  }) async* {
    var toSkip = skip;
    var remaining = count;
    await for (final chunk in source) {
      var data = chunk;
      if (toSkip > 0) {
        if (data.length <= toSkip) {
          toSkip -= data.length;
          continue;
        }
        data = data.sublist(toSkip);
        toSkip = 0;
      }
      if (remaining == null) {
        yield data;
        continue;
      }
      if (remaining <= 0) return;
      if (data.length >= remaining) {
        yield data.sublist(0, remaining);
        return;
      }
      remaining -= data.length;
      yield data;
    }
  }

  Future<void> _serveLocalFile(HttpRequest req, String path) async {
    try {
      final file = File(path);
      if (!file.existsSync()) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final fileSize = file.lengthSync();
      final range = req.headers.value(HttpHeaders.rangeHeader);
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      req.response.headers.set(
        HttpHeaders.contentTypeHeader,
        contentTypeForPath(path),
      );

      if (range != null && range.startsWith('bytes=')) {
        final parts = range.substring(6).split('-');
        int? start;
        int? end;
        // 合法形态仅三种：`start-end` / `start-` / `-suffix`；其余（含
        // `bytes=-`、段数不对、非数字）视为畸形，直接 416。
        if (parts.length == 2 && parts[0].isNotEmpty) {
          start = int.tryParse(parts[0]);
          if (parts[1].isNotEmpty) end = int.tryParse(parts[1]);
        } else if (parts.length == 2 && parts[1].isNotEmpty) {
          // 后缀范围 bytes=-N：取文件末尾 N 字节（此前误实现为开头 N 字节）。
          final suffix = int.tryParse(parts[1]);
          if (suffix != null && suffix > 0) {
            start = math.max(0, fileSize - suffix);
            end = fileSize - 1;
          }
        }
        // 不满足/畸形必须 416：
        // - 解析不出起点（畸形或 N<=0 的后缀）；
        // - 起点越界（文件比后端以为的短，如缓存被清理，end<start 会让
        //   contentLength 为负，直接抛异常挂在请求上）；
        // - 显式 end < start。
        if (start == null ||
            start >= fileSize ||
            (end != null && end < start)) {
          req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes */$fileSize',
          );
          await req.response.close();
          return;
        }
        // 显式 end 超出 EOF 必须 clamp 到 fileSize-1：否则 contentLength
        // 超过实际可发字节，客户端会一直等剩余数据直至挂起。
        final actualEnd = math.min(end ?? fileSize - 1, fileSize - 1);
        final length = actualEnd - start + 1;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(
            HttpHeaders.contentRangeHeader, 'bytes $start-$actualEnd/$fileSize');
        req.response.headers.contentLength = length;
        final stream = file.openRead(start, actualEnd + 1);
        await stream.pipe(req.response);
      } else {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentLength = fileSize;
        final stream = file.openRead();
        await stream.pipe(req.response);
      }
    } catch (e) {
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _loadViaProxy(String url) async {
    // content:// 媒体库地址只能由平台播放器直读：ExoPlayer 有
    // ContentDataSource，本地文件代理只认真实路径（`File('content://…')`
    // 必然打不开）。Android 10 的分区存储会拒绝按裸路径读其它应用的媒体
    // 文件，那类机器上这是唯一能播的通道（issue #32）。
    if (url.startsWith('content://')) {
      final seq = ++_loadSeq;
      debugPrint('[AudioHandler] 直读媒体库地址 seq=$seq target=content');
      try {
        await _enqueueEngineLoad(seq, url);
      } on PlayerException catch (e) {
        debugPrint('[AudioHandler] 引擎加载失败 code=${e.code} '
            'target=content message=${e.message}');
        throw Exception('播放失败: ${e.message}');
      }
      return;
    }
    await _ensureProxy();
    final seq = ++_loadSeq;
    final isRemote = url.startsWith('http://') || url.startsWith('https://');
    _proxyRoutes[seq] = isRemote
        ? _ProxyRoute(url: url)
        : _ProxyRoute(localPath: url);
    // 只保留最近几个路由：后端换源后的旧请求应尽快失效，
    // 同时给在途的延迟 Range 补发留足窗口。
    while (_proxyRoutes.length > 3) {
      _proxyRoutes.remove(_proxyRoutes.keys.first);
    }
    // 代理路径带上目标的音频后缀：iOS/macOS 的 AVPlayer 靠它（或
    // Content-Type）判容器，纯数字路径会被判成无法识别的媒体。
    final ext = audioExtensionOf(url);
    final proxyUrl =
        'http://127.0.0.1:${_proxyServer.port}${proxyPathFor(seq, url)}';
    // 真机排查用：代理路径（无令牌）与目标类型，iOS 上可直接确认后缀已带上。
    debugPrint('[AudioHandler] 代理加载 seq=$seq ext=${ext ?? '<none>'} '
        'target=${isRemote ? 'remote' : 'local'}');
    try {
      await _enqueueEngineLoad(seq, proxyUrl);
    } on PlayerException catch (e) {
      // 加载失败时顺手探测本机代理是否还活着：socket 已死就作废，下一次
      // 加载/2s 重试会自动重绑，不再整进程卡在死端口上直到重启 App。
      await _proxyServer.invalidateIfUnreachable();
      // 诊断：code 是平台错误码（iOS = NSError.code：-11828 容器识别失败、
      // -11800/-1022 网络/ATS、-11850 会话被停）。此前只抛 message 把 code
      // 丢了，线上只能看到「Cannot Open」这种无信息文案。
      debugPrint('[AudioHandler] 引擎加载失败 code=${e.code} '
          'message=${e.message} ext=${ext ?? '<none>'} '
          'target=${isRemote ? 'remote' : 'local'}');
      throw Exception('播放失败: ${e.message}');
    } catch (_) {
      // 加载超时等非 PlayerException 同样探测一次；代理死了则下一轮重绑。
      await _proxyServer.invalidateIfUnreachable();
      rethrow;
    }
  }

  // ---- 引擎加载串行门 ----------------------------------------------------
  //
  // 桌面统一走 media_kit(libmpv) 后端后，WinRT MediaPlayer 高频 setUrl 的
  // COM 线程竞态崩溃根源已消除，最小加载间隔 workaround 已随迁移删除；
  // 但串行门本身保留——它承载的语义与后端无关：
  // 1. 串行：同一时刻至多一个 setUrl 在 native 侧执行（异步链排队）；
  // 2. 只加载最新：排队期间出现更新的 load 注册时，旧 load 直接跳过
  //    （不碰引擎），上层 playSong 的 hash 守卫会把对应的旧流程收尾。
  // 连点 N 次的净效果：队列里的旧任务瞬间跳过，只有最后一次真正进引擎。

  /// 引擎加载串行链的尾端（Promise 链式排队）。
  Future<void> _engineLoadChain = Future<void>.value();

  Future<void> _enqueueEngineLoad(int seq, String proxyUrl) {
    final task = _engineLoadChain
        .then((_) => _performEngineLoad(seq, proxyUrl));
    // 推进链尾但不吞掉调用方的异常：失败的任务本身仍会把错误抛给
    // 等待它的 _loadViaProxy，链上后续任务不受影响。
    _engineLoadChain = task.then(
      (_) {},
      onError: (_) {},
    );
    return task;
  }

  Future<void> _performEngineLoad(int seq, String proxyUrl) async {
    if (seq != _loadSeq) return; // 已被更新的加载取代，跳过
    try {
      await audioPlayer.setUrl(proxyUrl).timeout(_engineLoadTimeout);
    } on TimeoutException {
      // Future.timeout 只结束 Dart 侧等待，不会取消原生 setUrl：旧加载仍可能
      // 挂在 ExoPlayer 上，紧接着重试的新 load 会与它撞在同一个平台实例。
      // 这里显式 stop 清掉旧加载，并给 stop 自身设独立上限，避免堵死重试链。
      await _abortTimedOutNativeLoad();
      throw Exception('音频加载超时，请检查网络后重试');
    }
  }

  Future<void> _abortTimedOutNativeLoad() async {
    try {
      await audioPlayer.stop().timeout(_engineStopTimeout);
    } catch (error) {
      debugPrint('[AudioHandler] 超时后停止原生加载失败: $error');
    }
  }

  @override
  Future<void> updateQueue(List<MediaItem> queue) async {
    this.queue.add(queue);
  }

  Future<void> setSongQueue({
    required List<Song> queueSongs,
    required int queueIndex,
    Song? currentSong,
  }) async {
    _hasLoadedMedia = true;
    _queueIndex = queueIndex < 0 ? 0 : queueIndex;
    queue.add(_buildSystemQueue(queueSongs, _queueIndex));
    // 暂停时编辑队列不会触发引擎事件，须同步更新系统当前项。
    _syncReportedQueueIndex();
    if (currentSong != null) {
      // 换队列但当前曲没变（歌单分页补全、插入下一首）时复用歌词快照重建，
      // 别把锁屏歌词/手环标题冲掉；真正换歌则清空快照按新歌重建。
      final sameAsLoaded = _isSameSystemSong(_currentSong, currentSong);
      _currentSong = currentSong;
      if (sameAsLoaded) {
        _pushCurrentMediaItem();
      } else {
        _resetLyricSnapshot();
        _systemMediaArt.ensure(currentSong);
        mediaItem.add(_mediaItemFor(currentSong, includeArt: true));
      }
    }
  }

  /// 两首歌是否同一首（系统媒体会话换队列时复用歌词快照的判据）：
  /// 非空 hash 按 hash，hash 为空（云盘等来源）退回歌曲 id。
  static bool _isSameSystemSong(Song? a, Song? b) {
    if (a == null || b == null) return false;
    if (identical(a, b)) return true;
    if (a.hash.isNotEmpty || b.hash.isNotEmpty) return a.hash == b.hash;
    return a.id == b.id;
  }

  /// 用最近一次歌词快照重建当前媒体的 MediaItem（队列刷新 / 标题开关切换）。
  void _pushCurrentMediaItem() {
    final song = _currentSong;
    if (song == null) return;
    final item = buildLyricMediaItem(
      song: song,
      lyricText: _lastLyricText,
      translationText: _lastTranslationText,
      romanizationText: _lastRomanizationText,
      fullLyricLrc: _lastFullLyricLrc,
      bluetoothLyricsTitleSync: _bluetoothLyricsTitleSync,
      positionMs: _lastPositionMs,
      durationMs: _lastDurationMs,
      playing: _lastPlaying,
      artUri: _systemMediaArt.artUriFor(song.coverUrl),
    );
    mediaItem.add(item);
    _logPublishedLyricMeta(song, item.extras ?? const <String, dynamic>{});
  }

  /// 上一次落日志的元数据签名（每首歌最多两行：当前行首发、整首 LRC 就绪）。
  String? _lastLyricMetaLogSignature;

  /// 把「实际下发的媒体会话歌词字段」记一行诊断。
  ///
  /// 车机/锁屏歌词只认 MediaSession，而这条通道此前在车主导出的应用日志里
  /// 没有任何痕迹（原生 `Log.d` 不进导出日志），排查只能靠 `adb logcat`。
  /// 记下真正下发的 key 列表与长度，才能和车机端声称读取的字段对照——issue
  /// #22 的 `"}` 乱码就是靠「车机到底读了哪个字段」这一步卡住的。
  ///
  /// 按 `歌曲 + 是否已带整首 LRC` 去重，日志量恒定，不会挤掉环形缓存里的
  /// 其它关键行；清空态（暂停/切歌触发的空元数据）不记。
  void _logPublishedLyricMeta(Song song, Map<String, dynamic> extras) {
    final fullLrc = extras['full_lrc'] as String?;
    final hasLrc = fullLrc != null && fullLrc.isNotEmpty;
    if (!hasLrc && extras['lyric'] == null) return;
    final signature = '${song.hash}|$hasLrc';
    if (signature == _lastLyricMetaLogSignature) return;
    _lastLyricMetaLogSignature = signature;
    final plainLen = (extras['lyrics'] as String?)?.length ?? 0;
    debugPrint(
      '[LyricMeta] 系统歌词元数据下发: song="${song.title}" '
      'fullLrcLen=${fullLrc?.length ?? 0} plainLen=$plainLen '
      'pos=${extras['position']}ms playing=${extras['playing']} '
      'keys=[${extras.keys.join(',')}]',
    );
  }

  /// 清空歌词快照（新歌开播/换歌时调用）。
  void _resetLyricSnapshot() {
    _lastLyricText = null;
    _lastTranslationText = null;
    _lastRomanizationText = null;
    _lastFullLyricLrc = null;
    _lastPositionMs = null;
    _lastDurationMs = null;
    _lastPlaying = null;
  }

  // ---- 系统媒体会话歌词（LyricInfo 协议，上游 3.3.0 #134/#151）----------
  //
  // Android 系统媒体会话（ColorOS/OriginOS 锁屏岛、状态栏歌词）与
  // Lyricon/LyricProvider 等三方歌词插件不读应用内歌词，只从 MediaSession
  // metadata 的 extras 里取：`lyric/currentLyric/translationLyric/romanLyric`
  // 为当前行，`full_lrc` 与 `org.akanework.lyricinfo.FULL_LYRICS` 为整首标准
  // LRC，另有 `lyricInfo` JSON 走 LyricInfo 协议。fork 重写 handler 时漏移
  // 这段桥接，导致上述消费方全部拿不到歌词（triage §4.1）。

  /// 更新当前播放歌曲的 MediaSession 元数据，写入歌词字段。
  ///
  /// [lyricText] 为 `null` 表示清空歌词（暂停/切歌/无歌词）：整组歌词字段
  /// 一并移除，避免锁屏停在半句上；[fullLyricLrc] 为整首标准 LRC，只在当前
  /// 行/歌词列表变化时由控制器传入（控制器侧按歌词列表 identity 缓存，
  /// 不会每个位置 tick 重新格式化）。
  ///
  /// [positionMs]/[durationMs]/[playing] 为播放进度快照：车机/锁屏歌词组件
  /// 按整首 LRC 自己滚动高亮时需要连续位置，而它们不一定读 PlaybackState
  /// （issue #22 二次排查）。同一行内的心跳只更新这三个字段，当前行/整首
  /// LRC 复用调用方传入的快照，不会重复格式化。
  ///
  /// 无当前歌曲（系统会话尚未 loadSong）时静默忽略：此时 mediaItem 还不存在，
  /// 凭空 add 会让 audio_service 贴出无内容的媒体通知。
  void updateLyricMetadata({
    String? lyricText,
    String? translationText,
    String? romanizationText,
    String? fullLyricLrc,
    int? positionMs,
    int? durationMs,
    bool? playing,
  }) {
    final song = _currentSong;
    if (song == null) return;
    _lastLyricText = lyricText;
    _lastTranslationText = translationText;
    _lastRomanizationText = romanizationText;
    _lastFullLyricLrc = fullLyricLrc;
    _lastPositionMs = positionMs;
    _lastDurationMs = durationMs;
    _lastPlaying = playing;
    _pushCurrentMediaItem();
  }

  /// 构建带歌词字段的 MediaItem（纯函数：单测不创建 AudioPlayer/不碰平台通道）。
  @visibleForTesting
  static MediaItem buildLyricMediaItem({
    required Song song,
    String? lyricText,
    String? translationText,
    String? romanizationText,
    String? fullLyricLrc,
    bool bluetoothLyricsTitleSync = false,
    int? positionMs,
    int? durationMs,
    bool? playing,
    Uri? artUri,
  }) {
    return MediaItem(
      id: song.hash.isEmpty ? song.id : song.hash,
      album: song.albumName,
      title: buildLyricMediaTitle(
        song: song,
        lyricText: lyricText,
        bluetoothLyricsTitleSync: bluetoothLyricsTitleSync,
      ),
      artist: song.artist,
      duration: song.duration,
      // [artUri] 由持有者按解析状态给出；未传（纯函数单测/无解析器）时
      // 退回「本地伪 URL 不下发」的保守规则。
      artUri: artUri ?? systemArtUriFallback(song),
      extras: buildLyricMediaExtras(
        song: song,
        lyricText: lyricText,
        translationText: translationText,
        romanizationText: romanizationText,
        fullLyricLrc: fullLyricLrc,
        positionMs: positionMs,
        durationMs: durationMs,
        playing: playing,
      ),
    );
  }

  /// 媒体标题：手环/AVRCP 标题同步开启且当前行非空时为歌词行，否则歌名。
  ///
  /// 只覆盖 title，artist/album 保持歌曲信息：手环与部分车机只显示 title，
  /// 覆盖后即可见实时歌词；关闭时回落到歌名（清空歌词的暂停态同理）。
  @visibleForTesting
  static String buildLyricMediaTitle({
    required Song song,
    String? lyricText,
    bool bluetoothLyricsTitleSync = false,
  }) {
    if (bluetoothLyricsTitleSync && lyricText != null && lyricText.isNotEmpty) {
      return lyricText;
    }
    return song.title;
  }

  /// 歌词元数据 extras（供 MediaSession/第三方歌词插件读取）。
  ///
  /// 字段与上游 3.3.0 对齐：
  /// - `lyric/currentLyric`：当前行原文；
  /// - `translationLyric/romanLyric`：当前行翻译/音译；
  /// - `full_lrc`：整首标准 LRC；`org.akanework.lyricinfo.FULL_LYRICS`：同值
  ///   协议别名；`org.akanework.lyricinfo.CURRENT_LYRIC`：当前行协议别名；
  /// - `lyrics`：整首 LRC 去掉时间标签后的纯文本（车机歌词槽只认纯文本，
  ///   见 issue #22；带标签的整首 LRC 在这类消费方上会原样显示成乱码）；
  /// - `position/duration/playing`：当前播放进度快照。车机/锁屏歌词组件要
  ///   自己按进度推进高亮就必须拿到连续的位置，而它们不一定读 PlaybackState
  ///   （issue #22 二次排查）；
  /// - `lyricInfo`：LyricInfo JSON（见 [buildLyricInfoJson]）。
  ///
  /// 值为空（null 或空串）的字段整体省略（不是写空串）：系统侧不区分
  /// null/空串，写空字段只会让第三方歌词插件把当前行渲染成空行；清空歌词
  /// 时 extras 只剩 `hash/songId`，与上游「lyricText 为 null = 清空」一致。
  @visibleForTesting
  static Map<String, dynamic> buildLyricMediaExtras({
    required Song song,
    String? lyricText,
    String? translationText,
    String? romanizationText,
    String? fullLyricLrc,
    int? positionMs,
    int? durationMs,
    bool? playing,
  }) {
    final line = _nonEmptyOrNull(lyricText);
    final translation = _nonEmptyOrNull(translationText);
    final romanization = _nonEmptyOrNull(romanizationText);
    final fullLrc = _nonEmptyOrNull(fullLyricLrc);
    final plainLyrics = LrcFormatter.toPlainText(fullLrc);
    final lyricInfoJson = buildLyricInfoJson(
      song: song,
      lyricText: line,
      translationText: translation,
      romanizationText: romanization,
      fullLyricLrc: fullLrc,
    );
    return <String, dynamic>{
      'hash': song.hash,
      'songId': song.id,
      // Dart 3.8 null-aware elements：值为 null 时该键整体省略。
      'lyric': ?line,
      'currentLyric': ?line,
      'translationLyric': ?translation,
      'romanLyric': ?romanization,
      'full_lrc': ?fullLrc,
      'lyrics': ?plainLyrics,
      'org.akanework.lyricinfo.FULL_LYRICS': ?fullLrc,
      'org.akanework.lyricinfo.CURRENT_LYRIC': ?line,
      'position': ?positionMs,
      'duration': ?durationMs,
      'playing': ?playing,
      'lyricInfo': ?lyricInfoJson,
    };
  }

  /// 空串归一化为 null（歌词字段统一按「有内容才写」处理）。
  static String? _nonEmptyOrNull(String? value) =>
      value == null || value.isEmpty ? null : value;

  /// LyricInfo 协议 JSON（ColorOS/OriginOS 锁屏岛、状态栏歌词）。
  ///
  /// 结构对齐上游 3.3.0：`songName/artist/album/songId/lyric` 必有，
  /// `translation/roma` 非空才带；`lyric` 优先整首 LRC（锁屏岛按全量歌词
  /// 滚动），没有 LRC 时退回当前行。
  ///
  /// 与上游的差异（有意为之）：上游只在**当前行非空**时才生成 JSON，纯音乐
  /// 间奏（空行）会让锁屏歌词整体消失再重建；这里只要还有整首 LRC 就保留
  /// JSON，仅省略当前行字段，滚动歌词不闪断。
  ///
  /// 返回 `null` 表示没有可下发的歌词内容（清空/无歌词）。
  @visibleForTesting
  static String? buildLyricInfoJson({
    required Song song,
    String? lyricText,
    String? translationText,
    String? romanizationText,
    String? fullLyricLrc,
  }) {
    final hasCurrentLine = lyricText != null && lyricText.isNotEmpty;
    final hasFullLrc = fullLyricLrc != null && fullLyricLrc.isNotEmpty;
    if (!hasCurrentLine && !hasFullLrc) return null;
    final map = <String, dynamic>{
      'songName': song.title,
      'artist': song.artist,
      if (song.albumName != null && song.albumName!.isNotEmpty)
        'album': song.albumName,
      'songId': song.id.isNotEmpty ? song.id : song.hash,
      if (translationText != null && translationText.isNotEmpty)
        'translation': translationText,
      if (romanizationText != null && romanizationText.isNotEmpty)
        'roma': romanizationText,
      // `lyric` 必须是最后一个字段（issue #22）：车机端存在「取 `"lyric":"` 之后
      // 全部内容」的傻瓜解析器，JSON 收尾结构会一起被显示出来。放在末位时这段
      // 垃圾固定只有 `"}`，比后面还跟着 songId/translation 之类字段要好得多。
      // JSON 字段顺序对规范解析器无影响，所以这条只是「减少对方的错」。
      'lyric': hasFullLrc ? fullLyricLrc : lyricText,
    };
    return jsonEncode(map);
  }

  @override
  Future<void> play({bool userInitiated = true}) async {
    // 系统媒体入口（audio_service 无参调用 play()，userInitiated 默认 true）
    // 必须完整经控制器闸门：这里只转发 _onPlay，不再自己直调
    // audioPlayer.play()，否则断连挂起 / SCO-only / 永久失焦会被绕过外放
    // （且不会走控制器的 _confirmPlaybackStarted，导致状态与磁盘标记不一致）。
    // 控制器内部起播走 play(userInitiated: false)，仍由 _requestPlayback 单点过闸。
    if (userInitiated) {
      _onPlay?.call();
      return;
    }
    // 曲末恢复：completed 且位置停在尾部时，移动端原生 just_audio 的
    // playing 是陈旧 true（EOF 不回写），直接 play() 会被其首行
    // `if (playing) return` 短路——通知栏/锁屏/耳机媒体键的播放键在曲末
    // 按了毫无反应。与应用内 togglePlay 的 completed 分支同构：pause 归位
    // 后 seek(0) 重播本曲（去重标记由控制器「重新出声作废」不变式清掉）。
    // 只在「停在尾部」时回零：seekToAndPlay/_ensurePlaying 已把位置定位到
    // 曲中的 completed 状态必须原地续播，不能被回零冲掉（判定见
    // PlayerPlaybackLogic.shouldRestartTrackOnPlay）。复位失败不阻断起播。
    final restart = PlayerPlaybackLogic.shouldRestartTrackOnPlay(
      completed: audioPlayer.processingState == ProcessingState.completed,
      duration: audioPlayer.duration,
      position: audioPlayer.position,
    );
    if (restart) {
      debugPrint('[AudioHandler] 曲末收到播放指令 → pause+seek(0) 后重播本曲');
      try {
        if (audioPlayer.playing) {
          await audioPlayer.pause();
        }
        await audioPlayer.seek(Duration.zero);
      } catch (e) {
        debugPrint('[AudioHandler][ERROR] 曲末重播复位失败: $e');
      }
    }
    // iOS：音频会话激活由 just_audio 在起播时触发，但实测晚于 play() 一拍
    // ——playing 先变 true 再回落到 false（界面显示在播、实际没声音，用户
    // 再点一次才正常，与上游 a3a855b 同源）。起播前显式激活一次；失败不
    // 阻断，正常路径仍由 just_audio 自己兜底。
    if (!kIsWeb && Platform.isIOS) {
      try {
        final session = await AudioSession.instance;
        await session.setActive(true);
      } catch (e) {
        debugPrint('[AudioHandler] iOS 音频会话激活失败: $e');
      }
    }
    await audioPlayer.play();
  }

  @override
  Future<void> pause({bool userInitiated = true}) async {
    if (userInitiated) _onPause?.call();
    await audioPlayer.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    await audioPlayer.seek(position);
  }

  @override
  Future<void> skipToNext() async {
    await _onNext?.call();
  }

  @override
  Future<void> skipToPrevious() async {
    await _onPrevious?.call();
  }

  @override
  Future<void> stop() async {
    // 系统「停止」等同用户放弃播放：必须作废自动恢复，否则下一句打断结束
    // 还会把它拉起来（与 pause 同源，见 [attachTransportControls]）。
    _onPause?.call();
    await audioPlayer.stop();
  }

  Future<void> close() async {
    await _playbackEventsSubscription?.cancel();
    _playbackEventsSubscription = null;
    await _proxyServer.close();
    _proxyRoutes.clear();
    await audioPlayer.dispose();
  }

  /// 构建推给系统媒体会话的队列：当前曲含封面，其余精简；超长队列只保留窗口。
  List<MediaItem> _buildSystemQueue(List<Song> songs, int focusIndex) {
    if (songs.isEmpty) {
      return const [];
    }
    final safeFocus = focusIndex.clamp(0, songs.length - 1);
    if (songs.length <= _maxSystemQueueSize) {
      return [
        for (var i = 0; i < songs.length; i++)
          _mediaItemFor(songs[i], includeArt: i == safeFocus),
      ];
    }

    final half = _maxSystemQueueSize ~/ 2;
    var start = safeFocus - half;
    var end = start + _maxSystemQueueSize;
    if (start < 0) {
      start = 0;
      end = _maxSystemQueueSize;
    } else if (end > songs.length) {
      end = songs.length;
      start = end - _maxSystemQueueSize;
    }
    _queueIndex = safeFocus - start;
    return [
      for (var i = start; i < end; i++)
        _mediaItemFor(songs[i], includeArt: i == safeFocus),
    ];
  }

  MediaItem _mediaItemFor(Song song, {bool includeArt = false}) {
    return MediaItem(
      id: song.hash.isEmpty ? song.id : song.hash,
      album: song.albumName,
      title: song.title,
      artist: song.artist,
      duration: song.duration,
      // 队列里的当前曲随解析状态带封面（可能尚未落盘 = null）；其余条目
      // 一律不带，降低 MediaItem 堆积。
      artUri: includeArt ? _systemMediaArt.artUriFor(song.coverUrl) : null,
      extras: {'hash': song.hash, 'songId': song.id},
    );
  }

  /// 没有解析器可用时的封面规则（纯函数）：在线封面原样下发；本地内嵌封面
  /// 的 `localart://` 只在本进程内有效，系统侧解析不了，下发出去只会让
  /// 锁屏/车机拿一个坏 Uri 去请求，不如留空。正常播放路径不走这里——
  /// [SystemMediaArtResolver] 会先把封面落盘再给出 `file://` URI。
  @visibleForTesting
  static Uri? systemArtUriFallback(Song song) {
    final coverUrl = song.coverUrl;
    if (coverUrl == null || LocalArtworkService.isArtworkUrl(coverUrl)) {
      return null;
    }
    return Uri.tryParse(coverUrl);
  }

  /// Android 12 及以下通知「紧凑视图」（收起态）显示的三个按钮在
  /// [controls] 里的下标：上一首/播放/下一首。
  ///
  /// 补丁版 audio_service 的通知 action 列表与 [controls] 同序，自定义按钮
  /// 排在两侧时标准三键不再是 0/1/2——索引指错会让收起态显示成
  /// 「收藏/上一首/播放」。索引越界则整张通知出问题，所以只取实际存在的
  /// 标准键（自定义按钮在中间被隐藏时不足三个）。Android 13+ 系统忽略该参数。
  @visibleForTesting
  static List<int> legacyCompactActionIndices(List<MediaControl> controls) {
    // 只认收起态真正要显示的三键（上一首 / 播放暂停 / 下一首）。不能简单
    // 取「所有非 custom 下标」：以后 buildNotificationControls 若增加
    // seek/stop 等标准键，会把它们也算进来；AudioServicePlugin 只截前 3 个，
    // 收起态就会显示成上一首/播放/快进之类的错误组合。
    final indices = <int>[];
    for (var i = 0; i < controls.length; i++) {
      switch (controls[i].action) {
        case MediaAction.skipToPrevious:
        case MediaAction.play:
        case MediaAction.pause:
        case MediaAction.skipToNext:
          indices.add(i);
        default:
          break;
      }
    }
    return indices.length > 3 ? indices.sublist(0, 3) : indices;
  }

  /// 构建通知卡片/系统媒体卡片的按钮序列。
  ///
  /// 顺序固定为 `[左槽位?] 上一首 播放/暂停 下一首 [右槽位?]`，两个槽位各放
  /// 什么由桥接给出（见 [NotificationButtonSlots]）。同一种按钮只出现一次：
  /// 两侧撞车（旧数据/并发写入）时以左侧为准。
  ///
  /// Android 13+：系统卡片从 PlaybackState 渲染，自定义动作用 4、5 槽，
  /// 在标准三键之外正常显示。
  /// Android 12 及以下：本地补丁版 audio_service 会把自定义按钮一并做进通知
  /// （上游只写 PlaybackState、不进通知），通知 action 列表与本列表同序，
  /// 所以这里返回的下标同时是通知里的下标（见 [legacyCompactActionIndices]）。
  @visibleForTesting
  static List<MediaControl> buildNotificationControls({
    required bool playing,
    required bool customButtonsEnabled,
    NotificationActionBridge? actions,
  }) {
    final controls = <MediaControl>[];
    var used = NotificationSlotAction.none;
    if (customButtonsEnabled && actions != null) {
      used = _addSlotControl(controls, actions.leftAction(), actions);
    }
    controls
      ..add(MediaControl.skipToPrevious)
      ..add(playing ? MediaControl.pause : MediaControl.play)
      ..add(MediaControl.skipToNext);
    if (customButtonsEnabled && actions != null) {
      final right = actions.rightAction();
      if (right != used) _addSlotControl(controls, right, actions);
    }
    return controls;
  }

  /// 把一个槽位按钮追加进 [controls]；返回它实际占用的种类。
  ///
  /// 收藏在不可收藏时（未登录/非酷狗源/没有在播的歌）不显示并回报
  /// `none`——此时另一侧若也配了收藏，同样不会出现。
  static NotificationSlotAction _addSlotControl(
    List<MediaControl> controls,
    NotificationSlotAction action,
    NotificationActionBridge actions,
  ) {
    switch (action) {
      case NotificationSlotAction.like:
        if (!actions.canToggleLike()) return NotificationSlotAction.none;
        final liked = actions.isCurrentSongLiked();
        controls.add(MediaControl.custom(
          androidIcon: liked
              ? 'drawable/ic_notification_heart_filled'
              : 'drawable/ic_notification_heart_outline',
          label: liked ? '取消收藏' : '收藏',
          name: toggleLikeActionName,
        ));
      case NotificationSlotAction.desktopLyrics:
        final lyricsOn = actions.desktopLyricsEnabled();
        controls.add(MediaControl.custom(
          androidIcon: lyricsOn
              ? 'drawable/ic_notification_lyrics_on'
              : 'drawable/ic_notification_lyrics_off',
          label: lyricsOn ? '关闭桌面歌词' : '桌面歌词',
          name: toggleDesktopLyricsActionName,
        ));
      case NotificationSlotAction.playbackMode:
        final mode = actions.playbackMode();
        controls.add(MediaControl.custom(
          androidIcon: mode.androidIcon,
          label: mode.label,
          name: cyclePlaybackModeActionName,
        ));
      case NotificationSlotAction.none:
        break;
    }
    return action;
  }

  /// 上一次落日志的按钮组合签名：播放事件流高频，仅在组合变化时打一行。
  String? _lastLoggedControlsSignature;

  PlaybackState _playbackStateForEvent(PlaybackEvent event) {
    List<MediaControl> controls;
    try {
      controls = buildNotificationControls(
        playing: audioPlayer.playing,
        customButtonsEnabled: _notificationActionsEnabled,
        actions: _notificationActions,
      );
    } catch (e, st) {
      // 按钮构建抛错时回退标准三键，保证广播不断流（外层
      // [_safeBroadcastPlaybackEvent] 另有兜底），同时留下现场。
      debugPrint('[SYNOTIF][ERROR] 构建通知按钮异常，回退标准三键: $e\n$st');
      controls = [
        MediaControl.skipToPrevious,
        if (audioPlayer.playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
      ];
    }
    final signature = controls
        .map((c) =>
            '${c.action.name}:${c.customAction?.name ?? ''}:${c.androidIcon}')
        .join(' | ');
    if (signature != _lastLoggedControlsSignature) {
      _lastLoggedControlsSignature = signature;
      debugPrint('[SYNOTIF] 通知按钮组合(${controls.length}键, '
          'playing=${audioPlayer.playing}, src={${_notificationSourceSnapshot()}}): '
          '$signature');
    }
    return PlaybackState(
      controls: controls,
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekBackward,
        MediaAction.seekForward,
      },
      // 紧凑视图（Android 12 及以下收起的通知）索引指向通知内的 action。
      // 补丁版 audio_service 的通知含自定义按钮且与 controls 同序，所以
      // 按标准键的实际位置取（见 [legacyCompactActionIndices]）；Android
      // 13+ 忽略该参数。
      androidCompactActionIndices: legacyCompactActionIndices(controls),
      processingState: const {
        ProcessingState.idle: AudioProcessingState.idle,
        ProcessingState.loading: AudioProcessingState.loading,
        ProcessingState.buffering: AudioProcessingState.buffering,
        ProcessingState.ready: AudioProcessingState.ready,
        ProcessingState.completed: AudioProcessingState.completed,
      }[audioPlayer.processingState]!,
      playing: audioPlayer.playing,
      updatePosition: audioPlayer.position,
      bufferedPosition: audioPlayer.bufferedPosition,
      speed: audioPlayer.speed,
      queueIndex: _reportedQueueIndex,
    );
  }
}
