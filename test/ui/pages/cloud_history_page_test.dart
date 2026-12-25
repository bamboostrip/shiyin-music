// 云端播放记录 / 听歌时光机页面：
// - 未登录登录引导、登录后自动加载；
// - 失败信封（ApiException）与空数据区分；
// - cursor(bp)+hasMore 分页、墓碑(op=0)过滤、加载更多失败重试；
// - 删除确认、成功后本地移除、失败（accepted=false / 异常）保留并提示；
// - 登录/切号后重新加载并丢弃旧响应；
// - 列表项映射为 Song 后可播放。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/cloud_history_page.dart';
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

  /// 只改状态、不通知监听（模拟测试替身未 notify 的情形）。
  void setSilently({required bool loggedIn, String? userId, int? revision}) {
    _loggedIn = loggedIn;
    _userId = userId;
    _revision = revision ?? _revision;
  }
}

/// 模拟登录页：登录成功时更新 auth 并自动 pop(true)（与真实 LoginPage 一致）。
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

class _FakeCloudHistoryApi extends Fake implements MusicApi {
  final List<Map<String, Object?>> historyCalls = <Map<String, Object?>>[];
  final List<Map<String, Object?>> deleteCalls = <Map<String, Object?>>[];
  final Map<String?, CloudPlayHistoryPage> pages =
      <String?, CloudPlayHistoryPage>{};
  final Map<String?, Object> pageErrors = <String?, Object>{};
  final Set<String?> failOnceBps = <String?>{};
  Object? deleteError;
  YouthPlayHistoryUploadResult deleteResult =
      const YouthPlayHistoryUploadResult(accepted: true);

  @override
  Future<CloudPlayHistoryPage> youthPlayHistory({
    String? bp,
    int deviceType = 1,
  }) async {
    historyCalls.add(<String, Object?>{'bp': bp, 'deviceType': deviceType});
    if (failOnceBps.remove(bp)) {
      throw Exception('network timeout');
    }
    final error = pageErrors[bp];
    if (error != null) throw error;
    return pages[bp] ?? const CloudPlayHistoryPage();
  }

  @override
  Future<YouthPlayHistoryUploadResult> removeYouthPlayHistory(
    String mixSongId, {
    int? operatedAt,
  }) async {
    deleteCalls.add(<String, Object?>{
      'mixSongId': mixSongId,
      'operatedAt': operatedAt,
    });
    final error = deleteError;
    if (error != null) throw error;
    return deleteResult;
  }
}

/// 走真实 [MusicApi.youthPlayHistory] 的信封校验，验证失败信封不被当成空数据。
class _ScriptedEnvelopeClient implements ApiClientInterface {
  _ScriptedEnvelopeClient(this.responses);

  final List<Object> responses;
  int calls = 0;

  @override
  String? token;
  @override
  String? t1;
  @override
  String? sessionId;

  @override
  Future<dynamic> get(String path, [Map<String, Object?> query = const {}]) {
    return getEnvelope(path, query);
  }

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) async {
    calls++;
    if (responses.isEmpty) return <String, dynamic>{'status': 1, 'err_code': 0};
    final next = responses.removeAt(0);
    if (next is Exception) throw next;
    return next;
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async => <String, dynamic>{'status': 1, 'err_code': 0};

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async => <String, dynamic>{'status': 1, 'err_code': 0};

  @override
  void close() {}
}

class _ManualPageApi extends Fake implements MusicApi {
  final List<Completer<CloudPlayHistoryPage>> pending =
      <Completer<CloudPlayHistoryPage>>[];

  @override
  Future<CloudPlayHistoryPage> youthPlayHistory({
    String? bp,
    int deviceType = 1,
  }) {
    final completer = Completer<CloudPlayHistoryPage>();
    pending.add(completer);
    return completer.future;
  }
}

CloudPlayHistoryItem _item({
  required int? mixSongId,
  required String name,
  required String hash,
  int playedAt = 1735123200,
  int op = 1,
  int playCount = 1,
  String? historyId,
}) {
  return CloudPlayHistoryItem(
    mixSongId: mixSongId,
    playedAtUnixSeconds: playedAt,
    playCount: playCount,
    operation: op,
    historyId: historyId,
    info: CloudPlayHistorySongInfo(
      name: name,
      singerText: '歌手$name',
      hash: hash,
      durationMs: 200000,
      mixSongId: mixSongId,
      singers: <CloudHistorySinger>[
        CloudHistorySinger(id: 's1', name: '歌手$name'),
      ],
    ),
  );
}

