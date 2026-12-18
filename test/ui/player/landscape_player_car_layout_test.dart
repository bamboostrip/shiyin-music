// 车机播放页版式（issue #42）：封面改方形大图、歌名/歌手字号抬升、
// 译文行不再吃 flutter_lyric 默认的 12dp。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lyric/flutter_lyric.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/player/apple_lyrics_adapter.dart';
import 'package:shiyin_music/ui/player/folia_lyrics_adapter.dart';
import 'package:shiyin_music/ui/player/landscape_player.dart';
import 'package:shiyin_music/ui/widgets/artwork.dart';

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
  });

  tearDown(() => debugDesktopFormFactorOverride = null);

  Future<void> pumpContent(WidgetTester tester, {required bool desktop}) async {
    debugDesktopFormFactorOverride = desktop;
    // 车机常见的 1280x720 横屏。
    tester.view.physicalSize = const Size(1280, 720);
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
          ),
        ),
      ),
    );
    await tester.pump();
  }

  group('封面', () {
    testWidgets('车机形态：方形封面，且不再有旋转唱片的 Transform', (tester) async {
      await pumpContent(tester, desktop: false);

      final artwork = find.byType(Artwork);
      expect(artwork, findsOneWidget);
      final size = tester.getSize(artwork);
      expect(size.width, size.height, reason: '车机封面应为正方形');
      // 圆盘外壳、4 层圆环描边与盘心那枚「小白点」都随圆盘一起消失；
      // 封面也不再被逐帧 Transform.rotate 包着。
      expect(
        find.ancestor(of: artwork, matching: find.byType(Transform)),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('车机形态：方形封面明显大于旧圆盘上限（330）', (tester) async {
      await pumpContent(tester, desktop: false);

      final side = tester.getSize(find.byType(Artwork)).width;
      expect(side, greaterThan(330));
    });

    testWidgets('桌面形态：分栏比例仍是 9:12，不为方形封面白窄歌词区', (tester) async {
      await pumpContent(tester, desktop: true);

      final artworkWidth = tester
          .getSize(find.byType(LandscapeArtworkShowcase))
          .width;
      final panelWidth = tester.getSize(find.byType(LandscapeRightPanel)).width;
      // 桌面封面是硬限 330dp 的唱片：放宽左栏不会让封面更大，只会压缩歌词。
      expect(artworkWidth / panelWidth, closeTo(9 / 12, 0.01));
    });

    testWidgets('车机形态：分栏比例 10:11，把宽度让给方形封面', (tester) async {
      await pumpContent(tester, desktop: false);

      final artworkWidth = tester
          .getSize(find.byType(LandscapeArtworkShowcase))
          .width;
      final panelWidth = tester.getSize(find.byType(LandscapeRightPanel)).width;
      expect(artworkWidth / panelWidth, closeTo(10 / 11, 0.01));
    });

    testWidgets('桌面形态：仍保留旋转唱片', (tester) async {
      await pumpContent(tester, desktop: true);

      final artwork = find.byType(Artwork);
      expect(artwork, findsOneWidget);
      expect(
        find.ancestor(of: artwork, matching: find.byType(Transform)),
        findsWidgets,
        reason: '桌面封面仍是唱片，外层有逐帧旋转的 Transform',
      );
      final size = tester.getSize(artwork);
      expect(size.width, size.height);
    });
  });

  group('字号层级（issue #42）', () {
    testWidgets('车机形态：顶部歌名/歌手与歌词上方歌名/歌手都抬到可用字号', (tester) async {
      await pumpContent(tester, desktop: false);

      final artistSizes = tester
          .widgetList<Text>(find.text('测试歌手'))
          .map((t) => t.style?.fontSize)
          .toList();
      // 顶部 Artist = 13.5，歌词上方 Artist = 15.5（原先分别是 12 / 14）。
      expect(artistSizes, containsAll(<double>[13.5, 15.5]));
    });

    testWidgets('歌词上方歌名 26dp（原先 22dp）', (tester) async {
      await pumpContent(tester, desktop: false);

      final titleSizes = tester
          .widgetList<Text>(find.text('测试歌曲'))
          .map((t) => t.style?.fontSize)
          .toList();
      expect(titleSizes, contains(26.0));
    });
  });

  group('分栏歌词样式', () {
    TextTheme textTheme() => Typography.material2021().white;

    test('译文行不再使用 flutter_lyric 默认的 12dp', () {
      final style = landscapeLyricStyleFor(textTheme(), compact: false);
      expect(style.translationStyle.fontSize, 22);
      // 主行 34dp 的 0.65 量级：不能再出现 12dp 的「小字」层级。
      expect(style.translationStyle.fontSize! / 34.0, greaterThan(0.6));
      expect(style.translationLineGap, greaterThan(0));
      expect(style.activeStyle.fontSize, 34);
    });

    test('紧凑高度档按比例缩小但仍保持层级', () {
      final style = landscapeLyricStyleFor(textTheme(), compact: true);
      expect(style.translationStyle.fontSize, 18);
      expect(style.activeStyle.fontSize, 26);
      expect(style.textStyle.fontSize, 18);
    });
  });

  testWidgets(
    '车机分栏读到已保存的 Folia 也不挂载舞台，继续用既有歌词视图',
    (tester) async {
      await ThemeController.instance.setCarModeEnabled(true);
      try {
        player.lyricMotionStyle = LyricMotionStyle.folia;
        await pumpContent(tester, desktop: false);

        expect(find.byType(ShiyinFoliaLyrics), findsNothing);
        expect(find.byType(ShiyinAppleLyrics), findsNothing);
        expect(find.byType(LyricView), findsOneWidget);
        expect(
          player.lyricMotionStyle,
          LyricMotionStyle.folia,
          reason: '分栏渲染器回退不改写持久化样式',
        );
      } finally {
        await ThemeController.instance.setCarModeEnabled(false);
      }
    },
  );
}
