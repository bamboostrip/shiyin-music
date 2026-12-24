// 音质策略 P2（上游 `4b09b59e` / `b106fd6a`）：
// 播放缓存按有损 300MB / 无损 800MB 分池独立淘汰，限额独立持久化；
// 无限制（-1）不误当禁用；禁用有损池不影响无损缓存。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/config/app_config.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/download_service.dart';
import 'package:shiyin_music/services/music_api.dart';

class _PoolDownloadService implements DownloadService {
  _PoolDownloadService(this.dir);

  final Directory dir;
  final List<({Song song, AudioQuality quality})> cacheWrites = [];
  final List<
    ({
      List<({String cacheKey, String filePath, DateTime cachedAt})> entries,
      int? maxBytes,
    })
  >
  pruneCalls = [];
  int _seq = 0;

  @override
  String cacheKeyFor(Song song, AudioQuality quality) =>
      '${song.hash}_${quality.apiValue}';

  @override
  Future<Directory> downloadDir() async => dir;

  @override
  Future<List<Directory>> legacyDownloadDirs() async => const [];

  @override
  Future<bool> customDownloadDirUnavailable() async => false;

  @override
  String resolveNonCollidingPath(String targetPath, String partPath) =>
      targetPath;

  @override
  Future<int> fileSize(String path) async {
    final file = File(path);
    return file.existsSync() ? file.lengthSync() : 0;
  }

  @override
  Set<String> inFlightKeysFor(DownloadTaskKind kind) => const {};

  @override
  Future<String> cacheForPlayback({
    required Song song,
    required AudioQuality quality,
    required String url,
  }) async {
    cacheWrites.add((song: song, quality: quality));
    final path = '${dir.path}/cache_${_seq++}_${quality.apiValue}.bin';
    File(path).writeAsBytesSync(List<int>.filled(1024, 1));
    return path;
  }

  @override
  Future<void> prunePlayCache(
    List<({String cacheKey, String filePath, DateTime cachedAt})> entries, {
    int? maxBytes,
    Set<String> excludePaths = const {},
  }) async {
    pruneCalls.add((entries: entries, maxBytes: maxBytes));
  }

  @override
  Future<void> deleteFile(String path) async {
    final file = File(path);
    if (file.existsSync()) await file.delete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoopApi extends Fake implements MusicApi {}

Song _song(String name) =>
    Song(id: 'id_$name', title: '歌曲$name', artist: '歌手', hash: 'hash_$name');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmpDir;
  late _PoolDownloadService service;
  late DownloadController controller;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmpDir = Directory.systemTemp.createTempSync('shiyin_cache_pools_');
    service = _PoolDownloadService(tmpDir);
    controller = DownloadController(service, _NoopApi());
    await controller.initialize();
  });

  tearDown(() async {
    try {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('播放缓存分池限额', () {
    test('默认有损 300MB / 无损 800MB', () async {
      expect(controller.playCacheLimit, 300 * 1024 * 1024);
      expect(
        controller.playLosslessCacheLimit,
        AppConfig.playLosslessCacheMaxBytes,
      );
      expect(AppConfig.playLosslessCacheMaxBytes, 800 * 1024 * 1024);
    });

    test('无损限额独立持久化，重启后恢复', () async {
      await controller.setPlayLosslessCacheLimit(123 * 1024 * 1024);
      expect(controller.playLosslessCacheLimit, 123 * 1024 * 1024);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getInt('settings.play_lossless_cache_limit'),
        123 * 1024 * 1024,
      );

      final another = DownloadController(
        _PoolDownloadService(tmpDir),
        _NoopApi(),
      );
      await another.initialize();
      expect(another.playLosslessCacheLimit, 123 * 1024 * 1024);
      expect(another.playCacheLimit, 300 * 1024 * 1024);
    });

    test('禁用有损池不影响无损缓存，-1 表示无限制而非禁用', () async {
      await controller.setPlayCacheLimit(0);
      final lossless = _song('L');
      await controller.cacheForPlayback(
        lossless,
        AudioQuality.lossless,
        'https://example.com/l.flac',
      );
      expect(service.cacheWrites, hasLength(1));

      final lossy = _song('H');
      await controller.cacheForPlayback(
        lossy,
        AudioQuality.high,
        'https://example.com/h.mp3',
      );
      expect(service.cacheWrites, hasLength(1), reason: '有损池禁用时跳过缓存');

      await controller.setPlayCacheLimit(-1);
      await controller.cacheForPlayback(
        lossy,
        AudioQuality.high,
        'https://example.com/h.mp3',
      );
      expect(service.cacheWrites, hasLength(2), reason: '-1 是无限制，不是禁用');
    });

    test('淘汰按有损/无损分池，各自使用自己的预算', () async {
      await controller.setPlayCacheLimit(10 * 1024 * 1024);
      await controller.setPlayLosslessCacheLimit(20 * 1024 * 1024);
      final lossless = _song('L');
      final lossy = _song('H');
      await controller.cacheForPlayback(
        lossless,
        AudioQuality.lossless,
        'https://example.com/l.flac',
      );
      await controller.cacheForPlayback(
        lossy,
        AudioQuality.high,
        'https://example.com/h.mp3',
      );
      service.pruneCalls.clear();

      await controller.setPlayLosslessCacheLimit(30 * 1024 * 1024);

      expect(service.pruneCalls, hasLength(2));
      final losslessPrune = service.pruneCalls[0];
      final lossyPrune = service.pruneCalls[1];
      expect(losslessPrune.maxBytes, 30 * 1024 * 1024);
      expect(
        losslessPrune.entries.map((e) => e.cacheKey),
        ['hash_L_flac'],
      );
      expect(lossyPrune.maxBytes, 10 * 1024 * 1024);
      expect(lossyPrune.entries.map((e) => e.cacheKey), ['hash_H_320']);
    });
  });
}
