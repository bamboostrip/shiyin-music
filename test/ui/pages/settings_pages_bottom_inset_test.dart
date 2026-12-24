// 三个设置二级页的底部让位（issue #48）：窗口铺到系统导航栏下面时（Android 10+
// 启动即 edge-to-edge / iOS / Android 15+），列表末尾的固定留白要叠加系统
// inset——这几页固定留白 32dp，三键导航栏（48dp）下滚到底最后一条会被压住
// 16dp。
//
// 用 ChangeNotifier 实现的 Fake PlayerController 隔离播放器依赖：页面用
// AnimatedBuilder 监听它，需要真正的 Listenable；只读 getter 默认值即可
// （清单同 unavailable_songs_display_setting_test），不创建音频引擎。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/playback_stats_service.dart';
import 'package:shiyin_music/services/status_bar_lyrics_service.dart';
import 'package:shiyin_music/ui/pages/audio_interruption_settings_page.dart';
import 'package:shiyin_music/ui/pages/lyrics_settings_page.dart';
import 'package:shiyin_music/ui/pages/playback_settings_page.dart';
import 'package:shiyin_music/ui/pages/playback_stats_page.dart';

class _FakeAuthController extends Fake implements AuthController {}

class _FakeMusicApi extends Fake implements MusicApi {}

