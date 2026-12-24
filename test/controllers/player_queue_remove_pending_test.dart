// 队列面板删除单项时的待播段维护（removeAtQueueIndex）：
// - 删当前曲之前 / 待播段之后：待播段数量不变；
// - 删待播段内某项：待播段 -1，剩余待播曲优先级与 FIFO 顺序不变；
// - 收尾（setSongQueue / 持久化 / 洗牌重建）与 replaceQueue 一致。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';

class _FakeAudioPlayer extends Fake implements AudioPlayer {
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();
  final _playerStateController = StreamController<PlayerState>.broadcast();
  final _processingStateController =
      StreamController<ProcessingState>.broadcast();
  final _errorController = StreamController<PlayerException>.broadcast();
  final _androidAudioSessionIdController = StreamController<int?>.broadcast();

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  Stream<PlayerState> get playerStateStream => _playerStateController.stream;

  @override
  Stream<ProcessingState> get processingStateStream =>
      _processingStateController.stream;

  @override
  Stream<int?> get androidAudioSessionIdStream =>
      _androidAudioSessionIdController.stream;

  @override
  Stream<PlayerException> get errorStream => _errorController.stream;

  @override
  double get volume => 1.0;

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Duration get position => Duration.zero;

  @override
  bool get playing => false;

  @override
  ProcessingState get processingState => ProcessingState.ready;

  @override
  int? get androidAudioSessionId => null;

  void disposeStreams() {
    _positionController.close();
    _durationController.close();
    _playerStateController.close();
    _processingStateController.close();
    _androidAudioSessionIdController.close();
    _errorController.close();
  }
}

class _RecordingAudioHandler extends Fake implements MusicAudioHandler {
  _RecordingAudioHandler(this._audioPlayer);

  final AudioPlayer _audioPlayer;
  int? lastQueueIndex;
  List<String>? lastQueueSongs;

  @override
  AudioPlayer get audioPlayer => _audioPlayer;

  @override
  void attachTransportControls({
    required Future<void> Function() onNext,
    required Future<void> Function() onPrevious,
    void Function()? onPlay,
    void Function()? onPause,
  }) {}

  @override
  void detachTransportControls() {}

  @override
  void attachVoiceSearch({
    required Future<void> Function(String query) onVoiceSearch,
  }) {}

  @override
  void detachVoiceSearch() {}

  @override
  Future<void> seek(Duration position, [dynamic options]) async {}

  @override
  Future<void> loadSong({
    required Song song,
    required String url,
    required List<Song> queueSongs,
    required int queueIndex,
  }) async {}

  @override
  Future<void> setSongQueue({
    required List<Song> queueSongs,
    required int queueIndex,
    Song? currentSong,
  }) async {
    lastQueueSongs = queueSongs.map((s) => s.hash).toList();
    lastQueueIndex = queueIndex;
  }

  @override
  Future<void> play({bool userInitiated = true}) async {}

  @override
  Future<void> pause({bool userInitiated = true}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> close() async {}
}

class _MockMusicApi extends Fake implements MusicApi {
  @override
  Future<PlayUrl> songUrl(
    Song song, {
    AudioQuality quality = AudioQuality.standard,
    bool hashOnly = false,
  }) async {
    return PlayUrl(url: 'https://example.com/${song.hash}.mp3', hash: song.hash);
  }

