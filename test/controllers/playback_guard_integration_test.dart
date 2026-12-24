import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
// 门控 prefs 需要替换 platform interface 的 mock store（传递依赖，仅测试构造）。
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/audio_route_monitor.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';
import 'package:shiyin_music/services/playback_guard.dart';

/// P0 音频断连/外放闸门集成回归：验证 [PlaybackGuard] 接入控制器后的
/// 系统媒体入口、SCO-only 疑似外放、持久化挂起与延迟恢复复查。
class _FakeAudioPlayer extends Fake implements AudioPlayer {
  final _positionController = StreamController<Duration>.broadcast();
  final _playerStateController = StreamController<PlayerState>.broadcast();
  final _processingStateController =
      StreamController<ProcessingState>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();
  final _errorController = StreamController<PlayerException>.broadcast();
  final _androidAudioSessionIdController =
      StreamController<int?>.broadcast();

  bool _playing = false;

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
  Duration? get duration => const Duration(seconds: 200);

  @override
  bool get playing => _playing;

  @override
  ProcessingState get processingState => ProcessingState.ready;

  @override
  int? get androidAudioSessionId => null;

  void emitPlaying(bool playing) {
    _playing = playing;
    _playerStateController.add(PlayerState(playing, ProcessingState.ready));
  }

  void disposeStreams() {
    _positionController.close();
    _playerStateController.close();
    _processingStateController.close();
    _durationController.close();
    _errorController.close();
    _androidAudioSessionIdController.close();
  }
}

class _RecordingAudioHandler extends Fake implements MusicAudioHandler {
  _RecordingAudioHandler(this._audioPlayer);

  final _FakeAudioPlayer _audioPlayer;
  int playCallCount = 0;
  int pauseCallCount = 0;

  /// 截获 attachTransportControls 的系统媒体入口回调。
  void Function()? onPlay;
  void Function()? onPause;
  Future<void> Function()? onNext;
  Future<void> Function()? onPrevious;

  @override
  AudioPlayer get audioPlayer => _audioPlayer;

  @override
  void attachTransportControls({
    required Future<void> Function() onNext,
    required Future<void> Function() onPrevious,
    void Function()? onPlay,
    void Function()? onPause,
  }) {
    this.onNext = onNext;
    this.onPrevious = onPrevious;
    this.onPlay = onPlay;
    this.onPause = onPause;
  }

  @override
  void detachTransportControls() {
    onPlay = null;
    onPause = null;
    onNext = null;
    onPrevious = null;
  }

  @override
  void attachVoiceSearch({
    required Future<void> Function(String query) onVoiceSearch,
  }) {}

  @override
  void detachVoiceSearch() {}

  @override
  Future<void> loadSong({
    required Song song,
    required String url,
    required List<Song> queueSongs,
    required int queueIndex,
  }) async {}

  @override
  Future<void> play({bool userInitiated = true}) async {
    playCallCount++;
    _audioPlayer.emitPlaying(true);
  }

  @override
  Future<void> pause({bool userInitiated = true}) async {
    pauseCallCount++;
    _audioPlayer.emitPlaying(false);
  }

  @override
  Future<void> stop() async {
    _audioPlayer.emitPlaying(false);
  }

  @override
  Future<void> seek(Duration position, [dynamic options]) async {}

  @override
  Future<void> close() async {}
}

class _MockMusicApi extends Fake implements MusicApi {
  /// 非空时模拟地址解析挂起，便于在加载期间注入焦点事件。
  Completer<PlayUrl>? urlGate;

  @override
  Future<PlayUrl> songUrl(
    Song song, {
    AudioQuality quality = AudioQuality.standard,
    bool hashOnly = false,
  }) async {
    if (urlGate != null) return urlGate!.future;
    return PlayUrl(url: 'https://example.com/${song.hash}.mp3', hash: song.hash);
  }

  @override
  Future<List<LyricLine>> lyrics(Song song) async => const [];
}

