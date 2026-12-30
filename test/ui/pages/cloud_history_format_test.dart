import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/pages/cloud_history_format.dart';

void main() {
  CloudPlayHistoryItem item({required int playedAt, int playCount = 1}) {
    return CloudPlayHistoryItem(
      mixSongId: 101,
      playedAtUnixSeconds: playedAt,
      playCount: playCount,
      info: const CloudPlayHistorySongInfo(
        name: '歌曲A',
        singerText: '歌手A',
        hash: 'hashA',
        durationMs: 200000,
        mixSongId: 101,
        singers: <CloudHistorySinger>[
          CloudHistorySinger(id: 's1', name: '歌手A'),
        ],
      ),
    );
  }

  test('副标题支持合并视图传入更新后的播放时间', () {
    final cloudTime = DateTime(2026, 12, 30, 9);
    final localTime = DateTime(2026, 12, 30, 10);
    final raw = item(
      playedAt: cloudTime.millisecondsSinceEpoch ~/ 1000,
      playCount: 2,
    );

    final fromCloud = cloudHistorySubtitle(raw);
    expect(fromCloud, contains('09:00'));
    expect(fromCloud, contains('3:20'));
    expect(fromCloud, contains('播放2次'));

    final merged = cloudHistorySubtitle(raw, playedAt: localTime);
    expect(merged, contains('10:00'));
    expect(merged, isNot(contains('09:00')));
  });

  test('缺少歌曲信息时不可映射为歌曲', () {
    const raw = CloudPlayHistoryItem(mixSongId: 101, playedAtUnixSeconds: 10);
    expect(cloudHistoryDisplaySong(raw), isNull);
    expect(cloudHistoryPlayableSong(raw), isNull);
  });
}
