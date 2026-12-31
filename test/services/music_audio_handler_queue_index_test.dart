// MusicAudioHandler.setSongQueue 暂停态同步系统 queueIndex / 引擎进度回归：
//   1. 暂停中增删当前曲之前的歌曲（queueIndex 变化）立即重发 playbackState，
//      queueIndex 与 updatePosition 跟引擎当前进度一致、playing 保持 false；
//   2. 暂停中清空队列同样同步 queueIndex；
//   3. 当前曲未变时仍走歌词快照复用（_pushCurrentMediaItem 行为不变）。
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';

class _IdlePlayer extends Fake implements AudioPlayer {
  Duration currentPosition = Duration.zero;

  @override
  Stream<PlaybackEvent> get playbackEventStream =>
      const Stream<PlaybackEvent>.empty();

  @override
  Duration get position => currentPosition;

  @override
  bool get playing => false;

  @override
  Duration get bufferedPosition => Duration.zero;

  @override
  double get speed => 1.0;

  @override
  ProcessingState get processingState => ProcessingState.ready;

  @override
  Duration? get duration => null;

  @override
  PlaybackEvent get playbackEvent => PlaybackEvent(
    processingState: processingState,
    updatePosition: position,
    bufferedPosition: bufferedPosition,
    duration: duration,
  );

  @override
  Future<void> dispose() async {}
}

const _song = Song(
  id: '1',
  hash: 'HASH',
  title: '当前曲',
  artist: '歌手',
);

const _other = Song(
  id: '2',
  hash: 'OTHER',
  title: '另一首',
  artist: '歌手',
);

void main() {
  test('暂停时移除当前曲前的歌曲立即同步系统队列下标与引擎进度', () async {
    final engine = _IdlePlayer();
    final handler = MusicAudioHandler(player: engine);
    addTearDown(handler.close);

    engine.currentPosition = const Duration(milliseconds: 1491);
    await handler.setSongQueue(
      queueSongs: [_other, _song],
      queueIndex: 1,
      currentSong: _song,
    );
    expect(handler.playbackState.value.queueIndex, 1);
    expect(
      handler.playbackState.value.updatePosition,
      const Duration(milliseconds: 1491),
    );
    expect(handler.playbackState.value.playing, isFalse);

    engine.currentPosition = const Duration(milliseconds: 2378);
    await handler.setSongQueue(
      queueSongs: [_song],
      queueIndex: 0,
      currentSong: _song,
    );
    expect(handler.queue.value.single.id, 'HASH');
    expect(handler.playbackState.value.queueIndex, 0);
    expect(handler.playbackState.value.updatePosition, engine.position);
    expect(handler.playbackState.value.playing, isFalse);
  });

  test('暂停时清空队列同步 queueIndex', () async {
    final engine = _IdlePlayer();
    final handler = MusicAudioHandler(player: engine);
    addTearDown(handler.close);

    await handler.setSongQueue(
      queueSongs: [_other, _song],
      queueIndex: 1,
      currentSong: _song,
    );
    expect(handler.playbackState.value.queueIndex, 1);

    engine.currentPosition = const Duration(milliseconds: 3210);
    await handler.setSongQueue(
      queueSongs: const [],
      queueIndex: 0,
      currentSong: _song,
    );
    expect(handler.queue.value, isEmpty);
    expect(handler.playbackState.value.queueIndex, 0);
    expect(handler.playbackState.value.updatePosition, engine.position);
    expect(handler.playbackState.value.playing, isFalse);
  });

  test('当前曲未变时仍复用歌词快照重建 MediaItem', () async {
    final engine = _IdlePlayer();
    final handler = MusicAudioHandler(player: engine);
    addTearDown(handler.close);

    await handler.setSongQueue(
      queueSongs: [_other, _song],
      queueIndex: 1,
      currentSong: _song,
    );
    handler.updateLyricMetadata(
      lyricText: '第一句',
      fullLyricLrc: '[00:00.00]第一句',
      positionMs: 1200,
      durationMs: 200000,
      playing: false,
    );

    engine.currentPosition = const Duration(milliseconds: 1500);
    await handler.setSongQueue(
      queueSongs: [_other, _song, _other],
      queueIndex: 1,
      currentSong: _song,
    );
    expect(handler.mediaItem.value?.id, 'HASH');
    expect(handler.mediaItem.value?.extras?['lyric'], '第一句');
    expect(handler.mediaItem.value?.extras?['full_lrc'], '[00:00.00]第一句');
    expect(handler.playbackState.value.queueIndex, 1);
  });

  group('AVRCP 标题歌词不触发 AOSP 2 秒元数据门控', () {
    test('开启标题歌词后不报 queueIndex、队列保留；关闭后恢复', () async {
      final engine = _IdlePlayer();
      final handler = MusicAudioHandler(player: engine);
      addTearDown(handler.close);

      await handler.setSongQueue(
        queueSongs: [_other, _song],
        queueIndex: 1,
        currentSong: _song,
      );
      handler.updateLyricMetadata(
        lyricText: '第一句',
        fullLyricLrc: '[00:00.00]第一句',
        positionMs: 1200,
        durationMs: 200000,
        playing: true,
      );
      expect(handler.playbackState.value.queueIndex, 1);
      expect(handler.mediaItem.value?.title, '当前曲');
      final queuedTitles = handler.queue.value
          .map((item) => item.title)
          .toList();

      handler.setBluetoothLyricsTitleSync(true);
      expect(handler.mediaItem.value?.title, '第一句');
      expect(
        handler.playbackState.value.queueIndex,
        isNull,
        reason: 'activeQueueItemId=-1 才能跳过 AOSP 队列/metadata 一致性检查',
      );
      expect(handler.queue.value, isNotEmpty);
      expect(
        handler.queue.value.map((item) => item.title).toList(),
        queuedTitles,
        reason: '队列仍要保留给 Android Auto 浏览，只是不上报当前下标',
      );

      handler.refreshPlaybackControls();
      expect(
        handler.playbackState.value.queueIndex,
        isNull,
        reason: '播放事件重广播也不能把 queueIndex 带回来',
      );

      handler.setBluetoothLyricsTitleSync(false);
      expect(handler.mediaItem.value?.title, '当前曲');
      expect(handler.playbackState.value.queueIndex, 1);
    });

    test('标题歌词开启时换队列/刷新队列也不上报 queueIndex', () async {
      final engine = _IdlePlayer();
      final handler = MusicAudioHandler(player: engine);
      addTearDown(handler.close);

      await handler.setSongQueue(
        queueSongs: [_other, _song],
        queueIndex: 1,
        currentSong: _song,
      );
      handler.setBluetoothLyricsTitleSync(true);
      handler.updateLyricMetadata(
        lyricText: '第一句',
        fullLyricLrc: '[00:00.00]第一句',
        positionMs: 1200,
        durationMs: 200000,
        playing: true,
      );
      expect(handler.mediaItem.value?.title, '第一句');
      expect(handler.playbackState.value.queueIndex, isNull);

      await handler.setSongQueue(
        queueSongs: [_song],
        queueIndex: 0,
        currentSong: _song,
      );
      expect(handler.queue.value.single.title, '当前曲');
      expect(handler.mediaItem.value?.title, '第一句');
      expect(handler.playbackState.value.queueIndex, isNull);
    });
  });
}
