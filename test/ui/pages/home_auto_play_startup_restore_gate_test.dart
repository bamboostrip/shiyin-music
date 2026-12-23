// 首页开机自启消费前必须等「启动恢复」收尾的回归测试。
//
// 修复前：_checkAndAutoPlay 在首页数据到达时**同步**读 hasRestoredPlaybackState
// 的快照决定「续播 or 每日推荐起播」。冷启动 prefs 首次加载慢于首页首帧时，
// 每日推荐先起播、_restorePlaybackState 晚到，用上次队列整队覆盖在播会话，
// 在途的地址解析/曲末切歌被 playSong 的「已切歌」守卫放弃 —— 开机自启静默
// 失败或播完第一首停在曲尾。
//
// 修复后：_checkAndAutoPlay 先 await player.startupRestored 再读状态、再消费。
// 本用例断言两半：门未开时不起播；门开后只起播一次、且用每日推荐首曲。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/local_music_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/cache_service.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/home_page.dart';

class _FakeMusicApi implements MusicApi {
  /// 非空时每日推荐请求挂起，模拟「今天的推荐还没加载出来」。
  Completer<DailyRecommend>? dailyGate;

  @override
  Future<DailyRecommend> dailyRecommend() async {
    final gate = dailyGate;
    if (gate != null) return gate.future;
    return freshDaily();
  }

  static DailyRecommend freshDaily() => DailyRecommend(
    title: '每日推荐',
    songs: [_song(1), _song(2)],
    fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
  );

  List<Song> playlistResult = const [];
  Object? playlistError;

  @override
  Future<List<Song>> playlistSongs(
    String id, {
    int page = 1,
    int pageSize = 80,
    bool fetchAll = false,
  }) async {
    if (playlistError != null) throw playlistError!;
    return playlistResult;
  }

  @override
  Future<List<PlaylistSummary>> recommendedPlaylists({
    int categoryId = 0,
    int page = 1,
  }) async => const [];

  @override
  Future<List<Song>> topSongs({int type = 21608, int page = 1}) async =>
      const [];

  @override
  Future<List<RecommendedSongCard>> recommendedSongCards() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 可控的启动恢复门：startupRestored 在测试放行前一直挂起，模拟冷启动
/// 「prefs 首次加载还没回来」的窗口。
class _FakePlayerController extends ChangeNotifier
    implements PlayerController {
  final gate = Completer<void>();

  /// playSong 收到的队列（首曲与整队替换后的队列）。
  final List<List<Song>> playedQueues = [];
  int resumeCalls = 0;

  /// 启动恢复信号被读取的次数（证明自启路径确实在消费前 await 了它）。
  int startupRestoredReads = 0;

  @override
  Future<void> get startupRestored {
    startupRestoredReads++;
    return gate.future;
  }

  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  int personalFmCalls = 0;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async {
    personalFmCalls++;
    return true;
  }

  @override
  Song? currentSong;

  @override
  bool isPlaying = false;

  @override
  bool isPreparing = false;

  @override
  Duration position = Duration.zero;

  @override
  Duration duration = Duration.zero;

  @override
  String? errorMessage;

  @override
  List<Song> queue = [];

  // 开机自启已开启、恢复尚未落地：正是竞态窗口内的状态。
  @override
  bool autoPlayOnStartupEnabled = true;

  @override
  StartupPlaySelection startupPlaySelection = const StartupPlaySelection();

  @override
  bool hasRestoredPlaybackState = false;

  @override
  final ValueNotifier<Duration> positionListenable =
      ValueNotifier(Duration.zero);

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
    playedQueues.add(queue ?? <Song>[song]);
  }

