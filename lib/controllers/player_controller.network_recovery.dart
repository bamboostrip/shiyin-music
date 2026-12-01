// player_controller.network_recovery.dart —— PlayerController 的职责分片：
// 断网自动恢复 watchdog（P0：车机隧道场景，出隧道从断点续播）。
// 成员声明与字段（含跨分片契约）见 player_controller.dart。
part of 'player_controller.dart';

/// 外网探测周期：5s。
///
/// 与 [_kNetworkRecoveryBudget] 一起决定最坏等待：探测最长 3s（
/// [NetworkMonitor.probeInternet] 默认超时）+ 5s 间隔，出隧道后 5~8s 内
/// 续播。更密（1~2s）在车机弱信号下全是白掉的 TLS 往返，也更费电。
const Duration _kNetworkRecoveryProbeInterval = Duration(seconds: 5);

/// 单轮恢复的墙钟预算：10 分钟。
///
/// 隧道通勤的极端值（山区高速长隧道）也就几分钟；超时仍探不到外网说明
/// 不是「过隧道」而是真的没网/坏源，继续每 5s 探一次毫无收益。预算在
/// 「首次武装」时起算，每次成功续播后按新的一轮重新起算。
const Duration _kNetworkRecoveryBudget = Duration(minutes: 10);

/// 单轮最多自动续播次数：4 次。
///
/// **这是防死循环的主闸**：坏源/无版权/文件被删这类确定性失败，外网探测
/// **必然成功**（探测只证明「能出去」，不证明「这首能播」），没有次数上限
/// 就是「探测成功→重播→再失败→武装→探测成功…」的无限循环，每 5s 起播
/// 一次、每轮都弹一次 Toast。次数用尽即彻底收手，留给用户手动重试。
const int _kNetworkRecoveryMaxAttempts = 4;