/// 可控的 prefs 平台门：让 _restoreSettings 停在首次读取前，
/// 复现冷启动「系统媒体/深链早于设置恢复」的竞态。
class _GatedPrefsStore extends SharedPreferencesStorePlatform {
  _GatedPrefsStore(this._gate, Map<String, Object> values)
    : _values = Map<String, Object>.of(values);

  final Completer<void> _gate;
  final Map<String, Object> _values;
  bool _released = false;

  Future<void> _maybeWait() async {
    if (_released) return;
    _released = true;
    await _gate.future;
  }

  @override
  Future<bool> clear() async {
    _values.clear();
    return true;
  }

  @override
  Future<Map<String, Object>> getAll() async {
    await _maybeWait();
    return Map<String, Object>.of(_values);
  }

  @override
  Future<bool> remove(String key) async {
    _values.remove(key);
    return true;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    _values[key] = value;
    return true;
  }

  static void install(Completer<void> gate, Map<String, Object> values) {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefixed = <String, Object>{
      for (final entry in values.entries) 'flutter.${entry.key}': entry.value,
    };
    SharedPreferencesStorePlatform.instance = _GatedPrefsStore(gate, prefixed);
  }
}

Song _song(int index) => Song(
  id: 'song_$index',
  title: '歌曲$index',
  artist: '歌手$index',
  hash: 'hash_$index',
  duration: const Duration(seconds: 200),
);

