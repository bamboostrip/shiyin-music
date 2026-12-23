// 下载/播放缓存内容校验（上游 2fed4b66 + d5834488 的校验部分）：
// - HTTP 200 的 HTML/JSON 错误页按 content-type 与内容两个维度都要拒绝；
// - 不支持/超短的“音频”不落盘、不留 .part/.etag/成品；
// - 正常 mp3/flac 仍成功，用户下载的扩展名纠正照常工作；
// - 播放缓存与用户下载共用 _executeTask，校验同样覆盖。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/audio_file_format.dart';
import 'package:shiyin_music/services/download_service.dart';

/// 本地 HTTP 桩：每个用例自定义响应。
class _StubServer {
  _StubServer(this.respond);

  final Future<void> Function(HttpRequest req) respond;
  HttpServer? _server;

  Future<String> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((req) async {
      try {
        await respond(req);
      } catch (_) {
        try {
          await req.response.close();
        } catch (_) {}
      }
    });
    return 'http://127.0.0.1:${server.port}/song';
  }

  Future<void> stop() async {
    await _server?.close(force: true);
  }
}

/// 播放缓存目录可注入的 DownloadService（单测不走 path_provider）。
class _TestDownloadService extends DownloadService {
  _TestDownloadService(this.cacheDir);

  final Directory cacheDir;

  @override
  Future<Directory> playCacheDir() async => cacheDir;
}

/// 合法最小 MP3：MPEG1 Layer III 帧同步 + 数据（> 24 字节下限）。
Uint8List buildMp3({int audioLength = 512}) {
  final builder = BytesBuilder();
  builder.add([0xff, 0xfb, 0x90, 0x00]);
  builder.add(List<int>.generate(audioLength, (i) => 0x80 + (i % 0x40)));
  return builder.takeBytes();
}

/// 合法最小 FLAC：`fLaC` + STREAMINFO(34) + 数据（> 42 字节下限）。
Uint8List buildFlac({int audioLength = 512}) {
  final builder = BytesBuilder();
  builder.add([0x66, 0x4c, 0x61, 0x43]); // 'fLaC'
  const length = 34;
  builder.add([
    0x80,
    (length >> 16) & 0xff,
    (length >> 8) & 0xff,
    length & 0xff,
  ]);
  builder.add(List<int>.filled(length, 0x11));
  builder.add(List<int>.generate(audioLength, (i) => 0x20 + (i % 0x40)));
  return builder.takeBytes();
}

const Song _song = Song(
  id: 'song_content_check',
  title: '晴天',
  artist: '周杰伦',
  hash: 'hash_content_check',
);

