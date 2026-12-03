// 开机自启 / 启动恢复竞态的回归测试。
//
// 背景：PlayerController 构造函数用 unawaited 同时发起 _restoreSettings 与
// _restorePlaybackState。冷启动磁盘繁忙时 SharedPreferences 首次加载可能慢于
// 首页首帧，于是每日推荐先起播、恢复晚到，用上次队列整队覆盖在播会话——在途
// 的地址解析 / 曲末切歌落地时又被 playSong 的「已切歌」守卫放弃，表现为开机
// 自启静默失败、或播完第一首停在曲尾、或切回上次的旧队列。
//
// 修复后的不变式（本文件逐条钉住）：
//   1. 无在播会话时恢复照旧（队列 / 当前歌 / 进度）；
//   2. 恢复落地时已有在播会话（currentSong 非空）→ 只用快照里的播放模式偏好，
//      队列 / currentSong / 洗牌起点一概按**在播**会话，绝不整队覆盖；
//   3. startupRestored 在无持久化状态（prefs 空）时也会完成，且 dispose 后
//      的等待方不会永久挂起。
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
// 门控 prefs 需要替换 platform interface 的 mock store。这个包是
// shared_preferences 的传递依赖（见 pubspec.lock），仅为测试构造使用，
// 不为它单独加 dev_dependencies——避免与同批改动抢 pubspec/pubspec.lock。
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/music_audio_handler.dart';
import 'package:shiyin_music/ui/form_factor.dart';

const _playbackStateKey = 'playback_state';
const _positionKey = 'playback.current_position';

/// 可控延时的 SharedPreferences store：首次 getAll() 挂在 Completer 上，模拟
/// 实机冷启动慢速 prefs 加载（恢复晚于首页自启起播）。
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

  /// 装上门控 store 并清掉 SharedPreferences 的单例缓存：setUp 里的
  /// setMockInitialValues 可能已经触发过一次加载，completer 会钉在
  /// InMemory store 上，绕过门控。
  static void install(Completer<void> gate, Map<String, Object> values) {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefixed = <String, Object>{
      for (final entry in values.entries) 'flutter.${entry.key}': entry.value,
    };
    SharedPreferencesStorePlatform.instance = _GatedPrefsStore(gate, prefixed);
  }
}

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
  _FakeAudioHandler(this._audioPlayer, {this.loadedHashes});

  final AudioPlayer _audioPlayer;

  /// 引擎实际装载过的歌曲 hash（验证「起播没有被放弃」）。
  final List<String>? loadedHashes;

  /// 装载闸门：非 null 时 [loadSong] 停在这里，供用例在「加载在途」窗口里
  /// 插入别的调用（例如身份恢复落地）。
  Completer<void>? loadGate;

  /// 引擎实际被要求 play() 的次数：被状态机拒绝的起播不会走到这一步
  /// （本文件假引擎的 `playing` 恒为 false，isPlaying 无法用作判据）。
  int playCalls = 0;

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
  }) async {
    loadedHashes?.add(song.hash);
    final gate = loadGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> setSongQueue({
    required List<Song> queueSongs,
    required int queueIndex,
    Song? currentSong,
  }) async {}
  @override
  Future<void> seek(Duration position, [dynamic options]) async {}
  @override
  Future<void> play({bool userInitiated = true}) async {
    playCalls++;
  }
  @override
  Future<void> pause({bool userInitiated = true}) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> close() async {}
}

class _MockMusicApi extends Fake implements MusicApi {
  /// 私人 FM 批次（仅「切号保护不得放宽」那条用例用得到）。
  List<Song> fmBatch = const [];

  @override
  Future<List<Song>> personalFm({
    String? hash,
    String? songId,
    int? playtime,
    bool isOverplay = false,
  }) async => fmBatch;

  @override
  Future<PlayUrl> songUrl(
    Song song, {
    AudioQuality quality = AudioQuality.standard,
    bool hashOnly = false,
  }) async {
    return PlayUrl(url: 'https://example.com/${song.hash}.mp3', hash: song.hash);
  }

  @override
  Future<List<LyricLine>> lyrics(Song song) async => const [];

  @override
  Future<SongClimax?> songClimax(String hash) async => null;
}

Song _song(int i) => Song(
  id: '$i',
  title: '歌曲$i',
  artist: '歌手',
  hash: 'hash$i',
  duration: const Duration(seconds: 100),
);

/// 上次会话持久化的播放快照（默认：5 首、第 3 首、随机播放）。
Map<String, Object> _snapshot(
  List<Song> queue, {
  int index = 2,
  String mode = 'shuffle',
  String? positionHash,
  int? positionMs,
}) {
  return <String, Object>{
    _playbackStateKey: jsonEncode(<String, Object>{
      'queue': queue.map((song) => song.toCache()).toList(),
      'currentIndex': index,
      'playbackMode': mode,
    }),
    if (positionHash != null)
      _positionKey: jsonEncode(<String, Object>{
        'hash': positionHash,
        'ms': positionMs ?? 0,
      }),
  };
}

