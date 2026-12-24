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

  test('作废后又用原账号 schedule（切号回滚）：那次领取仍然作废', () async {
    final client = _FakeVipClient()
      ..recordGate = Completer<void>()
      ..recordStarted = Completer<void>();
    final task = _buildTask(client);
    task.schedule(_accountA);
    await client.recordStarted!.future;

    final idle = task.idle;
    // 切号 12s 超时：作废在途领取。
    task.invalidateInflightClaim();
    // 切号失败回滚：_rollbackSwitch 会用原账号再 schedule 一次，会话快照
    // 被设回 A。若身份守卫只比会话快照，这次领取就会「复活」并把结果
    // 记到 A 头上（A 当天被误判为已领取）。
    task.schedule(_accountA);
    client.recordGate!.complete();
    await idle;

    expect(task.lastStatus, VipClaimStatus.none, reason: '代次已作废，结果不得落地');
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

  test('切到另一个账号：上次领取结果的展示态被清空，去重 key 仍保留', () async {
    final client = _FakeVipClient();
    final task = _buildTask(client);
    // 关掉自动领取：本用例只看「展示态清理」，不希望 B 立刻领一次把状态写回去。
    await task.setAutoEnabled(false);

    await task.claimNow(_accountA);
    expect(task.lastStatus, VipClaimStatus.success);
    expect(task.lastClaimTime, isNotNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_lastRunKeyPref), startsWith('1001@'));

    // 切号：AuthController 成功路径会对新会话调一次 schedule。
    task.schedule(_accountB);
    await pumpEventQueue();

    expect(
      task.lastStatus,
      VipClaimStatus.none,
      reason: 'A 的「今日已领取」不能显示在 B 的设置页上',
    );
    expect(task.lastMessage, isEmpty);
    expect(task.lastClaimTime, isNull);
    expect(task.statusText(), '登录后自动领取每日 VIP');
    expect(
      prefs.getString(_lastRunKeyPref),
      startsWith('1001@'),
      reason: '去重 key 是跨账号去重的唯一依据，清掉会让已领过的账号当天再领一次',
    );
    expect(
      prefs.getString(_lastStatusPref),
      VipClaimStatus.none.name,
      reason: '展示态必须一起落盘清掉，否则冷启动又把上一个账号的结果读回来',
    );
    expect(prefs.getInt('settings.vip_last_time'), isNull);
  });

  test('同一账号重新登录（中间夹一次登出）不清掉它的领取结果', () async {
    final client = _FakeVipClient();
    final task = _buildTask(client);
    await task.setAutoEnabled(false);
    await task.claimNow(_accountA);
    expect(task.lastStatus, VipClaimStatus.success);

    // 登出 → 再用同一账号登录：不该把 A 当天的真实领取结果清掉。
    task.schedule(null);
    task.schedule(_accountA);
    await pumpEventQueue();
    expect(
      task.lastStatus,
      VipClaimStatus.success,
      reason: '同一账号的领取结果必须保留（登出只是隐藏设置页，不是换人）',
    );
  });

  test('登出后 claimNow(null) 不再拿旧会话去领取', () async {
    final client = _FakeVipClient();
    final task = _buildTask(client);
    await task.setAutoEnabled(false);
    await task.claimNow(_accountA);
    expect(task.lastStatus, VipClaimStatus.success);

    // _clearSession 走的就是 schedule(null)：最近会话必须一起作废。
    task.schedule(null);
    final callsBefore = client.gets.length;
    final result = await task.claimNow(null);

    expect(result.status, VipClaimStatus.failed);
    expect(result.message, contains('未登录'));
    expect(
      client.gets.length,
      callsBefore,
      reason: '登出后不得再为旧账号发起任何领取请求',
    );
  });

  test('跨重启：盘上展示态属于上一个账号时，新账号登录即被清空', () async {
    // 盘上留着 A 的领取结果 + 归属（A 领过 → 杀进程 → B 登录）。
    SharedPreferences.setMockInitialValues({
      'settings.auto_claim_vip_enabled': false,
      'settings.vip_last_status': VipClaimStatus.success.name,
      'settings.vip_last_message': '今日已领取',
      'settings.vip_last_time': 1700000000000,
      'settings.vip_display_owner': '1001',
    });
    final client = _FakeVipClient();
    // 新进程：全新的任务实例，内存里没有 owner 记忆。
    final task = _buildTask(client);

    task.schedule(_accountB);
    await pumpEventQueue();

    expect(
      task.lastStatus,
      VipClaimStatus.none,
      reason: '盘上那份是 A 的结果，B 不该看到「今日已领取」',
    );
    expect(task.lastClaimTime, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString('settings.vip_display_owner'),
      '1002',
      reason: '归属要跟着落到新账号，否则每次冷启动都会重新判一次换人',
    );
    expect(prefs.getString(_lastStatusPref), VipClaimStatus.none.name);
  });
}
