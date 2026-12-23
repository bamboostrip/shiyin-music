// 系统媒体 PLAY 必须经 attachTransportControls.onPlay 由控制器闸门裁决，
// MusicAudioHandler.play() 不得自己直调 audioPlayer.play() 绕过断连保护。
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';

class _CountingPlayer extends Fake implements AudioPlayer {
  int playCalls = 0;
  int pauseCalls = 0;

  @override
  Stream<PlaybackEvent> get playbackEventStream =>
      const Stream<PlaybackEvent>.empty();

  @override
  Future<void> play() async {
    playCalls++;
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
  }

  @override
  ProcessingState get processingState => ProcessingState.ready;

  @override
  Duration? get duration => const Duration(seconds: 100);

  @override
  Duration get position => Duration.zero;

  @override
  Future<void> dispose() async {}
}

void main() {
  test('系统媒体无参 play() 只转发 _onPlay，不绕过控制器直启引擎', () async {
    final engine = _CountingPlayer();
    final handler = MusicAudioHandler(player: engine);
    addTearDown(handler.close);
    var onPlayCalls = 0;
    handler.attachTransportControls(
      onNext: () async {},
      onPrevious: () async {},
      onPlay: () async {
        onPlayCalls++;
      },
    );

    // audio_service 的 MediaSession PLAY 走无参 play()（userInitiated 默认 true）。
    await handler.play();

    expect(onPlayCalls, 1);
    expect(engine.playCalls, 0, reason: 'handler 不得跳过闸门直接出声');
  });

  test('未挂载 onPlay 时系统 play() 亦不放行（fail-closed）', () async {
    final engine = _CountingPlayer();
    final handler = MusicAudioHandler(player: engine);
    addTearDown(handler.close);

    await handler.play();
    expect(engine.playCalls, 0);
  });

  test('控制器内部 play(userInitiated: false) 仍正常驱动引擎', () async {
    final engine = _CountingPlayer();
    final handler = MusicAudioHandler(player: engine);
    addTearDown(handler.close);

    await handler.play(userInitiated: false);
    expect(engine.playCalls, 1);
  });
}
