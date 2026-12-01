import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/cache_service.dart';
import '../../services/network_monitor.dart';

/// 内容区块的「缓存 + SWR（stale-while-revalidate）」状态基类。
///
/// 统一首页三个内容区块（推荐 / 排行榜 / 电台）此前各自手写的生命周期骨架：
/// - 冷启动单 flight：内存缓存 → 磁盘缓存 → 网络（命中前两级不重复请求）；
/// - 磁盘命中先上屏，后台静默刷新；失败/空结果保持缓存，不闪错误页；
/// - 手动刷新（[refresh]）：自增代数作废在途响应，驱动横轨回位与均衡器动画；
/// - 断网进入停留在缓存/错误页，网络恢复后自动静默刷新；
/// - 代数（epoch）防倒灌：旧代数晚到的响应不写缓存、不覆盖 UI。
///
/// 页面只实现数据钩子：
/// - [fetchData]：组合请求、图片合并、分部容错都装在这里；
/// - [decodeCache]/[encodeCache]/[hasContent]/[cacheKey]/[cacheTtl]：持久化契约；
/// - [cachedData]：静态内存缓存存取（Dart 泛型基类无法声明静态成员）。
///
/// 主数据之外的附加数据（如排行榜的新歌推荐，独立缓存 key、独立 Future）走
/// [restoreSidecarFromDisk] / [onSectionRestored] / [loadSidecar] 三个钩子，
/// 由页面自管；推荐页 / 电台页无附加数据，使用默认空实现即可。
///
/// 空结果的统一语义：不写缓存、不覆盖内存缓存；静默刷新拿到空响应视同失败
/// （保持旧数据上屏），手动刷新拿到空响应如实展示空态（用户主动动作）。
abstract class SwrSectionState<W extends StatefulWidget, T> extends State<W> {
  // ---------------- 子类必须实现的数据钩子 ----------------

  CacheService get cache;

  /// 静态内存缓存（进程内跨页面保活，如首页 tab 切换不重拉）。
  T? get cachedData;
  set cachedData(T? value);

  String get cacheKey;
  Duration get cacheTtl;

  T decodeCache(Map<String, dynamic> json);
  Map<String, dynamic> encodeCache(T data);

  /// 是否有实际内容：全空说明多半是接口异常的静默空数据。
  bool hasContent(T data);

  /// 拉取主数据。
  Future<T> fetchData();

  // ---------------- 子类可选覆写的行为钩子 ----------------

  /// 网络加载是否就绪。返回 false 时冷启动无缓存也不发请求（保持骨架，
  /// 等就绪后由页面调 [loadIfNeverLoaded]）。默认 true。
  bool get readyToFetch => true;

  /// 数据归属令牌：任何「随身份变化」的标识（如当前账号 id）。
  ///
  /// 装载开始与落地时各取一次，不一致即丢弃本次结果。它专门堵一条本类刻意
  /// 保留的路径：[_startNetworkLoad] 允许 dispose 后仍让在途响应落地（为了
  /// 预热内存/磁盘缓存）。桌面骨架把首页放进 LazyIndexedStack 淘汰后，旧实例
  /// 的响应可能在**换了账号之后**才回来——那时 widget 树已经属于新账号，
  /// 写进静态缓存/磁盘就等于把上一个账号的数据标成新账号的（子类的 setter
  /// 按写入时的身份打标），控制器那边的「换人就删缓存」也被绕过。
  ///
  /// 默认 null（无身份概念的内容区块，如排行榜/电台）。
  Object? get dataOwnerToken => null;

  /// 主数据每次落地（内存/磁盘恢复或网络刷新完成）后回调，如推荐页的
  /// 自动播放恢复。可能被多次调用，实现需自带幂等。
  void onDataArrived(T data) {}

  /// 手动刷新开始时回调（此时 [railResetEpoch] 已自增）。
  void onManualRefreshStart() {}

  /// 冷启动磁盘恢复阶段与主数据并发调用一次：恢复附加数据的磁盘缓存。
  Future<void> restoreSidecarFromDisk() async {}

  /// 主数据命中缓存（内存或磁盘）上屏后调用：恢复附加数据的展示态。
  void onSectionRestored() {}

  /// 每个网络刷新周期（冷启动直连 / 静默刷新 / 手动刷新）开始时与主数据
  /// 并发调用：加载附加数据。异常由基类吞掉，不影响主数据。
  Future<void>? loadSidecar(int epoch) => null;

  // ---------------- 基类持有的骨架状态 ----------------