  @override
  Future<bool> resumePlayback({bool userInitiated = true}) async {
    resumeCalls++;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isRestoring = false;

  @override
  bool get isLoggedIn => true;
  @override
  String? get currentUserId => 'test_uid';
  @override
  int identityRevision = 0;

  @override
  bool isLiked(Song song) => false;

  @override
  Future<void> toggleLike(Song song) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCache implements CacheService {
  _FakeCache({this.cachedJson});

  /// 非空时模拟冷启动命中磁盘缓存（SWR 先上屏旧数据，再静默刷新）。
  Map<String, dynamic>? cachedJson;

  @override
  Future<CacheResult<T>?> read<T>(
    String key, {
    required T Function(Map<String, dynamic> json) decode,
    Duration ttl = const Duration(hours: 24),
  }) async {
    final data = cachedJson;
    if (data == null) return null;
    return CacheResult<T>(data: decode(data), isStale: false);
  }

  @override
  Future<void> write(String key, Map<String, dynamic> payload) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadController extends ChangeNotifier
    implements DownloadController {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLocalMusicController extends ChangeNotifier
    implements LocalMusicController {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Song _song(int i) => Song(
  id: 'id_$i',
  title: '歌曲$i',
  artist: '歌手$i',
  hash: 'hash_$i',
);

void main() {
  // 首页自启前会读 playback.paused_by_disconnect，需提供 SharedPreferences 桩。
  SharedPreferences.setMockInitialValues(<String, Object>{});
  // 首页分区读取车机开关，默认 false。
  ThemeController();

  testWidgets('startupRestored 未完成时不起播每日推荐，完成后只起播一次', (tester) async {
    debugDesktopFormFactorOverride = false;
    addTearDown(() => debugDesktopFormFactorOverride = null);
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final player = _FakePlayerController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomePage(
            api: _FakeMusicApi(),
            auth: _FakeAuthController(),
            player: player,
            cache: _FakeCache(),
            theme: ThemeController(),
            downloads: _FakeDownloadController(),
            localMusic: _FakeLocalMusicController(),
          ),
        ),
      ),
    );
    // 首页数据已到达（每日推荐 2 首），但启动恢复的门还关着。
    await tester.pumpAndSettle();
    expect(
      player.startupRestoredReads,
      greaterThan(0),
      reason: '消费前必须先 await 启动恢复信号（而不是同步读标志快照）',
    );
    expect(
      player.playedQueues,
      isEmpty,
      reason: '启动恢复未收尾前不得消费自启机会：此刻 hasRestoredPlaybackState '
          '还是快照值，先起播会被晚到的恢复整队覆盖',
    );

    // 门开（恢复落地：无快照 → hasRestoredPlaybackState 仍为 false）。
    // 起播链是「await 放行 → postFrame 回调 → delayed（移动端 0，Windows
    // 300ms）」，测试里没有持续调度的帧，必须逐段手动 pump 才能推到底。
    player.gate.complete();
    await tester.pump(); // 放行 await，注册 postFrame 回调
    // postFrame 回调只在帧末执行，而 addPostFrameCallback 本身不排帧
    // （实机上帧是连续调度的，测试里要显式排一帧）。
    tester.binding.scheduleFrame();
    await tester.pump(); // 帧末执行 postFrame 回调 → 注册 delayed
    // Windows 上起播还要多等 300ms（just_audio WinRT 线程就绪），假时钟直接推过去。
    await tester.pump(const Duration(milliseconds: 500));

    expect(
      player.playedQueues.length,
      1,
      reason: '恢复落地后应只起播一次（重入闸挡住重复消费）',
    );
    expect(player.playedQueues.single.first.hash, 'hash_1');
    expect(player.playedQueues.single.length, 2, reason: '每日推荐应整队替换');
    expect(player.resumeCalls, 0, reason: '无恢复状态应走每日推荐分支，而非续播');
  });

  testWidgets('指定歌单来源：起播歌单整队，而不是上次会话/每日推荐', (tester) async {
    _setUpTestView(tester);
    final player = _FakePlayerController()
      ..startupPlaySelection = const StartupPlaySelection(
        source: StartupPlaySource.playlist,
        targetId: 'pl_1',
        targetName: '测试歌单',
      );
    final api = _FakeMusicApi()..playlistResult = [_song(101), _song(102)];

    await _pumpHome(tester, player: player, api: api);
    await _passStartupGate(tester, player);

    expect(player.playedQueues.length, 1);
    expect(player.playedQueues.single.first.hash, 'hash_101');
    expect(
      player.playedQueues.single.length,
      2,
      reason: '指定歌单应整队替换，保留续播能力',
    );
    expect(player.resumeCalls, 0, reason: '指定来源优先于续播上次会话');
  });

  testWidgets('指定歌单拉取失败：回退续播上次会话', (tester) async {
    _setUpTestView(tester);
    final player = _FakePlayerController()
      ..hasRestoredPlaybackState = true
      ..startupPlaySelection = const StartupPlaySelection(
        source: StartupPlaySource.playlist,
        targetId: 'pl_1',
        targetName: '测试歌单',
      );
    final api = _FakeMusicApi()..playlistError = Exception('network');

    await _pumpHome(tester, player: player, api: api);
    await _passStartupGate(tester, player);

    expect(player.resumeCalls, 1, reason: '来源失败必须回退旧行为，不能静默不播');
    expect(player.playedQueues, isEmpty);
  });

  testWidgets('猜你喜欢来源：调用私人 FM 启动', (tester) async {
    _setUpTestView(tester);
    final player = _FakePlayerController()
      ..startupPlaySelection = const StartupPlaySelection(
        source: StartupPlaySource.personalFm,
      );

    await _pumpHome(tester, player: player, api: _FakeMusicApi());
    await _passStartupGate(tester, player);

    expect(player.personalFmCalls, 1);
    expect(player.playedQueues, isEmpty);
  });

  testWidgets('指定来源等待期间用户已手动起播：不顶掉用户操作', (tester) async {
    _setUpTestView(tester);
    final player = _FakePlayerController()
      ..isPlaying = true
      ..startupPlaySelection = const StartupPlaySelection(
        source: StartupPlaySource.dailyRecommend,
      );

    await _pumpHome(tester, player: player, api: _FakeMusicApi());
    await _passStartupGate(tester, player);

    expect(player.playedQueues, isEmpty, reason: '用户已经在播，不得整队替换');
    expect(player.resumeCalls, 0, reason: '回退分支同样不得顶掉用户操作');
  });

  testWidgets('每日推荐来源：缓存过期时不播旧数据，等今天的推荐到达再播', (tester) async {
    _setUpTestView(tester);
    final player = _FakePlayerController()
      ..startupPlaySelection = const StartupPlaySelection(
        source: StartupPlaySource.dailyRecommend,
      );
    final api = _FakeMusicApi()..dailyGate = Completer<DailyRecommend>();
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    final cache = _FakeCache(
      cachedJson: <String, dynamic>{
        // 与 _FakeAuthController.currentUserId 一致，通过归属校验。
        'ownerUid': 'test_uid',
        'daily': DailyRecommend(
          title: '每日推荐',
          songs: [_song(900)],
          fetchedAtMs: yesterday.millisecondsSinceEpoch,
        ).toCache(),
        'playlists': <Object>[],
      },
    );

    await _pumpHome(tester, player: player, api: api, cache: cache, settle: false);
    await _passStartupGate(tester, player);

    expect(
      player.playedQueues,
      isEmpty,
      reason: '磁盘里昨天的每日推荐不能被当成今天的播放',
    );

    // 今天的推荐到达：同一个自启机会此时才被消费。
    api.dailyGate!.complete(_FakeMusicApi.freshDaily());
    await tester.pump();
    tester.binding.scheduleFrame();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(player.playedQueues, hasLength(1));
    expect(player.playedQueues.single.first.hash, 'hash_1');
  });
}

void _setUpTestView(WidgetTester tester) {
  HomePageState.resetForTest();
  debugDesktopFormFactorOverride = false;
  addTearDown(() => debugDesktopFormFactorOverride = null);
  tester.view.physicalSize = const Size(800, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpHome(
  WidgetTester tester, {
  required _FakePlayerController player,
  required _FakeMusicApi api,
  _FakeCache? cache,
  bool settle = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: HomePage(
          // 测试间树会被复用：唯一 Key 强制每次用例拿到全新的 State
          // （否则上一条用例的 _latestHomeData 等实例状态会泄漏进来）。
          key: UniqueKey(),
          api: api,
          auth: _FakeAuthController(),
          player: player,
          cache: cache ?? _FakeCache(),
          theme: ThemeController(),
          downloads: _FakeDownloadController(),
          localMusic: _FakeLocalMusicController(),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    // 网络请求被刻意挂起时不能 pumpAndSettle：刷新均衡器动画会一直调度帧。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// 放行启动恢复门，并把「postFrame → delayed → 来源解析」的异步推到底。
Future<void> _passStartupGate(
  WidgetTester tester,
  _FakePlayerController player,
) async {
  player.gate.complete();
  await tester.pump();
  tester.binding.scheduleFrame();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  // 指定来源还要 await 歌单/榜单/FM：多推几帧让微任务链跑完。
  await tester.pump();
  await tester.pump();
}
