import 'dart:async';

import 'package:flutter/foundation.dart';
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
import 'package:shiyin_music/ui/car_display_viewport.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/app_shell.dart';
import 'package:shiyin_music/ui/pages/player_page.dart';
import 'package:shiyin_music/ui/player/player_route.dart';
import 'package:shiyin_music/ui/widgets/car_left_player_panel.dart';

/// 系统栏 inset 消费（issue #48）。
///
/// 车机的系统导航栏在横屏时可能竖着贴在屏幕左侧，而窗口处于 edge-to-edge 时
/// 会铺到它下面；车机布局最左边正是 30% 宽的播放面板，壳子不消费
/// `MediaQuery.padding` 就会被整块盖住（标题/歌手/最左控制键消失）。
///
/// 修复口径：壳子用 SafeArea 统一让位左右 inset，并把 inset 从子树
/// MediaQuery 里摘掉（避免内层 SafeArea 重复让位）。
class _FakeMusicApi implements MusicApi {
  List<Song> dailySongs = const [];
  List<Song> topSongsData = const [];
  List<PlaylistSummary> playlists = const [];

  @override
  Future<List<Song>> playlistSongs(
    String id, {
    int page = 1,
    int pageSize = 30,
    bool fetchAll = false,
  }) async => const [];

  @override
  Future<DailyRecommend> dailyRecommend() async =>
      DailyRecommend(title: '每日推荐', songs: dailySongs);

  @override
  Future<List<PlaylistSummary>> recommendedPlaylists({
    int categoryId = 0,
    int page = 1,
  }) async => playlists;

  @override
  Future<List<Song>> topSongs({int type = 21608, int page = 1}) async =>
      topSongsData;

  @override
  Future<List<RecommendedSongCard>> recommendedSongCards() async => const [];

  @override
  Future<List<RankCategory>> rankList({int withSong = 0}) async => const [];

  @override
  Future<List<Song>> newSongs({int rankId = 0, int page = 1}) async => const [];

  @override
  Future<List<FmStation>> fmRecommendedStations() async => const [];

  @override
  Future<List<FmClassGroup>> fmClassGroups() async => const [];

  @override
  Future<Map<String, FmImage>> fmImages(List<String> fmids) async => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier
    implements PlayerController {
  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  @override
  Song? currentSong;

  /// 播放页 `_syncKeepScreenOn` 会读这个开关。
  @override
  bool keepScreenOnEnabled = true;

  @override
  Future<void> setKeepScreenOnEnabled(bool enabled) async {
    keepScreenOnEnabled = enabled;
    notifyListeners();
  }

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

  @override
  bool autoPlayOnStartupEnabled = false;

  @override
  bool hasRestoredPlaybackState = false;

  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );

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
  List<PlaylistSummary> get createdPlaylists => const [];

  @override
  List<PlaylistSummary> get collectedPlaylists => const [];

  @override
  List<PlaylistSummary> get collectedAlbums => const [];

  @override
  PlaylistSummary? get likedPlaylist => null;

  @override
  int get likedCount => 0;

  @override
  UserProfile? get profile => null;

