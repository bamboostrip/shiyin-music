// Windows SMTC 时间轴契约（回归测试）。
//
// 背景：audio_service_win 0.0.3 只上报播放状态，从不上报 SMTC
// TimelineProperties（position / duration / rate）。读时间轴的桌面组件
// （如 DeskBox 音乐小组件）因此只能退回「本地时钟 + 歌词时长」：
// 进度条漂移，歌词里没有时长时进度条整行消失。
//
// pubspec 已要求 audio_service_win >= 0.1.0。本测试通过 mock 平台通道锁定
// 该版本的实际行为：MediaItem 的 duration 与 PlaybackState 的位置必须
// 以 setMetadata / setPlayback 下发，seek、暂停必须立即重发，普通播放
// 推进（1s 内）允许被去重。
import 'package:audio_service_platform_interface/audio_service_platform_interface.dart';
import 'package:audio_service_win/audio_service_win.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('audio_service_win');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  late AudioServiceWin plugin;

  Map<String, Object?> argsOf(MethodCall call) =>
      (call.arguments as Map).cast<String, Object?>();

  SetStateRequest stateAt({
    required Duration position,
    required bool playing,
    DateTime? updateTime,
  }) => SetStateRequest(
    state: PlaybackStateMessage(
      processingState: AudioProcessingStateMessage.ready,
      playing: playing,
      updatePosition: position,
      updateTime: updateTime,
      speed: 1.0,
    ),
  );

  Future<void> sendTrack({
    required String id,
    required Duration duration,
  }) async {
    await plugin.setMediaItem(
      SetMediaItemRequest(
        mediaItem: MediaItemMessage(
          id: id,
          title: '七友',
          artist: '梁汉文',
          album: '十号',
          duration: duration,
        ),
      ),
    );
  }

  setUp(() {
    calls = [];
    plugin = AudioServiceWin();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('MediaItem.duration 随元数据下发（SMTC 总时长的来源）', () async {
    await sendTrack(id: 'track-1', duration: const Duration(minutes: 4, seconds: 17));

    expect(calls, hasLength(1));
    expect(calls.single.method, 'setMetadata');
    final args = argsOf(calls.single);
    expect(args['durationMs'], 257000);
    expect(args['title'], '七友');
  });

  test('播放中下发 position/duration/rate；普通推进去重，seek 立即重发', () async {
    await sendTrack(id: 'track-1', duration: const Duration(minutes: 4, seconds: 17));
    calls.clear();
    final playingUpdateTime = DateTime.now();

    await plugin.setState(
      stateAt(
        position: const Duration(seconds: 100),
        playing: true,
        updateTime: playingUpdateTime,
      ),
    );
    expect(calls, hasLength(1));
    var args = argsOf(calls.single);
    expect(calls.single.method, 'setPlayback');
    expect(args['status'], 0);
    expect(args['durationMs'], 257000);
    expect(args['rate'], 1.0);
    expect(args['positionMs'], inInclusiveRange(100000, 101000));

    // 同一份位置快照重复上报（<1s 容差）不得重复跨通道发送。
    // 复用同一 updateTime：期望值随墙钟推进，不受测试调度延迟影响。
    calls.clear();
    await plugin.setState(
      stateAt(
        position: const Duration(seconds: 100),
        playing: true,
        updateTime: playingUpdateTime,
      ),
    );
    expect(calls, isEmpty);

    // seek（位置跳变 >1s）必须立即重发，否则 SMTC 上进度会漂到曲末。
    await plugin.setState(
      stateAt(
        position: const Duration(seconds: 30),
        playing: true,
        updateTime: DateTime.now(),
      ),
    );
    expect(calls, hasLength(1));
    args = argsOf(calls.single);
    expect(args['positionMs'], inInclusiveRange(30000, 31000));
  });

  test('暂停立即重发且冻结位置；重复暂停不重复发送', () async {
    await sendTrack(id: 'track-1', duration: const Duration(minutes: 4, seconds: 17));
    await plugin.setState(
      stateAt(
        position: const Duration(seconds: 100),
        playing: true,
        updateTime: DateTime.now(),
      ),
    );
    calls.clear();

    await plugin.setState(
      stateAt(
        position: const Duration(seconds: 31),
        playing: false,
        updateTime: DateTime.now(),
      ),
    );
    expect(calls, hasLength(1));
    final args = argsOf(calls.single);
    expect(args['status'], 1);
    expect(args['positionMs'], 31000);

    calls.clear();
    await plugin.setState(
      stateAt(
        position: const Duration(seconds: 31),
        playing: false,
        updateTime: DateTime.now(),
      ),
    );
    expect(calls, isEmpty);
  });

  test('切歌后元数据与新曲位置重新下发', () async {
    await sendTrack(id: 'track-1', duration: const Duration(minutes: 4, seconds: 17));
    await plugin.setState(
      stateAt(
        position: const Duration(seconds: 100),
        playing: true,
        updateTime: DateTime.now(),
      ),
    );
    calls.clear();

    await sendTrack(id: 'track-2', duration: const Duration(minutes: 3));
    expect(calls, hasLength(1));
    expect(calls.single.method, 'setMetadata');
    expect(argsOf(calls.single)['durationMs'], 180000);

    calls.clear();
    await plugin.setState(
      stateAt(
        position: Duration.zero,
        playing: true,
        updateTime: DateTime.now(),
      ),
    );
    expect(calls, hasLength(1));
    final args = argsOf(calls.single);
    expect(args['durationMs'], 180000);
    expect(args['positionMs'], inInclusiveRange(0, 1000));
  });
}
