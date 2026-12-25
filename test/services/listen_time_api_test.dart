// 听歌等级时长接口：
// - `POST /listen/timeadd` 无参 = 查询模式，`data.d_sec` 为服务端累计秒数基线；
// - `POST /listen/timeadd?d_sec=<基线>&diff_sec=<增量>` = 上报模式，两者同时传才累加；
// - 外层信封 `status` 为 0 或 >=400、`error_code`/`errcode` 非 0 均视为拒绝；
// - 未登录/响应无效时查询返回 null、上报返回 false。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';

class _Call {
  _Call(this.path, this.query);

  final String path;
  final Map<String, Object?> query;
}

class _FakeEnvelopeClient implements ApiClientInterface {
  _FakeEnvelopeClient(this.body);

  /// 原始响应信封（postEnvelope 保留外层结构）。
  dynamic body;
  Object? error;
  final List<_Call> calls = [];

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
  ]) async => throw UnimplementedError();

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
  }) async {
    calls.add(_Call(path, Map<String, Object?>.of(query)));
    final failure = error;
    if (failure != null) throw failure;
    return this.body;
  }

  @override
  void close() {}
}

/// 只覆写 `post`（解包结果）的替身：继承 [ApiClientInterface.postEnvelope]
/// 的默认实现（包装成成功信封）。
class _PostOnlyClient extends ApiClientInterface {
  _PostOnlyClient(this.response);

  final dynamic response;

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
  }) async => response;

  @override
  void close() {}
}

