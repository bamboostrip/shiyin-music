import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:local_notifier/local_notifier.dart';

import 'config/app_config.dart';
import 'controllers/auth_controller.dart';
import 'controllers/download_controller.dart';
import 'controllers/player_controller.dart';
import 'services/playback_guard.dart';
import 'controllers/local_music_controller.dart';
import 'controllers/theme_controller.dart';
import 'core/api_client_interface.dart';
import 'core/rust_api_client.dart';
import 'services/app_events.dart';
import 'services/app_log_service.dart';
import 'services/cache_service.dart';
import 'services/deep_link_service.dart';
import 'services/desktop_system_integration.dart';
import 'services/desktop_system_media.dart';
import 'services/device_info_service.dart';
import 'services/download_service.dart';
import 'services/global_hotkey_service.dart';
import 'services/image_disk_cache.dart';
import 'services/legacy_migration.dart';
import 'services/lyric_cache_service.dart';
import 'services/music_audio_handler.dart';
import 'services/music_api.dart';
import 'services/network_monitor.dart';
import 'services/notification_button_slots.dart';
import 'services/search_ui_settings.dart';
import 'services/system_ui_mode_controller.dart';
import 'services/voice_search_service.dart';
import 'services/windows_notifier_shortcut.dart';
import 'services/widget_sync_service.dart';
import 'models/music_models.dart';
import 'ui/adaptive_layout.dart';
import 'ui/car_display_viewport.dart';
import 'ui/pages/library_section_controller.dart';
import 'ui/desktop/desktop_tray.dart';
import 'ui/desktop/desktop_window.dart';
import 'ui/desktop/lyrics_overlay_window.dart';
import 'ui/app_theme.dart';
import 'ui/form_factor.dart';
import 'ui/global_shortcuts.dart';
import 'ui/keyboard_shortcuts.dart';
import 'ui/pages/app_shell.dart';
import 'ui/pages/login_page.dart';
import 'ui/widgets/background_crop_view.dart';
import 'ui/widgets/song_action_sheets.dart' show likeFailureMessage;
import 'ui/widgets/toast.dart';

