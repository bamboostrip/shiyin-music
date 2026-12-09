// 移动端桌面歌词：App 在前台（悬浮窗被原生隐藏）期间，歌词内容缓存必须继续
// 跟随播放推进，回桌面的 show 请求也要自带当前句。
//
// 伴奏/间奏期不会再有任何换句推送，若回桌面重建窗口只能靠“show 之后再补一次
// updateLyrics”，那一次补发一旦丢失（原生服务 stop/start 竞态），悬浮窗就会
// 一直空白到下一句才突然出现 —— 本文件锁定的就是这两条不变量：
//   1. 隐藏期间换句只写缓存（cacheLyrics，原生只缓存不建窗），绝不下发
//      updateLyrics/show（前台推送会把悬浮窗弹到应用之上）；
//   2. 回桌面的 show 请求携带最新一句歌词（窗口一建出来就有字）。
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
  // 模拟「音源已装载」的播放中引擎：idle 会让控制器把 position 回调当成
  // 空载 0 丢弃（issue #38 的 _shouldAdoptEnginePosition）。
  ProcessingState get processingState => ProcessingState.ready;

  @override
  int? get androidAudioSessionId => null;

  void emitPosition(Duration value) => _positionController.add(value);

  /// 模拟引擎播放态变化（暂停/继续/缓冲）。
  void emitPlayerState({
    required bool playing,
    ProcessingState state = ProcessingState.ready,
  }) {
    _playerStateController.add(PlayerState(playing, state));
  }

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
  Future<void> seek(Duration position, [dynamic options]) async {}

  @override
  Future<void> play({bool userInitiated = true}) async {}

  @override
  Future<void> pause({bool userInitiated = true}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> close() async {}

  @override
  void updateLyricMetadata({
    String? lyricText,
    String? translationText,
    String? romanizationText,
    String? fullLyricLrc,
    int? positionMs,
    int? durationMs,
    bool? playing,
  }) {}
}

class _MockMusicApi extends Fake implements MusicApi {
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
}

Song _song() => Song(id: 'song_1', title: '歌曲', artist: '歌手', hash: 'hash_1');

