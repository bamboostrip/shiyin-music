import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/core/api_client.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/server_clock.dart';
import 'package:shiyin_music/ui/pages/youth_page.dart';
import 'package:shiyin_music/ui/widgets/toast.dart';

class _FakeAuth extends Fake implements AuthController {
  _FakeAuth({bool loggedIn = true, String? userId = 'u1', int revision = 0})
    : _loggedIn = loggedIn,
      _userId = userId,
      _revision = revision;

  bool _loggedIn;
  String? _userId;
  int _revision;
  final List<VoidCallback> _listeners = <VoidCallback>[];

  @override
  bool get isLoggedIn => _loggedIn;

  @override
  String? get currentUserId => _userId;

  @override
  int get identityRevision => _revision;

  @override
  void addListener(VoidCallback listener) => _listeners.add(listener);

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  void update({required bool loggedIn, String? userId, int? revision}) {
    _loggedIn = loggedIn;
    _userId = userId;
    _revision = revision ?? _revision;
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
  }
}

/// 未实现 isLoggedIn/currentUserId/identityRevision 的测试替身：页面需按未登录兜底。
class _BareAuth extends Fake implements AuthController {
  final List<VoidCallback> _listeners = <VoidCallback>[];

  @override
  void addListener(VoidCallback listener) => _listeners.add(listener);

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);
}

class _FakeLoginPage extends StatelessWidget {
  const _FakeLoginPage({required this.auth});

  final _FakeAuth auth;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('模拟登录页')),
      body: Center(
        child: FilledButton(
          onPressed: () {
            auth.update(loggedIn: true, userId: 'u1', revision: 1);
            Navigator.of(context).pop(true);
          },
          child: const Text('模拟登录成功'),
        ),
      ),
    );
  }
}

class _FakePlayer extends ChangeNotifier implements PlayerController {
  final List<Song> played = <Song>[];
  final List<List<Song>?> queues = <List<Song>?>[];

  @override
  Song? get currentSong => null;

  @override
  bool get isPlaying => false;

  @override
  DownloadController? get downloadController => null;

