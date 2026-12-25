// 视频收藏 / 喜欢页：
// - 未登录登录引导、登录后自动加载；
// - 收藏 Tab 分页（加载更多、防抖、去重、失败重试）；
// - 喜欢的视频按真实返回单页展示（不展示加载更多）；
// - 失败信封 / 异常 / 空数据四态；
// - 点击视频经 videoUrl 取地址后外部打开、重复点击防抖、无 hash 提示；
// - 收藏时间结合校时展示；切号重新加载并丢弃旧响应；宽屏与大字号不溢出。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/server_clock.dart';
import 'package:shiyin_music/ui/pages/video_collection_page.dart';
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

  void setSilently({required bool loggedIn, String? userId, int? revision}) {
    _loggedIn = loggedIn;
    _userId = userId;
    _revision = revision ?? _revision;
  }
}

class _BareAuth extends Fake implements AuthController {
  final List<VoidCallback> _listeners = <VoidCallback>[];

  @override
  void addListener(VoidCallback listener) => _listeners.add(listener);

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);
}

class _FakeLoginPage extends StatelessWidget {
  const _FakeLoginPage({required this.auth, required this.notify});

  final _FakeAuth auth;
  final bool notify;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('模拟登录页')),
      body: Center(
        child: FilledButton(
          onPressed: () {
            if (notify) {
              auth.update(loggedIn: true, userId: 'u1', revision: 1);
            } else {
              auth.setSilently(loggedIn: true, userId: 'u1', revision: 1);
            }
            Navigator.of(context).pop(true);
          },
          child: const Text('模拟登录成功'),
        ),
      ),
    );
  }
}

class _FakeVideoApi extends Fake implements MusicApi {
  final List<Map<String, Object?>> collectCalls = <Map<String, Object?>>[];
  final List<Map<String, Object?>> loveCalls = <Map<String, Object?>>[];
  final List<Map<String, dynamic>> collectResponses = <Map<String, dynamic>>[];
  final List<Object> collectErrors = <Object>[];
  final List<Map<String, dynamic>> loveResponses = <Map<String, dynamic>>[];
  final List<Object> loveErrors = <Object>[];
  final List<String> urlCalls = <String>[];
  final List<Map<String, dynamic>> urlResponses = <Map<String, dynamic>>[];
  final List<Object> urlErrors = <Object>[];
  bool manualCollect = false;
  final List<Completer<Map<String, dynamic>>> collectPending =
      <Completer<Map<String, dynamic>>>[];
  Completer<Map<String, dynamic>>? manualUrl;
  int serverNowCalls = 0;
  Map<String, dynamic>? serverNowResponse;

  @override
  Future<Map<String, dynamic>> userVideoCollect({
    int page = 1,
    int pageSize = 30,
  }) async {
    collectCalls.add(<String, Object?>{'page': page, 'pageSize': pageSize});
    if (manualCollect) {
      final completer = Completer<Map<String, dynamic>>();
      collectPending.add(completer);
      return completer.future;
    }
    if (collectErrors.isNotEmpty) throw collectErrors.removeAt(0);
    if (collectResponses.isNotEmpty) return collectResponses.removeAt(0);
    // 模拟真实通道解包后的形态：成功时为裸 Map（无 status/信封）。
    return <String, dynamic>{'info': <Object>[], 'has_more': 0};
  }

  @override
  Future<Map<String, dynamic>> userVideoLove({int pageSize = 30}) async {
    loveCalls.add(<String, Object?>{'pageSize': pageSize});
    if (loveErrors.isNotEmpty) throw loveErrors.removeAt(0);
    if (loveResponses.isNotEmpty) return loveResponses.removeAt(0);
    return <String, dynamic>{'list': <Object>[], 'total': 0};
  }

  @override
  Future<Map<String, dynamic>> videoUrl(String hash) async {
    urlCalls.add(hash);
    final pending = manualUrl;
    if (pending != null) return pending.future;
    if (urlErrors.isNotEmpty) throw urlErrors.removeAt(0);
    if (urlResponses.isNotEmpty) return urlResponses.removeAt(0);
    return <String, dynamic>{'url': 'https://v.example.com/$hash.mp4'};
  }

