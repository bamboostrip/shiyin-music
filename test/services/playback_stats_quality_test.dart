import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/playback_stats_service.dart';

/// 音质策略 P2 埋点：预取命中与自动降档计数的持久化与不丢失。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlaybackStats 音质埋点字段', () {
    test('默认全为 0，命中率返回 null', () {
      const stats = PlaybackStats();
      expect(stats.prefetchAttempts, 0);
      expect(stats.prefetchHits, 0);
      expect(stats.adaptiveDowngrades, 0);
      expect(stats.prefetchHitRate, isNull);
    });

    test('JSON 往返不丢字段', () {
      const stats = PlaybackStats(
        totalPlays: 3,
        prefetchAttempts: 10,
        prefetchHits: 7,
        adaptiveDowngrades: 2,
      );
      final restored = PlaybackStats.fromJson(stats.toJson());
      expect(restored.totalPlays, 3);
      expect(restored.prefetchAttempts, 10);
      expect(restored.prefetchHits, 7);
      expect(restored.adaptiveDowngrades, 2);
      expect(restored.prefetchHitRate, closeTo(0.7, 1e-9));
    });

    test('copyWith 只改目标字段，其余保持', () {
      const stats = PlaybackStats(
        totalPlays: 5,
        prefetchAttempts: 4,
        prefetchHits: 1,
        adaptiveDowngrades: 1,
      );
      final updated = stats.copyWith(adaptiveDowngrades: 3);
      expect(updated.adaptiveDowngrades, 3);
      expect(updated.totalPlays, 5);
      expect(updated.prefetchAttempts, 4);
      expect(updated.prefetchHits, 1);
    });

    test('旧版本 JSON（无新字段）兼容为 0', () {
      final restored = PlaybackStats.fromJson({'totalPlays': 2});
      expect(restored.totalPlays, 2);
      expect(restored.prefetchAttempts, 0);
      expect(restored.prefetchHits, 0);
      expect(restored.adaptiveDowngrades, 0);
    });
  });

  group('PlaybackStatsService 埋点写入', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    test('recordQualityOutcome 累加且不清空已有统计', () async {
      final service = PlaybackStatsService();
      const song = Song(
        id: 's1',
        title: '歌曲',
        artist: '歌手',
        hash: 'hash_s1',
      );
      await service.recordPlay(song);
      await service.addListenTime(const Duration(seconds: 30));

      await service.recordQualityOutcome(prefetchAttempts: 1);
      await service.recordQualityOutcome(prefetchHits: 1);
      await service.recordQualityOutcome(adaptiveDowngrades: 2);

      final stats = await service.getStats();
      expect(stats.totalPlays, 1);
      expect(stats.totalListenTime, const Duration(seconds: 30));
      expect(stats.prefetchAttempts, 1);
      expect(stats.prefetchHits, 1);
      expect(stats.adaptiveDowngrades, 2);
    });

    test('recordPlay / addListenTime 不覆盖音质埋点字段', () async {
      final service = PlaybackStatsService();
      await service.recordQualityOutcome(
        prefetchAttempts: 3,
        prefetchHits: 2,
        adaptiveDowngrades: 1,
      );
      const song = Song(
        id: 's2',
        title: '歌曲2',
        artist: '歌手2',
        hash: 'hash_s2',
      );
      await service.recordPlay(song);
      await service.addListenTime(const Duration(seconds: 5));

      final stats = await service.getStats();
      expect(stats.totalPlays, 1);
      expect(stats.totalListenTime, const Duration(seconds: 5));
      expect(stats.prefetchAttempts, 3);
      expect(stats.prefetchHits, 2);
      expect(stats.adaptiveDowngrades, 1);
    });

    test('全零埋点调用不产生写入', () async {
      final service = PlaybackStatsService();
      await service.recordQualityOutcome();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('playback_stats'), isNull);
    });
  });
}
