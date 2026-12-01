import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_models.dart';
import 'music_api.dart';
import 'prefs_write.dart';

/// 领取会员后的结果状态。
enum VipClaimStatus { none, success, alreadyClaimed, failed }

/// 单次领取会员的对外结果，供 UI 反馈使用。
class VipClaimResult {
  const VipClaimResult(this.status, this.message);

  final VipClaimStatus status;
  final String message;

  static const empty = VipClaimResult(VipClaimStatus.none, '');
}

/// 自动领取酷狗概念版每日 VIP 的后台任务。
///
/// 触发时机：应用启动 / 从后台恢复 / 登录成功（见 [AuthController] 与
/// [main.dart]），以及用户在设置页手动点击“立即领取”。
/// 去重 key 与上次结果持久化在 SharedPreferences，跨重启保留。
class VipBackgroundTask extends ChangeNotifier {
  VipBackgroundTask(this._api);

  final MusicApi _api;

  /// 领取成功后触发，供外部刷新 VIP 信息（如 AuthController.refreshProfile）。
  VoidCallback? onClaimSuccess;

  static const _autoEnabledKey = 'settings.auto_claim_vip_enabled';
  static const _lastRunKeyKey = 'settings.vip_last_run_key';
  static const _lastStatusKey = 'settings.vip_last_status';
  static const _lastMessageKey = 'settings.vip_last_message';
  static const _lastTimeKey = 'settings.vip_last_time';
  /// 展示态归属账号：跨重启也要能认出「盘上这份结果是别人的」。
  static const _displayOwnerKey = 'settings.vip_display_owner';

  bool _loaded = false;
  bool _autoEnabled = true;
  bool _isClaiming = false;
  VipClaimStatus _lastStatus = VipClaimStatus.none;
  String _lastMessage = '';
  DateTime? _lastClaimTime;
  // 已成功跑过当日领取的去重 key（identity@date），跨重启持久化。
  String? _lastRunKey;
  // 记住最近一次有效 session，供 claimNow(null) 回退使用。
  LoginSession? _lastSession;
  /// 最近一次 [schedule] 传入的会话，代表「客户端此刻应当属于谁」。
  ///
  /// [MusicApi] 没有 session getter（会话是写进底层 client 的可变状态，切号
  /// 直接改它），在途领取只能靠这个字段判断自己的身份有没有被切走——所以
  /// [schedule] **每次**都要同步它，包括正在领取时的重复调用（见
  /// [_identityUnchanged]）。
  LoginSession? _scheduledSession;
  /// 本次领取开始时固定的身份快照，与 [_scheduledSession] 比对。
  LoginSession? _claimingSession;
  /// 领取在途时的「结束信号」；空闲为 null。见 [idle]。
  Completer<void>? _claimIdle;

  /// 领取代次：每次「作废在途领取」时自增，[schedule] 永不回退。
  ///
  /// 身份守卫不能只比 [_scheduledSession]：切号失败**回滚**时 `_rollbackSwitch`
  /// 会用原账号再 schedule 一次，把快照设回原值——一次已经用新账号会话发过
  /// 请求的领取就会重新被判成「身份未变」，把结果（去重 key / 今日已领取）
  /// 记到原账号头上。代次是单向的，能永久作废那次领取。
  int _claimEpoch = 0;
  /// 本次领取开始时固定的代次，见 [_claimEpoch]。
  int _claimingEpoch = 0;

  /// 展示态持久化的串行链（见 [_queuePersistState]）。
  Future<void> _persistChain = Future<void>.value();

  /// 「上次领取结果」这份展示态属于哪个账号（见 [_noteClaimOwner]）。
  ///
  /// 与 [_scheduledSession] 分开存：后者在登出时被清成 null，拿它当「上一个
  /// 账号」会把「A 登出 → B 登录」看成没换人。同时**持久化**：不落盘的话，
  /// 「A 领过 → 杀进程 → B 登录」时新进程里它是 null，`_noteClaimOwner` 判不出
  /// 换人，B 的设置页会一直显示 A 的「今日已领取」。
  String? _displayOwnerUid;

