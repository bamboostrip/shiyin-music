// 车机沉浸播放页（issue #42 第三条）：版式结构、与分栏版式共用的开关、
// 以及「沉浸/分栏」版式选择的持久化。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/player/immersive_car_player.dart';
import 'package:shiyin_music/ui/player/landscape_player.dart';
import 'package:shiyin_music/ui/player/lyric_toggle_controller.dart';
import 'package:shiyin_music/ui/player/player_controls.dart';
import 'package:shiyin_music/ui/widgets/artwork.dart';

const _song = Song(
  id: '1',
  title: '眼泪为你唱歌',
  artist: 'Tank',
  albumName: 'Fighting!生存之道',
  hash: 'hash-1',
);

const _lyrics = [
  LyricLine(
    time: Duration.zero,
    text: '第一行歌词',
    translation: '翻译第一行',
    romanization: 'di yi hang',
  ),
  LyricLine(time: Duration(seconds: 4), text: '第二行歌词'),
];

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  @override
  LyricMotionStyle lyricMotionStyle = LyricMotionStyle.standard;

  @override
  LyricAppearance lyricAppearance = LyricAppearance.defaults;

  @override
  CarPlayerLayout carPlayerLayout = CarPlayerLayout.immersive;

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

  @override
  String get playbackSpeedLabel => '1x';

  @override
  bool get isAudioEffectsSupported => false;

  @override
  bool get isSleepTimerActive => false;

  @override
  bool get isSleepFinishCurrentSong => false;

  int nextCalls = 0;
  int previousCalls = 0;

  @override
  Future<void> next() async => nextCalls++;

  @override
  Future<void> previous() async => previousCalls++;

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
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ThemeController();
    player = _FakePlayerController();
    auth = _FakeAuthController();
    debugDesktopFormFactorOverride = false;
  });

  tearDown(() => debugDesktopFormFactorOverride = null);

  Future<void> pumpPlayer(
    WidgetTester tester, {
    Size size = const Size(1280, 720),
    Song song = _song,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ImmersiveCarPlayerContent(
            player: player,
            auth: auth,
            song: song,
            onClose: () {},
            onQueue: () {},
          ),
        ),
      ),
    );
    await tester.pump();
  }

  group('沉浸版式结构', () {
    testWidgets('歌名只出现一次，且压在封面下方；顶部不重复', (tester) async {
      await pumpPlayer(tester);

      // 顶部顶栏不再写歌名（showTitle: false）→ 全页只剩封面下那一份。
      expect(find.text('眼泪为你唱歌'), findsOneWidget);
      // 歌名在封面下方：纵坐标大于封面底部。
      final cover = tester.getRect(find.byType(Artwork));
      final title = tester.getRect(find.text('眼泪为你唱歌'));
      expect(title.top, greaterThan(cover.bottom - 1));
      // 副标题是「歌手 · 专辑」。
      expect(find.text('Tank · Fighting!生存之道'), findsOneWidget);
    });

    testWidgets('封面是方形大图，右栏下方有进度与控制', (tester) async {
      await pumpPlayer(tester);

      final size = tester.getSize(find.byType(Artwork));
      expect(size.width, size.height);
      expect(size.width, greaterThan(400), reason: '沉浸版封面应明显大于旧圆盘');
      expect(find.byType(Progress), findsOneWidget);
      expect(find.byType(Controls), findsOneWidget);
      // 歌词面板复用分栏版式那一套。
      expect(find.byType(LandscapeLyricPanel), findsOneWidget);
    });

    testWidgets('右上角常驻音质胶囊，点开能用', (tester) async {
      await pumpPlayer(tester);

      expect(find.byType(PlayerAudioQualityPill), findsOneWidget);
      expect(find.byTooltip('返回'), findsOneWidget);
      expect(find.byTooltip('更多'), findsOneWidget);
    });

    testWidgets('无专辑信息时副标题只显示歌手', (tester) async {
      await pumpPlayer(
        tester,
        song: const Song(id: '2', title: '无专辑', artist: '某歌手', hash: 'h2'),
      );

      expect(find.text('某歌手'), findsOneWidget);
    });

    testWidgets('封面横向滑动切歌', (tester) async {
      await pumpPlayer(tester);

      final cover = tester.getCenter(find.byType(Artwork));
      await tester.flingFrom(cover, const Offset(-260, 0), 900);
      await tester.pumpAndSettle();
      expect(player.nextCalls, 1);

      await tester.flingFrom(cover, const Offset(260, 0), 900);
      await tester.pumpAndSettle();
      expect(player.previousCalls, 1);
    });
  });

  group('与分栏版式共用译/音开关', () {
    testWidgets('更多菜单里有「歌词翻译」行，切换后落盘同一份设置', (tester) async {
      await pumpPlayer(tester);

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('歌词翻译'), findsOneWidget);

      await tester.ensureVisible(find.text('歌词翻译'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('歌词翻译'));
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kLyricShowTranslationPrefKey), isFalse);
    });

    testWidgets('启动时读回已关闭的翻译', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        kLyricShowTranslationPrefKey: false,
      });
      await pumpPlayer(tester);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('歌词翻译'));
      await tester.pumpAndSettle();
      expect(find.text('翻译已关闭 · 点击开启'), findsOneWidget);
    });
  });

  group('左栏宽度（封面边长）', () {
    test('1280x720 / 1920x720 都跟高度走，封面不留空白', () {
      // 内容区高度 = 视口 - 顶栏(58) - 上下留白(10+24) - 间隙(10)。
      const h720 = 720.0 - 58 - 10 - 24 - 10;
      expect(
        immersiveCoverSide(
          availableWidth: 1238,
          availableHeight: h720,
          compact: false,
        ),
        closeTo(h720 * .86, .01),
      );
      // 超宽 1920 时同样跟高度走（不是把宽度全吃掉，也不是固定 10:11）。
      expect(
        immersiveCoverSide(
          availableWidth: 1878,
          availableHeight: h720,
          compact: false,
        ),
        closeTo(h720 * .86, .01),
      );
    });

    test('窄而高的屏先让出歌词：最多占可用宽度 46%', () {
      final side = immersiveCoverSide(
        availableWidth: 500,
        availableHeight: 700,
        compact: false,
      );
      expect(side, closeTo(230, .01), reason: '500 * .46 = 230');
    });

    test('上限 600 解码档，下限 120 不至于缩没', () {
      expect(
        immersiveCoverSide(
          availableWidth: 4000,
          availableHeight: 4000,
          compact: false,
        ),
        600,
      );
      expect(
        immersiveCoverSide(
          availableWidth: 100,
          availableHeight: 100,
          compact: true,
        ),
        120,
      );
    });

    test('紧凑高度档用 .92 系数，给文字留空间', () {
      expect(
        immersiveCoverSide(
          availableWidth: 1234,
          availableHeight: 258,
          compact: true,
        ),
        closeTo(258 * .92, .01),
      );
    });
  });

  group('版式选择', () {
    test('沉浸是默认值，脏值也回落沉浸', () {
      expect(CarPlayerLayout.values.first, CarPlayerLayout.immersive);
      expect(CarPlayerLayout.fromStorageValue(null), CarPlayerLayout.immersive);
      expect(
        CarPlayerLayout.fromStorageValue('unknown'),
        CarPlayerLayout.immersive,
      );
      expect(
        CarPlayerLayout.fromStorageValue('split'),
        CarPlayerLayout.split,
      );
    });

    test('只有「非桌面 + 车机模式 + 沉浸」才走沉浸版式', () {
      expect(
        useImmersiveCarPlayerLayout(
          isDesktopFormFactor: false,
          carModeEnabled: true,
          layout: CarPlayerLayout.immersive,
        ),
        isTrue,
      );
      expect(
        useImmersiveCarPlayerLayout(
          isDesktopFormFactor: false,
          carModeEnabled: true,
          layout: CarPlayerLayout.split,
        ),
        isFalse,
      );
      expect(
        useImmersiveCarPlayerLayout(
          isDesktopFormFactor: false,
          carModeEnabled: false,
          layout: CarPlayerLayout.immersive,
        ),
        isFalse,
      );
      expect(
        useImmersiveCarPlayerLayout(
          isDesktopFormFactor: true,
          carModeEnabled: true,
          layout: CarPlayerLayout.immersive,
        ),
        isFalse,
        reason: 'PC 播放页有自己的分栏 + 底栏，不被车机版式影响',
      );
    });
  });
}