List<LyricLine> _lyrics() => const [
  LyricLine(time: Duration.zero, text: '第一句'),
  LyricLine(time: Duration(seconds: 5), text: '第二句'),
  LyricLine(time: Duration(seconds: 10), text: '第三句'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('shiyin_music/desktop_lyrics');

  late _FakeAudioPlayer fakeAudioPlayer;
  late _FakeAudioHandler handler;
  late PlayerController controller;
  late List<MethodCall> calls;

  /// 排空平台通道往返（show/hide/updateLyrics 都是异步下发）。
  Future<void> settle() async {
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  MethodCall lastCall(String method) {
    final matches = calls.where((c) => c.method == method).toList();
    expect(
      matches,
      isNotEmpty,
      reason: '未下发 $method 调用，实际=${calls.map((c) => c.method).toList()}',
    );
    return matches.last;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // 伪装移动端形态 + Android 平台：走 MethodChannel 分支（非桌面子窗桥接）。
    debugDesktopFormFactorOverride = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return null;
    });

    fakeAudioPlayer = _FakeAudioPlayer();
    handler = _FakeAudioHandler(fakeAudioPlayer);
    controller = PlayerController(_MockMusicApi(), handler);
    controller.desktopLyricsEnabled = true;
    controller.currentSong = _song();
    controller.lyrics = _lyrics();
    controller.duration = const Duration(seconds: 30);
  });

  tearDown(() {
    controller.dispose();
    fakeAudioPlayer.disposeStreams();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    debugDesktopFormFactorOverride = null;
  });

  test('隐藏期间换句只更新主窗缓存：不发平台调用，但回桌面的 show 带上新句', () async {
    // App 切后台（悬浮窗该展示）：show 请求携带当前句。
    controller.setAppForeground(false);
    await settle();
    expect(lastCall('show').arguments['current'], '第一句');

    // 回到 App：原生隐藏悬浮窗，且必须是"临时隐藏"（保留原生侧缓存）。
    calls.clear();
    controller.setAppForeground(true);
    await settle();
    expect(lastCall('hide').arguments, {'transient': true});

    // App 在前台，播放推进到第三句：只更新缓存，绝不上屏推送。
    calls.clear();
    fakeAudioPlayer.emitPosition(const Duration(seconds: 12));
    await settle();
    expect(
      calls.map((c) => c.method).toList(),
      ['cacheLyrics'],
      reason: '前台换句只能写缓存：updateLyrics/show 会把悬浮窗建到应用之上',
    );
    expect(lastCall('cacheLyrics').arguments['current'], '第三句');

    // 回桌面：show 自带的必须是第三句（伴奏期没有换句推送兜底）。
    controller.setAppForeground(false);
    await settle();
    expect(lastCall('show').arguments['current'], '第三句');
    expect(lastCall('show').arguments['lyricPayload'], true);
  });

  test('带翻译的歌：换句推送携带当前句翻译与「本歌带翻译」（issue #36）', () async {
    controller.lyrics = const [
      LyricLine(time: Duration.zero, text: '第一句', translation: '译一'),
      LyricLine(time: Duration(seconds: 5), text: '第二句'),
      LyricLine(time: Duration(seconds: 10), text: '第三句', translation: '译三'),
    ];

    // App 切后台：show 请求携带当前句的翻译。
    controller.setAppForeground(false);
    await settle();
    final show = lastCall('show').arguments;
    expect(show['current'], '第一句');
    expect(show['currentTranslation'], '译一');
    expect(show['hasTranslation'], isTrue);

    // 后台换句：上屏推送同样带翻译。
    calls.clear();
    fakeAudioPlayer.emitPosition(const Duration(seconds: 12));
    await settle();
    final update = lastCall('updateLyrics').arguments;
    expect(update['current'], '第三句');
    expect(update['currentTranslation'], '译三');
    expect(update['hasTranslation'], isTrue);

    // 这一句没有翻译：译文为空，但「本歌带翻译」保留（原生留白占位，
    // 悬浮窗高度不随逐句切换抖动）。
    fakeAudioPlayer.emitPosition(const Duration(seconds: 6));
    await settle();
    final untranslated = lastCall('updateLyrics').arguments;
    expect(untranslated['current'], '第二句');
    expect(untranslated['currentTranslation'], '');
    expect(untranslated['hasTranslation'], isTrue);
  });

  test('隐藏期间换句：翻译随歌词一起写进缓存，回桌面的 show 带上当前句翻译', () async {
    controller.lyrics = const [
      LyricLine(time: Duration.zero, text: '第一句'),
      LyricLine(time: Duration(seconds: 5), text: '第二句', translation: '译二'),
      LyricLine(time: Duration(seconds: 10), text: '第三句', translation: '译三'),
    ];

    controller.setAppForeground(false);
    await settle();
    expect(lastCall('show').arguments['hasTranslation'], isTrue);
    expect(lastCall('show').arguments['currentTranslation'], '');

    // 回到 App（悬浮窗隐藏），播放推进到第三句：只写缓存，缓存里带着翻译。
    controller.setAppForeground(true);
    await settle();
    calls.clear();
    fakeAudioPlayer.emitPosition(const Duration(seconds: 12));
    await settle();
    expect(calls.map((c) => c.method).toList(), ['cacheLyrics']);
    final cached = lastCall('cacheLyrics').arguments;
    expect(cached['current'], '第三句');
    expect(cached['currentTranslation'], '译三');
    expect(cached['hasTranslation'], isTrue);

    // 回桌面：show 自带第三句的翻译。
    controller.setAppForeground(false);
    await settle();
    final show = lastCall('show').arguments;
    expect(show['current'], '第三句');
    expect(show['currentTranslation'], '译三');
    expect(show['hasTranslation'], isTrue);
  });

  test('无翻译的歌：翻译字段按空下发，空串翻译不算「本歌带翻译」', () async {
    // 第二句带一个空串翻译：与歌词页「译」的可用判定同口径，不算带翻译。
    controller.lyrics = const [
      LyricLine(time: Duration.zero, text: '第一句'),
      LyricLine(time: Duration(seconds: 5), text: '第二句', translation: ''),
    ];

    controller.setAppForeground(false);
    await settle();
    final show = lastCall('show').arguments;
    expect(show['currentTranslation'], '');
    expect(show['hasTranslation'], isFalse);

    calls.clear();
    fakeAudioPlayer.emitPosition(const Duration(seconds: 6));
    await settle();
    final update = lastCall('updateLyrics').arguments;
    expect(update['current'], '第二句');
    expect(update['currentTranslation'], '');
    expect(update['hasTranslation'], isFalse);
  });

  test('前台切到无歌词的歌：隐藏期也要把原生缓存清空（否则回桌面画上一首的句子）', () async {
    // 先让悬浮窗在后台展示过一次，原生侧有上一首的歌词缓存。
    controller.setAppForeground(false);
    await settle();
    expect(lastCall('show').arguments['current'], '第一句');

    // 回到 App（悬浮窗被隐藏）后切到无歌词的歌：换句路径走隐藏分支，
    // 必须下发 cacheLyrics('') 清空原生缓存。
    controller.setAppForeground(true);
    await settle();
    calls.clear();
    final silent = Song(
      id: 'song_2',
      title: '纯音乐',
      artist: '歌手',
      hash: 'hash_2',
    );
    controller.currentSong = silent;
    await controller.loadLyrics(silent);
    await settle();

    expect(
      calls.map((c) => c.method).toList(),
      ['cacheLyrics'],
      reason: '隐藏期只允许写缓存：updateLyrics/show 会把悬浮窗建到应用之上',
    );
    expect(lastCall('cacheLyrics').arguments['current'], '');
    expect(lastCall('cacheLyrics').arguments['next'], '');

    // 回桌面：show 带空内容，原生不得回退到上一首的缓存。
    controller.setAppForeground(false);
    await settle();
    final show = lastCall('show');
    expect(show.arguments['current'], '');
    expect(show.arguments['next'], '');
    expect(show.arguments['lyricPayload'], true);
  });

  test('移动端点关闭：只临时隐藏，不写死开关；回前台后恢复自启动', () async {
    controller.setAppForeground(false);
    await settle();
    calls.clear();

    // 原生点 X 后广播 onVisibilityChanged(userClosed=true)。
    const codec = StandardMethodCodec();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onVisibilityChanged', {
          'visible': false,
          'userClosed': true,
        }),
      ),
      (ByteData? data) {},
    );
    await settle();

    // 移动端不再写死开关（上游 166e84b / issue #160）。
    expect(controller.desktopLyricsEnabled, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('settings.desktop_lyrics_enabled'), isNull);
    expect(
      lastCall('hide').arguments,
      {'transient': false},
      reason: '临时隐藏也要显式 hide：清掉在途推送写回的缓存与"应展示"意图',
    );

    // 回前台结束临时隐藏，再退后台应重新弹出悬浮窗。
    controller.setAppForeground(true);
    await settle();
    calls.clear();
    controller.setAppForeground(false);
    await settle();
    expect(
      calls.map((c) => c.method),
      contains('show'),
      reason: '回前台后再次退后台，悬浮窗应自动恢复',
    );
  });

  test('临时隐藏期间换句不再推原生缓存，回前台再回桌面可恢复', () async {
    // 先在后台展示，确认 show 带当前句。
    controller.setAppForeground(false);
    await settle();
    expect(lastCall('show').arguments['current'], '第一句');

    // 用户点悬浮窗 X：移动端只临时隐藏。
    calls.clear();
    const codec = StandardMethodCodec();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onVisibilityChanged', {
          'visible': false,
          'userClosed': true,
        }),
      ),
      (ByteData? data) {},
    );
    await settle();
    expect(controller.desktopLyricsEnabled, isTrue);
    expect(lastCall('hide').arguments, {'transient': false});

    // 换句：不应再有任何平台调用（否则逐句 startService 拉起歌词服务）。
    calls.clear();
    fakeAudioPlayer.emitPosition(const Duration(seconds: 12));
    await settle();
    expect(
      calls,
      isEmpty,
      reason: '临时隐藏期间逐句推原生缓存会反复拉起歌词服务，纯属白耗电',
    );

    // 回前台结束临时隐藏，再退后台：show 必须带当前句（本地缓存没丢）。
    controller.setAppForeground(true);
    await settle();
    calls.clear();
    controller.setAppForeground(false);
    await settle();
    expect(lastCall('show').arguments['current'], '第三句');
  });

  test('桌面形态点关闭：仍按既有语义关闭功能并写盘（PC 不受移动端改动影响）', () async {
    debugDesktopFormFactorOverride = true;
    controller.setAppForeground(false);
    await settle();
    calls.clear();

    const codec = StandardMethodCodec();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onVisibilityChanged', {
          'visible': false,
          'userClosed': true,
        }),
      ),
      (ByteData? data) {},
    );
    await settle();

    expect(controller.desktopLyricsEnabled, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('settings.desktop_lyrics_enabled'), isFalse);
  });

  group('暂停自动隐藏（issue #45）', () {
    test('开关打开：暂停收起（保留缓存），继续播放恢复', () async {
      await controller.updateDesktopLyricsSettings(
        controller.desktopLyricsSettings.copyWith(hideOnPause: true),
      );
      controller.setAppForeground(false);
      calls.clear();

      fakeAudioPlayer.emitPlayerState(playing: true);
      await settle();
      expect(calls.map((c) => c.method), contains('show'));

      // 暂停：收起悬浮窗，但必须是临时隐藏（保留原生缓存，继续播放可恢复）。
      calls.clear();
      fakeAudioPlayer.emitPlayerState(playing: false);
      await settle();
      expect(lastCall('hide').arguments, {'transient': true});

      // 继续播放：悬浮窗回来。
      calls.clear();
      fakeAudioPlayer.emitPlayerState(playing: true);
      await settle();
      expect(calls.map((c) => c.method), contains('show'));
    });

    test('开关默认关闭：暂停不收起悬浮窗', () async {
      expect(controller.desktopLyricsSettings.hideOnPause, isFalse);
      controller.setAppForeground(false);
      fakeAudioPlayer.emitPlayerState(playing: true);
      await settle();

      calls.clear();
      fakeAudioPlayer.emitPlayerState(playing: false);
      await settle();
      expect(
        calls.map((c) => c.method),
        isNot(contains('hide')),
        reason: '默认行为必须与升级前一致',
      );
    });
  });
}