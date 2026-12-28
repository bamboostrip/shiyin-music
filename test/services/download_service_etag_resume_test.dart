// 断点续传防音源换版串拼：
// - sidecar `$partPath.etag` 两行：资源指纹 + 强 ETag；
// - 只有 part + sidecar 同时存在、指纹匹配、强 ETag 合法才续传，
//   请求头带 Range + If-Range；
// - 弱 ETag / 指纹不匹配 / 旧 .part 无 sidecar → 从头重下；
// - CDN 忽略 If-Range 仍回 206 且 ETag 变了 → 取消流并从头重下；
// - 416 删 part + sidecar 重下；取消清理 part + sidecar；
// - 播放缓存清理与清理路径一并回收 `.etag`。
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/download_service.dart';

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
    return 'http://127.0.0.1:${server.port}/song.mp3';
  }

  Future<void> stop() async {
    await _server?.close(force: true);
  }
}

class _TestDownloadService extends DownloadService {
  _TestDownloadService(this.cacheDir);

  final Directory cacheDir;

  @override
  Future<Directory> playCacheDir() async => cacheDir;
}

/// 合法最小 MP3（MPEG1 Layer III 同步字 + 数据）。
List<int> buildMp3({int audioLength = 512}) {
  return [
    0xff,
    0xfb,
    0x90,
    0x00,
    ...List<int>.generate(audioLength, (i) => 0x80 + (i % 0x40)),
  ];
}

const Song _song = Song(
  id: 'song_etag',
  title: '晴天',
  artist: '周杰伦',
  hash: 'hash_etag_resume',
);

const AudioQuality _quality = AudioQuality.standard;

List<String> _fileNames(Directory dir) {
  if (!dir.existsSync()) return const [];
  return dir
      .listSync()
      .whereType<File>()
      .map((f) => f.uri.pathSegments.last)
      .toList()
    ..sort();
}

List<String> _leftoverTempNames(Directory dir) {
  return _fileNames(
    dir,
  ).where((n) => n.endsWith('.part') || n.endsWith('.etag')).toList();
}

