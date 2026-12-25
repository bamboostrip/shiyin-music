// 关注消息页：
// - 未登录登录引导、登录后自动加载；
// - 无 artistId 时按歌手 ID 查询引导与切换歌手；
// - 失败信封与空数据区分、异常友好提示与重试；
// - 列表展示与校时相对时间、点击可映射歌曲播放；
// - 切号重新加载并丢弃旧响应、登出回引导；
// - 加载中刷新/提交防抖。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/server_clock.dart';
import 'package:shiyin_music/ui/pages/follow_message_page.dart';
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

/// 未实现 isLoggedIn/currentUserId/identityRevision 的测试替身：页面需按未登录兜底。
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

class _FakePlayer extends Fake implements PlayerController {
  final List<Song> played = <Song>[];
  final List<List<Song>?> queues = <List<Song>?>[];

  @override
  Song? get currentSong => null;

  @override
  bool get isPlaying => false;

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
}

class _FakeFollowApi extends Fake implements MusicApi {
  final List<Map<String, Object?>> followCalls = <Map<String, Object?>>[];
  final List<Map<String, dynamic>> responses = <Map<String, dynamic>>[];
  final List<Object> errors = <Object>[];
  bool manual = false;
  final List<Completer<Map<String, dynamic>>> pending =
      <Completer<Map<String, dynamic>>>[];
  int serverNowCalls = 0;
  Map<String, dynamic>? serverNowResponse;

  @override
  Future<Map<String, dynamic>> userFollowMessage(
    String artistId, {
    int pageSize = 30,
  }) async {
    followCalls.add(<String, Object?>{
      'artistId': artistId,
      'pageSize': pageSize,
    });
    if (manual) {
      final completer = Completer<Map<String, dynamic>>();
      pending.add(completer);
      return completer.future;
    }
    if (errors.isNotEmpty) throw errors.removeAt(0);
    if (responses.isNotEmpty) return responses.removeAt(0);
    // 模拟真实通道解包后的形态：成功时为裸 Map（无 status/信封）。
    return <String, dynamic>{'messages': <Object>[]};
  }

  @override
  Future<Map<String, dynamic>> serverNow() async {
    serverNowCalls++;
    return serverNowResponse ?? <String, dynamic>{};
  }
}

