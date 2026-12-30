import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/config/app_config.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/cloud_history_cache.dart';
import 'package:shiyin_music/services/cloud_history_replay.dart';

CloudPlayHistoryItem _item({
  required int? mixSongId,
  required int playedAt,
  int op = 1,
  String? name,
  String? hash,
  int? playCount,
  String? historyId,
}) {
  final songName = name ?? '歌曲$mixSongId';
  return CloudPlayHistoryItem(
    mixSongId: mixSongId,
    playedAtUnixSeconds: playedAt,
    playCount: playCount ?? 1,
    operation: op,
    historyId: historyId,
    info: op == 0
        ? null
        : CloudPlayHistorySongInfo(
            name: songName,
            singerText: '歌手$mixSongId',
            hash: hash ?? 'hash$mixSongId',
            durationMs: 200000,
            mixSongId: mixSongId,
            singers: <CloudHistorySinger>[
              CloudHistorySinger(id: 's$mixSongId', name: '歌手$mixSongId'),
            ],
          ),
  );
}

void main() {
  group('CloudHistoryReplay 缓存序列化', () {
    test('往返保留工作集、墓碑时间、本地删除水位与日志序号', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, playedAt: 100, name: 'A'),
        _item(mixSongId: 2, playedAt: 200, name: 'B'),
        // 删除墓碑：A 在 100 的播放记录应被移除。
        _item(mixSongId: 1, playedAt: 300, op: 0),
        // 旧重复快照：不得覆盖 B 的 200。
        _item(mixSongId: 2, playedAt: 150, name: '旧B'),
        _item(mixSongId: 3, playedAt: 400, name: 'C'),
        _item(mixSongId: 4, playedAt: 450, name: 'D'),
      ]);
      replay.applyLocalDeletion(4, 500);

      final restored = CloudHistoryReplay.fromJson(
        jsonDecode(jsonEncode(replay.toJson())),
      );
      expect(restored, isNotNull);
      expect(
        restored!.buildSortedRecords().map((item) => item.info?.name).toList(),
        <String>['C', 'B'],
      );
      expect(restored.deletedWatermarks, <int, int>{4: 500});

      // 恢复后继续应用后续分页：新墓碑生效，旧墓碑不能删除更新的记录。
      restored.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 3, playedAt: 600, op: 0),
        _item(mixSongId: 2, playedAt: 700, name: '更新B'),
        _item(mixSongId: 5, playedAt: 800, name: 'E'),
        _item(mixSongId: 5, playedAt: 750, op: 0),
      ]);
      expect(
        restored.buildSortedRecords().map((item) => item.info?.name).toList(),
        <String>['E', '更新B'],
      );
    });

    test('损坏或结构不合法的重放状态返回 null', () {
      expect(CloudHistoryReplay.fromJson(null), isNull);
      expect(CloudHistoryReplay.fromJson(<String, dynamic>{}), isNull);
      expect(
        CloudHistoryReplay.fromJson(<String, dynamic>{
          'sequence': 1,
          'items': <Object>['bad'],
        }),
        isNull,
      );
    });
  });

  group('CloudPlayHistoryItem 缓存字段', () {
    test('歌名、歌手、封面等字段原样往返，不重新走接口推断', () {
      final item = CloudPlayHistoryItem(
        mixSongId: 123,
        playedAtUnixSeconds: 1735200000,
        playCount: 3,
        operation: 1,
        historyId: 'h-1',
        info: const CloudPlayHistorySongInfo(
          name: '歌手A - 歌名B',
          singerText: '歌手A、歌手B',
          singers: <CloudHistorySinger>[
            CloudHistorySinger(id: 's1', name: '歌手A', singerPic: 'https://a'),
            CloudHistorySinger(id: 's2', name: '歌手B'),
          ],
          hash: 'HASH',
          albumId: '77',
          albumName: '专辑',
          cover: 'https://c',
          durationMs: 201000,
          mixSongId: 123,
          audioId: '55',
          fileId: '66',
        ),
      );
      final restored = CloudPlayHistoryItem.fromCacheJson(
        jsonDecode(jsonEncode(item.toCacheJson())) as Map<String, dynamic>,
      );
      expect(restored.mixSongId, 123);
      expect(restored.playedAtUnixSeconds, 1735200000);
      expect(restored.playCount, 3);
      expect(restored.operation, 1);
      expect(restored.historyId, 'h-1');
      final info = restored.info!;
      expect(info.name, '歌手A - 歌名B');
      expect(info.singerText, '歌手A、歌手B');
      expect(info.hash, 'HASH');
      expect(info.albumId, '77');
      expect(info.albumName, '专辑');
      expect(info.cover, 'https://c');
      expect(info.durationMs, 201000);
      expect(info.mixSongId, 123);
      expect(info.audioId, '55');
      expect(info.fileId, '66');
      expect(info.singers.map((singer) => singer.id).toList(), <String>[
        's1',
        's2',
      ]);
      expect(info.singers.first.singerPic, 'https://a');
    });

    test('墓碑记录无歌曲信息也能往返', () {
      final item = _item(mixSongId: 9, playedAt: 100, op: 0);
      final restored = CloudPlayHistoryItem.fromCacheJson(
        jsonDecode(jsonEncode(item.toCacheJson())) as Map<String, dynamic>,
      );
      expect(restored.isTombstone, isTrue);
      expect(restored.info, isNull);
      expect(restored.mixSongId, 9);
      expect(restored.playedAtUnixSeconds, 100);
    });
  });

  group('CloudHistorySnapshot 与缓存实现', () {
    test('快照往返保持断点游标与重放结果', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, playedAt: 100, name: 'A'),
        _item(mixSongId: 2, playedAt: 200, name: 'B'),
      ]);
      final snapshot = CloudHistorySnapshot(cursor: 'bp-next', replay: replay);
      final restored = CloudHistorySnapshot.fromJson(
        jsonDecode(jsonEncode(snapshot.toJson())),
      );
      expect(restored, isNotNull);
      expect(restored!.cursor, 'bp-next');
      expect(restored.complete, isFalse);
      expect(
        restored.replay.buildSortedRecords().map((item) => item.info?.name).toList(),
        <String>['B', 'A'],
      );
    });

    test('快照往返保留“已同步到末尾”标记，旧缓存缺字段按未完成处理', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[_item(mixSongId: 1, playedAt: 100)]);
      final done = CloudHistorySnapshot(
        cursor: 'bp-end',
        replay: replay,
        complete: true,
      );
      final restored = CloudHistorySnapshot.fromJson(
        jsonDecode(jsonEncode(done.toJson())),
      );
      expect(restored, isNotNull);
      expect(restored!.complete, isTrue);

      final legacy = done.toJson()..remove('complete');
      final legacyRestored = CloudHistorySnapshot.fromJson(
        jsonDecode(jsonEncode(legacy)),
      );
      expect(legacyRestored, isNotNull);
      expect(legacyRestored!.complete, isFalse);
    });

    test('版本不匹配、游标/重放损坏返回 null', () {
      expect(
        CloudHistorySnapshot.fromJson(<String, dynamic>{
          'version': 999,
          'cursor': 'x',
          'replay': CloudHistoryReplay().toJson(),
        }),
        isNull,
      );
      expect(
        CloudHistorySnapshot.fromJson(<String, dynamic>{
          'version': CloudHistorySnapshot.schemaVersion,
          'cursor': 'x',
          'replay': <String, dynamic>{'sequence': 'bad'},
        }),
        isNull,
      );
      expect(CloudHistorySnapshot.fromJson('not-a-map'), isNull);
    });

    test('内存缓存按账号隔离，重复保存覆盖最新状态，可清除', () async {
      final cache = MemoryCloudHistoryCache();
      final replay1 = CloudHistoryReplay()
        ..applyPage(<CloudPlayHistoryItem>[_item(mixSongId: 1, playedAt: 100)]);
      final replay2 = CloudHistoryReplay()
        ..applyPage(<CloudPlayHistoryItem>[_item(mixSongId: 2, playedAt: 200)]);
      await cache.save(
        'u1',
        CloudHistorySnapshot(cursor: 'bp1', replay: replay1).toJson(),
      );
      await cache.save(
        'u2',
        CloudHistorySnapshot(cursor: 'bp2', replay: replay2).toJson(),
      );
      expect(cache.length, 2);

      final loaded1 = await cache.load('u1');
      expect(loaded1!.cursor, 'bp1');
      expect(loaded1.replay.buildSortedRecords().single.mixSongId, 1);

      final replay1b = CloudHistoryReplay()
        ..applyPage(<CloudPlayHistoryItem>[_item(mixSongId: 3, playedAt: 300)]);
      await cache.save(
        'u1',
        CloudHistorySnapshot(cursor: 'bp1b', replay: replay1b).toJson(),
      );
      final updated = await cache.load('u1');
      expect(updated!.cursor, 'bp1b');
      expect(updated.replay.buildSortedRecords().single.mixSongId, 3);

      await cache.clear('u1');
      expect(await cache.load('u1'), isNull);
      expect((await cache.load('u2'))!.cursor, 'bp2');
    });
  });

  group('FileCloudHistoryCache', () {
    late Directory supportDir;

    setUp(() async {
      supportDir = await Directory.systemTemp.createTemp(
        'shiyin-cloud-history-cache-',
      );
    });

    tearDown(() async {
      if (await supportDir.exists()) {
        await supportDir.delete(recursive: true);
      }
    });

    FileCloudHistoryCache newCache() => FileCloudHistoryCache(
      supportDirectoryProvider: () async => supportDir,
    );

    test('跨实例落盘、增量更新、并发写按顺序生效、损坏回退与清除', () async {
      final replay1 = CloudHistoryReplay()
        ..applyPage(<CloudPlayHistoryItem>[
          _item(mixSongId: 1, playedAt: 100, name: 'A'),
        ]);
      final cache1 = newCache();
      await cache1.save(
        'u1',
        CloudHistorySnapshot(cursor: 'bp1', replay: replay1).toJson(),
      );

      // 新实例模拟重启：从同一支持目录读回账号缓存。
      final cache2 = newCache();
      final loaded = await cache2.load('u1');
      expect(loaded, isNotNull);
      expect(loaded!.cursor, 'bp1');
      expect(
        loaded.replay.buildSortedRecords().map((item) => item.info?.name).toList(),
        <String>['A'],
      );
      expect(await cache2.load('u2'), isNull);

      // 同一账号连续保存：写入串行化，后发起的保存最终生效。
      final replay2 = CloudHistoryReplay()
        ..applyPage(<CloudPlayHistoryItem>[
          _item(mixSongId: 2, playedAt: 200, name: 'B'),
        ]);
      final replay3 = CloudHistoryReplay()
        ..applyPage(<CloudPlayHistoryItem>[
          _item(mixSongId: 3, playedAt: 300, name: 'C'),
        ]);
      final save2 = cache2.save(
        'u1',
        CloudHistorySnapshot(cursor: 'bp2', replay: replay2).toJson(),
      );
      final save3 = cache2.save(
        'u1',
        CloudHistorySnapshot(cursor: 'bp3', replay: replay3).toJson(),
      );
      await Future.wait(<Future<void>>[save2, save3]);
      final latest = await newCache().load('u1');
      expect(latest!.cursor, 'bp3');
      expect(latest.replay.buildSortedRecords().single.info?.name, 'C');
      expect(latest.complete, isFalse);

      // load 必须等待同账号在途写结束，不能读到旧快照或半截文件。
      final replay4 = CloudHistoryReplay()
        ..applyPage(<CloudPlayHistoryItem>[
          _item(mixSongId: 4, playedAt: 400, name: 'D'),
        ]);
      final pendingSave = cache2.save(
        'u1',
        CloudHistorySnapshot(
          cursor: 'bp4',
          replay: replay4,
          complete: true,
        ).toJson(),
      );
      final afterPendingSave = await cache2.load('u1');
      expect(afterPendingSave!.cursor, 'bp4');
      expect(afterPendingSave.complete, isTrue);
      expect(
        afterPendingSave.replay.buildSortedRecords().single.info?.name,
        'D',
      );
      await pendingSave;

      // 缓存文件损坏：按无缓存处理，不抛异常。
      final cacheDir = Directory(
        '${supportDir.path}${Platform.pathSeparator}'
        '${AppConfig.cloudHistoryCacheDirName}',
      );
      final files = cacheDir
          .listSync()
          .whereType<File>()
          .toList(growable: false);
      expect(files, hasLength(1));
      await files.single.writeAsString('{broken');
      expect(await newCache().load('u1'), isNull);

      // 清除后文件被删除。
      await newCache().clear('u1');
      expect(
        cacheDir.listSync().whereType<File>().toList(growable: false),
        isEmpty,
      );
    });
  });
}
