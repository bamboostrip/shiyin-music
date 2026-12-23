// 「下一首播放」连续插入的 FIFO 顺序（上游 49be2202 的 pending 语义）：
// - 连续单曲/多选批量「下一首播放」按先后顺序紧跟当前曲播放（不再后进先出）；
// - 重复添加已在队列里的歌（去重移动）不破坏待播段边界；
// - 用户跳到待播段之外 / replaceQueue 后待播段归零，后续插入不越界；
// - 随机模式下待播段仍 FIFO，且同轮不重复；
// - 自然完播进入下一首时消费待播段首项。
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

  void emitProcessingState(ProcessingState state) {
    _processingStateController.add(state);
  }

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
  final List<String> loadedHashes = [];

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
  }) async {
    loadedHashes.add(song.hash);
  }

  @override
  Future<void> setSongQueue({
    required List<Song> queueSongs,
    required int queueIndex,
    Song? currentSong,
  }) async {}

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
  late _MockMusicApi api;
  late PlayerController controller;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    fakeAudioPlayer = _FakeAudioPlayer();
    handler = _RecordingAudioHandler(fakeAudioPlayer);
    api = _MockMusicApi();
    controller = PlayerController(api, handler);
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

  test('连续 insertNext(A) 再 insertNext(B)：FIFO，[cur,A,B]，next 依次 A、B', () async {
    final cur = _song('cur');
    final a = _song('A');
    final b = _song('B');
    await controller.playSong(cur, queue: [cur]);
    await settle();

    expect(await controller.insertNext(a), isTrue);
    expect(await controller.insertNext(b), isTrue);
    expect(_names(controller.queue), ['cur', 'A', 'B']);
    expect(controller.pendingCount, 2);

    // peek 不消费
    expect(controller.nextSong(peek: true)?.hash, a.hash);
    expect(controller.pendingCount, 2);

    await controller.next();
    await settle();
    expect(controller.currentSong?.hash, a.hash);
    expect(controller.pendingCount, 1);
    expect(controller.nextSong(peek: true)?.hash, b.hash);

    await controller.next();
    await settle();
    expect(controller.currentSong?.hash, b.hash);
    expect(controller.pendingCount, 0);
  });

  test('多选批量 addSongsToQueue([A,B]) 再 addSongsToQueue([C,D])：A,B,C,D 保序', () async {
    final cur = _song('cur');
    await controller.playSong(cur, queue: [cur]);
    await settle();

    expect(await controller.addSongsToQueue([_song('A'), _song('B')]), 2);
    expect(await controller.addSongsToQueue([_song('C'), _song('D')]), 2);

    expect(_names(controller.queue), ['cur', 'A', 'B', 'C', 'D']);
    expect(controller.pendingCount, 4);

    final played = <String>[];
    for (var i = 0; i < 4; i++) {
      await controller.next();
      await settle();
      played.add(controller.currentSong!.hash.replaceFirst('hash_', ''));
    }
    expect(played, ['A', 'B', 'C', 'D']);
    expect(controller.pendingCount, 0);
  });

  test('重复添加已在队列里的歌（去重移动位置）后待播段边界仍正确', () async {
    // 1) 移除点位于当前曲之前：当前下标前移，待播段仍紧接当前曲。
    final cur = _song('cur');
    final r0 = _song('R0');
    final a = _song('A');
    final b = _song('B');
    final r1 = _song('R1');
    await controller.playSong(cur, queue: [r0, cur, r1]);
    await settle();
    expect(controller.currentIndex, 1);

    await controller.insertNext(a);
    await controller.insertNext(b);
    expect(_names(controller.queue), ['R0', 'cur', 'A', 'B', 'R1']);
    expect(controller.pendingCount, 2);

    // 重复添加 R0（在当前曲之前）：移到待播段末尾。
    expect(await controller.addSongsToQueue([r0]), 1);
    expect(_names(controller.queue), ['cur', 'A', 'B', 'R0', 'R1']);
    expect(controller.pendingCount, 3);

    await controller.next();
    await settle();
    expect(controller.currentSong?.hash, a.hash);
    await controller.next();
    await settle();
    expect(controller.currentSong?.hash, b.hash);
    await controller.next();
    await settle();
    expect(controller.currentSong?.hash, r0.hash);
    expect(controller.pendingCount, 0);

    // 2) 移除点位于待播段内：待播段缩短后新曲追加到剩余待播段末尾。
    final cur2 = _song('cur2');
    final x = _song('X');
    final y = _song('Y');
    final z = _song('Z');
    await controller.playSong(cur2, queue: [cur2]);
    await settle();
    await controller.insertNext(x);
    await controller.insertNext(y);
    expect(_names(controller.queue), ['cur2', 'X', 'Y']);
    expect(controller.pendingCount, 2);

    // 再次「下一首播放 X」：从待播段移除 X，追加到剩余待播段（Y）之后。
    expect(await controller.insertNext(x), isTrue);
    expect(_names(controller.queue), ['cur2', 'Y', 'X']);
    expect(controller.pendingCount, 2);

    await controller.next();
    await settle();
    expect(controller.currentSong?.hash, y.hash);
    await controller.next();
    await settle();
    expect(controller.currentSong?.hash, x.hash);

    // 3) 待播段之后/之外追加不受影响
    await controller.playSong(cur2, queue: [cur2, z]);
    await settle();
    await controller.insertNext(x);
    await controller.next();
    await settle();
    expect(controller.currentSong?.hash, x.hash);
    expect(controller.nextSong()?.hash, z.hash);
  });

  test('用户跳到待播段之外 / replaceQueue 后待播段归零，后续插入不越界', () async {
    final cur = _song('cur');
    final r1 = _song('R1');
    final r2 = _song('R2');
    await controller.playSong(cur, queue: [cur, r1, r2]);
    await settle();
    await controller.insertNext(_song('A'));
    await controller.insertNext(_song('B'));
    expect(_names(controller.queue), ['cur', 'A', 'B', 'R1', 'R2']);
    expect(controller.pendingCount, 2);

    // 手动播待播段之外的 R1：待播段清零。
    await controller.playSong(r1, queue: controller.queue);
    await settle();
    expect(controller.currentIndex, 3);
    expect(controller.pendingCount, 0);

    // 后续插入回到当前曲之后（不是旧待播段之后），不越界。
    await controller.insertNext(_song('C'));
    expect(_names(controller.queue), ['cur', 'A', 'B', 'R1', 'C', 'R2']);
    expect(controller.pendingCount, 1);

    // replaceQueue 归零。
    await controller.playSong(cur, queue: [cur, r1]);
    await settle();
    await controller.insertNext(_song('A'));
    expect(controller.pendingCount, 1);
    await controller.replaceQueue([cur, r1]);
    expect(controller.pendingCount, 0);
    await controller.insertNext(_song('D'));
    expect(_names(controller.queue), ['cur', 'D', 'R1']);
    expect(controller.pendingCount, 1);
  });

  test('随机模式下待播段仍 FIFO，且本轮剩余曲目不重复', () async {
    controller.playbackMode = PlaybackMode.shuffle;
    final cur = _song('cur');
    final rest = [_song('R1'), _song('R2'), _song('R3'), _song('R4')];
    await controller.playSong(cur, queue: [cur, ...rest]);
    await settle();

    final a = _song('A');
    final b = _song('B');
    expect(await controller.insertNext(a), isTrue);
    expect(await controller.insertNext(b), isTrue);
    expect(_names(controller.queue), ['cur', 'A', 'B', 'R1', 'R2', 'R3', 'R4']);
    expect(controller.pendingCount, 2);

    await controller.next();
    await settle();
    expect(controller.currentSong?.hash, a.hash);
    await controller.next();
    await settle();
    expect(controller.currentSong?.hash, b.hash);
    expect(controller.pendingCount, 0);

    // 待播消费完后继续随机：本轮剩余 R1..R4 各出现一次，不重复 A/B。
    final seen = <String>[];
    for (var i = 0; i < rest.length; i++) {
      await controller.next();
      await settle();
      seen.add(controller.currentSong!.hash);
    }
    expect(seen.toSet(), rest.map((s) => s.hash).toSet());
    expect(seen, isNot(contains(a.hash)));
    expect(seen, isNot(contains(b.hash)));
    expect(seen.toSet().length, seen.length);
  });

  test('自动完播进入下一首时消费待播项', () async {
    final cur = _song('cur');
    final r1 = _song('R1');
    final a = _song('A');
    final b = _song('B');
    await controller.playSong(cur, queue: [cur, r1]);
    await settle();
    await controller.insertNext(a);
    await controller.insertNext(b);
    expect(_names(controller.queue), ['cur', 'A', 'B', 'R1']);
    expect(controller.pendingCount, 2);
    handler.loadedHashes.clear();

    fakeAudioPlayer.emitProcessingState(ProcessingState.completed);
    await settle();
    expect(controller.currentSong?.hash, a.hash);
    expect(controller.pendingCount, 1);
    expect(handler.loadedHashes, contains(a.hash));

    fakeAudioPlayer.emitProcessingState(ProcessingState.ready);
    await settle();
    fakeAudioPlayer.emitProcessingState(ProcessingState.completed);
    await settle();
    expect(controller.currentSong?.hash, b.hash);
    expect(controller.pendingCount, 0);
    expect(handler.loadedHashes, contains(b.hash));
  });
}