Future<void> main(List<String> args) async {
  // 【Windows/桌面宿主移动端界面调试】：
  // 若想在 Windows 调试时查看手机移动端界面，取消下面这行注释（或命令行传入 --dart-define=FORCE_MOBILE=true）。
  // 注意：此开关优先级最高且对所有构建生效，严禁以启用状态提交——
  // 否则 Windows/macOS/Linux 的桌面骨架会被整体静默禁用。
  // debugDesktopFormFactorOverride = false;

  // desktop_multi_window 子窗口（桌面歌词悬浮窗）入口分流：
  // 子窗口引擎会以 args=['multi_window', id, arguments] 重新执行 main()，
  // 必须最先识别并 return，严禁执行音频服务/主窗窗口管理等重量级初始化。
  if (isLyricsOverlayWindowArgs(args)) {
    await runLyricsOverlayWindow(args);
    return;
  }
  WidgetsFlutterBinding.ensureInitialized();
  // 启动耗时探针：每个阶段打一行 [startup]，车机用户导出日志即可看到
  // 冷启动到底耗在哪一步（系统启动图 → 迁移/Rust/音频 → 主界面首帧）。
  final startupWatch = Stopwatch()..start();
  void logStartup(String stage) {
    debugPrint('[startup] $stage +${startupWatch.elapsedMilliseconds}ms');
  }

  // 落盘日志尽早接管 debugPrint：现有诊断（[shiyin][next]/SYNOTIF/代理错误）
  // 零改动同步落文件，用户侧偶发问题（曲末不跳、通知按钮失灵）事后才有
  // 现场可取证。接管同步先行、路径解析异步不阻塞启动；install 完成后补一次
  // flush，把「路径就绪前先进内存缓冲」的启动日志立刻落盘。
  unawaited(
    AppLogService.install().then((_) => AppLogService.instance.flush()),
  );
  // 全局未捕获异步异常兜底：此前无任何 onError，异常只进控制台且 release
  // 下不可见。这里仅记录并标记已处理（返回 true），不改变既有降级行为。
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('[时音][fatal] 未捕获异步异常: $error\n$stack');
    return true;
  };
  // 图片缓存策略：
  // - 移动端/车机（2-4GB RAM，内存必须克制）：沿用 200 张 / 64MB。封面经
  //   Artwork 解码后最大 600×600×4B ≈ 1.4MB/张，64MB 约可容纳 44 张满尺寸
  //   封面或数百张列表小图，对 2-4GB 设备约占内存 2~3%，且一屏铺开的封面
  //   数远低于该上限，命中率本来够用。
  // - 桌面端：宽窗一屏能铺开几百张封面（推荐页在桌面端把当天全部歌曲/歌单
  //   转成网格），沿用移动端上限会长期处于 LRU 淘汰状态——条目被淘汰后再次
  //   解析只能重新走网络，表现为"进出播放页后整页封面变白再逐张回来"。
  //   桌面内存充裕，单独放宽（Android 不读这一支，车机 RAM 零回归）。
  final cache = PaintingBinding.instance.imageCache;
  if (isDesktopFormFactor) {
    cache.maximumSize = AppConfig.desktopImageMemoryCacheMaxCount;
    cache.maximumSizeBytes = AppConfig.desktopImageMemoryCacheMaxBytes;
  } else {
    cache.maximumSize = AppConfig.imageMemoryCacheMaxCount;
    cache.maximumSizeBytes = AppConfig.imageMemoryCacheMaxBytes;
  }
  // 封面磁盘缓存：只占存储不占 RAM，作为内存淘汰/冷启动时的第二道保险。
  // configure 只登记上限（不做 IO），目录按需惰性创建、裁剪放到首帧之后，
  // 不拖慢冷启动。
  ImageDiskCache.instance.configure(
    isDesktopFormFactor
        ? AppConfig.desktopImageDiskCacheMaxBytes
        : AppConfig.imageDiskCacheMaxBytes,
  );
  // 歌词缓存：按歌曲 hash 独立文件（不再进 SharedPreferences）。同样只登记
  // 上限，目录/裁剪都推迟到首帧之后。
  LyricCacheService.instance.configure(AppConfig.lyricCacheMaxBytes);

  try {
    // 旧标识（ka_music_* 键与目录、Windows com.example / Linux 旧 app id
    // 数据目录）→ 时音命名的一次性迁移。必须先于 RustApiClient.getInstance()
    // 与首次 SharedPreferences 访问：支持目录路径取决于 CompanyName/app id，
    // 迁移晚跑会把登录会话（kg_session.json）与旧键留在旧目录。
    // 迁移内部各阶段独立 try/catch，失败不阻断启动。
    await LegacyMigration.run();
    logStartup('旧数据迁移');
    final client = await RustApiClient.getInstance();
    final api = MusicApi(client);
    logStartup('Rust 引擎');

    // 桌面形态（Windows 等）：初始化窗口尺寸/最小尺寸/几何记忆。
    // 必须在 runApp 之前完成，避免首帧以错误尺寸渲染。
    await DesktopWindow.ensureInitialized();
    final themeController = ThemeController();
    final detectWatch = Stopwatch()..start();
    await themeController.detectAutomotive(const DeviceInfoService());
    logStartup('车机检测 +${detectWatch.elapsedMilliseconds}ms');
    final themeWatch = Stopwatch()..start();
    await themeController.load();
    logStartup('主题读盘 +${themeWatch.elapsedMilliseconds}ms');
    // 「我的」页分组折叠状态：必须在 runApp 之前预读一次（issue #43）。
    // 页面的 initState 只可能异步读盘，首帧就会先按默认值画出「全部展开」，
    // 读盘回来再演 220ms 收起——即用户报的「切到我的页歌单栏伸缩一下」。
    // 预读后 load() 同步命中缓存，首帧即持久化状态。启动页可设为「我的」
    // （StartupPage.mine），那种配置下闪的是冷启动第一帧，所以不能用
    // 「AppShell 里预热」替代。内部已吞掉读盘异常，不阻断启动。
    final sectionWatch = Stopwatch()..start();
    await LibrarySectionController.prime();
    logStartup('我的页折叠读盘 +${sectionWatch.elapsedMilliseconds}ms');
    // 搜索页界面偏好（热搜开关）：在首帧前读到本地值，避免先闪热搜再收起。
    await SearchUiSettings.instance.init();
    // 桌面端可改键（设置 → 键盘快捷键，issue #31）：启动即读一次
    // 持久化配置，坏数据在内部回退默认表，不阻断启动。全局表同理，
    // 读完后 GlobalHotkeyService 会因控制器通知自动重新同步注册。
    unawaited(ShortcutController.instance.load());
    unawaited(GlobalShortcutController.instance.load());

    final channelConfig = resolvePlaybackNotificationChannel(
      isCarMode: themeController.carModeEnabled,
      isAutomotiveDevice: themeController.isAutomotiveDevice,
    );
    debugPrint('[SYNOTIF] 通知渠道定向：channelId=${channelConfig.channelId} '
        'carModeEnabled=${themeController.carModeEnabled} '
        'isAutomotiveDevice=${themeController.isAutomotiveDevice}');
    // 车机判定现场：显式选择 / 自动判定 / 待补判 三者分开打，用户导出的日志
    // 一眼就能看出车机模式这次为什么是开或关（issue #24 的复现取证入口）。
    debugPrint('[CAR] 车机模式启动判定：carMode=${themeController.carModeEnabled} '
        'explicit=${themeController.hasExplicitCarModeChoice} '
        'auto=${themeController.resolvedCarMode} '
        'automotive=${themeController.isAutomotiveDevice} '
        'pending=${themeController.automotiveDetectionPending}');

    // Windows：libmpv 解复用（demux）缓存 32MB→8MB，省 24MB/播放器常驻。
    // 音频码率 128~320kbps、FLAC 约 1Mbps，8MB 足够缓冲 60s 以上音频，
    // 弱网抗抖动不受影响；Linux 保持默认 32MB 不变（作为对照）。bufferSize
    // 是 static 字段，在首个播放器创建（MediaKitPlayer 构造）前生效，故
    // 置于 ensureInitialized() 之前。kIsWeb 前置：web 上访问 Platform.*
    // 会直接 throw。
    if (!kIsWeb && Platform.isWindows) {
      JustAudioMediaKit.bufferSize = 8 * 1024 * 1024;
    }
    // Linux/Windows 桌面：统一注册社区 media_kit(libmpv) 后端（见
    // pubspec.yaml 依赖注释；Windows 自 2026-09 起由 just_audio_windows
    // 迁移而来，记录见 docs/superpowers/specs/
    // 2026-09-11-windows-media-kit-migration-design.md）。必须在创建首个
    // AudioPlayer（AudioService.init → MusicAudioHandler 字段初始化）之前
    // 调用。kIsWeb 前置：web 上访问 Platform.* 会直接 throw（当前 web 构建
    // 因 dart:io 无法编译，此为防御性收敛，保持与 form_factor 判定同构）。
    if (!kIsWeb && (Platform.isLinux || Platform.isWindows)) {
      // Windows 音量合成器/任务管理器里的进程显示名（mpv 原生侧使用，
      // Linux 忽略）；不设则显示默认的 "JustAudioMediaKit"。
      if (Platform.isWindows) JustAudioMediaKit.title = '时音';
      JustAudioMediaKit.ensureInitialized();
    }

    // 桌面系统媒体集成：Windows SMTC（音量浮层/媒体键/锁屏控件）与
    // Linux MPRIS（GNOME/KDE 媒体控件/媒体键）。audio_service 在桌面默认
    // 走 NoOp 平台实现，这里替换为对应平台实现；必须在 AudioService.init
    // 之前调用（audio_service 的 _platform 懒初始化发生在 init 内）。
    // 平台实现初始化失败（无 D-Bus 等）内部已降级，不会阻断启动。
    registerDesktopSystemMediaPlatform();

    final audioWatch = Stopwatch()..start();
    final audioHandler = await AudioService.init(
      // 车机形态不注入通知卡片自定义按钮（红心/桌面歌词）：车机通知渠道
      // 为静默渠道，且车机系统对会话自定义操作的渲染不可控，与通知渠道
      // 一样仅在启动时定向，运行时切换需重启进程。
      builder: () => MusicAudioHandler(
        enableNotificationActions: !(themeController.carModeEnabled ||
            themeController.isAutomotiveDevice),
      ),
      config: AudioServiceConfig(
        androidNotificationChannelId: channelConfig.channelId,
        androidNotificationChannelName: channelConfig.channelName,
        androidStopForegroundOnPause: false,
        // 系统媒体会话封面在原生侧的解码尺寸上限（结果约 512~1023px 见方）。
        // 不设时 audio_service 把封面原图整张解码成位图：在线封面多是 480px
        // 档不受影响，但本地内嵌封面（issue #34 起也下发给系统）常见
        // 1500~3000px 的扫描件，整张解码是 9~36MB/张，车机 256MB 堆上遇到
        // 超大图会直接 OOM。
        artDownscaleWidth: 512,
        artDownscaleHeight: 512,
      ),
    );
    logStartup('音频服务 +${audioWatch.elapsedMilliseconds}ms');

    runApp(
      ShiyinApp(
        client: client,
        api: api,
        audioHandler: audioHandler,
        themeController: themeController,
      ),
    );
    logStartup('主界面已提交');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      logStartup('主界面首帧');
    });
    // 窗口改为「首帧之后才显示」：窗口初始化（几何恢复/最大化/显示器钳制）
    // 与首帧构建期间保持隐藏，用户不会先看到一个空白窗口。带 2s 兜底，
    // 构建异常时窗口也一定会出现。
    DesktopWindow.revealAfterFirstFrame();
    // 车机检测补判：音频服务先于 Activity 启动 Dart 入口时，自定义通道尚未
    // 注册，首次检测只能判「未知」。不阻塞启动，首帧后异步重试，判定为车机
    // 就自动切车机布局（用户无需再手动去设置里打开，issue #24）。
    unawaited(themeController.recheckAutomotiveIfPending());
  } catch (error, stack) {
    // 启动初始化失败（最常见：Rust 引擎 dll/so 加载失败——被杀软隔离、
    // cargo 产物缺失、架构不符；其次窗口/音频服务初始化异常）。此前直接
    // 白屏/白窗且无任何提示。这里以最小依赖（纯 Flutter，不碰引擎）跑一个
    // 错误说明页，至少让用户知道要重装或检查杀软。
    logStartup('初始化失败');
    debugPrint('[时音][fatal] 启动初始化失败: $error\n$stack');
    // 若关闭拦截已开启而托盘不会创建（Tray.init 在 ShiyinApp.initState），
    // 错误页点 X 会被藏进不存在的托盘，进程永久隐形。先解除拦截。
    await DesktopWindow.disableCloseInterception();
    _runStartupFailureApp(error);
  }
}

