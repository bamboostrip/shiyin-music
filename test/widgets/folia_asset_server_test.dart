import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/widgets/folia_lyrics/folia_asset_server.dart';

/// TestWidgetsFlutterBinding 默认把所有 HttpClient 请求桩成 400；这里放行
/// 回环请求，验证真实的本地资源服务（不访问外网）。
// 默认 createHttpClient 即真实 HttpClient；空子类只用来替换全局桩。
class _RealHttpOverrides extends HttpOverrides {}

Future<void> _withRealHttp(Future<void> Function() body) {
  return HttpOverrides.runWithHttpOverrides(body, _RealHttpOverrides());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(int, String?, List<int>)> request(
    HttpClient client,
    Uri uri, {
    String method = 'GET',
  }) async {
    final req = await client.openUrl(method, uri);
    final res = await req.close();
    final bytes = await res.fold<List<int>>(
      <int>[],
      (all, chunk) => all..addAll(chunk),
    );
    return (res.statusCode, res.headers.contentType?.toString(), bytes);
  }

  test('嵌入资源：index.html / 入口 JS / 笔顺 JSON 均可通过回环 HTTP 取到且 MIME 正确', () async {
    await _withRealHttp(() async {
      final server = FoliaAssetServer();
      await server.start();
      addTearDown(server.close);
      final client = HttpClient();
      addTearDown(client.close);

      expect(server.isRunning, isTrue);
      expect(server.port, greaterThan(0));
      expect(server.baseUrl, 'http://127.0.0.1:${server.port}/');
      expect(server.entryUri.path, '/assets/folia_embed/index.html');

      final (htmlStatus, htmlType, htmlBytes) = await request(
        client,
        server.entryUri,
      );
      expect(htmlStatus, 200);
      expect(htmlType, startsWith('text/html'));
      final html = utf8.decode(htmlBytes);
      expect(html, isNot(contains('../assets/')));
      final scriptMatch = RegExp(r'src="(assets/[^"]+\.js)"').firstMatch(html);
      expect(scriptMatch, isNotNull, reason: '入口 HTML 应引用整理后的 assets/ 下 JS');

      // HTML 在 assets/folia_embed/index.html，相对 src 从该目录解析。
      final jsUri = '${server.baseUrl}assets/folia_embed/${scriptMatch!.group(1)!}';
      final (jsStatus, jsType, jsBytes) = await request(
        client,
        Uri.parse(jsUri),
      );
      expect(jsStatus, 200);
      expect(
        jsType,
        startsWith('text/javascript'),
        reason: 'ES module 要求严格 JS MIME',
      );
      expect(jsBytes.length, greaterThan(100000));

      final (strokesStatus, strokesType, strokesBytes) = await request(
        client,
        Uri.parse('${server.baseUrl}assets/folia_embed/nebbia-strokes.json'),
      );
      expect(strokesStatus, 200);
      expect(strokesType, startsWith('application/json'));
      expect(strokesBytes.length, greaterThan(1000000));

      // HEAD 只返回元信息，不写正文。
      final (headStatus, _, headBytes) = await request(
        client,
        server.entryUri,
        method: 'HEAD',
      );
      expect(headStatus, 200);
      expect(headBytes, isEmpty);
    });
  });

  test('嵌入资源：前缀白名单外、目录穿越、未知文件均拒绝，非 GET/HEAD 为 405', () async {
    await _withRealHttp(() async {
      final server = FoliaAssetServer();
      await server.start();
      addTearDown(server.close);
      final client = HttpClient();
      addTearDown(client.close);

      final (notFoundStatus, _, _) = await request(
        client,
        Uri.parse('${server.baseUrl}assets/folia_embed/missing.js'),
      );
      expect(notFoundStatus, 404);

      final (outsideStatus, _, _) = await request(
        client,
        Uri.parse('${server.baseUrl}pubspec.yaml'),
      );
      expect(outsideStatus, 404);

      final (traversalStatus, _, _) = await request(
        client,
        Uri.parse(
          '${server.baseUrl}assets/folia_embed/%2e%2e/%2e%2e/pubspec.yaml',
        ),
      );
      expect(traversalStatus, anyOf(400, 404));

      final (postStatus, _, _) = await request(
        client,
        server.entryUri,
        method: 'POST',
      );
      expect(postStatus, 405);
    });
  });

  test('静态资源 MIME 映射', () {
    expect(foliaAssetContentTypeForTest('a.html'), 'text/html; charset=utf-8');
    expect(
      foliaAssetContentTypeForTest('a.js'),
      'text/javascript; charset=utf-8',
    );
    expect(foliaAssetContentTypeForTest('a.css'), 'text/css; charset=utf-8');
    expect(
      foliaAssetContentTypeForTest('a.json'),
      'application/json; charset=utf-8',
    );
    expect(foliaAssetContentTypeForTest('a.png'), 'image/png');
    expect(foliaAssetContentTypeForTest('a.woff2'), 'font/woff2');
    expect(foliaAssetContentTypeForTest('a.fpx'), 'application/octet-stream');
    expect(foliaAssetContentTypeForTest('noext'), 'application/octet-stream');
  });
}
