// 车机播放页版式设置（issue #42）的持久化链路：
//   默认沉浸、读盘回落沉浸、set 落盘 + 通知、同值幂等。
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

const _layoutPrefsKey = 'settings.car_player_layout';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CarPlayerLayout 读盘容错', () {
    test('默认沉浸（issue #42 要的就是这套版式）', () {
      expect(CarPlayerLayout.fromStorageValue(null), CarPlayerLayout.immersive);
      expect(
        CarPlayerLayout.fromStorageValue(''),
        CarPlayerLayout.immersive,
      );
      expect(
        CarPlayerLayout.fromStorageValue('nope'),
        CarPlayerLayout.immersive,
      );
    });

    test('已知值原样解析', () {
      expect(
        CarPlayerLayout.fromStorageValue('immersive'),
        CarPlayerLayout.immersive,
      );
      expect(CarPlayerLayout.fromStorageValue('split'), CarPlayerLayout.split);
    });
  });

  group('PlayerController 播放页版式与启动来源设置', () {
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

    test('无持久化值时为沉浸', () async {
      final controller = buildController();
      await settle();

      expect(controller.carPlayerLayout, CarPlayerLayout.immersive);
    });

    test('启动恢复：读回分栏', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _layoutPrefsKey: 'split',
      });
      final controller = buildController();
      await settle();

      expect(controller.carPlayerLayout, CarPlayerLayout.split);
    });

    test('脏值回落沉浸，不中断其余设置恢复', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _layoutPrefsKey: '%%%',
      });
      final controller = buildController();
      await settle();

      expect(controller.carPlayerLayout, CarPlayerLayout.immersive);
    });

    test('切换版式落盘并 notifyListeners，同值设置幂等', () async {
      final controller = buildController();
      await settle();

      var notifications = 0;
      controller.addListener(() => notifications++);

      await controller.setCarPlayerLayout(CarPlayerLayout.split);
      final prefs = await SharedPreferences.getInstance();
      expect(controller.carPlayerLayout, CarPlayerLayout.split);
      expect(prefs.getString(_layoutPrefsKey), 'split');
      expect(notifications, 1);

      await controller.setCarPlayerLayout(CarPlayerLayout.split);
      expect(notifications, 1, reason: '同值不重复通知');
    });

    test('启动播放来源（issue #43）：默认上次播放，设置后落盘并可恢复', () async {
      final first = buildController();
      await settle();
      expect(first.startupPlaySelection, const StartupPlaySelection());

      await first.setStartupPlaySelection(
        const StartupPlaySelection(
          source: StartupPlaySource.rank,
          targetId: '6666',
          targetName: '飙升榜',
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('settings.startup_play_selection'),
        contains('6666'),
      );

      // 第二个实例模拟重启：读盘恢复同一选择。
      final second = buildController();
      await settle();
      expect(
        second.startupPlaySelection,
        const StartupPlaySelection(
          source: StartupPlaySource.rank,
          targetId: '6666',
          targetName: '飙升榜',
        ),
      );
    });

    test('启动播放来源：脏值回退上次播放，不中断其余设置恢复', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settings.startup_play_selection': '{"source":"nope"}',
      });
      final controller = buildController();
      await settle();

      expect(controller.startupPlaySelection, const StartupPlaySelection());
    });
  });
}
