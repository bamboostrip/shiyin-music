import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/device_init_service.dart';
import 'package:shiyin_music/services/music_api.dart';

class _FakeClient implements ApiClientInterface {
  _FakeClient({this.response, this.error});

  Object? response;
  Object? error;
  final List<String> calls = [];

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
    calls.add(path);
    final err = error;
    if (err != null) throw err;
    return response;
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    throw UnimplementedError(path);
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

DeviceInitService _service(_FakeClient client, {List<String>? logs}) {
  return DeviceInitService(
    MusicApi(client),
    log: logs == null ? (_) {} : logs.add,
  );
}

void main() {
  group('DeviceInitService', () {
    test('首次触发调用 registerDev，同账号重复/并发触发只请求一次', () async {
      final client = _FakeClient(response: true);
      final service = _service(client);

      final first = service.ensureInitialized('1001');
      final second = service.ensureInitialized('1001');
      final third = service.ensureInitialized(' 1001 ');

      expect(identical(first, second), isTrue, reason: '重复触发应复用同一 Future');
      expect(identical(first, third), isTrue, reason: '账号首尾空白归一化后同 key');
      expect(await first, isTrue);
      await second;
      await third;

      expect(client.calls, ['/register/dev']);
      expect(service.hasAttempted('1001'), isTrue);
      expect(service.hasAttempted('1002'), isFalse);
    });

    test('匿名与不同账号分桶去重', () async {
      final client = _FakeClient(response: true);
      final service = _service(client);

      expect(await service.ensureInitialized(null), isTrue);
      expect(await service.ensureInitialized(''), isTrue);
      expect(await service.ensureInitialized('  '), isTrue);
      expect(client.calls.length, 1);

      expect(await service.ensureInitialized('1001'), isTrue);
      expect(await service.ensureInitialized('1002'), isTrue);
      expect(client.calls.length, 3);
      expect(DeviceInitService.keyFor(null), DeviceInitService.anonymousKey);
    });

    test('registerDev 返回 false：只记日志不抛异常，且不重复请求', () async {
      final logs = <String>[];
      final client = _FakeClient(
        response: <String, dynamic>{
          'status': 0,
          'err_code': 20010,
          'error': '设备注册失败',
        },
      );
      final service = _service(client, logs: logs);

      expect(await service.ensureInitialized('1001'), isFalse);
      expect(await service.ensureInitialized('1001'), isFalse);
      expect(client.calls, ['/register/dev']);
      expect(logs.any((line) => line.contains('返回 false')), isTrue);
      expect(logs.any((line) => line.contains('1001')), isTrue);
    });

    test('registerDev 抛异常：吞掉异常返回 false，不向上冒泡', () async {
      final logs = <String>[];
      final client = _FakeClient(error: Exception('network down'));
      final service = _service(client, logs: logs);

      expect(await service.ensureInitialized('1001'), isFalse);
      expect(client.calls, ['/register/dev']);
      expect(logs.any((line) => line.contains('异常')), isTrue);
      // 失败后同样不自动重试（每个账号/匿名桶只触发一次）。
      expect(await service.ensureInitialized('1001'), isFalse);
      expect(client.calls.length, 1);
    });

    test('forget 后允许同账号重新触发（登出会重置引擎 dfid）', () async {
      final client = _FakeClient(response: true);
      final service = _service(client);

      await service.ensureInitialized('1001');
      service.forget('1001');
      expect(service.hasAttempted('1001'), isFalse);
      await service.ensureInitialized('1001');
      expect(client.calls.length, 2);
    });

    test('registerDev 失败信封判定：无 data 的失败信封返回 false', () async {
      final client = _FakeClient(
        response: <String, dynamic>{'status': 0, 'err_code': 20010, 'error': '风控'},
      );
      expect(await MusicApi(client).registerDev(), isFalse);
    });

    test('registerDev 成功形态：裸 bool / {status:1,data:true} 均返回 true', () async {
      final rawBool = _FakeClient(response: true);
      expect(await MusicApi(rawBool).registerDev(), isTrue);

      final envelope = _FakeClient(
        response: <String, dynamic>{'status': 1, 'error_code': 0, 'data': true},
      );
      expect(await MusicApi(envelope).registerDev(), isTrue);
    });

    test('API 层已知边界：失败信封携带标量 data:true 时 registerDev 会误判为 true', () async {
      // 证据：lib/services/music_api_auth.dart 的 registerDev 只取 data 并用
      // asBool 判定，未校验 status/err_code。engine 正常路由 /register/dev
      // 只有 Ok(json!(true/false)) 或错误（无 data），因此实际通道不会出现该
      // 形态；调用处（DeviceInitService）的防御是：只调用一次、不 await、
      // 异常/失败静默，即便误判为 true 也只是跳过一次已完成的设备注册提示。
      final client = _FakeClient(
        response: <String, dynamic>{
          'status': 0,
          'err_code': 20010,
          'error': '失败',
          'data': true,
        },
      );
      expect(await MusicApi(client).registerDev(), isTrue);
    });
  });
}
