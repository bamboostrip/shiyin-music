import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/app_theme.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/artist_list_page.dart';
import 'package:shiyin_music/ui/pages/search_page.dart';

class _FakeSearchApi implements MusicApi {
  final List<int> artistListHotSizes = [];

  @override
  Future<Map<String, dynamic>> searchDefault() async => const {};

  @override
  Future<List<SearchHotCategory>> searchHotKeywords() async => const [];

  @override
  Future<List<String>> searchSuggest(String keywords) async => const [];

  @override
  Future<Map<String, dynamic>> searchComplex(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async => const {'status': 1, 'lists': []};

  @override
  Future<Map<String, dynamic>> searchMixed(String keyword) async => const {
    'status': 1,
  };

  @override
  Future<List<Song>> searchSongs(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async => const [];

  @override
  Future<Map<String, dynamic>> searchAuthor(
    String keywords, {
    int page = 1,
  }) async => throw StateError('author raw not configured');

  @override
  Future<List<SearchArtistResult>> searchArtists(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async => const [
    SearchArtistResult(id: '3520', name: '周杰伦', songCount: 12),
  ];

  @override
  Future<Map<String, dynamic>> artistLists({
    int musician = 0,
    int sexType = 0,
    int type = 0,
    int hotSize = 30,
  }) async {
    artistListHotSizes.add(hotSize);
    return {
      'info': [
        {'singerid': '3520', 'singername': '周杰伦', 'song_count': '12'},
      ],
      'total': 1,
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  @override
  Song? currentSong;

  @override
  bool isPlaying = false;

  @override
  bool isPreparing = false;

  @override
  Duration position = Duration.zero;

  @override
  Duration duration = Duration.zero;

  @override
  String? errorMessage;

  @override
  List<Song> queue = [];

  @override
  DownloadController? downloadController;

  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool get isLoggedIn => false;

  @override
  bool isLiked(Song song) => false;

  @override
  PlaylistSummary? findUserPlaylist(PlaylistSummary playlist) => null;

  @override
  bool isPlaylistInLibrary(PlaylistSummary playlist) => false;

  @override
  bool canEditPlaylist(PlaylistSummary playlist) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakeSearchApi api;
  late _FakePlayerController player;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = _FakeSearchApi();
    player = _FakePlayerController();
  });

  Future<void> pumpSearchPage(WidgetTester tester) async {
    debugDesktopFormFactorOverride = false;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      debugDesktopFormFactorOverride = null;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: SearchPage(api: api, auth: _FakeAuthController(), player: player),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> submitKeyword(WidgetTester tester, String keyword) async {
    await tester.enterText(find.byType(TextField), keyword);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  group('搜索页歌手 tab 的歌手分类入口', () {
    testWidgets('仅歌手 tab 顶部展示入口，点击可进入 ArtistListPage 并加载歌手列表', (tester) async {
      await pumpSearchPage(tester);
      final entry = find.byKey(const ValueKey('artist-list-entry'));
      expect(entry, findsNothing);

      await submitKeyword(tester, '周杰伦');
      expect(entry, findsNothing);

      // 切到歌手 tab：顶部入口出现，既有歌手搜索结果仍展示。
      await tester.tap(find.text('歌手'));
      await tester.pumpAndSettle();
      expect(entry, findsOneWidget);
      expect(find.text('歌手分类 · 全部歌手'), findsOneWidget);
      expect(find.text('12 首歌曲'), findsOneWidget);

      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(ArtistListPage), findsOneWidget);
      expect(find.text('歌手分类'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('artist-list-card-3520')),
        findsOneWidget,
      );
      expect(api.artistListHotSizes, [30]);
    });

    testWidgets('清空查询后仍停留在歌手 tab 时入口保持可见并可打开歌手列表', (tester) async {
      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      final entry = find.byKey(const ValueKey('artist-list-entry'));

      await tester.tap(find.text('歌手'));
      await tester.pumpAndSettle();
      expect(entry, findsOneWidget);

      // 清空输入框（空/非空边界复位 _searched 并清空结果），当前 tab 仍是歌手。
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(entry, findsOneWidget);
      expect(find.text('歌手分类 · 全部歌手'), findsOneWidget);

      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(ArtistListPage), findsOneWidget);
      expect(api.artistListHotSizes, [30]);
    });
    testWidgets('切回单曲 tab 后入口隐藏，再切回歌手 tab 重新出现', (tester) async {
      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      final entry = find.byKey(const ValueKey('artist-list-entry'));

      await tester.tap(find.text('歌手'));
      await tester.pumpAndSettle();
      expect(entry, findsOneWidget);

      await tester.tap(find.text('歌曲'));
      await tester.pumpAndSettle();
      expect(entry, findsNothing);

      await tester.tap(find.text('歌手'));
      await tester.pumpAndSettle();
      expect(entry, findsOneWidget);
    });
  });
}
