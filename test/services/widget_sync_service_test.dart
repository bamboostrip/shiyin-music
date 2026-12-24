import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';
import 'package:shiyin_music/services/widget_sync_service.dart';

/// WidgetSyncService 通道契约与状态载荷测试。
///
/// 验证 Dart 侧通道名/收藏动作名与原生注册一致，避免 MissingPluginException
/// 或动作名不匹配被静默吞掉导致小部件状态/收藏按钮永远不生效。
void main() {
  group('WidgetSyncService 原生契约', () {
    test('Dart 通道名与原生 MainActivity 注册一致', () {
      final kotlin = File(
        'android/app/src/main/kotlin/shiyin/famlife/top/MainActivity.kt',
      ).readAsStringSync();
      expect(WidgetSyncService.channelName, 'shiyin_music/widget');
      expect(kotlin, contains('"${WidgetSyncService.channelName}"'));
    });

    test('小部件收藏动作名与 MusicAudioHandler 的收藏动作一致', () {
      final receiver = File(
        'android/app/src/main/kotlin/shiyin/famlife/top/widget/'
        'WidgetFavoriteReceiver.kt',
      ).readAsStringSync();
      expect(receiver, contains('"${MusicAudioHandler.toggleLikeActionName}"'));
    });
  });

  group('WidgetSyncService.buildPayload', () {
    const song = Song(
      id: '1',
      title: '晴天',
      artist: '周杰伦',
      albumName: '叶惠美',
      hash: 'h1',
    );

    test('有歌曲时输出完整状态', () {
      final payload = WidgetSyncService.buildPayload(
        song: song,
        isPlaying: true,
        position: const Duration(seconds: 30),
        duration: const Duration(seconds: 120),
        coverPath: '/tmp/cover.img',
        liked: true,
        loggedIn: true,
      );

      expect(payload['hasSong'], isTrue);
      expect(payload['title'], '晴天');
      expect(payload['artist'], '周杰伦');
      expect(payload['album'], '叶惠美');
      expect(payload['playing'], isTrue);
      expect(payload['positionMs'], 30000);
      expect(payload['durationMs'], 120000);
      expect(payload['coverPath'], '/tmp/cover.img');
      expect(payload['liked'], isTrue);
      expect(payload['loggedIn'], isTrue);
    });

    test('无歌曲时输出空态字段', () {
      final payload = WidgetSyncService.buildPayload(
        song: null,
        isPlaying: false,
        position: Duration.zero,
        duration: Duration.zero,
        coverPath: null,
        liked: false,
        loggedIn: false,
      );

      expect(payload['hasSong'], isFalse);
      expect(payload['title'], '');
      expect(payload['artist'], '');
      expect(payload['album'], '');
      expect(payload['coverPath'], '');
      expect(payload['positionMs'], 0);
      expect(payload['durationMs'], 0);
    });

    test('进度越界时夹取到 [0, duration]', () {
      final over = WidgetSyncService.buildPayload(
        song: song,
        isPlaying: true,
        position: const Duration(seconds: 150),
        duration: const Duration(seconds: 120),
        coverPath: null,
        liked: false,
        loggedIn: false,
      );
      expect(over['positionMs'], 120000);

      final negative = WidgetSyncService.buildPayload(
        song: song,
        isPlaying: true,
        position: const Duration(seconds: -5),
        duration: const Duration(seconds: 120),
        coverPath: null,
        liked: false,
        loggedIn: false,
      );
      expect(negative['positionMs'], 0);
    });

    test('负进度且时长未知（<=0）时不抛 ArgumentError 且夹到 0', () {
      final payload = WidgetSyncService.buildPayload(
        song: song,
        isPlaying: true,
        position: const Duration(seconds: -5),
        duration: Duration.zero,
        coverPath: null,
        liked: false,
        loggedIn: false,
      );
      expect(payload['positionMs'], 0);
    });
  });
}