  @override
  Future<void> togglePlay() async {}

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
    played.add(song);
    queues.add(queue);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeYouthApi extends Fake implements MusicApi {
  final List<Map<String, Object?>> channelAllCalls = <Map<String, Object?>>[];
  final List<Map<String, Object?>> subCalls = <Map<String, Object?>>[];
  final List<String> detailCalls = <String>[];
  final List<Map<String, Object?>> channelSongsCalls = <Map<String, Object?>>[];
  final List<String> similarCalls = <String>[];
  final List<String> amwayCalls = <String>[];
  final List<int> listenCalls = <int>[];
  int dynamicCalls = 0;
  int dynamicRecentCalls = 0;
  final List<Map<String, Object?>> userSongsCalls = <Map<String, Object?>>[];
  int unionVipCalls = 0;
  int vipCalls = 0;

  Future<Map<String, dynamic>> Function(int page, int pageSize)?
  channelAllHandler;
  Future<Map<String, dynamic>> Function(String id, int t)? subHandler;
  Future<Map<String, dynamic>> Function(String ids)? detailHandler;
  Future<Map<String, dynamic>> Function(String gid, int page, int pageSize)?
  channelSongsHandler;
  Future<Map<String, dynamic>> Function(String channelId)? similarHandler;
  Future<Map<String, dynamic>> Function(String gid)? amwayHandler;
  Future<Map<String, dynamic>> Function()? dynamicHandler;
  Future<Map<String, dynamic>> Function()? dynamicRecentHandler;
  Future<Map<String, dynamic>> Function(
    String? userId,
    int page,
    int pageSize,
    int listType,
  )?
  userSongsHandler;
  Future<Map<String, dynamic>> Function()? unionVipHandler;
  Future<Map<String, dynamic>> Function()? vipHandler;

  @override
  Future<Map<String, dynamic>> youthChannelAll({
    int page = 1,
    int pageSize = 30,
  }) {
    channelAllCalls.add(<String, Object?>{'page': page, 'pageSize': pageSize});
    return channelAllHandler?.call(page, pageSize) ??
        Future.value(<String, dynamic>{
          'status': 1,
          'errcode': 0,
          'data': <String, dynamic>{'list': <dynamic>[], 'total': 0},
        });
  }

  @override
  Future<Map<String, dynamic>> youthChannelSub(
    String globalCollectionId, {
    int t = 1,
  }) {
    subCalls.add(<String, Object?>{'id': globalCollectionId, 't': t});
    return subHandler?.call(globalCollectionId, t) ??
        Future.value(<String, dynamic>{
          'status': 1,
          'errcode': 0,
          'data': <String, dynamic>{},
        });
  }

  @override
  Future<Map<String, dynamic>> youthChannelDetail(String globalCollectionIds) {
    detailCalls.add(globalCollectionIds);
    return detailHandler?.call(globalCollectionIds) ??
        Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthChannelSongs(
    String globalCollectionId, {
    int page = 1,
    int pageSize = 30,
  }) {
    channelSongsCalls.add(<String, Object?>{
      'id': globalCollectionId,
      'page': page,
      'pageSize': pageSize,
    });
    return channelSongsHandler?.call(globalCollectionId, page, pageSize) ??
        Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthChannelSimilar(String channelId) {
    similarCalls.add(channelId);
    return similarHandler?.call(channelId) ??
        Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthChannelAmway(String globalCollectionId) {
    amwayCalls.add(globalCollectionId);
    return amwayHandler?.call(globalCollectionId) ??
        Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthChannelSongDetail(
    String globalCollectionId,
    String fileid,
  ) async {
    return <String, dynamic>{};
  }

  @override
  Future<Map<String, dynamic>> youthListenSong({int mixSongId = 666075191}) {
    listenCalls.add(mixSongId);
    return Future.value(<String, dynamic>{'status': 1, 'errcode': 0});
  }

  @override
  Future<Map<String, dynamic>> youthDynamic() {
    dynamicCalls++;
    return dynamicHandler?.call() ?? Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthDynamicRecent() {
    dynamicRecentCalls++;
    return dynamicRecentHandler?.call() ?? Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthUserSongs({
    String? userId,
    int page = 1,
    int pageSize = 30,
    int listType = 0,
  }) {
    userSongsCalls.add(<String, Object?>{
      'userId': userId,
      'page': page,
      'pageSize': pageSize,
      'listType': listType,
    });
    return userSongsHandler?.call(userId, page, pageSize, listType) ??
        Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthUnionVip() {
    unionVipCalls++;
    return unionVipHandler?.call() ?? Future.value(<String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> youthVip() {
    vipCalls++;
    return vipHandler?.call() ??
        Future.value(<String, dynamic>{'status': 1, 'errcode': 0});
  }
}

/// 真实解包链路的 ApiClient 替身：裸 List 模拟传输层解包后的数组响应
/// （由真实 MusicApi._asRawMap 包成 {'data': [...]}）；失败信封原样保留。
class _UnwrappedFakeClient extends Fake implements ApiClientInterface {
  _UnwrappedFakeClient({
    required this.getResponses,
    required this.postResponses,
  });

  final List<Object> getResponses;
  final List<Object> postResponses;
  final List<String> getPaths = <String>[];
  final List<String> postPaths = <String>[];
  final List<Map<String, Object?>> postQueries = <Map<String, Object?>>[];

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
  ]) async {
    getPaths.add(path);
    if (getResponses.isEmpty) {
      return <String, dynamic>{'status': 1, 'err_code': 0};
    }
    final next = getResponses.removeAt(0);
    if (next is Exception) throw next;
    return next;
  }

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) {
    return get(path, query);
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    postPaths.add(path);
    postQueries.add(Map<String, Object?>.of(query));
    if (postResponses.isEmpty) {
      return <String, dynamic>{'status': 1, 'errcode': 0};
    }
    final next = postResponses.removeAt(0);
    if (next is Exception) throw next;
    return next;
  }

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) {
    return post(path, query: query, body: body);
  }

  @override
  void close() {}
}

Map<String, dynamic> _channelJson(
  String id, {
  String? title,
  String? desc,
  Object? isSub,
  String? channelId,
  int? songCount,
}) {
  return <String, dynamic>{
    'global_collection_id': id,
    'channel_id': ?channelId,
    'name': title ?? '频道$id',
    'description': ?desc,
    'is_sub': ?isSub,
    'song_count': ?songCount,
  };
}

Map<String, dynamic> _channelList(
  List<Map<String, dynamic>> channels, {
  int? total,
}) {
  return <String, dynamic>{
    'status': 1,
    'errcode': 0,
    'data': <String, dynamic>{
      'list': channels,
      'total': ?total,
    },
  };
}

Map<String, dynamic> _songJson(
  String title, {
  required String hash,
  int? mixsongid,
  String? fileid,
  String singer = '歌手',
}) {
  return <String, dynamic>{
    'hash': hash,
    'songname': title,
    'singername': singer,
    'mixsongid': ?mixsongid,
    'fileid': ?fileid,
  };
}

Map<String, dynamic> _songsPage(
  List<Map<String, dynamic>> songs, {
  int? total,
}) {
  return <String, dynamic>{
    'status': 1,
    'errcode': 0,
    'data': <String, dynamic>{
      'songs': songs,
      'total': ?total,
    },
  };
}

Widget _wrap(
  Widget home, {
  ThemeData? theme,
  double textScale = 1.0,
}) {
  return MaterialApp(
    navigatorKey: Toast.navigatorKey,
    theme:
        theme ??
        ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF5B8DEF)),
        ),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: home,
  );
}

Future<void> _flushToast(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
}

Future<void> _tapTab(WidgetTester tester, String tabKey) async {
  final finder = find.byKey(ValueKey(tabKey));
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder _cardSubscribeButton(String id, Type type) => find.descendant(
  of: find.byKey(ValueKey('youth_subscribe_$id')),
  matching: find.byType(type),
);

void main() {
  group('频道列表', () {
    testWidgets('首屏加载分页频道列表，展示封面描述订阅态，加载更多追加下一页', (tester) async {
      final api = _FakeYouthApi();
      api.channelAllHandler = (page, pageSize) async {
        if (page == 1) {
          return _channelList([
            _channelJson(
              'g1',
              title: '深夜电台',
              desc: '治愈系音乐故事',
              isSub: 1,
              channelId: 'c1',
              songCount: 12,
            ),
            _channelJson('g2', title: '清晨歌单', desc: '开启元气一天', isSub: 0),
          ], total: 3);
        }
        return _channelList([_channelJson('g3', title: '午后时光')], total: 3);
      };

      await tester.pumpWidget(
        _wrap(
          YouthPage(
            api: api,
            auth: _FakeAuth(),
            player: _FakePlayer(),
            pageSize: 2,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(api.channelAllCalls.single, <String, Object?>{
        'page': 1,
        'pageSize': 2,
      });
      expect(find.text('深夜电台'), findsOneWidget);
      expect(find.text('治愈系音乐故事'), findsOneWidget);
      expect(find.text('清晨歌单'), findsOneWidget);
      expect(find.text('午后时光'), findsNothing);
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('订阅'), findsOneWidget);
      expect(find.text('加载更多'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('youth_load_more_button')));
      await tester.pumpAndSettle();
      expect(api.channelAllCalls.length, 2);
      expect(api.channelAllCalls[1], <String, Object?>{
        'page': 2,
        'pageSize': 2,
      });
      expect(find.text('午后时光'), findsOneWidget);
      expect(find.text('加载更多'), findsNothing);
      expect(find.text('没有更多频道了'), findsOneWidget);
    });

    testWidgets('加载更多失败可重试；首屏失败信封显示错误并可重试', (tester) async {
      final api = _FakeYouthApi();
      var firstAttempts = 0;
      var page2Attempts = 0;
      api.channelAllHandler = (page, pageSize) async {
        if (page == 1) {
          firstAttempts++;
          if (firstAttempts == 1) {
            return <String, dynamic>{
              'status': 0,
              'errcode': 1001,
              'error': '上游校验失败',
              'data': <String, dynamic>{},
            };
          }
          return _channelList([
            _channelJson('g1', title: '频道甲'),
            _channelJson('g2', title: '频道乙'),
          ], total: 3);
        }
        page2Attempts++;
        if (page2Attempts == 1) {
          return <String, dynamic>{
            'status': 0,
            'errcode': 500,
            'error': '分页失败',
            'data': <String, dynamic>{},
          };
        }
        return _channelList([_channelJson('g3', title: '频道丙')], total: 3);
      };

      await tester.pumpWidget(
        _wrap(
          YouthPage(
            api: api,
            auth: _FakeAuth(),
            player: _FakePlayer(),
            pageSize: 2,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('加载失败'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      expect(find.text('暂时没有青春频道'), findsNothing);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('加载失败'), findsNothing);
      expect(find.text('频道甲'), findsOneWidget);
      expect(find.text('频道乙'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('youth_load_more_button')));
      await tester.pumpAndSettle();
      expect(find.text('加载更多失败'), findsOneWidget);
      expect(find.text('频道丙'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('youth_load_more_retry')));
      await tester.pumpAndSettle();
      expect(find.text('频道丙'), findsOneWidget);
      expect(find.text('加载更多失败'), findsNothing);
      expect(page2Attempts, 2);
    });

    testWidgets('未登录空态提供去登录，登录成功后重新加载频道列表', (tester) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth(loggedIn: false);
      api.channelAllHandler = (page, pageSize) async {
        if (auth.isLoggedIn) {
          return _channelList([
            _channelJson('g1', title: '登录后频道', isSub: 1),
          ], total: 1);
        }
        return _channelList(<Map<String, dynamic>>[], total: 0);
      };

      await tester.pumpWidget(
        _wrap(
          YouthPage(
            api: api,
            auth: auth,
            player: _FakePlayer(),
            loginPageBuilder: (context) => _FakeLoginPage(auth: auth),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂时没有青春频道'), findsOneWidget);
      expect(find.text('去登录'), findsOneWidget);

      await tester.tap(find.text('去登录'));
      await tester.pumpAndSettle();
      expect(find.text('模拟登录页'), findsOneWidget);

      await tester.tap(find.text('模拟登录成功'));
      await tester.pumpAndSettle();
      expect(find.text('模拟登录页'), findsNothing);
      expect(api.channelAllCalls.length, 2);
      expect(find.text('登录后频道'), findsOneWidget);
      expect(find.text('已订阅'), findsOneWidget);
    });

    testWidgets('真实 MusicApi 解包链路：失败信封不当作空数据，裸数组响应保留，写操作成功/失败走校验', (
      tester,
    ) async {
      final client = _UnwrappedFakeClient(
        getResponses: <Object>[
          <String, dynamic>{
            'status': 0,
            'errcode': 1001,
            'error': 'upstream failed',
            'data': <String, dynamic>{},
          },
          <dynamic>[
            <String, dynamic>{
              'global_collection_id': 'g1',
              'name': '真实解包频道',
              'is_sub': 0,
            },
          ],
        ],
        postResponses: <Object>[
          <String, dynamic>{'status': 1, 'errcode': 0, 'data': <String, dynamic>{}},
          <String, dynamic>{
            'status': 0,
            'errcode': 500,
            'error': '订阅被拒绝',
            'data': <String, dynamic>{},
          },
        ],
      );
      final api = MusicApi(client);

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      expect(find.text('加载失败'), findsOneWidget);
      expect(find.text('暂时没有青春频道'), findsNothing);
      expect(client.getPaths, ['/youth/channel/all']);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(client.getPaths, ['/youth/channel/all', '/youth/channel/all']);
      expect(find.text('真实解包频道'), findsOneWidget);
      expect(find.text('订阅'), findsOneWidget);

      await tester.tap(_cardSubscribeButton('g1', FilledButton));
      await tester.pumpAndSettle();
      expect(client.postPaths, ['/youth/channel/sub']);
      expect(client.postQueries.single, <String, Object?>{
        'global_collection_id': 'g1',
        't': 1,
      });
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('已订阅频道'), findsOneWidget);
      await _flushToast(tester);

      await tester.tap(_cardSubscribeButton('g1', OutlinedButton));
      await tester.pumpAndSettle();
      expect(client.postPaths.length, 2);
      expect(client.postQueries.last, <String, Object?>{
        'global_collection_id': 'g1',
        't': 0,
      });
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      await _flushToast(tester);
    });

    testWidgets('频道列表订阅成功切换状态（t=1 / t=0），失败提示并保持原状态', (tester) async {
      final api = _FakeYouthApi();
      api.channelAllHandler = (page, pageSize) async => _channelList([
        _channelJson('g1', title: '订阅测试频道', isSub: 0),
      ], total: 1);

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      expect(find.text('订阅'), findsOneWidget);

      await tester.tap(_cardSubscribeButton('g1', FilledButton));
      await tester.pumpAndSettle();
      expect(api.subCalls, <Map<String, Object?>>[
        <String, Object?>{'id': 'g1', 't': 1},
      ]);
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('已订阅频道'), findsOneWidget);
      await _flushToast(tester);

      // 取消订阅失败：保持「已订阅」并提示错误。
      api.subHandler = (id, t) async =>
          throw ApiException('取消订阅频道失败：上游异常');
      await tester.tap(_cardSubscribeButton('g1', OutlinedButton));
      await tester.pumpAndSettle();
      expect(api.subCalls.last, <String, Object?>{'id': 'g1', 't': 0});
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('订阅'), findsNothing);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      await _flushToast(tester);

      // 取消订阅成功：切回「订阅」。
      api.subHandler = null;
      await tester.tap(_cardSubscribeButton('g1', OutlinedButton));
      await tester.pumpAndSettle();
      expect(api.subCalls.last, <String, Object?>{'id': 'g1', 't': 0});
      expect(find.text('订阅'), findsOneWidget);
      expect(find.text('已取消订阅'), findsOneWidget);
      await _flushToast(tester);
    });

    testWidgets('订阅忙碌态禁用按钮防重复点击', (tester) async {
      final api = _FakeYouthApi();
      final completer = Completer<Map<String, dynamic>>();
      api.channelAllHandler = (page, pageSize) async => _channelList([
        _channelJson('g1', title: '忙碌频道', isSub: 0),
      ], total: 1);
      api.subHandler = (id, t) => completer.future;

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();

      await tester.tap(_cardSubscribeButton('g1', FilledButton));
      await tester.pump();
      expect(api.subCalls.length, 1);
      final busyButton = tester.widget<FilledButton>(
        _cardSubscribeButton('g1', FilledButton),
      );
      expect(busyButton.onPressed, isNull);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('youth_subscribe_g1')),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );

      await tester.tap(
        _cardSubscribeButton('g1', FilledButton),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(api.subCalls.length, 1);

      completer.complete(<String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': <String, dynamic>{},
      });
      await tester.pumpAndSettle();
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('已订阅频道'), findsOneWidget);
      await _flushToast(tester);
    });

    testWidgets('未登录点击订阅提示并打开登录页，登录成功后重新加载列表', (tester) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth(loggedIn: false);
      api.channelAllHandler = (page, pageSize) async => _channelList([
        _channelJson('g1', title: '未登录频道', isSub: auth.isLoggedIn ? 1 : 0),
      ], total: 1);

      await tester.pumpWidget(
        _wrap(
          YouthPage(
            api: api,
            auth: auth,
            player: _FakePlayer(),
            loginPageBuilder: (context) => _FakeLoginPage(auth: auth),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('登录后可订阅频道并同步订阅状态'), findsOneWidget);
      expect(find.text('订阅'), findsOneWidget);

      await tester.tap(_cardSubscribeButton('g1', FilledButton));
      await tester.pumpAndSettle();
      expect(api.subCalls, isEmpty);
      expect(find.text('模拟登录页'), findsOneWidget);

      await tester.tap(find.text('模拟登录成功'));
      await tester.pumpAndSettle();
      expect(find.text('模拟登录页'), findsNothing);
      expect(api.channelAllCalls.length, 2);
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.text('登录后可订阅频道并同步订阅状态'), findsNothing);
      await _flushToast(tester);
    });

    testWidgets('切号后重新加载频道列表并丢弃旧响应', (tester) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth(userId: 'u1', revision: 0);
      final oldResponse = Completer<Map<String, dynamic>>();
      final newResponse = Completer<Map<String, dynamic>>();
      var calls = 0;
      api.channelAllHandler = (page, pageSize) {
        calls++;
        return calls == 1 ? oldResponse.future : newResponse.future;
      };

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: auth, player: _FakePlayer())),
      );
      await tester.pump();
      expect(api.channelAllCalls.length, 1);

      auth.update(loggedIn: true, userId: 'u2', revision: 1);
      await tester.pump();
      expect(api.channelAllCalls.length, 2);

      oldResponse.complete(_channelList([
        _channelJson('g_old', title: '旧账号频道'),
      ], total: 1));
      await tester.pump();
      await tester.pump();
      expect(find.text('旧账号频道'), findsNothing);

      newResponse.complete(_channelList([
        _channelJson('g_new', title: '新账号频道', isSub: 1),
      ], total: 1));
      await tester.pumpAndSettle();
      expect(find.text('新账号频道'), findsOneWidget);
      expect(find.text('旧账号频道'), findsNothing);
      expect(find.text('已订阅'), findsOneWidget);
    });

    testWidgets('未实现登录字段的 AuthController 防御式按未登录处理', (tester) async {
      final api = _FakeYouthApi();
      api.channelAllHandler = (page, pageSize) async => _channelList([
        _channelJson('g1', title: '匿名频道'),
      ], total: 1);

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _BareAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      expect(find.text('匿名频道'), findsOneWidget);
      expect(find.text('登录后可订阅频道并同步订阅状态'), findsOneWidget);

      await _tapTab(tester, 'youth_tab_dynamics');
      expect(find.text('登录后查看青春动态'), findsOneWidget);

      await _tapTab(tester, 'youth_tab_user_songs');
      expect(find.text('登录后查看我的青春歌曲'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('动态 Tab', () {
    testWidgets('未登录展示登录引导且不发动态/最近访问请求', (tester) async {
      final api = _FakeYouthApi();
      await tester.pumpWidget(
        _wrap(
          YouthPage(
            api: api,
            auth: _FakeAuth(loggedIn: false),
            player: _FakePlayer(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_dynamics');
      expect(find.text('登录后查看青春动态'), findsOneWidget);
      expect(find.text('去登录'), findsOneWidget);
      expect(api.dynamicCalls, 0);
      expect(api.dynamicRecentCalls, 0);
    });

    testWidgets('登录后展示动态与最近访问，校时相对时间、内嵌歌曲可播放、频道可进入详情', (tester) async {
      final api = _FakeYouthApi();
      final player = _FakePlayer();
      final fixedNow = DateTime(2026, 12, 25, 12, 0, 0);
      final clock = ServerClock(localNow: () => fixedNow);
      final tenMinutesAgo = fixedNow.subtract(const Duration(minutes: 30));
      api.dynamicHandler = () async => <String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': <String, dynamic>{
          'list': <dynamic>[
            <String, dynamic>{
              'id': 'd1',
              'title': '周末歌单',
              'content': '分享三首歌',
              'create_time': tenMinutesAgo.millisecondsSinceEpoch ~/ 1000,
              'user': <String, dynamic>{'nickname': '小酷'},
              'songs': <dynamic>[
                _songJson('动态歌曲', hash: 'hd1', mixsongid: 5, fileid: 'fd1'),
              ],
            },
          ],
        },
      };
      api.dynamicRecentHandler = () async => <String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': <String, dynamic>{
          'channels': <dynamic>[
            <String, dynamic>{
              'global_collection_id': 'c1',
              'channel_id': 'c1',
              'name': '常听频道',
              'song_count': 8,
            },
          ],
          'users': <dynamic>[
            <String, dynamic>{
              'userid': 'u1',
              'nickname': '阿酷',
              'signature': '音乐是生活',
            },
          ],
        },
      };

      await tester.pumpWidget(
        _wrap(
          YouthPage(
            api: api,
            auth: _FakeAuth(),
            player: player,
            clock: clock,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_dynamics');

      expect(api.dynamicCalls, 1);
      expect(api.dynamicRecentCalls, 1);
      expect(find.text('最近动态'), findsOneWidget);
      expect(find.text('最近访问'), findsOneWidget);
      expect(find.text('周末歌单'), findsOneWidget);
      expect(find.text('分享三首歌'), findsOneWidget);
      expect(find.text('小酷'), findsOneWidget);
      expect(find.text('30 分钟前'), findsOneWidget);
      expect(find.text('动态歌曲'), findsOneWidget);
      expect(find.text('常听频道'), findsOneWidget);
      expect(find.text('阿酷'), findsOneWidget);
      expect(find.text('音乐是生活'), findsOneWidget);

      await tester.tap(find.text('动态歌曲'));
      await tester.pumpAndSettle();
      expect(player.played.single.title, '动态歌曲');
      expect(player.queues.single?.map((song) => song.title).toList(), ['动态歌曲']);

      await tester.tap(find.text('常听频道'));
      await tester.pumpAndSettle();
      expect(api.detailCalls, contains('c1'));
      expect(
        api.channelSongsCalls.any((call) => call['id'] == 'c1'),
        isTrue,
      );
      expect(find.text('常听频道'), findsWidgets);
    });

    testWidgets('动态失败信封显示错误与重试，重试成功后展示；最近访问空显示占位', (tester) async {
      final api = _FakeYouthApi();
      var attempts = 0;
      api.dynamicHandler = () async {
        attempts++;
        if (attempts == 1) {
          return <String, dynamic>{
            'status': 0,
            'errcode': 401,
            'error': '请先登录',
            'data': <String, dynamic>{},
          };
        }
        return <String, dynamic>{
          'status': 1,
          'data': <String, dynamic>{
            'list': <dynamic>[
              <String, dynamic>{'id': 'd2', 'title': '重试后的动态'},
            ],
          },
        };
      };
      api.dynamicRecentHandler = () async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'channels': <dynamic>[],
          'users': <dynamic>[],
        },
      };

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_dynamics');

      expect(find.textContaining('动态加载失败'), findsOneWidget);
      expect(find.byKey(const ValueKey('youth_recent_empty')), findsOneWidget);
      expect(find.text('暂无青春动态'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('youth_dynamics_retry')));
      await tester.pumpAndSettle();
      expect(find.textContaining('动态加载失败'), findsNothing);
      expect(find.text('重试后的动态'), findsOneWidget);
      expect(find.byKey(const ValueKey('youth_dynamics_empty')), findsNothing);
    });

    testWidgets('动态与最近访问均为空显示空态与刷新', (tester) async {
      final api = _FakeYouthApi();
      api.dynamicHandler = () async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{'list': <dynamic>[]},
      };
      api.dynamicRecentHandler = () async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'channels': <dynamic>[],
          'users': <dynamic>[],
        },
      };

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_dynamics');

      expect(find.text('暂无青春动态'), findsOneWidget);
      expect(find.text('刷新'), findsOneWidget);
      await tester.tap(find.text('刷新'));
      await tester.pumpAndSettle();
      expect(api.dynamicCalls, 2);
      expect(api.dynamicRecentCalls, 2);
    });

    testWidgets('切号后重载动态并丢弃旧响应', (tester) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth(userId: 'u1', revision: 0);
      final oldDynamics = Completer<Map<String, dynamic>>();
      final newDynamics = Completer<Map<String, dynamic>>();
      var dynamicCalls = 0;
      api.dynamicHandler = () {
        dynamicCalls++;
        return dynamicCalls == 1 ? oldDynamics.future : newDynamics.future;
      };
      api.dynamicRecentHandler = () async => <String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'channels': <dynamic>[],
          'users': <dynamic>[],
        },
      };

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: auth, player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('youth_tab_dynamics')),
      );
      await tester.tap(find.byKey(const ValueKey('youth_tab_dynamics')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(api.dynamicCalls, 1);

      auth.update(loggedIn: true, userId: 'u2', revision: 1);
      await tester.pump();
      expect(api.dynamicCalls, 2);

      oldDynamics.complete(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'list': <dynamic>[
            <String, dynamic>{'id': 'old', 'title': '旧账号动态'},
          ],
        },
      });
      await tester.pump();
      await tester.pump();
      expect(find.text('旧账号动态'), findsNothing);

      newDynamics.complete(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'list': <dynamic>[
            <String, dynamic>{'id': 'new', 'title': '新账号动态'},
          ],
        },
      });
      await tester.pumpAndSettle();
      expect(find.text('新账号动态'), findsOneWidget);
      expect(find.text('旧账号动态'), findsNothing);
    });
  });

  group('我的歌曲 Tab', () {
    testWidgets('未登录展示登录引导且不请求用户歌曲', (tester) async {
      final api = _FakeYouthApi();
      await tester.pumpWidget(
        _wrap(
          YouthPage(
            api: api,
            auth: _FakeAuth(loggedIn: false),
            player: _FakePlayer(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_user_songs');
      expect(find.text('登录后查看我的青春歌曲'), findsOneWidget);
      expect(api.userSongsCalls, isEmpty);
    });

    testWidgets('登录后使用当前用户 id 分页加载并可点播播放', (tester) async {
      final api = _FakeYouthApi();
      final player = _FakePlayer();
      api.userSongsHandler = (userId, page, pageSize, listType) async {
        if (page == 1) {
          return _songsPage([
            _songJson('我的歌曲A', hash: 'hA'),
            _songJson('我的歌曲B', hash: 'hB'),
          ], total: 3);
        }
        return _songsPage([_songJson('我的歌曲C', hash: 'hC')], total: 3);
      };

      await tester.pumpWidget(
        _wrap(
          YouthPage(
            api: api,
            auth: _FakeAuth(userId: 'u77'),
            player: player,
            pageSize: 2,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_user_songs');

      expect(api.userSongsCalls.single, <String, Object?>{
        'userId': 'u77',
        'page': 1,
        'pageSize': 2,
        'listType': 0,
      });
      expect(find.text('我的歌曲A'), findsOneWidget);
      expect(find.text('我的歌曲B'), findsOneWidget);
      expect(find.text('我的歌曲C'), findsNothing);
      expect(find.text('加载更多'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('youth_load_more_button')));
      await tester.pumpAndSettle();
      expect(api.userSongsCalls.length, 2);
      expect(api.userSongsCalls[1], <String, Object?>{
        'userId': 'u77',
        'page': 2,
        'pageSize': 2,
        'listType': 0,
      });
      expect(find.text('我的歌曲C'), findsOneWidget);
      expect(find.text('没有更多歌曲了'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('youth_user_song_h:hC')));
      await tester.pumpAndSettle();
      expect(player.played.single.title, '我的歌曲C');
      expect(
        player.queues.single?.map((song) => song.title).toList(),
        ['我的歌曲A', '我的歌曲B', '我的歌曲C'],
      );
    });

    testWidgets('失败信封显示错误并可重试，重试后空数据展示空态', (tester) async {
      final api = _FakeYouthApi();
      var attempts = 0;
      api.userSongsHandler = (userId, page, pageSize, listType) async {
        attempts++;
        if (attempts == 1) {
          return <String, dynamic>{
            'status': 0,
            'errcode': 500,
            'error': '服务异常',
            'data': <String, dynamic>{},
          };
        }
        return _songsPage(<Map<String, dynamic>>[]);
      };

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: _FakeAuth(), player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_user_songs');
      expect(find.text('加载失败'), findsOneWidget);
      expect(find.text('还没有青春歌曲'), findsNothing);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('加载失败'), findsNothing);
      expect(find.text('还没有青春歌曲'), findsOneWidget);
      expect(attempts, 2);
    });

    testWidgets('切号后按新用户 id 重新加载用户歌曲', (tester) async {
      final api = _FakeYouthApi();
      final auth = _FakeAuth(userId: 'u1', revision: 0);
      api.userSongsHandler = (userId, page, pageSize, listType) async {
        return _songsPage([
          _songJson(userId == 'u2' ? '新用户歌曲' : '旧用户歌曲', hash: 'h'),
        ]);
      };

      await tester.pumpWidget(
        _wrap(YouthPage(api: api, auth: auth, player: _FakePlayer())),
      );
      await tester.pumpAndSettle();
      await _tapTab(tester, 'youth_tab_user_songs');
      expect(api.userSongsCalls.single['userId'], 'u1');
      expect(find.text('旧用户歌曲'), findsOneWidget);

      auth.update(loggedIn: true, userId: 'u2', revision: 1);
      await tester.pumpAndSettle();
      expect(api.userSongsCalls.length, 2);
      expect(api.userSongsCalls.last['userId'], 'u2');
      expect(find.text('新用户歌曲'), findsOneWidget);
      expect(find.text('旧用户歌曲'), findsNothing);
    });
  });
}
