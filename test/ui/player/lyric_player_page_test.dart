import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/player/lyric_bottom_bar.dart';
import 'package:shiyin_music/ui/player/lyric_views.dart';
import 'package:shiyin_music/ui/player/mobile_lyric_list.dart';
import 'package:shiyin_music/ui/player/player_comment_button.dart';
import 'package:shiyin_music/ui/player/apple_lyrics_adapter.dart';

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  /// 歌词样式设置（issue #42）：本文件用例不验证样式，用默认值即可。
  @override
  LyricAppearance lyricAppearance = LyricAppearance.defaults;
  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  /// issue #26：歌词动效样式；播放页只读，测试默认标准样式。
  @override
  LyricMotionStyle lyricMotionStyle = LyricMotionStyle.standard;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  _FakePlayerController({bool initialIsPlaying = true})
    : _isPlaying = initialIsPlaying;

  bool _isPlaying;

  @override
  bool get isPlaying => _isPlaying;

  @override
  bool get isScrubbing => false;

  @override
  bool get isPreparing => false;

  @override
  Duration get smoothPosition => Duration.zero;

  @override
  Duration get position => Duration.zero;

  @override
  List<LyricLine> lyrics = [];

  @override
  int activeLyricIndex = 0;

  final ValueNotifier<Duration> _posNotifier = ValueNotifier(Duration.zero);

  @override
  ValueNotifier<Duration> get positionListenable => _posNotifier;

  @override
  Future<void> ensureLyricsLoaded() async {}

  // 歌词页切歌键开关（issue #3）：默认关 = QQ 原版底栏。
  @override
  bool lyricPageSkipButtonsEnabled = false;

  @override
  Future<void> togglePlay() async {
    _isPlaying = !_isPlaying;
    notifyListeners();
  }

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

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  String? currentUserId;

  final Set<String> _likedHashes = {};

  @override
  bool isLiked(Song song) => _likedHashes.contains(song.hash);

  @override
  Future<void> toggleLike(Song song) async {
    if (_likedHashes.contains(song.hash)) {
      _likedHashes.remove(song.hash);
    } else {
      _likedHashes.add(song.hash);
    }
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 模拟旧测试 Fake：未实现 currentUserId，访问即抛 NoSuchMethodError。
class _ThrowingAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLiked(Song song) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDesktopFormFactorOverride = false;
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  final testLyrics = [
    const LyricLine(
      time: Duration(seconds: 0),
      text: 'Hello world',
      translation: '你好世界',
    ),
    const LyricLine(
      time: Duration(seconds: 4),
      text: 'Sing a song',
      translation: '唱一首歌',
      romanization: 'chang yi shou ge',
    ),
  ];

  const testSong = Song(
    id: 's_test',
    hash: 'h_test',
    title: 'Test Song',
    artist: 'Test Artist',
    source: SongSource.kugou,
  );

  testWidgets('LyricPlayerPage renders empty state when lyrics are empty', (
    tester,
  ) async {
    final player = _FakePlayerController();
    player.lyrics = [];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LyricPlayerPage(
            player: player,
            song: testSong,
            isPageVisible: true,
          ),
        ),
      ),
    );

    expect(find.text('暂无歌词'), findsOneWidget);
    // Header still visible in empty state for mobile
    expect(find.text('Test Song'), findsOneWidget);
    expect(find.text('Test Artist'), findsOneWidget);
    expect(find.byType(LyricBottomBar), findsNothing);
  });

  testWidgets(
    'LyricPlayerPage renders MobileLyricList and LyricBottomBar when lyrics exist',
    (tester) async {
      final player = _FakePlayerController();
      player.lyrics = testLyrics;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 380,
              height: 700,
              child: LyricPlayerPage(
                player: player,
                song: testSong,
                isPageVisible: true,
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Verify Header, MobileLyricList and LyricBottomBar exist
      expect(find.text('Test Song'), findsOneWidget);
      expect(find.text('Test Artist'), findsOneWidget);
      expect(find.byType(MobileLyricList), findsOneWidget);
      expect(find.byType(LyricBottomBar), findsOneWidget);
      expect(find.byType(PlayerCommentButton), findsOneWidget);

      // Verify text & translation visible by default
      expect(find.text('Hello world'), findsOneWidget);
      expect(find.text('你好世界'), findsOneWidget);

      // Verify toggle pills
      expect(find.text('词'), findsOneWidget);
      expect(find.text('译'), findsOneWidget);
      expect(find.text('音'), findsOneWidget);

      // Tap [译] to turn off translation
      await tester.tap(find.text('译'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Translation should now be hidden
      expect(find.text('你好世界'), findsNothing);
    },
  );

  testWidgets(
    'LyricPlayerPage 灵动样式改用 Apple 歌词组件，标准样式仍用 MobileLyricList',
    (tester) async {
      final player = _FakePlayerController();
      player.lyrics = testLyrics;
      player.lyricMotionStyle = LyricMotionStyle.lively;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 380,
              height: 700,
              child: LyricPlayerPage(
                player: player,
                song: testSong,
                isPageVisible: true,
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(ShiyinAppleLyrics), findsOneWidget);
      expect(find.byType(MobileLyricList), findsNothing);
      expect(find.byType(LyricBottomBar), findsOneWidget);

      // 卸载，收掉 Apple 歌词内部的 ticker/timer。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'LyricPlayerPage header supports onArtistTap and renders favorite button when auth provided',
    (tester) async {
      final player = _FakePlayerController();
      player.lyrics = testLyrics;
      final auth = _FakeAuthController();

      Song? tappedSong;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 380,
              height: 700,
              child: LyricPlayerPage(
                player: player,
                song: testSong,
                isPageVisible: true,
                auth: auth,
                onArtistTap: (song) => tappedSong = song,
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Tap artist name in header
      await tester.tap(find.text('Test Artist'));
      await tester.pump();
      expect(tappedSong, equals(testSong));

      // Like button exists and toggles
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      await tester.tap(find.byIcon(Icons.favorite_border_rounded));
      await tester.pump();
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    },
  );

  testWidgets(
    'LyricPlayerPage 将 auth.currentUserId 透传给歌词底栏与评论按钮',
    (tester) async {
      final player = _FakePlayerController();
      player.lyrics = testLyrics;
      final auth = _FakeAuthController()..currentUserId = '42';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 380,
              height: 700,
              child: LyricPlayerPage(
                player: player,
                song: testSong,
                isPageVisible: true,
                auth: auth,
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final bar = tester.widget<LyricBottomBar>(find.byType(LyricBottomBar));
      expect(bar.currentUserId, 42);
      final button = tester.widget<PlayerCommentButton>(
        find.byType(PlayerCommentButton),
      );
      expect(button.currentUserId, 42);
    },
  );

  testWidgets('LyricPlayerPage 在 fake auth 未实现 currentUserId 时不抛错', (
    tester,
  ) async {
    final player = _FakePlayerController();
    player.lyrics = testLyrics;
    final auth = _ThrowingAuthController();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 380,
            height: 700,
            child: LyricPlayerPage(
              player: player,
              song: testSong,
              isPageVisible: true,
              auth: auth,
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    final bar = tester.widget<LyricBottomBar>(find.byType(LyricBottomBar));
    expect(bar.currentUserId, isNull);
    final button = tester.widget<PlayerCommentButton>(
      find.byType(PlayerCommentButton),
    );
    expect(button.currentUserId, isNull);
  });
}