  bool get autoEnabled => _autoEnabled;
  bool get isClaiming => _isClaiming;

  /// 正在领取时返回一个在领取结束（成功/失败/异常）后完成的 Future；空闲时立即完成。
  ///
  /// 切号必须等它（见 `AuthController._switchAccountLocked`）：在途领取打的是
  /// **旧账号**的会话，抢在它前面改写会话会让请求落到新账号、去重 key 却记在
  /// 旧账号上。领取期间重复调用 [schedule] 不会替换这个 Completer——等待方
  /// 拿到的始终是同一次领取的结束信号，不会被误判成「已经空闲」。
  Future<void> get idle => _claimIdle?.future ?? Future<void>.value();

  VipClaimStatus get lastStatus => _lastStatus;
  String get lastMessage => _lastMessage;
  DateTime? get lastClaimTime => _lastClaimTime;

  /// 从持久化载入开关与上次结果（幂等）。
  Future<void> loadPrefsOnce() async {
    if (_loaded) return;
    final prefs = await SharedPreferences.getInstance();
    _autoEnabled = prefs.getBool(_autoEnabledKey) ?? true;
    _lastRunKey = prefs.getString(_lastRunKeyKey);
    _lastStatus = VipClaimStatus.values.firstWhere(
      (s) => s.name == prefs.getString(_lastStatusKey),
      orElse: () => VipClaimStatus.none,
    );
    _lastMessage = prefs.getString(_lastMessageKey) ?? '';
    final millis = prefs.getInt(_lastTimeKey);
    if (millis != null) {
      _lastClaimTime = DateTime.fromMillisecondsSinceEpoch(millis);
    }
    // 展示态归属也要读回来：跨重启后靠它认出「盘上这份结果是上一个账号的」。
    // 用 `??=`：冷启动时 [schedule] 可能先于本方法执行（它已经用新会话把
    // owner 写成新账号了），这里若无条件覆盖，会把「刚识别出的换人」抹掉，
    // 跨重启认人就在最需要的首次调用上失效。
    _displayOwnerUid ??= prefs.getString(_displayOwnerKey);
    _loaded = true;
    notifyListeners();
  }

