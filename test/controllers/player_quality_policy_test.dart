// 音质策略 P0（上游 83ee73a8）：
// - 默认 320K + 智能音质默认开启；已保存设置仍以持久化值为准；
// - 按曲记忆本会话内上次成功档位，同曲重播跳过降级试探；
// - 用户手动切档清掉当前曲记忆，确保新档位真正尝试；
// - 记录服务端实际档位，识别「请求无损实际 MP3」的假无损。
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/audio_route_monitor.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';
import 'package:shiyin_music/services/network_monitor.dart';
import 'package:shiyin_music/services/playback_quality_status.dart';
import 'package:shiyin_music/services/vip_background_task.dart';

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

class _FakeVipClaim extends Fake implements VipBackgroundTask {
  _FakeVipClaim(this.onClaim);

  final void Function() onClaim;
  int claimCalls = 0;

  @override
  Future<VipClaimResult> claimNow(LoginSession? session) async {
    claimCalls++;
    onClaim();
    return const VipClaimResult(VipClaimStatus.success, '领取成功');
  }
}

class _QualityMusicApi extends Fake implements MusicApi {
  final List<AudioQuality> requested = [];
  final Map<AudioQuality, String> urlFor = {};
  final Map<AudioQuality, int> brFor = {};
  final Set<AudioQuality> throwFor = {};
  bool vipRequired = false;

  @override
  Future<PlayUrl> songUrl(
    Song song, {
    AudioQuality quality = AudioQuality.standard,
    bool hashOnly = false,
  }) async {
    requested.add(quality);
    if (vipRequired) {
      throw const VipRequiredException();
    }
    if (throwFor.contains(quality)) {
      throw Exception('network down');
    }
    final url = urlFor[quality] ?? '';
    // 走真实解析口径：直链后缀推断容器格式、br 字段解析。
    return PlayUrl.fromJson({
      'url': [?url.isEmpty ? null : url],
      'hash': song.hash,
      'br': ?brFor[quality],
    });
  }

  @override
  Future<List<LyricLine>> lyrics(Song song) async => const [];
}

