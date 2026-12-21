import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'folia_asset_server.dart';
import 'folia_stage_bridge.dart';

/// 开源 Folia 歌词引擎的 Flutter 宿主。
///
/// 真正画歌词的是打进 `assets/folia_embed/` 的上游 visualizer 运行时
/// （React + Canvas / Pixi / Three.js / WebGL）；本组件只做四件事：
/// - 起一个只监听 127.0.0.1 的只读资源服务，让 WebView 以标准 HTTP 源加载
///   嵌入页（ES module / 动态分包 / fetch 才能正常工作）；
/// - 把结构化输入（样式、歌词、主题、译文开关）整包推送过去；
/// - 以「锚点 + 漂移校正」同步播放进度，暂停/不可见/切后台时停表；
/// - 接收渲染器回传的点击歌词行 seek 请求。
///
/// 测试环境没有原生 WebView 插件时 [isSupported] 为 false，适配层会改用
/// 纯 Flutter 的兜底绘制，不在测试里触发平台通道。
class FoliaWebLyricsView extends StatefulWidget {
  const FoliaWebLyricsView({
    super.key,
    required this.document,
    required this.currentPosition,
    required this.isPlaying,
    required this.isPageVisible,
    required this.onSeek,
    this.onReady,
    this.backgroundColor = const Color(0xFF07070D),
  });

  /// 嵌入页资源键（与 pubspec `assets/` 声明一致）。
  static const String entryAsset = 'assets/folia_embed/index.html';

  final FoliaStageDocument document;
  final Duration currentPosition;
  final bool isPlaying;
  final bool isPageVisible;
  final ValueChanged<Duration> onSeek;
  final VoidCallback? onReady;

  /// 舞台加载中/加载失败时的底色：由调用方传当前曲目主题的底色，
  /// 让 WebView 方块与外面的页面底色一致，不出现一块纯黑补丁。
  final Color backgroundColor;

  /// 当前宿主是否注册了 WebView 平台实现（真实 Android 上由插件注册器在
  /// `main` 前完成）。UI 测试与桌面单测里为 false，适配层会显示明确的
  /// 占位提示，而不是偷偷回退到旧原生 Folia。
  static bool get isSupported => WebViewPlatform.instance != null;

  @override
  State<FoliaWebLyricsView> createState() => _FoliaWebLyricsViewState();
}