/// 断网自动恢复 watchdog（车机过隧道场景）。
///
/// **症状**：进隧道断流 → 引擎报错或起播失败 → 控制器暂停并落错误态；
/// 出隧道后音乐不会自己回来，用户得手动点一次播放，且旧实现让恢复钩子
/// 从 0 秒重播，等于整首歌白听。
///
/// **为什么不能只用 [NetworkMonitor.onConnectivityRestored]**：车机进隧道时
/// 蜂窝/热点链路通常**并未断开**（modem 仍附着、手机热点仍连着），
/// connectivity_plus 全程报 mobile/wifi，「断→通」跃迁永远不发生——恢复
/// 事件等不到。所以失败停住后改为自己按周期探测外网
/// （[NetworkMonitor.probeInternet]），可达即从**断点**续播。
///
/// 它只负责「链路在、数据不通」这一种形态；链路真断（connectivity 报
/// none）时由 connectivity 钩子负责，那个钩子恢复时也会先
/// [_cancelNetworkRecovery] 让本 watchdog 收手——两路同时续播会互相打断。
mixin _PlayerNetworkRecovery on _PlayerControllerBase {
  /// 周期探测 timer（武装即建、收手即停）。
  Timer? _networkRecoveryTimer;

  /// 本轮待续播歌曲的 hash：与 [currentSong] 比对，换歌即收手。
  String? _networkRecoveryHash;

  /// 本轮待续播歌曲本身。
  ///
  /// 光比 hash 不够：云盘/边缘来源的 `hash` 可能是空串，两首不同的空 hash
  /// 歌会互相命中，把上一首的断点套到新歌上。身份判定统一走
  /// [_isSameSongIdentity]（与 playSong 的守卫同一套语义）。
  Song? _networkRecoverySong;

  /// 是否已有一次探测在途：周期 5s，而单次探测最坏 6s（HEAD 3s + close 3s），
  /// 不挡的话两个探测会重叠，后返回的那个会多烧一次重播次数。
  bool _networkRecoveryProbeInFlight = false;

  /// 「稳定播放 15s 后把次数预算归零」的独立计时器。
  ///
  /// 不能挂在 `_schedulePlayCache` 上：那条路径只在「允许预缓存且是网络音源」
  /// 时才走（蜂窝默认不预缓存、本地/已下载文件根本没有 networkUrl），
  /// 否则同一首歌一次烧完 4 次额度后，本次会话里永远不再自愈，且没有任何日志。
  Timer? _networkRecoveryStableTimer;

  /// 本轮待续播的断点（毫秒级，取自失败发生时的播放位置）。
  ///
  /// 与 [position] 分开保存是必须的：失败收尾会把展示位置复位到 0（
  /// `_setPositionBase(Duration.zero)`），之后再想取「断在哪」已经取不到；
  /// 而且这个断点要跨「错误态→用户长时间不操作→出隧道」存活。
  Duration _networkRecoveryPosition = Duration.zero;

  /// 本轮预算起点（首次武装时刻；收手时清空，下一轮重新起算）。
  DateTime? _networkRecoverySince;

  /// 本轮已自动续播次数（见 [_kNetworkRecoveryMaxAttempts]）。
  ///
  /// 只在「探测成功且真的发起续播」时累加——探测失败不累加，否则隧道里
  /// 4 个周期（20s）就把额度烧光，出隧道反而永远不续播。
  int _networkRecoveryAttempts = 0;

  /// 探测周期（生产恒为 [_kNetworkRecoveryProbeInterval]）。
  ///
  /// 仅测试可调小到几十毫秒：整套逻辑的价值就在「周期到了以后做什么」，
  /// 让每个用例真等 5s 会把回归测试拖成分钟级。
  @visibleForTesting
  Duration networkRecoveryProbeInterval = _kNetworkRecoveryProbeInterval;

  /// 预算计时时钟（[DateTime.now]）。仅测试可覆盖，免真实等待 10 分钟。
  @visibleForTesting
  DateTime Function() networkRecoveryNow = DateTime.now;

  /// 武装 watchdog：从 [at] 起的断点等待外网恢复后自动续播。
  ///
  /// 调用点只有两处（都在 playback 分片），且都是「即将落错误态」的那一刻：
  /// 1. [playSong] 的 catch 收尾（起播/加载失败）；
  /// 2. [_handleMidPlaybackError] 的「播放中断」失败路径（播放中断流）。
  @override
  void _armNetworkRecovery(Song song, Duration at) {
    // 先收掉上一轮 timer：下面两个提前 return 分支不 cancel 的话，上一首的
    // 周期探测会继续跑（最多白探测一次 5s 周期）才被 sameSong 收手。
    _networkRecoveryTimer?.cancel();
    _networkRecoveryTimer = null;
    // dispose 之后武装只会留下一个指向已释放控制器的周期 timer
    // （测试里直接表现为 "A Timer is still pending"），且错误态已无意义。
    if (_disposed) return;
    // 本地音源的失败与网络无关（文件没了 / 格式不认），探测成功也救不回来，
    // 白搭每 5s 一次唤醒与一次外网往返。
    if (song.source == SongSource.local) return;
    // 换了歌（用户手动切歌后新歌又失败 / 自动跳过换源）：次数与墙钟都按新歌
    // 重新起算——否则上一首烧掉的额度或预算会让新歌一次都不续播。
    if (_networkRecoveryHash != song.hash) {
      _networkRecoveryAttempts = 0;
      _networkRecoverySince = null;
    }
    _networkRecoveryHash = song.hash;
    _networkRecoverySong = song;
    _networkRecoveryPosition = at;
    // 只有首次武装才起算预算：同一轮失败里会「武装→续播失败→再武装」，
    // 每次都重置窗口的话长隧道里永远算不到超预算。
    _networkRecoverySince ??= networkRecoveryNow();
    _networkRecoveryTimer?.cancel();
    _networkRecoveryTimer = Timer.periodic(
      networkRecoveryProbeInterval,
      (_) => unawaited(_probeNetworkRecovery()),
    );
    debugPrint(
      '[时音][player] 断网恢复 watchdog 武装: ${song.title} '
      'pos=${at.inMilliseconds}ms',
    );
  }

  /// 周期回调：够不够得着外网；够得着就从断点续播一次。
  Future<void> _probeNetworkRecovery() async {
    if (_networkRecoveryProbeInFlight) return;
    if (_shouldGiveUpNetworkRecovery()) {
      _cancelNetworkRecovery();
      return;
    }
    _networkRecoveryProbeInFlight = true;
    try {
      // 探测最长 6s（HEAD 3s + close 3s 各自超时），期间状态可能已经变了。
      final reachable = await NetworkMonitor.instance.probeInternet();
      // 仍在隧道（连不上/超时）：什么都别做，下一个周期再探。
      // 这里刻意**不**累加 attempts —— 否则隧道里 4 个周期（20s）就把次数
      // 烧光，出隧道反而一次都不续播，这是本功能最容易写错的一处。
      if (_disposed || !reachable) return;
      // 探测期间用户完全可能已接管（点了播放/切歌/点了重试）或换源：
      // 起播前重检，否则会把用户刚点的歌抢回旧曲。
      if (_shouldGiveUpNetworkRecovery()) {
        _cancelNetworkRecovery();
        return;
      }
      final song = _networkRecoverySong;
      if (song == null || !_isSameSongIdentity(currentSong, song)) {
        _cancelNetworkRecovery();
        return;
      }
      _networkRecoveryAttempts++;
      // 只停 timer、**保留**本轮预算起点：紧接着就调 playSong，失败会重新武装；
      // 若在这里走 _cancelNetworkRecovery() 把 since 清空，10 分钟墙钟预算每轮
      // 都从零重算，实际只剩「4 次」一条闸（长隧道里会被拖成无限续播）。
      _networkRecoveryTimer?.cancel();
      _networkRecoveryTimer = null;
      final resumeAt = _resumableRecoveryPosition(song);
      debugPrint(
        '[时音][player] 外网可达，从断点自动续播: ${song.title} '
        'pos=${resumeAt?.inMilliseconds ?? 0}ms '
        '(第 $_networkRecoveryAttempts/$_kNetworkRecoveryMaxAttempts 次)',
      );
      // isRetry：内层不再做 2s 自动重试，失败直接落错误态并重新武装，由本
      // watchdog 的周期探测 + 次数上限 + 墙钟预算统一收敛节奏。
      // 不传 expectedIntent：这是**自动恢复**，沿用进入 playSong 时的当前
      // 代次（用户若已暂停/断连，代次已前进，起播会被状态机拒绝——正确）。
      // userInitiated:false 必须：自动续播不是用户意图，不能解除断连保护，
      // 否则断网重连后声音会自己切到扬声器外放。
      await _playAutomaticRecovery(song, initialPosition: resumeAt);
      if (_disposed) return;
      // 起播被状态机**静默**拦下的补手：playSong 开头会清 errorMessage，
      // 而断连保护/打断闩锁会让它直接返回——既没恢复播放、也没留下错误态。
      // watchdog 已在起播前自停，不补这一手用户就永远等不到下一次自愈。
      if (!isPlaying && !isPreparing && errorMessage == null) {
        debugPrint('[时音][player] 断网续播被状态机拦下，重新武装: ${song.title}');
        errorMessage = '播放中断，请稍后重试';
        notifyListeners();
        _armNetworkRecovery(song, _networkRecoveryPosition);
      }
    } finally {
      _networkRecoveryProbeInFlight = false;
    }
  }

  /// 续播落点：尾 3 秒内不恢复。
  ///
  /// 与启动恢复的 `_isResumablePosition` 同规则（那边是私有的 settings 分片
  /// 成员，跨 mixin 拿不到，这里按同一语义实现）：断点离曲尾不到 3 秒时
  /// seek 过去会立刻 completed → 自动下一首，用户看到的是「刚恢复就跳歌」。
  Duration? _resumableRecoveryPosition(Song song) {
    final at = _networkRecoveryPosition;
    if (at <= Duration.zero) return null;
    final total = song.duration;
    if (total != null && total > Duration.zero) {
      if (total - at <= const Duration(seconds: 3)) return null;
    }
    return at;
  }

  /// 停掉周期探测（可要求把次数预算一并归零）。
  ///
  /// [resetAttempts]：**起播成功**时传 true——这一轮失败链结束了，下一首
  /// 再失败应是全新的 4 次。用户收手/换歌/链路恢复等路径保持默认不清，
  /// 否则「续播→失败→再武装→续播」的次数永远撞不到上限。
  @override
  void _cancelNetworkRecovery() {
    _networkRecoveryTimer?.cancel();
    _networkRecoveryTimer = null;
    _networkRecoveryStableTimer?.cancel();
    _networkRecoveryStableTimer = null;
    // 清起点即结束本轮墙钟窗口（下一次武装重新起算）。
    _networkRecoverySince = null;
    // 断点与歌曲身份一并清掉：否则 connectivity 钩子（它读这两个字段）会把
    // 上一轮「网络中断」的断点套到另一原因产生的同名歌错误态上，把歌拉回
    // 几分钟处。钩子在调用本方法前已经采样过所需值，清空不影响它。
    _networkRecoverySong = null;
    _networkRecoveryHash = null;
    _networkRecoveryPosition = Duration.zero;
  }

  /// 起播成功后挂一个 15s 的「稳定播放」计时：到点仍在放同一首，才把上一轮
  /// 失败链的次数预算归零。归零不能放在「起播成功」那一刻——隧道里的典型
  /// 形态是「起播成功 → 播几秒再断」，那样 4 次上限永远撞不到。
  @override
  void _noteStablePlaybackStarted(Song song) {
    _networkRecoveryStableTimer?.cancel();
    _networkRecoveryStableTimer = Timer(const Duration(seconds: 15), () {
      if (_disposed || !isPlaying) return;
      if (!_isSameSongIdentity(currentSong, song)) return;
      _cancelNetworkRecovery();
      _networkRecoveryAttempts = 0;
    });
  }

  /// 收手判定（条件清单与理由见 [PlayerNetworkRecoveryLogic.shouldGiveUp]）。
  bool _shouldGiveUpNetworkRecovery() {
    return PlayerNetworkRecoveryLogic.shouldGiveUp(
      disposed: _disposed,
      playing: isPlaying,
      preparing: isPreparing,
      changingSource: _isChangingSource,
      tailSkipExhausted: _tailSkipExhausted,
      hasError: errorMessage != null,
      // 用身份比较而不是 hash 相等：云盘/边缘来源的 hash 可能是空串，两首
      // 不同的空 hash 歌会互相当成「同一首」，把旧断点套到新歌上。
      sameSong: _isSameSongIdentity(currentSong, _networkRecoverySong),
      since: _networkRecoverySince,
      now: networkRecoveryNow(),
      budget: _kNetworkRecoveryBudget,
      attempts: _networkRecoveryAttempts,
      maxAttempts: _kNetworkRecoveryMaxAttempts,
    );
  }

  // ---- 测试入口 ----------------------------------------------------------
  //
  // 生产路径只经 playSong 失败收尾与 timer 触达；这些入口让回归测试能
  // 直接摆状态、单步驱动一次 tick，而不必伪造整条网络失败链。

  /// 仅供测试：直接武装（等价于失败收尾处的 `_armNetworkRecovery`）。
  @visibleForTesting
  void armNetworkRecoveryForTest(Song song, Duration at) =>
      _armNetworkRecovery(song, at);

  /// 仅供测试：单步驱动一次周期回调。
  @visibleForTesting
  Future<void> probeNetworkRecoveryForTest() => _probeNetworkRecovery();

  /// 仅供测试：watchdog 是否仍在跑（timer 泄漏的唯一观测点）。
  @visibleForTesting
  bool get isNetworkRecoveryArmed => _networkRecoveryTimer?.isActive ?? false;

  /// 仅供测试：本轮已自动续播次数。
  @visibleForTesting
  int get networkRecoveryAttempts => _networkRecoveryAttempts;

  /// 仅供测试：本轮待续播断点。
  @visibleForTesting
  Duration get networkRecoveryPosition => _networkRecoveryPosition;
}
