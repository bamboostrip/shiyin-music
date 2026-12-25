import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/models/search_extras.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/app_theme.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/artist_detail_page.dart';
import 'package:shiyin_music/ui/pages/playlist_detail_page.dart';
import 'package:shiyin_music/ui/pages/search_page.dart';
import 'package:shiyin_music/ui/widgets/app_section.dart';
import 'package:shiyin_music/ui/widgets/desktop_song_table_row.dart';

class _FakeSearchApi implements MusicApi, SearchSuggestRawSource {
  _FakeSearchApi();

  int defaultCalls = 0;
  final List<String> songCalls = [];
  final List<int> songPages = [];
  final List<String> suggestCalls = [];
  final List<String> rawSuggestCalls = [];
  final List<String> albumRawKeys = [];
  final List<int> albumRawPages = [];
  final List<String> complexKeywords = [];
  final List<int> complexPages = [];
  final List<String> mixedCalls = [];

  Future<Map<String, dynamic>> Function()? onDefault;
  Future<List<Song>> Function(String keywords, int page)? onSongs;
  Future<Object?> Function(String keywords)? onRawSuggest;
  Future<List<String>> Function(String keywords)? onSuggest;
  Future<Map<String, dynamic>> Function(String keywords, int page)? onComplex;
  Future<Map<String, dynamic>> Function(String keywords)? onMixed;
  Future<Map<String, dynamic>> Function(String keywords, int page)? onAlbumRaw;
  Future<List<SearchAlbumResult>> Function(String keywords, int page)? onAlbums;

  @override
  Future<List<SearchHotCategory>> searchHotKeywords() async => const [];

  @override
  Future<Map<String, dynamic>> searchDefault() async {
    defaultCalls++;
    final handler = onDefault;
    if (handler == null) return const {};
    return handler();
  }

  @override
  Future<List<String>> searchSuggest(String keywords) async {
    suggestCalls.add(keywords);
    final handler = onSuggest;
    if (handler == null) return const [];
    return handler(keywords);
  }

  @override
  Future<Object?> searchSuggestRaw(String keywords) async {
    rawSuggestCalls.add(keywords);
    final handler = onRawSuggest;
    if (handler == null) throw StateError('raw suggest not configured');
    return handler(keywords);
  }

