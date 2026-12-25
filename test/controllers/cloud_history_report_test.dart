// 云端播放记录同步：设置开关持久化 + CSCC 播放事件上报（start / end）。
//
// 覆盖：
// - 开关默认关、切换、SharedPreferences 持久化与新实例恢复；
// - CSCC start/end 去重、end 非负累计时长与默认 state=完整播放；
// - 切歌先 end 旧歌再 start 新歌；关闭/未登录不上报；
// - 上报异常 / accepted=false 仅日志不重试、不影响播放流程；
// - PlayerController 起播成功、暂停、切歌、退出（dispose）钩子。
//
// 播放器装置（_Engine/_FakeAudioPlayer/_EngineAudioHandler/_MockMusicApi/settle）
// 拷贝自 play_confirm_timeout_test.dart。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';
import 'package:shiyin_music/services/playback_report_service.dart';

class _Engine {
  bool playing = false;
  ProcessingState state = ProcessingState.idle;
  final stateCtrl = StreamController<PlayerState>.broadcast();
  final processingCtrl = StreamController<ProcessingState>.broadcast();
  final positionCtrl = StreamController<Duration>.broadcast();
  final durationCtrl = StreamController<Duration?>.broadcast();
  final errorCtrl = StreamController<PlayerException>.broadcast();

  void emit() {
    processingCtrl.add(state);
    stateCtrl.add(PlayerState(playing, state));
  }

  void setState(ProcessingState s) {
    state = s;
    emit();
  }

  Future<void> dispose() async {
    await stateCtrl.close();
    await processingCtrl.close();
    await positionCtrl.close();
    await durationCtrl.close();
    await errorCtrl.close();
  }
}

class _FakeAudioPlayer extends Fake implements AudioPlayer {
  _FakeAudioPlayer(this.engine);

  final _Engine engine;

  @override
  Stream<Duration> get positionStream => engine.positionCtrl.stream;

  @override
  Stream<Duration?> get durationStream => engine.durationCtrl.stream;

  @override
  Stream<PlayerState> get playerStateStream => engine.stateCtrl.stream;

  @override
  Stream<ProcessingState> get processingStateStream =>
      engine.processingCtrl.stream;

  @override
  Stream<PlayerException> get errorStream => engine.errorCtrl.stream;

  @override
  Stream<int?> get androidAudioSessionIdStream => const Stream.empty();

  @override
  double get volume => 1.0;

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Duration get position => Duration.zero;

  @override
  bool get playing => engine.playing;

  @override
  ProcessingState get processingState => engine.state;

  @override
  int? get androidAudioSessionId => null;
}

class _EngineAudioHandler extends Fake implements MusicAudioHandler {
  _EngineAudioHandler(this.engine, this.player);

  final _Engine engine;
  final _FakeAudioPlayer player;

  final List<Completer<void>> _playBlockers = <Completer<void>>[];

  @override
  AudioPlayer get audioPlayer => player;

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
  Future<void> seek(Duration position, [dynamic options]) async {
    if (engine.state != ProcessingState.ready) {
      engine.setState(ProcessingState.ready);
    }
  }

  @override
  Future<void> loadSong({
    required Song song,
    required String url,
    required List<Song> queueSongs,
    required int queueIndex,
  }) async {
    engine.setState(ProcessingState.loading);
    engine.setState(ProcessingState.ready);
  }

  void releaseAllBlocked() {
    for (final blocker in _playBlockers) {
      if (!blocker.isCompleted) blocker.complete();
    }
  }

  @override
  Future<void> play({bool userInitiated = true}) async {
    if (engine.playing) return;
    engine.playing = true;
    engine.emit();
  }

  @override
  Future<void> pause({bool userInitiated = true}) async {
    if (!engine.playing) return;
    engine.playing = false;
    engine.emit();
  }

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
    return PlayUrl(
      url: 'https://example.com/${song.hash}.mp3',
      hash: song.hash,
    );
  }

  @override
  Future<List<LyricLine>> lyrics(Song song) async => const [];
}

