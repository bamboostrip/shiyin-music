// 本机播放历史：记录播放时间、去重后置顶、旧记录兼容。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/playback_history_service.dart';

Song _song(String name, {required String hash}) =>
    Song(id: hash, title: name, artist: '歌手$name', hash: hash);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('record 保存播放时间，同 hash 去重并置顶', () async {
    final service = PlaybackHistoryService();
    final t1 = DateTime(2026, 12, 30, 9);
    final t2 = DateTime(2026, 12, 30, 10);
    final t3 = DateTime(2026, 12, 30, 11);

    await service.record(_song('A', hash: 'ha'), playedAt: t1);
    await service.record(_song('B', hash: 'hb'), playedAt: t2);
    await service.record(_song('A2', hash: 'ha'), playedAt: t3);

    final entries = await service.getEntries();
    expect(entries.map((e) => e.song.title).toList(), <String>['A2', 'B']);
    expect(entries[0].playedAt, t3);
    expect(entries[1].playedAt, t2);
  });

  test('没有 playedAt 的旧记录仍可读取，按无时间处理', () async {
    final legacy = _song('旧歌', hash: 'hold').toCache();
    SharedPreferences.setMockInitialValues(<String, Object>{
      'flutter.playback_history': jsonEncode(<Object>[legacy]),
    });

    final service = PlaybackHistoryService();
    final entries = await service.getEntries();
    expect(entries.length, 1);
    expect(entries.single.song.title, '旧歌');
    expect(entries.single.playedAt, isNull);
    // 兼容旧接口：getHistory 仍返回歌曲列表。
    expect((await service.getHistory()).single.title, '旧歌');
  });

  test('removeHashes 只删除指定歌曲，其余记录与顺序保持', () async {
    final service = PlaybackHistoryService();
    await service.record(
      _song('A', hash: 'ha'),
      playedAt: DateTime(2026, 12, 30, 10),
    );
    await service.record(
      _song('B', hash: 'hb'),
      playedAt: DateTime(2026, 12, 30, 9),
    );
    await service.record(
      _song('C', hash: 'hc'),
      playedAt: DateTime(2026, 12, 30, 8),
    );

    await service.removeHashes(<String>['ha', 'hc']);

    final entries = await service.getEntries();
    expect(entries.map((entry) => entry.song.title).toList(), <String>['B']);
    // 删除不存在的 hash 不报错、不改变数据。
    await service.removeHashes(<String>['missing']);
    expect((await service.getEntries()).length, 1);
  });

  test('clear 与 record 走同一写锁：先发起 record 再 clear，最终仍是空历史', () async {
    final service = PlaybackHistoryService();
    // 不 await record，立即排队 clear：两条写操作必须串行，否则清空后可能被
    // record 的整份写回覆盖。
    final recordFuture = service.record(
      _song('A', hash: 'ha'),
      playedAt: DateTime(2026, 12, 30, 10),
    );
    final clearFuture = service.clear();
    await Future.wait(<Future<void>>[recordFuture, clearFuture]);

    expect(await service.getEntries(), isEmpty);
  });
}