/// 启动失败兜底界面。
void _runStartupFailureApp(Object error) {
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.light(useMaterial3: true),
      darkTheme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.error_outline, size: 48),
                const SizedBox(height: 16),
                Text(
                  '${AppConfig.appName} 启动失败',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  '音频引擎初始化失败。可能是杀毒软件隔离了程序组件，'
                  '或安装文件不完整。请尝试重新安装；若反复出现，'
                  '请在杀毒软件中恢复并信任本程序的文件。',
                ),
                const SizedBox(height: 12),
                SelectableText(
                  error.toString(),
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  // 启动失败时窗口同样要出现：ensureInitialized 已不再直接 show，否则
  // 用户看到的只是"点了图标没反应"。
  DesktopWindow.revealAfterFirstFrame();
}

/// PlaybackMode → 通知按钮的图标语义。
///
/// 接线处做一次映射：MusicAudioHandler 只认 [NotificationPlayMode]，不必
/// import PlayerController（控制器反过来依赖 handler，双向 import 只会让
/// 依赖图打结）。
extension on PlaybackMode {
  NotificationPlayMode get forNotification => switch (this) {
        PlaybackMode.playlistLoop => NotificationPlayMode.playlistLoop,
        PlaybackMode.shuffle => NotificationPlayMode.shuffle,
        PlaybackMode.singleLoop => NotificationPlayMode.singleLoop,
      };
}

class ShiyinApp extends StatefulWidget {
  const ShiyinApp({
    super.key,
    required this.client,
    required this.api,
    required this.audioHandler,
    required this.themeController,
  });

  final ApiClientInterface client;
  final MusicApi api;
  final MusicAudioHandler audioHandler;
  final ThemeController themeController;

  @override
  State<ShiyinApp> createState() => _ShiyinAppState();
}

class _ShiyinAppState extends State<ShiyinApp> with WidgetsBindingObserver {
  late final ApiClientInterface _client;
  late final MusicApi _api;
  late final CacheService _cacheService;
  late final DownloadService _downloadService;
  late final DownloadController _downloads;
  late final AuthController _auth;
  late final PlayerController _player;
  late final ThemeController _theme;
  late final LocalMusicController _localMusic;

  /// 系统栏模式的唯一 owner（issue #48）：车机隐藏系统栏 / 其余 edgeToEdge。
  late final SystemUiModeController _systemUiMode;

  /// AI/外部 DeepLink（shiyin://）：仅 Android 原生侧注册，其余平台为 null。
  DeepLinkService? _deepLink;

  /// Android 桌面小部件状态同步：仅 Android 原生侧注册。
  WidgetSyncService? _widgetSync;

  /// 主窗标题随播放（仅桌面形态创建并绑定）。
  DesktopWindowTitleBinder? _windowTitleBinder;

  /// 桌面歌词开关上一次广播到通知卡片的值：PlayerController 的
  /// notifyListeners 频繁（播放态/时长等），重广播一次 playbackState 是
  /// 平台通道调用，只在开关真正翻转时才刷。
  bool _lastNotifiedDesktopLyricsEnabled = false;

  /// 切歌时上一次广播到通知卡片的歌曲标识：红心图标跟随当前歌曲的收藏态，
  /// 切歌当刻即刷新，不等下一个播放事件；桌面歌词开关是全局态不受切歌影响。
  String? _lastNotifiedSongHash;

  /// 上一次广播到通知卡片的播放模式：「播放模式」按钮的图标跟随它，应用内
  /// 切模式（或通知栏点按）后当刻换图标。
  PlaybackMode? _lastNotifiedPlaybackMode;

  /// 主题构建耗时只在首帧打一次日志（诊断冷启动用，后续重建不刷屏）。
  bool _loggedThemeBuild = false;

  /// 通知栏左右槽位的配置变化（设置页写入）→ 立刻按新配置重发按钮。
  void _onNotificationSlotsChanged() {
    final slots = NotificationButtonSlots.current.value;
    debugPrint('[SYNOTIF] 通知栏按钮槽位变化，重广播播放状态：'
        'left=${slots.left.name} right=${slots.right.name}');
    widget.audioHandler.refreshPlaybackControls();
  }

  /// 上一次同步给桌面歌词红心窗口的状态：播放器/登录态通知很频繁，
  /// 按值去重后只在真正变化时过一次平台通道。
  ({String hash, bool liked, bool canLike})? _lastDesktopLyricsLikeState;

  /// 收藏态 / 登录态 / 当前歌曲变化 → 同步桌面歌词红心。
  ///
  /// 与通知红心同一门槛（登录 + 有歌 + 酷狗音源 + 喜欢歌单就绪）；切号在途
  /// （isLoading）时跳过：中段收藏集合被清空会让红心闪一下，最后一次通知
  /// 会带着最终状态重同步。
  void _syncDesktopLyricsLikeState() {
    if (_auth.isLoading) return;
    final song = _player.currentSong;
    final canLike =
        song != null &&
        song.hash.isNotEmpty &&
        _auth.isLoggedIn &&
        _auth.likedPlaylist != null &&
        song.source == SongSource.kugou;
    final liked = song != null && _auth.isLiked(song);
    final state = (hash: song?.hash ?? '', liked: liked, canLike: canLike);
    if (_lastDesktopLyricsLikeState == state) return;
    _lastDesktopLyricsLikeState = state;
    unawaited(
      _player.syncDesktopLyricsLikeState(
        liked: liked,
        canLike: canLike,
        songHash: state.hash,
      ),
    );
  }

