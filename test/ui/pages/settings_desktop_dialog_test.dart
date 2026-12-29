import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/library_layout.dart';
import 'package:shiyin_music/models/music_models.dart' hide formatDuration;
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/status_bar_lyrics_service.dart';
import 'package:shiyin_music/services/vip_background_task.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/settings_page.dart';
import 'package:shiyin_music/ui/widgets/toast.dart';

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  group('桌面形态 (isDesktopFormFactor = true)', () {
    setUp(() {
      debugDesktopFormFactorOverride = true;
    });

    testWidgets('默认音质弹窗使用居中 Dialog，非移动端 BottomSheet', (tester) async {
      final player = _FakePlayer();
      await _pump(tester, player: player);
      await _openPlaybackSettings(tester);

      await tester.tap(find.text('默认音质'));
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('默认音质'), findsWidgets);
      expect(find.text('无损音质'), findsOneWidget);

      // 点击无损音质
      await tester.tap(find.text('无损音质'));
      await tester.pumpAndSettle();

      expect(player.setAudioQualityCalls, [AudioQuality.lossless]);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('字体大小弹窗使用居中 Dialog，非移动端 BottomSheet', (tester) async {
      final theme = _FakeTheme();
      await _pump(tester, theme: theme);
      await _openAppearanceSettings(tester);

      await tester.tap(find.text('字体大小'));
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('特大'), findsOneWidget);
      expect(find.text('超大'), findsOneWidget, reason: '字号共四档');

      // 点击特大
      await tester.tap(find.text('特大'));
      await tester.pumpAndSettle();

      expect(theme.fontScaleCalls, [1.2]);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('车机模式下四档依旧齐全（不做补档、不隐藏标准）', (tester) async {
      // 低分车机上有用户觉得「大」偏大，默认必须能回到 1.12：车机模式只做
      // ×1.12 的远距离补偿，档位一概交给用户自己选。
      final theme = _FakeTheme()..carMode = true;
      await _pump(tester, theme: theme);
      await _openAppearanceSettings(tester);

      expect(find.text('标准'), findsOneWidget);

      await tester.tap(find.text('字体大小'));
      await tester.pumpAndSettle();
      // 弹窗内四档齐全（页面背景里还有一处「标准」摘要，所以按 Dialog 限定）
      final inDialog = find.byType(Dialog);
      for (final label in const ['标准', '大', '特大', '超大']) {
        expect(
          find.descendant(of: inDialog, matching: find.text(label)),
          findsOneWidget,
          reason: '车机模式下也应列出「$label」',
        );
      }
    });

    testWidgets('缓存管理弹窗使用居中 Dialog，包含关闭按钮与管理项', (tester) async {
      await _pump(tester);

      await tester.tap(find.text('缓存管理'));
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('数据缓存'), findsOneWidget);
      expect(find.text('播放缓存'), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);

      // 点击右上角关闭按钮
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsNothing);
    });
  });

  group('移动端形态 (isDesktopFormFactor = false)', () {
    setUp(() {
      debugDesktopFormFactorOverride = false;
    });

    testWidgets('默认音质弹窗保持 BottomSheet', (tester) async {
      final player = _FakePlayer();
      await _pump(tester, player: player);
      await _openPlaybackSettings(tester);

      await tester.tap(find.text('默认音质'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('字体大小弹窗保持 BottomSheet', (tester) async {
      final theme = _FakeTheme();
      await _pump(tester, theme: theme);
      await _openAppearanceSettings(tester);

      await tester.tap(find.text('字体大小'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('缓存管理弹窗保持 BottomSheet', (tester) async {
      await _pump(tester);

      await tester.tap(find.text('缓存管理'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
    });
  });
}

/// 打开「播放设置」二级页（默认音质行已下沉）。
Future<void> _openPlaybackSettings(WidgetTester tester) async {
  await tester.tap(find.text('播放设置'));
  await tester.pumpAndSettle();
}

/// 打开「外观与个性化」二级页（字体大小行已下沉）。
Future<void> _openAppearanceSettings(WidgetTester tester) async {
  await tester.tap(find.text('主题与显示'));
  await tester.pumpAndSettle();
}

Future<void> _pump(
  WidgetTester tester, {
  _FakePlayer? player,
  _FakeTheme? theme,
}) async {
  tester.view.physicalSize = const Size(1080, 20000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final vipClaim = _FakeVipClaim();
  final p = player ?? _FakePlayer();
  final t = theme ?? _FakeTheme();
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: Toast.navigatorKey,
      theme: ThemeData(pageTransitionsTheme: _noPageTransitions),
      home: Scaffold(
        body: SettingsPage(
          api: _FakeApi(),
          auth: _FakeAuth(vipClaim),
          player: p,
          theme: t,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

/// 超高视口（20000px）下页面转场会对整页做 SnapshotWidget，测试里禁用转场动画。
const _noPageTransitions = PageTransitionsTheme(
  builders: {
    TargetPlatform.android: _NoTransitionsBuilder(),
    TargetPlatform.iOS: _NoTransitionsBuilder(),
    TargetPlatform.windows: _NoTransitionsBuilder(),
    TargetPlatform.linux: _NoTransitionsBuilder(),
    TargetPlatform.macOS: _NoTransitionsBuilder(),
  },
);

class _NoTransitionsBuilder extends PageTransitionsBuilder {
  const _NoTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return child;
  }
}

class _FakeVipClaim extends ChangeNotifier implements VipBackgroundTask {
  @override
  String statusText() => '未开启';
  @override
  bool get autoEnabled => false;
  @override
  bool get isClaiming => false;
  @override
  String get lastMessage => '';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuth extends ChangeNotifier implements AuthController {
  _FakeAuth(this.vipClaim);
  @override
  final VipBackgroundTask vipClaim;
  @override
  bool get isLoading => false;
  // 账号分节的「切换账号」副标题会读本机账号数（多账号迁移新增）。
  @override
  List<SavedAccount> get savedAccounts => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer extends ChangeNotifier implements PlayerController {
  /// 歌词样式设置（issue #42）：本文件用例不验证样式，用默认值即可。
  @override
  LyricAppearance lyricAppearance = LyricAppearance.defaults;

  @override
  Duration globalLyricOffset = Duration.zero;
  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  // 歌词页切歌键开关（issue #3）：默认关 = QQ 原版底栏。
  @override
  bool lyricPageSkipButtonsEnabled = false;

  /// 歌词动效样式（issue #26）：播放设置分节只读，测试默认标准样式。
  @override
  LyricMotionStyle get lyricMotionStyle => LyricMotionStyle.standard;

  // 搜索点歌替换播放队列开关（issue #6-3）：默认关 = 插入当前队列。
  @override
  bool searchPlayReplaceQueue = false;

  @override
  Future<void> setSearchPlayReplaceQueue(bool enabled) async {
    searchPlayReplaceQueue = enabled;
    notifyListeners();
  }

  // 语音点歌策略：播放设置分节在 Android 形态下会读它显示副标题。
  @override
  String voiceSearchMode = 'all';

  @override
  Future<void> setVoiceSearchMode(String mode) async {
    voiceSearchMode = mode == 'first' ? 'first' : 'all';
    notifyListeners();
  }

  // 「显示已下架/无版权歌曲」：设置页只读该值，测试保持默认关闭。
  @override
  bool get showUnavailableSongs => false;

  /// 设置页「播放页保持屏幕常亮」开关会读写这两个成员。
  @override
  bool keepScreenOnEnabled = true;

  @override
  Future<void> setKeepScreenOnEnabled(bool enabled) async {
    keepScreenOnEnabled = enabled;
    notifyListeners();
  }

  final List<AudioQuality> setAudioQualityCalls = [];

  @override
  AudioQuality get audioQuality => AudioQuality.standard;

  @override
  Future<void> setAudioQuality(
    AudioQuality quality, {
    bool reloadCurrent = false,
  }) async {
    setAudioQualityCalls.add(quality);
    notifyListeners();
  }

  @override
  bool get smartQualityEnabled => true;
  @override
  bool get adaptiveQualityEnabled => true;

  @override
  bool get allowLosslessOnBluetooth => false;

  @override
  Future<void> setAdaptiveQualityEnabled(bool enabled) async {}

  @override
  Future<void> setAllowLosslessOnBluetooth(bool enabled) async {}
  @override
  bool get autoPlayOnStartupEnabled => false;
  @override
  bool get autoPlayOnDeviceConnected => false;
  @override
  bool get loudnessEnabled => false;
  @override
  bool get isAudioEffectsSupported => false;
  @override
  bool get audioInterruptionEnabled => false;
  @override
  bool get autoResumeAfterInterruption => false;
  @override
  bool get autoPauseOnDeviceDisconnect => true;
  @override
  bool get addListeningTimeEnabled => false;
  @override
  bool get allowCellularPrecache => false;
  @override
  bool get isDesktopLyricsSupported => true;
  @override
  bool get desktopLyricsEnabled => false;
  @override
  StatusBarLyricsSettings statusBarLyricsSettings =
      const StatusBarLyricsSettings();
  @override
  bool get isBluetoothLyricsSupported => false;
  @override
  bool get isLoudnessAnalysisSupported => false;
  @override
  int get loudnessCacheCount => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTheme extends ChangeNotifier implements ThemeController {
  final List<double> fontScaleCalls = [];
  double _fontScale = 1.0;

  // 个性化分节标题「外观模式」副标题读取该 getter（HEAD 测试 fake 漏补导致
  // 既有失败，这里一并补全，避免每次构建 SettingsPage 都 NoSuchMethod）。
  @override
  ThemeMode get themeMode => ThemeMode.system;
  @override
  String get themeModeLabel => '跟随系统';

  @override
  double get fontScale => _fontScale;

  @override
  HomeIdentifyIconStyle homeIdentifyIconStyle = HomeIdentifyIconStyle.waveform;

  @override
  StartupPage startupPage = StartupPage.recommended;

  // 「我的」页布局设置项读取该 getter（默认概念版分组）。
  @override
  LibraryLayout get libraryLayout => LibraryLayout.concept;

  @override
  Future<void> setLibraryLayout(LibraryLayout layout) async {}

  @override
  Future<void> setFontScale(double scale) async {
    fontScaleCalls.add(scale);
    _fontScale = scale;
    notifyListeners();
  }

  @override
  Color get seedColor => const Color(0xFF5B6CF9);
  @override
  bool get backgroundEnabled => false;
  @override
  String? get backgroundImagePath => null;
  @override
  double get backgroundOpacity => 0.15;
  @override
  bool get hasCustomSeedColor => false;
  @override
  bool get landscapeEnabled => false;
  bool carMode = false;
  @override
  bool get carModeEnabled => carMode;
  @override
  bool get isAutomotiveDevice => false;

  @override
  Future<void> setSeedColor(Color color) async {}
  @override
  Future<void> setBackgroundEnabled(bool enabled) async {}
  @override
  Future<void> setBackgroundOpacity(double opacity) async {}
  @override
  Future<bool> pickAndSetBackgroundImage() async => false;
  @override
  Future<bool> clearBackgroundImage() async => true;
  @override
  Future<void> setLandscapeEnabled(bool enabled, bool isTablet) async {}
  @override
  Future<bool> setCarModeEnabled(bool enabled) async => true;

  // 车机显示微调（桌面形态下分节不会构建，仅补全接口契约）。
  @override
  double get carDisplayScale => 1.0;
  @override
  double get carMarginTop => 0;
  @override
  double get carMarginBottom => 0;
  @override
  bool get hasCustomCarDisplay => false;
  @override
  bool get carHideSystemBar => false;
  @override
  Future<void> setCarDisplayScale(double scale) async {}
  @override
  Future<void> setCarMarginTop(double margin) async {}
  @override
  Future<void> setCarMarginBottom(double margin) async {}
  @override
  Future<bool> setCarHideSystemBar(bool enabled) async => true;
  @override
  Future<void> resetCarDisplay() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeApi implements MusicApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
