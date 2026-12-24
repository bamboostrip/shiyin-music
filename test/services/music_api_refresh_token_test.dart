// `/login/token` 响应校验回归：
//
// 旧实现只把响应转成 LoginSession，不校验 status/error_code，也不要求 token 非空：
// 业务失败信封 `{status:0, error_code:20018}` 会变成空 session，调用方
// （restore）把它写回本地导致静默登出。现在必须区分三类结果：
//   1. 成功信封且带 token → 正常返回；
//   2. 业务失败信封 / 成功信封但缺 token → SessionExpiredException（401）；
//   3. 空响应 / 网络异常 → 普通 ApiException，不得当成登录失效。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';

class _FakeClient implements ApiClientInterface {
  _FakeClient(this.onPost);

  final Future<dynamic> Function(String path) onPost;

  @override
  String? token;
  @override
  String? t1;
  @override
  String? sessionId = 'sid-1';

  @override
  Future<dynamic> get(
    String path, [
    Map<String, Object?> query = const {},
  ]) async => throw UnimplementedError();

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => onPost(path);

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

MusicApi _api(Future<dynamic> Function(String path) onPost) {
  return MusicApi(_FakeClient(onPost));
}

void main() {
  test('refreshToken 成功信封且带凭证时返回新会话', () async {
    final api = _api((path) async {
      expect(path, '/login/token');
      return <String, dynamic>{
        'status': 1,
        'error_code': 0,
        'userid': 1001,
        'token': 'new-token',
        't1': 'new-t1',
      };
    });

    final session = await api.refreshToken();

    expect(session.userId, '1001');
    expect(session.token, 'new-token');
    expect(session.t1, 'new-t1');
    expect(session.sessionId, 'sid-1');
  });

  test('refreshToken 业务失败信封抛 SessionExpiredException（401）并带原因', () async {
    final api = _api(
      (path) async => <String, dynamic>{
        'status': 0,
        'error_code': 20018,
        'error': '登录已过期',
      },
    );

    await expectLater(
      api.refreshToken(),
      throwsA(
        isA<SessionExpiredException>()
            .having((e) => e.statusCode, 'statusCode', 401)
            .having((e) => e.message, 'message', contains('登录已过期')),
      ),
    );
  });

  test('refreshToken 成功状态但 error_code 非零同样判失效', () async {
    final api = _api(
      (path) async => <String, dynamic>{
        'status': 1,
        'error_code': 20017,
        'userid': 1001,
        'token': 'stale-token',
      },
    );

    await expectLater(
      api.refreshToken(),
      throwsA(isA<SessionExpiredException>()),
    );
  });

  test('refreshToken 成功信封但缺 token / token 为空判失效', () async {
    for (final json in [
      <String, dynamic>{'status': 1, 'error_code': 0, 'userid': 1001},
      <String, dynamic>{
        'status': 1,
        'error_code': 0,
        'userid': 1001,
        'token': '',
      },
    ]) {
      final api = _api((path) async => json);
      await expectLater(
        api.refreshToken(),
        throwsA(isA<SessionExpiredException>()),
        reason: '$json',
      );
    }
  });

  test('refreshToken 空响应 / 协议异常按临时失败处理，不判登录失效', () async {
    for (final json in [
      null,
      <String, dynamic>{},
      <String, dynamic>{'foo': 1},
    ]) {
      final api = _api((path) async => json);
      await expectLater(
        api.refreshToken(),
        throwsA(
          isA<ApiException>()
              .having(
                (e) => e is SessionExpiredException,
                'not expired',
                isFalse,
              )
              .having((e) => e.statusCode, 'statusCode', 500),
        ),
        reason: '$json',
      );
    }
  });

  test('refreshToken 传输层异常原样透传，不伪装成登录失效', () async {
    final api = _api(
      (path) async => throw ApiException('请求超时，请检查网络后重试', statusCode: 408),
    );

    await expectLater(
      api.refreshToken(),
      throwsA(
        isA<ApiException>()
            .having((e) => e is SessionExpiredException, 'not expired', isFalse)
            .having((e) => e.statusCode, 'statusCode', 408),
      ),
    );
  });
}
