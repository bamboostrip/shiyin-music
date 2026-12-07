import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/player/apple_lyrics_adapter.dart';
import 'package:shiyin_music/ui/player/landscape_player.dart';
import 'package:shiyin_music/ui/player/lyric_views.dart';

const _song = Song(id: '1', title: '测试歌曲', artist: '测试歌手', hash: 'hash-1');

const _lyrics = [
  LyricLine(
    time: Duration.zero,
    text: '第一行',
    translation: '翻译第一行',
    romanization: 'di yi hang',
  ),
];

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  /// 歌词样式设置（issue #42）：本文件用例不验证样式，用默认值即可。
  @override
  LyricAppearance lyricAppearance = LyricAppearance.defaults;
  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  /// 歌词动效样式（issue #26）：播放页只读，测试默认标准样式。
  @override
  LyricMotionStyle lyricMotionStyle = LyricMotionStyle.standard;

  @override
  Song? currentSong = _song;

  @override
  bool isPlaying = false;

  @override
  bool isPreparing = false;

  @override
  double volume = 0.8;

  @override
  PlaybackMode playbackMode = PlaybackMode.playlistLoop;

  @override
  String get playbackModeLabel => '列表循环';

  @override
  Duration duration = const Duration(minutes: 3);

  @override
  Duration position = Duration.zero;

  @override
  Duration get smoothPosition => Duration.zero;

  @override
  bool isScrubbing = false;

  @override
  SongClimax? climax;

  @override
  AudioQuality audioQuality = AudioQuality.standard;

  @override
  List<LyricLine> lyrics = _lyrics;

  @override
  int activeLyricIndex = -1;

  @override
  bool isDesktopLyricsSupported = false;

  @override
  bool desktopLyricsEnabled = false;

  @override
  bool desktopLyricsLocked = false;

  @override
  DownloadController? downloadController;

  @override
  final ValueNotifier<Duration> positionListenable =
      ValueNotifier<Duration>(Duration.zero);

  // 歌词进度偏移（PlayerController 接口）：测试默认零偏移。
  @override
  Duration get lyricPosition => smoothPosition;

  @override
  Duration lyricOffset = Duration.zero;

  @override
  bool get hasLyricOffset => false;

  @override
  String get lyricOffsetLabel => '无偏移';

  @override
  Future<void> adjustLyricOffset(Duration delta) async {}

  @override
  Future<void> resetLyricOffset() async {}

  // 「更多」菜单构建期要读的档位/状态标签（issue #42 把译/音收进菜单后，
  // 这些用例会真正打开该菜单）。
  @override
  String get playbackSpeedLabel => '1x';

  @override
  bool get isAudioEffectsSupported => false;

  @override
  bool get isSleepTimerActive => false;

  @override
  bool get isSleepFinishCurrentSong => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLiked(Song song) => false;

  @override
  Future<void> toggleLike(Song song) async {}

  @override
  List<PlaylistSummary> get createdPlaylists => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakePlayerController player;
  late _FakeAuthController auth;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThemeController();
    player = _FakePlayerController();
    auth = _FakeAuthController();
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  Future<void> pumpContent(WidgetTester tester, {required bool desktop}) async {
    debugDesktopFormFactorOverride = desktop;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LandscapePlayerContent(
            player: player,
            auth: auth,
            song: _song,
            onClose: () {},
            onQueue: () {},
            onArtistTap: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
  }

  group('分栏播放页译/音切换按钮', () {
    testWidgets('桌面形态：封面左下渲染 译/音 按钮，默认译开音关', (tester) async {
      await pumpContent(tester, desktop: true);

      expect(find.byTooltip('翻译 (已开启)'), findsOneWidget);
      expect(find.byTooltip('拼音/音译 (已关闭)'), findsOneWidget);
      // 按钮位于封面（左）列：横坐标落在左半屏
      expect(
        tester.getTopLeft(find.byTooltip('翻译 (已开启)')).dx,
        lessThan(640),
      );
      // 默认开启翻译：歌词区渲染翻译行
      expect(find.text('翻译第一行'), findsOneWidget);
    });

    testWidgets('桌面形态：点「译」关闭翻译并落盘，歌词区翻译行消失', (tester) async {
      await pumpContent(tester, desktop: true);

      await tester.tap(find.byTooltip('翻译 (已开启)'));
      await tester.pump();

      expect(find.byTooltip('翻译 (已关闭)'), findsOneWidget);
      expect(find.text('翻译第一行'), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(kLyricShowTranslationPrefKey),
        isFalse,
      );
    });

    testWidgets('桌面形态：译关时开「音」显示音译行', (tester) async {
      await pumpContent(tester, desktop: true);

      await tester.tap(find.byTooltip('翻译 (已开启)'));
      await tester.pump();
      await tester.tap(find.byTooltip('拼音/音译 (已关闭)'));
      await tester.pump();

      expect(find.text('di yi hang'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kLyricShowRomanizationPrefKey), isTrue);
    });

    testWidgets('歌词无翻译/音译内容时不渲染按钮', (tester) async {
      player.lyrics = const [LyricLine(time: Duration.zero, text: '第一行')];
      await pumpContent(tester, desktop: true);

      expect(find.byTooltip('翻译 (已开启)'), findsNothing);
      expect(find.byTooltip('拼音/音译 (已关闭)'), findsNothing);
    });

    testWidgets('车机横屏：封面左下不再挂译/音按钮，改由「更多」菜单切换并落盘', (tester) async {
      await pumpContent(tester, desktop: false);

      // issue #42：封面左下角那只小方块列在车机上挡封面又不好认，已整体收进
      // 右上「更多」菜单——封面区不再出现任何开关按钮。
      expect(find.byTooltip('翻译 (已开启)'), findsNothing);
      expect(find.byTooltip('拼音/音译 (已关闭)'), findsNothing);

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('歌词翻译'), findsOneWidget);

      // 1280x800 下菜单行会落到首屏外（真机用户上滑后再点），先滚出来。
      await tester.ensureVisible(find.text('歌词翻译'));
      await tester.pumpAndSettle();
      expect(find.text('翻译已开启 · 点击关闭'), findsOneWidget);

      await tester.tap(find.text('歌词翻译'));
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kLyricShowTranslationPrefKey), isFalse);

      // 再开一次菜单：状态文案随开关翻转，证明设置回流到了页面状态。
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('翻译已关闭 · 点击开启'));
      await tester.pumpAndSettle();
      expect(find.text('翻译已关闭 · 点击开启'), findsOneWidget);
    });

    testWidgets('车机横屏：菜单里可开「音」并落盘', (tester) async {
      await pumpContent(tester, desktop: false);

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('歌词音译'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('歌词音译'));
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kLyricShowRomanizationPrefKey), isTrue);

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('歌词音译'));
      await tester.pumpAndSettle();
      expect(find.text('音译已开启 · 点击关闭'), findsOneWidget);
    });

    testWidgets('车机模式（左侧滑入面板）：译/音行同样落在面板里', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      ThemeController();
      await ThemeController.instance.setCarModeEnabled(true);
      addTearDown(() async {
        await ThemeController.instance.setCarModeEnabled(false);
      });
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      debugDesktopFormFactorOverride = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LandscapeHeader(
              player: player,
              auth: auth,
              song: _song,
              onClose: () {},
              compact: false,
              onArtistTap: (_) {},
              hasTranslation: true,
              hasRomanization: true,
              onToggleTranslation: (_) {},
              onToggleRomanization: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();

      expect(find.byType(GridView), findsOneWidget);
      expect(find.text('歌词翻译'), findsOneWidget);
      expect(find.text('歌词音译'), findsOneWidget);
    });

    testWidgets('车机/横屏：灵动样式改用 Apple 歌词组件', (tester) async {
      player.lyricMotionStyle = LyricMotionStyle.lively;
      await pumpContent(tester, desktop: false);
      await tester.pump();

      expect(find.byType(ShiyinAppleLyrics), findsOneWidget);

      // 卸载，收掉 Apple 歌词内部的 ticker/timer。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('封面开关列的 `调` 按钮（issue #41）', () {
    // 车机用户反馈：封面左下角一枚无说明的「调」方块太突兀，且误以为是倍速。
    // 触屏形态改为不常驻，入口走「更多」菜单里的「歌词进度」与长按歌词行。
    testWidgets('桌面形态：渲染 `调` 按钮', (tester) async {
      await pumpContent(tester, desktop: true);

      expect(find.text('调'), findsOneWidget);
    });

    testWidgets('车机横屏：封面左下角整列不渲染（`调`/译/音 都进了「更多」菜单）', (tester) async {
      await pumpContent(tester, desktop: false);

      expect(find.text('调'), findsNothing);
      expect(find.byTooltip('翻译 (已开启)'), findsNothing);
      expect(find.byTooltip('拼音/音译 (已关闭)'), findsNothing);
      // 替代入口必须在：否则等于把开关藏没了。
      expect(find.byTooltip('更多'), findsOneWidget);
    });

    testWidgets('车机横屏：歌词无译/音时「更多」菜单不出现这两行', (tester) async {
      player.lyrics = const [LyricLine(time: Duration.zero, text: '第一行')];
      await pumpContent(tester, desktop: false);

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();

      expect(find.text('歌词翻译'), findsNothing);
      expect(find.text('歌词音译'), findsNothing);
      expect(tester.takeException(), isNull, reason: '缺译/音时菜单不得异常');
    });
  });
}
