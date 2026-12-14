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

class _FakePlayerController extends ChangeNotifier
    implements PlayerController {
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
  int get likedCount => 0;
  @override
  UserProfile? get profile => null;
  @override
  UserVipInfo? get vipInfo => null;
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

Future<void> _pumpLibrary(WidgetTester tester) async {
  final theme = ThemeController();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LibraryPage(
          api: _FakeMusicApi(),
          auth: _FakeAuthController(),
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
}
