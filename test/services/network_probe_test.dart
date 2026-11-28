// NetworkMonitor.probeInternet 的回归（P0 车机隧道场景的探测原语）：
//   1. 测试注入能确定性驱动「可达 / 不可达」两个分支（watchdog 的续播判定
//      完全建立在它之上）；
//   2. 注入实现抛异常时按「不可达」处理——契约要求探测永远不把异常抛给
//      定时器回调（那会变成未捕获异步异常，且周期 timer 会继续跑）；
//   3. 真实探测的超时到点即返回，不把调用方挂死（否则每 5s 的 tick 会
//      越积越多，出隧道时可能同时有十几个探测在飞）。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/services/network_monitor.dart';

void main() {
  // 注意：本文件刻意不初始化 TestWidgetsFlutterBinding —— 它会把
  // HttpOverrides.global 换成返回 400 的桩，让「真实探测超时」这条用例
  // 测不到 socket 层行为。这里只需要纯 Dart 环境。
  final monitor = NetworkMonitor.instance;

  tearDown(() {
    // 注入是单例字段：不清理会污染同文件后续用例（甚至让 watchdog 的
    // 「可达」判定永远为真）。
    monitor.probeOverride = null;
  });

  test('注入实现返回 true → 探测判定为可达', () async {
    monitor.probeOverride = (_) async => true;
    expect(await monitor.probeInternet(), isTrue);
  });

  test('注入实现返回 false → 探测判定为不可达（隧道里仍探不到外网）', () async {
    monitor.probeOverride = (_) async => false;
    expect(await monitor.probeInternet(), isFalse);
  });

  test('注入实现抛异常 → 按不可达处理，异常不外泄', () async {
    monitor.probeOverride = (_) async => throw TimeoutException('隧道里探测超时');
    expect(
      await monitor.probeInternet(),
      isFalse,
      reason: '探测是尽力而为的旁路：异常必须被吞成 false，不能抛给 timer 回调',
    );

    // 同步抛（非 async 函数返回的 Future）同样要兜住。
    monitor.probeOverride = (_) => throw const SocketExceptionStub();
    expect(await monitor.probeInternet(), isFalse);
  });

  test('注入实现收到调用方给的 timeout（watchdog 依赖默认 3s）', () async {
    Duration? seen;
    monitor.probeOverride = (timeout) async {
      seen = timeout;
      return true;
    };
    await monitor.probeInternet();
    expect(seen, const Duration(seconds: 3));

    await monitor.probeInternet(timeout: const Duration(milliseconds: 250));
    expect(seen, const Duration(milliseconds: 250));
  });

  test('真实探测：timeout 到点即返回 false，不挂住调用方', () async {
    monitor.probeOverride = null;
    final stopwatch = Stopwatch()..start();
    final reachable = await monitor.probeInternet(timeout: Duration.zero);
    stopwatch.stop();

    expect(
      stopwatch.elapsed,
      lessThan(const Duration(seconds: 2)),
      reason: 'timeout=0 必须立刻收敛；挂住就等于 watchdog 的 tick 卡死',
    );
    // 零超时不可能等到完整响应，因此按不可达处理（若被平台层的 HTTP 桩
    // 抢先应答，也只可能拿到非 2xx，仍为 false；这里不断言具体实现细节）。
    expect(reachable, isFalse);
  });
}

/// 用于「同步抛」路径的假 SocketException：dart:io 的 SocketException 在
/// 纯 Dart 测试里可直接构造，这里用一个最小实现避免引入 dart:io 依赖。
class SocketExceptionStub implements Exception {
  const SocketExceptionStub();

  @override
  String toString() => 'SocketExceptionStub: 网络不可达';
}
