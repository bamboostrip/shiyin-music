import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/playlist_detail_page.dart';
import 'package:shiyin_music/ui/pages/playlist_square_page.dart';
import 'package:shiyin_music/ui/pages/recommended_playlists_page.dart';
import 'package:shiyin_music/ui/pages/sheet_collection_page.dart';
import 'package:shiyin_music/ui/pages/sheet_detail_page.dart';
import 'package:shiyin_music/ui/widgets/playlist_extras_cards.dart';

class _FakeApi extends Fake implements MusicApi {
  Future<Map<String, dynamic>> Function()? onPlaylistTags;
  Future<List<PlaylistSummary>> Function(int categoryId, int page)?
      onRecommended;
  Future<Map<String, dynamic>> Function(int page, int pageSize)?
      onPlaylistEffect;
  Future<Map<String, dynamic>> Function(int position)? onSheetCollection;
  Future<Map<String, dynamic>> Function(int opernType)? onSheetHot;
  Future<Map<String, dynamic>> Function(String id, int page)?
      onSheetCollectionDetail;
  Future<Map<String, dynamic>> Function(String id, String? source)?
      onSheetDetail;

  final List<Map<String, Object?>> recommendedCalls = [];
  final List<Map<String, int>> effectCalls = [];
  final List<int> collectionPositions = [];
  final List<int> hotTypes = [];
  final List<Map<String, Object?>> collectionDetailCalls = [];
  final List<Map<String, Object?>> sheetDetailCalls = [];
  int tagCalls = 0;

  @override
  Future<Map<String, dynamic>> playlistTags() async {
    tagCalls++;
    final handler = onPlaylistTags;
    if (handler != null) return handler();
    return {
      'data': [
        {
          'tag_id': '5',
          'tag_name': '场景',
          'son': [
            {'tag_id': '587', 'tag_name': '学习'},
            {'tag_id': '660', 'tag_name': '工作'},
          ],
        },
        {
          'tag_id': '8',
          'tag_name': '风格',
          'son': [
            {'tag_id': '9', 'tag_name': '流行'},
          ],
        },
      ],
    };
  }

  @override
  Future<List<PlaylistSummary>> recommendedPlaylists({
    int categoryId = 0,
    int page = 1,
  }) async {
    recommendedCalls.add({'categoryId': categoryId, 'page': page});
    final handler = onRecommended;
    if (handler != null) return handler(categoryId, page);
    return const [];
  }

