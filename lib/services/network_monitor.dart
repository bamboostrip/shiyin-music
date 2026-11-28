import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../config/app_config.dart';

/// 网络状态监听。
///
/// 车机会在 WiFi / 蜂窝数据 / 离线之间频繁切换，App 此前对切换完全无感知：
/// 断网瞬间的请求直接失败，恢复后也不会自动重试。这里统一监听网络变化，
/// 在"从无网恢复到有网"时通过 [onConnectivityRestored] 通知上层恢复播放。
class NetworkMonitor {
  NetworkMonitor._();

  static final NetworkMonitor instance = NetworkMonitor._();

  final Connectivity _connectivity = Connectivity();
  StreamSubscription<List<ConnectivityResult>>? _sub;

  /// 网络从不可用恢复到可用时触发（车机切网 / 重新连接）。
  final _restored = StreamController<void>.broadcast();
  Stream<void> get onConnectivityRestored => _restored.stream;

  bool _hasNetwork = false;
  bool get hasNetwork => _hasNetwork;

  /// 最近一次系统上报的连接类型（connectivity_plus 原值）。
  /// 用于区分 WiFi/有线与按流量计费的蜂窝网络，驱动预缓存等
  /// 后台下载门控。默认为空（未知），未知时按“非蜂窝”放行，
  /// 避免单测/桌面无 NetworkManager 环境误杀后台任务。
  List<ConnectivityResult> _results = const [];
  List<ConnectivityResult> get results => List.unmodifiable(_results);

  /// 是否为按流量计费的蜂窝网络。
  ///
  /// 判定：包含 mobile 且不包含 wifi/ethernet。
  /// 多传输并存（如 wifi+vpn）按 WiFi 对待；未知/空按非蜂窝处理。
  ///
  /// 未知按放行是安全的：唯一消费者是后台音频缓存门控，而预缓存
  /// 要求播放 ≥15s 才会触发，远晚于 start() 的一次 checkConnectivity
  /// （毫秒级）；真正查不到的桌面无 NM 环境本就没有蜂窝。
  bool get isCellular {
    if (_results.isEmpty) return false;
    if (_results.contains(ConnectivityResult.wifi) ||
        _results.contains(ConnectivityResult.ethernet)) {
      return false;
    }
    return _results.contains(ConnectivityResult.mobile);
  }

  /// 是否为 WiFi/有线等非计费网络。
  bool get isUnmetered =>
      _results.contains(ConnectivityResult.wifi) ||
      _results.contains(ConnectivityResult.ethernet);

  /// 是否已订阅系统网络变化。
  bool get isListening => _sub != null;

  Future<void> start() async {
    // 先同步占住订阅位再 await checkConnectivity：否则并发 start() 都能
    // 通过 null 检查，产生双重订阅（_sub 只留最后一条，前一条泄漏且
    // _onChanged 每事件被调多次）。
    if (_sub != null) return;
    _sub = _connectivity.onConnectivityChanged.listen(
      _onChanged,
      // 个别 Linux 桌面/极简环境没有 NetworkManager，connectivity_plus
      // 的事件流会持续报错（Unhandled Exception）。这里吞掉错误保持降级：
      // 仅损失断网恢复自动重播事件，不影响其余功能。
      onError: (Object error) {
        debugPrint('NetworkMonitor: 连接状态流错误（已降级忽略）: $error');
      },
    );
    try {
      final results = await _connectivity.checkConnectivity();
      _results = results;
      _hasNetwork = results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      _results = const [];
      _hasNetwork = false;
    }
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
  }

  void _onChanged(List<ConnectivityResult> results) {
    _results = results;
    final hasNetwork = results.any((r) => r != ConnectivityResult.none);
    final wasOffline = !_hasNetwork;
    _hasNetwork = hasNetwork;
    if (hasNetwork && wasOffline && !_restored.isClosed) {
      _restored.add(null);
    }
  }

