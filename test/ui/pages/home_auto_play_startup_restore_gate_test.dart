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
  @override
  Future<DailyRecommend> dailyRecommend() async {
    return DailyRecommend(title: '每日推荐', songs: [_song(1), _song(2)]);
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

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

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
  @override
  Future<CacheResult<T>?> read<T>(
    String key, {
    required T Function(Map<String, dynamic> json) decode,
    Duration ttl = const Duration(hours: 24),
  }) async {
    return null;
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
}