/// 让在途的 microtask / 异步链路全部跑完（恢复与起播都是多段 await）。
Future<void> settle([int rounds = 24]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeAudioPlayer fakeAudioPlayer;
  late _FakeAudioHandler handler;
  late List<String> loadedHashes;

  /// 每个用例都注册 dispose（不得留 pending timer），且不允许重复 dispose。
  PlayerController buildController({MusicApi? api}) {
    final controller = PlayerController(
      api ?? _MockMusicApi(),
      handler,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    debugDesktopFormFactorOverride = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    loadedHashes = <String>[];
    fakeAudioPlayer = _FakeAudioPlayer();
    handler = _FakeAudioHandler(fakeAudioPlayer, loadedHashes: loadedHashes);
  });

  tearDown(() {
    fakeAudioPlayer.disposeStreams();
    debugDefaultTargetPlatformOverride = null;
    debugDesktopFormFactorOverride = null;
  });

  // 基线：无在播会话时恢复行为不变（队列 / 当前歌 / 洗牌模式 / 进度都在）。
  test('基线：无在播会话时按快照恢复队列、当前歌与进度', () async {
    final oldQueue = List<Song>.generate(5, _song);
    SharedPreferences.setMockInitialValues(
      _snapshot(
        oldQueue,
        index: 2,
        positionHash: 'hash2',
        positionMs: 42000,
      ),
    );

    final controller = buildController();
    // 恢复信号收尾即代表两路恢复都已落地（无需靠 settle 猜轮数）。
    await controller.startupRestored.timeout(const Duration(seconds: 5));

    expect(controller.queue.length, 5);
    expect(controller.currentSong?.hash, 'hash2');
    expect(controller.currentIndex, 2);
    expect(controller.playbackMode, PlaybackMode.shuffle);
    expect(controller.position, const Duration(seconds: 42));
    expect(controller.hasRestoredPlaybackState, isTrue);
  });

  // 场景 A：恢复晚于首曲起播（prefs 慢于首页首帧的典型路径）。
  // 修复点是「回到在播会话」：队列 / currentSong 不被上次队列覆盖，
  // 但播放模式偏好照旧恢复，且 hasRestoredPlaybackState 必须置真
  // （否则首页下次数据到达时又会走「无恢复状态 + 空推荐」以外的分支）。
  test('场景A：恢复晚于首曲起播，不覆盖在播会话', () async {
    final gate = Completer<void>();
    final oldQueue = List<Song>.generate(5, _song);
    _GatedPrefsStore.install(gate, _snapshot(oldQueue, index: 2));

    final controller = buildController();
    // 首页每日推荐分支：整体替换队列并起播首曲（此刻 prefs 还没加载完）。
    final daily = List<Song>.generate(6, (i) => _song(100 + i));
    await controller.playSong(daily.first, queue: daily);
    expect(
      controller.currentSong?.hash,
      daily.first.hash,
      reason: '前置：首曲已起播（恢复尚未落地）',
    );
    expect(loadedHashes, contains(daily.first.hash), reason: '前置：首曲已装载');

    // 慢速 prefs 此刻才完成 → 恢复落在已有在播会话之上。
    gate.complete();
    await controller.startupRestored.timeout(const Duration(seconds: 5));
    await settle();

    expect(
      controller.currentSong?.hash,
      daily.first.hash,
      reason: '恢复不得把当前歌换回上次会话的那首',
    );
    expect(controller.queue, same(daily), reason: '恢复不得整队覆盖推荐队列');
    expect(controller.hasRestoredPlaybackState, isTrue);
    expect(
      controller.playbackMode,
      PlaybackMode.shuffle,
      reason: '播放模式偏好仍应恢复（洗牌按在播队列原位重建）',
    );
  });

  // 场景 B：恢复落在曲末切歌在途窗口——队列与当前歌都已存在（下一首地址
  // 解析中）。恢复若整队覆盖，在途切歌会被「已切歌」守卫放弃，队列停在
  // 曲尾。这里用「currentSong + queue 均已就位」直接构造该窗口。
  test('场景B：恢复落在曲末切歌在途，不覆盖在播会话', () async {
    final gate = Completer<void>();
    final oldQueue = List<Song>.generate(5, _song);
    _GatedPrefsStore.install(gate, _snapshot(oldQueue, index: 2));

    final controller = buildController();
    // 曲末切歌在途：新队列已接管，当前歌已指向下一首（地址解析中）。
    final daily = List<Song>.generate(6, (i) => _song(200 + i));
    controller.queue = daily;
    controller.currentSong = daily[3];

    gate.complete();
    await controller.startupRestored.timeout(const Duration(seconds: 5));
    await settle();

    expect(
      controller.currentSong?.hash,
      daily[3].hash,
      reason: '在途切歌的当前歌不得被上次会话覆盖',
    );
    expect(controller.queue, same(daily), reason: '在途队列不得被整队覆盖');
    expect(controller.currentIndex, 3, reason: '洗牌重建后当前歌仍在原位');
    expect(controller.hasRestoredPlaybackState, isTrue);
    expect(controller.playbackMode, PlaybackMode.shuffle);
  });

  // 场景 C：prefs 为空（首装/清数据）时两路恢复都必须放行等待方——
  // 恢复方法的多个提前 return 若漏了完成信号，首页自启会永久挂起。
  test('场景C：无持久化状态时 startupRestored 仍完成', () async {
    final controller = buildController();
    await controller.startupRestored.timeout(const Duration(seconds: 5));

    expect(controller.currentSong, isNull);
    expect(controller.queue, isEmpty);
    // 没有快照可恢复：标志保持 false，首页据此走「每日推荐起播」分支。
    expect(controller.hasRestoredPlaybackState, isFalse);
  });

  // dispose 兜底：等待方（首页自启闭包）不能因控制器销毁而永久挂起。
  // 这里刻意不释放 prefs 门控——恢复会永远停在 prefs 上，只有 dispose 里
  // 的补完成能让 await 返回。
  test('dispose 后 startupRestored 不会永久挂起', () async {
    final gate = Completer<void>();
    final oldQueue = List<Song>.generate(5, _song);
    _GatedPrefsStore.install(gate, _snapshot(oldQueue, index: 2));

    final controller = PlayerController(_MockMusicApi(), handler);
    controller.dispose();

    await controller.startupRestored.timeout(const Duration(seconds: 5));
  });

  // issue #41 回归：首页自启的调用形态是
  //   `await player.startupRestored.timeout(3s, onTimeout: () {})`
  // `onTimeout: () {}` 的闭包静态类型是 `() => Null`，在 `Future<void>` 视角下
  // 编译期合法；但泛型实参在运行期取自接收者的 **reified** 类型——若 getter 写
  // `=> Future.wait([...])`（实体是 `Future<List<void>>`），运行期要校验
  // `() => FutureOr<List<void>>`，`() => Null` 不满足，直接抛
  // `TypeError: type '() => Null' is not a subtype of type
  //  '(() => FutureOr<List<void>>)?' of 'onTimeout'`，异常在 await 处冒出 →
  // `_hasAutoPlayed` 永远置不上 → 开机自启一次都不播。
  //
  // 必须用真控制器锁这条：首页的 widget 用例里 `startupRestored` 是 fake 返回的
  // 真 `Future<void>`，会把 reified 类型"修正"掉，从而漏掉这个问题。
  test('startupRestored 支持 void 的 onTimeout（首页自启调用形态）', () async {
    final controller = buildController();

    await expectLater(
      controller.startupRestored.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      ),
      completes,
    );

    expect(
      controller.startupRestored.runtimeType.toString(),
      isNot(contains('List<void>')),
      reason: 'startupRestored 的 reified 类型不得是 Future<List<void>>：void 是 '
          'top type 能静默赋给 Future<void>，但会让 void 的 onTimeout 在运行期抛 '
          'TypeError（issue #41 开机自启失效）',
    );
  });

  // 自启决策序列的端到端锁（issue #41）：把 HomePageState._checkAndAutoPlay
  // 在闸门之后的正文按生产写法走一遍——「await 启动恢复（含 3s 兜底）→ 读
  // hasRestoredPlaybackState → 无快照则按每日推荐整队起播」。
  // 修复前第一行就抛 TypeError，`_hasAutoPlayed` 永远置不上，自启一次都不播；
  // 修复后这条链必须真的把首曲装载起来。
  test('自启决策序列：await 恢复（含 3s 兜底）→ 无快照 → 每日推荐首曲起播', () async {
    final controller = buildController();

    await controller.startupRestored.timeout(
      const Duration(seconds: 3),
      onTimeout: () {},
    );

    expect(
      controller.hasRestoredPlaybackState,
      isFalse,
      reason: '空 prefs（首装/清数据）没有快照可恢复',
    );

    final daily = List<Song>.generate(6, (i) => _song(500 + i));
    await controller.playSong(
      daily.first,
      queue: List<Song>.of(daily),
      userInitiated: false,
    );

    expect(
      loadedHashes,
      contains(daily.first.hash),
      reason: '自启必须真的装载每日推荐首曲（否则等于没自启）',
    );
    expect(controller.currentSong?.hash, daily.first.hash);
    expect(controller.queue.length, 6, reason: '整队替换为每日推荐');
  });

  // issue #41 第二层：冷启动自启续播的**加载窗口**里，账号身份恢复落地会调
  // `resetPersonalFmForAccountSwitch()`。它原本无条件推进 `_playbackIntentSerial`，
  // 于是 `_requestPlayback(expectedIntent: 旧代次)` 判成「企图已过期」，音源装载
  // 完成但不许出声 —— 实机日志表现为自启一声都不出（v3.0.26 引入的个人 FM
  // 切号语义，与账号无关的普通续播被连坐）。
  //
  // 修复后：没有 FM 会话在途时不推进代次，在途起播照常出声。
  test('自启续播加载期间身份落地：不得把在途起播判成企图已过期', () async {
    final controller = buildController();
    final gate = Completer<void>();
    handler.loadGate = gate;
    final song = _song(7);

    final playing = controller.playSong(
      song,
      queue: [song, _song(8)],
      initialPosition: const Duration(seconds: 42),
      userInitiated: false,
    );

    // 等到「已进入引擎装载」这一刻：正是实机上身份恢复落地的窗口。
    for (var i = 0; i < 50; i++) {
      if (loadedHashes.contains(song.hash)) break;
      await Future<void>.delayed(Duration.zero);
    }
    expect(loadedHashes, contains(song.hash), reason: '前置：已进入音源装载');

    // 身份恢复落地（main.dart 的账号身份监听同款调用）。
    controller.resetPersonalFmForAccountSwitch();

    gate.complete();
    await playing;
    await settle();

    expect(
      handler.playCalls,
      greaterThan(0),
      reason: '与账号无关的续播不得被身份通知连坐：被拒绝的起播根本走不到 play()',
    );
    expect(controller.errorMessage, isNull);
    expect(controller.currentSong?.hash, song.hash);
    handler.loadGate = null;
  });

  // 反向保护：把上面那行改成条件自增不能放过原本要拦的对象——**私人 FM
  // 会话在途时**（active/loading），切号必须继续作废在途起播，否则旧账号的
  // FM 起播会在新账号身份下出声。
  test('私人 FM 会话在途时身份落地：在途起播仍须作废（保护不得放宽）', () async {
    final api = _MockMusicApi()..fmBatch = [_song(21), _song(22)];
    final controller = buildController(api: api);
    await controller.startPersonalFm();
    await settle();
    expect(controller.isPersonalFmActive, isTrue, reason: '前置：FM 会话已开始');
    final playCallsBefore = handler.playCalls;

    final gate = Completer<void>();
    handler.loadGate = gate;
    final song = _song(23);
    final playing = controller.playSong(
      song,
      queue: [song],
      userInitiated: false,
      // 关键的「FM 会话在途」形态：普通换队列会顺带退出会话（
      // _isPersonalFmActive=false），那样切号本来就没有要拦的对象。
      preservePersonalFmSession: true,
    );
    for (var i = 0; i < 50; i++) {
      if (loadedHashes.contains(song.hash)) break;
      await Future<void>.delayed(Duration.zero);
    }
    expect(loadedHashes, contains(song.hash), reason: '前置：已进入音源装载');
    expect(controller.isPersonalFmActive, isTrue, reason: '前置：会话仍在');

    controller.resetPersonalFmForAccountSwitch();
    gate.complete();
    await playing;
    await settle();

    expect(
      handler.playCalls,
      playCallsBefore,
      reason: 'FM 会话在途时切号必须照样作废这次起播（否则旧账号的 FM 会在新身份下出声）',
    );
    handler.loadGate = null;
  });

  // 兜底分支（车机冷启动最常见的形态：prefs 首次加载卡在磁盘上）：3s 兜底
  // 必须**真的放行**。旧实现里这个 onTimeout 连类型检查都过不了，异常在
  // await 处直接抛出，于是"兜底"和"正常路径"一起死，自启彻底不出声。
  test('启动恢复卡住：兜底放行后按「未恢复」分支继续起播', () async {
    final gate = Completer<void>();
    final oldQueue = List<Song>.generate(3, _song);
    _GatedPrefsStore.install(gate, _snapshot(oldQueue, index: 1));

    final controller = buildController();
    final sw = Stopwatch()..start();
    await controller.startupRestored.timeout(
      // 生产是 3s，用例压到 30ms。
      const Duration(milliseconds: 30),
      onTimeout: () {},
    );
    sw.stop();

    expect(
      controller.hasRestoredPlaybackState,
      isFalse,
      reason: '恢复仍卡在 prefs 上，应按「未完成」处理',
    );
    expect(
      sw.elapsedMilliseconds,
      lessThan(2000),
      reason: '兜底必须放行等待方，不能陪着 prefs 一起挂住',
    );

    // 放行挂起的 prefs，避免遗留等待方影响 tearDown / 下一个用例。
    gate.complete();
    await settle();
  });
}
