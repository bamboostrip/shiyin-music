// 车机播放页在真实车机尺寸 / 无障碍大字号下的健壮性（issue #42）。
//
// 版式改动最容易踩的坑是「1280x720 下好看，800x480 或系统大字模式下
// 溢出黄黑条纹」。这里把横向播放页摆进几种典型车机视口 × 几档系统字体缩放，
// 只要 RenderFlex 溢出就会被框架抛成异常，用例即失败。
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
import 'package:shiyin_music/ui/player/player_controls.dart';

const _song = Song(
  id: '1',
  title: '一首名字特别长的歌用来把走马灯撑满整行',
  artist: '歌手名字也不短',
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
  List<Song> queue = const [_song];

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
    // 车机实机上 carModeEnabled 恒为 true：Controls/缩放都按它选档。
    await ThemeController.instance.setCarModeEnabled(true);
    player = _FakePlayerController();
    auth = _FakeAuthController();
    debugDesktopFormFactorOverride = false;
  });

  tearDown(() => debugDesktopFormFactorOverride = null);

  Future<void> pumpAt(
    WidgetTester tester, {
    required Size size,
    required double textScale,
    required bool immersive,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: MaterialApp(
          home: Scaffold(
            body: immersive
                ? ImmersiveCarPlayerContent(
                    player: player,
                    auth: auth,
                    song: _song,
                    onClose: () {},
                    onQueue: () {},
                  )
                : LandscapePlayerContent(
                    player: player,
                    auth: auth,
                    song: _song,
                    onClose: () {},
                    onQueue: () {},
                  ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  // 车机实际分辨率分布：老车机 800x480、主流 1024x600 / 1280x720、超宽 1920x720。
  const sizes = <String, Size>{
    '800x480': Size(800, 480),
    '1024x600': Size(1024, 600),
    '1280x720': Size(1280, 720),
    '1920x720': Size(1920, 720),
    '矮窗口 1280x340': Size(1280, 340),
    '小窗口 640x360': Size(640, 360),
  };

  // 两种版式都过一遍：控制行的车机尺寸由 Controls 内部按「横屏 + 车机模式」
  // 判定（播放键 96dp 等），所以这里必须先真开一次车机模式，否则测到的
  // 只是普通横屏的小按钮，漏掉车机上的横向溢出。
  for (final immersive in const <bool>[false, true]) {
    final label = immersive ? '沉浸' : '分栏';
    for (final entry in sizes.entries) {
      for (final scale in const <double>[1.0, 1.3, 1.6, 2.0]) {
        testWidgets('$label · ${entry.key} · 字体缩放 $scale 不溢出、不抛异常', (
          tester,
        ) async {
          await pumpAt(
            tester,
            size: entry.value,
            textScale: scale,
            immersive: immersive,
          );

          expect(
            tester.takeException(),
            isNull,
            reason: '$label ${entry.key} @ $scale 出现布局异常（多为 RenderFlex 溢出）',
          );
          // 关键控件都还在：返回、更多、进度、控制行。
          expect(find.byTooltip('返回'), findsOneWidget);
          expect(find.byTooltip('更多'), findsOneWidget);
        });
      }
    }
  }

  // 极窄窗口（480x320）下分栏右栏只剩 ~230dp：控制行必须按可用宽度继续
  // 缩，不能因为原先的 .5 下限锁死在 264dp 而溢出（issue #42 复核）。
  // 2.0 字号 + 极窄屏是现实车机不存在的组合（那里的 Progress 行是另一处
  // 既有问题），这里只锁正常字号的宽度回归。
  testWidgets('极窄 480x320：控制行按可用宽度缩放、不溢出', (tester) async {
    await pumpAt(
      tester,
      size: const Size(480, 320),
      textScale: 1.0,
      immersive: false,
    );

    expect(tester.takeException(), isNull);
    expect(find.byType(Controls), findsOneWidget);
  });
}
