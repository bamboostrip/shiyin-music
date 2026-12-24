// 音质策略 P2（上游 `4b09b59e`）：
// - 列表循环起播后预取下一首播放地址，切歌命中预热缓存（一次性、不重复解析）；
// - 随机/单曲循环/下一首本地已有缓存时不预取；
// - 预取失败静默忽略，不影响当前播放；
// - 自适应降档后预缓存按实际取到的档位落键，避免缓存错位。
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/download_service.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';
import 'package:shiyin_music/services/network_monitor.dart';
import 'package:shiyin_music/services/playback_quality_status.dart';
import 'package:shiyin_music/services/playback_stats_service.dart';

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
    _errorController.close();
    _androidAudioSessionIdController.close();
  }
}

class _RecordingAudioHandler extends Fake implements MusicAudioHandler {
  _RecordingAudioHandler(this._audioPlayer);

  final AudioPlayer _audioPlayer;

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

class _PrefetchMusicApi extends Fake implements MusicApi {
  final List<({Song song, AudioQuality quality})> requests = [];
  final Set<String> throwFor = {};
  final Map<String, Completer<void>> gateFor = {};

  @override
  Future<PlayUrl> songUrl(
    Song song, {
    AudioQuality quality = AudioQuality.standard,
    bool hashOnly = false,
  }) async {
    requests.add((song: song, quality: quality));
    final gate = gateFor.remove(song.hash);
    if (gate != null) await gate.future;
    if (throwFor.contains(song.hash)) {
      throw Exception('network down');
    }
    return PlayUrl(
      url: 'https://example.com/${song.hash}_${quality.apiValue}.mp3',
      hash: song.hash,
    );
  }

  @override
  Future<List<LyricLine>> lyrics(Song song) async => const [];
}

class _NoopDownloadService extends Fake implements DownloadService {}

class _NoopApi extends Fake implements MusicApi {}

class _SpyDownloadController extends DownloadController {
  _SpyDownloadController() : super(_NoopDownloadService(), _NoopApi());

  final Map<String, String> localFiles = {};
  final List<({Song song, AudioQuality quality})> cacheRequests = [];

  @override
  String? localPathFor(Song song, AudioQuality quality) =>
      localFiles[song.hash];

