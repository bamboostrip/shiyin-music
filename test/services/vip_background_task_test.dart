// 每日 VIP 自动领取的身份守卫与 idle 信号回归。
//
// 覆盖上一轮评审的两个 P1 风险：
// 1) 领取在途时切号：请求会落到新账号，而去重 key / 状态却记在旧账号上；
// 2) 领取结果在身份变化后必须整份丢弃（不写状态、不写去重 key、不触发
//    onClaimSuccess），且 idle 的所有等待方拿到的是「同一次领取」的结束信号
//    （领取期间重复 schedule 不得把已有 Completer 换掉）。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/vip_background_task.dart';

/// 只服务每日领取链路的假客户端。
class _FakeVipClient implements ApiClientInterface {
  @override
  String? token;
  @override
  String? t1;
  @override
  String? sessionId;

  /// /youth/month/vip/record 的闸门：非 null 时请求挂起（模拟慢网络）。
  Completer<void>? recordGate;

  /// 请求「已经打到」/youth/month/vip/record 的信号，让用例不必靠 pump 次数
  /// 猜时序。闸门放开前就 complete，正好用来断言「此刻领取确实在途」。
  Completer<void>? recordStarted;

  /// 领取记录里是否已有「今日已领取 tvip」条目。
  /// 默认 true 走「升级」短路径，避开领取体里的 1 秒等待。
  bool todayClaimed = true;

  final List<String> gets = [];

  @override
  Future<dynamic> get(
    String path, [
    Map<String, Object?> query = const {},
  ]) async {
    gets.add(path);
    if (path == '/youth/month/vip/record') {
      final started = recordStarted;
      if (started != null && !started.isCompleted) started.complete();
      final gate = recordGate;
      if (gate != null) await gate.future;
      final today = DateTime.now().toIso8601String().split('T').first;
      return <String, dynamic>{
        'status': 1,
        'list': todayClaimed
            ? [
                <String, dynamic>{'day': today, 'vip_type': 'tvip'},
              ]
            : <Map<String, dynamic>>[],
      };
    }
    return <String, dynamic>{'status': 1};
  }

  @override
  Future<dynamic> getRaw(Uri uri) async => throw UnimplementedError();

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    throw UnimplementedError(path);
  }

  @override
  void close() {}
}

const _accountA = LoginSession(
  userId: '1001',
  token: 'token-1001',
  t1: 't1-1001',
);

const _accountB = LoginSession(
  userId: '1002',
  token: 'token-1002',
  t1: 't1-1002',
);

const _lastRunKeyPref = 'settings.vip_last_run_key';
const _lastStatusPref = 'settings.vip_last_status';

VipBackgroundTask _buildTask(_FakeVipClient client) {
  final task = VipBackgroundTask(MusicApi(client));
  addTearDown(task.dispose);
  return task;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'settings.auto_claim_vip_enabled': true,
    });
  });

  test('idle：领取在途时所有等待方拿到同一个未完成 Future，结束后才完成', () async {
    final client = _FakeVipClient()
      ..recordGate = Completer<void>()
      ..recordStarted = Completer<void>();
    final task = _buildTask(client);

    task.schedule(_accountA);
    await client.recordStarted!.future;
    expect(task.isClaiming, isTrue, reason: '请求已打到查记录接口，此刻应在领取中');

    final first = task.idle;
    expect(identical(task.idle, first), isTrue, reason: '在途时 idle 必须稳定是同一个 future');

    // 领取期间再 schedule（切号时控制器就会这么干）：不得把已有 Completer 换掉。
    task.schedule(_accountA);
    expect(
      identical(task.idle, first),
      isTrue,
      reason: '领取期间重复 schedule 不得丢弃已有 Completer',
    );

    var done = false;
    unawaited(first.then((_) => done = true));
    await pumpEventQueue();
    expect(done, isFalse, reason: '领取未结束时 idle 不得完成');

    client.recordGate!.complete();
    await first;
    expect(task.isClaiming, isFalse);
    // 空闲时立即完成，不等任何东西。
    await task.idle;
  });

  test('领取在途时切号：结果整份丢弃（不写状态/去重 key，不触发 onClaimSuccess）', () async {
    final client = _FakeVipClient()
      ..recordGate = Completer<void>()
      ..recordStarted = Completer<void>();
    final task = _buildTask(client);
    var successCallbacks = 0;
    task.onClaimSuccess = () => successCallbacks++;

    task.schedule(_accountA);
    await client.recordStarted!.future;
    final idle = task.idle;

    // 切号：AuthController 会同步调一次 schedule，身份快照立刻变成 B——
    // 于是这次仍在途的领取已经不属于当前身份。
    task.schedule(_accountB);
    client.recordGate!.complete();
    await idle;

    expect(task.lastStatus, VipClaimStatus.none, reason: '丢弃后不得写状态');
    expect(task.lastMessage, isEmpty, reason: '丢弃后不得写文案');
    expect(successCallbacks, 0, reason: '不得触发新账号的资料刷新');
    expect(
      client.gets,
      ['/youth/month/vip/record'],
      reason: '发现身份已变后不得再发升级请求',
    );

    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString(_lastRunKeyPref),
      isNull,
      reason: '旧账号的去重 key 不得落盘（否则新账号当天的领取会被吞掉）',
    );
    expect(prefs.getString(_lastStatusPref), isNull);
  });

  test('等不到领取结束时作废身份快照：在途结果同样被丢弃', () async {
    // 切号侧 12s 超时走的就是这条路（invalidateInflightClaim）。
    final client = _FakeVipClient()
      ..recordGate = Completer<void>()
      ..recordStarted = Completer<void>();
    final task = _buildTask(client);
    task.schedule(_accountA);
    await client.recordStarted!.future;

    final idle = task.idle;
    task.invalidateInflightClaim();
    client.recordGate!.complete();
    await idle;

    expect(task.lastStatus, VipClaimStatus.none);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_lastRunKeyPref), isNull);
  });

  test('身份未变时照常落地：状态/去重 key 写入并触发 onClaimSuccess', () async {
    final client = _FakeVipClient();
    final task = _buildTask(client);
    var successCallbacks = 0;
    task.onClaimSuccess = () => successCallbacks++;

    task.schedule(_accountA);
    await task.idle;

    expect(task.lastStatus, VipClaimStatus.success);
    expect(task.lastMessage, isNotEmpty);
    expect(successCallbacks, 1, reason: '正常领取不能被守卫误杀');
    expect(client.gets, ['/youth/month/vip/record', '/youth/day/vip/upgrade']);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_lastRunKeyPref), startsWith('1001@'));
  });
}
