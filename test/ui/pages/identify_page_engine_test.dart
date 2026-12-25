import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/services/identify_service.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/identify_page.dart';

class _FakeCaptureBackend implements IdentifyCaptureBackend {
  int startCalls = 0;
  int cancelCalls = 0;
  Uint8List? pcm;

  @override
  Future<void> start({String source = 'mic'}) async {
    startCalls++;
  }

  @override
  Future<Uint8List?> stopAndCollect({int durationMs = 10000}) async =>
      pcm ?? Uint8List.fromList(List.filled(16000, 1));

  @override
  Future<void> cancel() async => cancelCalls++;
}

class _FakePlayer extends ChangeNotifier implements PlayerController {
  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  final List<Song> played = [];

  @override
  Song? get currentSong => null;

  @override
  bool get isPlaying => false;

  @override
  DownloadController? get downloadController => null;

  @override
  AudioQuality get audioQuality => AudioQuality.standard;

  @override
  Future<void> playSong(
    Song song, {
    List<Song>? queue,
    bool isRetry = false,
    Duration? initialPosition,
    bool preserveClimax = false,
    bool preservePersonalFmSession = false,
    bool userInitiated = true,
    int? expectedIntent,
  }) async {
    played.add(song);
    notifyListeners();
  }

  @override
  Future<void> playSongKeepingQueue(
    Song song, {
    List<Song>? fallbackQueue,
    Duration? initialPosition,
  }) async {
    played.add(song);
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 假 MusicApi：audioMatch 记录 PCM 并回放响应（可挂起模拟在途）；
/// songUrl 对任意 hash 返回可播地址。
class _FakeEngineMusicApi extends Fake implements MusicApi {
  _FakeEngineMusicApi({this.response, this.completer});

  Map<String, dynamic>? response;
  Completer<Map<String, dynamic>>? completer;
  final List<List<int>> pcms = [];
  final List<String> probedHashes = [];

  @override
  Future<Map<String, dynamic>> audioMatch(List<int> pcm) {
    pcms.add(List<int>.of(pcm));
    final gate = completer;
    if (gate != null) return gate.future;
    return Future<Map<String, dynamic>>.value(
      response ?? const <String, dynamic>{},
    );
  }

  @override
  Future<PlayUrl> songUrl(
    Song song, {
    AudioQuality quality = AudioQuality.standard,
    bool hashOnly = false,
  }) async {
    probedHashes.add(song.hash);
    return PlayUrl.fromJson(<String, dynamic>{
      'url': <String>['http://cdn.example/${song.hash}.mp3'],
      'priv_status': 0,
    });
  }
}

Map<String, dynamic> _successResponse() => <String, dynamic>{
  'status': 1,
  'error_code': 0,
  'data': <dynamic>[
    <String, dynamic>{
      'hash': 'abc123',
      'songname': '晴天',
      'singername': '周杰伦',
      'album_audio_id': 1,
      'album_id': '',
      'albumname': '叶惠美',
      'timelength': 269000,
      'dist': 0.1,
    },
  ],
};

Future<void> _pumpToReady(WidgetTester tester, Widget page) async {
  await tester.pumpWidget(MaterialApp(home: page));
  await tester.pump();
  await tester.pump(const Duration(seconds: 3));
  expect(find.text('立即识别'), findsOneWidget);
}

void main() {
  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  testWidgets('默认路径经 MusicApi.audioMatch 识别并展示结果，点击结果可播放', (tester) async {
    debugDesktopFormFactorOverride = false;
    final backend = _FakeCaptureBackend();
    final player = _FakePlayer();
    final api = _FakeEngineMusicApi(response: _successResponse());

    await _pumpToReady(
      tester,
      IdentifyPage(player: player, captureBackend: backend, musicApi: api),
    );
    expect(backend.startCalls, 1);

    await tester.tap(find.text('立即识别'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(api.pcms, hasLength(1));
    expect(api.pcms.single, List<int>.filled(16000, 1));
    expect(api.probedHashes, ['abc123']);
    expect(find.text('晴天'), findsOneWidget);
    expect(find.text('最佳匹配 90%'), findsOneWidget);

    await tester.tap(find.text('晴天'));
    await tester.pump();
    expect(player.played.single.hash, 'abc123');

    await tester.tap(find.byTooltip('返回'));
    await tester.pump(const Duration(seconds: 1));
    expect(backend.cancelCalls, greaterThanOrEqualTo(1));
  });

  testWidgets('防重复点击：同一帧连点与超时等待后 audioMatch 都只调用一次', (tester) async {
    debugDesktopFormFactorOverride = false;
    final backend = _FakeCaptureBackend();
    final player = _FakePlayer();
    final gate = Completer<Map<String, dynamic>>();
    final api = _FakeEngineMusicApi(completer: gate);

    await _pumpToReady(
      tester,
      IdentifyPage(player: player, captureBackend: backend, musicApi: api),
    );

    await tester.tap(find.text('立即识别'));
    await tester.tap(find.text('立即识别'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(api.pcms, hasLength(1), reason: '第二次点击应被阶段守卫拦截');
    expect(find.text('立即识别'), findsNothing, reason: '已进入 matching 态');

    // 超过自动提交时限也不得再次触发（自动提交定时器已取消）。
    await tester.pump(const Duration(seconds: 11));
    expect(api.pcms, hasLength(1));

    gate.complete(_successResponse());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('晴天'), findsOneWidget);
    expect(api.pcms, hasLength(1));
  });

  testWidgets('失败信封展示友好错误态，不泄露原始错误信息', (tester) async {
    debugDesktopFormFactorOverride = false;
    final backend = _FakeCaptureBackend();
    final player = _FakePlayer();
    final api = _FakeEngineMusicApi(
      response: <String, dynamic>{
        'status': 0,
        'err_code': 123,
        'error': '风控拦截 deadbeef',
      },
    );

    await _pumpToReady(
      tester,
      IdentifyPage(player: player, captureBackend: backend, musicApi: api),
    );

    await tester.tap(find.text('立即识别'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(api.pcms, hasLength(1));
    expect(find.text('识别失败了'), findsOneWidget);
    expect(find.textContaining('deadbeef'), findsNothing);
    expect(find.text('再试一次'), findsOneWidget);
  });

  testWidgets('成功但无候选时展示空态', (tester) async {
    debugDesktopFormFactorOverride = false;
    final backend = _FakeCaptureBackend();
    final player = _FakePlayer();
    final api = _FakeEngineMusicApi(
      response: <String, dynamic>{
        'status': 1,
        'error_code': 0,
        'data': <dynamic>[],
      },
    );

    await _pumpToReady(
      tester,
      IdentifyPage(player: player, captureBackend: backend, musicApi: api),
    );

    await tester.tap(find.text('立即识别'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(api.pcms, hasLength(1));
    expect(find.text('没听出这首歌'), findsOneWidget);
    expect(find.textContaining('没有听出来'), findsOneWidget);
  });
}
