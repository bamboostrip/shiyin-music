import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/models/playlist_extras.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/sheet_collection_page.dart';
import 'package:shiyin_music/ui/pages/sheet_detail_page.dart';
import 'package:shiyin_music/ui/pages/sheet_list_page.dart';

class _FakeApi extends Fake implements MusicApi {
  Future<Map<String, dynamic>> Function(String id, int page)?
      onSheetCollectionDetail;
  Future<Map<String, dynamic>> Function(
    String albumAudioId,
    int opernType,
    int page,
    int pageSize,
  )?
  onSheetList;
  Future<Map<String, dynamic>> Function(String id, String? source)?
      onSheetDetail;

  final List<Map<String, Object?>> collectionDetailCalls = [];
  final List<Map<String, Object?>> sheetListCalls = [];
  final List<Map<String, Object?>> sheetDetailCalls = [];

  @override
  Future<Map<String, dynamic>> sheetCollectionDetail(
    String collectionId, {
    int page = 1,
  }) async {
    collectionDetailCalls.add({'id': collectionId, 'page': page});
    final handler = onSheetCollectionDetail;
    if (handler != null) return handler(collectionId, page);
    return {
      'name': '合集',
      'total': 0,
      'song_list': <dynamic>[],
      'opern_list': <dynamic>[],
    };
  }

  @override
  Future<Map<String, dynamic>> sheetList({
    String? albumAudioId,
    int opernType = 0,
    int page = 1,
    int pageSize = 30,
  }) async {
    sheetListCalls.add({
      'albumAudioId': albumAudioId,
      'opernType': opernType,
      'page': page,
      'pageSize': pageSize,
    });
    final handler = onSheetList;
    if (handler != null) {
      return handler(albumAudioId ?? '', opernType, page, pageSize);
    }
    return {
      'song': {
        'songname': '一路生花',
        'author_name': '温奕心',
        'album_audio_id': 317568292,
      },
      'total': 0,
      'list': <dynamic>[],
    };
  }

  @override
  Future<Map<String, dynamic>> sheetDetail(
    String id, {
    String? source,
  }) async {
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
  int playCalls = 0;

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
    playCalls++;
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

SheetCollectionItem _collection() => const SheetCollectionItem(
  id: '59',
  title: '宝藏推荐谱单',
  tags: ['推荐', '钢琴'],
  total: 4,
  viewNum: 486900,
);

Map<String, dynamic> _collectionPage1() => {
  'name': '宝藏推荐谱单',
  'img_url': 'http://imge.kugou.com/quickentry/a.jpg',
  'author': 'joy',
  'tag_list': ['推荐', '钢琴'],
  'info': '合集简介',
  'total': 5,
  'view_num': 486900,
  'song_list': [
    {
      'song_name': '夜空中最亮的星',
      'hash': 'H1',
      'album_audio_id': 32054655,
      'author': '逃跑计划',
      'pic': 'http://imge.kugou.com/stdmusic/{size}/d.jpg',
      'view_num': 80101,
    },
    {
      'song_name': '南山南',
      'hash': 'H2',
      'album_audio_id': 32145284,
      'author': '马頔',
    },
    {
      'song_name': '下架歌曲',
      'album_audio_id': 1,
      'author': '佚名',
    },
  ],
  'opern_list': [
    {
      'opern_id': '9001',
      'opern_name': '夜空中最亮的星',
      'opern_author': '逃跑计划',
      'opern_type': 1,
      'source': 2,
      'view_num': 1234,
    },
  ],
};

Map<String, dynamic> _collectionPage2() => {
  'name': '宝藏推荐谱单',
  'total': 5,
  'song_list': [
    {
      'song_name': '南山南',
      'hash': 'H2',
      'album_audio_id': 32145284,
      'author': '马頔',
    },
    {
      'song_name': '理想三旬',
      'hash': 'H3',
      'album_audio_id': 39820809,
      'author': '陈鸿宇',
    },
  ],
  'opern_list': <dynamic>[],
};

Map<String, dynamic> _sheetListItem({
  required String id,
  required String versionInfo,
  int opernType = 1,
  String source = '1',
  String tune = 'C',
  List<String> pics = const [],
  double avgScore = 4.7,
  int? viewNum,
  String publisher = '曲谱助手',
}) => {
  'id': id,
  'version_info': versionInfo,
  'opern_type': opernType,
  'source': source,
  'opern_tune': tune,
  'pics': pics,
  'avg_score': avgScore,
  'view_num': ?viewNum,
  'g_user': {
    'nickname': publisher,
    'avatar': 'http://imge.kugou.com/avatar.jpg',
  },
};

Map<String, dynamic> _sheetListPayload({
  required List<Map<String, dynamic>> list,
  int total = 0,
}) => {
  'song': {
    'is_publish': 1,
    'hash': '4F18553F2AF06E355AD75A5EE6173456',
    'author_name': '温奕心',
    'album_audio_id': 317568292,
    'album_id': 45305792,
    'audio_length': 256286,
    'album_cover': 'http://imge.kugou.com/stdmusic/{size}/s.jpg',
    'audio_id': 92351310,
    'songname': '一路生花',
  },
  'total': total,
  'list': list,
};

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 1500);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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