class _FoliaWebLyricsViewState extends State<FoliaWebLyricsView>
    with WidgetsBindingObserver {
  final FoliaStageBridge _bridge = FoliaStageBridge();
  FoliaAssetServer? _server;
  WebViewController? _controller;
  bool _ready = false;
  bool _failed = false;
  bool _starting = false;
  bool _tickerEnabled = true;
  bool _lifecycleActive = true;
  bool _disposed = false;

  bool get _shouldPlay =>
      widget.isPlaying &&
      widget.isPageVisible &&
      _tickerEnabled &&
      _lifecycleActive;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _lifecycleActive =
        lifecycle == null ||
        (lifecycle != AppLifecycleState.paused &&
            lifecycle != AppLifecycleState.hidden &&
            lifecycle != AppLifecycleState.detached);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_start());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled != _tickerEnabled) {
      _tickerEnabled = enabled;
      _syncClock();
    }
  }

  @override
  void didUpdateWidget(covariant FoliaWebLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active =
        state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden &&
        state != AppLifecycleState.detached;
    if (active == _lifecycleActive) return;
    _lifecycleActive = active;
    _syncClock();
  }

  Future<void> _start() async {
    if (_starting) return;
    _starting = true;
    FoliaAssetServer? server;
    try {
      server = FoliaAssetServer();
      await server.start();
      if (_disposed) {
        await server.close();
        return;
      }
      final controller = WebViewController();
      controller
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(widget.backgroundColor)
        ..addJavaScriptChannel(
          'FoliaBridge',
          onMessageReceived: _onHostMessage,
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (_) {
              // 页面加载完成后，JS 侧 bootstrap 会发 ready；若 ready 早于
              // 本回调到达也无妨，这里再同步一次是幂等的。
              if (_ready) _sync();
            },
            onWebResourceError: (error) {
              // 只有主文档加载失败才进入错误页；某个样式分包/图片缺失交给
              // JS 运行时自行降级，不遮住整个舞台。
              if (error.isForMainFrame == true) {
                _markFailed();
              }
            },
          ),
        );
      _server = server;
      if (mounted && !_disposed) {
        setState(() {
          _controller = controller;
          _failed = false;
        });
      }
      await controller.loadRequest(server.entryUri);
    } catch (error) {
      // 已交给本 State 的 server 由 dispose 统一关闭；未接管的就地回收。
      debugPrint('[FoliaWeb] start failed: $error');
      if (!identical(_server, server)) {
        await server?.close();
      }
      _markFailed();
    } finally {
      _starting = false;
    }
  }

  Future<void> _loadEntry(WebViewController controller) async {
    final server = _server;
    if (server == null) return;
    try {
      await controller.loadRequest(server.entryUri);
    } catch (error) {
      debugPrint('[FoliaWeb] load failed: $error');
      if (controller == _controller) _markFailed();
    }
  }

  void _markFailed() {
    if (!mounted || _disposed) return;
    setState(() => _failed = true);
  }

  void _retry() {
    final controller = _controller;
    final server = _server;
    _bridge.reset();
    if (controller == null || server == null || !server.isRunning) {
      _server = null;
      _controller = null;
      if (server != null) unawaited(server.close());
      setState(() {
        _failed = false;
        _ready = false;
      });
      unawaited(_start());
      return;
    }
    setState(() {
      _failed = false;
      _ready = false;
    });
    unawaited(_loadEntry(controller));
  }

  void _onHostMessage(JavaScriptMessage message) {
    if (_disposed) return;
    final raw = message.message;
    Map<dynamic, dynamic>? decoded;
    try {
      final parsed = jsonDecode(raw);
      if (parsed is Map) decoded = parsed;
    } catch (_) {
      decoded = null;
    }
    if (decoded != null && decoded['type'] == 'ready') {
      _bridge.reset();
      if (mounted) {
        setState(() {
          _ready = true;
          _failed = false;
        });
      }
      widget.onReady?.call();
      _sync();
      return;
    }
    final seek = decodeFoliaSeekMessage(raw);
    if (seek != null) {
      widget.onSeek(seek);
    }
  }

  void _sync() {
    if (!_ready || _controller == null || _disposed) return;
    final now = DateTime.now();
    final documentScript = _bridge.documentScript(
      widget.document,
      position: widget.currentPosition,
      playing: _shouldPlay,
      now: now,
    );
    if (documentScript != null) {
      unawaited(_runScript(documentScript));
      return;
    }
    final clockScript = _bridge.clockScript(
      position: widget.currentPosition,
      playing: _shouldPlay,
      now: now,
    );
    if (clockScript != null) {
      unawaited(_runScript(clockScript));
    }
  }

  void _syncClock() {
    if (!_ready || _controller == null || _disposed) return;
    final script = _bridge.clockScript(
      position: widget.currentPosition,
      playing: _shouldPlay,
      now: DateTime.now(),
    );
    if (script != null) unawaited(_runScript(script));
  }

  Future<void> _runScript(String script) async {
    final controller = _controller;
    if (controller == null || _disposed || !_ready) return;
    try {
      await controller.runJavaScript(script);
    } catch (_) {
      // 页面正在销毁/重载时忽略写入失败；下一次 ready 会整包重发。
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    final server = _server;
    _server = null;
    if (server != null) unawaited(server.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) {
      return ColoredBox(
        color: widget.backgroundColor,
        child: _failed ? _FoliaWebError(onRetry: _retry) : const SizedBox.expand(),
      );
    }
    return ColoredBox(
      color: widget.backgroundColor,
      child: Stack(
        fit: StackFit.expand,
        children: [
          WebViewWidget(
            key: const ValueKey('folia_webview'),
            controller: controller,
          ),
          if (!_ready && !_failed)
            const Center(
              child: SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: Colors.white70,
                ),
              ),
            ),
          if (_failed) _FoliaWebError(onRetry: _retry),
        ],
      ),
    );
  }
}

class _FoliaWebError extends StatelessWidget {
  const _FoliaWebError({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF07070D),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, color: Colors.white54, size: 32),
            const SizedBox(height: 10),
            const Text(
              'Folia 歌词引擎加载失败',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            TextButton(
              onPressed: onRetry,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}