  @override
  UserVipInfo? get vipInfo => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCache implements CacheService {
  @override
  Future<CacheResult<T>?> read<T>(
    String key, {
    required T Function(Map<String, dynamic> json) decode,
    Duration ttl = const Duration(hours: 24),
  }) async => null;

  @override
  Future<void> write(String key, Map<String, dynamic> payload) async {}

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

Song _song(int i) =>
    Song(id: 'id_$i', title: '新歌$i', artist: '歌手$i', hash: 'hash_$i');

/// 按给定左右 inset 挂载移动形态壳子。
///
/// [inset] 非 null 时由它驱动 MediaQuery 的 padding（调用方持有、可在测试中途
/// 改值，用来模拟「进播放页时窗口才铺满整屏、inset 这时才出现」）；传 null 则
/// 用恒定的 [padding]。
Future<void> _pumpShell(
  WidgetTester tester, {
  required ThemeController theme,
  required EdgeInsets padding,
  Size size = const Size(900, 500),
  _FakePlayerController? player,
  _FakeAuthController? auth,
  ValueListenable<EdgeInsets>? inset,
  /// 非 null 时按 main.dart 的层级再包一层 [CarDisplayViewport]
  /// （车机显示缩放 / 上下留白），验证 inset 让位在变换之后依然成立。
  ({double scale, double marginTop, double marginBottom})? viewport,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final ValueListenable<EdgeInsets> insets;
  if (inset == null) {
    final own = ValueNotifier<EdgeInsets>(padding);
    addTearDown(own.dispose);
    insets = own;
  } else {
    insets = inset;
  }

  final api = _FakeMusicApi()
    ..dailySongs = List.generate(8, (i) => _song(i))
    ..topSongsData = List.generate(8, (i) => _song(100 + i))
    ..playlists = List.generate(
      6,
      (i) => PlaylistSummary(id: 'pl_$i', title: '歌单$i', coverUrl: null),
    );

  final shell = AppShell(
    api: api,
    auth: auth ?? _FakeAuthController(),
    player: player ?? _FakePlayerController(),
    cache: _FakeCache(),
    theme: theme,
    downloads: _FakeDownloadController(),
    localMusic: _FakeLocalMusicController(),
  );
  Widget withPadding(BuildContext context, Widget child) {
    return ValueListenableBuilder<EdgeInsets>(
      valueListenable: insets,
      child: child,
      builder: (context, value, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(padding: value, viewPadding: value),
        child: child!,
      ),
    );
  }

  await tester.pumpWidget(
    MaterialApp(
      builder: viewport == null
          ? null
          // 与 main.dart 同构：padding 在 viewport 之上，viewport 在 shell 之上。
          : (context, child) => withPadding(
              context,
              CarDisplayViewport.maybe(
                enabled: true,
                scale: viewport.scale,
                marginTop: viewport.marginTop,
                marginBottom: viewport.marginBottom,
                child: child ?? const SizedBox.shrink(),
              ),
            ),
      home: Builder(
        // viewport 分支里 padding 已经在 builder 层注入（与 main.dart 同构）；
        // 这里再注一次会把真实 inset 写回已折算的虚拟 MediaQuery，让物理让位
        // 被缩放多放大一次（60 → 69）。
        builder: (context) =>
            viewport == null ? withPadding(context, shell) : shell,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDesktopFormFactorOverride = false;
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  testWidgets('车机横屏：左右系统栏 inset 由壳子消费，左侧面板整体让位', (tester) async {
    final theme = ThemeController();
    await theme.load();
    await theme.setCarModeEnabled(true);
    addTearDown(() async {
      await theme.setCarModeEnabled(false);
    });

    await _pumpShell(
      tester,
      theme: theme,
      padding: const EdgeInsets.only(left: 60, right: 24),
    );

    // 面板（车机布局最左边、issue #48 被压住的那块）起点 = 左侧系统栏宽度。
    expect(tester.getTopLeft(find.byType(CarLeftPlayerPanel)).dx, 60);

    // 壳子整体也被系统栏让开，右侧同样收在 inset 之内。
    final shellRect = tester.getRect(find.byType(Scaffold).first);
    expect(shellRect.left, 60);
    expect(shellRect.right, 900 - 24);

    // inset 不能留给子树再消费一次（否则内层 SafeArea 会多让一条空白）。
    final innerPadding = MediaQuery.paddingOf(
      tester.element(find.byType(CarLeftPlayerPanel)),
    );
    expect(innerPadding.left, 0);
    expect(innerPadding.right, 0);
  });

  testWidgets('车机横屏无 inset：SafeArea 不产生任何位移（回归护栏）', (tester) async {
    final theme = ThemeController();
    await theme.load();
    await theme.setCarModeEnabled(true);
    addTearDown(() async {
      await theme.setCarModeEnabled(false);
    });

    await _pumpShell(tester, theme: theme, padding: EdgeInsets.zero);

    expect(tester.getTopLeft(find.byType(CarLeftPlayerPanel)).dx, 0);
    final shellRect = tester.getRect(find.byType(Scaffold).first);
    expect(shellRect.left, 0);
    expect(shellRect.right, 900);
  });

  testWidgets('竖屏同样消费左右系统栏（横屏手机侧边导航栏是同一类问题）', (tester) async {
    final theme = ThemeController();
    await theme.load();

    await _pumpShell(
      tester,
      theme: theme,
      padding: const EdgeInsets.only(left: 30, right: 30),
      size: const Size(400, 800),
    );

    final shellRect = tester.getRect(find.byType(Scaffold).first);
    expect(shellRect.left, 30);
    expect(shellRect.right, 370);
    expect(
      MediaQuery.paddingOf(tester.element(find.byType(Scaffold).first)).left,
      0,
    );
  });

  testWidgets('只让位左右：top/bottom inset 仍留给页面自己消费', (tester) async {
    final theme = ThemeController();
    await theme.load();
    await theme.setCarModeEnabled(true);
    addTearDown(() async {
      await theme.setCarModeEnabled(false);
    });

    await _pumpShell(
      tester,
      theme: theme,
      padding: const EdgeInsets.only(left: 60, top: 40, bottom: 24),
    );

    // 壳子只摘 left/right：top/bottom 必须原样保留（车机顶栏与左侧面板内部
    // 各自消费；壳子再生效一次就会多出一条空白）。
    final padding = MediaQuery.paddingOf(
      tester.element(find.byType(CarLeftPlayerPanel)),
    );
    expect(padding.left, 0);
    expect(padding.right, 0);
    expect(padding.top, 40);
    expect(padding.bottom, 24);
    // 壳子不被顶部 inset 下推（顶栏自己让位）。
    expect(tester.getTopLeft(find.byType(CarLeftPlayerPanel)).dy, 0);
  });

  testWidgets('issue #48 的真实路径：进播放页时窗口才铺满整屏，返回后壳子接住新出现的 inset', (tester) async {
    final theme = ThemeController();
    await theme.load();
    await theme.setCarModeEnabled(true);
    addTearDown(() async {
      await theme.setCarModeEnabled(false);
    });

    // 首次进入：窗口被系统按键条让开（1600 宽），Flutter 读不到任何 inset。
    // 这正是用户说的「第一次进入正常」。
    final inset = ValueNotifier<EdgeInsets>(EdgeInsets.zero);
    addTearDown(inset.dispose);
    final player = _FakePlayerController();
    final auth = _FakeAuthController();
    await _pumpShell(
      tester,
      theme: theme,
      player: player,
      auth: auth,
      padding: EdgeInsets.zero,
      inset: inset,
      size: const Size(1600, 900),
    );
    expect(tester.getRect(find.byType(CarLeftPlayerPanel)).left, 0);

    // 车机横屏走 DesktopPlayerPageRoute（根导航整屏覆盖）。
    final ctx = tester.element(find.byType(CarLeftPlayerPanel));
    final rootNav = Navigator.of(ctx, rootNavigator: true);
    unawaited(PlayerPageRoute.open<void>(ctx, player: player, auth: auth));
    await tester.pumpAndSettle();
    expect(find.byType(PlayerPage), findsOneWidget);

    // 旧实现在这一步把窗口切成 edge-to-edge 且永不回退：屏幕变成整屏
    // （1660 宽），左侧出现 60 的系统栏 inset。壳子在播放页底下收到新的
    // MediaQuery，必须即时让位，而不是停在首帧的布局上。
    tester.view.physicalSize = const Size(1660, 900);
    inset.value = const EdgeInsets.only(left: 60);
    await tester.pumpAndSettle();

    rootNav.pop();
    await tester.pumpAndSettle();
    expect(find.byType(PlayerPage), findsNothing);

    final panel = find.byType(CarLeftPlayerPanel);
    final afterReturn = tester.getRect(panel);
    // 面板整块站在系统栏右侧，右缘不出屏。
    expect(afterReturn.left, 60);
    expect(afterReturn.right, lessThanOrEqualTo(1660));
    expect(MediaQuery.paddingOf(tester.element(panel)).left, 0);
    // 壳子整体收在 inset 之内：左缘贴系统栏右沿，右缘贴屏幕右沿。
    final shellRect = tester.getRect(find.byType(Scaffold).first);
    expect(shellRect.left, 60);
    expect(shellRect.right, 1660);
  });

  testWidgets('车机显示缩放 / 上下留白开启时，让位在变换之后依然成立', (tester) async {
    final theme = ThemeController();
    await theme.load();
    await theme.setCarModeEnabled(true);
    addTearDown(() async {
      await theme.setCarModeEnabled(false);
    });

    // 真机路径：main.dart 把 CarDisplayViewport 包在壳子外面（缩放 115% +
    // 上下留白 20/10）。虚拟 MediaQuery 的 inset 会先除以 scale，再由变换
    // 乘回去，物理坐标必须仍等于系统栏宽度。
    await _pumpShell(
      tester,
      theme: theme,
      padding: const EdgeInsets.only(left: 60),
      size: const Size(960, 500),
      viewport: (scale: 1.15, marginTop: 20, marginBottom: 10),
    );

    final panel = find.byType(CarLeftPlayerPanel);
    expect(tester.getTopLeft(panel).dx, moreOrLessEquals(60, epsilon: 0.6));
    expect(tester.getTopLeft(panel).dy, moreOrLessEquals(20, epsilon: 0.6));
    expect(MediaQuery.paddingOf(tester.element(panel)).left, 0);
    // 面板没有跑出屏幕右边界。
    expect(tester.getRect(panel).right, lessThanOrEqualTo(960));
  });

  testWidgets('面板落在最小宽度档位时：可用宽度相同，修复后只是整体右移一个系统栏宽度', (tester) async {
    final theme = ThemeController();
    await theme.load();
    await theme.setCarModeEnabled(true);
    addTearDown(() async {
      await theme.setCarModeEnabled(false);
    });

    // 基线：窗口已被系统栏让开（用户说的「第一次进入正常」），padding=0。
    // 两侧都取 ≥960 逻辑宽，避开面板最小宽度档位（<960 → 320）的翻转；
    // 本例两侧的面板宽都被下限 380 兜住，所以「可用宽度相同」时逐像素等价。
    // 不在下限档位的宽屏上，面板按全屏宽的 30% 计算，会比首次进入最多宽
    // 0.3 × 系统栏宽度——那是既有设计（≈30% 屏宽），不是本修复引入的。
    await _pumpShell(
      tester,
      theme: theme,
      padding: EdgeInsets.zero,
      size: const Size(1000, 500),
    );
    final fitted = tester.getRect(find.byType(CarLeftPlayerPanel));

    // 修复后：窗口铺满整屏（edge-to-edge），左侧系统栏 60 由壳子消费。
    await _pumpShell(
      tester,
      theme: theme,
      padding: const EdgeInsets.only(left: 60),
      size: const Size(1060, 500),
    );
    final fixed = tester.getRect(find.byType(CarLeftPlayerPanel));

    // 可用宽度相同 → 面板宽度一致；整块正好右移一个系统栏宽度。
    expect(fixed.width, moreOrLessEquals(fitted.width, epsilon: 0.5));
    expect(fixed.left - fitted.left, moreOrLessEquals(60, epsilon: 0.5));
    expect(fixed.right, moreOrLessEquals(fitted.right + 60, epsilon: 0.5));
    expect(fixed.right, lessThanOrEqualTo(1060));
  });
}