void main() {
  group('MusicApi 听歌等级时长接口', () {
    test('查询模式不带参数，解析 data.d_sec 为服务端基线秒数', () async {
      final client = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'data': {'d_sec': 12345, 'p_grade': 3},
      });
      final api = MusicApi(client);

      final seconds = await api.listeningGradeSeconds();

      expect(seconds, 12345);
      expect(client.calls.single.path, '/listen/timeadd');
      expect(client.calls.single.query, isEmpty);
    });

    test('查询模式兼容字符串形式的 d_sec', () async {
      final client = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'data': {'d_sec': '6789'},
      });
      final api = MusicApi(client);

      expect(await api.listeningGradeSeconds(), 6789);
    });

    test('Rust 通道把 data 提升为顶层时仍能解析 d_sec 基线', () async {
      // Rust api_response::parse 成功时把 data 提升为顶层并注入
      // status/error_code，响应中不再有 data 键。
      final client = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'd_sec': 4321,
        'p_grade': 2,
      });
      final api = MusicApi(client);

      expect(await api.listeningGradeSeconds(), 4321);
    });

    test('上报模式同时传 d_sec 与 diff_sec，并识别服务端接受', () async {
      final client = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'data': {'d_sec': 12645},
      });
      final api = MusicApi(client);

      final accepted = await api.reportListeningTime(
        baselineSeconds: 12345,
        deltaSeconds: 300,
      );

      expect(accepted, isTrue);
      final call = client.calls.single;
      expect(call.path, '/listen/timeadd');
      expect(call.query['d_sec'], 12345);
      expect(call.query['diff_sec'], 300);
    });

    test('服务端拒绝上报时返回 false（status=0 / error_code 非 0）', () async {
      final statusZero = _FakeEnvelopeClient({
        'status': 0,
        'error_code': 30001,
      });
      expect(
        await MusicApi(statusZero).reportListeningTime(
          baselineSeconds: 12345,
          deltaSeconds: 300,
        ),
        isFalse,
      );

      final errorCode = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 30002,
      });
      expect(
        await MusicApi(errorCode).reportListeningTime(
          baselineSeconds: 12345,
          deltaSeconds: 300,
        ),
        isFalse,
      );
    });

    test('status >= 400 或 errcode 非 0 同样视为拒绝', () async {
      for (final envelope in <dynamic>[
        {'status': 400},
        {'status': 500, 'error_code': 0},
        {'status': 1, 'errcode': 1},
        <String, dynamic>{},
        null,
      ]) {
        final client = _FakeEnvelopeClient(envelope);
        expect(
          await MusicApi(client).reportListeningTime(
            baselineSeconds: 0,
            deltaSeconds: 300,
          ),
          isFalse,
          reason: '信封 $envelope 不应被视为接受',
        );
        expect(
          await MusicApi(client).listeningGradeSeconds(),
          isNull,
          reason: '被拒绝的信封不应解析出基线：$envelope',
        );
      }
    });

    test('未登录（响应为 null）时查询返回 null、上报返回 false', () async {
      final client = _FakeEnvelopeClient(null);
      final api = MusicApi(client);

      expect(await api.listeningGradeSeconds(), isNull);
      expect(
        await api.reportListeningTime(baselineSeconds: 0, deltaSeconds: 300),
        isFalse,
      );
    });

    test('基线缺失、非法或为负时查询返回 null', () async {
      for (final envelope in <dynamic>[
        {'status': 1, 'error_code': 0, 'data': <String, dynamic>{}},
        {'status': 1, 'error_code': 0, 'data': {'d_sec': -1}},
        {'status': 1, 'error_code': 0, 'data': {'d_sec': 'abc'}},
        {'status': 1, 'error_code': 0, 'data': 'oops'},
      ]) {
        final client = _FakeEnvelopeClient(envelope);
        expect(
          await MusicApi(client).listeningGradeSeconds(),
          isNull,
          reason: '无效响应 $envelope 应返回 null',
        );
      }
    });

    test('status 为 200 或缺失但 error_code 为 0 时视为接受', () async {
      for (final envelope in <dynamic>[
        {'status': 200, 'errcode': 0},
        {'error_code': 0},
      ]) {
        final client = _FakeEnvelopeClient(envelope);
        expect(
          await MusicApi(client).reportListeningTime(
            baselineSeconds: 10,
            deltaSeconds: 300,
          ),
          isTrue,
          reason: '信封 $envelope 应被接受',
        );
      }
    });

    test('d_sec 缺失时回退 duration（分钟×60），兼容原始信封与顶层提升', () async {
      final rawEnvelope = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'data': {'duration': 12},
      });
      expect(await MusicApi(rawEnvelope).listeningGradeSeconds(), 720);

      final flattened = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'duration': '12',
      });
      expect(await MusicApi(flattened).listeningGradeSeconds(), 720);
    });

    test('d_sec 优先于 duration（含 d_sec=0 与字符串形态）', () async {
      final rawEnvelope = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'data': {'d_sec': 480, 'duration': 12},
      });
      expect(await MusicApi(rawEnvelope).listeningGradeSeconds(), 480);

      final flattened = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'd_sec': '0',
        'duration': 12,
      });
      expect(await MusicApi(flattened).listeningGradeSeconds(), 0);
    });

    test('d_sec 非法时回退 duration，duration 也非法时返回 null', () async {
      final fallback = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'data': {'d_sec': -1, 'duration': 3},
      });
      expect(await MusicApi(fallback).listeningGradeSeconds(), 180);

      final fallbackFlattened = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'd_sec': 'abc',
        'duration': '5',
      });
      expect(await MusicApi(fallbackFlattened).listeningGradeSeconds(), 300);

      for (final envelope in <dynamic>[
        {'status': 1, 'error_code': 0, 'data': {'d_sec': -1, 'duration': -2}},
        {'status': 1, 'error_code': 0, 'data': {'d_sec': 'abc', 'duration': 'x'}},
        {'status': 1, 'error_code': 0, 'd_sec': -1, 'duration': -2},
        {'status': 1, 'error_code': 0, 'd_sec': 'abc', 'duration': 'x'},
      ]) {
        expect(
          await MusicApi(_FakeEnvelopeClient(envelope)).listeningGradeSeconds(),
          isNull,
          reason: '无效响应 $envelope 应返回 null',
        );
      }
    });

    test('postEnvelope 异常向上抛出（由控制器 catch 走失败路径）', () async {
      final client = _FakeEnvelopeClient(null)..error = Exception('network');
      await expectLater(
        MusicApi(client).reportListeningTime(
          baselineSeconds: 0,
          deltaSeconds: 300,
        ),
        throwsA(isA<Exception>()),
      );
    });

    test('默认 postEnvelope 把 post 的解包结果包装成成功信封', () async {
      final api = MusicApi(_PostOnlyClient({'d_sec': 4321}));

      expect(await api.listeningGradeSeconds(), 4321);
      expect(
        await api.reportListeningTime(baselineSeconds: 4321, deltaSeconds: 300),
        isTrue,
      );
    });
  });
}