Song _song(String name) =>
    Song(id: 'id_$name', title: '歌曲$name', artist: '歌手', hash: 'hash_$name');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeAudioPlayer fakeAudioPlayer;
  late _RecordingAudioHandler handler;
  late _QualityMusicApi api;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    PlaybackQualityStatus.instance.reset();
    NetworkMonitor.instance.debugSetResults(const []);
    fakeAudioPlayer = _FakeAudioPlayer();
    handler = _RecordingAudioHandler(fakeAudioPlayer);
    api = _QualityMusicApi();
  });

  Future<void> settle() async {
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> disposeController(PlayerController controller) async {
    await settle();
    controller.dispose();
    fakeAudioPlayer.disposeStreams();
  }

  group('默认值与持久化', () {
    test('未保存设置时默认 320K 且智能音质开启', () async {
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      expect(controller.audioQuality, AudioQuality.high);
      expect(controller.smartQualityEnabled, isTrue);
      await disposeController(controller);
    });

    test('已保存音质与开关按持久化恢复，不被新默认值覆盖', () async {
      SharedPreferences.setMockInitialValues({
        'settings.audio_quality': '128',
        'settings.smart_quality_enabled': false,
      });
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      expect(controller.audioQuality, AudioQuality.standard);
      expect(controller.smartQualityEnabled, isFalse);
      await disposeController(controller);
    });
  });

  group('按曲记忆有效档位与假无损识别', () {
    test('首次无损降级到 320K 后同曲重播直接请求 320K，不再试探无损', () async {
      api.urlFor[AudioQuality.high] = 'https://example.com/high.mp3';
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      await controller.setAudioQuality(AudioQuality.lossless);

      final a = _song('A');
      await controller.playSong(a, queue: [a]);
      await settle();
      // 请求无损失败(空地址) → 降级 320K 成功；无码率时由直链推断 MP3。
      expect(api.requested, [AudioQuality.lossless, AudioQuality.high]);
      expect(controller.currentActualQualityLabel, 'MP3');

      // 切到另一首再切回 A：这次 A 直接用记忆档位 high，不再先打无损。
      api.requested.clear();
      final b = _song('B');
      await controller.playSong(b, queue: [a, b]);
      await settle();
      api.requested.clear();
      await controller.playSong(a, queue: [a, b]);
      await settle();
      expect(api.requested, [AudioQuality.high]);
      await disposeController(controller);
    });

    test('用户手动切换档位清掉当前曲记忆并真正请求新档位，假无损可识别', () async {
      api.urlFor[AudioQuality.high] = 'https://example.com/high.mp3';
      final controller = PlayerController(api, handler);
      await controller.startupRestored;

      final a = _song('A');
      await controller.playSong(a, queue: [a]);
      await settle();
      expect(api.requested, [AudioQuality.high], reason: '默认 320K');
      expect(controller.currentActualQualityLabel, '');

      // 用户显式切无损：即使本曲有 high 档记忆也必须真正请求 lossless；
      // 服务端只回 320K mp3 时识别为假无损。
      api.urlFor[AudioQuality.lossless] = 'https://example.com/a.mp3';
      api.brFor[AudioQuality.lossless] = 320;
      api.requested.clear();
      await controller.setAudioQuality(
        AudioQuality.lossless,
        reloadCurrent: true,
      );
      await settle();
      expect(api.requested, [AudioQuality.lossless]);
      expect(controller.currentActualBr, 320);
      expect(controller.currentActualQualityLabel, '320K');
      await disposeController(controller);
    });

    test('服务端返回码率低于请求档位时识别降级', () async {
      api.urlFor[AudioQuality.lossless] = 'https://example.com/a.mp3';
      api.brFor[AudioQuality.lossless] = 320;
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      await controller.setAudioQuality(AudioQuality.lossless);

      final a = _song('A');
      await controller.playSong(a, queue: [a]);
      await settle();
      expect(controller.currentActualBr, 320);
      expect(controller.currentActualQualityLabel, '320K');
      await disposeController(controller);
    });
  });

  group('自适应降档（P1）', () {
    test('移动网络下请求无损自动降为 320K；切回 Wi-Fi 后按无损请求', () async {
      api.urlFor[AudioQuality.high] = 'https://example.com/high.mp3';
      api.urlFor[AudioQuality.lossless] = 'https://example.com/lossless.flac';
      NetworkMonitor.instance.debugSetResults([ConnectivityResult.mobile]);
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      await controller.setAudioQuality(AudioQuality.lossless);

      final a = _song('A');
      await controller.playSong(a, queue: [a]);
      await settle();
      expect(api.requested, [AudioQuality.high], reason: '移动网络下无损封顶 320K');

      // 切回 Wi-Fi：新曲按用户设置请求无损（自适应降档不写入降级记忆）。
      NetworkMonitor.instance.debugSetResults([ConnectivityResult.wifi]);
      api.requested.clear();
      final b = _song('B');
      await controller.playSong(b, queue: [a, b]);
      await settle();
      // 当前曲先解析；随后下一首预取会再请求一次（同档位）。
      expect(api.requested.first, AudioQuality.lossless);
      await disposeController(controller);
    });

    test('蓝牙输出下自动降档，放行「蓝牙也播放无损」后按无损请求', () async {
      api.urlFor[AudioQuality.high] = 'https://example.com/high.mp3';
      api.urlFor[AudioQuality.lossless] = 'https://example.com/lossless.flac';
      NetworkMonitor.instance.debugSetResults([ConnectivityResult.wifi]);
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      controller.testRouteSnapshot = const AudioRouteSnapshot(
        known: true,
        hasExternalOutput: true,
        hasBluetoothOutput: true,
      );
      await controller.setAudioQuality(AudioQuality.lossless);

      final a = _song('A');
      await controller.playSong(a, queue: [a]);
      await settle();
      expect(api.requested, [AudioQuality.high], reason: '蓝牙输出下无损降到 320K');

      await controller.setAllowLosslessOnBluetooth(true);
      api.requested.clear();
      final b = _song('B');
      await controller.playSong(b, queue: [a, b]);
      await settle();
      expect(api.requested.first, AudioQuality.lossless);
      await disposeController(controller);
    });

    test('关闭自适应降档后移动网络也按用户设置请求无损', () async {
      api.urlFor[AudioQuality.lossless] = 'https://example.com/lossless.flac';
      NetworkMonitor.instance.debugSetResults([ConnectivityResult.mobile]);
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      await controller.setAdaptiveQualityEnabled(false);
      await controller.setAudioQuality(AudioQuality.lossless);

      final a = _song('A');
      await controller.playSong(a, queue: [a]);
      await settle();
      expect(api.requested, [AudioQuality.lossless]);
      await disposeController(controller);
    });

    test('VIP 领取重试校验同样遵守自适应降档，不绕过策略请求无损', () async {
      api.urlFor[AudioQuality.high] = 'https://example.com/high.mp3';
      api.urlFor[AudioQuality.lossless] = 'https://example.com/lossless.flac';
      api.vipRequired = true;
      NetworkMonitor.instance.debugSetResults([ConnectivityResult.mobile]);
      final controller = PlayerController(api, handler);
      await controller.startupRestored;
      await controller.setAudioQuality(AudioQuality.lossless);
      final claim = _FakeVipClaim(() => api.vipRequired = false);
      controller.vipClaim = claim;

      final a = _song('A');
      await controller.playSong(a, queue: [a]);
      await settle();

      expect(claim.claimCalls, 1);
      expect(api.requested, isNot(contains(AudioQuality.lossless)));
      expect(api.requested, contains(AudioQuality.high));
      await disposeController(controller);
    });
  });
}
