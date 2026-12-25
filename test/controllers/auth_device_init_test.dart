import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/user_vip.dart' show LoginSession;
import 'package:shiyin_music/services/cache_service.dart';
import 'package:shiyin_music/services/music_api.dart';

/// 假客户端：/register/dev 可配置成功/返回 false/抛异常，并记录调用次数与
/// 事件顺序；其余接口返回 refreshProfile / VIP 领取所需最小响应。
class _FakeAuthClient implements ApiClientInterface {
  int registerDevCalls = 0;
  bool registerThrows = false;
  bool registerReturns = true;
  final List<String> events = [];

  /// 每次 /register/dev 调用时客户端持有的 token（用于断言晚于 setSession）。
  final List<String?> registerTokens = [];

  String? get _accountOf {
    final current = token;
    if (current == null) return null;
    if (current.contains('1002')) return '1002';
    if (current.contains('1001')) return '1001';
    return null;
  }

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
    if (path == '/register/dev') {
      registerDevCalls++;
      registerTokens.add(token);
      events.add('registerDev');
      if (registerThrows) throw Exception('register dev boom');
      return registerReturns;
    }
    events.add(path);
    switch (path) {
      case '/user/detail':
        final uid = _accountOf ?? '1001';
        return <String, dynamic>{'userid': uid, 'nickname': uid == '1002' ? '乙' : '甲'};
      case '/user/vip/detail':
        return <String, dynamic>{'status': 1};
      case '/user/playlist':
        return <String, dynamic>{
          'userid': _accountOf ?? '1001',
          'info': <Map<String, dynamic>>[],
        };
      case '/playlist/track/all':
        return <String, dynamic>{'songs': <Map<String, dynamic>>[]};
      case '/youth/month/vip/record':
        // 默认回「今日已领取 tvip」：走短路径，不触发等待定时器。
        final today = DateTime.now().toIso8601String().split('T').first;
        return <String, dynamic>{
          'status': 1,
          'list': [
            <String, dynamic>{'day': today, 'vip_type': 'tvip'},
          ],
        };
      default:
        return <String, dynamic>{'status': 1};
    }
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    switch (path) {
      case '/login/cellphone':
        return <String, dynamic>{
          'status': 1,
          'error_code': 0,
          'userid': 1001,
          'token': 'token-1001',
          't1': 't1-1001',
        };
      case '/login/token':
        final uid = _accountOf ?? '1001';
        return <String, dynamic>{
          'status': 1,
          'error_code': 0,
          'userid': int.parse(uid),
          'token': 'token-$uid-refreshed',
          't1': 't1-$uid-refreshed',
        };
      case '/login/logout':
        return <String, dynamic>{'status': 1};
      default:
        return <String, dynamic>{'status': 1};
    }
  }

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

AuthController _buildAuth(_FakeAuthClient client) {
  final auth = AuthController(MusicApi(client), CacheService());
  addTearDown(auth.dispose);
  return auth;
}

Map<String, Object> _storedSessionPrefs(String uid) => <String, Object>{
  'shiyin_token': 'token-$uid',
  'shiyin_t1': 't1-$uid',
  'shiyin_session_id': 'sid-$uid',
  'shiyin_user_id': uid,
};

void _seedStoredSession(String uid) {
  SharedPreferences.setMockInitialValues(_storedSessionPrefs(uid));
}