  /// 探测目标：酷狗官网（与 Rust 侧 `DEFAULT_GATEWAY` 同域）。
  ///
  /// 为什么不用 connectivity 事件补充、而必须真发一次轻请求：车机进隧道时
  /// 蜂窝/热点链路往往并未断开——modem 仍附着、手机仍连着热点，系统上报
  /// 一直是 mobile/wifi，[_onChanged] 里的「断→通」跃迁根本不会发生。于是
  /// 「播放因中断流落错误态」与「出隧道后网络已好」两个事实之间没有任何
  /// 事件可依赖，只能主动问一句「外面通不通」。
  static final Uri _probeTarget = Uri.parse('https://www.kugou.com/');

  /// 主动探测外网可达性：不依赖 connectivity 事件（隧道里链路常仍报有网）。
  ///
  /// 返回 false 表示探测失败/超时，调用方按「仍不可达」处理（下个周期再探）。
  ///
  /// 实现要点：
  /// - 每次新建 [HttpClient] 并在请求后 `force` 关闭：探测是低频旁路，
  ///   连接池复用收益为零，而残留的 keep-alive 连接会在隧道里变成半开
  ///   死连接，下一个周期复用它只会白等一个 timeout；
  /// - `connectionTimeout` 与整体 [timeout] 都设：前者管 TCP 建连，后者兜
  ///   TLS 握手/对端不回包这类「连上了但没响应」的形态；
  /// - 带酷狗 UA：探测走的是同一张 CDN/网关，裸 dart UA 可能被边缘节点
  ///   直接 403/断链，那会被误判成「外网不可达」；
  /// - 拿到任意完整 HTTP 响应（状态码 >= 200，含 4xx/5xx）即视为可达：
  ///   它们同样证明完成了一次完整的外网往返。真正的连通性由随后的播放
  ///   请求裁决，探测只负责回答「值不值得试一次」。
  ///
  /// 异常一律吞掉返回 false：调用方是定时器回调，抛出去就成了未捕获异步
  /// 异常（[SocketException]/[TimeoutException]/[HttpException]/证书失败）。
  Future<bool> probeInternet({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    // web 不是本 App 的目标平台（工程本身依赖 dart:io），这里只做防御：
    // 浏览器里没有 dart:io 的 HttpClient，直接按可达处理让调用方继续走
    // 正常播放路径，而不是被探测结果卡死。
    if (kIsWeb) return true;
    final override = probeOverride;
    if (override != null) {
      // 注入实现同样不得把异常漏给定时器回调（测试就靠这一条锁定契约）。
      try {
        return await override(timeout);
      } catch (error) {
        debugPrint('[时音][net] 探测注入实现抛错，按不可达处理: $error');
        return false;
      }
    }
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..userAgent = AppConfig.kugouUserAgent;
    try {
      final request = await client.headUrl(_probeTarget).timeout(timeout);
      final response = await request.close().timeout(timeout);
      // 只做 HEAD、不读 body：连接马上被 finally 里的 close 掐掉。
      return response.statusCode >= 200;
    } catch (_) {
      // 静默：隧道里每 5s 就会探一次，逐次打日志会把 adb logcat 刷满，
      // 而恢复成功那一刻调用方会自己记一条「续播」日志，足够定位。
      return false;
    } finally {
      // 必须 force：非 force 关闭会等未完成的请求自然结束，隧道里那就是
      // 等到下一次网络恢复才返回——定时器越积越多。
      client.close(force: true);
    }
  }

  /// 测试注入：非空时 [probeInternet] 直接返回其结果，不发真实请求。
  ///
  /// 单测跑在无外网/受限环境里，真实 HEAD 只会换来不确定的 false；而
  /// watchdog 的「探测成功→断点续播」分支必须被确定性地驱动。
  @visibleForTesting
  Future<bool> Function(Duration timeout)? probeOverride;

  /// 仅供测试：模拟"网络从断开恢复到可用"事件，驱动 UI 层的自动刷新。
  @visibleForTesting
  void debugSimulateRestored() {
    if (!_restored.isClosed) _restored.add(null);
  }

  /// 仅供测试：直接注入连接类型，驱动预缓存等流量门控单测。
  @visibleForTesting
  void debugSetResults(List<ConnectivityResult> results) {
    _results = List.unmodifiable(results);
    _hasNetwork = results.any((r) => r != ConnectivityResult.none);
  }

  void dispose() {
    _restored.close();
  }
}
