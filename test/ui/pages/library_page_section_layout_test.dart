// 「我的」页分组折叠的回归测试（issue #43 用户补充反馈）：
//
// 1. **伸缩**：持久化为折叠时，页面首帧必须已经是折叠后的布局。
//    改动前 initState 只能异步读盘，首帧按默认值画出「全部展开」，读盘
//    回来再由 AnimatedCrossFade 演 220ms 收起——用户看到的就是「切到
//    我的页，收起的歌单栏快速伸缩一下」。
// 2. **间距**：折叠态相邻分组标题之间等距（改动前带 IconButton 的分组
//    标题行更高，实测 70 / 62 两种节奏）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/download_controller.dart';
import 'package:shiyin_music/controllers/local_music_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/library_page.dart';
import 'package:shiyin_music/ui/pages/library_section_controller.dart';

/// 四个分组全部收起（持久化值）。
const String _allCollapsed =
    '{"created":false,"collected":false,"albums":false,"cloud":false}';

class _FakeMusicApi implements MusicApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayerController extends ChangeNotifier implements PlayerController {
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
  // 专辑分组只在非空时才出现，这里留空让页面固定三个分组，间距断言更稳定。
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
}) async {
  final theme = ThemeController();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LibraryPage(
          api: api ?? _FakeMusicApi(),
          auth: auth ?? _FakeAuthController(),
          player: _FakePlayerController(),
          downloads: _FakeDownloadController(),
          theme: theme,
          localMusic: _FakeLocalMusicController(),
        ),
      ),
    ),
  );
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

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LibrarySectionController.resetCacheForTest();
  });

  tearDown(LibrarySectionController.resetCacheForTest);

  testWidgets('持久化为折叠时，首帧就是折叠布局（不再展开一次再收起）', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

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
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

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
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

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
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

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
    expect(_titleTop(tester, '我创建的歌单'),
        lessThan(_titleTop(tester, '我收藏的歌单')));
    final contentBottom = tester
        .getRect(find.ancestor(
          of: find.text('创建歌单0'),
          matching: find.byType(AnimatedCrossFade),
        ).first)
        .bottom;
    expect(_titleTop(tester, '我收藏的歌单') - contentBottom, closeTo(16, 0.5));

    // 再收起：回到折叠布局，间距与点开前一致。
    await tester.tap(find.text('我创建的歌单'));
    await tester.pumpAndSettle();
    expect(_contentHeight(tester, '创建歌单0'), 0);
    expect(_titleTop(tester, '我收藏的歌单'), collapsedTitle);
  });

  group('收藏数量与关注消息 / 视频收藏入口', () {
    testWidgets('登录时收藏磁贴展示 auth.likedCount、不无参调用 favoriteCount，并显示新入口', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _TrackingFavoriteApi();
      final auth = _FakeAuthController(likedCountValue: 3);
      await _pumpLibrary(tester, api: api, auth: auth);
      await tester.pumpAndSettle();

      // /favorite/count 的 mixsongids 必填非空，不能无参取用户收藏总数。
      expect(api.favoriteCalls, 0);
      expect(find.text('3 首'), findsOneWidget);
      expect(find.text('999 首'), findsNothing);
      expect(find.text('关注消息'), findsOneWidget);
      expect(find.text('视频收藏'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未登录隐藏关注消息 / 视频收藏入口，收藏数量仍取 auth.likedCount，不请求计数接口', (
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

    testWidgets('登录 / 切换账号 / 登出时入口显隐与收藏数量随 auth 更新', (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _TrackingFavoriteApi();
      final auth = _FakeAuthController(
        loggedIn: true,
        userId: 'u1',
        likedCountValue: 2,
      );
      await _pumpLibrary(tester, api: api, auth: auth);
      await tester.pumpAndSettle();
      expect(find.text('2 首'), findsOneWidget);
      expect(find.text('关注消息'), findsOneWidget);

      // 切号：同一登录态、换账号与喜欢数量。
      auth.likedCountValue = 5;
      auth.updateIdentity(loggedIn: true, userId: 'u2', revision: 1);
      await tester.pumpAndSettle();
      expect(find.text('5 首'), findsOneWidget);
      expect(find.text('2 首'), findsNothing);
      expect(find.text('关注消息'), findsOneWidget);

      // 登出：入口隐藏，计数仍来自 auth.likedCount。
      auth.updateIdentity(loggedIn: false, userId: null, revision: 2);
      await tester.pumpAndSettle();
      expect(find.text('关注消息'), findsNothing);
      expect(find.text('视频收藏'), findsNothing);
      expect(find.text('5 首'), findsOneWidget);

      // 重新登录：入口恢复。
      auth
        ..likedCountValue = 7
        ..updateIdentity(loggedIn: true, userId: 'u3', revision: 3);
      await tester.pumpAndSettle();
      expect(find.text('7 首'), findsOneWidget);
      expect(find.text('关注消息'), findsOneWidget);
      expect(find.text('视频收藏'), findsOneWidget);
      expect(api.favoriteCalls, 0);
    });

    testWidgets('点击关注消息 / 视频收藏入口可进入对应页面', (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _pumpLibrary(
        tester,
        api: _FakeMusicApi(),
        auth: _FakeAuthController(),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('关注消息'));
      await tester.pumpAndSettle();
      expect(find.text('关注消息'), findsOneWidget);
      expect(find.text('查看关注消息'), findsOneWidget);
      expect(find.text('输入你关注的歌手 ID，查看这位歌手的新歌与动态消息'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('关注消息'), findsOneWidget);

      await tester.tap(find.text('视频收藏'));
      await tester.pumpAndSettle();
      expect(find.text('收藏的视频'), findsOneWidget);
      expect(find.text('喜欢的视频'), findsOneWidget);
      // 替身未实现 userVideoCollect：页面落到失败态而不是崩溃。
      expect(find.text('加载失败'), findsOneWidget);
    });

    testWidgets('宽屏下快捷区新增入口与计数正常展示且不溢出', (tester) async {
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
      expect(find.text('关注消息'), findsOneWidget);
      expect(find.text('视频收藏'), findsOneWidget);
    });
  });
}