Map<String, Object?> _savedAccountJson(
  String uid, {
  required int lastUsedAt,
}) => <String, Object?>{
  'userId': uid,
  'nickname': uid == '1002' ? '乙' : '甲',
  'avatarUrl': null,
  'token': 'token-$uid',
  't1': 't1-$uid',
  'sessionId': 'sid-$uid',
  'lastUsedAt': lastUsedAt,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('登录成功后 registerDev 调用一次；重复通知/资料刷新不重复调用', () async {
    final client = _FakeAuthClient();
    final auth = _buildAuth(client);

    final result = await auth.login('13800138000', '123456');
    await pumpEventQueue();

    expect(result, isNotNull);
    expect(result!.requiresUserSelection, isFalse);
    expect(auth.isLoggedIn, isTrue);
    expect(auth.errorMessage, isNull);
    expect(client.registerDevCalls, 1);

    // 重复通知与后台刷新不得重复触发设备初始化。
    auth.notifyListeners();
    auth.notifyListeners();
    await auth.refreshProfile(silent: true);
    await pumpEventQueue();
    expect(client.registerDevCalls, 1);
  });

  test('loginWithSession 写回会话后触发一次；同账号再次登录不重复', () async {
    final client = _FakeAuthClient();
    final auth = _buildAuth(client);
    const session = LoginSession(
      userId: '1001',
      token: 'token-1001',
      t1: 't1-1001',
      sessionId: 'sid-1001',
    );

    await auth.loginWithSession(session);
    await pumpEventQueue();
    expect(client.registerDevCalls, 1);
    expect(auth.isLoggedIn, isTrue);

    await auth.loginWithSession(session);
    await pumpEventQueue();
    expect(client.registerDevCalls, 1, reason: '同一账号在一个应用会话内只触发一次');
  });

  test('启动恢复会话：registerDev 晚于 setSession（携带会话凭证），早于用户资料检测', () async {
    _seedStoredSession('1001');
    final client = _FakeAuthClient();
    final auth = _buildAuth(client);

    await auth.restore();
    await pumpEventQueue();

    expect(auth.isLoggedIn, isTrue);
    expect(auth.session?.userId, '1001');
    expect(client.registerDevCalls, 1);
    expect(
      client.registerTokens.single,
      'token-1001',
      reason: 'registerDev 必须在 _api.setSession(restored) 之后触发，携带会话凭证',
    );
    final registerIndex = client.events.indexOf('registerDev');
    final detailIndex = client.events.indexOf('/user/detail');
    expect(registerIndex, isNonNegative);
    expect(detailIndex, isNonNegative);
    expect(
      registerIndex,
      lessThan(detailIndex),
      reason: '设备初始化应在首次启动检测用户信息前触发',
    );
  });

  test('启动无本地会话也触发一次匿名设备初始化', () async {
    final client = _FakeAuthClient();
    final auth = _buildAuth(client);

    await auth.restore();
    await pumpEventQueue();

    expect(auth.isLoggedIn, isFalse);
    expect(client.registerDevCalls, 1);
    expect(client.registerTokens.single, isNull, reason: '无会话时匿名初始化不带 token');
  });

  test('registerDev 返回 false 时静默失败，不影响登录成功', () async {
    final client = _FakeAuthClient()..registerReturns = false;
    final auth = _buildAuth(client);

    final result = await auth.login('13800138000', '123456');
    await pumpEventQueue();

    expect(result, isNotNull);
    expect(auth.isLoggedIn, isTrue);
    expect(auth.errorMessage, isNull);
    expect(client.registerDevCalls, 1);
  });

  test('registerDev 抛异常时静默失败，不影响登录与启动恢复', () async {
    final client = _FakeAuthClient()..registerThrows = true;
    final auth = _buildAuth(client);

    final result = await auth.login('13800138000', '123456');
    await pumpEventQueue();
    expect(result, isNotNull);
    expect(auth.isLoggedIn, isTrue);
    expect(auth.errorMessage, isNull);
    expect(client.registerDevCalls, 1);

    // 恢复会话场景同样不被设备初始化异常阻塞。
    SharedPreferences.setMockInitialValues({
      'shiyin_token': 'token-1001',
      'shiyin_t1': 't1-1001',
      'shiyin_session_id': 'sid-1001',
      'shiyin_user_id': '1001',
    });
    final restoreClient = _FakeAuthClient()..registerThrows = true;
    final restoreAuth = _buildAuth(restoreClient);
    await restoreAuth.restore();
    await pumpEventQueue();
    expect(restoreAuth.isLoggedIn, isTrue);
    expect(restoreAuth.session?.userId, '1001');
    expect(restoreClient.registerDevCalls, 1);
  });

  test('switchAccount 成功为新账号触发一次 registerDev；切回已注册账号不重复', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      ..._storedSessionPrefs('1001'),
      'shiyin_saved_accounts': jsonEncode(<Map<String, Object?>>[
        _savedAccountJson('1001', lastUsedAt: 2000),
        _savedAccountJson('1002', lastUsedAt: 1000),
      ]),
      'settings.auto_claim_vip_enabled': false,
    });
    final client = _FakeAuthClient();
    final auth = _buildAuth(client);

    await auth.restore();
    await pumpEventQueue();
    expect(auth.session?.userId, '1001');
    expect(client.registerDevCalls, 1);
    expect(client.registerTokens.single, 'token-1001');

    final switched = await auth.switchAccount('1002');
    await pumpEventQueue();
    expect(switched, isTrue);
    expect(auth.session?.userId, '1002');
    expect(client.registerDevCalls, 2, reason: '新账号切号成功应触发一次设备注册');
    expect(client.registerTokens.last, contains('1002'));

    final switchedBack = await auth.switchAccount('1001');
    await pumpEventQueue();
    expect(switchedBack, isTrue);
    expect(auth.session?.userId, '1001');
    expect(client.registerDevCalls, 2, reason: '已注册过的账号切回不重复触发');
  });

  test('登出后同账号重新登录可再次触发设备注册（引擎登出会清 dfid）', () async {
    final client = _FakeAuthClient();
    final auth = _buildAuth(client);

    await auth.login('13800138000', '123456');
    await pumpEventQueue();
    expect(client.registerDevCalls, 1);

    await auth.logout();
    await pumpEventQueue();
    expect(auth.isLoggedIn, isFalse);

    await auth.login('13800138000', '123456');
    await pumpEventQueue();
    expect(auth.isLoggedIn, isTrue);
    expect(client.registerDevCalls, 2);
  });
}
