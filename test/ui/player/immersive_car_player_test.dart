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
import 'package:shiyin_music/ui/widgets/queue_sheet.dart';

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
  List<Song> queue = [_song];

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

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ThemeController();
    // 沉浸版式只在车机模式 + 横屏出现；打开车机模式让控制行按真实尺寸渲染。
    await ThemeController.instance.setCarModeEnabled(true);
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

    testWidgets('封面是方形大图，进度与控制压在封面下方（左栏）', (tester) async {
      await pumpPlayer(tester);

      final cover = tester.getRect(find.byType(Artwork));
      expect(cover.width, cover.height);
      expect(cover.width, greaterThan(250), reason: '沉浸版封面应明显大于旧圆盘');

      final title = tester.getRect(find.text('眼泪为你唱歌'));
      final progress = tester.getRect(find.byType(Progress));
      final controls = tester.getRect(find.byType(Controls));

      // 自上而下：封面 → 歌名 → 进度 → 控制（issue #42 复核的截图布局）。
      expect(title.top, greaterThan(cover.bottom - 1));
      expect(progress.top, greaterThan(title.bottom));
      expect(controls.top, greaterThan(progress.bottom));

      // 进度与控制都在左栏：右边缘不超过歌词面板的左边缘。
      final lyrics = tester.getRect(find.byType(LandscapeLyricPanel));
      expect(progress.right, lessThanOrEqualTo(lyrics.left));
      expect(controls.right, lessThanOrEqualTo(lyrics.left));

      // 歌词面板复用分栏版式那一套。
      expect(find.byType(LandscapeLyricPanel), findsOneWidget);
    });

    testWidgets('控制行：上一首/播放/下一首居中，其余缩小放两边', (tester) async {
      await pumpPlayer(tester);

      final controls = tester.getRect(find.byType(Controls));
      final play = tester.getRect(find.byTooltip('播放'));
      final prev = tester.getRect(find.byTooltip('上一首'));
      final next = tester.getRect(find.byTooltip('下一首'));
      final mode = tester.getRect(find.byTooltip('列表循环'));
      final like = tester.getRect(find.byTooltip('喜欢'));
      final queue = tester.getRect(find.byTooltip('播放列表'));

      // 常用三键在正中间：播放键中心与整行中心重合，上一首/下一首分列两侧。
      expect(play.center.dx, closeTo(controls.center.dx, 1.0));
      expect(prev.center.dx, lessThan(play.center.dx));
      expect(next.center.dx, greaterThan(play.center.dx));

      // 其余按钮收在两边：模式居左，收藏/队列居右。
      expect(mode.center.dx, lessThan(prev.center.dx));
      expect(like.center.dx, greaterThan(next.center.dx));
      expect(queue.center.dx, greaterThan(like.center.dx));

      // 侧键比主控键小一档（不是和播放键同尺寸）。
      expect(like.width, lessThan(50));
      expect(like.width, lessThan(next.width));
    });

    testWidgets('右栏页签：歌词 / 播放队列 可切换且各自保活', (tester) async {
      await pumpPlayer(tester);

      expect(find.byType(LandscapeLyricPanel), findsOneWidget);
      expect(find.byType(QueueTile), findsNothing);

      await tester.tap(find.text('播放队列'));
      await tester.pumpAndSettle();

      expect(find.byType(QueueTile), findsWidgets);
      expect(
        find.byType(LandscapeLyricPanel),
        findsNothing,
        reason: '隐藏页应是 offstage（保活但不参与命中/查找）',
      );

      await tester.tap(find.text('歌词'));
      await tester.pumpAndSettle();
      expect(find.byType(LandscapeLyricPanel), findsOneWidget);
    });

    testWidgets('暂停时封面轻微内缩，播放时恢复；切歌淡入', (tester) async {
      await pumpPlayer(tester);

      AnimatedScale coverScale() => tester.widget<AnimatedScale>(
        find
            .ancestor(
              of: find.byType(Artwork),
              matching: find.byType(AnimatedScale),
            )
            .first,
      );
      expect(coverScale().scale, lessThan(1));

      player.isPlaying = true;
      await pumpPlayer(tester);
      expect(coverScale().scale, 1.0);

      // 切歌：以歌曲 hash 为 key 的淡入淡出，旧封面动画结束后退出树。
      expect(find.byKey(const ValueKey('cover-hash-1')), findsOneWidget);
      await pumpPlayer(
        tester,
        song: const Song(
          id: '2',
          title: '下一首',
          artist: '歌手',
          hash: 'hash-2',
        ),
      );
      expect(find.byKey(const ValueKey('cover-hash-2')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('cover-hash-1')), findsNothing);
    });

    testWidgets('长按封面进入 Zen：隐藏顶栏与控制，封面变大；再长按恢复', (tester) async {
      await pumpPlayer(tester);
      final coverBefore = tester.getSize(find.byType(Artwork));

      await tester.longPress(find.byType(Artwork));
      await tester.pumpAndSettle();

      expect(find.byTooltip('返回'), findsNothing);
      expect(find.byTooltip('更多'), findsNothing);
      expect(find.byType(Progress), findsNothing);
      expect(find.byType(Controls), findsNothing);
      expect(find.byType(LandscapeLyricPanel), findsOneWidget);
      final coverAfter = tester.getSize(find.byType(Artwork));
      expect(
        coverAfter.height,
        greaterThan(coverBefore.height),
        reason: 'Zen 下 chrome 收起，封面应吃满左栏',
      );

      await tester.longPress(find.byType(Artwork));
      await tester.pumpAndSettle();

      expect(find.byTooltip('返回'), findsOneWidget);
      expect(find.byType(Progress), findsOneWidget);
      expect(find.byType(Controls), findsOneWidget);
    });

    testWidgets('封面不再吃掉大半屏高：让位给下方控制区', (tester) async {
      await pumpPlayer(tester);

      final cover = tester.getSize(find.byType(Artwork));
      // 720 高的车机屏：旧版封面 ~600（83%），新版控制在下面，封面应明显更小。
      expect(cover.height, lessThan(720 * .72));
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

  group('左栏宽度（播放卡）', () {
    test('按可用宽度的 46% 取，超宽屏封顶 640', () {
      expect(
        immersiveLeftColumnWidth(availableWidth: 1000),
        closeTo(460, .01),
      );
      // 1920 级车机：640 已够放车机控制行，剩余全给歌词。
      expect(immersiveLeftColumnWidth(availableWidth: 4000), 640);
    });

    test('窄屏仍给歌词留过半宽度', () {
      const width = 800.0;
      expect(
        immersiveLeftColumnWidth(availableWidth: width),
        lessThan(width / 2),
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
