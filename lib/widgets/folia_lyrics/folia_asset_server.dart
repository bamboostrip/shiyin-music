import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 给嵌入的 Folia 页面起一个只监听回环地址的静态资源服务。
///
/// 为什么不用 `loadFlutterAsset`：Android WebView 的 `loadFlutterAsset` 走
/// `file:///android_asset/...`，Chromium 会把 `file://` 页面当作不透明源，
/// 默认拦截 ES module、动态 `import()` 与 `fetch`；上游 visualizer 按模式
/// 懒加载分包，还依赖运行时取 `nebbia-strokes.json`，因此改为标准 HTTP 源。
/// 只服务 `assets/folia_embed/` 下的只读资源，不访问外网、不暴露目录。
class FoliaAssetServer {
  static const String assetPrefix = 'assets/folia_embed/';

  HttpServer? _server;

  bool get isRunning => _server != null;

  int get port => _server?.port ?? 0;

  String get baseUrl => 'http://127.0.0.1:$port/';

  /// 入口页完整 URL。
  Uri get entryUri => Uri.parse('$baseUrl${assetPrefix}index.html');

  Future<void> start() async {
    if (_server != null) return;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(_handleRequest);
  }

  Future<void> close() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      String path;
      try {
        path = Uri.decodeComponent(request.uri.path);
      } catch (_) {
        response.statusCode = HttpStatus.badRequest;
        await response.close();
        return;
      }
      // request.uri.path 已归一化 `.`/`..`，这里再做一次前缀白名单。
      if (!path.startsWith('/$assetPrefix') ||
          path.contains('..') ||
          path.contains('\\')) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final key = path.substring(1);
      final ByteData data;
      try {
        data = await rootBundle.load(key);
      } catch (_) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      response.statusCode = HttpStatus.ok;
      response.headers.set(HttpHeaders.contentTypeHeader, _contentType(key));
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      response.headers.set('X-Content-Type-Options', 'nosniff');
      response.contentLength = bytes.length;
      if (request.method != 'HEAD') {
        response.add(bytes);
      }
      await response.close();
    } catch (_) {
      // 客户端提前断开（切页面/销毁 WebView）时 close 可能抛错，静默收尾。
      try {
        await response.close();
      } catch (_) {}
    }
  }
}

String _contentType(String key) {
  final dot = key.lastIndexOf('.');
  final ext = dot < 0 ? '' : key.substring(dot + 1).toLowerCase();
  return switch (ext) {
    'html' || 'htm' => 'text/html; charset=utf-8',
    'js' || 'mjs' => 'text/javascript; charset=utf-8',
    'css' => 'text/css; charset=utf-8',
    'json' => 'application/json; charset=utf-8',
    'txt' => 'text/plain; charset=utf-8',
    'svg' => 'image/svg+xml',
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'webp' => 'image/webp',
    'gif' => 'image/gif',
    'woff2' => 'font/woff2',
    'woff' => 'font/woff',
    'ttf' => 'font/ttf',
    'otf' => 'font/otf',
    'fpx' => 'application/octet-stream',
    _ => 'application/octet-stream',
  };
}

/// 脱离 WebView 单测用的启动助手（不参与生产逻辑）。
@visibleForTesting
String foliaAssetContentTypeForTest(String key) => _contentType(key);