  Future<T>? _future;
  int _loadEpoch = 0;
  /// 刷新所有权序号：换人时旧的刷新收尾不得清掉新刷新的在途标记
  /// （见 [_silentRefresh] 的 finally 与 [refresh] 的尾部）。
  int _refreshSerial = 0;
  bool _silentRefreshing = false;
  bool _manualRefreshing = false;
  int _railResetEpoch = 0;
  StreamSubscription<void>? _networkRestoredSub;

  /// 主数据 Future；null 表示磁盘恢复中或等待就绪（页面显示骨架）。
  @protected
  Future<T>? get sectionFuture => _future;

  /// 顶部均衡器刷新动画的可见性（静默或手动刷新在途）。
  @protected
  bool get showRefreshEqualizer => _silentRefreshing || _manualRefreshing;

  /// 横轨重置代数：手动刷新自增，页面用它做 ValueKey 重建横轨回最左。
  @protected
  int get railResetEpoch => _railResetEpoch;

  /// 当前加载代数（附加数据写缓存守卫用，见 [loadSidecar]）。
  @protected
  int get currentEpoch => _loadEpoch;

  @override
  void initState() {
    super.initState();
    final cached = cachedData;
    if (cached != null) {
      _future = Future.value(cached);
      onDataArrived(cached);
      onSectionRestored();
      _silentRefresh();
    } else {
      _initFromDiskOrNetwork();
    }
    // 断网进入会停留在错误/缓存页上，恢复网络后自动刷新。
    _networkRestoredSub = NetworkMonitor.instance.onConnectivityRestored
        .listen((_) => _silentRefresh());
  }

  @override
  void dispose() {
    _networkRestoredSub?.cancel();
    super.dispose();
  }

  /// 冷启动单 flight：先读磁盘，命中则显示缓存 + 静默刷新，未命中才走网络。
  Future<void> _initFromDiskOrNetwork() async {
    final epoch = ++_loadEpoch;
    // 附加数据的磁盘读取与主数据并发，尽早启动。
    final sidecarFuture = restoreSidecarFromDisk();
    try {
      final result = await cache.read<T>(
        cacheKey,
        decode: decodeCache,
        ttl: cacheTtl,
      );
      // 磁盘读取期间用户已手动刷新（epoch 变化）：让位，不再回写缓存态。
      if (!mounted || epoch != _loadEpoch) return;
      if (result != null) {
        try {
          final data = result.data;
          if (hasContent(data)) {
            await _adoptRestoredData(data, sidecarFuture, epoch);
            return;
          }
        } catch (_) {
          // 缓存损坏则继续走网络。
        }
      }
    } catch (_) {
      // 磁盘读取失败则继续走网络。
    }
    if (!mounted || epoch != _loadEpoch) return;
    try {
      await sidecarFuture;
    } catch (_) {}
    if (!mounted || epoch != _loadEpoch) return;
    if (!readyToFetch) return;
    _startNetworkLoad(epoch);
  }

  /// 缓存数据上屏（内存 / 磁盘恢复共用）。
  Future<void> _adoptRestoredData(
    T data,
    Future<void> sidecarFuture,
    int epoch,
  ) async {
    cachedData = data;
    try {
      await sidecarFuture;
    } catch (_) {}
    // 等待附加数据期间用户已手动刷新（epoch 变化）：旧缓存不能覆盖新响应。
    if (!mounted || epoch != _loadEpoch) return;
    setState(() {
      _future = Future.value(data);
    });
    onSectionRestored();
    onDataArrived(data);
    _silentRefresh();
  }

  /// 冷启动直连网络（磁盘未命中或缓存损坏）。
  void _startNetworkLoad(int epoch) {
    final future = fetchData();
    // 归属令牌在**发起时**快照：落地时若身份已变（换号/登出），这份数据
    // 不属于当前账号，绝不能写内存缓存/磁盘（见 [dataOwnerToken]）。
    final ownerToken = dataOwnerToken;
    _future = future;
    unawaited(_runSidecar(loadSidecar(epoch)));
    // 契约：此处刻意不加 mounted 守卫（仅 epoch 守卫）——dispose 后仍允许
    // 在途请求落地写内存/磁盘缓存（LazyIndexedStack LRU 淘汰重进后秒显）；
    // 因此 onDataArrived 实现方必须自行 mounted 守卫。
    unawaited(future.then((data) {
      if (epoch == _loadEpoch &&
          dataOwnerToken == ownerToken &&
          hasContent(data)) {
        cachedData = data;
        unawaited(_persist(data));
        onDataArrived(data);
      }
    }).catchError((Object _) {}));
    setState(() {});
  }