void main() {
  // 纯 IO 测试（本地 HttpServer + 真实 dio）：不能初始化
  // TestWidgetsFlutterBinding——它会劫持 HttpClient 全部返回 400。
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 5),
    ),
  );
  tearDownAll(() => dio.close());

  late Directory tempDir;
  late Directory downloadDir;
  late DownloadService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('shiyin_dl_etag_');
    downloadDir = Directory(
      '${tempDir.path}${Platform.pathSeparator}downloads',
    );
    await downloadDir.create(recursive: true);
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

  String partPathFor(Song song, AudioQuality quality) {
    final target =
        '${downloadDir.path}/${service.fileNameFor(song, quality)}';
    return '$target.${service.cacheKeyFor(song, quality)}.part';
  }

  String fingerprintFor(String url, {AudioQuality? quality}) {
    return DownloadService.resumeResourceFingerprint(
      source: _song.source.name,
      hash: _song.hash,
      quality: (quality ?? _quality).apiValue,
      url: url,
    );
  }

  void seedPart({
    required String partPath,
    required List<int> bytes,
    required String fingerprint,
    required String etag,
  }) {
    File(partPath).writeAsBytesSync(bytes);
    File('$partPath.etag').writeAsStringSync('$fingerprint\n$etag');
  }

  test('全新下载写入 sidecar：两行 = 资源指纹 + 强 ETag', () async {
    final audio = buildMp3(audioLength: 4096);
    final headersLog = <({String? range, String? ifRange})>[];
    final server = _StubServer((req) async {
      headersLog.add((
        range: req.headers.value(HttpHeaders.rangeHeader),
        ifRange: req.headers.value(HttpHeaders.ifRangeHeader),
      ));
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.etagHeader, '"v1"');
      req.response.add(audio);
      await req.response.close();
    });
    final url = await server.start();
    addTearDown(server.stop);
    final partPath = '${tempDir.path}/fresh.part';
    final fp = fingerprintFor(url);

    await DownloadService.downloadWithResume(
      dio: dio,
      url: url,
      partPath: partPath,
      resourceFingerprint: fp,
    );

    expect(File(partPath).readAsBytesSync(), audio);
    expect(File('$partPath.etag').readAsLinesSync(), [fp, '"v1"']);
    expect(headersLog.single.range, isNull);
    expect(headersLog.single.ifRange, isNull);
  });

  test('正常续传：请求带 Range + If-Range，追加后字节完整，收尾清理 sidecar', () async {
    final audio = buildMp3(audioLength: 64 * 1024);
    final headersLog = <({String? range, String? ifRange})>[];
    final server = _StubServer((req) async {
      final range = req.headers.value(HttpHeaders.rangeHeader);
      headersLog.add((
        range: range,
        ifRange: req.headers.value(HttpHeaders.ifRangeHeader),
      ));
      final res = req.response;
      if (range != null) {
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.etagHeader, '"v1"');
        res.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 200-${audio.length - 1}/${audio.length}',
        );
        res.headers.contentLength = audio.length - 200;
        res.add(audio.sublist(200));
      } else {
        res.statusCode = HttpStatus.ok;
        res.headers.set(HttpHeaders.etagHeader, '"v1"');
        res.headers.contentLength = audio.length;
        res.add(audio);
      }
      await res.close();
    });
    final url = await server.start();
    addTearDown(server.stop);
    final partPath = partPathFor(_song, _quality);
    seedPart(
      partPath: partPath,
      bytes: audio.sublist(0, 200),
      fingerprint: fingerprintFor(url),
      etag: '"v1"',
    );

    final finalPath = await service.download(
      song: _song,
      quality: _quality,
      url: url,
      onProgress: (_, _) {},
    );

    expect(File(finalPath).readAsBytesSync(), audio);
    expect(headersLog, hasLength(1));
    expect(headersLog.single.range, 'bytes=200-');
    expect(headersLog.single.ifRange, '"v1"');
    expect(_fileNames(downloadDir), ['周杰伦-晴天.mp3']);
    expect(_leftoverTempNames(downloadDir), isEmpty);
  });

  test('弱 ETag 不接受：不续传，重下且不保留 sidecar', () async {
    final audio = buildMp3(audioLength: 16 * 1024);
    final headersLog = <({String? range, String? ifRange})>[];
    final server = _StubServer((req) async {
      headersLog.add((
        range: req.headers.value(HttpHeaders.rangeHeader),
        ifRange: req.headers.value(HttpHeaders.ifRangeHeader),
      ));
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.etagHeader, 'W/"weak"');
      req.response.add(audio);
      await req.response.close();
    });
    final url = await server.start();
    addTearDown(server.stop);
    final partPath = partPathFor(_song, _quality);
    seedPart(
      partPath: partPath,
      bytes: audio.sublist(0, 200),
      fingerprint: fingerprintFor(url),
      etag: 'W/"weak"',
    );

    final finalPath = await service.download(
      song: _song,
      quality: _quality,
      url: url,
      onProgress: (_, _) {},
    );

    expect(File(finalPath).readAsBytesSync(), audio);
    expect(headersLog, hasLength(1));
    expect(
      headersLog.single.range,
      isNull,
      reason: '弱 ETag 不能作为续传依据，不能带 Range',
    );
    expect(headersLog.single.ifRange, isNull);
    expect(_fileNames(downloadDir), ['周杰伦-晴天.mp3']);
    expect(_leftoverTempNames(downloadDir), isEmpty);
  });

  test('响应只有弱 ETag/无 ETag：offset=0 时不记录 sidecar', () async {
    final audio = buildMp3(audioLength: 4096);
    var index = 0;
    for (final etag in [null, 'W/"weak"']) {
      final server = _StubServer((req) async {
        req.response.statusCode = HttpStatus.ok;
        if (etag != null) {
          req.response.headers.set(HttpHeaders.etagHeader, etag);
        }
        req.response.add(audio);
        await req.response.close();
      });
      final url = await server.start();
      addTearDown(server.stop);
      final partPath = '${tempDir.path}/no_strong_${index++}.part';

      await DownloadService.downloadWithResume(
        dio: dio,
        url: url,
        partPath: partPath,
      );

      expect(File(partPath).readAsBytesSync(), audio);
      expect(
        File('$partPath.etag').existsSync(),
        isFalse,
        reason: '弱/缺失 ETag 不得写入 sidecar（etag=$etag）',
      );
    }
  });

  test('指纹不匹配（换音质/换地址）：视为不同资源，不带 Range 重下并重写 sidecar', () async {
    final audio = buildMp3(audioLength: 16 * 1024);
    final headersLog = <({String? range, String? ifRange})>[];
    final server = _StubServer((req) async {
      headersLog.add((
        range: req.headers.value(HttpHeaders.rangeHeader),
        ifRange: req.headers.value(HttpHeaders.ifRangeHeader),
      ));
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.etagHeader, '"v1"');
      req.response.add(audio);
      await req.response.close();
    });
    final url = await server.start();
    addTearDown(server.stop);
    final partPath = '${tempDir.path}/mismatch.part';
    final actualFp = fingerprintFor(url);
    // sidecar 属于另一个音质请求：指纹不匹配，不能续传。
    final otherFp = fingerprintFor(url, quality: AudioQuality.lossless);

    seedPart(
      partPath: partPath,
      bytes: audio.sublist(0, 200),
      fingerprint: otherFp,
      etag: '"v1"',
    );

    await DownloadService.downloadWithResume(
      dio: dio,
      url: url,
      partPath: partPath,
      resourceFingerprint: actualFp,
    );

    expect(headersLog, hasLength(1));
    expect(headersLog.single.range, isNull);
    expect(headersLog.single.ifRange, isNull);
    expect(File(partPath).readAsBytesSync(), audio);
    expect(File('$partPath.etag').readAsLinesSync(), [actualFp, '"v1"']);
  });

  test('旧版 .part 无 sidecar：重下不报错，且不误删已存在的成品', () async {
    final audio = buildMp3(audioLength: 16 * 1024);
    final headersLog = <({String? range, String? ifRange})>[];
    final server = _StubServer((req) async {
      headersLog.add((
        range: req.headers.value(HttpHeaders.rangeHeader),
        ifRange: req.headers.value(HttpHeaders.ifRangeHeader),
      ));
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.etagHeader, '"v2"');
      req.response.add(audio);
      await req.response.close();
    });
    final url = await server.start();
    addTearDown(server.stop);
    final targetPath = '${downloadDir.path}/${service.fileNameFor(_song, _quality)}';
    final existingBytes = List<int>.filled(999, 0x11);
    File(targetPath).writeAsBytesSync(existingBytes);
    final partPath = partPathFor(_song, _quality);
    // 只有旧 .part，没有 .etag。
    File(partPath).writeAsBytesSync(audio.sublist(0, 200));

    final finalPath = await service.download(
      song: _song,
      quality: _quality,
      url: url,
      onProgress: (_, _) {},
    );

    expect(headersLog, hasLength(1));
    expect(headersLog.single.range, isNull);
    expect(headersLog.single.ifRange, isNull);
    // 已存在且内容不同的成品保留原样，新内容落到 (2) 备选名。
    expect(finalPath, isNot(targetPath));
    expect(File(targetPath).readAsBytesSync(), existingBytes);
    expect(File(finalPath).readAsBytesSync(), audio);
    expect(_leftoverTempNames(downloadDir), isEmpty);
  });

  test('CDN 忽略 If-Range 仍回 206 且 ETag 变化：取消流并从头重下', () async {
    final audio = buildMp3(audioLength: 64 * 1024);
    final newAudio = List<int>.of(audio)..[150] ^= 1;
    final headersLog = <({String? range, String? ifRange})>[];
    final server = _StubServer((req) async {
      final range = req.headers.value(HttpHeaders.rangeHeader);
      headersLog.add((
        range: range,
        ifRange: req.headers.value(HttpHeaders.ifRangeHeader),
      ));
      final res = req.response;
      if (headersLog.length == 1) {
        // 忽略 If-Range：仍按 Range 返回 206，但 ETag 已是新版本。
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.etagHeader, '"v2"');
        res.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 200-${newAudio.length - 1}/${newAudio.length}',
        );
        res.headers.contentLength = newAudio.length - 200;
        res.add(newAudio.sublist(200));
      } else {
        res.statusCode = HttpStatus.ok;
        res.headers.set(HttpHeaders.etagHeader, '"v2"');
        res.headers.contentLength = newAudio.length;
        res.add(newAudio);
      }
      await res.close();
    });
    final url = await server.start();
    addTearDown(server.stop);
    final partPath = partPathFor(_song, _quality);
    seedPart(
      partPath: partPath,
      bytes: audio.sublist(0, 200),
      fingerprint: fingerprintFor(url),
      etag: '"v1"',
    );

    final finalPath = await service.download(
      song: _song,
      quality: _quality,
      url: url,
      onProgress: (_, _) {},
    );

    expect(File(finalPath).readAsBytesSync(), newAudio);
    expect(headersLog, hasLength(2));
    expect(headersLog[0].range, 'bytes=200-');
    expect(headersLog[0].ifRange, '"v1"');
    expect(headersLog[1].range, isNull);
    expect(headersLog[1].ifRange, isNull);
    expect(_fileNames(downloadDir), ['周杰伦-晴天.mp3']);
    expect(_leftoverTempNames(downloadDir), isEmpty);
  });

  test('416 过期断点：删 part + sidecar 后整包重下并清理', () async {
    final audio = buildMp3(audioLength: 32 * 1024);
    final newAudio = List<int>.of(audio)..[10] ^= 1;
    final headersLog = <({String? range, String? ifRange})>[];
    final server = _StubServer((req) async {
      final range = req.headers.value(HttpHeaders.rangeHeader);
      headersLog.add((
        range: range,
        ifRange: req.headers.value(HttpHeaders.ifRangeHeader),
      ));
      final res = req.response;
      if (range != null) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */${newAudio.length}',
        );
      } else {
        res.statusCode = HttpStatus.ok;
        res.headers.set(HttpHeaders.etagHeader, '"v2"');
        res.headers.contentLength = newAudio.length;
        res.add(newAudio);
      }
      await res.close();
    });
    final url = await server.start();
    addTearDown(server.stop);
    final partPath = partPathFor(_song, _quality);
    seedPart(
      partPath: partPath,
      bytes: newAudio.sublist(0, 200),
      fingerprint: fingerprintFor(url),
      etag: '"v1"',
    );

    final finalPath = await service.download(
      song: _song,
      quality: _quality,
      url: url,
      onProgress: (_, _) {},
    );

    expect(File(finalPath).readAsBytesSync(), newAudio);
    expect(headersLog, hasLength(2));
    expect(headersLog[0].range, 'bytes=200-');
    expect(headersLog[0].ifRange, '"v1"');
    expect(headersLog[1].range, isNull);
    expect(headersLog[1].ifRange, isNull);
    expect(_fileNames(downloadDir), ['周杰伦-晴天.mp3']);
    expect(_leftoverTempNames(downloadDir), isEmpty);
  });

  test('取消下载：清理 .part 与 .etag sidecar', () async {
    final audio = buildMp3(audioLength: 256 * 1024);
    final requestReceived = Completer<void>();
    final releaseServer = Completer<void>();
    final server = _StubServer((req) async {
      final res = req.response;
      res.statusCode = HttpStatus.ok;
      res.headers.set(HttpHeaders.etagHeader, '"v1"');
      res.headers.set(HttpHeaders.contentTypeHeader, 'audio/mpeg');
      res.headers.contentLength = audio.length;
      res.add(audio.sublist(0, 8192));
      await res.flush();
      if (!requestReceived.isCompleted) requestReceived.complete();
      // 保持响应不结束，确保取消发生在传输途中；不依赖首块何时送达
      // onProgress（它们可能被缓冲到服务端关闭响应之后才派发）。
      await releaseServer.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
      try {
        res.add(audio.sublist(8192));
        await res.close();
      } catch (_) {}
    });
    final url = await server.start();
    addTearDown(server.stop);

    // 预置续传断点：取消后 .part 与 .etag 都应被清理，也不应留下成品文件。
    final partPath = partPathFor(_song, _quality);
    seedPart(
      partPath: partPath,
      bytes: audio.sublist(0, 200),
      fingerprint: fingerprintFor(url),
      etag: '"v1"',
    );
    final future = service.download(
      song: _song,
      quality: _quality,
      url: url,
      onProgress: (_, _) {},
    );

    await requestReceived.future.timeout(const Duration(seconds: 5));
    await service.cancel(service.cacheKeyFor(_song, _quality));
    if (!releaseServer.isCompleted) releaseServer.complete();
    await expectLater(future, throwsA(anything));
    // 等桩服务器把剩余分支跑完，避免跨用例悬空写句柄。
    await Future<void>.delayed(const Duration(milliseconds: 180));

    expect(_fileNames(downloadDir), isEmpty);
    expect(_leftoverTempNames(downloadDir), isEmpty);
  });

  test('clearPlayCacheDir：清理过期 part 时一并删 .etag，保留新鲜 part 的 sidecar', () async {
    final cacheDir = Directory('${tempDir.path}/play_cache_clean');
    await cacheDir.create(recursive: true);
    final cacheService = _TestDownloadService(cacheDir);
    addTearDown(cacheService.dispose);

    final freshPart = File('${cacheDir.path}/a.mp3.k1.part')
      ..writeAsBytesSync(List<int>.filled(10, 1));
    final freshEtag = File('${freshPart.path}.etag')
      ..writeAsStringSync('fp\n"v1"');
    final stalePart = File('${cacheDir.path}/b.mp3.k2.part')
      ..writeAsBytesSync(List<int>.filled(10, 2));
    final staleEtag = File('${stalePart.path}.etag')
      ..writeAsStringSync('fp\n"v1"');
    final staleTime = DateTime.now().subtract(const Duration(hours: 48));
    stalePart.setLastModifiedSync(staleTime);
    staleEtag.setLastModifiedSync(staleTime);
    final orphanEtag = File('${cacheDir.path}/c.mp3.k3.part.etag')
      ..writeAsStringSync('fp\n"v1"');
    final cachedFinal = File('${cacheDir.path}/周杰伦-晴天.mp3')
      ..writeAsBytesSync(List<int>.filled(10, 3));

    await cacheService.clearPlayCacheDir();

    expect(freshPart.existsSync(), isTrue);
    expect(freshEtag.existsSync(), isTrue);
    expect(stalePart.existsSync(), isFalse);
    expect(staleEtag.existsSync(), isFalse);
    expect(orphanEtag.existsSync(), isFalse);
    expect(cachedFinal.existsSync(), isFalse);
  });
}
