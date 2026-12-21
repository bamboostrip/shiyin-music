// 回环音频代理服务器生命周期回归：
//
// 旧实现把 HttpServer 直接放进 MusicAudioHandler 字段，`_ensureProxy` 只要
// `_proxy != null` 就复用；监听 socket 被系统/异常关闭后没有任何路径清空或
// 重建，后续所有 load 都会连死端口，直到重启 App。AudioProxyServer 把绑定、
// 监听流结束通知、失败探测与关闭集中管理，单测不创建 MusicAudioHandler。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';

Future<void> _noContent(HttpRequest request) async {
  request.response.statusCode = HttpStatus.noContent;
  await request.response.close();
}

Future<int> _getStatus(int port, String path) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    final response = await request.close();
    await response.drain<void>();
    return response.statusCode;
  } finally {
    client.close(force: true);
  }
}

void main() {
  test('ensureStarted 绑定回环端口，并发调用共享同一个 server', () async {
    final proxy = AudioProxyServer();
    addTearDown(proxy.close);

    final servers = await Future.wait([
      proxy.ensureStarted(_noContent),
      proxy.ensureStarted(_noContent),
      proxy.ensureStarted(_noContent),
    ]);

    expect(proxy.isRunning, isTrue);
    expect(proxy.port, isNotNull);
    expect(servers[0].port, servers[1].port);
    expect(servers[0].port, servers[2].port);
    expect(await _getStatus(proxy.port!, '/play/1.mp3'), HttpStatus.noContent);
  });

  test('invalidateIfUnreachable 对存活代理返回 false 且不作废', () async {
    final proxy = AudioProxyServer();
    addTearDown(proxy.close);
    final first = await proxy.ensureStarted(_noContent);

    expect(await proxy.invalidateIfUnreachable(), isFalse);
    expect(proxy.isRunning, isTrue);
    expect(proxy.port, first.port);
  });

  test('监听 socket 被外部关闭后能判死并在下次 ensureStarted 重绑', () async {
    final proxy = AudioProxyServer();
    addTearDown(proxy.close);
    final first = await proxy.ensureStarted(_noContent);
    final firstPort = first.port;

    // 模拟系统/异常把监听 socket 关掉，但调用方手里仍拿着“代理已启动”的旧状态。
    await first.close(force: true);
    // 给 listen 流的 onDone 一次派发机会（若它先清空了字段，下面返回 true；
    // 若尚未派发，则探测连接失败把它作废，两条路径都必须收敛到可重绑）。
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(await proxy.invalidateIfUnreachable(), isTrue);
    final second = await proxy.ensureStarted(_noContent);
    expect(second.port, greaterThan(0));
    expect(proxy.isRunning, isTrue);
    expect(proxy.port, second.port);
    expect(await _getStatus(proxy.port!, '/play/2.mp3'), HttpStatus.noContent);
    expect(firstPort, greaterThan(0));
  });

  test('close 后可以重新 ensureStarted', () async {
    final proxy = AudioProxyServer();
    addTearDown(proxy.close);
    await proxy.ensureStarted(_noContent);
    expect(proxy.isRunning, isTrue);

    await proxy.close();
    expect(proxy.isRunning, isFalse);
    expect(proxy.port, isNull);

    await proxy.ensureStarted(_noContent);
    expect(proxy.isRunning, isTrue);
    expect(await _getStatus(proxy.port!, '/play/3.mp3'), HttpStatus.noContent);
  });
}