AudioRouteChange _abandoned() => const AudioRouteChange(
  snapshot: AudioRouteSnapshot.unknown(),
  reason: AudioRouteChangeReason.abandoned,
);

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

  void finish() {
    controller.dispose();
    fakeAudioPlayer.disposeStreams();
  }

  Future<void> startPlaying(WidgetTester tester) async {
    controller.queue = [_song(1), _song(2)];
    await controller.playSong(_song(1));
    await tester.pump();
    expect(controller.isPlaying, isTrue, reason: '前置：应已开始播放');
  }

  testWidgets('断连挂起态：系统媒体 onPlay 与 systemMedia 不放行，只有 userTap 放行',
      (tester) async {
    await startPlaying(tester);
    controller.handleRouteChange(_abandoned());
    await tester.pump();
    expect(controller.isPlaying, isFalse);
    handler.playCallCount = 0;

    // 通知栏/锁屏/耳机键 PLAY 经 attachTransportControls.onPlay 进入：
    // 必须是 systemMedia 语义，不能解掉断连挂起。
    handler.onPlay?.call();
    await tester.pump();
    expect(handler.playCallCount, 0, reason: '系统媒体 PLAY 不得外放');
    expect(controller.isPlaying, isFalse);

    await controller.togglePlayWithOrigin(PlayOrigin.systemMedia);
    await tester.pump();
    expect(handler.playCallCount, 0, reason: 'systemMedia 不得放行');

    await controller.playSongWithOrigin(
      PlayOrigin.externalLink,
      _song(1),
      userInitiated: false,
    );
    await tester.pump();
    expect(handler.playCallCount, 0, reason: 'externalLink 不得放行');

    // App 内用户显式点播放是唯一出口。
    await controller.togglePlay();
    await tester.pump();
    expect(handler.playCallCount, 1, reason: 'userTap 应放行');
    expect(controller.isPlaying, isTrue);

    finish();
  });

  testWidgets('系统媒体 onPause 记录用户暂停，5 秒窗口内断连仍可覆盖', (tester) async {
    await startPlaying(tester);
    // 系统下发暂停：handler 先回调 onPause，再由引擎停止播放。
    handler.onPause?.call();
    await handler.pause();
    await tester.pump();
    expect(controller.isPlaying, isFalse);

    // 紧随其后的真实断连（MIUI 转发 pause 先到）必须覆盖用户暂停。
    controller.handleRouteChange(_abandoned());
    await tester.pump();
    handler.playCallCount = 0;
    handler.onPlay?.call();
    await tester.pump();
    expect(handler.playCallCount, 0, reason: '断连覆盖后媒体键 PLAY 仍被拦');

    finish();
  });

  testWidgets('SCO-only 疑似外放态：非用户来源被拦，userTap 放行', (tester) async {
    await startPlaying(tester);
    // 只连通话蓝牙（HFP/SCO），媒体输出必然落到手机扬声器。
    controller.testRouteSnapshot = AudioRouteSnapshot.fromDevices({
      AudioDevice(
        id: 'sco_1',
        name: 'Car HFP',
        // ignore: experimental_member_use
        type: AudioDeviceType.bluetoothSco,
        isInput: true,
        isOutput: true,
      ),
    });
    addTearDown(() => controller.testRouteSnapshot = null);

    handler.playCallCount = 0;
    await controller.togglePlay(); // 用户暂停
    await tester.pump();
    expect(controller.isPlaying, isFalse);
    handler.playCallCount = 0;

    await controller.togglePlayWithOrigin(PlayOrigin.systemMedia);
    await tester.pump();
    expect(handler.playCallCount, 0, reason: 'SCO-only 下 systemMedia 应被 deny');

    await controller.playSongWithOrigin(
      PlayOrigin.automatic,
      _song(1),
      userInitiated: false,
    );
    await tester.pump();
    expect(handler.playCallCount, 0, reason: 'SCO-only 下 automatic 应被 deny');

    await controller.togglePlay();
    await tester.pump();
    expect(handler.playCallCount, 1, reason: 'SCO-only 下 userTap 仍应放行');

    finish();
  });

  testWidgets('paused_by_disconnect 持久化：新控制器恢复挂起并禁止自动/系统起播',
      (tester) async {
    await startPlaying(tester);
    controller.handleRouteChange(_abandoned());
    await tester.pump();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('playback.paused_by_disconnect'), isTrue);

    finish(); // 旧控制器写入已完成

    // 模拟杀进程重启：新控制器从磁盘读回挂起态。
    fakeAudioPlayer = _FakeAudioPlayer();
    handler = _RecordingAudioHandler(fakeAudioPlayer);
    controller = PlayerController(_MockMusicApi(), handler);
    await tester.pump();
    await controller.startupRestored;

    controller.queue = [_song(1)];
    handler.playCallCount = 0;
    await controller.playSongWithOrigin(
      PlayOrigin.automatic,
      _song(1),
      userInitiated: false,
    );
    await tester.pump();
    expect(handler.playCallCount, 0, reason: '恢复的断连挂起必须拦住自动播放');

    handler.onPlay?.call();
    await tester.pump();
    expect(handler.playCallCount, 0, reason: '恢复的断连挂起必须拦住系统媒体');

    await controller.togglePlay();
    await tester.pump();
    expect(handler.playCallCount, 1, reason: '用户显式播放应解除持久化挂起');
    final cleared = await SharedPreferences.getInstance();
    expect(cleared.getBool('playback.paused_by_disconnect'), isFalse);

    finish();
  });

  testWidgets('自动恢复延迟窗口内关闭开关即不恢复', (tester) async {
    await startPlaying(tester);
    await controller.setAutoResumeAfterInterruption(true);
    handler.playCallCount = 0;

    controller.handleInterruptionEvent(
      AudioInterruptionEvent(true, AudioInterruptionType.pause),
    );
    controller.handleInterruptionEvent(
      AudioInterruptionEvent(false, AudioInterruptionType.pause),
    );
    await tester.pump();
    expect(handler.playCallCount, 0);

    // 500ms 延迟窗口内用户关掉自动恢复开关。
    await controller.setAutoResumeAfterInterruption(false);
    await tester.pump(const Duration(milliseconds: 600));

    expect(handler.playCallCount, 0, reason: '到点复查开关为 false 不得恢复');
    expect(controller.isPlaying, isFalse);

    finish();
  });

  // I4 集成回归：_requestPlayback 的前置焦点闩锁不得拦 userTap。
  // 场景是 URL 加载中到达 AUDIOFOCUS_LOSS（permanent），用户点播在加载
  // 完成后才抵达起播闸门；旧闩锁会把这一路判成 blocked（B1 死锁复现）。
  test('URL 加载中到达 permanent 焦点：userTap 仍放行，systemMedia 仍被拒',
      () async {
    api.urlGate = Completer<PlayUrl>();
    controller.queue = [_song(1), _song(2)];
    final pending = controller.playSong(_song(1)); // userTap
    await Future<void>.delayed(Duration.zero); // 让起播停在地址解析

    controller.handleInterruptionEvent(
      AudioInterruptionEvent(true, AudioInterruptionType.unknown),
    );
    api.urlGate!.complete(
      PlayUrl(url: 'https://example.com/hash_1.mp3', hash: 'hash_1'),
    );
    await pending;

    expect(handler.playCallCount, 1, reason: 'permanent 焦点不得拦住 userTap');
    expect(controller.isPlaying, isTrue);

    // 起播成功后必须清掉加载期间才到达的陈旧焦点归因：否则本曲播完的
    // 自动切歌（origin=automatic）会被前置 focusBlocked 拦在曲末。
    handler.playCallCount = 0;
    await controller.nextWithOrigin(PlayOrigin.automatic);
    expect(handler.playCallCount, 1, reason: 'userTap 起播后自动切歌不得被陈旧焦点拦下');
    // transient 的 defer 仍由 _guard.decide 单点裁决（见 playback_guard_test.dart）。

    // 重新注入 permanent 焦点后，非用户来源（systemMedia）仍应被拒。
    controller.handleInterruptionEvent(
      AudioInterruptionEvent(true, AudioInterruptionType.unknown),
    );
    handler.playCallCount = 0;
    await controller.nextWithOrigin(PlayOrigin.systemMedia);
    expect(handler.playCallCount, 0, reason: 'permanent 焦点下非用户来源仍被拒');

    finish();
  });

  // 冷启动过闸竞态：磁盘 paused_by_disconnect=true 时，系统媒体 PLAY /
  // 外部深链早于 _restoreSettings 到达，必须先等 startupRestored 让磁盘
  // 标记进入 _guard.lastPause，否则会放行外放并清掉标记。
  test('启动设置恢复前 systemMedia/externalLink 等待 startupRestored，'
      'paused_by_disconnect 生效', () async {
    final gate = Completer<void>();
    _GatedPrefsStore.install(gate, {'playback.paused_by_disconnect': true});
    controller = PlayerController(api, handler);

    var mediaDone = false;
    var linkDone = false;
    final pendingMedia = controller
        .togglePlayWithOrigin(PlayOrigin.systemMedia)
        .whenComplete(() => mediaDone = true);
    final pendingLink = controller
        .playSongWithOrigin(
          PlayOrigin.externalLink,
          _song(1),
          userInitiated: false,
        )
        .whenComplete(() => linkDone = true);

    // 设置恢复被门控挡住期间，两条外部来源请求都必须停在闸门之前。
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(mediaDone, isFalse, reason: 'systemMedia 应等待 startupRestored');
    expect(linkDone, isFalse, reason: 'externalLink 应等待 startupRestored');
    expect(handler.playCallCount, 0);

    gate.complete();
    await controller.startupRestored.timeout(const Duration(seconds: 5));
    await Future.wait([pendingMedia, pendingLink]);

    expect(handler.playCallCount, 0, reason: '恢复的断连挂起必须拦住外部来源');
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool('playback.paused_by_disconnect'),
      isTrue,
      reason: '磁盘挂起标记不得被外部来源清掉',
    );

    // App 内用户显式点播仍是唯一出口。
    await controller.togglePlay();
    expect(handler.playCallCount, 1, reason: 'userTap 应解除持久化挂起');
    final cleared = await SharedPreferences.getInstance();
    expect(cleared.getBool('playback.paused_by_disconnect'), isFalse);

    finish();
  });
}
