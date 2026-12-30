// 「我的」页分组折叠与布局切换的回归测试：
//
// 1. **伸缩**（issue #43）：持久化为折叠时，页面首帧必须已经是折叠后的布局。
// 2. **间距**：折叠态相邻分组标题之间等距。
// 3. **布局**：概念版分组（云盘、听歌时光机做成可折叠分组）与顶部卡片
//    （两者并入快捷网格）两套布局可即时切换。
// 4. **已下线入口**：关注消息与视频收藏不再出现在「我的」页。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/local_music_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/library_layout.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/library_page.dart';
import 'package:shiyin_music/ui/pages/library_section_controller.dart';

/// 分组全部收起（持久化值）。
const String _allCollapsed =
    '{"created":false,"collected":false,"albums":false,"cloud":false,"timeMachine":false}';

class _FakeMusicApi implements MusicApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  // 移动端形态下新打开的子页面会挂 MiniPlayer，需给出"无当前歌曲"的最小实现。
  @override
  Song? get currentSong => null;

  @override
  bool get isPlaying => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  _FakeAuthController({
    this.loggedIn = true,
    this.userId = 'test_uid',
    this.likedCountValue = 0,
  });

  bool loggedIn;
  String? userId;
  int likedCountValue;

  @override
  bool isRestoring = false;
  @override
  bool get isLoggedIn => loggedIn;
  @override
  String? get currentUserId => userId;
  @override
  int identityRevision = 0;
  @override
  List<PlaylistSummary> get createdPlaylists => List.generate(
    3,
    (i) => PlaylistSummary(id: 'c_$i', title: '创建歌单$i', coverUrl: null),
  );
  @override
  List<PlaylistSummary> get collectedPlaylists => List.generate(
    2,
    (i) => PlaylistSummary(id: 'k_$i', title: '收藏歌单$i', coverUrl: null),
  );
  // 专辑分组只在非空时才出现，这里留空让页面固定三个歌单分组，间距断言更稳定。
  @override
  List<PlaylistSummary> get collectedAlbums => const [];
  @override
  PlaylistSummary? get likedPlaylist => null;
  @override
  int get likedCount => likedCountValue;
  @override
  UserProfile? get profile => null;
  @override
  UserVipInfo? get vipInfo => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  /// 模拟登录 / 切号 / 登出并通知监听者。
  void updateIdentity({required bool loggedIn, String? userId, int? revision}) {
    this.loggedIn = loggedIn;
    this.userId = userId;
    if (revision != null) identityRevision = revision;
    notifyListeners();
  }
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

/// 记录是否被无参调用 favoriteCount 的 API 替身。
///
/// `/favorite/count` 的 mixsongids 必填非空且语义是按歌曲取收藏数，Library 页
/// 不应调用它来取用户收藏总数（若误调用会返回 999，便于断言暴露）。
class _TrackingFavoriteApi extends _FakeMusicApi {
  int favoriteCalls = 0;

  @override
  Future<Map<String, dynamic>> favoriteCount({String mixSongIds = ''}) async {
    favoriteCalls++;
    return <String, dynamic>{'count': 999};
  }
}

Future<void> _pumpLibrary(
  WidgetTester tester, {
  MusicApi? api,
  _FakeAuthController? auth,
  ThemeController? theme,
}) async {
  final themeController = theme ?? ThemeController();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LibraryPage(
          api: api ?? _FakeMusicApi(),
          auth: auth ?? _FakeAuthController(),
          player: _FakePlayerController(),
          downloads: _FakeDownloadController(),
          theme: themeController,
          localMusic: _FakeLocalMusicController(),
        ),
      ),
    ),
  );
}

/// 快捷区里所有可能出现的入口（顺序即页面中的排列顺序）。
const List<String> _quickTileKeys = [
  'library-quick-tile-favorite',
  'library-quick-tile-recent',
  'library-quick-tile-local',
  'library-quick-tile-downloads',
  'library-quick-tile-cloud',
  'library-quick-tile-time-machine',
];

