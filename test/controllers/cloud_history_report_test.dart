// 云端播放记录同步：设置开关持久化 + 起播即上传概念版云端历史 + CSCC 播放事件上报。
//
// 覆盖：
// - 开关默认关、切换、SharedPreferences 持久化与新实例恢复；
// - 起播即报一次 /youth/playhistory/upload（op=1）：暂停恢复/自动续播/重试不重复，
//   显式重新点播、单曲循环、曲末点播放重播各再记一次；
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
import 'package:shiyin_music/services/network_monitor.dart';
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
  /// 非 null 时下一次 play() 等它完成才回执（模拟 Android play(Result) 慢回执）。
  Completer<void>? playConfirmGate;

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
    if (!engine.playing) {
      engine.playing = true;
      engine.emit();
    }
    final gate = playConfirmGate;
    if (gate != null) {
      playConfirmGate = null;
      _playBlockers.add(gate);
      await gate.future;
    }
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

class _HistoryUploadCall {
  const _HistoryUploadCall({
    required this.mixSongId,
    required this.operatedAt,
    required this.playCount,
    required this.operation,
  });

  final String mixSongId;
  final int? operatedAt;
  final int playCount;
  final int operation;

  @override
  String toString() =>
      '_HistoryUploadCall(mixSongId=$mixSongId, operatedAt=$operatedAt, '
      'pc=$playCount, op=$operation)';
}

class _SpyMusicApi extends _MockMusicApi {
  final List<_ReportCall> reportCalls = <_ReportCall>[];
  final List<_HistoryUploadCall> uploadHistoryCalls = <_HistoryUploadCall>[];
  Object? reportError;
  Object? uploadHistoryError;
  bool accepted = true;
  bool uploadHistoryAccepted = true;
  String? emptyUrlSongId;

  @override
  Future<PlayUrl> songUrl(
    Song song, {
    AudioQuality quality = AudioQuality.standard,
    bool hashOnly = false,
  }) async {
    if (song.id == emptyUrlSongId) {
      return PlayUrl(url: '', hash: song.hash);
    }
    return super.songUrl(song, quality: quality, hashOnly: hashOnly);
  }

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