  @override
  Future<Map<String, dynamic>> playlistEffect({
    int page = 1,
    int pageSize = 30,
  }) async {
    effectCalls.add({'page': page, 'pageSize': pageSize});
    final handler = onPlaylistEffect;
    if (handler != null) return handler(page, pageSize);
    return {'has_next': 0, 'total': 0, 'info': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> sheetCollection({int position = 2}) async {
    collectionPositions.add(position);
    final handler = onSheetCollection;
    if (handler != null) return handler(position);
    return {
      'good_selection': {'list': <dynamic>[]},
    };
  }

  @override
  Future<Map<String, dynamic>> sheetHot({int opernType = 1}) async {
    hotTypes.add(opernType);
    final handler = onSheetHot;
    if (handler != null) return handler(opernType);
    return {'list': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> sheetCollectionDetail(
    String collectionId, {
    int page = 1,
  }) async {
    collectionDetailCalls.add({'id': collectionId, 'page': page});
    final handler = onSheetCollectionDetail;
    if (handler != null) return handler(collectionId, page);
    return {
      'name': '宝藏推荐谱单',
      'total': 2,
      'song_list': [
        {
          'song_name': '夜空中最亮的星',
          'hash': 'HASH1',
          'album_audio_id': 32054655,
          'author': '逃跑计划',
        },
        {
          'song_name': '南山南',
          'hash': 'HASH2',
          'album_audio_id': 32145284,
          'author': '马頔',
        },
      ],
      'opern_list': <dynamic>[],
    };
  }

  @override
  Future<Map<String, dynamic>> sheetDetail(String id, {String? source}) async {
    sheetDetailCalls.add({'id': id, 'source': source});
    final handler = onSheetDetail;
    if (handler != null) return handler(id, source);
    return {
      'id': id,
      'opern_name': '一路生花',
      'opern_author': '温奕心',
      'opern_type': 1,
      'source': source ?? '2',
      'song': {
        'songname': '一路生花',
        'author_name': '温奕心',
        'hash': 'HASH_SHEET',
        'album_audio_id': 317568292,
      },
    };
  }

  // PlaylistDetailPage 进入后所需最小桩，避免未实现方法抛错。
  @override
  Future<PlaylistSummary> playlistInfo(String id) async {
    return PlaylistSummary(id: id, title: '歌单详情', sourceGlobalId: id);
  }

  @override
  Future<SongPage> playlistSongPage(
    String id, {
    int page = 1,
    int pageSize = 80,
    bool includeShieldedMeta = false,
    String? listId,
  }) async {
    return const SongPage(songs: [], rawItemCount: 0, allSongs: []);
  }

  @override
  Future<List<PlaylistSummary>> similarPlaylists(String ids) async => const [];
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  @override
  bool showUnavailableSongs = false;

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

  Song? lastPlayedSong;
  List<Song>? lastQueue;

  @override
  Future<void> playSong(
    Song song, {
    List<Song>? queue,
    bool isRetry = false,
    Duration? initialPosition,
    bool preserveClimax = false,
    bool preservePersonalFmSession = false,
    bool userInitiated = true,
    int? expectedIntent,
  }) async {
    lastPlayedSong = song;
    lastQueue = queue;
    this.queue = queue ?? [song];
    currentSong = song;
    isPlaying = true;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLoggedIn = false;

  @override
  String? currentUserId;

  @override
  int identityRevision = 0;

  @override
  bool isLiked(Song song) => false;

  @override
  PlaylistSummary? findUserPlaylist(PlaylistSummary playlist) => null;

  @override
  bool isPlaylistInLibrary(PlaylistSummary playlist) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingObserver extends NavigatorObserver {
  final List<Route<dynamic>> pushed = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route.settings.name != '/') pushed.add(route);
    super.didPush(route, previousRoute);
  }
}

PlaylistSummary _pl(String id, String title, {int? songCount}) =>
    PlaylistSummary(id: id, title: title, songCount: songCount);

Map<String, dynamic> _effectItem({
  required String id,
  required String title,
  List<String> tags = const ['流行', '通勤'],
  int count = 104,
  String creator = '海月',
  int heat = 13700789,
}) => {
  'list_create_listid': 591,
  'source': 1,
  'intro': '精选音效歌单简介',
  'list_create_userid': 2129562164,
  'musiclib_tags': [
    for (final tag in tags) {'tag_name': tag},
  ],
  'name': title,
  'count': count,
  'pic': 'http://c1.kgimg.com/custom/{size}/a.jpg',
  'list_create_username': creator,
  'global_collection_id': id,
  'heat': heat,
  'type': 0,
};

Map<String, dynamic> _hotItem({
  String id = '1575308687008997376',
  String name = '一路生花',
  String author = '温奕心',
  int opemType = 1,
  int source = 2,
  int viewNum = 373836,
}) => {
  'opern_id': id,
  'opern_name': name,
  'opern_author': author,
  'opern_type': opemType,
  'source': source,
  'view_num': viewNum,
  'song_name': name,
  'album_audio_id': 317568292,
  'opern_cover': 'http://imge.kugou.com/stdmusic/{size}/a.jpg',
};

void _usePhoneSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(430, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _hostSquare(_FakeApi api, _FakePlayerController player, _FakeAuthController auth, {List<NavigatorObserver> observers = const []}) {
  return MaterialApp(
    navigatorObservers: observers,
    home: PlaylistSquarePage(api: api, auth: auth, player: player),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeApi api;
  late _FakePlayerController player;
  late _FakeAuthController auth;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThemeController();
    debugDesktopFormFactorOverride = false;
    api = _FakeApi();
    player = _FakePlayerController();
    auth = _FakeAuthController();
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  testWidgets('标签加载、切换标签筛选、选中态与重复点击防抖', (tester) async {
    _usePhoneSurface(tester);
    api.onRecommended = (categoryId, page) async {
      if (categoryId == 0) return [_pl('pl_all_a', '热门歌单A'), _pl('pl_all_b', '热门歌单B')];
      if (categoryId == 587) return [_pl('pl_study', '学习歌单X')];
      if (categoryId == 9) return [_pl('pl_pop', '流行歌单Y')];
      return const [];
    };

    await tester.pumpWidget(_hostSquare(api, player, auth));
    await tester.pumpAndSettle();

    expect(find.text('歌单广场 · 曲谱'), findsOneWidget);
    expect(find.text('热门歌单A'), findsOneWidget);
    expect(find.text('学习'), findsOneWidget);
    expect(find.text('工作'), findsOneWidget);
    expect(find.text('流行'), findsNothing);
    expect(api.recommendedCalls, [
      {'categoryId': 0, 'page': 1},
    ]);
    final allChip = tester.widget<PlaylistExtrasChoiceChip>(
      find.byKey(const ValueKey('playlist-tag-all')),
    );
    expect(allChip.selected, isTrue);

    // 选中「学习」→ categoryId=587 真正筛选。
    await tester.tap(find.byKey(const ValueKey('playlist-tag-587')));
    await tester.pumpAndSettle();
    expect(find.text('学习歌单X'), findsOneWidget);
    expect(find.text('热门歌单A'), findsNothing);
    expect(api.recommendedCalls.last, {'categoryId': 587, 'page': 1});
    final studyChip = tester.widget<PlaylistExtrasChoiceChip>(
      find.byKey(const ValueKey('playlist-tag-587')),
    );
    expect(studyChip.selected, isTrue);

    // 重复点击同一个标签不产生新请求。
    final callsBefore = api.recommendedCalls.length;
    await tester.tap(find.byKey(const ValueKey('playlist-tag-587')));
    await tester.pumpAndSettle();
    expect(api.recommendedCalls.length, callsBefore);

    // 切回「全部」→ categoryId=0。
    await tester.tap(find.byKey(const ValueKey('playlist-tag-all')));
    await tester.pumpAndSettle();
    expect(find.text('热门歌单A'), findsOneWidget);
    expect(api.recommendedCalls.last, {'categoryId': 0, 'page': 1});

    // 切换分组显示另一组标签，再选「流行」→ categoryId=9。
    await tester.tap(find.byKey(const ValueKey('tag-group-1')));
    await tester.pumpAndSettle();
    expect(find.text('流行'), findsOneWidget);
    expect(find.text('学习'), findsNothing);
    expect(api.recommendedCalls.length, callsBefore + 1);
    await tester.tap(find.byKey(const ValueKey('playlist-tag-9')));
    await tester.pumpAndSettle();
    expect(find.text('流行歌单Y'), findsOneWidget);
    expect(api.recommendedCalls.last, {'categoryId': 9, 'page': 1});
  });

  testWidgets('切换标签重置分页并丢弃旧请求响应', (tester) async {
    _usePhoneSurface(tester);
    final allCompleter = Completer<List<PlaylistSummary>>();
    final learnCompleter = Completer<List<PlaylistSummary>>();
    api.onRecommended = (categoryId, page) {
      if (categoryId == 0) return allCompleter.future;
      return learnCompleter.future;
    };

    await tester.pumpWidget(_hostSquare(api, player, auth));
    await tester.pump();
    await tester.pump();
    // 默认推荐仍在加载，但标签已就绪。
    expect(find.byKey(const ValueKey('playlist-tag-587')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('playlist-tag-587')));
    await tester.pump();
    expect(api.recommendedCalls, [
      {'categoryId': 0, 'page': 1},
      {'categoryId': 587, 'page': 1},
    ]);

    // 旧请求先返回：必须被丢弃，不能渲染到新标签下。
    allCompleter.complete([_pl('pl_stale', '旧标签歌单')]);
    await tester.pump();
    await tester.pump();
    expect(find.text('旧标签歌单'), findsNothing);

    learnCompleter.complete([_pl('pl_study', '学习歌单X')]);
    await tester.pumpAndSettle();
    expect(find.text('学习歌单X'), findsOneWidget);
    expect(find.text('旧标签歌单'), findsNothing);
  });

  testWidgets('分页加载更多在切换标签时重置且旧分页响应被丢弃', (tester) async {
    _usePhoneSurface(tester);
    final page2Completer = Completer<List<PlaylistSummary>>();
    final learnCompleter = Completer<List<PlaylistSummary>>();
    api.onRecommended = (categoryId, page) {
      if (categoryId == 0 && page == 1) {
        return Future.value([_pl('pl_all_a', '热门歌单A')]);
      }
      if (categoryId == 0 && page == 2) return page2Completer.future;
      if (categoryId == 587 && page == 1) return learnCompleter.future;
      return Future.value(const <PlaylistSummary>[]);
    };

    await tester.pumpWidget(_hostSquare(api, player, auth));
    await tester.pumpAndSettle();
    expect(find.text('热门歌单A'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('playlist-tag-load-more')));
    await tester.pump();
    expect(api.recommendedCalls.last, {'categoryId': 0, 'page': 2});

    // 分页请求在途时切换标签。
    await tester.tap(find.byKey(const ValueKey('playlist-tag-587')));
    await tester.pump();
    expect(api.recommendedCalls.last, {'categoryId': 587, 'page': 1});

    // 旧的分页响应后到，必须丢弃。
    page2Completer.complete([_pl('pl_old_page2', '旧分页歌单')]);
    await tester.pump();
    await tester.pump();
    expect(find.text('旧分页歌单'), findsNothing);

    learnCompleter.complete([_pl('pl_study', '学习歌单X')]);
    await tester.pumpAndSettle();
    expect(find.text('学习歌单X'), findsOneWidget);
    expect(find.text('热门歌单A'), findsNothing);
    expect(find.text('旧分页歌单'), findsNothing);
  });

  testWidgets('标签失败/空态可重试，且默认歌单列表仍可用', (tester) async {
    _usePhoneSurface(tester);
    var failTags = true;
    api.onPlaylistTags = () async {
      if (failTags) {
        return {
          'status': 0,
          'errcode': 40001,
          'error': '标签服务异常',
          'data': <String, dynamic>{},
        };
      }
      return {
        'data': [
          {
            'tag_id': '5',
            'tag_name': '场景',
            'son': [
              {'tag_id': '587', 'tag_name': '学习'},
            ],
          },
        ],
      };
    };
    api.onRecommended = (categoryId, page) async => [_pl('pl_all_a', '热门歌单A')];

    await tester.pumpWidget(_hostSquare(api, player, auth));
    await tester.pumpAndSettle();
    expect(find.text('歌单标签加载失败'), findsOneWidget);
    expect(find.text('热门歌单A'), findsOneWidget);

    failTags = false;
    await tester.tap(find.byKey(const ValueKey('playlist-tags-retry')));
    await tester.pumpAndSettle();
    expect(find.text('歌单标签加载失败'), findsNothing);
    expect(find.byKey(const ValueKey('playlist-tag-587')), findsOneWidget);

    // 标签为空：显示空态 + 刷新标签按钮。
    api.onPlaylistTags = () async => {'data': <dynamic>[]};
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(_hostSquare(api, player, auth));
    await tester.pumpAndSettle();
    expect(find.text('暂无歌单标签'), findsOneWidget);
    final callsBefore = api.tagCalls;
    await tester.tap(find.byKey(const ValueKey('playlist-tags-empty-retry')));
    await tester.pumpAndSettle();
    expect(api.tagCalls, callsBefore + 1);
  });

  testWidgets('筛选列表失败重试与空态重试', (tester) async {
    _usePhoneSurface(tester);
    var shouldFail = true;
    api.onRecommended = (categoryId, page) async {
      if (shouldFail) throw Exception('boom');
      return [_pl('pl_all_a', '热门歌单A')];
    };

    await tester.pumpWidget(_hostSquare(api, player, auth));
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);

    shouldFail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('热门歌单A'), findsOneWidget);

    // 空态重试：切到「学习」返回空。
    api.onRecommended = (categoryId, page) async {
      if (categoryId == 587) return const [];
      return [_pl('pl_all_a', '热门歌单A')];
    };
    await tester.tap(find.byKey(const ValueKey('playlist-tag-587')));
    await tester.pumpAndSettle();
    expect(find.text('「学习」下暂时没有歌单'), findsOneWidget);
    expect(find.byKey(const ValueKey('playlist-tag-empty-retry')), findsOneWidget);
    var retryCount = 0;
    api.onRecommended = (categoryId, page) async {
      retryCount++;
      return [_pl('pl_study', '学习歌单X')];
    };
    await tester.tap(find.byKey(const ValueKey('playlist-tag-empty-retry')));
    await tester.pumpAndSettle();
    expect(retryCount, 1);
    expect(find.text('学习歌单X'), findsOneWidget);
  });

  testWidgets('音效歌单分页加载更多、失败重试与进入歌单详情', (tester) async {
    _usePhoneSurface(tester);
    final observer = _RecordingObserver();
    var failMore = true;
    api.onPlaylistEffect = (page, pageSize) async {
      if (page == 1) {
        return {
          'has_next': 1,
          'total': 2,
          'info': [
            _effectItem(id: 'collection_1', title: '音效歌单一'),
          ],
        };
      }
      if (failMore) throw Exception('boom');
      return {
        'has_next': 0,
        'total': 2,
        'info': [
          _effectItem(
            id: 'collection_2',
            title: '音效歌单二',
            tags: ['古风'],
            count: 88,
            creator: '木偶戏',
          ),
        ],
      };
    };

    await tester.pumpWidget(
      _hostSquare(api, player, auth, observers: [observer]),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('音效歌单'));
    await tester.pumpAndSettle();

    expect(find.text('共 2 个音效歌单 · 按音效场景精选编排'), findsOneWidget);
    expect(find.text('音效歌单一'), findsOneWidget);
    expect(find.text('流行'), findsOneWidget);
    expect(find.text('通勤'), findsOneWidget);
    expect(find.text('104 首歌曲 · 海月 · 1370.1万 播放'), findsOneWidget);
    expect(api.effectCalls, [
      {'page': 1, 'pageSize': 30},
    ]);

    // 加载更多失败：保留已有条目，显示重试。
    await tester.tap(find.byKey(const ValueKey('effect-load-more')));
    await tester.pumpAndSettle();
    expect(find.text('音效歌单一'), findsOneWidget);
    expect(find.text('加载更多失败'), findsOneWidget);
    expect(find.byKey(const ValueKey('effect-load-more-retry')), findsOneWidget);

    failMore = false;
    await tester.tap(find.byKey(const ValueKey('effect-load-more-retry')));
    await tester.pumpAndSettle();
    expect(find.text('音效歌单二'), findsOneWidget);
    expect(find.text('古风'), findsOneWidget);
    expect(find.text('没有更多音效歌单了'), findsOneWidget);
    expect(api.effectCalls.map((c) => c['page']).toList(), [1, 2, 2]);

    // 重复点击只进入一次歌单详情。
    final card = find.byKey(const ValueKey('effect-playlist-collection_1'));
    await tester.tap(card);
    await tester.tap(card, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(observer.pushed, hasLength(1));
    expect(find.byType(PlaylistDetailPage), findsOneWidget);
    expect(find.text('歌单详情'), findsWidgets);
  });

  testWidgets('音效歌单失败信封与空态重试', (tester) async {
    _usePhoneSurface(tester);
    var fail = true;
    var empty = false;
    api.onPlaylistEffect = (page, pageSize) async {
      if (fail) {
        return {
          'status': 0,
          'error_code': 50002,
          'error': '音效歌单暂不可用',
          'data': <String, dynamic>{},
        };
      }
      if (empty) return {'has_next': 0, 'total': 0, 'info': <dynamic>[]};
      return {
        'has_next': 0,
        'info': [_effectItem(id: 'collection_1', title: '音效歌单一')],
      };
    };

    await tester.pumpWidget(_hostSquare(api, player, auth));
    await tester.pumpAndSettle();
    await tester.tap(find.text('音效歌单'));
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);

    fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('音效歌单一'), findsOneWidget);

    empty = true;
    await tester.tap(find.byTooltip('刷新音效歌单'));
    await tester.pumpAndSettle();
    expect(find.text('暂时没有音效歌单'), findsOneWidget);
    expect(find.byKey(const ValueKey('effect-empty-retry')), findsOneWidget);
    var retryCalls = 0;
    api.onPlaylistEffect = (page, pageSize) async {
      retryCalls++;
      return {
        'has_next': 0,
        'info': [_effectItem(id: 'collection_1', title: '音效歌单一')],
      };
    };
    await tester.tap(find.byKey(const ValueKey('effect-empty-retry')));
    await tester.pumpAndSettle();
    expect(retryCalls, 1);
    expect(find.text('音效歌单一'), findsOneWidget);
  });

  testWidgets('曲谱合集列表、失败重试、空态与进入合集详情', (tester) async {
    _usePhoneSurface(tester);
    final observer = _RecordingObserver();
    var fail = true;
    api.onSheetCollection = (position) async {
      if (fail) {
        return {
          'status': 0,
          'errcode': 50001,
          'error': '曲谱合集加载失败',
          'data': <String, dynamic>{},
        };
      }
      return {
        'good_selection': {
          'list': [
            {
              'collection_id': '59',
              'title': '宝藏推荐谱单',
              'icon': 'http://mobileservice.bssdl.kugou.com/a.jpg',
              'tag_list': ['推荐', '钢琴'],
              'view_num': 486900,
              'collection_type': 1,
              'song_list': [
                {'song_name': '夜空中最亮的星', 'album_audio_id': 32054655},
                {'song_name': '南山南', 'album_audio_id': 32145284},
              ],
            },
          ],
        },
      };
    };

    await tester.pumpWidget(
      _hostSquare(api, player, auth, observers: [observer]),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('曲谱合集'));
    await tester.pumpAndSettle();
    expect(api.collectionPositions, [2]);
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);

    fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('宝藏推荐谱单'), findsOneWidget);
    expect(find.text('推荐'), findsOneWidget);
    expect(find.text('钢琴'), findsOneWidget);
    expect(find.text('2 首歌曲 · 48.7万 次浏览'), findsOneWidget);
    expect(find.text('夜空中最亮的星 / 南山南'), findsOneWidget);

    // 重复点击只进入一次合集详情。
    final card = find.byKey(const ValueKey('sheet-collection-59'));
    await tester.tap(card);
    await tester.tap(card, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(observer.pushed, hasLength(1));
    expect(find.byType(SheetCollectionDetailPage), findsOneWidget);
    expect(api.collectionDetailCalls.first, {'id': '59', 'page': 1});
    expect(find.text('夜空中最亮的星'), findsOneWidget);
  });

  testWidgets('曲谱合集空态重试', (tester) async {
    _usePhoneSurface(tester);
    var empty = true;
    api.onSheetCollection = (position) async => {
      'good_selection': {
        'list': empty
            ? <dynamic>[]
            : [
                {'collection_id': '59', 'title': '宝藏推荐谱单'},
              ],
      },
    };
    await tester.pumpWidget(_hostSquare(api, player, auth));
    await tester.pumpAndSettle();
    await tester.tap(find.text('曲谱合集'));
    await tester.pumpAndSettle();
    expect(find.text('暂时没有曲谱合集'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('sheet-collection-empty-retry')),
      findsOneWidget,
    );
    empty = false;
    await tester.tap(
      find.byKey(const ValueKey('sheet-collection-empty-retry')),
    );
    await tester.pumpAndSettle();
    expect(find.text('宝藏推荐谱单'), findsOneWidget);
  });

  testWidgets('热门曲谱列表、失败重试、空态与进入曲谱详情', (tester) async {
    _usePhoneSurface(tester);
    final observer = _RecordingObserver();
    var mode = 0; // 0 失败信封, 1 正常, 2 空
    api.onSheetHot = (opernType) async {
      if (mode == 0) {
        return {
          'status': 0,
          'errcode': 50001,
          'error': '热门曲谱失败',
          'data': <String, dynamic>{},
        };
      }
      if (mode == 2) return {'list': <dynamic>[]};
      return {
        'list': [
          _hotItem(),
          _hotItem(
            id: '1003972908391891620',
            name: '还在流浪',
            author: '周杰伦',
            viewNum: 57459,
            source: 1,
          ),
        ],
      };
    };

    await tester.pumpWidget(
      _hostSquare(api, player, auth, observers: [observer]),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('热门曲谱'));
    await tester.pumpAndSettle();
    expect(api.hotTypes, [1]);
    expect(find.text('加载失败'), findsOneWidget);

    mode = 1;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('一路生花'), findsOneWidget);
    expect(find.text('温奕心'), findsOneWidget);
    expect(find.text('钢琴谱'), findsWidgets);
    expect(find.text('37.4万 次浏览'), findsOneWidget);
    expect(find.text('还在流浪'), findsOneWidget);

    // 重复点击只进入一次曲谱详情。
    final card = find.byKey(
      const ValueKey('sheet-hot-1575308687008997376|2|'),
    );
    await tester.tap(card);
    await tester.tap(card, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(observer.pushed, hasLength(1));
    expect(find.byType(SheetDetailPage), findsOneWidget);
    expect(api.sheetDetailCalls.first, {
      'id': '1575308687008997376',
      'source': '2',
    });

    // 返回后刷新到空态。
    Navigator.of(tester.element(find.byType(SheetDetailPage))).pop();
    await tester.pumpAndSettle();
    mode = 2;
    await tester.tap(find.byTooltip('刷新热门曲谱'));
    await tester.pumpAndSettle();
    expect(find.text('暂时没有热门曲谱'), findsOneWidget);
    expect(find.byKey(const ValueKey('sheet-hot-empty-retry')), findsOneWidget);
    mode = 1;
    await tester.tap(find.byKey(const ValueKey('sheet-hot-empty-retry')));
    await tester.pumpAndSettle();
    expect(find.text('一路生花'), findsOneWidget);
  });

  testWidgets('推荐歌单页入口打开歌单广场且重复点击只打开一次', (tester) async {
    _usePhoneSurface(tester);
    final observer = _RecordingObserver();
    api.onRecommended = (categoryId, page) async => const [];
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: RecommendedPlaylistsPage(
          api: api,
          auth: auth,
          player: player,
          initialPlaylists: [_pl('pl_0', '歌单0')],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('歌单0'), findsOneWidget);
    expect(find.text('歌单广场 · 曲谱'), findsOneWidget);

    final entry = find.byKey(
      const ValueKey('recommended-open-playlist-square'),
    );
    await tester.tap(entry);
    await tester.tap(entry, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(observer.pushed, hasLength(1));
    expect(find.byType(PlaylistSquarePage), findsOneWidget);
    expect(find.text('歌单广场 · 曲谱'), findsOneWidget);
    expect(find.text('曲谱合集'), findsOneWidget);
  });

  testWidgets('极端大字号下歌单卡片网格不溢出', (tester) async {
    _usePhoneSurface(tester);
    api.onRecommended = (categoryId, page) async => [
      _pl('pl_big_1', '超大字号歌单一'),
      _pl('pl_big_2', '超大字号歌单二'),
      _pl('pl_big_3', '超大字号歌单三'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(430, 1000),
            textScaler: TextScaler.linear(2.4),
          ),
          child: PlaylistSquarePage(api: api, auth: auth, player: player),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('超大字号歌单一'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