  /// 收藏/登录态变化（含收藏失败回滚）→ 刷新通知卡片红心图标。
  /// AuthController 通知频率低，无需按值去重。
  void _refreshNotificationButtons() {
    _syncDesktopLyricsLikeState();
    // 切号在途（isLoading）时跳过重广播：一次切号会连发 4~5 次 auth 通知，
    // 中段 `_resetAccountMemory()` 把 playlists 清空 → likedPlaylist 为 null
    // → canToggleLike 变 false → 通知栏红心按钮被整个摘掉，等资料刷新完成
    // 再出现，用户看到的是「红心闪一下」。最后一次通知（isLoading=false）
    // 会带着最终状态重广播，不会漏。
    if (_auth.isLoading) return;
    final song = _player.currentSong;
    debugPrint('[SYNOTIF] 收到 AuthController 变化，重广播播放状态：'
        'isLoggedIn=${_auth.isLoggedIn} hasSong=${song != null} '
        'canLike=${_auth.isLoggedIn && song != null} '
        'isLiked=${song != null && _auth.isLiked(song)}');
    widget.audioHandler.refreshPlaybackControls();
  }

  /// 上一帧看到的账号身份：只有它变值才算「换了个人」。
  String? _lastAccountUid;

  /// 账号身份变化（切号 / 登出 / 新登录）→ 让播放器退出上一个账号的私人 FM
  /// 会话（见 [PlayerController.resetPersonalFmForAccountSwitch]）。
  ///
  /// 为什么接线在 main 而不是 AuthController：AuthController 不该认识播放器
  /// （它只管身份），而这里是唯一同时握着 `_auth` 与 `_player` 的地方；且切号
  /// 入口有三个（账号面板、设置页、登录页加号快速登录），统一走同一条通知，
  /// 不会漏。
  ///
  /// 必须在 HomePage 的 auth 监听之前注册（本文件 initState 里先于任何
  /// build），否则首页「猜你喜欢」的预览重取会先读到 `isPersonalFmActive=true`
  /// 而直接放弃，卡片停在旧账号那首歌上。
  void _handleAuthIdentityChanged() {
    final uid = _auth.currentUserId;
    if (uid == _lastAccountUid) return;
    _lastAccountUid = uid;
    debugPrint('[时音][auth] 账号身份变化 → 退出私人 FM 会话：uid=$uid');
    _player.resetPersonalFmForAccountSwitch();
  }