/// 当前页面上出现的快捷卡片：key → 尺寸 / 位置。
Map<String, Rect> _presentQuickTiles(WidgetTester tester) {
  final result = <String, Rect>{};
  for (final key in _quickTileKeys) {
    final finder = find.byKey(ValueKey(key));
    if (finder.evaluate().isNotEmpty) {
      result[key] = tester.getRect(finder);
    }
  }
  return result;
}

/// 断言：快捷区所有出现过的卡片严格等宽等高。
void _expectUniformQuickTiles(WidgetTester tester, {required int count}) {
  final tiles = _presentQuickTiles(tester);
  expect(tiles.length, count, reason: '快捷区卡片数量应为 $count：${tiles.keys}');
  final first = tiles.values.first;
  for (final entry in tiles.entries) {
    expect(
      entry.value.size.width,
      closeTo(first.width, 0.01),
      reason: '${entry.key} 宽度应与 ${tiles.keys.first} 一致',
    );
    expect(
      entry.value.size.height,
      closeTo(first.height, 0.01),
      reason: '${entry.key} 高度应与 ${tiles.keys.first} 一致',
    );
  }
}

double _titleTop(WidgetTester tester, String title) =>
    tester.getRect(find.text(title)).top;

/// 该行所属分组的**可见**内容高度（AnimatedCrossFade 折叠时高度为 0）。
///
/// 注意不能用行文字的 rect 高度判断：AnimatedCrossFade 为了做尺寸插值
/// 会把隐藏的子节点也布局一遍，文字仍有 20 的正常高度。
double _contentHeight(WidgetTester tester, String rowText) {
  final finder = find.ancestor(
    of: find.text(rowText),
    matching: find.byType(AnimatedCrossFade),
  );
  if (finder.evaluate().isEmpty) return -1;
  return tester.getSize(finder.first).height;
}

