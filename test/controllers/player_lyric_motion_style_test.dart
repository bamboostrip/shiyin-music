// 歌词动效样式设置（issue #26）的持久化链路：
//   1. 默认标准样式：无持久化值时保持现有渲染路径；
//   2. 启动恢复：prefs 为 lively/upstream 时 _restoreSettings 后对应恢复，
//      未知/损坏值回退标准样式；
//   3. 落盘 + 通知：set 后写 prefs 并 notifyListeners，同值幂等。
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';
import 'package:shiyin_music/ui/form_factor.dart';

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
  ProcessingState get processingState => ProcessingState.idle;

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

class _FakeAudioHandler extends Fake implements MusicAudioHandler {
  _FakeAudioHandler(this._audioPlayer);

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
  Future<void> loadSong({
    required Song song,
    required String url,
    required List<Song> queueSongs,
    required int queueIndex,
  }) async {}

  @override
  Future<void> seek(Duration position, [dynamic options]) async {}

  @override
  Future<void> play({bool userInitiated = true}) async {}

  @override
  Future<void> pause({bool userInitiated = true}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> close() async {}
}

class _MockMusicApi extends Fake implements MusicApi {}

const _motionStylePrefsKey = 'settings.lyric_motion_style';
const _foliaStageStylePrefsKey = 'settings.folia_stage_style';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LyricMotionStyle 读盘容错', () {
    test('已知值原样解析，未知/空值回退标准样式', () {
      expect(
        LyricMotionStyle.fromStorageValue('lively'),
        LyricMotionStyle.lively,
      );
      expect(
        LyricMotionStyle.fromStorageValue('depth'),
        LyricMotionStyle.depth,
      );
      expect(
        LyricMotionStyle.fromStorageValue('folia'),
        LyricMotionStyle.folia,
      );
      expect(
        LyricMotionStyle.fromStorageValue('standard'),
        LyricMotionStyle.standard,
      );
      expect(
        LyricMotionStyle.fromStorageValue('apple-music'),
        LyricMotionStyle.standard,
      );
      expect(
        LyricMotionStyle.fromStorageValue(null),
        LyricMotionStyle.standard,
      );
    });
  });

  group('PlayerController 歌词动效样式设置', () {
    late _FakeAudioPlayer fakeAudioPlayer;
    late _FakeAudioHandler handler;
    late List<PlayerController> controllers;

    PlayerController buildController() {
      final controller = PlayerController(_MockMusicApi(), handler);
      controllers.add(controller);
      return controller;
    }

    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      debugDesktopFormFactorOverride = false;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      fakeAudioPlayer = _FakeAudioPlayer();
      handler = _FakeAudioHandler(fakeAudioPlayer);
      controllers = <PlayerController>[];
    });

    tearDown(() {
      for (final controller in controllers) {
        controller.dispose();
      }
      fakeAudioPlayer.disposeStreams();
      debugDefaultTargetPlatformOverride = null;
      debugDesktopFormFactorOverride = null;
    });

    test('默认标准样式：无持久化值时不额外开模糊/缩放图层', () async {
      final controller = buildController();
      await settle();

      expect(controller.lyricMotionStyle, LyricMotionStyle.standard);
    });

    test('启动恢复：prefs 为 lively 时恢复为灵动样式', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _motionStylePrefsKey: 'lively',
      });
      final controller = buildController();
      await settle();

      expect(controller.lyricMotionStyle, LyricMotionStyle.lively);
    });

    test('启动恢复：prefs 为 depth 时恢复为景深样式', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _motionStylePrefsKey: 'depth',
      });
      final controller = buildController();
      await settle();

      expect(controller.lyricMotionStyle, LyricMotionStyle.depth);
    });

    test('启动恢复：prefs 为 folia 时保留持久化选择', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _motionStylePrefsKey: 'folia',
      });
      final controller = buildController();
      await settle();

      expect(controller.lyricMotionStyle, LyricMotionStyle.folia);
    });

    test('切换 folia 落盘为独立 storageValue，可切回标准', () async {
      final controller = buildController();
      await settle();

      await controller.setLyricMotionStyle(LyricMotionStyle.folia);
      final prefs = await SharedPreferences.getInstance();
      expect(controller.lyricMotionStyle, LyricMotionStyle.folia);
      expect(prefs.getString(_motionStylePrefsKey), 'folia');

      await controller.setLyricMotionStyle(LyricMotionStyle.standard);
      expect(prefs.getString(_motionStylePrefsKey), 'standard');
    });

    test('损坏的持久化值回退标准样式，不中断其余设置恢复', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _motionStylePrefsKey: 'unknown-style',
      });
      final controller = buildController();
      await settle();

      expect(controller.lyricMotionStyle, LyricMotionStyle.standard);
    });

    test('切换样式落盘并 notifyListeners，同值设置幂等', () async {
      final controller = buildController();
      await settle();

      var notifications = 0;
      controller.addListener(() => notifications++);

      await controller.setLyricMotionStyle(LyricMotionStyle.lively);
      final prefs = await SharedPreferences.getInstance();
      expect(controller.lyricMotionStyle, LyricMotionStyle.lively);
      expect(prefs.getString(_motionStylePrefsKey), 'lively');
      expect(notifications, 1);

      // 重复设置同值：不重复落盘也不重复通知。
      await controller.setLyricMotionStyle(LyricMotionStyle.lively);
      expect(notifications, 1);

      await controller.setLyricMotionStyle(LyricMotionStyle.standard);
      expect(controller.lyricMotionStyle, LyricMotionStyle.standard);
      expect(prefs.getString(_motionStylePrefsKey), 'standard');
      expect(notifications, 2);
    });

    test('Folia 舞台样式：默认绘光，切换 hanabi 落盘并只通知一次', () async {
      final controller = buildController();
      await settle();

      expect(controller.foliaStageStyle, FoliaStageStyle.lumiere);
      var notifications = 0;
      controller.addListener(() => notifications++);

      await controller.setFoliaStageStyle(FoliaStageStyle.hanabi);
      final prefs = await SharedPreferences.getInstance();
      expect(controller.foliaStageStyle, FoliaStageStyle.hanabi);
      expect(prefs.getString(_foliaStageStylePrefsKey), 'hanabi');
      expect(notifications, 1);

      await controller.setFoliaStageStyle(FoliaStageStyle.hanabi);
      expect(notifications, 1);

      // 与 lyricMotionStyle 相互独立：切回标准不会覆盖已选舞台样式。
      await controller.setLyricMotionStyle(LyricMotionStyle.folia);
      await controller.setLyricMotionStyle(LyricMotionStyle.standard);
      expect(controller.foliaStageStyle, FoliaStageStyle.hanabi);
      expect(prefs.getString(_foliaStageStylePrefsKey), 'hanabi');
    });

    test('Folia 舞台样式：启动恢复已知 id，未知 id 回退绘光', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _foliaStageStylePrefsKey: 'nebbia',
      });
      final restored = buildController();
      await settle();
      expect(restored.foliaStageStyle, FoliaStageStyle.nebbia);

      SharedPreferences.setMockInitialValues(<String, Object>{
        _foliaStageStylePrefsKey: 'not-a-style',
      });
      final corrupted = buildController();
      await settle();
      expect(corrupted.foliaStageStyle, FoliaStageStyle.lumiere);
    });
  });
}