Widget _wrap(Widget child) =>
    MaterialApp(navigatorKey: Toast.navigatorKey, home: child);

Future<void> _flushToast(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('未登录展示登录引导且不发请求', (tester) async {
    final api = _FakeCloudHistoryApi();
    final auth = _FakeAuth(loggedIn: false);

    await tester.pumpWidget(
      _wrap(CloudHistoryPage(api: api, auth: auth, player: _FakePlayer())),
    );
    await tester.pumpAndSettle();

    expect(find.text('登录后查看云端播放记录'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    expect(api.historyCalls, isEmpty);
  });

  testWidgets('失败信封展示错误态并可重试，重试成功后进入空数据态（区分失败与空）', (tester) async {
    final client = _ScriptedEnvelopeClient(<Object>[
      <String, dynamic>{'status': 0, 'err_code': 1001, 'error': '上游校验失败'},
      <String, dynamic>{
        'status': 1,
        'err_code': 0,
        'data': <String, dynamic>{'songs': <Object>[], 'bp': '', 'has_more': 0},
      },
    ]);
    final auth = _FakeAuth();

    await tester.pumpWidget(
      _wrap(
        CloudHistoryPage(
          api: MusicApi(client),
          auth: auth,
          player: _FakePlayer(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('云端还没有听歌记录'), findsNothing);
    expect(client.calls, 1);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(client.calls, 2);
    expect(find.text('云端还没有听歌记录'), findsOneWidget);
    expect(find.text('加载失败'), findsNothing);
  });

  testWidgets('分页使用 cursor(bp)+hasMore 并过滤墓碑记录', (tester) async {
    final api = _FakeCloudHistoryApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      hasMore: true,
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 101, name: '歌曲A', hash: 'hashA', historyId: 'h1'),
        _item(
          mixSongId: 199,
          name: '墓碑甲',
          hash: 'hashT1',
          op: 0,
          historyId: 'h9',
        ),
      ],
    );
    api.pages['bp1'] = CloudPlayHistoryPage(
      cursor: 'bp2',
      hasMore: false,
      items: <CloudPlayHistoryItem>[
        _item(
          mixSongId: 102,
          name: '歌曲B',
          hash: 'hashB',
          playedAt: 1735200000,
          historyId: 'h2',
        ),
        _item(
          mixSongId: 198,
          name: '墓碑乙',
          hash: 'hashT2',
          op: 0,
          playedAt: 1735200000,
          historyId: 'h10',
        ),
      ],
    );
    final auth = _FakeAuth();

    await tester.pumpWidget(
      _wrap(CloudHistoryPage(api: api, auth: auth, player: _FakePlayer())),
    );
    await tester.pumpAndSettle();

    expect(api.historyCalls.length, 1);
    expect(api.historyCalls[0], <String, Object?>{'bp': null, 'deviceType': 1});
    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('歌曲B'), findsNothing);
    expect(find.text('墓碑甲'), findsNothing);
    expect(find.text('加载更多'), findsOneWidget);
    expect(find.text('没有更多记录了'), findsNothing);

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();

    expect(api.historyCalls.length, 2);
    expect(api.historyCalls[1], <String, Object?>{
      'bp': 'bp1',
      'deviceType': 1,
    });
    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('歌曲B'), findsOneWidget);
    expect(find.text('墓碑乙'), findsNothing);
    expect(find.text('加载更多'), findsNothing);
    expect(find.text('没有更多记录了'), findsOneWidget);
  });

  testWidgets('加载更多失败展示重试，重试成功后追加下一页', (tester) async {
    final api = _FakeCloudHistoryApi();
    api.pages[null] = CloudPlayHistoryPage(
      cursor: 'bp1',
      hasMore: true,
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 101, name: '歌曲A', hash: 'hashA', historyId: 'h1'),
      ],
    );
    api.pages['bp1'] = CloudPlayHistoryPage(
      cursor: 'bp2',
      hasMore: false,
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 102, name: '歌曲B', hash: 'hashB', historyId: 'h2'),
      ],
    );
    api.failOnceBps.add('bp1');

    await tester.pumpWidget(
      _wrap(
        CloudHistoryPage(api: api, auth: _FakeAuth(), player: _FakePlayer()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();

    expect(find.text('加载更多失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('歌曲B'), findsNothing);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(find.text('歌曲B'), findsOneWidget);
    expect(find.text('加载更多失败'), findsNothing);
    expect(api.historyCalls.length, 3);
    expect(api.historyCalls[1]['bp'], 'bp1');
    expect(api.historyCalls[2]['bp'], 'bp1');
  });

  testWidgets('删除确认后调用接口并从本地移除', (tester) async {
    final api = _FakeCloudHistoryApi();
    api.pages[null] = CloudPlayHistoryPage(
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 101, name: '歌曲A', hash: 'hashA', historyId: 'h1'),
        _item(
          mixSongId: 102,
          name: '歌曲B',
          hash: 'hashB',
          playedAt: 1735200000,
          historyId: 'h2',
        ),
      ],
    );

    await tester.pumpWidget(
      _wrap(
        CloudHistoryPage(api: api, auth: _FakeAuth(), player: _FakePlayer()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('删除记录').first);
    await tester.pumpAndSettle();
    expect(find.text('删除播放记录'), findsOneWidget);
    expect(api.deleteCalls, isEmpty);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(api.deleteCalls.length, 1);
    expect(api.deleteCalls[0], <String, Object?>{
      'mixSongId': '101',
      'operatedAt': 1735123200,
    });
    expect(find.text('歌曲A'), findsNothing);
    expect(find.text('歌曲B'), findsOneWidget);
    expect(find.text('已删除播放记录'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('删除失败（accepted=false）保留记录并提示错误', (tester) async {
    final api = _FakeCloudHistoryApi();
    api.pages[null] = CloudPlayHistoryPage(
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 101, name: '歌曲A', hash: 'hashA', historyId: 'h1'),
      ],
    );
    api.deleteResult = const YouthPlayHistoryUploadResult(
      accepted: false,
      errorMessage: '记录不存在',
    );

    await tester.pumpWidget(
      _wrap(
        CloudHistoryPage(api: api, auth: _FakeAuth(), player: _FakePlayer()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('删除记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('记录不存在'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('删除异常（ApiException）保留记录并提示友好文案', (tester) async {
    final api = _FakeCloudHistoryApi();
    api.pages[null] = CloudPlayHistoryPage(
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 101, name: '歌曲A', hash: 'hashA', historyId: 'h1'),
      ],
    );
    api.deleteError = Exception('socket closed');

    await tester.pumpWidget(
      _wrap(
        CloudHistoryPage(api: api, auth: _FakeAuth(), player: _FakePlayer()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('删除记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('网络连接失败，请检查网络设置后重试'), findsOneWidget);
    await _flushToast(tester);
  });

  testWidgets('未登录切换为登录后重新加载并展示列表', (tester) async {
    final api = _FakeCloudHistoryApi();
    api.pages[null] = CloudPlayHistoryPage(
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 101, name: '歌曲A', hash: 'hashA', historyId: 'h1'),
      ],
    );
    final auth = _FakeAuth(loggedIn: false);

    await tester.pumpWidget(
      _wrap(CloudHistoryPage(api: api, auth: auth, player: _FakePlayer())),
    );
    await tester.pumpAndSettle();
    expect(find.text('登录后查看云端播放记录'), findsOneWidget);

    auth.update(loggedIn: true, userId: 'u1', revision: 1);
    await tester.pumpAndSettle();

    expect(api.historyCalls.length, 1);
    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('登录后查看云端播放记录'), findsNothing);
  });

  testWidgets('切号后重新加载并丢弃旧账号的迟到响应', (tester) async {
    final api = _ManualPageApi();
    final auth = _FakeAuth(userId: 'u1', revision: 0);

    await tester.pumpWidget(
      _wrap(CloudHistoryPage(api: api, auth: auth, player: _FakePlayer())),
    );
    await tester.pump();
    expect(api.pending.length, 1);

    auth.update(loggedIn: true, userId: 'u2', revision: 1);
    await tester.pump();
    expect(api.pending.length, 2);

    api.pending[1].complete(
      CloudPlayHistoryPage(
        items: <CloudPlayHistoryItem>[
          _item(
            mixSongId: 202,
            name: '新账号歌曲',
            hash: 'hashNew',
            historyId: 'hn',
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('新账号歌曲'), findsOneWidget);

    // 旧账号的响应迟到：必须被丢弃，不能覆盖新账号列表。
    api.pending[0].complete(
      CloudPlayHistoryPage(
        items: <CloudPlayHistoryItem>[
          _item(
            mixSongId: 101,
            name: '旧账号歌曲',
            hash: 'hashOld',
            historyId: 'ho',
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('新账号歌曲'), findsOneWidget);
    expect(find.text('旧账号歌曲'), findsNothing);
  });

  testWidgets('点击可播放记录映射为 Song 并交给播放器', (tester) async {
    final api = _FakeCloudHistoryApi();
    api.pages[null] = CloudPlayHistoryPage(
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 101, name: '歌曲A', hash: 'hashA', historyId: 'h1'),
        _item(
          mixSongId: 102,
          name: '歌曲B',
          hash: 'hashB',
          playedAt: 1735200000,
          historyId: 'h2',
        ),
      ],
    );
    final player = _FakePlayer();

    await tester.pumpWidget(
      _wrap(CloudHistoryPage(api: api, auth: _FakeAuth(), player: player)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('歌曲A'));
    await tester.pumpAndSettle();

    expect(player.played.length, 1);
    final song = player.played.single;
    expect(song.title, '歌曲A');
    expect(song.hash, 'hashA');
    expect(song.artist, '歌手歌曲A');
    expect(song.id, '101');
    expect(song.albumAudioId, '101');
    expect(player.queues.single?.map((s) => s.hash).toList(), <String>[
      'hashA',
      'hashB',
    ]);
  });

  testWidgets('下拉刷新重新拉取第一页并替换列表', (tester) async {
    final api = _FakeCloudHistoryApi();
    api.pages[null] = CloudPlayHistoryPage(
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 101, name: '歌曲A', hash: 'hashA', historyId: 'h1'),
      ],
    );

    await tester.pumpWidget(
      _wrap(
        CloudHistoryPage(api: api, auth: _FakeAuth(), player: _FakePlayer()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('歌曲A'), findsOneWidget);

    api.pages[null] = CloudPlayHistoryPage(
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 103, name: '歌曲C', hash: 'hashC', historyId: 'h3'),
      ],
    );
    final indicator = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    await indicator.onRefresh();
    await tester.pumpAndSettle();

    expect(api.historyCalls.length, 2);
    expect(api.historyCalls[1], <String, Object?>{'bp': null, 'deviceType': 1});
    expect(find.text('歌曲C'), findsOneWidget);
    expect(find.text('歌曲A'), findsNothing);
  });

  testWidgets('宽屏 + 2 倍字号下长标题列表不溢出', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _FakeCloudHistoryApi();
    api.pages[null] = CloudPlayHistoryPage(
      items: <CloudPlayHistoryItem>[
        _item(
          mixSongId: 101,
          name: '一首名字非常非常长的歌曲用于验证宽屏与大字号下的布局不会溢出',
          hash: 'hashA',
          historyId: 'h1',
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: Toast.navigatorKey,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2.0)),
          child: child!,
        ),
        home: CloudHistoryPage(
          api: api,
          auth: _FakeAuth(),
          player: _FakePlayer(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('一首名字非常非常长的歌曲用于验证宽屏与大字号下的布局不会溢出'), findsOneWidget);
  });

  testWidgets('登录成功自动返回后不重复请求（Auth 监听已触发首屏加载）', (tester) async {
    final api = _FakeCloudHistoryApi();
    final auth = _FakeAuth(loggedIn: false);

    await tester.pumpWidget(
      _wrap(
        CloudHistoryPage(
          api: api,
          auth: auth,
          player: _FakePlayer(),
          loginPageBuilder: (_) => _FakeLoginPage(auth: auth, notify: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.historyCalls, isEmpty);

    await tester.tap(find.text('去登录'));
    await tester.pumpAndSettle();
    expect(find.text('模拟登录页'), findsOneWidget);

    await tester.tap(find.text('模拟登录成功'));
    await tester.pumpAndSettle();

    // 登录页自动 pop 前 Auth 监听已触发 _loadFirstPage；返回后不得重复请求。
    expect(api.historyCalls.length, 1);
    expect(find.text('云端还没有听歌记录'), findsOneWidget);
  });

  testWidgets('登录态变化未触发监听时，返回后补一次首屏加载', (tester) async {
    final api = _FakeCloudHistoryApi();
    api.pages[null] = CloudPlayHistoryPage(
      items: <CloudPlayHistoryItem>[
        _item(mixSongId: 101, name: '歌曲A', hash: 'hashA', historyId: 'h1'),
      ],
    );
    final auth = _FakeAuth(loggedIn: false);

    await tester.pumpWidget(
      _wrap(
        CloudHistoryPage(
          api: api,
          auth: auth,
          player: _FakePlayer(),
          loginPageBuilder: (_) => _FakeLoginPage(auth: auth, notify: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('去登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模拟登录成功'));
    await tester.pumpAndSettle();

    expect(api.historyCalls.length, 1);
    expect(find.text('歌曲A'), findsOneWidget);
  });
}