void _usePhoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUp(() {
    // 本文件默认覆盖移动端布局断言；PC 端行为在末尾单独分组覆盖。
    debugDesktopFormFactorOverride = false;
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LibrarySectionController.resetCacheForTest();
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
    LibrarySectionController.resetCacheForTest();
  });

  testWidgets('持久化为折叠时，首帧就是折叠布局（不再展开一次再收起）', (tester) async {
    _usePhoneSize(tester);

    SharedPreferences.setMockInitialValues(<String, Object>{
      kLibrarySectionExpandedPrefKey: _allCollapsed,
    });
    // main() 在 runApp 之前做的事：预读折叠状态。
    await LibrarySectionController.prime();

    await _pumpLibrary(tester);
    final firstFrame = _titleTop(tester, '我收藏的歌单');
    final firstFrameRowHeight = _contentHeight(tester, '创建歌单0');

    await tester.pumpAndSettle();
    final settled = _titleTop(tester, '我收藏的歌单');

    // 首帧 == 稳定态：没有任何可演的东西，AnimatedCrossFade 也不会跑。
    expect(firstFrame, settled);
    expect(firstFrameRowHeight, 0);
  });

  testWidgets('未预读时仍能异步读回（旧路径不回归）', (tester) async {
    _usePhoneSize(tester);

    SharedPreferences.setMockInitialValues(<String, Object>{
      kLibrarySectionExpandedPrefKey: _allCollapsed,
    });
    // 故意不 prime：走 initState 里的异步读盘。
    await _pumpLibrary(tester);
    await tester.pumpAndSettle();

    // 读盘结果仍要落到界面上：折叠分组的内容不可见。
    expect(_contentHeight(tester, '创建歌单0'), 0);
    expect(find.text('我创建的歌单'), findsOneWidget);
  });

  testWidgets('折叠态相邻分组的标题间距等距', (tester) async {
    _usePhoneSize(tester);

    SharedPreferences.setMockInitialValues(<String, Object>{
      kLibrarySectionExpandedPrefKey: _allCollapsed,
    });
    await LibrarySectionController.prime();
    await _pumpLibrary(tester);
    await tester.pumpAndSettle();

    final created = _titleTop(tester, '我创建的歌单');
    final collected = _titleTop(tester, '我收藏的歌单');
    final cloud = _titleTop(tester, '我的云盘');

    final gapWithIcons = collected - created; // 标题行带 IconButton 的分组
    final gapPlain = cloud - collected; // 纯文字分组

    // 两种分组的标题行现在同高：间距必须一致（改动前是 70 / 62）。
    expect(gapWithIcons, closeTo(gapPlain, 0.5));
    // 且不能回到改动前的宽松节奏（纯文字分组 62）。
    expect(gapPlain, lessThan(62));
  });

  testWidgets('展开态内容与标题之间留白，折叠后不留空转', (tester) async {
    _usePhoneSize(tester);

    SharedPreferences.setMockInitialValues(<String, Object>{
      kLibrarySectionExpandedPrefKey: _allCollapsed,
    });
    await LibrarySectionController.prime();
    await _pumpLibrary(tester);
    await tester.pumpAndSettle();

    final collapsedTitle = _titleTop(tester, '我收藏的歌单');

    // 点开「我创建的歌单」：内容出现，标题不动，且内容与下一个标题之间
    // 留有固定间距（内容留白 8 + 分组间距 4 + 下个标题上内边距 4 = 16），
    // 不会贴死。
    await tester.tap(find.text('我创建的歌单'));
    await tester.pumpAndSettle();
    expect(_contentHeight(tester, '创建歌单0'), greaterThan(0));
    expect(_titleTop(tester, '我创建的歌单'), lessThan(_titleTop(tester, '我收藏的歌单')));
    final contentBottom = tester
        .getRect(
          find
              .ancestor(
                of: find.text('创建歌单0'),
                matching: find.byType(AnimatedCrossFade),
              )
              .first,
        )
        .bottom;
    expect(_titleTop(tester, '我收藏的歌单') - contentBottom, closeTo(16, 0.5));

    // 再收起：回到折叠布局，间距与点开前一致。
    await tester.tap(find.text('我创建的歌单'));
    await tester.pumpAndSettle();
    expect(_contentHeight(tester, '创建歌单0'), 0);
    expect(_titleTop(tester, '我收藏的歌单'), collapsedTitle);
  });

  group('收藏数量与已下线入口', () {
    testWidgets(
      '登录时收藏磁贴展示 auth.likedCount、不无参调用 favoriteCount，且不显示关注消息 / 视频收藏',
      (tester) async {
        _usePhoneSize(tester);

        final api = _TrackingFavoriteApi();
        final auth = _FakeAuthController(likedCountValue: 3);
        await _pumpLibrary(tester, api: api, auth: auth);
        await tester.pumpAndSettle();

        // /favorite/count 的 mixsongids 必填非空，不能无参取用户收藏总数。
        expect(api.favoriteCalls, 0);
        expect(find.text('3 首'), findsOneWidget);
        expect(find.text('999 首'), findsNothing);
        expect(find.text('关注消息'), findsNothing);
        expect(find.text('视频收藏'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('未登录时收藏数量仍取 auth.likedCount，不请求计数接口，也无关注 / 视频入口', (
      tester,
    ) async {
      final api = _TrackingFavoriteApi();
      final auth = _FakeAuthController(
        loggedIn: false,
        userId: null,
        likedCountValue: 3,
      );
      await _pumpLibrary(tester, api: api, auth: auth);
      await tester.pumpAndSettle();

      expect(api.favoriteCalls, 0);
      expect(find.text('3 首'), findsOneWidget);
      expect(find.text('999 首'), findsNothing);
      expect(find.text('关注消息'), findsNothing);
      expect(find.text('视频收藏'), findsNothing);
    });

    testWidgets('登录 / 切换账号 / 登出时收藏数量随 auth 更新，两个入口始终不出现', (tester) async {
      _usePhoneSize(tester);

      final api = _TrackingFavoriteApi();
      final auth = _FakeAuthController(
        loggedIn: true,
        userId: 'u1',
        likedCountValue: 2,
      );
      await _pumpLibrary(tester, api: api, auth: auth);
      await tester.pumpAndSettle();
      expect(find.text('2 首'), findsOneWidget);
      expect(find.text('关注消息'), findsNothing);
      expect(find.text('视频收藏'), findsNothing);

      // 切号：同一登录态、换账号与喜欢数量。
      auth.likedCountValue = 5;
      auth.updateIdentity(loggedIn: true, userId: 'u2', revision: 1);
      await tester.pumpAndSettle();
      expect(find.text('5 首'), findsOneWidget);
      expect(find.text('2 首'), findsNothing);

      // 登出：计数仍来自 auth.likedCount，入口不出现。
      auth.updateIdentity(loggedIn: false, userId: null, revision: 2);
      await tester.pumpAndSettle();
      expect(find.text('5 首'), findsOneWidget);
      expect(find.text('关注消息'), findsNothing);
      expect(find.text('视频收藏'), findsNothing);

      // 重新登录：数量恢复更新，入口仍不出现。
      auth
        ..likedCountValue = 7
        ..updateIdentity(loggedIn: true, userId: 'u3', revision: 3);
      await tester.pumpAndSettle();
      expect(find.text('7 首'), findsOneWidget);
      expect(find.text('关注消息'), findsNothing);
      expect(find.text('视频收藏'), findsNothing);
      expect(api.favoriteCalls, 0);
    });

    testWidgets('宽屏下收藏数量正常展示且不溢出，无关注 / 视频入口', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _TrackingFavoriteApi();
      await _pumpLibrary(
        tester,
        api: api,
        auth: _FakeAuthController(likedCountValue: 99),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(api.favoriteCalls, 0);
      expect(find.text('99 首'), findsOneWidget);
      expect(find.text('关注消息'), findsNothing);
      expect(find.text('视频收藏'), findsNothing);
    });
  });

  group('两套「我的」页布局', () {
    testWidgets('默认概念版布局：快捷区仅 4 张卡片，云盘与听歌时光机成为可折叠分组', (tester) async {
      _usePhoneSize(tester);
      final theme = ThemeController();
      await theme.load();
      expect(theme.libraryLayout, LibraryLayout.concept);

      await _pumpLibrary(tester, theme: theme);
      await tester.pumpAndSettle();

      _expectUniformQuickTiles(tester, count: 4);
      final tiles = _presentQuickTiles(tester);
      expect(tiles['library-quick-tile-favorite']!.size, const Size(176, 68));
      expect(tiles.containsKey('library-quick-tile-cloud'), isFalse);
      expect(tiles.containsKey('library-quick-tile-time-machine'), isFalse);

      // 云盘 / 听歌时光机作为独立分组存在，不再是快捷卡片。
      expect(
        find.byKey(const ValueKey('library-section-time-machine')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('library-section-cloud')),
        findsOneWidget,
      );
      // 分组标题 + 分组入口卡片各出现一次。
      expect(find.text('听歌时光机'), findsNWidgets(2));
      expect(find.text('我的云盘'), findsOneWidget);
      expect(find.text('云盘音乐'), findsOneWidget);

      // 听歌时光机分组位于「我创建的歌单」之前，云盘分组保留在歌单区之后。
      final timeMachineEntry = tester.getRect(
        find.byKey(const ValueKey('library-section-time-machine')),
      );
      final createdTop = _titleTop(tester, '我创建的歌单');
      expect(timeMachineEntry.bottom, lessThan(createdTop));
      expect(_titleTop(tester, '我的云盘'), greaterThan(createdTop));

      expect(find.text('关注消息'), findsNothing);
      expect(find.text('视频收藏'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('顶部卡片布局：手机宽度下 6 张卡片等宽等高，末行为「云盘 + 听歌时光机」', (tester) async {
      _usePhoneSize(tester);
      final theme = ThemeController();
      await theme.load();
      await theme.setLibraryLayout(LibraryLayout.cards);

      await _pumpLibrary(tester, theme: theme);
      await tester.pumpAndSettle();

      _expectUniformQuickTiles(tester, count: 6);
      final tiles = _presentQuickTiles(tester);
      expect(tiles['library-quick-tile-favorite']!.size, const Size(176, 68));

      // 两列：每行两张，同一行的卡片顶边对齐，行内间距 12。
      const rowPairs = [
        ('library-quick-tile-favorite', 'library-quick-tile-recent'),
        ('library-quick-tile-local', 'library-quick-tile-downloads'),
        ('library-quick-tile-cloud', 'library-quick-tile-time-machine'),
      ];
      for (final (left, right) in rowPairs) {
        expect(tiles[left]!.top, closeTo(tiles[right]!.top, 0.01));
        expect(tiles[right]!.left - tiles[left]!.right, closeTo(12, 0.01));
      }
      // 云盘在左列、听歌时光机在右列，与上方两列严格对齐。
      expect(
        tiles['library-quick-tile-cloud']!.left,
        closeTo(tiles['library-quick-tile-favorite']!.left, 0.01),
      );
      expect(
        tiles['library-quick-tile-time-machine']!.left,
        closeTo(tiles['library-quick-tile-recent']!.left, 0.01),
      );
      expect(
        tiles['library-quick-tile-time-machine']!.size,
        const Size(176, 68),
      );
      // 两者已在快捷区，不再出现独立分组。
      expect(find.byKey(const ValueKey('library-section-cloud')), findsNothing);
      expect(
        find.byKey(const ValueKey('library-section-time-machine')),
        findsNothing,
      );
      expect(find.text('我的云盘'), findsNothing);
      expect(find.text('本地'), findsOneWidget);
      expect(find.text('已下载'), findsOneWidget);
      expect(find.text('听歌时光机'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('切换布局立即生效：概念版 4 张 ↔ 卡片 6 张，分组与卡片互换', (tester) async {
      _usePhoneSize(tester);
      SharedPreferences.setMockInitialValues(<String, Object>{
        kLibrarySectionExpandedPrefKey: _allCollapsed,
      });
      await LibrarySectionController.prime();
      final theme = ThemeController();
      await theme.load();

      await _pumpLibrary(tester, theme: theme);
      await tester.pumpAndSettle();
      _expectUniformQuickTiles(tester, count: 4);
      expect(
        find.byKey(const ValueKey('library-section-cloud')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('library-section-time-machine')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('library-quick-tile-cloud')),
        findsNothing,
      );

      await theme.setLibraryLayout(LibraryLayout.cards);
      await tester.pumpAndSettle();
      _expectUniformQuickTiles(tester, count: 6);
      expect(
        _presentQuickTiles(tester)['library-quick-tile-cloud']!.size,
        const Size(176, 68),
      );
      expect(find.byKey(const ValueKey('library-section-cloud')), findsNothing);
      expect(
        find.byKey(const ValueKey('library-section-time-machine')),
        findsNothing,
      );
      final tiles = _presentQuickTiles(tester);
      expect(
        tiles['library-quick-tile-time-machine']!.top,
        closeTo(tiles['library-quick-tile-cloud']!.top, 0.01),
      );

      await theme.setLibraryLayout(LibraryLayout.concept);
      await tester.pumpAndSettle();
      _expectUniformQuickTiles(tester, count: 4);
      expect(
        find.byKey(const ValueKey('library-section-cloud')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('library-section-time-machine')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('library-quick-tile-time-machine')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('未登录 + 概念版：仅 4 张卡片、无听歌时光机分组，云盘分组保留', (tester) async {
      _usePhoneSize(tester);
      final theme = ThemeController();
      await theme.load();
      final auth = _FakeAuthController(
        loggedIn: false,
        userId: null,
        likedCountValue: 1,
      );

      await _pumpLibrary(tester, theme: theme, auth: auth);
      await tester.pumpAndSettle();

      _expectUniformQuickTiles(tester, count: 4);
      expect(find.text('关注消息'), findsNothing);
      expect(find.text('视频收藏'), findsNothing);
      expect(find.text('听歌时光机'), findsNothing);
      expect(
        find.byKey(const ValueKey('library-section-time-machine')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('library-section-cloud')),
        findsOneWidget,
      );
      expect(find.text('我的云盘'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未登录 + 顶部卡片：5 张卡片等宽等高，仅云盘并入快捷区', (tester) async {
      _usePhoneSize(tester);
      final theme = ThemeController();
      await theme.load();
      await theme.setLibraryLayout(LibraryLayout.cards);
      final auth = _FakeAuthController(
        loggedIn: false,
        userId: null,
        likedCountValue: 1,
      );

      await _pumpLibrary(tester, theme: theme, auth: auth);
      await tester.pumpAndSettle();

      _expectUniformQuickTiles(tester, count: 5);
      final tiles = _presentQuickTiles(tester);
      expect(tiles['library-quick-tile-cloud']!.size, const Size(176, 68));
      expect(find.text('关注消息'), findsNothing);
      expect(find.text('视频收藏'), findsNothing);
      expect(find.text('听歌时光机'), findsNothing);
      expect(find.text('我的云盘'), findsNothing);
      // 奇数张时最后一张仍为半宽半行，与上方卡片左对齐。
      expect(
        tiles['library-quick-tile-cloud']!.left,
        closeTo(tiles['library-quick-tile-favorite']!.left, 0.01),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('宽屏 + 顶部卡片：6 张卡片同样等宽等高（横排形态）', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final theme = ThemeController();
      await theme.load();
      await theme.setLibraryLayout(LibraryLayout.cards);

      await _pumpLibrary(tester, theme: theme);
      await tester.pumpAndSettle();

      _expectUniformQuickTiles(tester, count: 6);
      final tiles = _presentQuickTiles(tester);
      // 宽窗也保持两列：半宽 = (1200 - 18*2 - 12) / 2，高仍为 68。
      expect(tiles['library-quick-tile-cloud']!.size, const Size(576, 68));
      expect(
        tiles['library-quick-tile-time-machine']!.size,
        const Size(576, 68),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('卡片布局点击听歌时光机进入新页面：展示双榜切换（替身未实现接口时落到失败态）', (tester) async {
      _usePhoneSize(tester);
      final theme = ThemeController();
      await theme.load();
      await theme.setLibraryLayout(LibraryLayout.cards);
      await _pumpLibrary(tester, theme: theme);
      await tester.pumpAndSettle();

      await tester.tap(find.text('听歌时光机'));
      await tester.pumpAndSettle();

      // 新页面标题与两个榜单切换都在；旧入口「云端播放记录」不在本页。
      expect(find.text('听歌时光机'), findsOneWidget);
      expect(find.text('最近 7 天'), findsOneWidget);
      expect(find.text('全部时间'), findsOneWidget);
      expect(find.text('加载失败'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      expect(find.byTooltip('刷新'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('概念版布局点击听歌时光机分组入口进入新页面', (tester) async {
      _usePhoneSize(tester);
      await _pumpLibrary(tester);
      await tester.pumpAndSettle();

      final entry = find.byKey(const ValueKey('library-section-time-machine'));
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(find.text('最近 7 天'), findsOneWidget);
      expect(find.text('全部时间'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('概念版布局点击云盘分组入口进入云盘页', (tester) async {
      _usePhoneSize(tester);
      await _pumpLibrary(tester);
      await tester.pumpAndSettle();

      final entry = find.byKey(const ValueKey('library-section-cloud'));
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(find.text('云盘音乐'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('PC 端快捷区', () {
    testWidgets('概念版布局：快捷区只留收藏与本地，最近和已下载不再出现', (tester) async {
      debugDesktopFormFactorOverride = true;
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _pumpLibrary(tester);
      await tester.pumpAndSettle();

      _expectUniformQuickTiles(tester, count: 2);
      final tiles = _presentQuickTiles(tester);
      expect(tiles.keys, [
        'library-quick-tile-favorite',
        'library-quick-tile-local',
      ]);
      expect(find.text('最近'), findsNothing);
      expect(find.text('播放历史'), findsNothing);
      expect(find.text('已下载'), findsNothing);
      // 云盘与听歌时光机仍按概念版布局留在下方分组。
      expect(
        find.byKey(const ValueKey('library-section-time-machine')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('library-section-cloud')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('卡片布局：快捷区为收藏、本地、云盘、听歌时光机四张', (tester) async {
      debugDesktopFormFactorOverride = true;
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = ThemeController();
      await theme.load();
      await theme.setLibraryLayout(LibraryLayout.cards);
      await _pumpLibrary(tester, theme: theme);
      await tester.pumpAndSettle();

      _expectUniformQuickTiles(tester, count: 4);
      final tiles = _presentQuickTiles(tester);
      expect(tiles.keys, [
        'library-quick-tile-favorite',
        'library-quick-tile-local',
        'library-quick-tile-cloud',
        'library-quick-tile-time-machine',
      ]);
      expect(find.text('最近'), findsNothing);
      expect(find.text('已下载'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