  @override
  Future<List<Song>> searchSongs(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async {
    songCalls.add(keywords);
    songPages.add(page);
    final handler = onSongs;
    if (handler == null) return const [];
    return handler(keywords, page);
  }

  @override
  Future<List<SearchArtistResult>> searchArtists(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async => const [];

  @override
  Future<List<SearchAlbumResult>> searchAlbums(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final handler = onAlbums;
    if (handler == null) return const [];
    return handler(keywords, page);
  }

  @override
  Future<List<PlaylistSummary>> searchPlaylists(
    String keywords, {
    int page = 1,
  }) async => const [];

  @override
  Future<Map<String, dynamic>> searchAlbum(
    String keywords, {
    int page = 1,
  }) async {
    albumRawKeys.add(keywords);
    albumRawPages.add(page);
    final handler = onAlbumRaw;
    if (handler == null) throw StateError('album raw not configured');
    return handler(keywords, page);
  }

  @override
  Future<Map<String, dynamic>> searchAuthor(
    String keywords, {
    int page = 1,
  }) async =>
      throw StateError('author raw not configured');

  @override
  Future<Map<String, dynamic>> searchSpecial(
    String keywords, {
    int page = 1,
  }) async =>
      throw StateError('special raw not configured');

  @override
  Future<Map<String, dynamic>> searchMixed(String keyword) async {
    mixedCalls.add(keyword);
    final handler = onMixed;
    if (handler == null) throw StateError('mixed not configured');
    return handler(keyword);
  }

  @override
  Future<Map<String, dynamic>> searchComplex(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async {
    complexKeywords.add(keywords);
    complexPages.add(page);
    final handler = onComplex;
    if (handler == null) throw StateError('complex not configured');
    return handler(keywords, page);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  final List<Song> playedSongs = [];
  List<Song>? lastFallbackQueue;

  @override
  bool isPersonalFmActive = false;
  @override
  bool isLoadingPersonalFm = false;
  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;
  @override
  Song? get currentSong => null;
  @override
  bool get isPlaying => false;
  @override
  bool get isPreparing => false;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => Duration.zero;
  @override
  bool get searchPlayReplaceQueue => false;
  @override
  bool get showUnavailableSongs => false;
  @override
  List<Song> get queue => const [];
  @override
  DownloadController? get downloadController => null;
  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );

  @override
  Future<void> playSongKeepingQueue(
    Song song, {
    List<Song>? fallbackQueue,
    Duration? initialPosition,
  }) async {
    playedSongs.add(song);
    lastFallbackQueue = fallbackQueue;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeApiClient implements ApiClientInterface {
  _FakeApiClient(this.onGet);

  final Future<dynamic> Function(String path, Map<String, Object?> query) onGet;

  @override
  String? token;
  @override
  String? t1;
  @override
  String? sessionId;

  @override
  Future<dynamic> get(
    String path, [
    Map<String, Object?> query = const {},
  ]) => onGet(path, query);

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async => throw UnimplementedError();

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) => get(path, query);

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => post(path, query: query, body: body);

  @override
  void close() {}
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

Finder _sectionHeader(String title) => find.byWidgetPredicate(
  (widget) => widget is AppSectionHeader && widget.title == title,
);

void main() {
  late _FakeSearchApi api;
  late _FakePlayerController player;

  setUp(() {
    api = _FakeSearchApi();
    player = _FakePlayerController();
  });

  Future<void> pumpSearchPage(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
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
        home: SearchPage(
          api: api,
          auth: _FakeAuthController(),
          player: player,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> submitKeyword(WidgetTester tester, String keyword) async {
    await tester.enterText(find.byType(TextField), keyword);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> complexPageOne({Object? total = 60}) => {
    'status': 1,
    'error_code': 0,
    'total': total,
    'lists': [
      {
        'MixSongID': '1',
        'FileHash': 'hash-1',
        'OriSongName': '晴天',
        'SingerName': '周杰伦',
        'Duration': 269,
      },
      {
        'MixSongID': '2',
        'FileHash': 'hash-2',
        'OriSongName': '七里香',
        'SingerName': '周杰伦',
        'Duration': 299,
      },
    ],
    'authors': [
      {
        'author_id': '10',
        'author_name': '周杰伦',
        'sizable_avatar': 'http://img/a/{size}.jpg',
      },
    ],
    'albums': [
      {
        'albumid': '20',
        'albumname': '叶惠美',
        'singer': '周杰伦',
        'songcount': '11',
        'img': 'http://img/b/{size}.jpg',
      },
    ],
    'specials': [
      {
        'gid': 'gid-30',
        'specialname': '周杰伦精选',
        'nickname': '杰迷',
        'song_count': 50,
        'img': 'http://img/c/{size}.jpg',
      },
    ],
  };

  group('默认搜索词', () {
    testWidgets('加载成功时填充搜索框占位符', (tester) async {
      api.onDefault = () async => {
        'status': 1,
        'error_code': 0,
        'show_word': '周杰伦',
      };
      await pumpSearchPage(tester);

      expect(api.defaultCalls, 1);
      expect(find.text('搜索 周杰伦'), findsOneWidget);
      expect(find.text('搜索歌曲、歌手、专辑、歌单'), findsNothing);
    });

    testWidgets('失败信封/异常时静默回退原有占位文案', (tester) async {
      api.onDefault = () async => {
        'status': 0,
        'error_code': 1001,
        'error': '上游失败',
        'show_word': '不该展示',
      };
      await pumpSearchPage(tester);

      expect(find.text('搜索歌曲、歌手、专辑、歌单'), findsOneWidget);
      expect(find.text('搜索 不该展示'), findsNothing);

      // 异常路径同样静默回退
      api.onDefault = () async => throw StateError('network');
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpSearchPage(tester);

      expect(find.text('搜索歌曲、歌手、专辑、歌单'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('建议分组', () {
    testWidgets('按 LableName 分组展示，点击词条触发搜索', (tester) async {
      api.onRawSuggest = (keywords) async => [
        {
          'LableName': '',
          'RecordCount': 2,
          'RecordDatas': [
            {'HintInfo': '周杰伦'},
            {'HintInfo': '周杰伦 晴天'},
          ],
        },
        {
          'LableName': '专辑',
          'RecordDatas': [
            {'HintInfo': '周杰伦 叶惠美'},
          ],
        },
        {
          'LableName': 'MV',
          'RecordDatas': [
            {'HintInfo': '周杰伦 晴天 MV'},
          ],
        },
      ];
      api.onSongs = (keywords, page) async => [
        Song(
          id: 'id-$keywords',
          title: '结果-$keywords',
          artist: '周杰伦',
          hash: 'hash-$keywords',
          duration: const Duration(seconds: 100),
        ),
      ];

      await pumpSearchPage(tester);
      await tester.enterText(find.byType(TextField), '周杰伦');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      expect(api.rawSuggestCalls, ['周杰伦']);
      expect(api.suggestCalls, isEmpty, reason: '分组解析成功不应再回退扁平联想');
      expect(_sectionHeader('专辑'), findsOneWidget);
      expect(_sectionHeader('MV'), findsOneWidget);
      expect(find.text('周杰伦 晴天'), findsOneWidget);
      expect(find.text('周杰伦 叶惠美'), findsOneWidget);
      expect(find.text('周杰伦 晴天 MV'), findsOneWidget);
      // 首行「搜索 周杰伦」+ 去重后的 3 条建议（与输入词相同的 HintInfo 不重复占行）
      expect(find.byType(ListTile), findsNWidgets(4));

      await tester.tap(find.text('周杰伦 叶惠美'));
      await tester.pumpAndSettle();

      expect(api.songCalls, ['周杰伦 叶惠美']);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, '周杰伦 叶惠美');
      expect(find.text('结果-周杰伦 叶惠美'), findsOneWidget);
    });

    testWidgets('分组响应失败/空时回退既有扁平联想逻辑', (tester) async {
      api.onRawSuggest = (keywords) async => {
        'status': 0,
        'error_code': 9001,
        'error': '分组失败',
      };
      api.onSuggest = (keywords) async => ['$keywords 告白气球'];
      await pumpSearchPage(tester);

      await tester.enterText(find.byType(TextField), '周杰伦');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      expect(api.rawSuggestCalls, ['周杰伦']);
      expect(api.suggestCalls, ['周杰伦']);
      expect(find.text('周杰伦 告白气球'), findsOneWidget);
      expect(find.text('搜索 周杰伦'), findsOneWidget);
      expect(_sectionHeader('专辑'), findsNothing);
    });

    testWidgets('分组请求抛异常同样回退扁平联想', (tester) async {
      api.onRawSuggest = (keywords) async => throw StateError('raw broken');
      api.onSuggest = (keywords) async => ['$keywords 夜曲'];
      await pumpSearchPage(tester);

      await tester.enterText(find.byType(TextField), '周杰伦');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      expect(api.suggestCalls, ['周杰伦']);
      expect(find.text('周杰伦 夜曲'), findsOneWidget);
    });

    testWidgets('生产 MusicApi 实例自动按原始分组展示', (tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDesktopFormFactorOverride = false;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDesktopFormFactorOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final paths = <String>[];
      final realApi = MusicApi(
        _FakeApiClient((path, query) async {
          paths.add(path);
          if (path == '/search/suggest') {
            return [
              {
                'LableName': '',
                'RecordDatas': [
                  {'HintInfo': '周杰伦'},
                ],
              },
              {
                'LableName': '专辑',
                'RecordDatas': [
                  {'HintInfo': '周杰伦 叶惠美'},
                ],
              },
            ];
          }
          if (path == '/search/hot') return const <Object?>[];
          return const <String, Object?>{};
        }),
      );
      expect(realApi, isA<SearchSuggestRawSource>());

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: SearchPage(
            api: realApi,
            auth: _FakeAuthController(),
            player: player,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '周杰伦');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();

      expect(paths, contains('/search/suggest'));
      expect(_sectionHeader('专辑'), findsOneWidget);
      expect(find.text('周杰伦 叶惠美'), findsOneWidget);
      expect(find.text('搜索 周杰伦'), findsOneWidget);
    });

    testWidgets('连续输入防抖：只发最后一次联想请求', (tester) async {
      api.onSuggest = (keywords) async => ['$keywords 联想'];
      await pumpSearchPage(tester);

      await tester.enterText(find.byType(TextField), '周');
      await tester.pump(const Duration(milliseconds: 150));
      await tester.enterText(find.byType(TextField), '周杰');
      await tester.pump(const Duration(milliseconds: 150));
      await tester.enterText(find.byType(TextField), '周杰伦');
      await tester.pump(const Duration(milliseconds: 250));
      expect(api.rawSuggestCalls, isEmpty);
      expect(api.suggestCalls, isEmpty);

      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(api.rawSuggestCalls, ['周杰伦']);
      expect(api.suggestCalls, ['周杰伦']);
      expect(find.text('周杰伦 联想'), findsOneWidget);
    });

    testWidgets('同一关键词联想在途时重复触发不重复请求', (tester) async {
      final pending = Completer<List<String>>();
      api.onSuggest = (keywords) => pending.future;
      await pumpSearchPage(tester);

      await tester.enterText(find.byType(TextField), 'A');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(api.suggestCalls, ['A']);

      // 末尾加空格 trim 后仍是同一关键词：防抖再次触发应复用在途请求
      await tester.enterText(find.byType(TextField), 'A ');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(api.suggestCalls, ['A']);

      pending.complete(['A 晴天']);
      await tester.pumpAndSettle();
      expect(find.text('A 晴天'), findsOneWidget);
    });
  });

  group('综合搜索', () {
    testWidgets('展示单曲/歌手/专辑/歌单混合结果，翻页追加并沿用播放入口', (tester) async {
      api.onComplex = (keywords, page) async {
        if (page == 1) return complexPageOne();
        return {
          'status': 1,
          'error_code': 0,
          'total': 60,
          'lists': [
            {
              'MixSongID': '3',
              'FileHash': 'hash-3',
              'OriSongName': '夜曲',
              'SingerName': '周杰伦',
              'Duration': 226,
            },
          ],
        };
      };

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      expect(api.songCalls, ['周杰伦']);

      await tester.tap(find.text('综合'));
      await tester.pumpAndSettle();

      expect(api.complexKeywords, ['周杰伦']);
      expect(api.complexPages, [1]);
      expect(api.mixedCalls, isEmpty, reason: 'searchComplex 有结果时不应再请求 searchMixed');
      expect(_sectionHeader('单曲'), findsOneWidget);
      expect(_sectionHeader('歌手'), findsOneWidget);
      expect(_sectionHeader('专辑'), findsOneWidget);
      expect(_sectionHeader('歌单'), findsOneWidget);
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('七里香'), findsOneWidget);
      expect(find.text('叶惠美'), findsOneWidget);
      expect(find.text('周杰伦精选'), findsOneWidget);
      expect(find.text('加载更多'), findsOneWidget);

      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();

      expect(api.complexPages, [1, 2]);
      expect(find.text('夜曲'), findsOneWidget);
      expect(find.text('晴天'), findsOneWidget, reason: '翻页结果应追加而非替换');
      expect(find.text('加载更多'), findsNothing);

      await tester.tap(find.text('夜曲'));
      await tester.pumpAndSettle();
      expect(player.playedSongs.map((s) => s.title).toList(), ['夜曲']);
      expect(
        player.lastFallbackQueue?.map((s) => s.title).toList(),
        ['晴天', '七里香', '夜曲'],
        reason: '综合结果点歌以当前综合歌曲列表作为队列兜底',
      );
    });

    testWidgets('翻页失败保留已有结果，页脚点击重试后追加', (tester) async {
      var page2Attempts = 0;
      api.onComplex = (keywords, page) async {
        if (page == 1) {
          return {
            'status': 1,
            'error_code': 0,
            'total': 60,
            'lists': [
              {
                'MixSongID': '1',
                'FileHash': 'hash-1',
                'OriSongName': '第一页歌',
                'SingerName': '周杰伦',
              },
            ],
          };
        }
        page2Attempts++;
        if (page2Attempts == 1) {
          return {'status': 0, 'error_code': 5001, 'error': '翻页失败'};
        }
        return {
          'status': 1,
          'error_code': 0,
          'total': 60,
          'lists': [
            {
              'MixSongID': '2',
              'FileHash': 'hash-2',
              'OriSongName': '第二页歌',
              'SingerName': '周杰伦',
            },
          ],
        };
      };

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      await tester.tap(find.text('综合'));
      await tester.pumpAndSettle();

      expect(find.text('第一页歌'), findsOneWidget);
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();

      expect(page2Attempts, 1);
      expect(find.text('第一页歌'), findsOneWidget, reason: '翻页失败不得清空已有结果');
      expect(find.text('加载失败，点击重试'), findsOneWidget);

      await tester.tap(find.text('加载失败，点击重试'));
      await tester.pumpAndSettle();

      expect(page2Attempts, 2);
      expect(find.text('第二页歌'), findsOneWidget);
      expect(find.text('加载失败，点击重试'), findsNothing);
    });

    testWidgets('失败信封展示失败态与重试，重试成功恢复结果区', (tester) async {
      var complexAttempts = 0;
      api.onComplex = (keywords, page) async {
        complexAttempts++;
        if (complexAttempts == 1) {
          return {'status': 0, 'error_code': 5000, 'error': '上游繁忙'};
        }
        return {
          'status': 1,
          'error_code': 0,
          'total': 1,
          'lists': [
            {
              'MixSongID': '1',
              'FileHash': 'hash-1',
              'OriSongName': '晴天',
              'SingerName': '周杰伦',
            },
          ],
        };
      };
      api.onMixed = (keywords) async => {
        'status': 1,
        'error_code': 5000,
        'error': '也失败',
      };

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      await tester.tap(find.text('综合'));
      await tester.pumpAndSettle();

      expect(find.text('「周杰伦」搜索失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(api.mixedCalls, ['周杰伦'], reason: 'searchComplex 失败时尝试 searchMixed 兜底');

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();

      expect(complexAttempts, 2);
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('「周杰伦」搜索失败'), findsNothing);
    });

    testWidgets('complex 失败且 mixed 成功但为空时仍展示失败重试态', (tester) async {
      var complexAttempts = 0;
      api.onComplex = (keywords, page) async {
        complexAttempts++;
        if (complexAttempts == 1) throw StateError('complex down');
        return {
          'status': 1,
          'error_code': 0,
          'total': 1,
          'lists': [
            {
              'MixSongID': '1',
              'FileHash': 'hash-1',
              'OriSongName': '晴天',
              'SingerName': '周杰伦',
            },
          ],
        };
      };
      api.onMixed = (keywords) async => {
        'status': 1,
        'error_code': 0,
        'lists': [],
      };

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      await tester.tap(find.text('综合'));
      await tester.pumpAndSettle();

      expect(api.mixedCalls, ['周杰伦']);
      expect(find.text('「周杰伦」搜索失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(complexAttempts, 2);
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('「周杰伦」搜索失败'), findsNothing);
    });

    testWidgets('综合区歌手/专辑/歌单点击跳转详情页', (tester) async {
      api.onComplex = (keywords, page) async => complexPageOne(total: 1);
      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      await tester.tap(find.text('综合'));
      await tester.pumpAndSettle();

      final navigator = tester.state<NavigatorState>(find.byType(Navigator));

      // 歌手行：通过头像占位图标定位（歌曲/专辑/歌单行均无该图标）
      await tester.tap(find.byIcon(Icons.person_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(ArtistDetailPage), findsOneWidget);
      navigator.pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('叶惠美'));
      await tester.pumpAndSettle();
      expect(find.byType(PlaylistDetailPage), findsOneWidget);
      navigator.pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('周杰伦精选'));
      await tester.pumpAndSettle();
      expect(find.byType(PlaylistDetailPage), findsOneWidget);
      navigator.pop();
      await tester.pumpAndSettle();

      expect(find.text('周杰伦精选'), findsOneWidget);
    });

    testWidgets('searchComplex 不可用时回退 searchMixed 综合结果', (tester) async {
      api.onComplex = (keywords, page) async =>
          throw StateError('complex unavailable');
      api.onMixed = (keywords) async => {
        'status': 1,
        'error_code': 0,
        'lists': [
          {
            'MixSongID': '1',
            'FileHash': 'hash-1',
            'OriSongName': '混合结果歌',
            'SingerName': '周杰伦',
          },
        ],
        'albums': [
          {'albumid': '2', 'albumname': '混合专辑', 'singer': '周杰伦'},
        ],
      };

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      await tester.tap(find.text('综合'));
      await tester.pumpAndSettle();

      expect(api.mixedCalls, ['周杰伦']);
      expect(find.text('混合结果歌'), findsOneWidget);
      expect(find.text('混合专辑'), findsOneWidget);
      expect(find.text('加载更多'), findsNothing, reason: 'searchMixed 不支持翻页');
    });

    testWidgets('空结果展示空态', (tester) async {
      api.onComplex = (keywords, page) async => {
        'status': 1,
        'error_code': 0,
        'total': 0,
        'lists': [],
      };
      api.onMixed = (keywords) async => {
        'status': 1,
        'error_code': 0,
        'lists': [],
      };

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      await tester.tap(find.text('综合'));
      await tester.pumpAndSettle();

      expect(find.text('没有找到「周杰伦」相关内容'), findsOneWidget);
      expect(find.text('换个关键词试试'), findsOneWidget);
    });
  });

  group('分类搜索翻页', () {
    testWidgets('歌曲 tab 翻页追加并去重', (tester) async {
      api.onSongs = (keywords, page) async {
        if (page == 1) {
          return [
            for (var i = 1; i <= 30; i++)
              Song(
                id: 's$i',
                title: '歌曲$i',
                artist: '歌手',
                hash: 'hash-$i',
              ),
          ];
        }
        return [
          Song(id: 's30', title: '歌曲30', artist: '歌手', hash: 'hash-30'),
          Song(id: 's31', title: '歌曲31', artist: '歌手', hash: 'hash-31'),
        ];
      };

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      expect(find.text('歌曲1'), findsOneWidget);

      await tester.drag(find.byType(ListView), const Offset(0, -5000));
      await tester.pumpAndSettle();
      expect(find.text('加载更多'), findsOneWidget);

      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();

      expect(api.songPages, [1, 2]);
      expect(find.text('加载更多'), findsNothing);
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(find.text('歌曲31'), findsOneWidget);
      expect(find.text('歌曲30'), findsOneWidget, reason: '重复条目去重后只保留一条');
    });

    testWidgets('专辑 tab 使用 Raw searchAlbum 容错解析并翻页', (tester) async {
      api.onAlbumRaw = (keywords, page) async {
        final start = (page - 1) * 30 + 1;
        final count = page == 1 ? 30 : 2;
        return {
          'status': 1,
          'error_code': 0,
          'lists': [
            for (var i = start; i < start + count; i++)
              {
                'albumid': '$i',
                'albumname': '专辑$i',
                'singer': '歌手$i',
                'songcount': '${i + 1}',
                'img': 'http://img/$i/{size}.jpg',
              },
          ],
        };
      };

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      await tester.tap(find.text('专辑'));
      await tester.pumpAndSettle();

      expect(api.albumRawKeys, ['周杰伦']);
      expect(api.albumRawPages, [1]);
      expect(find.text('专辑1'), findsOneWidget);

      await tester.drag(find.byType(ListView), const Offset(0, -4000));
      await tester.pumpAndSettle();
      expect(find.text('加载更多'), findsOneWidget);

      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();

      expect(api.albumRawPages, [1, 2]);
      expect(find.text('加载更多'), findsNothing);
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(find.text('专辑32'), findsOneWidget);
    });

    testWidgets('真实 MusicApi + 裸数组响应：专辑 Raw 翻页第 1/2 页均加载', (tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDesktopFormFactorOverride = false;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDesktopFormFactorOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final requests = <(String, Map<String, Object?>)>[];
      final realApi = MusicApi(
        _FakeApiClient((path, query) async {
          requests.add((path, Map<String, Object?>.of(query)));
          if (path == '/search/album') {
            final page = query['page'];
            final start = page == 2 ? 31 : 1;
            final count = page == 2 ? 2 : 30;
            // 裸数组：/search/album 的 api.json 响应形态
            return [
              for (var i = start; i < start + count; i++)
                {
                  'albumid': '$i',
                  'albumname': 'Raw专辑$i',
                  'singer': '歌手$i',
                  'songcount': '${i + 1}',
                  'img': 'http://img/$i/{size}.jpg',
                },
            ];
          }
          if (path == '/search/hot') return const <Object?>[];
          if (path == '/search/suggest') return const <Object?>[];
          if (path == '/search') return const <Object?>[];
          if (path == '/search/default') return const <String, Object?>{};
          return const <String, Object?>{};
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: SearchPage(
            api: realApi,
            auth: _FakeAuthController(),
            player: player,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await submitKeyword(tester, '周杰伦');
      await tester.tap(find.text('专辑'));
      await tester.pumpAndSettle();

      expect(find.text('Raw专辑1'), findsOneWidget);
      final page1Requests = requests
          .where((entry) => entry.$1 == '/search/album')
          .toList();
      expect(page1Requests, hasLength(1));
      expect(page1Requests.single.$2['page'], 1);

      await tester.drag(find.byType(ListView), const Offset(0, -4000));
      await tester.pumpAndSettle();
      expect(find.text('加载更多'), findsOneWidget);

      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();

      final albumRequests = requests
          .where((entry) => entry.$1 == '/search/album')
          .toList();
      expect(albumRequests, hasLength(2));
      expect(albumRequests.map((entry) => entry.$2['page']).toList(), [1, 2]);
      // 第 2 页必须命中 Raw（裸数组包装），不得回退到类型化 /search?type=album
      expect(
        requests.where(
          (entry) => entry.$1 == '/search' && entry.$2['type'] == 'album',
        ),
        isEmpty,
      );
      expect(find.text('加载更多'), findsNothing);
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(find.text('Raw专辑32'), findsOneWidget);
    });

    testWidgets('Raw 分类接口不可用时回退既有类型化搜索', (tester) async {
      api.onAlbumRaw = (keywords, page) async => throw StateError('raw unavailable');
      api.onAlbums = (keywords, page) async => const [
        SearchAlbumResult(
          albumId: 'legacy-1',
          albumName: '回退专辑',
          artistName: '周杰伦',
        ),
      ];

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      await tester.tap(find.text('专辑'));
      await tester.pumpAndSettle();

      expect(api.albumRawKeys, ['周杰伦']);
      expect(find.text('回退专辑'), findsOneWidget);
    });

    testWidgets('Raw 分类返回失败信封时展示失败态而非回退/空态', (tester) async {
      api.onAlbumRaw = (keywords, page) async => {
        'status': 0,
        'error_code': 5000,
        'error': '上游失败',
      };
      api.onAlbums = (keywords, page) async => const [
        SearchAlbumResult(
          albumId: 'legacy-1',
          albumName: '不该回退的专辑',
          artistName: '周杰伦',
        ),
      ];

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      await tester.tap(find.text('专辑'));
      await tester.pumpAndSettle();

      expect(api.albumRawPages, [1]);
      expect(find.text('「周杰伦」搜索失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('不该回退的专辑'), findsNothing);
    });
  });

  group('代际守卫', () {
    testWidgets('改关键词后旧搜索响应不覆盖新结果', (tester) async {
      final slow = Completer<List<Song>>();
      api.onSongs = (keywords, page) async {
        if (keywords == '慢词') return slow.future;
        return [
          Song(id: 'fast', title: '快结果', artist: '歌手', hash: 'fast'),
        ];
      };

      await pumpSearchPage(tester);
      await tester.enterText(find.byType(TextField), '慢词');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(api.songCalls, ['慢词']);

      await tester.enterText(find.byType(TextField), '快词');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('快结果'), findsOneWidget);

      slow.complete([
        Song(id: 'slow', title: '慢结果', artist: '歌手', hash: 'slow'),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('快结果'), findsOneWidget);
      expect(find.text('慢结果'), findsNothing);
    });

    testWidgets('切 tab 后旧类型响应不串入当前结果', (tester) async {
      final slowComplex = Completer<Map<String, dynamic>>();
      api.onSongs = (keywords, page) async => [
        Song(id: 'song', title: '歌曲结果', artist: '歌手', hash: 'song-hash'),
      ];
      api.onComplex = (keywords, page) => slowComplex.future;

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      expect(find.text('歌曲结果'), findsOneWidget);

      await tester.tap(find.text('综合'));
      await tester.pump();
      expect(api.complexKeywords, ['周杰伦']);

      // 综合请求未返回时切回歌曲 tab
      await tester.tap(find.text('歌曲'));
      await tester.pumpAndSettle();
      expect(find.text('歌曲结果'), findsOneWidget);

      slowComplex.complete({
        'status': 1,
        'error_code': 0,
        'lists': [
          {
            'MixSongID': '9',
            'FileHash': 'hash-9',
            'OriSongName': '综合旧结果',
            'SingerName': '周杰伦',
          },
        ],
      });
      await tester.pumpAndSettle();

      expect(find.text('歌曲结果'), findsOneWidget);
      expect(find.text('综合旧结果'), findsNothing);
    });

    testWidgets('翻页在途时切词：旧翻页响应不追加到新结果', (tester) async {
      final slowPage2 = Completer<List<Song>>();
      api.onSongs = (keywords, page) async {
        if (keywords == '旧词') {
          if (page == 1) {
            return [
              for (var i = 1; i <= 30; i++)
                Song(
                  id: 'old-$i',
                  title: '旧歌$i',
                  artist: '歌手',
                  hash: 'old-$i',
                ),
            ];
          }
          return slowPage2.future;
        }
        return [Song(id: 'new-1', title: '新结果歌', artist: '歌手', hash: 'new-1')];
      };

      await pumpSearchPage(tester);
      await submitKeyword(tester, '旧词');
      await tester.drag(find.byType(ListView), const Offset(0, -5000));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加载更多'));
      await tester.pump();
      expect(api.songPages, [1, 2]);

      await tester.enterText(find.byType(TextField), '新词');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('新结果歌'), findsOneWidget);

      slowPage2.complete([
        Song(id: 'old-31', title: '旧翻页歌', artist: '歌手', hash: 'old-31'),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('新结果歌'), findsOneWidget);
      expect(find.text('旧翻页歌'), findsNothing);
      expect(find.text('旧歌1'), findsNothing);
    });

    testWidgets('翻页在途时切 tab：旧翻页响应不串入新 tab', (tester) async {
      final slowSongPage2 = Completer<List<Song>>();
      api.onSongs = (keywords, page) async {
        if (page == 1) {
          return [
            for (var i = 1; i <= 30; i++)
              Song(
                id: 's-$i',
                title: '歌曲$i',
                artist: '歌手',
                hash: 's-$i',
              ),
          ];
        }
        return slowSongPage2.future;
      };
      api.onAlbumRaw = (keywords, page) async => {
        'status': 1,
        'error_code': 0,
        'lists': [
          {'albumid': 'a1', 'albumname': '专辑结果', 'singer': '周杰伦'},
        ],
      };

      await pumpSearchPage(tester);
      await submitKeyword(tester, '周杰伦');
      await tester.drag(find.byType(ListView), const Offset(0, -5000));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加载更多'));
      await tester.pump();
      expect(api.songPages, [1, 2]);

      await tester.tap(find.text('专辑'));
      await tester.pumpAndSettle();
      expect(find.text('专辑结果'), findsOneWidget);

      slowSongPage2.complete([
        Song(id: 's-31', title: '旧翻页歌曲', artist: '歌手', hash: 's-31'),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('专辑结果'), findsOneWidget);
      expect(find.text('旧翻页歌曲'), findsNothing);
    });
  });

  group('桌面形态', () {
    testWidgets('综合结果使用桌面表格行，双击播放', (tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDesktopFormFactorOverride = true;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDesktopFormFactorOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      api.onComplex = (keywords, page) async => complexPageOne(total: 1);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: SearchPage(
            api: api,
            auth: _FakeAuthController(),
            player: player,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '周杰伦');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(find.text('综合'));
      await tester.pumpAndSettle();

      expect(find.byType(DesktopSongTableHeader), findsOneWidget);
      expect(find.byType(DesktopSongTableRow), findsNWidgets(2));
      expect(find.text('叶惠美'), findsOneWidget);
      expect(find.text('周杰伦精选'), findsOneWidget);

      final rowTopLeft = tester.getTopLeft(
        find.byType(DesktopSongTableRow).first,
      );
      await tester.tapAt(rowTopLeft + const Offset(100, 22));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(rowTopLeft + const Offset(100, 22));
      await tester.pumpAndSettle();

      expect(player.playedSongs.map((s) => s.title).toList(), ['晴天']);
    });
  });
}