  /// 后台静默刷新：成功更新 UI 与缓存，失败/空结果保持缓存不变。
  Future<void> _silentRefresh() async {
    if (_silentRefreshing) return;
    // 冷启动仍在磁盘恢复窗口（无 future、无内存缓存）时让位给
    // _initFromDiskOrNetwork：此时抢跑会自增代数作废 init 的恢复结果，
    // 而 fetch 失败后 _future 仍是 null——页面停在无错误态、无重试的
    // 骨架上，成为死胡同（只能等下一次网络事件/登录态变化解锁）。
    if (_future == null && cachedData == null) return;
    final epoch = ++_loadEpoch;
    final serial = ++_refreshSerial;
    final ownerToken = dataOwnerToken;
    _silentRefreshing = true;
    // 触发一次重建，让顶部均衡器动画即时出现。
    if (mounted) setState(() {});
    try {
      final sidecarFuture = loadSidecar(epoch);
      final data = await fetchData();
      // 等待期间用户已手动刷新（epoch 变化）：丢弃本响应，避免旧数据倒灌。
      // 身份也变了（dataOwnerToken 不同）：响应属于上一个账号，同样丢弃。
      if (!mounted || epoch != _loadEpoch) return;
      if (dataOwnerToken != ownerToken) return;
      if (!hasContent(data)) return;
      cachedData = data;
      unawaited(_persist(data));
      setState(() {
        _future = Future.value(data);
      });
      onDataArrived(data);
      // 附加数据落地后再收均衡器动画（保持原先「整周期一条动画」语义）。
      await _runSidecar(sidecarFuture);
    } catch (_) {
      // 静默刷新失败，保持缓存数据不变
    } finally {
      // 只有「最后发起的那次」才允许清标记：换人会把标记清掉并另起一次刷新，
      // 旧的这次收尾若也清，第三次刷新就能并发进来（重复请求 + 动画提前收）。
      if (serial == _refreshSerial) _silentRefreshing = false;
      // 收起顶部均衡器动画（正常路径已有 setState 更新数据，这里兜底早退分支）。
      if (mounted) setState(() {});
    }
  }

  /// 手动刷新起跑前先让均衡器展开的时间：[RefreshEqualizer] 的高度过渡
  /// 第一帧从 0 开始（AnimatedSize 裁剪子内容），横轨换 Key 整轨重建、
  /// 发请求等重活若叠在首帧会把帧率打没，动画要等刷新结束才可见。
  /// 延后约 100ms（easeOutCubic 下已展开 ~78%）再上重活，保证用户
  /// 先看到「正在刷新」的反馈。
  static const _refreshWarmup = Duration(milliseconds: 100);

  /// 对外入口：手动刷新（双击首页 / 桌面刷新按钮 / 下拉刷新 / 错误重试）。
  ///
  /// 双击刷新优先级最高：自增代数使在途的静默刷新/冷启动恢复响应作废。
  /// 已在手动刷新中则忽略后续点按：否则首次完成会把 [_manualRefreshing]
  /// 清掉，第二次仍在途时均衡器动画会提前收起（数据安全由代数保证，
  /// 不受此影响）。
  Future<void> refresh() async {
    if (_manualRefreshing) {
      return;
    }
    final epoch = ++_loadEpoch;
    final serial = ++_refreshSerial;
    _manualRefreshing = true;
    // 先只翻刷新态重建（轻帧）：顶部均衡器当帧出现。等展开过渡明显
    // 可见后再启动重活，见 [_refreshWarmup]。
    setState(() {});
    await Future<void>.delayed(_refreshWarmup);
    if (!mounted) return;
    if (epoch != _loadEpoch) {
      // 预热期间代数被并发刷新（网络恢复触发的静默刷新等）抢占：本次
      // 手动刷新作废，收起均衡器退出。
      if (serial == _refreshSerial) _manualRefreshing = false;
      setState(() {});
      return;
    }
    // 横轨回到最左侧：页面用 railResetEpoch 做 ValueKey 重建横轨。
    _railResetEpoch++;
    onManualRefreshStart();
    final sidecarFuture = loadSidecar(epoch);
    final future = fetchData();
    final ownerToken = dataOwnerToken;
    _future = future;
    setState(() {});
    try {
      final data = await future;
      // 与 _silentRefresh 对齐：手动刷新拿到的新数据同样落地内存/磁盘缓存，
      // 否则刷新后离线重启会退回刷新前的旧缓存（旧版 _loadRanks 语义）。
      // 身份在刷新期间变了（切号）：这份数据属于上一个账号，不落地。
      if (mounted &&
          epoch == _loadEpoch &&
          dataOwnerToken == ownerToken &&
          hasContent(data)) {
        cachedData = data;
        unawaited(_persist(data));
        onDataArrived(data);
      }
    } catch (_) {}
    await _runSidecar(sidecarFuture);
    if (!mounted) return;
    // 同 _silentRefresh 的 finally：只让最后发起的那次收掉均衡器标记。
    if (serial == _refreshSerial) _manualRefreshing = false;
    setState(() {});
  }