  /// 开关切换：持久化 + 通知。开启时不立即触发，由后续 resume/restore 或手动领取触发。
  Future<void> setAutoEnabled(bool enabled) async {
    if (_autoEnabled == enabled) return;
    _autoEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoEnabledKey, enabled);
    notifyListeners();
  }

  /// 静默自动领取：受 [autoEnabled] 与当日去重 key 约束。
  void schedule(LoginSession? session) {
    // 身份快照必须放在所有 return **之前**同步：领取在途时切号会再调一次
    // schedule，正是这次赋值让在途领取在下一个 await 点发现「我已经不属于
    // 当前身份」并丢弃结果（见 [_performClaim] 的身份守卫）。
    _scheduledSession = session;
    if (session == null) {
      // 登出/移除：连同 [_lastSession] 一起清。留着它，播放器的 VIP 重试
      // （claimNow(null) 回退到最近会话）会拿已登出的身份继续领取。
      _lastSession = null;
    } else if (session.isValid) {
      _lastSession = session;
    }
    // 换人清展示态：**必须等 prefs 读回之后**再判（盘上的 `vip_display_owner`
    // 是跨重启识别「这份结果是谁的」的唯一线索）。因此走异步、且不依赖
    // `autoEnabled`——关掉自动领取时同样要清，否则 B 的设置页会一直显示
    // A 的「今日已领取」。
    unawaited(_syncClaimOwner(session));
    if (!_autoEnabled) return;
    // 已在领取：不重新发起，但绝不替换 [_claimIdle]——领取期间再 schedule 的
    // 等待方必须拿到同一个 future，换成新的会让它以为「已经空闲」而立刻改写
    // 会话。
    if (_isClaiming) return;
    final runKey = _buildRunKey(session);
    if (runKey == null) return;

    _beginClaim();
    var enteredClaimBody = false;
    unawaited(() async {
      try {
        await loadPrefsOnce();
        if (!_autoEnabled || runKey == _lastRunKey) {
          // 去重命中：没进领取体，但仍要放行 idle 等待方，否则切号会白等满超时。
          _endClaim();
          return;
        }
        enteredClaimBody = true;
        await _performClaim(runKey, identity: session);
      } catch (error, stackTrace) {
        // loadPrefsOnce 抛错（磁盘异常/平台异常）若不兜：_isClaiming 永久
        // true、[_claimIdle] 永不完成——之后每次切号都要白等满 12s 超时，
        // 自动领取在本会话里彻底失效。
        debugPrint('[时音][vip-task] 自动领取启动失败: $error');
        debugPrintStack(stackTrace: stackTrace);
      } finally {
        // 正常路径 _performClaim 的 finally 已经收过尾（_isClaiming=false）；
        // 这里只兜「没走到领取体就抛了」的路径。用局部变量而不是再看
        // _isClaiming：收尾的 notifyListeners 可能同步触发一次新的领取。
        if (!enteredClaimBody && _isClaiming) _endClaim();
      }
    }());
  }

  /// 手动领取：跳过当日去重，返回结果供 UI 反馈。
  /// 传入 null 时回退到最近一次 schedule 记住的 session。
  Future<VipClaimResult> claimNow(LoginSession? session) async {
    await loadPrefsOnce();
    if (_isClaiming) return const VipClaimResult(VipClaimStatus.none, '正在领取中');
    final effectiveSession = session ?? _lastSession;
    final runKey = _buildRunKey(effectiveSession);
    if (runKey == null) {
      return const VipClaimResult(VipClaimStatus.failed, '未登录，无法领取');
    }

    // 手动领取同样要登记身份：否则它和自动领取一样，切号后会把请求打到新
    // 账号、把结果记到旧账号的去重 key 上。
    _scheduledSession = effectiveSession;
    // 手动领取也可能属于另一个账号（设置页传的是当前会话，理论上不变；
    // 播放器重试走 claimNow(null) 回退到最近会话）：换人时同样先清展示态，
    // 免得 B 的手动领取过程中还挂着 A 的「今日已领取」。
    if (_noteClaimOwner(effectiveSession)) {
      _resetClaimDisplayState();
    }
    _beginClaim();
    try {
      return await _performClaim(runKey, identity: effectiveSession);
    } finally {
      // _performClaim 的 finally 已经收过尾（正常路径下这里是空操作），
      // 只为兜住「领取体还没进 finally 就抛了」的极端情况。
      _endClaim();
    }
  }

  /// 换账号时清空「上次领取结果」的展示态（内存 + 磁盘）。
  ///
  /// 只清展示三件套；[_lastRunKey] 保留——它按 `identity@date` 构键，是跨账号
  /// 唯一的去重依据，清掉会让刚领过的账号当天再领一次（服务端 alreadyClaimed
  /// 会兜住，但白白多打一轮请求，且状态文案会跳）。
  void _resetClaimDisplayState() {
    if (_lastStatus == VipClaimStatus.none &&
        _lastMessage.isEmpty &&
        _lastClaimTime == null) {
      return;
    }
    _lastStatus = VipClaimStatus.none;
    _lastMessage = '';
    _lastClaimTime = null;
    // 必须落盘：否则下次冷启动 loadPrefsOnce 又把上一个账号的结果读回来。
    // 串行化写：这里与 _performClaim 收尾的 _persistState 可能交错（领取在途
    // 时切号），两路都读字段再写盘会混出「status=none + 旧去重 key」的半旧
    // 状态。_persistChain 保证同一时刻只有一次读-写。
    _queuePersistState();
    notifyListeners();
  }

  /// 持久化状态（串行链：后一次等前一次写完再读字段）。
  void _queuePersistState() {
    _persistChain = _persistChain.then((_) => _persistState());
  }

  /// 等 prefs 读回后再判「换人」，需要时清掉展示态（见 [schedule]）。
  ///
  /// 顺序保证：本方法在 [schedule] 里先于领取闭包调用，两者的 `loadPrefsOnce`
  /// 续体按注册顺序执行，所以「清展示态」一定发生在「写入本次领取结果」之前，
  /// 不会把刚领到的结果又擦掉。
  Future<void> _syncClaimOwner(LoginSession? session) async {
    try {
      await loadPrefsOnce();
    } catch (_) {
      // 读盘失败：按「未知归属」处理，宁可不清也不误清。
      return;
    }
    if (_noteClaimOwner(session)) {
      _resetClaimDisplayState();
    }
  }

  /// 记录「这次操作属于哪个账号」，返回是否**换了人**。
  ///
  /// 用独立的 [_displayOwnerUid] 而不是直接比 [_scheduledSession]：登出会
  /// `schedule(null)` 把会话快照清空，若拿它当「上一个账号」，那么
  /// 「A 登出 → B 登录」会看不出换人（前值已为 null），B 的设置页就会显示
  /// A 的领取结果；而「A 登出 → A 再登录」又会被误判成换人，把 A 当天的
  /// 真实领取结果清掉。
  bool _noteClaimOwner(LoginSession? session) {
    final uid = session?.userId;
    if (uid == null || uid.isEmpty) return false;
    final changed = _displayOwnerUid != null && _displayOwnerUid != uid;
    _displayOwnerUid = uid;
    // 归属落盘：下次冷启动才能认出盘上的展示态是谁的（见字段注释）。
    unawaited(_persistDisplayOwner(uid));
    return changed;
  }

  Future<void> _persistDisplayOwner(String uid) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringIfChanged(_displayOwnerKey, uid);
    } catch (error) {
      debugPrint('[时音][vip-task] persist display owner failed: $error');
    }
  }

  /// 让在途领取在下一个 await 点判定「身份已变」并丢弃结果。
  ///
  /// 给「等不到 [idle] 完成就要切号」的场景用（见
  /// `AuthController._switchAccountLocked` 的 12s 超时）：那次领取可能还在
  /// 跑，但结果一律作废，不会把旧账号的去重 key/状态记到新账号头上。
  /// 切号成功后 [schedule] 会用新会话重新同步身份快照。
  void invalidateInflightClaim() {
    _scheduledSession = null;
    // 代次 +1：即使随后有 schedule 把会话快照设回原账号（切号失败回滚就会
    // 这样），那次领取也永远回不到「身份未变」（见 [_claimEpoch]）。
    _claimEpoch++;
  }

  /// 标记领取开始并挂上新的结束信号。
  ///
  /// 只有真正发起领取时才换 Completer：领取在途时的重复 schedule 走的是
  /// [schedule] 的早退分支，碰不到这里，已有等待方不会被打断。
  void _beginClaim() {
    _isClaiming = true;
    _claimIdle = Completer<void>();
    notifyListeners();
  }

  /// 领取收尾：落「不在领取」→ 放行 [idle] 等待方 → 通知 UI。
  ///
  /// 顺序不能反：等待方被唤醒后可能立刻为新账号 [schedule]，此时 _isClaiming
  /// 若还是 true，那次领取会被当成重复请求丢掉（新账号当天就领不到）。
  void _endClaim() {
    if (!_isClaiming && _claimIdle == null) return;
    _isClaiming = false;
    final completer = _claimIdle;
    _claimIdle = null;
    if (completer != null && !completer.isCompleted) completer.complete();
    notifyListeners();
  }

  /// 用于 UI 副标题的简要状态文案。
  String statusText() {
    if (_lastStatus == VipClaimStatus.none) {
      return '登录后自动领取每日 VIP';
    }
    final time = _lastClaimTime == null ? '' : _formatTime(_lastClaimTime!);
    switch (_lastStatus) {
      case VipClaimStatus.success:
        return '上次领取：$time 成功';
      case VipClaimStatus.alreadyClaimed:
        return '今日已领取 $time';
      case VipClaimStatus.failed:
        return '上次失败：${_lastMessage.isEmpty ? '请稍后重试' : _lastMessage}';
      case VipClaimStatus.none:
        return '登录后自动领取每日 VIP';
    }
  }

  String? _buildRunKey(LoginSession? session) {
    if (session?.isValid != true) return null;
    // 取第一个"非空"身份：QR 登录会话的 userId 是空字符串（非 null），
    // ?? 链会停在空串上导致返回 null，自动领取在重启后静默失效。
    final identity = [session?.userId, session?.sessionId, session?.token]
        .firstWhere((s) => s != null && s.isNotEmpty, orElse: () => null);
    if (identity == null || identity.isEmpty) return null;
    final today = DateTime.now().toIso8601String().split('T').first;
    return '$identity@$today';
  }

  /// 执行 查记录→领取→升级 的完整流程，并持久化结果。
  ///
  /// [identity] 是本次领取所属的身份快照（进入时写进 [_claimingSession]）。
  /// 每个 await 之后都要校验它是否仍是「当前应属于谁」（[_scheduledSession]
  /// 由切号时的 [schedule] 同步更新）；不一致说明账号已被切走，本次结果属于
  /// 旧账号，必须整份丢弃——否则请求打到新账号、去重 key 却记在旧账号上，
  /// 新账号当天的领取还会被当成「今天已经领过」吞掉。
  Future<VipClaimResult> _performClaim(
    String runKey, {
    required LoginSession? identity,
  }) async {
    _claimingSession = identity;
    // 代次快照：`invalidateInflightClaim()` 之后（含切号回滚把会话快照设回
    // 原账号的路径）本次领取一律作废。
    _claimingEpoch = _claimEpoch;
    try {
      VipClaimResult result;
      try {
        final history = await _api.vipReceiveHistory();
        if (!_identityUnchanged) return _discardClaim('查询领取记录后');
        if (history.status != 1) {
          result = VipClaimResult(
            VipClaimStatus.failed,
            '查询领取记录失败（${history.errorCode ?? '未知'}）',
          );
        } else {
          final today = DateTime.now().toIso8601String().split('T').first;
          VipReceiveItem? todayRecord;
          for (final item in history.items) {
            if (item.day == today) {
              todayRecord = item;
              break;
            }
          }

          if (todayRecord == null) {
            final daily = await _api.dailyVip();
            if (!_identityUnchanged) return _discardClaim('领取每日 VIP 后');
            if (daily.status != 1) {
              result = VipClaimResult(
                VipClaimStatus.failed,
                '领取失败（${daily.errorCode ?? '未知'}）',
              );
            } else {
              await Future<void>.delayed(const Duration(seconds: 1));
              if (!_identityUnchanged) return _discardClaim('领取每日 VIP 后');
              final upgraded = await _upgradeVipReward();
              if (!_identityUnchanged) return _discardClaim('升级概念版 VIP 后');
              result = upgraded
                  ? const VipClaimResult(
                      VipClaimStatus.success, '今日已领取并升级为概念版 VIP',
                    )
                  : const VipClaimResult(
                      VipClaimStatus.success, '今日 VIP 已领取，升级未成功',
                    );
            }
          } else if (todayRecord.vipType == 'tvip') {
            final upgraded = await _upgradeVipReward();
            if (!_identityUnchanged) return _discardClaim('升级概念版 VIP 后');
            result = upgraded
                ? const VipClaimResult(VipClaimStatus.success, '已升级为概念版 VIP')
                : const VipClaimResult(
                    VipClaimStatus.alreadyClaimed, '今日概念版 VIP 已领取',
                  );
          } else {
            result = const VipClaimResult(
              VipClaimStatus.alreadyClaimed, '今日 VIP 已领取',
            );
          }
        }
      } catch (error, stackTrace) {
        result = VipClaimResult(VipClaimStatus.failed, '领取异常：$error');
        debugPrint('[时音][vip-task] claim failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }

      // 落地前最后一道闸：异常分支没有逐 await 校验，这里统一补一次。
      if (!_identityUnchanged) return _discardClaim('写回结果前');

      _lastStatus = result.status;
      _lastMessage = result.message;
      _lastClaimTime = DateTime.now();
      // 仅在成功或已领取时记录当日去重 key，避免失败后当日不再重试。
      if (result.status == VipClaimStatus.success ||
          result.status == VipClaimStatus.alreadyClaimed) {
        _lastRunKey = runKey;
      }
      // 走同一条串行链（见 _queuePersistState）：与「换人清展示态」的写盘
      // 交错会混出半旧半新的盘上状态。
      _queuePersistState();
      await _persistChain;
      // 落盘也是 await 点（极端情况下期间仍可能切号）：回调会让**当前**账号
      // 去刷新资料，身份已变时不能再触发。
      if (result.status == VipClaimStatus.success && _identityUnchanged) {
        onClaimSuccess?.call();
      }
      notifyListeners();
      return result;
    } finally {
      _claimingSession = null;
      // 无论成功、失败、异常还是「身份已变被丢弃」，都必须在这里放行等待方：
      // AuthController 切号就是靠 [idle] 判断「可以改写会话了」。
      _endClaim();
    }
  }

  /// 领取开始时的身份是否仍是当前身份。
  ///
  /// 只比 userId/token（昵称/头像与鉴权无关，切号后不同也不影响「请求打到
  /// 谁」）。`MusicApi` 没有 session getter，当前身份只能取 [schedule] 同步
  /// 过来的 [_scheduledSession]；[invalidateInflightClaim] 会把它清成 null，
  /// 于是任何在途领取都会被判定为「身份已变」。
  bool get _identityUnchanged {
    // 代次先行：`invalidateInflightClaim()` 之后即使会话快照被设回原账号
    // （切号失败回滚），这次领取也必须作废。
    if (_claimingEpoch != _claimEpoch) return false;
    final claiming = _claimingSession;
    if (claiming == null) return true;
    final scheduled = _scheduledSession;
    return claiming.userId == scheduled?.userId &&
        claiming.token == scheduled?.token;
  }

  /// 身份已变：本次结果整份丢弃。
  ///
  /// 不写 [_lastRunKey]（写成旧账号会把新账号当天的领取当成「已领过」吞掉）、
  /// 不写状态/文案（UI 会把旧账号的结果显示成新账号的）、不触发
  /// [onClaimSuccess]（那是旧账号的刷新信号），只留一条日志。
  VipClaimResult _discardClaim(String stage) {
    debugPrint('[时音][vip-task] 领取期间身份已切换，丢弃本次结果（$stage）');
    return VipClaimResult.empty;
  }

  Future<bool> _upgradeVipReward() async {
    final result = await _api.upgradeVipReward();
    return result.status == 1;
  }

  Future<void> _persistState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_lastStatusKey, _lastStatus.name);
      await prefs.setString(_lastMessageKey, _lastMessage);
      // 换账号会把 _lastClaimTime 清空（见 _resetClaimDisplayState）：此时
      // 必须删键而不是 setInt(null!)，否则这里直接抛空指针、状态清不掉。
      final time = _lastClaimTime;
      if (time == null) {
        await prefs.removeIfExists(_lastTimeKey);
      } else {
        await prefs.setInt(_lastTimeKey, time.millisecondsSinceEpoch);
      }
      if (_lastRunKey != null) {
        await prefs.setString(_lastRunKeyKey, _lastRunKey!);
      }
    } catch (error) {
      debugPrint('[时音][vip-task] persist state failed: $error');
    }
  }

  String _formatTime(DateTime t) {
    final hh = t.hour.toString().padLeft(2, '0');
    final mm = t.minute.toString().padLeft(2, '0');
    return '${t.month}-${t.day} $hh:$mm';
  }
}