/// 真实 `MusicApi` + 假 `ApiClientInterface`：模拟已解包/保留失败信封的通道输出。
class _ScriptedFollowClient extends Fake implements ApiClientInterface {
  _ScriptedFollowClient({required this.getResponses, this.serverNowResponse});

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
    if (getResponses.isEmpty) return <String, dynamic>{'messages': <Object>[]};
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

void main() {
  final baseLocal = DateTime(2026, 1, 1, 12);

  ServerClock localClock() => ServerClock(localNow: () => baseLocal);

  // 真实通道解包后：成功后端返回的 data（含 messages）直接成为根 Map。
  Map<String, dynamic> messagesResponse(List<Map<String, dynamic>> messages) =>
      <String, dynamic>{'messages': messages};

  testWidgets('未登录展示登录引导且不发请求，登录后自动加载', (tester) async {
    final api = _FakeFollowApi();
    api.responses.add(
      messagesResponse([
        {
          'title': '新歌来了',
          'song': {'songname': '晴天', 'hash': 'H1'},
        },
      ]),
    );
    final auth = _FakeAuth(loggedIn: false);

    await tester.pumpWidget(
      _wrap(
        FollowMessagePage(
          api: api,
          auth: auth,
          artistId: '3520',
          clock: localClock(),
          loginPageBuilder: (context) =>
              _FakeLoginPage(auth: auth, notify: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('登录后查看关注消息'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    expect(api.followCalls, isEmpty);

    await tester.tap(find.text('去登录'));
    await tester.pumpAndSettle();
    expect(find.text('模拟登录页'), findsOneWidget);
    await tester.tap(find.text('模拟登录成功'));
    await tester.pumpAndSettle();

    expect(api.followCalls, hasLength(1));
    expect(api.followCalls.single['artistId'], '3520');
    expect(api.followCalls.single['pageSize'], 30);
    expect(find.text('晴天'), findsOneWidget);
  });

  testWidgets('登录页静默登录（未通知监听）返回后仍会补一次加载', (tester) async {
    final api = _FakeFollowApi();
    api.responses.add(
      messagesResponse([
        {'title': '静默登录后的消息'},
      ]),
    );
    final auth = _FakeAuth(loggedIn: false);

    await tester.pumpWidget(
      _wrap(
        FollowMessagePage(
          api: api,
          auth: auth,
          artistId: '3520',
          clock: localClock(),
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

    expect(api.followCalls, hasLength(1));
    expect(find.text('静默登录后的消息'), findsOneWidget);
  });

  testWidgets('无 artistId 时展示输入引导，提交后加载并支持切换歌手', (tester) async {
    final api = _FakeFollowApi();
    api.responses.addAll([
      messagesResponse([
        {
          'title': '歌手 3520 的新歌',
          'song': {'songname': '晴天', 'hash': 'H1'},
        },
      ]),
      messagesResponse([
        {
          'title': '歌手 999 的新歌',
          'song': {'songname': '稻香', 'hash': 'H2'},
        },
      ]),
    ]);
    final auth = _FakeAuth();

    await tester.pumpWidget(
      _wrap(FollowMessagePage(api: api, auth: auth, clock: localClock())),
    );
    await tester.pumpAndSettle();

    expect(find.text('查看关注消息'), findsOneWidget);
    expect(api.followCalls, isEmpty);

    await tester.enterText(find.byType(TextField), '3520');
    await tester.tap(find.text('查看消息'));
    await tester.pumpAndSettle();

    expect(api.followCalls, hasLength(1));
    expect(api.followCalls.single['artistId'], '3520');
    expect(find.text('晴天'), findsOneWidget);
    expect(find.text('歌手 3520'), findsOneWidget);

    await tester.tap(find.byTooltip('切换歌手'));
    await tester.pumpAndSettle();
    expect(find.text('查看关注消息'), findsOneWidget);
    expect(find.text('晴天'), findsNothing);

    await tester.enterText(find.byType(TextField), '999');
    await tester.tap(find.text('查看消息'));
    await tester.pumpAndSettle();

    expect(api.followCalls, hasLength(2));
    expect(api.followCalls.last['artistId'], '999');
    expect(find.text('稻香'), findsOneWidget);
    expect(find.text('晴天'), findsNothing);
  });

  testWidgets('空歌手 ID 提示且不发请求；加载中重复提交只请求一次', (tester) async {
    final api = _FakeFollowApi()..manual = true;
    final auth = _FakeAuth();

    await tester.pumpWidget(
      _wrap(FollowMessagePage(api: api, auth: auth, clock: localClock())),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('查看消息'));
    await tester.pump();
    expect(find.text('请输入歌手 ID'), findsOneWidget);
    expect(api.followCalls, isEmpty);
    await _flushToast(tester);

    await tester.enterText(find.byType(TextField), '3520');
    await tester.tap(find.text('查看消息'));
    await tester.tap(find.text('查看消息'));
    await tester.pump();
    expect(api.followCalls, hasLength(1));
    expect(api.pending, hasLength(1));

    api.pending.single.complete(
      messagesResponse([
        {'title': '加载完成'},
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('加载完成'), findsOneWidget);
  });

  testWidgets('正常展示消息列表并播放可映射歌曲；相对时间使用校时后的时间', (tester) async {
    final base = DateTime(2026, 1, 1, 12);
    final serverNow = base.add(const Duration(hours: 1));
    final api = _FakeFollowApi()
      ..serverNowResponse = <String, dynamic>{
        'time': serverNow.millisecondsSinceEpoch,
      }
      ..responses.add(
        messagesResponse([
          {
            'id': 'm1',
            'msg': '新歌上线',
            'time':
                serverNow
                    .subtract(const Duration(minutes: 30))
                    .millisecondsSinceEpoch ~/
                1000,
            'song': {
              'songname': '晴天',
              'author_name': '周杰伦',
              'hash': 'HASH_A',
              'mixsongid': 101,
              'timelength': 269000,
              'sizable_cover': 'https://img.example.com/{size}/a.jpg',
            },
          },
          {
            'id': 'm2',
            'title': '直播预告',
            'msg': '今晚八点直播',
            'addtime':
                serverNow
                    .subtract(const Duration(hours: 3))
                    .millisecondsSinceEpoch ~/
                1000,
          },
        ]),
      );
    final auth = _FakeAuth();
    final player = _FakePlayer();
    final clock = ServerClock(localNow: () => base);

    await tester.pumpWidget(
      _wrap(
        FollowMessagePage(
          api: api,
          auth: auth,
          player: player,
          artistId: '3520',
          artistName: '周杰伦',
          clock: clock,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(api.followCalls.single['artistId'], '3520');
    expect(api.serverNowCalls, 1);
    expect(clock.hasSynced, isTrue);
    expect(find.text('晴天'), findsOneWidget);
    expect(find.text('新歌上线'), findsOneWidget);
    expect(find.text('04:29'), findsOneWidget);
    expect(find.text('30 分钟前'), findsOneWidget);
    expect(find.text('直播预告'), findsOneWidget);
    expect(find.text('今晚八点直播'), findsOneWidget);
    expect(find.text('3 小时前'), findsOneWidget);
    expect(find.text('点击播放'), findsOneWidget);

    await tester.tap(find.text('晴天'));
    await tester.pump();
    expect(player.played, hasLength(1));
    expect(player.played.single.title, '晴天');
    expect(player.played.single.hash, 'HASH_A');
    expect(player.played.single.artist, '周杰伦');
    expect(player.queues.single, hasLength(1));
    await tester.pumpAndSettle();
  });

  testWidgets('空数据展示空态；失败信封展示错误并可重试（区分失败与空）', (tester) async {
    final api = _FakeFollowApi();
    api.responses.addAll([
      {
        'status': 0,
        'errcode': 1001,
        'error': '上游校验失败',
        'data': <String, dynamic>{},
      },
      messagesResponse(const []),
    ]);
    final auth = _FakeAuth();

    await tester.pumpWidget(
      _wrap(
        FollowMessagePage(
          api: api,
          auth: auth,
          artistId: '3520',
          clock: localClock(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('上游校验失败'), findsOneWidget);
    expect(find.text('暂无关注消息'), findsNothing);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(find.text('暂无关注消息'), findsOneWidget);
    expect(find.text('加载失败'), findsNothing);
    expect(api.followCalls, hasLength(2));
  });

  testWidgets('网络异常转为友好提示并可重试', (tester) async {
    final api = _FakeFollowApi();
    api.errors.add(Exception('network timeout'));
    api.responses.add(
      messagesResponse([
        {'title': '重试成功'},
      ]),
    );
    final auth = _FakeAuth();

    await tester.pumpWidget(
      _wrap(
        FollowMessagePage(
          api: api,
          auth: auth,
          artistId: '3520',
          clock: localClock(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('请求超时，请检查网络后重试'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('重试成功'), findsOneWidget);
    expect(api.followCalls, hasLength(2));
  });

  testWidgets('加载中刷新按钮禁用，不重复请求', (tester) async {
    final api = _FakeFollowApi()..manual = true;
    final auth = _FakeAuth();

    await tester.pumpWidget(
      _wrap(
        FollowMessagePage(
          api: api,
          auth: auth,
          artistId: '3520',
          clock: localClock(),
        ),
      ),
    );
    await tester.pump();
    expect(api.followCalls, hasLength(1));

    final refreshFinder = find.widgetWithIcon(
      IconButton,
      Icons.refresh_rounded,
    );
    expect(refreshFinder, findsOneWidget);
    expect(tester.widget<IconButton>(refreshFinder).onPressed, isNull);

    api.pending.single.complete(
      messagesResponse([
        {'title': '第一条'},
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('第一条'), findsOneWidget);
    expect(tester.widget<IconButton>(refreshFinder).onPressed, isNotNull);

    await tester.tap(refreshFinder);
    await tester.pump();
    expect(api.followCalls, hasLength(2));
    expect(tester.widget<IconButton>(refreshFinder).onPressed, isNull);

    api.pending.last.complete(
      messagesResponse([
        {'title': '第二条'},
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('第二条'), findsOneWidget);
    expect(find.text('第一条'), findsNothing);
  });

  testWidgets('切号重新加载并丢弃旧响应；登出回到登录引导', (tester) async {
    final api = _FakeFollowApi()..manual = true;
    final auth = _FakeAuth(loggedIn: true, userId: 'u1', revision: 0);

    await tester.pumpWidget(
      _wrap(
        FollowMessagePage(
          api: api,
          auth: auth,
          artistId: '3520',
          clock: localClock(),
        ),
      ),
    );
    await tester.pump();
    expect(api.followCalls, hasLength(1));
    expect(api.pending, hasLength(1));

    auth.update(loggedIn: true, userId: 'u2', revision: 1);
    await tester.pump();
    expect(api.followCalls, hasLength(2));
    expect(api.pending, hasLength(2));

    api.pending[0].complete(
      messagesResponse([
        {'title': '账号一消息'},
      ]),
    );
    await tester.pump();
    expect(find.text('账号一消息'), findsNothing);

    api.pending[1].complete(
      messagesResponse([
        {'title': '账号二消息'},
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('账号二消息'), findsOneWidget);
    expect(find.text('账号一消息'), findsNothing);

    auth.update(loggedIn: false, userId: null, revision: 2);
    await tester.pumpAndSettle();
    expect(find.text('登录后查看关注消息'), findsOneWidget);
    expect(find.text('账号二消息'), findsNothing);
  });

  testWidgets('测试 Fake 未实现登录字段时按未登录处理且不崩溃', (tester) async {
    final api = _FakeFollowApi();
    await tester.pumpWidget(
      _wrap(
        FollowMessagePage(
          api: api,
          auth: _BareAuth(),
          artistId: '3520',
          clock: localClock(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('登录后查看关注消息'), findsOneWidget);
    expect(api.followCalls, isEmpty);
  });

  testWidgets('宽屏与大字号下布局不溢出', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _FakeFollowApi();
    api.responses.add(
      messagesResponse([
        {
          'title': '很长的消息标题' * 8,
          'msg': '很长的消息正文内容' * 8,
          'song': {
            'songname': '很长的歌曲名称' * 6,
            'author_name': '很多字的歌手名' * 4,
            'hash': 'H_LONG',
            'timelength': 200000,
          },
        },
      ]),
    );

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: Toast.navigatorKey,
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(1200, 800),
            textScaler: TextScaler.linear(1.6),
          ),
          child: FollowMessagePage(
            api: api,
            auth: _FakeAuth(),
            artistId: '3520',
            clock: localClock(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('很长的歌曲名称'), findsOneWidget);
  });

  testWidgets('真实 MusicApi 链路：失败信封显示失败/重试而非空态；解包后的裸列表可解析并完成校时', (tester) async {
    final base = DateTime(2026, 1, 1, 12);
    final serverNow = base.add(const Duration(hours: 1));
    final client = _ScriptedFollowClient(
      getResponses: <Object?>[
        // 上游失败信封经 unwrapData 保留原样。
        {'status': 0, 'errcode': 20028, 'data': <String, dynamic>{}},
        // 重试成功：解包后的裸 List（MusicApi 包装为 {'data': [...]}）。
        <Object?>[
          {
            'title': '真实链路消息',
            'time':
                serverNow
                    .subtract(const Duration(minutes: 10))
                    .millisecondsSinceEpoch ~/
                1000,
            'song': {'songname': '晴天', 'hash': 'REAL_H1'},
          },
        ],
      ],
      // 解包后的裸 int 时间戳（毫秒）。
      serverNowResponse: serverNow.millisecondsSinceEpoch,
    );
    final api = MusicApi(client);
    final clock = ServerClock(localNow: () => base);

    await tester.pumpWidget(
      _wrap(
        FollowMessagePage(
          api: api,
          auth: _FakeAuth(),
          artistId: '3520',
          clock: clock,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(client.getPaths, ['/user/follow/message']);
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('暂无关注消息'), findsNothing);
    expect(clock.hasSynced, isTrue);
    expect(clock.offset, const Duration(hours: 1));
    expect(client.postCalls, 1);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(client.getPaths, ['/user/follow/message', '/user/follow/message']);
    expect(find.text('晴天'), findsOneWidget);
    expect(find.text('10 分钟前'), findsOneWidget);
    expect(find.text('加载失败'), findsNothing);
    expect(client.postCalls, 1);
  });

  testWidgets('真实 MusicApi 链路：解包后的裸 Map 正常解析', (tester) async {
    final base = DateTime(2026, 1, 1, 12);
    final client = _ScriptedFollowClient(
      getResponses: <Object?>[
        {
          'messages': [
            {
              'title': '裸 Map 消息',
              'song': {'songname': '稻香', 'hash': 'REAL_H2'},
            },
          ],
        },
      ],
      serverNowResponse: base.millisecondsSinceEpoch,
    );
    final api = MusicApi(client);
    final clock = ServerClock(localNow: () => base);

    await tester.pumpWidget(
      _wrap(
        FollowMessagePage(
          api: api,
          auth: _FakeAuth(),
          artistId: '3520',
          clock: clock,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('稻香'), findsOneWidget);
    expect(find.text('暂无关注消息'), findsNothing);
    expect(clock.hasSynced, isTrue);
  });
}