  group('SheetCollectionDetailPage', () {
    testWidgets('展示合集头/曲谱/歌曲，播放歌曲、播放全部、加载更多去重与进入曲谱详情', (tester) async {
      _useTallSurface(tester);
      final observer = _RecordingObserver();
      api.onSheetCollectionDetail = (id, page) async {
        if (page == 1) return _collectionPage1();
        if (page == 2) return _collectionPage2();
        return {'total': 5, 'song_list': <dynamic>[], 'opern_list': <dynamic>[]};
      };

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [observer],
          home: SheetCollectionDetailPage(
            api: api,
            auth: auth,
            player: player,
            collection: _collection(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(api.collectionDetailCalls.first, {'id': '59', 'page': 1});
      expect(find.text('宝藏推荐谱单'), findsOneWidget);
      expect(find.text('joy'), findsOneWidget);
      expect(find.text('合集简介'), findsOneWidget);
      expect(find.text('推荐'), findsOneWidget);
      expect(find.text('钢琴'), findsOneWidget);
      expect(find.text('3 首歌曲 · 1 个曲谱 · 48.7万 次浏览'), findsOneWidget);
      expect(find.text('合集曲谱'), findsOneWidget);
      expect(find.text('共 1 个曲谱，点开查看曲谱详情'), findsOneWidget);
      expect(find.text('合集歌曲'), findsOneWidget);
      expect(find.text('夜空中最亮的星'), findsNWidgets(2));
      expect(find.text('南山南'), findsOneWidget);
      expect(find.text('下架歌曲'), findsOneWidget);
      expect(find.byKey(const ValueKey('collection-load-more')), findsOneWidget);

      // 点击歌曲播放：队列只含可播放曲目（2 首）。
      await tester.tap(find.byKey(const ValueKey('collection-song-H1')));
      await tester.pump();
      expect(player.lastPlayedSong?.title, '夜空中最亮的星');
      expect(player.lastPlayedSong?.hash, 'H1');
      expect(player.lastQueue?.map((s) => s.hash).toList(), ['H1', 'H2']);
      expect(player.playCalls, 1);

      // 下架歌曲点击不播放。
      await tester.tap(find.byKey(const ValueKey('collection-song-1')));
      await tester.pump();
      expect(player.playCalls, 1);

      // 播放全部：从第一首可播放歌曲开始。
      await tester.tap(find.byKey(const ValueKey('collection-play-all')));
      await tester.pump();
      expect(player.playCalls, 2);
      expect(player.lastPlayedSong?.hash, 'H1');
      expect(player.lastQueue?.map((s) => s.hash).toList(), ['H1', 'H2']);

      // 加载更多：page=2，去重「南山南」，追加「理想三旬」，到达底部。
      await tester.tap(find.byKey(const ValueKey('collection-load-more')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.collectionDetailCalls.last, {'id': '59', 'page': 2});
      expect(find.text('南山南'), findsOneWidget);
      expect(find.text('理想三旬'), findsOneWidget);
      expect(find.text('已经到底了'), findsOneWidget);

      // 加载更多后播放全部包含新增曲目。
      await tester.tap(find.byKey(const ValueKey('collection-play-all')));
      await tester.pump();
      expect(player.lastQueue?.map((s) => s.hash).toList(), ['H1', 'H2', 'H3']);

      // 点击合集内曲谱：进入曲谱详情并传递 id/source；重复点击只推一次。
      final opernCard = find.byKey(const ValueKey('collection-opern-9001|2|'));
      await tester.tap(opernCard);
      await tester.tap(opernCard, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 100));
      expect(observer.pushed, hasLength(1));
      expect(find.byType(SheetDetailPage), findsOneWidget);
      expect(api.sheetDetailCalls.first, {'id': '9001', 'source': '2'});
    });

    testWidgets('加载更多失败显示失败文案与重试，重试成功后追加数据', (tester) async {
      _useTallSurface(tester);
      var failPage2 = true;
      api.onSheetCollectionDetail = (id, page) async {
        if (page == 1) return _collectionPage1();
        if (page == 2) {
          if (failPage2) {
            return {
              'status': 0,
              'err_code': 20010,
              'error': '上游风控',
              'data': <String, dynamic>{},
            };
          }
          return _collectionPage2();
        }
        return {'total': 5, 'song_list': <dynamic>[], 'opern_list': <dynamic>[]};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: SheetCollectionDetailPage(
            api: api,
            auth: auth,
            player: player,
            collection: _collection(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('collection-load-more')));
      await tester.pumpAndSettle();

      expect(find.text('加载更多失败'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('collection-load-more-retry')),
        findsOneWidget,
      );
      expect(find.text('理想三旬'), findsNothing);

      failPage2 = false;
      await tester.tap(find.byKey(const ValueKey('collection-load-more-retry')));
      await tester.pumpAndSettle();

      expect(find.text('加载更多失败'), findsNothing);
      expect(find.text('理想三旬'), findsOneWidget);
      expect(find.text('已经到底了'), findsOneWidget);
    });

    testWidgets('合集详情失败信封重试与空合集重试', (tester) async {
      _useTallSurface(tester);
      var mode = 0; // 0 失败信封, 1 正常, 2 空合集
      api.onSheetCollectionDetail = (id, page) async {
        if (mode == 0) {
          return {
            'status': 0,
            'errcode': 50001,
            'error': '合集不存在',
            'data': <String, dynamic>{},
          };
        }
        if (mode == 2) {
          return {
            'name': '空合集',
            'total': 0,
            'song_list': <dynamic>[],
            'opern_list': <dynamic>[],
          };
        }
        return _collectionPage1();
      };

      await tester.pumpWidget(
        MaterialApp(
          home: SheetCollectionDetailPage(
            api: api,
            auth: auth,
            player: player,
            collection: _collection(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('加载失败'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);

      mode = 1;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('宝藏推荐谱单'), findsOneWidget);
      expect(find.text('夜空中最亮的星'), findsNWidgets(2));

      // 下拉刷新切到空合集。
      mode = 2;
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, 400),
        1000,
      );
      await tester.pumpAndSettle();
      expect(find.text('空合集'), findsOneWidget);
      expect(find.text('这个合集暂时没有曲谱或歌曲'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('sheet-collection-detail-empty-retry')),
        findsOneWidget,
      );

      mode = 1;
      await tester.tap(
        find.byKey(const ValueKey('sheet-collection-detail-empty-retry')),
      );
      await tester.pumpAndSettle();
      expect(find.text('夜空中最亮的星'), findsNWidgets(2));
    });

    testWidgets('合集详情异常抛出进入错误态并可重试', (tester) async {
      _useTallSurface(tester);
      var calls = 0;
      api.onSheetCollectionDetail = (id, page) async {
        calls++;
        if (calls == 1) throw Exception('network down');
        return _collectionPage1();
      };
      await tester.pumpWidget(
        MaterialApp(
          home: SheetCollectionDetailPage(
            api: api,
            auth: auth,
            player: player,
            collection: _collection(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('加载失败'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('宝藏推荐谱单'), findsOneWidget);
    });
  });

  group('SongSheetListPage', () {
    testWidgets('曲谱清单分页、加载更多失败重试与去重', (tester) async {
      _useTallSurface(tester);
      var failPage2 = true;
      api.onSheetList = (albumAudioId, opernType, page, pageSize) async {
        if (opernType != 0) {
          return _sheetListPayload(list: const [], total: 0);
        }
        if (page == 1) {
          return _sheetListPayload(
            total: 3,
            list: [
              _sheetListItem(
                id: 's1',
                versionInfo: '智能钢琴谱',
                opernType: 1,
                source: '5',
                tune: '',
                avgScore: 0,
                publisher: '曲谱助手',
              ),
              _sheetListItem(
                id: 's2',
                versionInfo: '钢琴独奏版',
                opernType: 1,
                source: '1',
                pics: ['https://webimg.kgimg.com/a.jpg'],
                viewNum: 1999,
              ),
            ],
          );
        }
        if (failPage2) throw Exception('page2 failed');
        return _sheetListPayload(
          total: 3,
          list: [
            _sheetListItem(
              id: 's2',
              versionInfo: '钢琴独奏版',
              opernType: 1,
              source: '1',
            ),
            _sheetListItem(
              id: 's3',
              versionInfo: '吉他弹唱版',
              opernType: 2,
              source: '1',
            ),
          ],
        );
      };

      await tester.pumpWidget(
        MaterialApp(
          home: SongSheetListPage(
            api: api,
            auth: auth,
            player: player,
            albumAudioId: '317568292',
            title: '一路生花',
            artist: '温奕心',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(api.sheetListCalls, [
        {
          'albumAudioId': '317568292',
          'opernType': 0,
          'page': 1,
          'pageSize': 30,
        },
      ]);
      expect(find.text('一路生花'), findsOneWidget);
      expect(find.text('温奕心'), findsOneWidget);
      expect(find.text('智能钢琴谱'), findsOneWidget);
      expect(find.text('钢琴独奏版'), findsOneWidget);
      expect(find.text('1999 次浏览 · 4.7 分'), findsOneWidget);
      expect(find.text('吉他'), findsOneWidget);
      expect(find.byKey(const ValueKey('sheet-list-load-more')), findsOneWidget);

      // 加载更多失败：保留已有条目并显示重试。
      await tester.tap(find.byKey(const ValueKey('sheet-list-load-more')));
      await tester.pumpAndSettle();
      expect(api.sheetListCalls.last, {
        'albumAudioId': '317568292',
        'opernType': 0,
        'page': 2,
        'pageSize': 30,
      });
      expect(find.text('智能钢琴谱'), findsOneWidget);
      expect(find.text('加载更多失败'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('sheet-list-load-more-retry')),
        findsOneWidget,
      );

      failPage2 = false;
      await tester.tap(find.byKey(const ValueKey('sheet-list-load-more-retry')));
      await tester.pumpAndSettle();
      expect(find.text('钢琴独奏版'), findsOneWidget);
      expect(find.text('吉他弹唱版'), findsOneWidget);
      expect(find.text('没有更多曲谱了'), findsOneWidget);

      // 用 sheetList 返回的 song 直接播放关联歌曲（playSong）。
      await tester.tap(find.byKey(const ValueKey('sheet-list-play-song')));
      await tester.pump();
      expect(player.playCalls, 1);
      expect(player.lastPlayedSong?.title, '一路生花');
      expect(player.lastPlayedSong?.hash, '4F18553F2AF06E355AD75A5EE6173456');
      expect(player.lastQueue?.map((s) => s.hash).toList(), [
        '4F18553F2AF06E355AD75A5EE6173456',
      ]);
    });

    testWidgets('切换曲谱类型重置分页并丢弃旧响应，空态与失败可重试', (tester) async {
      _useTallSurface(tester);
      final type2Completer = Completer<Map<String, dynamic>>();
      var type3Fail = true;
      api.onSheetList = (albumAudioId, opernType, page, pageSize) async {
        if (opernType == 0 && page == 1) {
          return _sheetListPayload(
            total: 1,
            list: [_sheetListItem(id: 's1', versionInfo: '钢琴独奏版')],
          );
        }
        if (opernType == 2) return type2Completer.future;
        if (opernType == 98) {
          return _sheetListPayload(
            total: 1,
            list: [
              _sheetListItem(
                id: 's98',
                versionInfo: '简谱版',
                opernType: 98,
                source: '1',
              ),
            ],
          );
        }
        if (opernType == 3) {
          if (type3Fail) {
            return {
              'status': 0,
              'errcode': 50001,
              'error': '鼓谱加载失败',
              'data': <String, dynamic>{},
            };
          }
          return _sheetListPayload(
            total: 1,
            list: [
              _sheetListItem(
                id: 's3',
                versionInfo: '鼓谱版',
                opernType: 3,
                source: '1',
              ),
            ],
          );
        }
        return _sheetListPayload(list: const [], total: 0);
      };

      await tester.pumpWidget(
        MaterialApp(
          home: SongSheetListPage(
            api: api,
            auth: auth,
            player: player,
            albumAudioId: '317568292',
            title: '一路生花',
            artist: '温奕心',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('钢琴独奏版'), findsOneWidget);

      // 切到「吉他」：请求挂起；再切到「简谱」：新请求完成，旧响应丢弃。
      await tester.tap(find.byKey(const ValueKey('sheet-list-type-2')));
      await tester.pump();
      expect(api.sheetListCalls.last['opernType'], 2);
      await tester.tap(find.byKey(const ValueKey('sheet-list-type-98')));
      await tester.pump();
      await tester.pump();
      type2Completer.complete(
        _sheetListPayload(
          total: 1,
          list: [
            _sheetListItem(
              id: 's2',
              versionInfo: '吉他独奏版（旧）',
              opernType: 2,
              source: '1',
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('吉他独奏版（旧）'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('简谱版'), findsOneWidget);
      final callsBefore = api.sheetListCalls.length;

      // 重复点击同一类型不重复请求。
      await tester.tap(find.byKey(const ValueKey('sheet-list-type-98')));
      await tester.pumpAndSettle();
      expect(api.sheetListCalls.length, callsBefore);

      // 失败信封 → 错误态 → 重试成功。
      await tester.tap(find.byKey(const ValueKey('sheet-list-type-3')));
      await tester.pumpAndSettle();
      expect(find.text('加载失败'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      type3Fail = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('鼓谱版'), findsOneWidget);

      // 空列表：切到「全部」无数据时显示空态 + 重试。
      api.onSheetList = (albumAudioId, opernType, page, pageSize) async =>
          _sheetListPayload(list: const [], total: 0);
      await tester.tap(find.byKey(const ValueKey('sheet-list-type-0')));
      await tester.pumpAndSettle();
      expect(find.text('暂无该歌曲的曲谱'), findsOneWidget);
      expect(find.byKey(const ValueKey('sheet-list-empty-retry')), findsOneWidget);
      var retried = 0;
      api.onSheetList = (albumAudioId, opernType, page, pageSize) async {
        retried++;
        return _sheetListPayload(
          total: 1,
          list: [_sheetListItem(id: 's0', versionInfo: '重新加载的曲谱')],
        );
      };
      await tester.tap(find.byKey(const ValueKey('sheet-list-empty-retry')));
      await tester.pumpAndSettle();
      expect(retried, 1);
      expect(find.text('重新加载的曲谱'), findsOneWidget);
    });

    testWidgets('点击曲谱进入曲谱详情并回传 id/source', (tester) async {
      _useTallSurface(tester);
      final observer = _RecordingObserver();
      api.onSheetList = (albumAudioId, opernType, page, pageSize) async =>
          _sheetListPayload(
            total: 1,
            list: [
              _sheetListItem(
                id: 's1',
                versionInfo: '智能钢琴谱',
                opernType: 1,
                source: '5',
              ),
            ],
          );
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [observer],
          home: SongSheetListPage(
            api: api,
            auth: auth,
            player: player,
            albumAudioId: '317568292',
            title: '一路生花',
            artist: '温奕心',
          ),
        ),
      );
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('sheet-list-item-s1|5|智能钢琴谱'));
      await tester.tap(card);
      await tester.tap(card, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(observer.pushed, hasLength(1));
      expect(find.byType(SheetDetailPage), findsOneWidget);
      expect(api.sheetDetailCalls.first, {'id': 's1', 'source': '5'});
    });
  });
}