  @override
  Future<List<LyricLine>> lyrics(Song song) async => const [];
}

Song _song(String name) =>
    Song(id: 'id_$name', title: '歌曲$name', artist: '歌手', hash: 'hash_$name');

List<String> _names(List<Song> songs) =>
    songs.map((song) => song.hash.replaceFirst('hash_', '')).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeAudioPlayer fakeAudioPlayer;
  late _RecordingAudioHandler handler;
  late PlayerController controller;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    fakeAudioPlayer = _FakeAudioPlayer();
    handler = _RecordingAudioHandler(fakeAudioPlayer);
    controller = PlayerController(_MockMusicApi(), handler);
  });

  tearDown(() async {
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    controller.dispose();
    fakeAudioPlayer.disposeStreams();
  });

  Future<void> settle() async {
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> playNext() async {
    await controller.next();
    await settle();
  }

  test('删除待播段内一首：pending-1，其余待播曲仍按 FIFO 播放', () async {
    final cur = _song('cur');
    final r1 = _song('R1');
    final r2 = _song('R2');
    final a = _song('A');
    final b = _song('B');
    final c = _song('C');
    await controller.playSong(cur, queue: [cur, r1, r2]);
    await settle();
    await controller.insertNext(a);
    await controller.insertNext(b);
    expect(_names(controller.queue), ['cur', 'A', 'B', 'R1', 'R2']);
    expect(controller.pendingCount, 2);

    await controller.removeAtQueueIndex(2); // 删 B
    expect(_names(controller.queue), ['cur', 'A', 'R1', 'R2']);
    expect(controller.pendingCount, 1);
    expect(handler.lastQueueSongs, controller.queue.map((s) => s.hash).toList());
    expect(handler.lastQueueIndex, 0);

    await controller.insertNext(c);
    expect(_names(controller.queue), ['cur', 'A', 'C', 'R1', 'R2']);
    expect(controller.pendingCount, 2);

    await playNext();
    expect(controller.currentSong?.hash, a.hash);
    await playNext();
    expect(controller.currentSong?.hash, c.hash);
    await playNext();
    expect(controller.currentSong?.hash, r1.hash);
    expect(controller.pendingCount, 0);
  });

  test('删除当前曲之前一首：pending 不变，当前曲下标前移后待播段仍紧接其后', () async {
    final r0 = _song('R0');
    final cur = _song('cur');
    final r1 = _song('R1');
    final a = _song('A');
    final b = _song('B');
    await controller.playSong(cur, queue: [r0, cur, r1]);
    await settle();
    await controller.insertNext(a);
    await controller.insertNext(b);
    expect(_names(controller.queue), ['R0', 'cur', 'A', 'B', 'R1']);
    expect(controller.pendingCount, 2);

    await controller.removeAtQueueIndex(0); // 删 R0
    expect(_names(controller.queue), ['cur', 'A', 'B', 'R1']);
    expect(controller.currentIndex, 0);
    expect(controller.pendingCount, 2);
    expect(handler.lastQueueSongs, controller.queue.map((s) => s.hash).toList());
    expect(handler.lastQueueIndex, 0);

    await playNext();
    expect(controller.currentSong?.hash, a.hash);
    await playNext();
    expect(controller.currentSong?.hash, b.hash);
  });

  test('删除待播段之后一首：pending 不变，新插入仍追加在旧待播段末尾', () async {
    final cur = _song('cur');
    final r1 = _song('R1');
    final r2 = _song('R2');
    final a = _song('A');
    final b = _song('B');
    final c = _song('C');
    await controller.playSong(cur, queue: [cur, r1, r2]);
    await settle();
    await controller.insertNext(a);
    await controller.insertNext(b);
    expect(_names(controller.queue), ['cur', 'A', 'B', 'R1', 'R2']);
    expect(controller.pendingCount, 2);

    await controller.removeAtQueueIndex(4); // 删 R2
    expect(_names(controller.queue), ['cur', 'A', 'B', 'R1']);
    expect(controller.pendingCount, 2);

    await controller.insertNext(c);
    expect(_names(controller.queue), ['cur', 'A', 'B', 'C', 'R1']);
    expect(controller.pendingCount, 3);
    await playNext();
    expect(controller.currentSong?.hash, a.hash);
    await playNext();
    expect(controller.currentSong?.hash, b.hash);
    await playNext();
    expect(controller.currentSong?.hash, c.hash);
  });

  test('越界下标与当前曲下标均无操作（删当前曲走切歌路径）', () async {
    final cur = _song('cur');
    final a = _song('A');
    await controller.playSong(cur, queue: [cur, a]);
    await settle();
    await controller.insertNext(_song('X'));
    expect(controller.pendingCount, 1);

    await controller.removeAtQueueIndex(-1);
    await controller.removeAtQueueIndex(99);
    expect(controller.pendingCount, 1);
    expect(controller.queue.length, 3);

    // 当前曲不能从队列里摘掉（会让 currentSong 脱离队列、系统 queueIndex 错位）。
    await controller.removeAtQueueIndex(controller.currentIndex);
    expect(controller.queue.length, 3);
    expect(_names(controller.queue), ['cur', 'X', 'A']);
    expect(controller.currentIndex, 0);
    expect(controller.pendingCount, 1);
  });

  test('随机模式下删除非当前项保留待播段，且消费过的待播曲本轮不再重复', () async {
    controller.playbackMode = PlaybackMode.shuffle;
    final cur = _song('cur');
    final rest = [_song('R1'), _song('R2'), _song('R3'), _song('R4')];
    await controller.playSong(cur, queue: [cur, ...rest]);
    await settle();
    await controller.insertNext(_song('A'));
    await controller.insertNext(_song('B'));
    await controller.removeAtQueueIndex(6); // 删 R4（待播段之后）
    expect(controller.pendingCount, 2);

    await playNext(); // A
    expect(controller.currentSong?.hash, 'hash_A');
    await playNext(); // B
    expect(controller.currentSong?.hash, 'hash_B');
    expect(controller.pendingCount, 0);

    final seen = <String>[];
    for (var i = 0; i < rest.length - 1; i++) {
      await playNext();
      seen.add(controller.currentSong!.hash);
    }
    expect(seen.toSet(), {...rest.take(3).map((s) => s.hash)});
  });
}
