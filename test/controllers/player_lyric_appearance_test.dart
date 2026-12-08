// 歌词样式设置（issue #42）的持久化链路：
//   1. 默认 = 标准档（900/700 / 左对齐 / 行距系数 1.0）；
//   2. 读盘：单键 `字重|对齐|行距` 解析，任一段损坏只回落该段；
//   3. 落盘 + 通知：set 后写 prefs 并 notifyListeners，同值幂等。
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show FontWeight;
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

const _appearancePrefsKey = 'settings.lyric_appearance';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LyricAppearance 读盘容错', () {
    test('默认 = 标准字重 / 左对齐 / 标准行距', () {
      const appearance = LyricAppearance.defaults;
      expect(appearance.fontWeight, LyricFontWeight.standard);
      expect(appearance.alignment, LyricTextAlignment.left);
      expect(appearance.lineSpacing, LyricLineSpacing.standard);
      // 默认档为统一的 900/700（沿用移动端主歌词原值）。
      expect(appearance.fontWeight.active, FontWeight.w900);
      expect(appearance.fontWeight.inactive, FontWeight.w700);
    });

    test('编码/解码往返', () {
      const appearance = LyricAppearance(
        fontWeight: LyricFontWeight.lightest,
        alignment: LyricTextAlignment.right,
        lineSpacing: LyricLineSpacing.loose,
      );
      expect(appearance.encode(), 'lightest|right|loose');
      expect(LyricAppearance.decode(appearance.encode()), appearance);
    });

    test('空值/脏值逐段回落默认', () {
      expect(LyricAppearance.decode(null), LyricAppearance.defaults);
      expect(LyricAppearance.decode(''), LyricAppearance.defaults);
      // 只有字重合法：对齐/行距回落。
      final partial = LyricAppearance.decode('lighter');
      expect(partial.fontWeight, LyricFontWeight.lighter);
      expect(partial.alignment, LyricTextAlignment.left);
      expect(partial.lineSpacing, LyricLineSpacing.standard);
      // 三段全脏：整份回落默认，不抛异常。
      expect(
        LyricAppearance.decode('nope|nope|nope'),
        LyricAppearance.defaults,
      );
    });

    test('行距按倍数缩放各列表的基准行距', () {
      final standard = LyricAppearance.defaults.scaleLineGap(20);
      final loose = const LyricAppearance(
        lineSpacing: LyricLineSpacing.loose,
      ).scaleLineGap(20);
      final compact = const LyricAppearance(
        lineSpacing: LyricLineSpacing.compact,
      ).scaleLineGap(20);
      expect(standard, 20);
      expect(loose, greaterThan(standard));
      expect(compact, lessThan(standard));
    });
  });

  group('PlayerController 歌词样式设置', () {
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

    test('无持久化值时为默认外观', () async {
      final controller = buildController();
      await settle();

      expect(controller.lyricAppearance, LyricAppearance.defaults);
    });

    test('启动恢复：读回字重/对齐/行距', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _appearancePrefsKey: 'lighter|center|loose',
      });
      final controller = buildController();
      await settle();

      expect(controller.lyricAppearance.fontWeight, LyricFontWeight.lighter);
      expect(controller.lyricAppearance.alignment, LyricTextAlignment.center);
      expect(controller.lyricAppearance.lineSpacing, LyricLineSpacing.loose);
    });

    test('损坏的持久化值回落默认，不中断其余设置恢复', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _appearancePrefsKey: '%%%',
      });
      final controller = buildController();
      await settle();

      expect(controller.lyricAppearance, LyricAppearance.defaults);
    });

    test('切换外观落盘并 notifyListeners，同值设置幂等', () async {
      final controller = buildController();
      await settle();

      var notifications = 0;
      controller.addListener(() => notifications++);

      const target = LyricAppearance(
        fontWeight: LyricFontWeight.lighter,
        alignment: LyricTextAlignment.center,
        lineSpacing: LyricLineSpacing.loose,
      );
      await controller.setLyricAppearance(target);
      final prefs = await SharedPreferences.getInstance();
      expect(controller.lyricAppearance, target);
      expect(prefs.getString(_appearancePrefsKey), 'lighter|center|loose');
      expect(notifications, 1);

      // 同值：不重复落盘也不重复通知。
      await controller.setLyricAppearance(target);
      expect(notifications, 1);
    });
  });
}