class _ReportCall {
  const _ReportCall({
    required this.event,
    required this.mixSongId,
    this.durationMs,
    this.state,
  });

  final String event;
  final String mixSongId;
  final int? durationMs;
  final String? state;

  @override
  String toString() =>
      '_ReportCall($event, mixSongId=$mixSongId, durationMs=$durationMs, state=$state)';
}

class _SpyMusicApi extends _MockMusicApi {
  final List<_ReportCall> reportCalls = <_ReportCall>[];
  Object? reportError;
  bool accepted = true;

  @override
  Future<CsccListenReportResult> reportListenEvent({
    required String event,
    required String mixSongId,
    int? durationMs,
    String? state,
  }) async {
    reportCalls.add(
      _ReportCall(
        event: event,
        mixSongId: mixSongId,
        durationMs: durationMs,
        state: state,
      ),
    );
    final error = reportError;
    if (error != null) throw error;
    return CsccListenReportResult(
      accepted: accepted,
      message: accepted ? null : 'rejected',
    );
  }
}

Future<void> settle([int rounds = 30]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Song _kugouSong(String mixSongId, {String? title}) => Song(
  id: mixSongId,
  title: title ?? '歌曲$mixSongId',
  artist: '歌手',
  hash: 'hash_$mixSongId',
  albumAudioId: mixSongId,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Engine engine;
  late _EngineAudioHandler handler;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    engine = _Engine();
    handler = _EngineAudioHandler(engine, _FakeAudioPlayer(engine));
  });

  tearDown(() async {
    handler.releaseAllBlocked();
    await settle();
    await engine.dispose();
  });

  group('同步播放记录开关', () {
    test('默认关闭；切换后持久化，新实例可恢复', () async {
      final service = PlaybackReportService();
      await service.loadEnabled();
      expect(service.enabled, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(PlaybackReportService.syncSettingKey), isNull);

      var notified = 0;
      service.addListener(() => notified++);
      await service.setEnabled(true);
      expect(service.enabled, isTrue);
      expect(notified, 1);
      expect(prefs.getBool(PlaybackReportService.syncSettingKey), isTrue);

      // 同值幂等：不再写盘/通知。
      await service.setEnabled(true);
      expect(notified, 1);

      final restored = PlaybackReportService();
      await restored.loadEnabled();
      expect(restored.enabled, isTrue);

      await restored.setEnabled(false);
      expect(restored.enabled, isFalse);
      expect(prefs.getBool(PlaybackReportService.syncSettingKey), isFalse);

      final restoredAgain = PlaybackReportService();
      await restoredAgain.loadEnabled();
      expect(restoredAgain.enabled, isFalse);
    });

    test('已持久化为开启时 loadEnabled 恢复为开', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PlaybackReportService.syncSettingKey: true,
      });
      final service = PlaybackReportService();
      await service.loadEnabled();
      expect(service.enabled, isTrue);
    });
  });

  group('mixSongId 资格判定', () {
    test('酷狗源 + 数字 albumAudioId → 解析为字符串 id', () {
      final song = Song(
        id: '999',
        title: 'T',
        artist: 'A',
        hash: 'h',
        albumAudioId: '123456',
      );
      expect(PlaybackReportService.mixSongIdOf(song), '123456');
    });

    test('albumAudioId 缺省时回退 song.id', () {
      final song = Song(id: '777', title: 'T', artist: 'A', hash: 'h');
      expect(PlaybackReportService.mixSongIdOf(song), '777');
    });

    test('网易源 / 本地源 / 云盘 / 非数字 id 不上报', () {
      expect(
        PlaybackReportService.mixSongIdOf(
          Song(
            id: '123',
            title: 'T',
            artist: 'A',
            hash: 'ne_1',
            source: SongSource.removed,
          ),
        ),
        isNull,
      );
      expect(
        PlaybackReportService.mixSongIdOf(
          Song(
            id: '/storage/a.mp3',
            title: 'T',
            artist: 'A',
            hash: '/storage/a.mp3',
            source: SongSource.local,
          ),
        ),
        isNull,
      );
      expect(
        PlaybackReportService.mixSongIdOf(
          Song(
            id: '321',
            title: 'T',
            artist: 'A',
            hash: 'h',
            isCloudDrive: true,
          ),
        ),
        isNull,
      );
      expect(
        PlaybackReportService.mixSongIdOf(
          Song(id: 'ABCDEF1234', title: 'T', artist: 'A', hash: 'ABCDEF1234'),
        ),
        isNull,
      );
    });
  });

  group('PlaybackReportService 上报语义', () {
    test('同一会话 start 只报一次，end 只报一次且带非负累计时长与默认 state', () async {
      var now = DateTime(2026, 1, 1, 12);
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => now,
      );
      await service.setEnabled(true);
      final song = _kugouSong('101');

      await service.onPlaybackStarted(song);
      // 引擎状态与起播成功钩子双触发：同一会话只记一次 start。
      await service.onPlaybackStarted(song);
      await service.waitForPendingReports();
      expect(api.reportCalls.map((c) => c.event), <String>['start']);
      expect(api.reportCalls.single.mixSongId, '101');
      expect(service.activeMixSongId, '101');

      now = now.add(const Duration(seconds: 5));
      await service.onPlaybackEnded();
      await service.onPlaybackEnded();
      await service.waitForPendingReports();

      expect(api.reportCalls.length, 2);
      expect(api.reportCalls[0].event, 'start');
      expect(api.reportCalls[1].event, 'end');
      expect(api.reportCalls[1].mixSongId, '101');
      expect(api.reportCalls[1].durationMs, 5000);
      expect(api.reportCalls[1].state, '完整播放');
      expect(service.activeMixSongId, isNull);
    });

    test('时钟回拨时 end durationMs 仍为非负 0', () async {
      var now = DateTime(2026, 1, 1, 12, 0, 10);
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => now,
      );
      await service.setEnabled(true);
      await service.onPlaybackStarted(_kugouSong('101'));
      now = DateTime(2026, 1, 1, 12);
      await service.onPlaybackEnded(state: '暂停');
      await service.waitForPendingReports();
      expect(api.reportCalls.last.event, 'end');
      expect(api.reportCalls.last.durationMs, 0);
      expect(api.reportCalls.last.state, '暂停');
    });

    test('切歌时先 end 旧歌再 start 新歌', () async {
      var now = DateTime(2026, 1, 1, 12);
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => now,
      );
      await service.setEnabled(true);

      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      now = now.add(const Duration(seconds: 3));
      await service.onPlaybackStarted(_kugouSong('202'));
      await service.onPlaybackStarted(_kugouSong('202'));
      await service.waitForPendingReports();

      expect(api.reportCalls.map((c) => '${c.event}:${c.mixSongId}'), <String>[
        'start:101',
        'end:101',
        'start:202',
      ]);
      expect(api.reportCalls[1].durationMs, 3000);
      expect(api.reportCalls[1].state, '完整播放');

      now = now.add(const Duration(seconds: 2));
      await service.onPlaybackEnded();
      await service.waitForPendingReports();
      expect(api.reportCalls.last.event, 'end');
      expect(api.reportCalls.last.mixSongId, '202');
      expect(api.reportCalls.last.durationMs, 2000);
    });

    test('开关关闭或未登录时不上报', () async {
      final api = _SpyMusicApi();
      final disabled = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await disabled.onPlaybackStarted(_kugouSong('101'));
      await disabled.onPlaybackEnded();
      await disabled.waitForPendingReports();
      expect(api.reportCalls, isEmpty);

      final loggedOut = PlaybackReportService(
        api: api,
        isLoggedIn: () => false,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await loggedOut.setEnabled(true);
      await loggedOut.onPlaybackStarted(_kugouSong('101'));
      await loggedOut.onPlaybackEnded();
      await loggedOut.waitForPendingReports();
      expect(api.reportCalls, isEmpty);
      expect(loggedOut.activeMixSongId, isNull);
    });

    test('默认 prefs 登录判定：有 token/sessionId 上报，无凭据与登出后不上报', () async {
      // 有 token：不注入 isLoggedIn，走默认 prefs 分支。
      SharedPreferences.setMockInitialValues(<String, Object>{
        'shiyin_token': 'tok',
      });
      final api = _SpyMusicApi();
      var now = DateTime(2026, 1, 1, 12);
      final service = PlaybackReportService(api: api, clock: () => now);
      await service.setEnabled(true);

      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.reportCalls.map((c) => c.event), <String>['start']);
      expect(api.reportCalls.single.mixSongId, '101');
      expect(service.activeMixSongId, '101');

      // 登出：AuthController 会清除 token/sessionId，之后 end / 新 start 都不再上报。
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('shiyin_token');
      now = now.add(const Duration(seconds: 4));
      await service.onPlaybackEnded();
      await service.waitForPendingReports();
      expect(api.reportCalls.length, 1);
      expect(service.activeMixSongId, isNull);

      await service.onPlaybackStarted(_kugouSong('202'));
      await service.waitForPendingReports();
      expect(api.reportCalls.length, 1);

      // 仅有 sessionId（扫码登录无 token）也视为已登录（对齐 LoginSession.isValid）。
      SharedPreferences.setMockInitialValues(<String, Object>{
        'shiyin_session_id': 'sid',
      });
      final sessionApi = _SpyMusicApi();
      final sessionService = PlaybackReportService(
        api: sessionApi,
        clock: () => now,
      );
      await sessionService.setEnabled(true);
      await sessionService.onPlaybackStarted(_kugouSong('303'));
      await sessionService.waitForPendingReports();
      expect(sessionApi.reportCalls.map((c) => c.event), <String>['start']);
      expect(sessionApi.reportCalls.single.mixSongId, '303');

      // 无 token / sessionId：默认 prefs 分支不上报，也不保留会话。
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final emptyApi = _SpyMusicApi();
      final loggedOutService = PlaybackReportService(
        api: emptyApi,
        clock: () => now,
      );
      await loggedOutService.setEnabled(true);
      await loggedOutService.onPlaybackStarted(_kugouSong('404'));
      await loggedOutService.onPlaybackEnded();
      await loggedOutService.waitForPendingReports();
      expect(emptyApi.reportCalls, isEmpty);
      expect(loggedOutService.activeMixSongId, isNull);
    });

    test('上报异常与 accepted=false 仅日志、不重试、不抛出', () async {
      var now = DateTime(2026, 1, 1, 12);
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => now,
      );
      await service.setEnabled(true);

      api.reportError = Exception('CSCC 502');
      await service.onPlaybackStarted(_kugouSong('101'));
      now = now.add(const Duration(seconds: 1));
      await service.onPlaybackEnded();
      await service.waitForPendingReports();
      expect(api.reportCalls.map((c) => c.event), <String>['start', 'end']);
      await settle();
      expect(api.reportCalls.length, 2);

      api.reportError = null;
      api.accepted = false;
      await service.onPlaybackStarted(_kugouSong('202'));
      await service.onPlaybackEnded();
      await service.waitForPendingReports();
      expect(api.reportCalls.length, 4);
      expect(service.activeMixSongId, isNull);
    });
  });

  group('PlayerController 播放钩子', () {
    test('默认关闭：起播成功不上报', () async {
      final api = _SpyMusicApi();
      final service = PlaybackReportService(api: api, isLoggedIn: () => true);
      final controller = PlayerController(
        api,
        handler,
        playbackReportService: service,
      );
      addTearDown(controller.dispose);

      await controller.playSong(
        _kugouSong('123456'),
        queue: [_kugouSong('123456')],
      );
      await settle();
      await service.waitForPendingReports();

      expect(controller.cloudHistorySyncEnabled, isFalse);
      expect(api.reportCalls, isEmpty);
    });

    test('开启且已登录：起播上报 start，暂停上报 end，恢复再报 start', () async {
      var now = DateTime(2026, 1, 1, 12);
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => now,
      );
      await service.setEnabled(true);
      final controller = PlayerController(
        api,
        handler,
        playbackReportService: service,
      );
      addTearDown(controller.dispose);
      final song = _kugouSong('123456');

      await controller.playSong(song, queue: [song]);
      await settle();
      await service.waitForPendingReports();
      expect(controller.cloudHistorySyncEnabled, isTrue);
      expect(controller.isPlaying, isTrue);
      expect(api.reportCalls.map((c) => c.event), <String>['start']);
      expect(api.reportCalls.single.mixSongId, '123456');

      now = now.add(const Duration(seconds: 7));
      await controller.togglePlay();
      await settle();
      await service.waitForPendingReports();

      expect(controller.isPlaying, isFalse);
      final ends = api.reportCalls.where((c) => c.event == 'end').toList();
      expect(ends.length, 1);
      expect(ends.single.mixSongId, '123456');
      expect(ends.single.durationMs, 7000);
      expect(ends.single.state, '完整播放');

      await controller.togglePlay();
      await settle();
      await service.waitForPendingReports();
      expect(api.reportCalls.map((c) => '${c.event}:${c.mixSongId}'), <String>[
        'start:123456',
        'end:123456',
        'start:123456',
      ]);
    });

    test('切歌：先 end 旧歌再 start 新歌', () async {
      var now = DateTime(2026, 1, 1, 12);
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => now,
      );
      await service.setEnabled(true);
      final controller = PlayerController(
        api,
        handler,
        playbackReportService: service,
      );
      addTearDown(controller.dispose);
      final songA = _kugouSong('101', title: 'A');
      final songB = _kugouSong('202', title: 'B');

      await controller.playSong(songA, queue: [songA, songB]);
      await settle();
      await service.waitForPendingReports();

      now = now.add(const Duration(seconds: 4));
      await controller.playSong(songB, queue: [songA, songB]);
      await settle();
      await service.waitForPendingReports();

      expect(api.reportCalls.map((c) => '${c.event}:${c.mixSongId}'), <String>[
        'start:101',
        'end:101',
        'start:202',
      ]);
      expect(api.reportCalls[1].durationMs, 4000);
      expect(api.reportCalls[1].state, '完整播放');
    });

    test('上报异常不影响播放（无 errorMessage，正常在播，不重试）', () async {
      final api = _SpyMusicApi()..reportError = Exception('CSCC 4xx');
      final service = PlaybackReportService(api: api, isLoggedIn: () => true);
      await service.setEnabled(true);
      final controller = PlayerController(
        api,
        handler,
        playbackReportService: service,
      );
      addTearDown(controller.dispose);
      final song = _kugouSong('123456');

      await controller.playSong(song, queue: [song]);
      await settle();
      await service.waitForPendingReports();
      await settle();

      expect(controller.isPlaying, isTrue);
      expect(controller.currentSong?.hash, song.hash);
      expect(controller.errorMessage, isNull);
      expect(api.reportCalls.where((c) => c.event == 'start').length, 1);
      expect(api.reportCalls.length, 1);
    });

    test('退出（dispose）时上报 end 一次并带累计时长', () async {
      var now = DateTime(2026, 1, 1, 12);
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => now,
      );
      await service.setEnabled(true);
      final controller = PlayerController(
        api,
        handler,
        playbackReportService: service,
      );
      final song = _kugouSong('123456');

      await controller.playSong(song, queue: [song]);
      await settle();
      await service.waitForPendingReports();
      expect(api.reportCalls.map((c) => c.event), <String>['start']);

      now = now.add(const Duration(seconds: 9));
      controller.dispose();
      await settle();
      await service.waitForPendingReports();

      final ends = api.reportCalls.where((c) => c.event == 'end').toList();
      expect(ends.length, 1);
      expect(ends.single.mixSongId, '123456');
      expect(ends.single.durationMs, 9000);
      expect(ends.single.state, '完整播放');
    });
  });
}
