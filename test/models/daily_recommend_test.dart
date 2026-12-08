// 每日推荐的新鲜度（issue #43 启动播放）：
//   开机自播若选中「每日推荐」，缓存里昨天的数据不能被当成今天的播放。
//   模型记录从网络拉取的时刻，缓存往返保留它，跨天即判过期。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';

void main() {
  test('今天拉取的每日推荐 isForToday 为 true', () {
    final daily = DailyRecommend(
      title: '每日推荐',
      songs: const [],
      fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
    );

    expect(daily.isForToday, isTrue);
  });

  test('昨天拉取的、或旧缓存无时间戳的每日推荐 isForToday 为 false', () {
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    expect(
      DailyRecommend(
        title: '每日推荐',
        songs: const [],
        fetchedAtMs: yesterday.millisecondsSinceEpoch,
      ).isForToday,
      isFalse,
    );
    // 升级前的缓存没有该字段：无法确认是今天的，按过期处理。
    expect(const DailyRecommend(title: '每日推荐', songs: []).isForToday, isFalse);
  });

  test('缓存往返保留 fetchedAtMs', () {
    const daily = DailyRecommend(
      title: '每日推荐 2026-12-08',
      songs: [],
      fetchedAtMs: 123456789,
    );

    final restored = DailyRecommend.fromCache(daily.toCache());

    expect(restored.fetchedAtMs, 123456789);
    expect(restored.title, '每日推荐 2026-12-08');
  });
}
