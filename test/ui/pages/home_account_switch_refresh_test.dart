// 切号后首页必须整块「换人」：回归「切换账号后首页仍是上一个账号的数据」。
//
// 修复前的两条根因（两条都必须有回归，否则只修一半）：
// 1. `_handleAuthChanged` 只调 `loadIfNeverLoaded()`，而切号时基类的 `_future`
//    早已有值——它是 no-op，首页因此一直停在上一账号的每日推荐/推荐歌单上，
//    只有用户手动下拉刷新才会变；
// 2. 首页缓存既没有账号归属（static `_cachedData` 跨 State 保活），磁盘 key 也
//    是全局的 `cache_home`，个性化内容（每日推荐/推荐歌单/推荐卡片）会在切号后
//    的冷启动里被直接读出来上屏。
//
// 同时守住反向风险：**同一账号**的普通通知（点赞翻转、资料刷新、VIP 回调）
// 绝不能触发首页重拉，否则每点一次红心就整页刷新一次。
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

Song _song(String tag) => Song(
      id: 'id_$tag',
      title: tag,
      artist: '歌手_$tag',
      hash: 'hash_$tag',
    );

/// 会随「当前账号」改变返回内容的假 API：请求计数用来断言「到底重取了没有」。
class _TaggedApi implements MusicApi {
  /// 当前账号的标签：切号时由用例改掉，模拟服务端按会话返回不同推荐。
  String tag = 'A';

  int dailyCalls = 0;
  int personalFmCalls = 0;

  /// 非 null 时 dailyRecommend 挂起：让首帧停在「还没有网络数据」的状态，
  /// 用来验证首帧到底画的是谁的缓存。
  Completer<void>? dailyGate;

  @override
  Future<DailyRecommend> dailyRecommend() async {
    dailyCalls++;
    final gate = dailyGate;
    if (gate != null) await gate.future;
    return DailyRecommend(title: '每日推荐', songs: [_song('$tag-daily')]);
  }

  @override
  Future<List<PlaylistSummary>> recommendedPlaylists({
    int categoryId = 0,
    int page = 1,
  }) async =>
      const [];

  @override
  Future<List<Song>> topSongs({int type = 21608, int page = 1}) async =>
      const [];

  @override
  Future<List<RecommendedSongCard>> recommendedSongCards() async => const [];