  /// 播放器状态变化 → 桌面歌词翻转、切歌或播放模式变化时刷新通知卡片按钮图标。
  /// 红心跟随当前歌曲的收藏态：已红心的歌切出来当刻就是实心，不会一直空心。
  void _onPlayerChangedForNotificationButtons() {
    _syncDesktopLyricsLikeState();
    final enabled = _player.desktopLyricsEnabled;
    final songHash = _player.currentSong?.hash;
    final mode = _player.playbackMode;
    final lyricsFlipped = enabled != _lastNotifiedDesktopLyricsEnabled;
    final songChanged = songHash != _lastNotifiedSongHash;
    final modeChanged = mode != _lastNotifiedPlaybackMode;
    if (!lyricsFlipped && !songChanged && !modeChanged) return;
    _lastNotifiedDesktopLyricsEnabled = enabled;
    _lastNotifiedSongHash = songHash;
    _lastNotifiedPlaybackMode = mode;
    final song = _player.currentSong;
    debugPrint('[SYNOTIF] 通知按钮刷新：lyricsFlipped=$lyricsFlipped '
        'songChanged=$songChanged modeChanged=$modeChanged mode=${mode.name} '
        'song=${song?.title} '
        'isLiked=${song != null && _auth.isLiked(song)} lyricsOn=$enabled');
    widget.audioHandler.refreshPlaybackControls();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _client = widget.client;
    _api = widget.api;
    _cacheService = CacheService();
    _downloadService = DownloadService();
    _downloads = DownloadController(_downloadService, _api);
    _auth = AuthController(_api, _cacheService);
    _localMusic = LocalMusicController();
    _player = PlayerController(_api, widget.audioHandler)
      ..downloadController = _downloads
      ..cacheService = _cacheService
      ..localMusic = _localMusic
      ..vipClaim = _auth.vipClaim
      // 桌面歌词红心：切换动作在 main 接线（PlayerController 不依赖
      // AuthController），子窗只发「点了一下」，结果经桥接回流。
      ..onDesktopLyricsToggleLike = (song) async {
        try {
          await _auth.toggleLike(song);
        } catch (e) {
          // 已回滚（红心弹回）：与通知红心同款可读提示。
          Toast.error(likeFailureMessage(e));
        }
      };
    // 语音点歌（系统助手/车机语音）的 **Activity 路径**：原生把
    // MEDIA_PLAY_FROM_SEARCH 的 query 推过来或暂存，这里接到与媒体会话热路径
    // 同一个 voiceSearchPlay 上。init 内部会挂回调并立刻拉取一次，
    // 之后每次回前台还会在 didChangeAppLifecycleState 里补拉。
    // 只有 Android 注册了这条通道（见 MainActivity），其它平台调用只会在每次
    // 回前台产出一条 MissingPluginException 日志，故按平台门控。
    if (!kIsWeb && Platform.isAndroid) {
      VoiceSearchService.instance.init(
        onQuery: (query) => unawaited(_player.voiceSearchPlay(query)),
      );
    }
    // 在播保护：清理/裁剪播放缓存时跳过当前歌曲本地文件（删了播一半 404）。
    // 闭包惰性求值，_player 已赋值后才会被调用，无 late 空窗。
    _downloads.playingPathProvider = () {
      final cur = _player.currentSong;
      if (cur == null) return null;
      return _downloads.localPathForAnyQuality(cur);
    };
    // 通知卡片自定义按钮（收藏红心/桌面歌词开关）接线：AudioHandler 创建
    // 于 runApp 之前，此处晚绑定闭包（与 attachTransportControls 同构）。
    // 切歌时按钮随播放事件自动刷新；收藏/登录态与歌词开关分别经两个
    // 监听触发重广播，见 [_refreshNotificationButtons]。
    widget.audioHandler.attachNotificationActions(
      NotificationActionBridge(
        // 门控与 UI 红心入口（player_controls 等）对齐：登录 + 有歌 + kugou
        // 源 + 喜欢歌单已就绪。冷启动 restore 窗口内（会话已恢复、歌单尚未
        // 加载）likedPlaylist 为 null，toggleLike 会静默返回——此时按钮先
        // 不出现，restore 完成后 AuthController 的通知会把它刷出来，避免
        // 「点通知红心无任何反馈」的假死观感（本地歌曲 UI 一律不给红心，
        // 通知侧同样不给）。
        canToggleLike: () {
          final song = _player.currentSong;
          return _auth.isLoggedIn &&
              song != null &&
              song.source == SongSource.kugou &&
              _auth.likedPlaylist != null;
        },
        isCurrentSongLiked: () {
          final song = _player.currentSong;
          return song != null && _auth.isLiked(song);
        },
        onToggleLike: () async {
          final song = _player.currentSong;
          debugPrint('[SYNOTIF] 通知红心被点：song=${song?.title} '
              'beforeLiked=${song != null && _auth.isLiked(song)}');
          if (song != null) {
            try {
              await _auth.toggleLike(song);
            } catch (e) {
              // 已回滚（红心弹回）：给可读提示而非只打日志——用户点了却
              // 无任何反馈，体感像「取消红心不生效」回归。
              debugPrint('[SYNOTIF] 通知红心失败（已回滚）: $e');
              Toast.error(likeFailureMessage(e));
            }
          }
          debugPrint('[SYNOTIF] 通知红心处理结束：'
              'afterLiked=${song != null && _auth.isLiked(song)}');
        },
        desktopLyricsEnabled: () => _player.desktopLyricsEnabled,
        onToggleDesktopLyrics: _player.toggleDesktopLyricsFromNotification,
        // 左右槽位各放什么由设置决定（issue #34）；每次构建按钮时现读，
        // 设置页改完经 [_onNotificationSlotsChanged] 立即重发。
        leftAction: () => NotificationButtonSlots.current.value.left,
        rightAction: () => NotificationButtonSlots.current.value.right,
        playbackMode: () => _player.playbackMode.forNotification,
        // 与应用内模式按钮同义：歌单循环 → 随机 → 单曲 → 歌单循环。
        onCyclePlaybackMode: () async => _player.cyclePlaybackMode(),
      ),
    );
    _lastNotifiedDesktopLyricsEnabled = _player.desktopLyricsEnabled;
    _lastNotifiedSongHash = _player.currentSong?.hash;
    _lastNotifiedPlaybackMode = _player.playbackMode;
    _auth.addListener(_refreshNotificationButtons);
    // 身份变化（切号/登出）→ 退出上一个账号的私人 FM 会话。注册顺序在
    // HomePage 的监听之前：首页的预览重取依赖 `isPersonalFmActive` 已为 false。
    _lastAccountUid = _auth.currentUserId;
    _auth.addListener(_handleAuthIdentityChanged);
    _player.addListener(_onPlayerChangedForNotificationButtons);
    NotificationButtonSlots.current.addListener(_onNotificationSlotsChanged);
    // 读回上次的槽位配置：与通知按钮的冷启动恢复同在首播之前完成即可；
    // 尚未投递媒体时 refreshPlaybackControls 自己会跳过，不会凭空贴通知。
    unawaited(NotificationButtonSlots.load());
    debugPrint('[SYNOTIF] 通知按钮桥接已注入：auth.isLoggedIn='
        '${_auth.isLoggedIn} currentSong=${_player.currentSong?.title} '
        'desktopLyricsEnabled=${_player.desktopLyricsEnabled}');
    unawaited(NetworkMonitor.instance.start());
    _theme = widget.themeController;
    // 手动切换外观模式时父级 build 不会重建（MaterialApp 由 AnimatedBuilder
    // 局部重建），需监听控制器同步主窗原生擦除底色。
    _theme.addListener(_syncWindowEraseBackground);
    // 系统栏模式统一在这里下发给平台（issue #48）：
    // - 之前播放页私自把窗口切成 edge-to-edge 且永不回退，返回车机主界面后
    //   左侧面板被车机系统按键条压住；现在由本控制器按「车机模式 + 隐藏
    //   系统栏」一条规则计算，播放页不再碰 SystemChrome。
    // - _theme 在 main() 里已 load 完成，此处的车机模式/开关都是真实值，
    //   首帧前就下发，不会先按默认值闪一下。
    _systemUiMode = SystemUiModeController(theme: _theme)..start();
    // 首帧后补发一次：车机开机自启场景下引擎可能先于 Activity 就绪，
    // initState 这次调用若打到还没注册的通道，生命周期也不会再给 resumed
    // 回调，只能靠这里兜底（否则「隐藏系统栏」会静默不生效）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _systemUiMode.reapply();
    });
    _auth.restore();
    // AI/外部 DeepLink（shiyin://）：仅 Android 原生侧有 MethodChannel 实现，
    // 桌面平台不注册。start() 内部异步读取冷启动链接、对缺原生实现/非法
    // 链接静默，不阻塞启动；指令落地见 [_handleDeepLinkCommand]。
    if (!kIsWeb && Platform.isAndroid) {
      final deepLink = DeepLinkService(onCommand: _handleDeepLinkCommand);
      _deepLink = deepLink;
      unawaited(deepLink.start());
      // 桌面小部件（4x1/4x2/4x4）：状态推送 + 收藏按钮经原生 MediaSession
      // 回调（shiyin.toggle_like），仅 Android 有原生实现。
      final widgetSync = WidgetSyncService(player: _player, auth: _auth);
      _widgetSync = widgetSync;
      widgetSync.start();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _downloads.initialize();
      // 封面磁盘缓存的裁剪放到首帧之后：全量扫目录要读大量 stat，放在启动前
      // 会拖慢冷启动（车机 eMMC 尤其明显），首帧后再跑用户无感。
      unawaited(ImageDiskCache.instance.prune());
      // 歌词缓存同理：全量扫目录 + 按容量淘汰推迟到首帧之后。
      unawaited(LyricCacheService.instance.prune());
    });
    // Windows 桌面：托盘常驻（左键恒恢复并置前，右键菜单、退出）。
    if (isDesktopFormFactor) {
      // 退出统一走 DesktopWindow.quitGracefully（落盘几何 → 刷写状态 →
      // 终止进程）：引擎 teardown 在 IME/UIA 环境下必崩，托盘图标与桌面
      // 歌词子窗由 Shell/内核随进程死亡一并清理，不在 Dart 侧逐个拆除
      // （详见 DesktopWindow.quitGracefully 注释）。播放队列/当前曲目是
      // 500ms 防抖落盘，硬终止前必须立即刷写，否则快速切歌后退出会回退
      // 到上一首。
      DesktopWindow.registerPreQuitFlusher(_player.flushPlaybackState);
      // 落盘日志同队列刷写：quitGracefully 末尾硬终止进程，500ms 防抖
      // 缓冲来不及落地——诊断日志（曲末 watchdog 等）恰恰要在退出前留住。
      DesktopWindow.registerPreQuitFlusher(AppLogService.instance.flush);
      // 全局热键（issue #31 后半）：hotkey_manager 注册系统级组合键，
      // 窗口失焦/最小化也能控制播放（QQ 音乐式）。总开关/键位/注册失败
      // 标注见设置 → 键盘快捷键。先等配置读盘再启动：否则会以默认键位
      // 短暂注册（用户已关闭/改过的键被抢先占一下）。进程退出时系统随
      // 进程回收热键注册，与托盘/桌面歌词同策略，不在 Dart 侧逐个拆除。
      GlobalHotkeyService.instance = GlobalHotkeyService(
        controller: GlobalShortcutController.instance,
        registrar: const HotkeyManagerRegistrar(),
        onAction: _handleGlobalShortcutAction,
      );
      unawaited(() async {
        await GlobalShortcutController.instance.load();
        await GlobalHotkeyService.instance?.start();
      }());
      unawaited(DesktopTray.init(player: _player));
      // 桌面系统集成：下载完成通知 + 主窗标题随播放。
      // local_notifier 初始化失败时降级为无通知，不影响其余功能。
      unawaited(_initDesktopNotifications());
      _windowTitleBinder = DesktopWindowTitleBinder(
        titleOf: () => _player.currentSong?.title,
        artistOf: () => _player.currentSong?.artist,
      )..attach(_player);
    }
  }

  /// DeepLink（shiyin://）指令落地：纯解析在 [DeepLinkService.parse]，这里
  /// 只调搜索/播控 API；解析失败与执行异常均由 DeepLinkService 兜底静默。
  ///
  /// fork 没有 player.play()/pause()：用 isPlaying + togglePlay 表达幂等的
  /// 播放/暂停（与 UI 播控按钮同一条路径，idle/completed 由 togglePlay 内部
  /// 走完整播放流程）。
  Future<void> _handleDeepLinkCommand(DeepLinkCommand command) async {
    // 冷启动竞态：磁盘 playback.paused_by_disconnect 由 _restoreSettings
    // 读回后才进入 _guard.lastPause。深链/系统媒体指令可能早于恢复到达，
    // 若直接执行就会放行外放并清标记；先等两路启动恢复（与首页开机自启
    // 同一 3s 超时口径）。异常兜底，不让等待失败吞掉深链指令本身。
    try {
      await _player.startupRestored.timeout(
        const Duration(seconds: 3),
        onTimeout: () {},
      );
    } catch (error) {
      debugPrint('[DeepLink] 等待启动恢复异常，继续执行指令: $error');
    }
    switch (command) {
      case DeepLinkPlayCommand(:final query):
        final songs = await _api.searchSongs(query, pageSize: 10);
        if (songs.isEmpty) {
          debugPrint('[DeepLink] 搜索无结果，忽略：$query');
          return;
        }
        // 播放第一首并把整页结果作为队列；深链属于外部唤起，
        // 断连挂起态下不得绕过闸门从扬声器外放。
        return _player.playSongWithOrigin(
          PlayOrigin.externalLink,
          songs.first,
          queue: songs,
        );
      case DeepLinkControlCommand(:final action):
        switch (action) {
          case DeepLinkControlAction.next:
            return _player.nextWithOrigin(PlayOrigin.externalLink);
          case DeepLinkControlAction.previous:
            return _player.previousWithOrigin(PlayOrigin.externalLink);
          case DeepLinkControlAction.toggle:
            return _player.togglePlayWithOrigin(PlayOrigin.externalLink);
          case DeepLinkControlAction.play:
            if (_player.isPlaying) return;
            return _player.togglePlayWithOrigin(PlayOrigin.externalLink);
          case DeepLinkControlAction.pause:
            if (!_player.isPlaying) return;
            return _player.togglePlayWithOrigin(PlayOrigin.externalLink);
        }
      case DeepLinkOpenPlayerCommand():
        // 小部件整块/封面/标题点击：请求 AppShell 打开播放页（冷启动竞态由
        // AppEvents 挂起，AppShell 挂载后消费）。
        AppEvents.requestOpenPlayer();
        return;
      case DeepLinkFavoriteCommand():
        // 小部件收藏（兼容外部 shiyin://favorite）：冷启动时队列与会话恢复
        // 是异步的，等两者就绪（最多 5 秒），避免 currentSong 为 null 静默
        // 失败或 auth 未恢复而误报「未登录」。
        var song = _player.currentSong;
        var loggedIn = _auth.isLoggedIn;
        for (var i = 0; i < 25 && (song == null || !loggedIn); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          song = _player.currentSong;
          loggedIn = _auth.isLoggedIn;
        }
        if (song == null) {
          Toast.info('没有正在播放的歌曲');
          return;
        }
        if (!loggedIn) {
          Toast.info('请先在 App 内登录后再收藏');
          return;
        }
        try {
          await _auth.toggleLike(song);
        } catch (e) {
          Toast.error(likeFailureMessage(e));
        }
        return;
    }
  }

  /// 桌面下载完成通知：初始化 local_notifier（通知点击把主窗带到前台）
  /// 并注入下载控制器；移动端/车机不进入本路径。
  Future<void> _initDesktopNotifications() async {
    try {
      // Windows：WinToast 会复用 AUMID（= appName）对应的开始菜单快捷方式，
      // 但只校验 AUMID、不校验目标路径。旧快捷方式若还指向已不存在的 exe，
      // 任务栏会取到它的空白图标；先清掉失效快捷方式再由 WinToast 重建。
      await repairStaleNotifierShortcut(appName: AppConfig.appName);
      await localNotifier.setup(appName: AppConfig.appName);
      _downloads.desktopNotifier = const LocalNotifierDownloadNotifier();
    } catch (error) {
      debugPrint('ShiyinApp: local_notifier 初始化失败，下载通知降级: $error');
    }
  }

  /// 全局热键动作分发（语义与 AppShortcutScope 的应用内键位一致）。
  void _handleGlobalShortcutAction(GlobalShortcutAction action) {
    switch (action) {
      case GlobalShortcutAction.playPause:
        unawaited(_player.togglePlay());
      case GlobalShortcutAction.previousTrack:
        unawaited(_player.previous());
      case GlobalShortcutAction.nextTrack:
        unawaited(_player.next());
      case GlobalShortcutAction.volumeUp:
        _player.setVolume((_player.volume + 0.05).clamp(0.0, 1.0));
      case GlobalShortcutAction.volumeDown:
        _player.setVolume((_player.volume - 0.05).clamp(0.0, 1.0));
    }
  }

  @override
  void dispose() {
    // 摘除全局热键：注销系统注册并断开监听（热重启防重复注册）。
    unawaited(GlobalHotkeyService.instance?.stop());
    // 先摘除托盘，避免销毁中的控制器再被托盘菜单回调触发。
    unawaited(DesktopTray.dispose());
    // 解除标题监听，避免悬空回调触发 windowManager.setTitle。
    _windowTitleBinder?.detach();
    // 摘除通知卡片自定义按钮的桥接与监听，避免悬空调用已销毁控制器。
    widget.audioHandler.detachNotificationActions();
    // 摘除语音点歌的原生回调：销毁后到达的 query 直接丢弃。
    VoiceSearchService.instance.dispose();
    // 摘除 DeepLink 原生回调：销毁后到达的链接直接丢弃。
    _deepLink?.dispose();
    // 停止小部件状态同步，避免销毁中的控制器继续经通道推送。
    _widgetSync?.dispose();
    _auth.removeListener(_refreshNotificationButtons);
    _auth.removeListener(_handleAuthIdentityChanged);
    _player.removeListener(_onPlayerChangedForNotificationButtons);
    NotificationButtonSlots.current.removeListener(
      _onNotificationSlotsChanged,
    );
    _systemUiMode.dispose();
    _theme.removeListener(_syncWindowEraseBackground);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(NetworkMonitor.instance.stop());
    // 注意：NetworkMonitor 是进程单例，其广播流不得在这里 dispose，
    // 否则流永久关闭（事件失聪、二次 dispose 抛错、widget 测试 flake）。
    // stop() 已取消订阅，足以释放资源。
    _auth.dispose();
    _player.dispose();
    _downloads.dispose();
    _localMusic.dispose();
    _downloadService.dispose();
    _client.close();
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    // 跟随系统（ThemeMode.system）时系统深浅色切换会改变实际主题；手动锁定
    // 浅/深色时不再影响实际主题，但仍需同步一次主窗擦除底色（内部同值去重），
    // 避免窗口最大化/缩放过渡边缘闪出旧主题色（MaterialApp 内部自行响应亮度
    // 重建，这里无需 setState）。
    _syncWindowEraseBackground();
  }

  /// 主窗原生擦除底色与当前实际生效的主题页面底色保持一致。
  ///
  /// 跟随系统时按系统亮度解析，手动锁定浅/深色时忽略系统亮度。
  /// 取值与 AppTheme 的 scaffoldBackgroundColor（非透明背景分支）一致：
  /// 深色 0xFF06070A / 浅色纯白。
  void _syncWindowEraseBackground() {
    final dark = switch (_theme.themeMode) {
      ThemeMode.dark => true,
      ThemeMode.light => false,
      ThemeMode.system =>
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark,
    };
    unawaited(
      DesktopWindow.syncEraseBackground(
        dark ? const Color(0xFF06070A) : Colors.white,
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    switch (state) {
      case AppLifecycleState.resumed:
        // 无条件同步前后台状态：setAppForeground 内部会对未变化提前返回，
        // 且副作用仅在桌面歌词开启时生效；若这里加开关门槛，后台关闭歌词后
        // _isAppForeground 会滞留为 false，重新开启歌词时弹窗遮挡前台应用。
        _player.setAppForeground(true);
        // DeepLink 补拉：Android 上 Activity 被回收重建而 Dart 引擎仍存活
        // （后台播放场景）时，新的 MainActivity 会把 VIEW intent 暂存到原生
        // 侧，但 Dart 初始化已完成、不会再自动拉取；回前台时补一次（原生
        // 取走后置空，重复调用幂等，不会重复执行同一条链接）。
        final deepLink = _deepLink;
        if (deepLink != null) {
          unawaited(deepLink.requestInitialLink());
        }
        // 语音点歌补拉：Activity 被回收重建（后台播放时 Dart 引擎仍存活）后
        // 新的 MainActivity 收到的点歌 intent 只能暂存在原生侧，回前台补取
        // 一次；原生取走后置空，重复调用幂等。非 Android 无此通道。
        if (!kIsWeb && Platform.isAndroid) {
          unawaited(VoiceSearchService.instance.takePending());
        }
        // 车机检测补判：从后台回前台时 Activity 一定已经 attach、自定义通道
        // 就绪，是最可靠的补判时机；已在补判中/已完成时为空操作。
        unawaited(_theme.recheckAutomotiveIfPending());
      // inactive/hidden 是瞬时失焦（下拉通知栏、权限弹窗、分屏失焦等，
      // 应用仍可见），不能当"回桌面"处理——否则悬浮窗会弹到应用之上。
      // 真正退后台（Home/切其他应用/锁屏）必经 paused，在这里统一触发。
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
        break;
      case AppLifecycleState.paused:
        _player.setAppForeground(false);
        // 退后台立即刷写播放状态：移动端被杀进程时不会走 dispose，500ms
        // 防抖窗口内的切歌/队列变化会丢失（桌面端另有退出前钩子）。
        unawaited(_player.flushPlaybackState());
        // 图片缓存内存保护（后台驻留时不长期占用大量解码位图）：
        // - 缓存量较小时保留，切后台再回前台不重新下载，避免反复加载；
        // - 缓存量较大（>24MB）才整体释放，兼顾车机有限内存与加载体感。
        // 不再调用 clearLiveImages()：它会把当前正在显示的图流也强制释放，
        // 回到前台时整屏重新解码/下载，是"切页后图片反复重下"的根源之一。
        if (PaintingBinding.instance.imageCache.currentSizeBytes > 24 << 20) {
          PaintingBinding.instance.imageCache.clear();
        }
      case AppLifecycleState.detached:
        if (_player.desktopLyricsEnabled) _player.setAppForeground(false);
        // 进程结束前尽力把诊断日志落盘（best-effort，时序不保证）。
        unawaited(AppLogService.instance.flush());
    }
  }

  @override
  Widget build(BuildContext context) {
    _theme.applyOrientations(AdaptiveLayout.isTablet(context));
    // 启动时（及主题相关重建时）同步主窗原生擦除底色；内部同值去重。
    _syncWindowEraseBackground();
    return AnimatedBuilder(
      animation: _theme,
      builder: (context, _) {
        final themeWatch = Stopwatch()..start();
        final lightTheme = AppTheme.light(
          seedColor: _theme.seedColor,
          transparentBackground: _theme.backgroundEnabled,
        );
        final darkTheme = AppTheme.dark(
          seedColor: _theme.seedColor,
          transparentBackground: _theme.backgroundEnabled,
        );
        if (!_loggedThemeBuild) {
          _loggedThemeBuild = true;
          debugPrint(
            '[startup] ThemeData 构建 +${themeWatch.elapsedMilliseconds}ms',
          );
        }
        return MaterialApp(
          scrollBehavior: const AppScrollBehavior(),
          title: AppConfig.appName,
          debugShowCheckedModeBanner: false,
          navigatorKey: Toast.navigatorKey,
          themeMode: _theme.themeMode,
          theme: lightTheme,
          darkTheme: darkTheme,
          builder: (context, child) {
            // 全局字体大小（保留系统无障碍缩放）。
            final baseScale = MediaQuery.textScalerOf(context).scale(1.0);
            final textScaler = TextScaler.linear(baseScale * _theme.fontScale);
            // 车机显示微调：仅在车机模式且参数非默认值时启用，
            // 普通用户/桌面完全走原路径（零额外层级、零行为变化）。
            // 注意：缩放不叠加进 textScaler，文字随布局一起被变换放大。
            Widget result = MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: textScaler),
              child: _AppBackground(
                themeController: _theme,
                child: CarDisplayViewport.maybe(
                  enabled: _theme.carModeEnabled,
                  scale: _theme.carDisplayScale,
                  marginTop: _theme.carMarginTop,
                  marginBottom: _theme.carMarginBottom,
                  child: _SystemUiOverlay(
                    // 播放控制快捷键作用域必须挂在 **Navigator 之上**：
                    // `Shortcuts` 只对「自己这棵焦点树」里的按键生效，而全屏
                    // 播放页、对话框、底部弹层都是根导航的新路由（与 home
                    // 路由是兄弟节点）。此前它挂在 AppShell 内部，于是进了
                    // 全屏播放页后空格/←→/↑↓ 全部失灵（Esc 由播放页自己的
                    // CallbackShortcuts 兜着，才没被发现）。
                    // 回归用例：test/ui/player/player_route_integration_test.dart
                    // →「全屏播放页快捷键（作用域在 Navigator 之上）」。
                    child: AppShortcutScope(
                      player: _player,
                      child: child ?? const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            );
            // Windows 桌面 AXTree 竞态导致原生崩溃 / 无障碍树永久冻结
            // （accessibility_bridge.cc），整 app 排除语义树彻底规避。
            // Android/iOS 不受影响。
            //
            // 上游跟踪（2026-09 复核：均未修复，故 workaround 必须保留）：
            // - flutter/flutter#190357：pushed route 内的 Slider 会序列化孤儿
            //   语义节点，ui::AXTree 更新被拒后无障碍树**永久冻结**（读屏失效）。
            //   stable 3.44.8（本项目版本）与 master 3.47.0-pre 均可复现，
            //   尚无关联 PR。注意本项目设置页正是 "Navigator.push + Slider"
            //   组合——移除本 workaround 会直接命中该 bug。
            // - flutter/flutter#192180：无障碍 hit-test 空指针崩溃
            //   （FlutterPlatformNodeDelegateWindows::HitTestSync，0xC0000005）。
            // 代价：桌面端读屏用户无法访问播放页/歌曲列表（已知 tradeoff）；
            // 上游修复后应移除并回归无障碍测试。
            if (Platform.isWindows) {
              result = ExcludeSemantics(child: result);
            }
            return result;
          },
          home: AnimatedBuilder(
            animation: _auth,
            builder: (context, _) {
              if (!_auth.isRestoring && !_auth.isLoggedIn) {
                return LoginPage(auth: _auth, api: _api);
              }

              return AppShell(
                api: _api,
                auth: _auth,
                player: _player,
                cache: _cacheService,
                downloads: _downloads,
                theme: _theme,
                localMusic: _localMusic,
                startupPage: _theme.startupPage,
              );
            },
          ),
        );
      },
    );
  }
}

/// 全局背景图层。
///
/// 当用户启用了自定义背景图时，在所有页面内容下方显示背景图，
/// 并叠加半透明遮罩（由 [ThemeController.backgroundOpacity] 控制）。
class _AppBackground extends StatefulWidget {
  const _AppBackground({required this.themeController, required this.child});

  final ThemeController themeController;
  final Widget child;

  @override
  State<_AppBackground> createState() => _AppBackgroundState();
}

class _AppBackgroundState extends State<_AppBackground> {
  ImageProvider? _imageProvider;
  String? _cachedPath;

  @override
  void initState() {
    super.initState();
    widget.themeController.addListener(_onThemeChanged);
    _updateProvider();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _precacheBackground();
    });
  }

  @override
  void didUpdateWidget(covariant _AppBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.themeController != widget.themeController) {
      oldWidget.themeController.removeListener(_onThemeChanged);
      widget.themeController.addListener(_onThemeChanged);
      _updateProvider();
      _precacheBackground();
    }
  }

  @override
  void dispose() {
    widget.themeController.removeListener(_onThemeChanged);
    super.dispose();
  }

  void _onThemeChanged() {
    _updateProvider();
    _precacheBackground();
    setState(() {});
  }

  void _updateProvider() {
    final path = widget.themeController.backgroundImagePath;
    if (path == null) {
      _cachedPath = null;
      _imageProvider = null;
      return;
    }
    if (path == _cachedPath) return;
    _cachedPath = path;
    // 与设置页「全屏预览」共用同一个默认档 provider（设置页小卡片另按
    // backgroundPreviewDecodeCap 解码）：解码阶段等比例降采样
    // （ResizeImagePolicy.fit），渲染时由 BackgroundCropView 按构图参数
    // 等比裁剪铺满（源矩形与视口宽高比恒等，不会拉伸）。
    // 每次换图 ThemeController 都会落成新文件名，这里的路径比较才会生效。
    _imageProvider = buildBackgroundImageProvider(path);
  }

  void _precacheBackground() {
    final provider = _imageProvider;
    if (provider == null) return;
    // 文件被外部删除等情况不影响正常渲染（BackgroundCropView 的错误占位兜底），
    // 这里吞掉异常，避免 debug 期反复刷屏。
    precacheImage(provider, context, onError: (_, _) {});
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.themeController.backgroundEnabled;
    final path = widget.themeController.backgroundImagePath;

    if (!enabled || path == null || _imageProvider == null) {
      return widget.child;
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final overlayColor = isDark ? const Color(0xFF06070A) : Colors.white;
    final opacity = widget.themeController.backgroundOpacity;

    return Stack(
      children: [
        // 背景图层：按裁剪参数等比绘制（focus + 相对缩放），永不拉伸
        Positioned.fill(
          child: BackgroundCropView(
            image: _imageProvider!,
            crop: widget.themeController.backgroundCrop,
          ),
        ),
        // 半透明遮罩（opacity 越大遮罩越透明，背景图越明显）
        Positioned.fill(
          child: ColoredBox(
            color: overlayColor.withValues(alpha: 1.0 - opacity),
          ),
        ),
        // 页面内容
        widget.child,
      ],
    );
  }
}

class _SystemUiOverlay extends StatelessWidget {
  const _SystemUiOverlay({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colorScheme = Theme.of(context).colorScheme;
    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      // iOS：statusBarBrightness 描述「背景」明暗（与 Android 的前景语义相反），
      // 深色主题背景深 → Brightness.dark，系统自动用白色前景文字；
      // 浅色主题背景浅 → Brightness.light，系统自动用深色前景文字。
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: colorScheme.surface,
      systemNavigationBarIconBrightness: isDark
          ? Brightness.light
          : Brightness.dark,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarContrastEnforced: false,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: child,
    );
  }
}