  /// 就绪后补跑一次网络加载（如推荐页 auth 恢复完成时）；已有数据则忽略。
  @protected
  void loadIfNeverLoaded() {
    if (!mounted || _future != null) return;
    _startNetworkLoad(++_loadEpoch);
  }

  /// 在保持当前数据上屏的前提下补一次静默校验（不播均衡器、不动横轨）。
  ///
  /// 给「身份刚刚落定、但屏幕上那份数据本来就属于这个账号」的场景用：此时
  /// 不该整块重载（会白闪骨架），可冷启动期间发起的那次静默刷新因为
  /// [dataOwnerToken] 变化被丢弃了，需要补一次真正带新身份的校验。
  @protected
  Future<void> revalidateSilently() => _silentRefresh();

  /// 身份（账号）变更后的**同步**作废：自增代数、清在途标记、丢内存缓存、
  /// 横轨回最左、界面回骨架屏。
  ///
  /// 必须与随后的磁盘删除/重新装载拆开，且**先于任何 await 调用**：
  /// 换人时子类要先 `await cache.remove(...)` 删掉单槽缓存，这个 await 期间
  /// 上一身份的响应仍在路上——只要代数还没自增，它就能通过 `epoch == _loadEpoch`
  /// 的校验，把旧账号的数据写进内存缓存（setter 会按**写入时**的身份打标签，
  /// 于是旧数据被标成新账号的）并重新落盘，删除等于白做。
  ///
  /// 注意这里可能在 build 期间被调用（auth 的 notify 来自异步续体，正常不会，
  /// 但防御一次），所以 setState 前判 mounted。
  @protected
  void invalidateForIdentityChange() {
    _loadEpoch++;
    // 两个在途标记一起清：留着 [_silentRefreshing] 会让随后的装载里的静默
    // 刷新被重入闸挡掉（数据永远停在磁盘缓存上、不再校验）；留着
    // [_manualRefreshing] 会让切号后的第一次手动刷新被静默忽略。
    _silentRefreshing = false;
    _manualRefreshing = false;
    // 内存缓存属于上一个身份：子类 setter 按当前身份键控，写 null 即丢弃。
    cachedData = null;
    // 横轨换 Key 回最左：新账号的歌单/卡片不该沿用上一个账号的滚动位置。
    _railResetEpoch++;
    if (!mounted) return;
    setState(() {
      // 回骨架屏：旧数据一行都不许留在新账号的界面上。
      _future = null;
    });
  }

  /// 身份（账号）变更后的整块重载：作废在途响应、丢弃上一身份的数据，再从
  /// 磁盘缓存 / 网络重新装载。
  ///
  /// 与 [refresh] 的分工必须分清：
  /// - [refresh] 是用户手动刷新——旧数据留在屏幕上、播均衡器动画、横轨回最左；
  /// - 本方法服务于「换了个人用这台机器」，旧账号的每日推荐/推荐歌单继续挂在
  ///   屏幕上就是串号，所以**先清空再取**，宁可回骨架屏。
  ///
  /// 也不能用 [loadIfNeverLoaded] 代替：它只在「从没加载过」时生效，而切号时
  /// `_future` 早已有值（上一账号的数据），调用它等于什么都没做——这正是
  /// 「切号后首页不刷新」的成因。
  ///
  /// [skipDisk]：磁盘上那份缓存不可信（删除失败/刚被别的身份写过）时置 true，
  /// 直接走网络，绝不 adopt。共用单槽缓存的子类（如首页，见
  /// `CacheService.homeCacheKey`）必须在调用本方法**之前**先删掉那份缓存。
  @protected
  Future<void> reloadForIdentityChange({bool skipDisk = false}) async {
    // 幂等：调用方通常已经同步调过 [invalidateForIdentityChange]（先作废再删
    // 缓存），这里再调一次只是为了「单独调用本方法」的路径也安全。
    invalidateForIdentityChange();
    if (skipDisk) {
      if (!mounted) return;
      _startNetworkLoad(++_loadEpoch);
      return;
    }
    await _initFromDiskOrNetwork();
  }

  Future<void> _persist(T data) async {
    try {
      await cache.write(cacheKey, encodeCache(data));
    } catch (_) {
      // 缓存写入失败不影响已拿到的网络数据上屏。
    }
  }

  /// 附加数据异常只吞不抛：绝不影响主数据流程。
  Future<void> _runSidecar(Future<void>? sidecar) async {
    if (sidecar == null) return;
    try {
      await sidecar;
    } catch (_) {}
  }
}