  @override
  Future<List<Song>> personalFm({
    String? hash,
    String? songId,
    int? playtime,
    bool isOverplay = false,
  }) async {
    personalFmCalls++;
    return [_song('$tag-fm')];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 记录读/写/删 key 的假缓存：首页缓存的单槽语义（换人先删再重载）由它验证。
class _RecordingCache implements CacheService {
  final List<String> readKeys = <String>[];
  final List<String> writeKeys = <String>[];
  final List<String> removedKeys = <String>[];

  @override
  Future<CacheResult<T>?> read<T>(
    String key, {
    required T Function(Map<String, dynamic> json) decode,
    Duration ttl = const Duration(hours: 24),
  }) async {
    readKeys.add(key);
    return null;
  }

  @override
  Future<void> write(String key, Map<String, dynamic> payload) async {
    writeKeys.add(key);
  }

  @override
  Future<void> remove(String key) async {
    removedKeys.add(key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 可在用例里改身份的假 auth：`switchTo` 复刻真实控制器「身份落定后 notify」。
class _SwitchableAuth extends ChangeNotifier implements AuthController {
  _SwitchableAuth(this._uid);

  String? _uid;

  @override
  String? get currentUserId => _uid;

  @override
  bool get isLoggedIn => _uid != null;

  /// 身份修订号：切号/登出都会 +1（与 AuthController 语义一致）。
  @override
  int identityRevision = 0;

  @override
  bool isRestoring = false;

  @override
  bool isLiked(Song song) => false;

  @override
  Future<void> toggleLike(Song song) async {}

  @override
  int get likedCount => 0;

  @override
  UserProfile? get profile => null;

  @override
  UserVipInfo? get vipInfo => null;

  /// 切号/登出：改身份 + 修订号 +1 + 通知（与 AuthController 成功路径同构）。
  void switchTo(String? uid) {
    _uid = uid;
    identityRevision++;
    notifyListeners();
  }

  /// 切号失败回滚：userId 变回原值，但修订号仍然 +1（AuthController 在
  /// `_rollbackSwitch` 里就是这么做的）——首页必须据此重新同步。
  void rollbackTo(String? uid) {
    _uid = uid;
    identityRevision++;
    notifyListeners();
  }

  /// 同一账号的普通通知（点赞翻转、refreshProfile 完成、VIP 回调）。
  void notifySameAccount() => notifyListeners();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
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
  List<Song> queue = const [];

  @override
  final ValueNotifier<Duration> positionListenable =
      ValueNotifier(Duration.zero);
  @override
  Duration get duration => Duration.zero;
  @override
  Duration get position => Duration.zero;
  @override
  String? errorMessage;
  @override
  bool get isPreparing => false;
  @override
  bool autoPlayOnStartupEnabled = false;
  @override
  bool hasRestoredPlaybackState = false;

  @override
  Future<void> togglePlay() async {
    isPlaying = !isPlaying;
    notifyListeners();
  }

  @override
  void resetPersonalFmForAccountSwitch() {
    isPersonalFmActive = false;
    isLoadingPersonalFm = false;
    notifyListeners();
  }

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
    currentSong = song;
    if (queue != null) this.queue = queue;
    isPlaying = true;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadController extends ChangeNotifier
    implements DownloadController {
  @override
  List<Song> get downloadedSongs => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLocalMusicController extends ChangeNotifier
    implements LocalMusicController {
  @override
  List<Song> get songs => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  ThemeController();

  Future<void> pumpHome(
    WidgetTester tester, {
    required MusicApi api,
    required AuthController auth,
    required CacheService cache,
    PlayerController? player,
  }) async {
    debugDesktopFormFactorOverride = false;
    addTearDown(() => debugDesktopFormFactorOverride = null);
    tester.view.physicalSize = const Size(400, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomePage(
            api: api,
            auth: auth,
            player: player ?? _FakePlayerController(),
            cache: cache,
            theme: ThemeController(),
            downloads: _FakeDownloadController(),
            localMusic: _FakeLocalMusicController(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('切号后首页与「猜你喜欢」预览都按新账号重取，旧缓存先被清掉',
      (tester) async {
    final api = _TaggedApi();
    final auth = _SwitchableAuth('1001');
    final cache = _RecordingCache();
    addTearDown(auth.dispose);

    await pumpHome(tester, api: api, auth: auth, cache: cache);

    // 账号 A 的初始数据：首页一次、预览一次。
    expect(api.dailyCalls, 1);
    expect(api.personalFmCalls, 1);
    expect(find.text('A-fm'), findsOneWidget, reason: '卡片应展示 A 的预览歌');
    expect(cache.writeKeys, contains(CacheService.homeCacheKey));

    // 切到账号 B：服务端开始返回 B 的内容。
    api.tag = 'B';
    auth.switchTo('1002');
    await tester.pumpAndSettle();

    expect(
      api.dailyCalls,
      2,
      reason: '切号后首页必须重新拉取（loadIfNeverLoaded 在已有 _future 时是 no-op，'
          '正是「切号后首页不刷新」的根因）',
    );
    expect(
      api.personalFmCalls,
      2,
      reason: '「猜你喜欢」预览属于上一个账号，必须为新账号重取',
    );
    expect(find.text('B-fm'), findsOneWidget);
    expect(
      find.text('A-fm'),
      findsNothing,
      reason: '旧账号的预览歌不得留在新账号的卡片上',
    );
    expect(
      cache.removedKeys,
      contains(CacheService.homeCacheKey),
      reason: '首页缓存是单槽：换人必须先删，否则冷启动会把上一个账号的'
          '个性化推荐读出来上屏',
    );
  });

  testWidgets('同一账号的普通通知（点赞/资料刷新）不触发首页重拉', (tester) async {
    final api = _TaggedApi();
    final auth = _SwitchableAuth('1001');
    final cache = _RecordingCache();
    addTearDown(auth.dispose);

    await pumpHome(tester, api: api, auth: auth, cache: cache);
    expect(api.dailyCalls, 1);
    expect(api.personalFmCalls, 1);

    // 点赞翻转、refreshProfile 完成、VIP 领取回调都会 notify，但身份没变。
    auth.notifySameAccount();
    auth.notifySameAccount();
    await tester.pumpAndSettle();

    expect(api.dailyCalls, 1, reason: '身份没变就不能重拉首页');
    expect(api.personalFmCalls, 1, reason: '预览批次也不能被重复预取');
  });

  testWidgets('内存缓存属于别的账号时：新实例首帧也不许画出它的数据', (tester) async {
    final api = _TaggedApi();
    final cache = _RecordingCache();

    // 账号 A 先把数据加载进静态内存缓存。
    final authA = _SwitchableAuth('1001');
    addTearDown(authA.dispose);
    await pumpHome(tester, api: api, auth: authA, cache: cache);
    expect(find.text('A-daily'), findsOneWidget);

    // 模拟桌面骨架 LRU 淘汰首页（State 销毁）后换到账号 B 再进来：
    // 静态 `_cachedData` 里仍是 A 的数据，但归属校验必须让它「视同无缓存」。
    await tester.pumpWidget(const SizedBox.shrink());
    api.tag = 'B';
    // 让新实例的首次网络请求挂起：首帧必须停在「无数据」而不是直接画出
    // 静态缓存里 A 的数据。
    api.dailyGate = Completer<void>();
    final authB = _SwitchableAuth('1002');
    addTearDown(authB.dispose);
    debugDesktopFormFactorOverride = false;
    addTearDown(() => debugDesktopFormFactorOverride = null);
    tester.view.physicalSize = const Size(400, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomePage(
            key: const ValueKey('home-b'),
            api: api,
            auth: authB,
            player: _FakePlayerController(),
            cache: cache,
            theme: ThemeController(),
            downloads: _FakeDownloadController(),
            localMusic: _FakeLocalMusicController(),
          ),
        ),
      ),
    );
    // 首帧（网络还没回来）：绝不能直接画出 A 的数据。
    await tester.pump();
    expect(
      find.text('A-daily'),
      findsNothing,
      reason: 'build 里不能绕过归属校验直接读静态 _cachedData',
    );

    // 放行网络：B 的数据到达后正常上屏。
    api.dailyGate!.complete();
    api.dailyGate = null;
    await tester.pumpAndSettle();
    expect(find.text('B-daily'), findsOneWidget);
    expect(find.text('A-daily'), findsNothing);
  });

  testWidgets('私人 FM 在播时切号：会话退出，新账号预览照常预取', (tester) async {
    final api = _TaggedApi();
    final auth = _SwitchableAuth('1001');
    final cache = _RecordingCache();
    addTearDown(auth.dispose);
    final player = _FakePlayerController()..isPersonalFmActive = true;

    await pumpHome(
      tester,
      api: api,
      auth: auth,
      cache: cache,
      player: player,
    );
    // FM 会话进行中不预取预览（卡片展示当前 FM 歌曲）。
    expect(api.personalFmCalls, 0);

    auth.switchTo('1002');
    await tester.pumpAndSettle();

    expect(
      player.isPersonalFmActive,
      isFalse,
      reason: '切号必须退出上一个账号的 FM 会话（否则会用新账号续拉旧队列）',
    );
    expect(
      api.personalFmCalls,
      1,
      reason: '会话退出后，新账号的「猜你喜欢」预览要能正常预取',
    );
  });

  testWidgets('切号失败回滚（userId 不变、修订号+1）也会重新同步首页', (tester) async {
    final api = _TaggedApi();
    final auth = _SwitchableAuth('1001');
    final cache = _RecordingCache();
    addTearDown(auth.dispose);

    await pumpHome(tester, api: api, auth: auth, cache: cache);
    expect(api.dailyCalls, 1);
    expect(api.personalFmCalls, 1);

    // 回滚：userId 仍是 1001，但身份修订号 +1。切号窗口里客户端已经用过新
    // 账号的凭证，可能落地过属于新账号的数据，只比 userId 的判据会漏掉。
    auth.rollbackTo('1001');
    await tester.pumpAndSettle();

    expect(api.dailyCalls, 2, reason: '回滚后必须重新同步回原账号');
    expect(api.personalFmCalls, 2);
  });

  testWidgets('登出（身份变空）清掉上一个账号的猜你喜欢预览', (tester) async {
    final api = _TaggedApi();
    final auth = _SwitchableAuth('1001');
    final cache = _RecordingCache();
    addTearDown(auth.dispose);

    await pumpHome(tester, api: api, auth: auth, cache: cache);
    expect(find.text('A-fm'), findsOneWidget);

    auth.switchTo(null);
    await tester.pumpAndSettle();

    expect(
      find.text('A-fm'),
      findsNothing,
      reason: '登出后不得把上一个账号的口味留在首页卡片上',
    );
  });
}