void main() {
  // 纯 IO 测试（本地 HttpServer + 真实 dio）：不能初始化
  // TestWidgetsFlutterBinding——它会劫持 HttpClient 全部返回 400。
  late Directory tempDir;
  late Directory downloadDir;
  late DownloadService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('shiyin_dl_content_');
    downloadDir = Directory(
      '${tempDir.path}${Platform.pathSeparator}downloads',
    );
    await DownloadService.setCustomDownloadDir(downloadDir.path);
    service = DownloadService();
  });

  tearDown(() async {
    service.dispose();
    await DownloadService.setCustomDownloadDir(null);
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  Future<DownloadService> newServiceForPlayCache(Directory cacheDir) async {
    return _TestDownloadService(cacheDir);
  }

  group('audioExtension 落盘前校验', () {
    test('合法 mp3/flac 识别为对应扩展名', () async {
      final mp3 = File('${tempDir.path}/ok.mp3')
        ..writeAsBytesSync(buildMp3());
      final flac = File('${tempDir.path}/ok.flac')
        ..writeAsBytesSync(buildFlac());
      expect(await audioExtension(mp3), 'mp3');
      expect(await audioExtension(flac), 'flac');
    });

    test('低于最小长度：mp3 < 24 字节、flac <= 42 字节 → null', () async {
      final shortMp3 = File('${tempDir.path}/short.mp3')
        ..writeAsBytesSync([0xff, 0xfb, 0x90, 0x00, ...List.filled(19, 0)]);
      expect(shortMp3.lengthSync(), 23);
      expect(await audioExtension(shortMp3), isNull);

      // 正好 24 字节通过下限。
      final okMp3 = File('${tempDir.path}/ok24.mp3')
        ..writeAsBytesSync([0xff, 0xfb, 0x90, 0x00, ...List.filled(20, 0)]);
      expect(okMp3.lengthSync(), 24);
      expect(await audioExtension(okMp3), 'mp3');

      final shortFlac = File('${tempDir.path}/short.flac')
        ..writeAsBytesSync([0x66, 0x4c, 0x61, 0x43, ...List.filled(38, 0)]);
      expect(shortFlac.lengthSync(), 42);
      expect(await audioExtension(shortFlac), isNull);
    });

    test('HTML/JSON 错误页、空文件、无法识别内容 → null', () async {
      final html = File('${tempDir.path}/err.html')
        ..writeAsStringSync('<html><body>expired</body></html>');
      final json = File('${tempDir.path}/err.json')
        ..writeAsStringSync('{"error":"expired"}');
      final empty = File('${tempDir.path}/empty')..writeAsBytesSync([]);
      final garbage = File('${tempDir.path}/garbage')
        ..writeAsBytesSync(List<int>.filled(512, 0x41));
      expect(await audioExtension(html), isNull);
      expect(await audioExtension(json), isNull);
      expect(await audioExtension(empty), isNull);
      expect(await audioExtension(garbage), isNull);
    });
  });

  group('用户下载：错误页/非法内容拒绝且不留垃圾', () {
    Future<void> expectRejected({
      required Future<void> Function(HttpRequest req) respond,
      required String reason,
    }) async {
      final server = _StubServer(respond);
      final url = await server.start();
      addTearDown(server.stop);
      await expectLater(
        service.download(
          song: _song,
          quality: AudioQuality.standard,
          url: url,
          onProgress: (_, _) {},
        ),
        throwsA(isA<FormatException>()),
        reason: reason,
      );
      // 不留 .part / .etag / 成品 / .lrc 孤儿。
      expect(
        downloadDir.existsSync() ? downloadDir.listSync() : const [],
        isEmpty,
        reason: '$reason：下载目录不应残留任何文件',
      );
    }

    test('content-type 维度：text/html（大写 + 参数）HTTP 200 拒绝', () async {
      await expectRejected(
        reason: 'HTML 错误页',
        respond: (req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(
            HttpHeaders.contentTypeHeader,
            'Text/HTML; charset=UTF-8',
          );
          req.response.write('<html><body>rate limited</body></html>');
          await req.response.close();
        },
      );
    });

    test('content-type 维度：application/json（带参数）拒绝', () async {
      await expectRejected(
        reason: 'JSON 错误页',
        respond: (req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(
            HttpHeaders.contentTypeHeader,
            'application/json; charset=utf-8',
          );
          req.response.write('{"error":"token expired"}');
          await req.response.close();
        },
      );
    });

    test('content-type 拒绝同时清理既有 .part/.etag 断点，不留过期续传', () async {
      final server = _StubServer((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(
          HttpHeaders.contentTypeHeader,
          'text/html; charset=utf-8',
        );
        req.response.write('<html><body>error</body></html>');
        await req.response.close();
      });
      final url = await server.start();
      addTearDown(server.stop);

      final target = '${downloadDir.path}/${service.fileNameFor(_song, AudioQuality.standard)}';
      final partPath =
          '$target.${service.cacheKeyFor(_song, AudioQuality.standard)}.part';
      final fingerprint = DownloadService.resumeResourceFingerprint(
        source: _song.source.name,
        hash: _song.hash,
        quality: AudioQuality.standard.apiValue,
        url: url,
      );
      await downloadDir.create(recursive: true);
      File(partPath).writeAsBytesSync(buildMp3(audioLength: 64));
      File('$partPath.etag').writeAsStringSync('$fingerprint\n"v1"');

      await expectLater(
        service.download(
          song: _song,
          quality: AudioQuality.standard,
          url: url,
          onProgress: (_, _) {},
        ),
        throwsA(isA<FormatException>()),
      );
      expect(downloadDir.existsSync() ? downloadDir.listSync() : const [], isEmpty);
    });

    test('内容维度：伪称 audio/mpeg 但正文是 HTML → 拒绝', () async {
      await expectRejected(
        reason: '伪装音频类型的 HTML',
        respond: (req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mpeg');
          req.response.write('<html><body>not audio</body></html>');
          await req.response.close();
        },
      );
    });

    test('内容维度：超短 mp3（< 24 字节）与不支持内容 → 拒绝', () async {
      await expectRejected(
        reason: '超短 mp3',
        respond: (req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mpeg');
          req.response.add([0xff, 0xfb, 0x90, 0x00, ...List.filled(8, 0)]);
          await req.response.close();
        },
      );
      await expectRejected(
        reason: '无法识别的二进制',
        respond: (req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mpeg');
          req.response.add(List<int>.filled(1024, 0x41));
          await req.response.close();
        },
      );
    });

    test('正常 mp3 成功，扩展名按真实编码纠正（无损请求降级 mp3）', () async {
      final audio = buildMp3();
      final server = _StubServer((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mpeg');
        req.response.headers.set(HttpHeaders.etagHeader, '"v1"');
        req.response.add(audio);
        await req.response.close();
      });
      final url = await server.start();
      addTearDown(server.stop);

      final path = await service.download(
        song: _song,
        quality: AudioQuality.lossless,
        url: url,
        onProgress: (_, _) {},
      );

      expect(path.toLowerCase().endsWith('.mp3'), isTrue);
      expect(File(path).readAsBytesSync(), audio);
      final names = downloadDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toList();
      expect(names, ['周杰伦-晴天.mp3']);
    });

    test('正常 flac 成功，扩展名按真实编码纠正（标准请求实为 flac）', () async {
      final audio = buildFlac();
      final server = _StubServer((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/flac');
        req.response.add(audio);
        await req.response.close();
      });
      final url = await server.start();
      addTearDown(server.stop);

      final path = await service.download(
        song: _song,
        quality: AudioQuality.standard,
        url: url,
        onProgress: (_, _) {},
      );

      expect(path.toLowerCase().endsWith('.flac'), isTrue);
      expect(File(path).readAsBytesSync(), audio);
      final names = downloadDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toList();
      expect(names, ['周杰伦-晴天.flac']);
    });

    test('无损请求返回合法 flac：原扩展名保持，不产生垃圾文件', () async {
      final audio = buildFlac();
      final server = _StubServer((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/flac');
        req.response.add(audio);
        await req.response.close();
      });
      final url = await server.start();
      addTearDown(server.stop);

      final path = await service.download(
        song: _song,
        quality: AudioQuality.lossless,
        url: url,
        onProgress: (_, _) {},
      );

      expect(path.toLowerCase().endsWith('.flac'), isTrue);
      expect(File(path).readAsBytesSync(), audio);
      final names = downloadDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toList();
      expect(names, ['周杰伦-晴天.flac']);
    });
  });

  group('播放缓存：共用 _executeTask 同样校验', () {
    test('HTML 错误页不写入缓存索引候选文件，也不留 .part/.etag', () async {
      final cacheDir = Directory('${tempDir.path}/play_cache');
      await cacheDir.create(recursive: true);
      final cacheService = await newServiceForPlayCache(cacheDir);
      addTearDown(cacheService.dispose);
      final server = _StubServer((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(
          HttpHeaders.contentTypeHeader,
          'text/html; charset=utf-8',
        );
        req.response.write('<html><body>error</body></html>');
        await req.response.close();
      });
      final url = await server.start();
      addTearDown(server.stop);

      await expectLater(
        cacheService.cacheForPlayback(
          song: _song,
          quality: AudioQuality.standard,
          url: url,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(cacheDir.listSync(), isEmpty);
    });

    test('内容维度非法（伪装 audio/mpeg 的垃圾）同样拒绝', () async {
      final cacheDir = Directory('${tempDir.path}/play_cache_bad');
      await cacheDir.create(recursive: true);
      final cacheService = await newServiceForPlayCache(cacheDir);
      addTearDown(cacheService.dispose);
      final server = _StubServer((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mpeg');
        req.response.add(List<int>.filled(256, 0x41));
        await req.response.close();
      });
      final url = await server.start();
      addTearDown(server.stop);

      await expectLater(
        cacheService.cacheForPlayback(
          song: _song,
          quality: AudioQuality.standard,
          url: url,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(cacheDir.listSync(), isEmpty);
    });

    test('合法 mp3 播放缓存正常落盘', () async {
      final cacheDir = Directory('${tempDir.path}/play_cache_ok');
      await cacheDir.create(recursive: true);
      final cacheService = await newServiceForPlayCache(cacheDir);
      addTearDown(cacheService.dispose);
      final audio = buildMp3();
      final server = _StubServer((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mpeg');
        req.response.add(audio);
        await req.response.close();
      });
      final url = await server.start();
      addTearDown(server.stop);

      final path = await cacheService.cacheForPlayback(
        song: _song,
        quality: AudioQuality.standard,
        url: url,
      );
      expect(File(path).readAsBytesSync(), audio);
      final names = cacheDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toList();
      expect(names, ['周杰伦-晴天.mp3']);
    });
  });
}