class _FakePlayerController extends ChangeNotifier
    implements PlayerController {
  // 后台打断机制页读取的三个开关。
  @override
  bool get audioInterruptionEnabled => true;

  @override
  bool get autoResumeAfterInterruption => false;

  @override
  bool get autoPauseOnDeviceDisconnect => false;

  // 播放统计页：有数据才会渲染列表本体（空统计显示的是占位视图）。
  @override
  Future<PlaybackStats> getPlaybackStats() async =>
      const PlaybackStats(totalPlays: 3, totalListenTime: Duration(minutes: 5));

  // ---- 播放设置分节 build 读取的其余只读状态（默认值即可）----
  @override
  LyricAppearance lyricAppearance = LyricAppearance.defaults;

  @override
  Duration globalLyricOffset = Duration.zero;

  @override
  bool get showUnavailableSongs => false;

  @override
  bool get isBluetoothLyricsSupported => true;

  @override
  bool get isDesktopLyricsSupported => true;

  @override
  bool get isAudioEffectsSupported => true;

  @override
  String get audioEffectsLabel => '无';

  @override
  bool get loudnessEnabled => false;

  @override
  bool get smartQualityEnabled => false;

  @override
  bool get adaptiveQualityEnabled => true;

  @override
  bool get allowLosslessOnBluetooth => false;

  @override
  Future<void> setAdaptiveQualityEnabled(bool enabled) async {}

  @override
  Future<void> setAllowLosslessOnBluetooth(bool enabled) async {}
  @override
  bool get searchPlayReplaceQueue => false;

  // 语音点歌策略：Android 手机形态下分节会读它渲染副标题。
  @override
  String get voiceSearchMode => 'all';

  @override
  bool get bluetoothLyricsEnabled => false;

  @override
  bool get bluetoothLyricsTitleSyncEnabled => false;

  @override
  bool get allowCellularPrecache => false;

  @override
  bool get autoPlayOnStartupEnabled => false;

  @override
  bool get autoPlayOnDeviceConnected => false;

  @override
  bool get desktopLyricsEnabled => false;

  @override
  StatusBarLyricsSettings statusBarLyricsSettings =
      const StatusBarLyricsSettings();

  @override
  bool get lyricPageSkipButtonsEnabled => false;

  @override
  LyricMotionStyle get lyricMotionStyle => LyricMotionStyle.standard;

  @override
  AudioQuality get audioQuality => AudioQuality.standard;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 在给定的底部系统 inset 下挂载页面，返回页面主滚动体解析后的 padding。
Future<EdgeInsets> _pumpAndReadScrollPadding(
  WidgetTester tester, {
  required Widget page,
  required Type pageType,
  required double bottomInset,
}) async {
  tester.view.physicalSize = const Size(800, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => bottomInset == 0
          ? child!
          : MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(padding: EdgeInsets.only(bottom: bottomInset)),
              child: child!,
            ),
      home: page,
    ),
  );
  // 不用 pumpAndSettle：分节里可能有常驻动画，帧跑不「静」。
  await tester.pump();
  await tester.pump();

  // 页面自己的列表是子树里第一个 ListView（前序遍历）。
  final listView = find
      .descendant(of: find.byType(pageType), matching: find.byType(ListView))
      .first;
  final padding = tester.widget<ListView>(listView).padding;
  return padding!.resolve(TextDirection.ltr);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakePlayerController player;

  setUp(() {
    player = _FakePlayerController();
  });

  /// 三键导航栏 48dp；inset 为 0 时各页保持原有固定留白。
  const navBar = 48.0;

  testWidgets('后台打断机制：底部留白叠加系统导航栏 inset', (tester) async {
    Widget page() => AudioInterruptionSettingsPage(player: player);

    expect(
      await _pumpAndReadScrollPadding(
        tester,
        page: page(),
        pageType: AudioInterruptionSettingsPage,
        bottomInset: 0,
      ),
      const EdgeInsets.fromLTRB(16, 12, 16, 32),
    );
    expect(
      await _pumpAndReadScrollPadding(
        tester,
        page: page(),
        pageType: AudioInterruptionSettingsPage,
        bottomInset: navBar,
      ),
      const EdgeInsets.fromLTRB(16, 12, 16, 32 + 48),
    );
  });

  testWidgets('播放设置：底部留白叠加系统导航栏 inset', (tester) async {
    Widget page() => PlaybackSettingsPage(
      api: _FakeMusicApi(),
      auth: _FakeAuthController(),
      player: player,
    );

    expect(
      await _pumpAndReadScrollPadding(
        tester,
        page: page(),
        pageType: PlaybackSettingsPage,
        bottomInset: 0,
      ),
      const EdgeInsets.fromLTRB(18, 10, 18, 32),
    );
    expect(
      await _pumpAndReadScrollPadding(
        tester,
        page: page(),
        pageType: PlaybackSettingsPage,
        bottomInset: navBar,
      ),
      const EdgeInsets.fromLTRB(18, 10, 18, 32 + 48),
    );
  });

  testWidgets('歌词设置（一级入口二级页）：底部留白叠加系统导航栏 inset', (
    tester,
  ) async {
    Widget page() => LyricsSettingsPage(
      player: player,
      showLyricPageSkipButtons: false,
    );

    expect(
      await _pumpAndReadScrollPadding(
        tester,
        page: page(),
        pageType: LyricsSettingsPage,
        bottomInset: 0,
      ),
      const EdgeInsets.fromLTRB(18, 10, 18, 32),
    );
    expect(
      await _pumpAndReadScrollPadding(
        tester,
        page: page(),
        pageType: LyricsSettingsPage,
        bottomInset: navBar,
      ),
      const EdgeInsets.fromLTRB(18, 10, 18, 32 + 48),
    );
  });

  testWidgets('播放统计：底部留白叠加系统导航栏 inset', (tester) async {
    Widget page() => PlaybackStatsPage(player: player);

    expect(
      await _pumpAndReadScrollPadding(
        tester,
        page: page(),
        pageType: PlaybackStatsPage,
        bottomInset: 0,
      ),
      const EdgeInsets.fromLTRB(16, 8, 16, 32),
    );
    expect(
      await _pumpAndReadScrollPadding(
        tester,
        page: page(),
        pageType: PlaybackStatsPage,
        bottomInset: navBar,
      ),
      const EdgeInsets.fromLTRB(16, 8, 16, 32 + 48),
    );
  });
}