  @override
  Future<Map<String, dynamic>> serverNow() async {
    serverNowCalls++;
    return serverNowResponse ?? <String, dynamic>{};
  }
}

/// 真实 `MusicApi` + 假 `ApiClientInterface`：模拟已解包/保留失败信封的通道输出。
class _ScriptedVideoClient extends Fake implements ApiClientInterface {
  _ScriptedVideoClient({required this.getResponses, this.serverNowResponse});

  final List<Object?> getResponses;
  final Object? serverNowResponse;
  final List<String> getPaths = <String>[];
  int postCalls = 0;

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
    if (getResponses.isEmpty) return <Object?>[];
    final next = getResponses.removeAt(0);
    if (next is Exception) throw next;
    return next;
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    postCalls++;
    return serverNowResponse;
  }

  @override
  void close() {}
}

Widget _wrap(Widget child) =>
    MaterialApp(navigatorKey: Toast.navigatorKey, home: child);

Future<void> _flushToast(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
}

Map<String, dynamic> _videoJson(
  String id,
  String title, {
  String? hash,
  String? author = '作者',
  int? duration,
  int? time,
}) => <String, dynamic>{
  'id': id,
  'hash': ?hash,
  'title': title,
  'author_name': ?author,
  'duration': ?duration,
  'collect_time': ?time,
};

Map<String, dynamic> _okList(
  List<Map<String, dynamic>> items, {
  Object? hasMore,
  int? total,
  bool love = false,
}) => <String, dynamic>{
  // 真实通道解包后：成功后端的 data（info/list 等）直接成为根 Map。
  if (love) 'list': items else 'info': items,
  'has_more': ?hasMore,
  'total': ?total,
};

