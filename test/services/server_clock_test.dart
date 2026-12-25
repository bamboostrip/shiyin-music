import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/server_clock.dart';

class _FakeClockApi extends Fake implements MusicApi {
  _FakeClockApi({List<Object> responses = const []})
    : responses = List<Object>.of(responses);

  final List<Object> responses;
  Object? error;
  Completer<Map<String, dynamic>>? pending;
  int calls = 0;

  @override
  Future<Map<String, dynamic>> serverNow() async {
    calls++;
    final waiting = pending;
    if (waiting != null) return waiting.future;
    final failure = error;
    if (failure != null) throw failure;
    if (responses.isEmpty) return {'status': 1, 'err_code': 0, 'data': {}};
    final next = responses.removeAt(0);
    if (next is Exception) throw next;
    return next as Map<String, dynamic>;
  }
}

/// 直接返回 `post('/server/now')` 结果（模拟真实通道解包后的形态）。
class _FakePostClient extends Fake implements ApiClientInterface {
  _FakePostClient(this.response);

  final Object? response;
  final List<String> postPaths = <String>[];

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
    return null;
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    postPaths.add(path);
    return response;
  }

  @override
  void close() {}
}

void main() {
  group('parseServerTimeResponse', () {
    final epochMs = DateTime(2025, 1, 1).millisecondsSinceEpoch;

    test('支持毫秒/秒/字符串/日期字符串与 data/time/now 字段', () {
      expect(
        parseServerTimeResponse({
          'status': 1,
          'data': {'time': epochMs},
        }),
        DateTime(2025, 1, 1),
      );
      expect(
        parseServerTimeResponse({
          'status': 1,
          'data': {'now': epochMs ~/ 1000},
        }),
        DateTime(2025, 1, 1),
      );
      expect(
        parseServerTimeResponse({'status': 1, 'time': '$epochMs'}),
        DateTime(2025, 1, 1),
      );
      expect(
        parseServerTimeResponse({'status': 1, 'data': epochMs}),
        DateTime(2025, 1, 1),
      );
      expect(
        parseServerTimeResponse({
          'status': 1,
          'data': {'server_time': '2025-01-01T00:00:00'},
        }),
        DateTime(2025, 1, 1),
      );
      expect(
        parseServerTimeResponse({'status': 1, 'now': epochMs}),
        DateTime(2025, 1, 1),
      );
    });

    test('失败信封 / 无效值返回 null', () {
      expect(
        parseServerTimeResponse({
          'status': 0,
          'err_code': 1,
          'data': {'time': epochMs},
        }),
        isNull,
      );
      expect(
        parseServerTimeResponse({'status': 1, 'data': <String, dynamic>{}}),
        isNull,
      );
      expect(parseServerTimeResponse({'status': 1, 'time': 0}), isNull);
      expect(parseServerTimeResponse({'status': 1, 'time': 'bad'}), isNull);
    });
  });

  group('ServerClock', () {
    test('解析服务器时间并计算偏移；now() 使用校准时间；新鲜期内不重复请求', () async {
      final local = DateTime(2026, 1, 1, 12);
      final server = DateTime(2026, 1, 1, 12, 0, 30);
      final api = _FakeClockApi(
        responses: [
          {
            'status': 1,
            'err_code': 0,
            'data': {'time': server.millisecondsSinceEpoch},
          },
        ],
      );
      final clock = ServerClock(api: api, localNow: () => local);
      expect(clock.hasSynced, isFalse);
      expect(clock.now(), local);

      await clock.ensureSynced();
      expect(api.calls, 1);
      expect(clock.hasSynced, isTrue);
      expect(clock.offset, const Duration(seconds: 30));
      expect(clock.now(), local.add(const Duration(seconds: 30)));

      await clock.ensureSynced();
      expect(api.calls, 1);
    });

    test('毫秒字符串与顶层 now 字段也可解析', () async {
      final local = DateTime(2026, 1, 1, 12);
      final server = DateTime(2026, 1, 1, 13);
      final api = _FakeClockApi(
        responses: [
          {'status': 1, 'now': server.millisecondsSinceEpoch ~/ 1000},
        ],
      );
      final clock = ServerClock(api: api, localNow: () => local);
      await clock.sync();
      expect(clock.offset, const Duration(hours: 1));

      final api2 = _FakeClockApi(
        responses: [
          {
            'status': 1,
            'data': {'time': '${server.millisecondsSinceEpoch}'},
          },
        ],
      );
      final clock2 = ServerClock(api: api2, localNow: () => local);
      await clock2.sync();
      expect(clock2.offset, const Duration(hours: 1));
    });

    test('失败（异常 / 失败信封 / 无法解析）回退本地时间且退避不频繁重试', () async {
      var local = DateTime(2026, 1, 1, 12);
      final api = _FakeClockApi();
      api.error = Exception('network down');
      final clock = ServerClock(
        api: api,
        localNow: () => local,
        refreshInterval: const Duration(minutes: 10),
        retryInterval: const Duration(minutes: 1),
      );

      await clock.ensureSynced();
      expect(api.calls, 1);
      expect(clock.hasSynced, isFalse);
      expect(clock.offset, Duration.zero);
      expect(clock.now(), local);

      // 退避期内不重试。
      local = local.add(const Duration(seconds: 30));
      await clock.ensureSynced();
      expect(api.calls, 1);

      // 失败信封同样按失败处理，不抛异常。
      api.error = null;
      api.responses.add({'status': 0, 'err_code': 1001, 'error': 'bad'});
      local = local.add(const Duration(minutes: 2));
      await clock.ensureSynced();
      expect(api.calls, 2);
      expect(clock.hasSynced, isFalse);
      expect(clock.offset, Duration.zero);

      // 再退避结束后重试成功。
      local = local.add(const Duration(minutes: 2));
      final expected = local.add(const Duration(minutes: 5));
      api.responses.add({
        'status': 1,
        'data': {'time': expected.millisecondsSinceEpoch},
      });
      await clock.ensureSynced();
      expect(api.calls, 3);
      expect(clock.hasSynced, isTrue);
      expect(clock.now(), expected);
    });

    test('force 刷新忽略新鲜期与退避；偏移按请求往返中点计算', () async {
      final local = DateTime(2026, 1, 1, 12);
      final api = _FakeClockApi(
        responses: [
          {
            'status': 1,
            'data': {
              'time': local
                  .add(const Duration(seconds: 10))
                  .millisecondsSinceEpoch,
            },
          },
          {
            'status': 1,
            'data': {
              'time': local
                  .add(const Duration(seconds: 20))
                  .millisecondsSinceEpoch,
            },
          },
        ],
      );
      final clock = ServerClock(api: api, localNow: () => local);
      await clock.sync();
      expect(clock.offset, const Duration(seconds: 10));
      await clock.sync(force: true);
      expect(api.calls, 2);
      expect(clock.offset, const Duration(seconds: 20));
    });

    test('请求往返耗时时用中点对齐', () async {
      var local = DateTime(2026, 1, 1, 12);
      final api = _FakeClockApi();
      final completer = Completer<Map<String, dynamic>>();
      api.pending = completer;
      final clock = ServerClock(api: api, localNow: () => local);
      final future = clock.sync();
      // 请求发出后本机时间前进 2 秒，服务器时间对应 12:00:11，
      // 中点 12:00:01 → 偏移 +10 秒。
      local = local.add(const Duration(seconds: 2));
      completer.complete({
        'status': 1,
        'data': {
          'time': DateTime(2026, 1, 1, 12, 0, 11).millisecondsSinceEpoch,
        },
      });
      await future;
      expect(clock.offset, const Duration(seconds: 10));
      expect(clock.hasSynced, isTrue);
    });

    test('并发 ensureSynced 复用同一在途请求', () async {
      final local = DateTime(2026, 1, 1, 12);
      final api = _FakeClockApi();
      final completer = Completer<Map<String, dynamic>>();
      api.pending = completer;
      final clock = ServerClock(api: api, localNow: () => local);

      final first = clock.ensureSynced();
      final second = clock.ensureSynced();
      expect(api.calls, 1);

      completer.complete({
        'status': 1,
        'data': {
          'time': local.add(const Duration(seconds: 5)).millisecondsSinceEpoch,
        },
      });
      await Future.wait([first, second]);
      expect(clock.offset, const Duration(seconds: 5));
      expect(clock.hasSynced, isTrue);
      await clock.ensureSynced();
      expect(api.calls, 1);
    });

    test('未提供 api 时静默跳过；reset 清空缓存', () async {
      final local = DateTime(2026, 1, 1);
      final clock = ServerClock(localNow: () => local);
      await clock.ensureSynced();
      expect(clock.hasSynced, isFalse);
      expect(clock.now(), local);

      final api = _FakeClockApi(
        responses: [
          {
            'status': 1,
            'data': {
              'time': local
                  .add(const Duration(seconds: 7))
                  .millisecondsSinceEpoch,
            },
          },
        ],
      );
      final clock2 = ServerClock(api: api, localNow: () => local);
      await clock2.sync();
      expect(clock2.hasSynced, isTrue);
      clock2.reset();
      expect(clock2.hasSynced, isFalse);
      expect(clock2.offset, Duration.zero);
    });
  });

  group('MusicApi.serverNow 与 ServerClock 真实链路', () {
    test('serverNow() 归一化裸 int / 数字字符串 / Map / List / 失败信封', () async {
      expect(await MusicApi(_FakePostClient(1735123200000)).serverNow(), {
        'time': 1735123200000,
      });
      expect(await MusicApi(_FakePostClient('1735123200')).serverNow(), {
        'time': '1735123200',
      });
      expect(await MusicApi(_FakePostClient(1735123200)).serverNow(), {
        'time': 1735123200,
      });
      final map = {'time': 1735123200000};
      expect(await MusicApi(_FakePostClient(map)).serverNow(), map);
      final envelope = {
        'status': 1,
        'errcode': 0,
        'data': {'time': 1735123200000},
      };
      expect(await MusicApi(_FakePostClient(envelope)).serverNow(), envelope);
      final failure = {
        'status': 0,
        'errcode': 20028,
        'data': <String, dynamic>{},
      };
      expect(await MusicApi(_FakePostClient(failure)).serverNow(), failure);
      expect(await MusicApi(_FakePostClient([1, 2])).serverNow(), {
        'data': [1, 2],
      });
    });

    test('裸 int（毫秒）/ 秒字符串 / Map 均可校准成功，失败信封不会校准', () async {
      final local = DateTime(2026, 1, 1, 12);
      final serverMs = local
          .add(const Duration(minutes: 5))
          .millisecondsSinceEpoch;

      final clientMs = _FakePostClient(serverMs);
      final clockMs = ServerClock(
        api: MusicApi(clientMs),
        localNow: () => local,
      );
      await clockMs.ensureSynced();
      expect(clientMs.postPaths, ['/server/now']);
      expect(clockMs.hasSynced, isTrue);
      expect(clockMs.offset, const Duration(minutes: 5));
      expect(clockMs.now(), local.add(const Duration(minutes: 5)));

      final clockSec = ServerClock(
        api: MusicApi(_FakePostClient('${serverMs ~/ 1000}')),
        localNow: () => local,
      );
      await clockSec.ensureSynced();
      expect(clockSec.hasSynced, isTrue);
      expect(clockSec.offset, const Duration(minutes: 5));

      final clockMap = ServerClock(
        api: MusicApi(_FakePostClient({'time': serverMs})),
        localNow: () => local,
      );
      await clockMap.ensureSynced();
      expect(clockMap.hasSynced, isTrue);
      expect(clockMap.offset, const Duration(minutes: 5));

      final clockFailure = ServerClock(
        api: MusicApi(
          _FakePostClient({
            'status': 0,
            'errcode': 20028,
            'data': <String, dynamic>{},
          }),
        ),
        localNow: () => local,
      );
      await clockFailure.ensureSynced();
      expect(clockFailure.hasSynced, isFalse);
      expect(clockFailure.offset, Duration.zero);
      expect(clockFailure.now(), local);
    });
  });
}
