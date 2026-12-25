import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/core/api_client.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/artist_detail_page.dart';

class _FakeApi extends Fake implements MusicApi {
  /// 当前账号是否已关注该歌手（isArtistFollowed 的返回值）。
  bool followed = false;

  /// 设置后 isArtistFollowed 挂起直到该 Completer 完成（模拟查询在途）。
  Completer<bool>? followedCompleter;

  /// 开启后 artistFollow 抛出 [ApiException]。
  bool failOnFollow = false;
  String followErrorMessage = '关注失败：请稍后重试';

  final List<String> followedCheckCalls = [];
  final List<String> followCalls = [];
  final List<String> unfollowCalls = [];

  @override
  Future<ArtistDetail> artistDetail(String artistId) async {
    return ArtistDetail(
      id: artistId,
      name: '周杰伦',
      avatarUrl: 'https://example.com/jay.jpg',
    );
  }

  @override
  Future<List<Song>> artistAudios(
    String artistId, {
    int page = 1,
    int pageSize = 30,
    String sort = 'hot',
  }) async {
    return const [];
  }

  @override
  Future<ArtistAlbumPage> artistAlbumsPage(
    String artistId, {
    int page = 1,
    int pageSize = 30,
  }) async {
    return const ArtistAlbumPage();
  }

  @override
  Future<bool> isArtistFollowed(String artistId) async {
    followedCheckCalls.add(artistId);
    final pending = followedCompleter;
    if (pending != null) return pending.future;
    return followed;
  }

  @override
  Future<void> artistFollow(String id) async {
    followCalls.add(id);
    if (failOnFollow) {
      throw ApiException(followErrorMessage);
    }
    followed = true;
  }

  @override
  Future<void> artistUnfollow(String id) async {
    unfollowCalls.add(id);
    followed = false;
  }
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
  final ValueNotifier<Duration> positionListenable =
      ValueNotifier(Duration.zero);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLoggedIn = false;

  @override
  String? currentUserId;

  @override
  int identityRevision = 0;

  @override
  bool isLiked(Song song) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const testArtist = ArtistRef(
    id: '3520',
    name: '周杰伦',
    avatarUrl: 'https://example.com/jay.jpg',
  );