  @override
  Future<YouthPlayHistoryUploadResult> uploadYouthPlayHistory({
    required String mixSongId,
    int? operatedAt,
    int playCount = 1,
    int operation = 1,
  }) async {
    uploadHistoryCalls.add(
      _HistoryUploadCall(
        mixSongId: mixSongId,
        operatedAt: operatedAt,
        playCount: playCount,
        operation: operation,
      ),
    );
    final error = uploadHistoryError;
    if (error != null) throw error;
    return YouthPlayHistoryUploadResult(
      accepted: uploadHistoryAccepted,
      errorMessage: uploadHistoryAccepted ? null : 'rejected',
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
      expect(api.uploadHistoryCalls, isEmpty);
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

    test('起播即上传一次云端历史；暂停恢复不重复，切歌上传新曲', () async {
      var now = DateTime(2026, 1, 1, 12);
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => now,
      );
      await service.setEnabled(true);

      await service.onPlaybackStarted(_kugouSong('101'));
      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 1);
      expect(api.uploadHistoryCalls.single.mixSongId, '101');
      expect(api.uploadHistoryCalls.single.operatedAt, now.millisecondsSinceEpoch ~/ 1000);
      expect(api.uploadHistoryCalls.single.playCount, 1);
      expect(api.uploadHistoryCalls.single.operation, 1);

      // 暂停后恢复：CSCC 重新 start，但同一首歌的云端历史不重复上传。
      now = now.add(const Duration(seconds: 5));
      await service.onPlaybackEnded(state: '暂停');
      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 1);
      expect(api.reportCalls.map((c) => c.event), <String>['start', 'end', 'start']);

      // 切歌：新歌立即上传一次。
      now = now.add(const Duration(seconds: 3));
      await service.onPlaybackStarted(_kugouSong('202'));
      await service.waitForPendingReports();
      expect(
        api.uploadHistoryCalls.map((c) => c.mixSongId),
        <String>['101', '202'],
      );
      expect(api.uploadHistoryCalls.last.operatedAt, now.millisecondsSinceEpoch ~/ 1000);
    });

    test('云端历史上传异常或被拒绝时仅日志、不重试、不影响 CSCC', () async {
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await service.setEnabled(true);

      api.uploadHistoryError = Exception('gateway 502');
      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 1);
      expect(api.reportCalls.map((c) => c.event), <String>['start']);

      api.uploadHistoryError = null;
      api.uploadHistoryAccepted = false;
      await service.onPlaybackStarted(_kugouSong('202'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 2);
      expect(api.reportCalls.map((c) => '${c.event}:${c.mixSongId}'), <String>[
        'start:101',
        'end:101',
        'start:202',
      ]);
    });

    test('切换账号后同一首歌可再次上传云端历史', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'shiyin_token': 'tok-A',
      });
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await service.setEnabled(true);

      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 1);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('shiyin_token', 'tok-B');
      await service.onPlaybackEnded();
      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.map((c) => c.mixSongId), <String>[
        '101',
        '101',
      ]);
    });

    test('开启新一轮起播后同一首歌可再次上传；同轮双触发仍只上传一次', () async {
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await service.setEnabled(true);

      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 1);

      // 同一轮起播内的暂停恢复：不开启新一轮，不重复上传。
      await service.onPlaybackEnded(state: '暂停');
      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 1);

      // 新一轮起播（单曲循环 / 曲末重播 / 显式重新点播）：同一首歌再记一次，
      // 状态回调与 playSong 成功钩子双触发也只上传一次。
      service.beginPlaybackOccurrence();
      await service.onPlaybackStarted(_kugouSong('101'));
      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.map((c) => c.mixSongId), <String>[
        '101',
        '101',
      ]);
    });

    test('上一轮上报仍在排队时开启新一轮，重播上传不会丢', () async {
      final api = _SpyMusicApi();
      final gate = Completer<bool>();
      var loginChecks = 0;
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () {
          loginChecks++;
          return loginChecks == 1 ? gate.future : Future<bool>.value(true);
        },
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await service.setEnabled(true);

      // 上一轮起播的上报任务卡在登录态读取上（模拟队列繁忙）。
      final firstStart = service.onPlaybackStarted(_kugouSong('101'));
      await Future<void>.delayed(Duration.zero);
      // 此时开启新一轮起播：门控重置必须排在旧任务之后。
      service.beginPlaybackOccurrence();
      gate.complete(true);
      await firstStart;
      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();

      expect(
        api.uploadHistoryCalls.map((c) => c.mixSongId),
        <String>['101', '101'],
        reason: '新一轮重置排在旧任务之后，上一轮不能吃掉新一轮的上传标记',
      );
    });

    test('同一账号刷新 token 不重置上传门控；切换 userId 才重置', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'shiyin_token': 'tok-1',
        'shiyin_user_id': 'user-A',
      });
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await service.setEnabled(true);

      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 1);

      // 同账号刷新 token：仍是同一账号，暂停恢复不重复上传。
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('shiyin_token', 'tok-2');
      await service.onPlaybackEnded(state: '暂停');
      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 1, reason: 'token 轮换不代表切号');

      // 真正切到另一个账号：门控重置，同一首歌可再上传一次。
      await prefs.setString('shiyin_user_id', 'user-B');
      await prefs.setString('shiyin_token', 'tok-3');
      await service.onPlaybackEnded(state: '暂停');
      await service.onPlaybackStarted(_kugouSong('101'));
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.map((c) => c.mixSongId), <String>[
        '101',
        '101',
      ]);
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
      expect(api.uploadHistoryCalls, isEmpty);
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
      expect(api.uploadHistoryCalls.map((c) => c.mixSongId), <String>['123456']);
      expect(api.uploadHistoryCalls.single.operation, 1);

      now = now.add(const Duration(seconds: 7));
      await controller.togglePlay();
      await settle();
      await service.waitForPendingReports();

      expect(controller.isPlaying, isFalse);
      expect(api.uploadHistoryCalls.length, 1, reason: '暂停恢复不重复上传');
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

    test('显式重新点播同一首歌会再记一次云端历史', () async {
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => DateTime(2026, 1, 1, 12),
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
      expect(api.uploadHistoryCalls.length, 1);

      await controller.playSong(song, queue: [song]);
      await settle();
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.map((c) => c.mixSongId), <String>[
        '123456',
        '123456',
      ]);
    });

    test('重试 / 自动续播（isRetry）不重复上传同一轮起播的云端历史', () async {
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => DateTime(2026, 1, 1, 12),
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
      expect(api.uploadHistoryCalls.length, 1);

      await controller.togglePlay();
      await settle();
      await controller.playSong(song, queue: [song], isRetry: true);
      await settle();
      await service.waitForPendingReports();

      expect(controller.isPlaying, isTrue);
      expect(
        api.uploadHistoryCalls.length,
        1,
        reason: 'isRetry 属于同一轮起播（重试/自动续播），不得重复记账',
      );
      expect(api.reportCalls.map((c) => '${c.event}:${c.mixSongId}'), <String>[
        'start:123456',
        'end:123456',
        'start:123456',
      ]);
    });

    test('断网中断后的自动续播不重复上传云端历史', () async {
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await service.setEnabled(true);
      final controller = PlayerController(
        api,
        handler,
        playbackReportService: service,
      );
      addTearDown(() {
        NetworkMonitor.instance.probeOverride = null;
        controller.dispose();
      });
      final song = _kugouSong('123456');

      await controller.playSong(song, queue: [song]);
      await settle();
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 1);

      // 播放中断（断流）：控制器暂停并武装出隧道续播。
      engine.errorCtrl.add(
        PlayerException(1, 'ffmpeg: tcp: Connection timed out', 0),
      );
      await settle();
      expect(controller.errorMessage, '播放中断，请稍后重试');
      expect(controller.isNetworkRecoveryArmed, isTrue);

      // 出隧道 → watchdog 以 isRetry 重走 playSong 从断点续播同一首。
      NetworkMonitor.instance.probeOverride = (_) async => true;
      await controller.probeNetworkRecoveryForTest();
      await settle();
      await service.waitForPendingReports();

      expect(controller.isPlaying, isTrue, reason: '自动续播应恢复出声');
      expect(
        api.uploadHistoryCalls.length,
        1,
        reason: '同一轮收听的自动续播不得重复记账',
      );
    });

    test('单曲循环的每一遍重播都记一次云端历史', () async {
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await service.setEnabled(true);
      final controller = PlayerController(
        api,
        handler,
        playbackReportService: service,
      );
      addTearDown(controller.dispose);
      controller.playbackMode = PlaybackMode.singleLoop;
      final song = _kugouSong('123456');

      await controller.playSong(song, queue: [song]);
      await settle();
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.length, 1);

      engine.setState(ProcessingState.completed);
      await settle();
      await service.waitForPendingReports();

      expect(controller.isPlaying, isTrue, reason: '单曲循环应自动重播本曲');
      expect(api.uploadHistoryCalls.map((c) => c.mixSongId), <String>[
        '123456',
        '123456',
      ]);
    });

    test('曲末点播放重播同一首歌会再记一次云端历史', () async {
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => DateTime(2026, 1, 1, 12),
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
      expect(api.uploadHistoryCalls.length, 1);

      // 睡眠定时「播完这首再停」让本曲停在 completed 而不自动切歌/重播。
      controller.setSleepTimer(Duration.zero, finishCurrentSong: true);
      // 睡眠定时是 1s 周期计时器：轮询等标记落地，避免固定等待受负载抖动。
      for (var i = 0; i < 40 && !controller.isSleepFinishCurrentSong; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(controller.isSleepFinishCurrentSong, isTrue, reason: '前置：睡眠定时已生效');
      engine.setState(ProcessingState.completed);
      await settle();
      await service.waitForPendingReports();
      expect(controller.isPlaying, isFalse);
      expect(api.uploadHistoryCalls.length, 1, reason: '前置：本轮只上传一次');

      // 曲末点播放：pause → seek(0) → play（不走 playSong），仍是全新一遍。
      await controller.togglePlay();
      await settle();
      await service.waitForPendingReports();

      expect(engine.playing, isTrue, reason: '前置：曲末点播放应真实起播');
      expect(api.uploadHistoryCalls.map((c) => c.mixSongId), <String>[
        '123456',
        '123456',
      ]);
      expect(api.reportCalls.map((c) => c.event), <String>[
        'start',
        'end',
        'start',
      ]);
    });

    test('新歌加载失败后手动恢复旧音源，不把失败曲目冒充上传', () async {
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await service.setEnabled(true);
      final controller = PlayerController(
        api,
        handler,
        playbackReportService: service,
      );
      addTearDown(controller.dispose);
      final songA = _kugouSong('101');
      final songB = _kugouSong('202');

      await controller.playSong(songA, queue: [songA]);
      await settle();
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.map((c) => c.mixSongId), <String>['101']);

      // 点播新歌 B：地址解析为空 → 确定性无音源，不自动重试。
      api.emptyUrlSongId = songB.id;
      await controller.playSong(songB, queue: [songB]);
      await settle();
      await service.waitForPendingReports();
      expect(controller.currentSong?.id, songB.id);
      expect(controller.errorMessage, isNotNull);
      expect(
        api.uploadHistoryCalls.length,
        1,
        reason: '从未成功起播的 B 不得上传云端历史',
      );

      // 此时引擎里仍是上一首 A 的已加载音源；用户按播放会恢复旧音频。
      // 状态回调里的 currentSong 已是 B，但不得把 B 记成已播放。
      await controller.togglePlay();
      await settle();
      await service.waitForPendingReports();
      expect(engine.playing, isTrue);
      expect(
        api.uploadHistoryCalls.map((c) => c.mixSongId),
        <String>['101'],
        reason: '状态回调只维护 CSCC 会话，不上传云历史',
      );
    });

    test('确认返回前已切到新歌：旧歌迟到的起播确认不补传、不打断新歌会话', () async {
      final api = _SpyMusicApi();
      final service = PlaybackReportService(
        api: api,
        isLoggedIn: () => true,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await service.setEnabled(true);
      final controller = PlayerController(
        api,
        handler,
        playbackReportService: service,
      );
      addTearDown(controller.dispose);
      final songA = _kugouSong('101');
      final songB = _kugouSong('202');

      await controller.playSong(songA, queue: [songA, songB]);
      await settle();
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.map((c) => c.mixSongId), <String>['101']);

      // 重新点播 A，但让引擎的 play() 回执挂起（A 的回执晚于切歌返回）。
      final aConfirmGate = Completer<void>();
      handler.playConfirmGate = aConfirmGate;
      final pendingReplayA = controller.playSong(songA, queue: [songA, songB]);
      await settle();
      expect(handler.playConfirmGate, isNull, reason: '前置：A 的 play 回执已被挂起');

      // 回执返回前用户切到 B：B 正常起播并完成本轮的云端历史与 CSCC start。
      await controller.playSong(songB, queue: [songA, songB]);
      await settle();
      await service.waitForPendingReports();
      expect(api.uploadHistoryCalls.map((c) => c.mixSongId), <String>['101', '202']);
      expect(service.activeMixSongId, '202');

      // A 的迟到回执返回：不得补传 A，也不得结束 B 的 CSCC 会话。
      aConfirmGate.complete();
      await pendingReplayA;
      await settle();
      await service.waitForPendingReports();
      expect(
        api.uploadHistoryCalls.map((c) => c.mixSongId),
        <String>['101', '202'],
        reason: '已切走的旧歌迟到确认不得当作新一轮起播补传',
      );
      expect(service.activeMixSongId, '202');
      expect(api.reportCalls.map((c) => '${c.event}:${c.mixSongId}'), <String>[
        'start:101',
        'end:101',
        'start:202',
      ]);
      expect(controller.currentSong?.id, songB.id);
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
      expect(api.uploadHistoryCalls.length, 1);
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