  @override
  Future<void> cacheForPlayback(
    Song song,
    AudioQuality quality,
    String url,
  ) async {
    cacheRequests.add((song: song, quality: quality));
  }
}

Song _song(String name) =>
    Song(id: 'id_$name', title: '歌曲$name', artist: '歌手', hash: 'hash_$name');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeAudioPlayer fakeAudioPlayer;
  late _RecordingAudioHandler handler;
  late _PrefetchMusicApi api;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    PlaybackQualityStatus.instance.reset();
    NetworkMonitor.instance.debugSetResults(const []);
    fakeAudioPlayer = _FakeAudioPlayer();
    handler = _RecordingAudioHandler(fakeAudioPlayer);
    api = _PrefetchMusicApi();
  });

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> disposeController(PlayerController controller) async {
    await settle();
    controller.dispose();
    fakeAudioPlayer.disposeStreams();
  }

  group('下一首地址预取', () {
    test('列表循环起播预取下一首，切歌命中预热地址且不重复解析', () async {
      final controller = PlayerController(api, handler);
      await controller.startupRestored;

      final a = _song('A');
      final b = _song('B');
      await controller.playSong(a, queue: [a, b]);
      await settle();

      // 当前曲 A 解析 + 预取下一首 B。
      expect(api.requests.map((r) => r.song.hash), ['hash_A', 'hash_B']);
      expect(api.requests.last.quality, AudioQuality.high);
      var stats = await PlaybackStatsService().getStats();
      expect(stats.prefetchAttempts, 1);
      expect(stats.prefetchHits, 0);

      api.requests.clear();
      await controller.next();
      await settle();

      // B 命中预热地址，不再解析 B；起播后预取回绕到 A。
      expect(api.requests.where((r) => r.song.hash == 'hash_B'), isEmpty);
      expect(api.requests.where((r) => r.song.hash == 'hash_A'), hasLength(1));
      stats = await PlaybackStatsService().getStats();
      expect(stats.prefetchAttempts, 2);
      expect(stats.prefetchHits, 1);
      await disposeController(controller);
    });

    test('随机播放与单曲循环不预取下一首', () async {
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      final a = _song('A');
      final b = _song('B');

      controller.cyclePlaybackMode(); // playlistLoop -> shuffle
      await controller.playSong(a, queue: [a, b]);
      await settle();
      expect(
        api.requests.where((r) => r.song.hash == 'hash_B'),
        isEmpty,
        reason: '随机模式下一首由洗牌抽取，不能预取',
      );

      api.requests.clear();
      controller.cyclePlaybackMode(); // shuffle -> singleLoop
      await controller.playSong(a, queue: [a, b]);
      await settle();
      expect(
        api.requests.where((r) => r.song.hash == 'hash_B'),
        isEmpty,
        reason: '单曲循环下一首是原地重播，无需预取',
      );

      final stats = await PlaybackStatsService().getStats();
      expect(stats.prefetchAttempts, 0);
      await disposeController(controller);
    });

    test('下一首已有本地缓存时跳过预取请求', () async {
      final spy = _SpyDownloadController();
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      controller.downloadController = spy;

      final a = _song('A');
      final b = _song('B');
      spy.localFiles[b.hash] = 'C:/tmp/b.mp3';
      await controller.playSong(a, queue: [a, b]);
      await settle();

      expect(api.requests.map((r) => r.song.hash), ['hash_A']);
      final stats = await PlaybackStatsService().getStats();
      expect(stats.prefetchAttempts, 1);
      expect(stats.prefetchHits, 0);
      await disposeController(controller);
    });

    test('预取失败静默忽略，不影响当前播放', () async {
      final controller = PlayerController(api, handler);
      await controller.startupRestored;

      final a = _song('A');
      final b = _song('B');
      api.throwFor.add(b.hash);
      await controller.playSong(a, queue: [a, b]);
      await settle();

      expect(controller.currentSong?.hash, a.hash);
      expect(controller.errorMessage, isNull);
      final stats = await PlaybackStatsService().getStats();
      expect(stats.prefetchAttempts, 1);
      expect(stats.prefetchHits, 0);
      await disposeController(controller);
    });

    test('切号时在途预取的旧账号地址不会写回新会话预热缓存', () async {
      final controller = PlayerController(api, handler);
      await controller.startupRestored;

      final a = _song('A');
      final b = _song('B');
      // 让 B 的预取请求挂起，模拟切号瞬间请求仍在途。
      final gate = Completer<void>();
      api.gateFor[b.hash] = gate;

      await controller.playSong(a, queue: [a, b]);
      // 起播 A 解析完成 + B 预取已发起但被 gate 挂起。
      await settle();
      expect(api.requests.map((r) => r.song.hash), ['hash_A', 'hash_B']);

      // 切号：清空预热缓存并递增代次，随后旧账号在途预取才返回。
      controller.resetPersonalFmForAccountSwitch();
      gate.complete();
      await settle();

      api.requests.clear();
      // 切到 B：若旧地址被写回缓存会直接命中（不解析 B、prefetchHits+1）。
      await controller.next();
      await settle();

      expect(
        api.requests.where((r) => r.song.hash == b.hash),
        hasLength(1),
        reason: '旧账号在途预取不得写进新会话缓存，切到 B 必须重新解析',
      );
      final stats = await PlaybackStatsService().getStats();
      expect(stats.prefetchHits, 0, reason: '不得命中旧账号的预热地址');
      await disposeController(controller);
    });

    test('自适应降档后预缓存按实际档位提交，不按设置档位错记', () async {
      NetworkMonitor.instance.debugSetResults([ConnectivityResult.mobile]);
      final spy = _SpyDownloadController();
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      controller.downloadController = spy;
      controller.allowCellularPrecache = true;
      await controller.setAudioQuality(AudioQuality.lossless);
      // 单曲循环不预取下一首，确保这里只观察预缓存路径。
      controller.cyclePlaybackMode();
      controller.cyclePlaybackMode();

      final a = _song('A');
      final b = _song('B');
      await controller.playSong(a, queue: [a, b]);
      await settle();
      controller.duration = const Duration(seconds: 100);
      controller.maybePrecacheNext(const Duration(seconds: 75));
      await settle();

      expect(spy.cacheRequests, hasLength(1));
      expect(spy.cacheRequests.single.song.hash, b.hash);
      expect(spy.cacheRequests.single.quality, AudioQuality.high);
      await disposeController(controller);
    });
  });
}
