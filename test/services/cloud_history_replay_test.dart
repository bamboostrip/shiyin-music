import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/cloud_history_replay.dart';

CloudPlayHistoryItem _item({
  int? mixSongId,
  String name = '歌曲',
  String? hash,
  String? historyId,
  int playedAt = 0,
  int op = 1,
  int playCount = 1,
  bool withInfo = true,
}) {
  return CloudPlayHistoryItem(
    mixSongId: mixSongId,
    playedAtUnixSeconds: playedAt,
    playCount: playCount,
    operation: op,
    historyId: historyId,
    info: withInfo
        ? CloudPlayHistorySongInfo(
            name: name,
            hash: hash ?? 'hash-${mixSongId ?? name}',
            mixSongId: mixSongId,
          )
        : null,
  );
}

void main() {
  group('CloudHistoryReplay.recordKey', () {
    test('优先 mxid，其次 hash，最后 historyId', () {
      expect(
        CloudHistoryReplay.recordKey(
          _item(mixSongId: 123, hash: 'H1', historyId: 'hid1'),
        ),
        'mxid:123',
      );
      expect(
        CloudHistoryReplay.recordKey(_item(hash: ' H1 ', historyId: 'hid1')),
        'hash:h1',
      );
      expect(
        CloudHistoryReplay.recordKey(_item(hash: '', historyId: 'hid1')),
        'id:hid1',
      );
      expect(CloudHistoryReplay.recordKey(_item(hash: '')), isEmpty);
    });
  });

  group('CloudHistoryReplay 日志重放与倒序输出', () {
    test('乱序与同秒记录按 ot 倒序、同秒按日志顺序倒序', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '旧', playedAt: 100),
        _item(mixSongId: 2, name: '新A', playedAt: 300),
        _item(mixSongId: 3, name: '新B', playedAt: 300),
        _item(mixSongId: 4, name: '中', playedAt: 200),
      ]);

      expect(
        replay.buildSortedRecords().map((e) => e.mixSongId).toList(),
        <int?>[3, 2, 4, 1],
      );
    });

    test('跨页重复按最新 ot 合并，旧时间不得覆盖新时间', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '新', playedAt: 200, historyId: 'h1'),
      ]);
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '旧', playedAt: 100, historyId: 'h2'),
        _item(mixSongId: 2, name: '中', playedAt: 150, historyId: 'h3'),
      ]);

      final records = replay.buildSortedRecords();
      expect(records.map((e) => e.mixSongId).toList(), <int?>[1, 2]);
      expect(records.first.info?.name, '新');
    });

    test('倒序分页中较新墓碑拦截后续页更早的 op=1，墓碑自身不展示', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 321, name: '墓碑', playedAt: 200, op: 0),
      ]);
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 321, name: '旧快照', playedAt: 100),
        _item(mixSongId: 999, name: '正常', playedAt: 50),
      ]);

      expect(
        replay.buildSortedRecords().map((e) => e.mixSongId).toList(),
        <int?>[999],
      );
    });

    test('迟到的旧墓碑不得删除已重放的更新播放记录', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '重播', playedAt: 300),
      ]);
      // 乱序到达：墓碑时间早于已加载记录。
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '旧墓碑', playedAt: 200, op: 0),
      ]);

      final records = replay.buildSortedRecords();
      expect(records.map((e) => e.mixSongId).toList(), <int?>[1]);
      expect(records.single.info?.name, '重播');
    });

    test('墓碑与播放记录同一秒时以墓碑为准，旧快照不复活', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '墓碑', playedAt: 200, op: 0),
      ]);
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '同秒快照', playedAt: 200),
      ]);

      expect(replay.buildSortedRecords(), isEmpty);
    });

    test('缺失 ot 的播放记录不能越过较新墓碑复活', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '墓碑', playedAt: 200, op: 0),
      ]);
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '无时间快照', playedAt: 0),
      ]);

      expect(replay.buildSortedRecords(), isEmpty);
    });

    test('缺失 ot 的墓碑不释放本地删除水位', () {
      final replay = CloudHistoryReplay();
      replay.applyLocalDeletion(1, 300);
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '无时间墓碑', playedAt: 0, op: 0),
        _item(mixSongId: 1, name: '旧快照', playedAt: 100),
      ]);

      expect(replay.buildSortedRecords(), isEmpty);
      expect(replay.deletedWatermarks, <int, int>{1: 300});
    });

    test('缺少歌曲信息但带 mxid 的记录仍保留，并可被墓碑删除', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '无信息记录', playedAt: 100, withInfo: false),
      ]);
      expect(
        replay.buildSortedRecords().map((e) => e.mixSongId).toList(),
        <int?>[1],
      );

      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '墓碑', playedAt: 200, op: 0),
      ]);
      expect(replay.buildSortedRecords(), isEmpty);
    });

    test('本地删除只移除不晚于删除时间的记录', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '重播', playedAt: 300),
        _item(mixSongId: 2, name: '待删除', playedAt: 200),
      ]);

      // 同步期间用户删除的是旧记录（200），已拉到的新重播（300）应保留。
      replay.applyLocalDeletion(2, 200);
      expect(
        replay.buildSortedRecords().map((e) => e.mixSongId).toList(),
        <int?>[1],
      );

      replay.applyLocalDeletion(1, 200);
      final records = replay.buildSortedRecords();
      expect(records.map((e) => e.mixSongId).toList(), <int?>[1]);
      expect(records.single.info?.name, '重播');
    });

    test('本地删除水位阻止刷新分页中的旧快照复活，新播放可解除水位', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '歌曲1', playedAt: 300),
        _item(mixSongId: 2, name: '歌曲2', playedAt: 100),
      ]);
      replay.applyLocalDeletion(1, 300);
      expect(
        replay.buildSortedRecords().map((e) => e.mixSongId).toList(),
        <int?>[2],
      );

      // 刷新后同一首歌的旧快照（ot <= 删除水位）不得回来。
      final refreshed = CloudHistoryReplay(
        deletedWatermarks: replay.deletedWatermarks,
      );
      refreshed.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '歌曲1', playedAt: 300),
        _item(mixSongId: 2, name: '歌曲2', playedAt: 100),
      ]);
      expect(
        refreshed.buildSortedRecords().map((e) => e.mixSongId).toList(),
        <int?>[2],
      );

      // 删除之后重新播放（ot > 水位）则允许重新出现。
      refreshed.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '歌曲1重播', playedAt: 400),
      ]);
      expect(
        refreshed.buildSortedRecords().map((e) => e.mixSongId).toList(),
        <int?>[1, 2],
      );
    });

    test('fork 复制独立状态，副本上的重放与删除不影响原对象', () {
      final replay = CloudHistoryReplay();
      replay.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 1, name: '旧', playedAt: 100),
      ]);
      final fork = replay.fork();
      fork.applyPage(<CloudPlayHistoryItem>[
        _item(mixSongId: 2, name: 'B', playedAt: 200),
        _item(mixSongId: 1, name: '新', playedAt: 300),
      ]);

      replay.applyLocalDeletion(1, 100);
      expect(replay.buildSortedRecords(), isEmpty);
      expect(replay.deletedWatermarks, <int, int>{1: 100});

      final forkRecords = fork.buildSortedRecords();
      expect(forkRecords.map((e) => e.mixSongId).toList(), <int?>[1, 2]);
      expect(forkRecords.first.info?.name, '新');
      expect(fork.deletedWatermarks, isEmpty);
    });
  });
}