  late _FakeApi api;
  late _FakePlayerController player;
  late _FakeAuthController auth;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThemeController();
    api = _FakeApi();
    player = _FakePlayerController();
    auth = _FakeAuthController();
    debugDesktopFormFactorOverride = true;
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  Widget buildSubject() {
    return MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(1600, 1000)),
        child: Scaffold(
          body: ArtistDetailPage(
            api: api,
            auth: auth,
            player: player,
            artist: testArtist,
          ),
        ),
      ),
    );
  }

  void useDesktopSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Finder snackBarText(String text) =>
      find.descendant(of: find.byType(SnackBar), matching: find.text(text));

  group('ArtistDetailPage 关注/取消关注歌手', () {
    testWidgets('未登录时显示「关注」，点击提示先登录且不调用关注接口', (tester) async {
      useDesktopSurface(tester);
      auth.isLoggedIn = false;

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(find.text('关注'), findsOneWidget);
      // 未登录不查询关注列表。
      expect(api.followedCheckCalls, isEmpty);

      await tester.tap(find.text('关注'));
      await tester.pumpAndSettle();

      expect(api.followCalls, isEmpty);
      expect(api.unfollowCalls, isEmpty);
      expect(snackBarText('请先登录后再关注歌手'), findsOneWidget);
      expect(find.text('关注'), findsOneWidget);
    });

    testWidgets('已登录且已关注时初始显示「已关注」，点击调用 artistUnfollow 并变为「关注」', (
      tester,
    ) async {
      useDesktopSurface(tester);
      auth
        ..isLoggedIn = true
        ..currentUserId = 'user-1';
      api.followed = true;

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(api.followedCheckCalls, ['3520']);
      expect(find.text('已关注'), findsOneWidget);

      await tester.tap(find.text('已关注'));
      await tester.pumpAndSettle();

      expect(api.unfollowCalls, ['3520']);
      expect(api.followCalls, isEmpty);
      expect(find.text('关注'), findsOneWidget);
      expect(snackBarText('已取消关注'), findsOneWidget);
    });

    testWidgets('已登录未关注时点击关注：调用 artistFollow 并切换为「已关注」', (tester) async {
      useDesktopSurface(tester);
      auth
        ..isLoggedIn = true
        ..currentUserId = 'user-1';
      api.followed = false;

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(api.followedCheckCalls, ['3520']);
      expect(find.text('关注'), findsOneWidget);

      await tester.tap(find.text('关注'));
      await tester.pumpAndSettle();

      expect(api.followCalls, ['3520']);
      expect(api.unfollowCalls, isEmpty);
      // 成功提示与按钮文案同为「已关注」：SnackBar 一份 + 按钮一份。
      expect(snackBarText('已关注'), findsOneWidget);

      // 等 SnackBar 自动消失后，按钮保持「已关注」。
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(snackBarText('已关注'), findsNothing);
      expect(find.text('已关注'), findsOneWidget);
    });

    testWidgets('artistFollow 抛 ApiException 时显示错误 SnackBar 且状态保持「关注」', (
      tester,
    ) async {
      useDesktopSurface(tester);
      auth
        ..isLoggedIn = true
        ..currentUserId = 'user-1';
      api.followed = false;
      api.failOnFollow = true;
      api.followErrorMessage = '关注失败：操作过于频繁';

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      await tester.tap(find.text('关注'));
      await tester.pumpAndSettle();

      expect(api.followCalls, ['3520']);
      expect(snackBarText('关注失败：操作过于频繁'), findsOneWidget);
      expect(find.text('关注'), findsOneWidget);
      expect(find.text('已关注'), findsNothing);

      // 失败后 busy 已复位，可再次点击重试。
      await tester.tap(find.text('关注'));
      await tester.pumpAndSettle();
      expect(api.followCalls, ['3520', '3520']);
    });

    testWidgets('关注状态查询在途时点击关注：旧查询迟到返回 false 不回退「已关注」', (
      tester,
    ) async {
      useDesktopSurface(tester);
      auth
        ..isLoggedIn = true
        ..currentUserId = 'user-1';
      final pendingQuery = Completer<bool>();
      api
        ..followed = false
        ..followedCompleter = pendingQuery;

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      // 初始查询挂起：按钮先按未关注展示。
      expect(api.followedCheckCalls, ['3520']);
      expect(find.text('关注'), findsOneWidget);

      // 查询仍在途时点击关注并成功。
      await tester.tap(find.text('关注'));
      await tester.pumpAndSettle();
      expect(api.followCalls, ['3520']);
      expect(find.widgetWithText(OutlinedButton, '已关注'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '关注'), findsNothing);
      expect(snackBarText('已关注'), findsOneWidget);

      // 旧查询此时才返回 false：不能覆盖本地已确认的关注状态。
      pendingQuery.complete(false);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(OutlinedButton, '已关注'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '关注'), findsNothing);

      // 等 SnackBar 定时器走完，避免测试结束时仍有未决 Timer。
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(snackBarText('已关注'), findsNothing);
      expect(find.text('已关注'), findsOneWidget);
      expect(find.text('关注'), findsNothing);
    });

    testWidgets('移动端同样展示关注按钮并可完成关注', (tester) async {
      debugDesktopFormFactorOverride = false;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      auth
        ..isLoggedIn = true
        ..currentUserId = 'user-1';

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(find.text('关注'), findsOneWidget);

      await tester.tap(find.text('关注'));
      await tester.pumpAndSettle();

      expect(api.followCalls, ['3520']);
      expect(snackBarText('已关注'), findsOneWidget);
    });

    testWidgets('身份代次变化（A→B→A 回滚）时重新查询并丢弃旧身份迟到响应', (
      tester,
    ) async {
      useDesktopSurface(tester);
      auth
        ..isLoggedIn = true
        ..currentUserId = 'user-1';
      api.followed = true;

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      expect(api.followedCheckCalls, ['3520']);
      expect(find.text('已关注'), findsOneWidget);

      // 切到 B：关注状态查询挂起。
      final staleQuery = Completer<bool>();
      api.followedCompleter = staleQuery;
      auth
        ..currentUserId = 'user-2'
        ..identityRevision = 1;
      auth.notifyListeners();
      await tester.pump();
      expect(api.followedCheckCalls, ['3520', '3520']);

      // 切号失败回滚 A：userId 与初始相同，但 identityRevision 递增。
      api.followedCompleter = null;
      api.followed = false;
      auth
        ..currentUserId = 'user-1'
        ..identityRevision = 2;
      auth.notifyListeners();
      await tester.pumpAndSettle();
      expect(api.followedCheckCalls, ['3520', '3520', '3520']);
      expect(find.text('关注'), findsOneWidget);

      // B 身份的迟到响应返回 true：代次已过期，不得覆盖 A 的新状态。
      staleQuery.complete(true);
      await tester.pumpAndSettle();
      expect(find.text('关注'), findsOneWidget);
      expect(find.text('已关注'), findsNothing);
    });
  });
}