void main() {
  final baseLocal = DateTime(2026, 1, 1, 12);

  ServerClock localClock() => ServerClock(localNow: () => baseLocal);

  ExternalUrlOpener recordingOpener(List<Uri> opened) {
    return (Uri uri) async {
      opened.add(uri);
      return true;
    };
  }

  testWidgets('未登录展示登录引导且不发请求，登录后加载收藏视频', (tester) async {
    final api = _FakeVideoApi();
    api.collectResponses.add(
      _okList([
        _videoJson('v1', '演唱会现场', hash: 'H1', author: '周杰伦', duration: 185),
      ], hasMore: 0),
    );
    final auth = _FakeAuth(loggedIn: false);
    final opened = <Uri>[];

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: auth,
          clock: localClock(),
          openUrl: recordingOpener(opened),
          loginPageBuilder: (context) =>
              _FakeLoginPage(auth: auth, notify: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('登录后查看视频收藏'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    expect(api.collectCalls, isEmpty);
    expect(api.loveCalls, isEmpty);

    await tester.tap(find.text('去登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模拟登录成功'));
    await tester.pumpAndSettle();

    expect(api.collectCalls, hasLength(1));
    expect(api.collectCalls.single, {'page': 1, 'pageSize': 30});
    expect(api.loveCalls, isEmpty);
    expect(find.text('演唱会现场'), findsOneWidget);
    expect(find.text('周杰伦'), findsOneWidget);
    expect(find.text('03:05'), findsOneWidget);
  });

  testWidgets('登录页静默登录返回后仍补一次加载', (tester) async {
    final api = _FakeVideoApi();
    api.collectResponses.add(
      _okList([_videoJson('v1', '静默登录后的视频', hash: 'H1')], hasMore: 0),
    );
    final auth = _FakeAuth(loggedIn: false);

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: auth,
          clock: localClock(),
          openUrl: (_) async => true,
          loginPageBuilder: (context) =>
              _FakeLoginPage(auth: auth, notify: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('去登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模拟登录成功'));
    await tester.pumpAndSettle();

    expect(api.collectCalls, hasLength(1));
    expect(find.text('静默登录后的视频'), findsOneWidget);
  });

  testWidgets('收藏时间结合校时展示相对时间', (tester) async {
    final base = DateTime(2026, 1, 1, 12);
    final serverNow = base.add(const Duration(hours: 1));
    final api = _FakeVideoApi()
      ..serverNowResponse = <String, dynamic>{
        'time': serverNow.millisecondsSinceEpoch,
      }
      ..collectResponses.add(
        _okList([
          _videoJson(
            'v1',
            '校时视频',
            hash: 'H1',
            time:
                serverNow
                    .subtract(const Duration(minutes: 30))
                    .millisecondsSinceEpoch ~/
                1000,
          ),
        ], hasMore: 0),
      );
    final clock = ServerClock(localNow: () => base);

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _FakeAuth(),
          clock: clock,
          openUrl: (_) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(api.serverNowCalls, 1);
    expect(clock.hasSynced, isTrue);
    expect(find.text('30 分钟前收藏'), findsOneWidget);
  });

  testWidgets('收藏视频分页：加载更多追加、去重、重复点击防抖', (tester) async {
    final api = _FakeVideoApi();
    api.collectResponses.add(
      _okList(
        [
          _videoJson('v1', '视频一', hash: 'H1'),
          _videoJson('v2', '视频二', hash: 'H2'),
        ],
        total: 3,
        hasMore: 1,
      ),
    );

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _FakeAuth(),
          pageSize: 2,
          clock: localClock(),
          openUrl: (_) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(api.collectCalls, [
      {'page': 1, 'pageSize': 2},
    ]);
    expect(find.text('视频一'), findsOneWidget);
    expect(find.text('视频二'), findsOneWidget);
    expect(find.text('加载更多'), findsOneWidget);

    // 第 2 页手动挂起：同帧连点两次「加载更多」只应发一次请求。
    api.manualCollect = true;
    await tester.tap(find.text('加载更多'));
    await tester.tap(find.text('加载更多'));
    await tester.pump();
    expect(api.collectCalls, hasLength(2));
    expect(api.collectCalls.last, {'page': 2, 'pageSize': 2});
    expect(api.collectPending, hasLength(1));

    // 第 2 页返回重复的 v2 + 新的 v3：列表去重后追加。
    api.collectPending.single.complete(
      _okList(
        [
          _videoJson('v2', '视频二', hash: 'H2'),
          _videoJson('v3', '视频三', hash: 'H3'),
        ],
        total: 3,
        hasMore: 0,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('视频二'), findsOneWidget);
    expect(find.text('视频三'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    expect(find.text('没有更多视频了'), findsOneWidget);
  });

  testWidgets('加载更多失败展示重试并可恢复', (tester) async {
    final api = _FakeVideoApi();
    api.collectResponses.addAll([
      _okList(
        [
          _videoJson('v1', '视频一', hash: 'H1'),
          _videoJson('v2', '视频二', hash: 'H2'),
        ],
        total: 3,
        hasMore: 1,
      ),
      {
        'status': 0,
        'errcode': 1001,
        'error': '加载更多失败原因',
        'data': <String, dynamic>{},
      },
      _okList([_videoJson('v3', '视频三', hash: 'H3')], total: 3, hasMore: 0),
    ]);

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _FakeAuth(),
          pageSize: 2,
          clock: localClock(),
          openUrl: (_) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();

    expect(api.collectCalls, hasLength(2));
    expect(api.collectCalls.last, {'page': 2, 'pageSize': 2});
    expect(find.text('加载更多失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('视频一'), findsOneWidget);
    expect(find.text('视频三'), findsNothing);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(api.collectCalls, hasLength(3));
    expect(api.collectCalls.last, {'page': 2, 'pageSize': 2});
    expect(find.text('加载更多失败'), findsNothing);
    expect(find.text('视频三'), findsOneWidget);
    expect(find.text('没有更多视频了'), findsOneWidget);
  });

  testWidgets('首次加载失败信封可重试；空数据为空态（区分失败与空）', (tester) async {
    final api = _FakeVideoApi();
    api.collectResponses.addAll([
      {
        'status': 0,
        'errcode': 1001,
        'error': '上游校验失败',
        'data': <String, dynamic>{},
      },
      _okList(const [], hasMore: 0),
    ]);

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _FakeAuth(),
          clock: localClock(),
          openUrl: (_) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('上游校验失败'), findsOneWidget);
    expect(find.text('还没有收藏的视频'), findsNothing);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(find.text('还没有收藏的视频'), findsOneWidget);
    expect(find.text('加载失败'), findsNothing);
    expect(api.collectCalls, hasLength(2));
  });

  testWidgets('首次加载异常转为友好文案并可重试', (tester) async {
    final api = _FakeVideoApi();
    api.collectErrors.add(Exception('SocketException: failed host lookup'));
    api.collectResponses.add(
      _okList([_videoJson('v1', '重试后的视频', hash: 'H1')], hasMore: 0),
    );

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _FakeAuth(),
          clock: localClock(),
          openUrl: (_) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('网络连接失败，请检查网络设置后重试'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('重试后的视频'), findsOneWidget);
    expect(api.collectCalls, hasLength(2));
  });

  testWidgets('喜欢的视频 Tab：按真实返回单页展示，不展示加载更多，切换不重复请求', (tester) async {
    final api = _FakeVideoApi();
    api.collectResponses.add(_okList(const [], hasMore: 0));
    api.loveResponses.add(
      _okList(
        [
          _videoJson('l1', '喜欢的视频一', hash: 'LH1', author: '作者甲'),
          _videoJson('l2', '喜欢的视频二', hash: 'LH2', author: '作者乙'),
        ],
        total: 10,
        love: true,
      ),
    );

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _FakeAuth(),
          clock: localClock(),
          openUrl: (_) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有收藏的视频'), findsOneWidget);
    expect(api.loveCalls, isEmpty);

    await tester.tap(find.text('喜欢的视频'));
    await tester.pumpAndSettle();

    expect(api.loveCalls, [
      {'pageSize': 30},
    ]);
    expect(find.text('喜欢的视频一'), findsOneWidget);
    expect(find.text('喜欢的视频二'), findsOneWidget);
    expect(find.text('仅展示最近 2 条视频'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);

    await tester.tap(find.text('收藏的视频'));
    await tester.pumpAndSettle();
    expect(api.collectCalls, hasLength(1));
    expect(find.text('还没有收藏的视频'), findsOneWidget);

    await tester.tap(find.text('喜欢的视频'));
    await tester.pumpAndSettle();
    expect(api.loveCalls, hasLength(1));
    expect(find.text('喜欢的视频一'), findsOneWidget);
  });

  testWidgets('喜欢的视频加载失败可重试，空数据显示空态', (tester) async {
    final api = _FakeVideoApi();
    api.collectResponses.add(_okList(const [], hasMore: 0));
    api.loveResponses.addAll([
      {
        'status': 0,
        'errcode': 500,
        'errmsg': '喜欢列表不可用',
        'data': <String, dynamic>{},
      },
      _okList(const [], total: 0, love: true),
    ]);

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _FakeAuth(),
          clock: localClock(),
          openUrl: (_) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('喜欢的视频'));
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('喜欢列表不可用'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(api.loveCalls, hasLength(2));
    expect(find.text('还没有喜欢的视频'), findsOneWidget);
  });

  testWidgets('点击视频：取地址后外部打开、重复点击防抖、无 hash 提示、地址失败不打开', (tester) async {
    final api = _FakeVideoApi();
    api.collectResponses.add(
      _okList(
        [_videoJson('v1', '可播放视频', hash: 'HASH_A'), _videoJson('v2', '无地址视频')],
        total: 2,
        hasMore: 0,
      ),
    );
    final opened = <Uri>[];
    final pending = Completer<Map<String, dynamic>>();
    api.manualUrl = pending;

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _FakeAuth(),
          clock: localClock(),
          openUrl: recordingOpener(opened),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 同帧连点两次只发一次 videoUrl 请求。
    await tester.tap(find.text('可播放视频'));
    await tester.tap(find.text('可播放视频'));
    await tester.pump();
    expect(api.urlCalls, ['HASH_A']);
    expect(opened, isEmpty);

    pending.complete({'url': 'https://v.example.com/a.mp4'});
    await tester.pumpAndSettle();
    expect(opened.map((uri) => uri.toString()), [
      'https://v.example.com/a.mp4',
    ]);

    // 无 hash：不请求 videoUrl，仅轻提示。
    api.manualUrl = null;
    await tester.tap(find.text('无地址视频'));
    await tester.pump();
    expect(api.urlCalls, hasLength(1));
    expect(opened, hasLength(1));
    expect(find.text('该视频暂不支持播放'), findsOneWidget);
    await _flushToast(tester);

    // 失败信封：不调用外部打开并提示。
    api.urlResponses.add({
      'status': 0,
      'errcode': 1,
      'data': {'url': 'https://v.example.com/a.mp4'},
    });
    await tester.tap(find.text('可播放视频'));
    await tester.pumpAndSettle();
    expect(api.urlCalls, ['HASH_A', 'HASH_A']);
    expect(opened, hasLength(1));
    expect(find.text('视频地址获取失败，请稍后重试'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('外部打开返回 false 时提示无法打开', (tester) async {
    final api = _FakeVideoApi();
    api.collectResponses.add(
      _okList([_videoJson('v1', '视频一', hash: 'H1')], hasMore: 0),
    );

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _FakeAuth(),
          clock: localClock(),
          openUrl: (_) async => false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('视频一'));
    await tester.pumpAndSettle();
    expect(find.text('无法打开视频链接'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('切号重新加载并丢弃旧响应；登出回到登录引导', (tester) async {
    final api = _FakeVideoApi()..manualCollect = true;
    final auth = _FakeAuth(loggedIn: true, userId: 'u1', revision: 0);

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: auth,
          clock: localClock(),
          openUrl: (_) async => true,
        ),
      ),
    );
    await tester.pump();
    expect(api.collectCalls, hasLength(1));
    expect(api.collectPending, hasLength(1));

    auth.update(loggedIn: true, userId: 'u2', revision: 1);
    await tester.pump();
    expect(api.collectCalls, hasLength(2));
    expect(api.collectPending, hasLength(2));

    api.collectPending[0].complete(
      _okList([_videoJson('v1', '账号一视频', hash: 'H1')], hasMore: 0),
    );
    await tester.pump();
    expect(find.text('账号一视频'), findsNothing);

    api.collectPending[1].complete(
      _okList([_videoJson('v2', '账号二视频', hash: 'H2')], hasMore: 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('账号二视频'), findsOneWidget);
    expect(find.text('账号一视频'), findsNothing);

    auth.update(loggedIn: false, userId: null, revision: 2);
    await tester.pumpAndSettle();
    expect(find.text('登录后查看视频收藏'), findsOneWidget);
    expect(find.text('账号二视频'), findsNothing);
  });

  testWidgets('测试 Fake 未实现登录字段时按未登录处理且不崩溃', (tester) async {
    final api = _FakeVideoApi();
    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _BareAuth(),
          clock: localClock(),
          openUrl: (_) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('登录后查看视频收藏'), findsOneWidget);
    expect(api.collectCalls, isEmpty);
    expect(api.loveCalls, isEmpty);
  });

  testWidgets('宽屏网格与大字号布局不溢出', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _FakeVideoApi();
    api.collectResponses.add(
      _okList(
        List<Map<String, dynamic>>.generate(
          6,
          (i) => _videoJson(
            'v$i',
            '这是一个比较长的视频标题第$i个',
            hash: 'H$i',
            author: '作者名字很长很长$i',
            duration: 185,
            time: baseLocal.millisecondsSinceEpoch ~/ 1000 - 3600,
          ),
        ),
        total: 6,
        hasMore: 0,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: Toast.navigatorKey,
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(1200, 800),
            textScaler: TextScaler.linear(1.6),
          ),
          child: VideoCollectionPage(
            api: api,
            auth: _FakeAuth(),
            pageSize: 6,
            clock: localClock(),
            openUrl: (_) async => true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('这是一个比较长的视频标题'), findsWidgets);
    expect(find.text('1 小时前收藏'), findsWidgets);
  });

  testWidgets('移动端窄屏大字号列表不溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _FakeVideoApi();
    api.collectResponses.add(
      _okList(
        [
          _videoJson(
            'v1',
            '移动端视频一很长的标题',
            hash: 'H1',
            author: '某个很长的作者名字',
            duration: 185,
            time: baseLocal.millisecondsSinceEpoch ~/ 1000 - 7200,
          ),
          _videoJson('v2', '移动端视频二', hash: 'H2'),
        ],
        total: 2,
        hasMore: 0,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: Toast.navigatorKey,
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 640),
            textScaler: TextScaler.linear(1.4),
          ),
          child: VideoCollectionPage(
            api: api,
            auth: _FakeAuth(),
            clock: localClock(),
            openUrl: (_) async => true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('移动端视频一很长的标题'), findsOneWidget);
    expect(find.text('2 小时前收藏'), findsOneWidget);
  });

  testWidgets('真实 MusicApi 链路：失败信封显示失败/重试而非空态；解包后的裸列表与裸 Map 均正常解析', (
    tester,
  ) async {
    final base = DateTime(2026, 1, 1, 12);
    final serverNow = base.add(const Duration(hours: 1));
    final client = _ScriptedVideoClient(
      getResponses: <Object?>[
        // 收藏首次：上游失败信封经 unwrapData 保留原样。
        {'status': 0, 'errcode': 20028, 'data': <String, dynamic>{}},
        // 收藏重试：解包后的裸 List（MusicApi 包装为 {'data': [...]}）。
        <Object?>[
          {
            'id': 'v1',
            'hash': 'REAL_H1',
            'title': '真实链路视频',
            'author_name': '周杰伦',
            'duration': 185,
            'collect_time':
                serverNow
                    .subtract(const Duration(minutes: 20))
                    .millisecondsSinceEpoch ~/
                1000,
          },
        ],
        // 喜欢 Tab：解包后的裸 Map。
        {
          'list': [
            {
              'id': 'l1',
              'hash': 'LIKE_H1',
              'title': '真实链路的喜欢视频',
              'author_name': '作者甲',
            },
          ],
          'total': 1,
        },
      ],
      // 解包后的裸 int 时间戳（毫秒）。
      serverNowResponse: serverNow.millisecondsSinceEpoch,
    );
    final api = MusicApi(client);
    final clock = ServerClock(localNow: () => base);

    await tester.pumpWidget(
      _wrap(
        VideoCollectionPage(
          api: api,
          auth: _FakeAuth(),
          clock: clock,
          openUrl: (_) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(client.getPaths, ['/user/video/collect']);
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('还没有收藏的视频'), findsNothing);
    expect(clock.hasSynced, isTrue);
    expect(clock.offset, const Duration(hours: 1));
    expect(client.postCalls, 1);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(client.getPaths, ['/user/video/collect', '/user/video/collect']);
    expect(find.text('真实链路视频'), findsOneWidget);
    expect(find.text('20 分钟前收藏'), findsOneWidget);
    expect(find.text('加载失败'), findsNothing);

    await tester.tap(find.text('喜欢的视频'));
    await tester.pumpAndSettle();

    expect(client.getPaths, [
      '/user/video/collect',
      '/user/video/collect',
      '/user/video/love',
    ]);
    expect(find.text('真实链路的喜欢视频'), findsOneWidget);
    expect(find.text('还没有喜欢的视频'), findsNothing);
    expect(client.postCalls, 1);
  });
}
