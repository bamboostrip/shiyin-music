import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/services/search_ui_settings.dart';
import 'package:shiyin_music/ui/app_theme.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/pages/personalization_settings_page.dart';
import 'package:shiyin_music/ui/pages/search_page.dart';
import 'package:shiyin_music/ui/settings/settings_widgets.dart';

class _FakeMusicApi implements MusicApi {
  _FakeMusicApi({this.hotResponse, this.failHot = false});

  /// 可控热搜响应：用于验证请求次数与「关→开」竞态。
  final Future<List<SearchHotCategory>>? hotResponse;
  final bool failHot;
  var hotRequests = 0;

  @override
  Future<List<SearchHotCategory>> searchHotKeywords() async {
    hotRequests++;
    final response = hotResponse;
    if (response != null) return response;
    if (failHot) throw Exception('hot search failed');
    return const [
      SearchHotCategory(
        name: '热歌榜',
        keywords: [SearchHotKeyword(keyword: '热门词一')],
      ),
    ];
  }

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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  bool isLiked(Song song) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = SearchUiSettings.instance;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    settings.showHotSearch.value = true;
    debugDesktopFormFactorOverride = false;
  });

  tearDown(() {
    settings.showHotSearch.value = true;
    debugDesktopFormFactorOverride = null;
  });

  Widget buildSearchPage(_FakeMusicApi api, {Size size = const Size(390, 844)}) {
    return MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(size: size),
        child: SearchPage(
          api: api,
          auth: _FakeAuthController(),
          player: _FakePlayerController(),
        ),
      ),
    );
  }

  group('热搜偏好持久化与通知', () {
    test('默认展示热搜', () async {
      final s = SearchUiSettings();
      await s.init();
      expect(s.showHotSearch.value, isTrue);
    });

    test('关闭开关会持久化，重启后仍为关闭（issue #187）', () async {
      final s = SearchUiSettings();
      await s.init();
      await s.setShowHotSearch(false);
      expect(s.showHotSearch.value, isFalse);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('settings.show_hot_search'), isFalse);

      final rebooted = SearchUiSettings();
      await rebooted.init();
      expect(rebooted.showHotSearch.value, isFalse);
    });

    test('读取已保存的关闭状态', () async {
      SharedPreferences.setMockInitialValues({
        'settings.show_hot_search': false,
      });
      final s = SearchUiSettings();
      await s.init();
      expect(s.showHotSearch.value, isFalse);
    });

    test('init 可重复调用，开关变化通知监听者', () async {
      final s = SearchUiSettings();
      await s.init();
      await s.init();
      var notified = 0;
      void listener() => notified++;
      s.showHotSearch.addListener(listener);
      addTearDown(() => s.showHotSearch.removeListener(listener));

      await s.setShowHotSearch(false);
      await s.setShowHotSearch(true);
      expect(notified, 2);
    });
  });

  group('搜索页响应热搜开关', () {
    testWidgets('关闭时不请求热搜、不渲染骨架/热搜，仅保留搜索历史',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        'search_history': jsonEncode(['周杰伦', '林俊杰']),
        'settings.show_hot_search': false,
      });
      settings.showHotSearch.value = false;
      final api = _FakeMusicApi();

      await tester.pumpWidget(buildSearchPage(api));
      await tester.pumpAndSettle();

      expect(api.hotRequests, 0);
      expect(find.text('热搜'), findsNothing);
      expect(find.text('加载失败，点击重试'), findsNothing);
      expect(find.text('搜索历史'), findsOneWidget);
      expect(find.text('周杰伦'), findsOneWidget);
      expect(find.text('林俊杰'), findsOneWidget);
    });

    testWidgets('启动时关闭、运行中打开：真正拉取并渲染热搜', (tester) async {
      settings.showHotSearch.value = false;
      final api = _FakeMusicApi();

      await tester.pumpWidget(buildSearchPage(api));
      await tester.pumpAndSettle();
      expect(api.hotRequests, 0);

      await settings.setShowHotSearch(true);
      await tester.pumpAndSettle();
      expect(api.hotRequests, 1);
      expect(find.text('热搜'), findsOneWidget);
      expect(find.text('热门词一'), findsOneWidget);
    });

    testWidgets('请求在途时关闭再打开：不重复请求，完成后正常渲染',
        (tester) async {
      final response = Completer<List<SearchHotCategory>>();
      final api = _FakeMusicApi(hotResponse: response.future);

      await tester.pumpWidget(buildSearchPage(api));
      expect(api.hotRequests, 1);

      await settings.setShowHotSearch(false);
      await tester.pump();
      expect(find.text('热搜'), findsNothing);

      // 关闭→打开→再关→再开，在途期间均不得重复发请求。
      await settings.setShowHotSearch(true);
      await tester.pump();
      await settings.setShowHotSearch(false);
      await tester.pump();
      await settings.setShowHotSearch(true);
      await tester.pump();
      expect(api.hotRequests, 1);

      response.complete(const [
        SearchHotCategory(
          name: '热歌榜',
          keywords: [SearchHotKeyword(keyword: '热门词一')],
        ),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('热搜'), findsOneWidget);
      expect(find.text('热门词一'), findsOneWidget);
    });

    testWidgets('关闭时复位失败态，重新打开时重新拉取', (tester) async {
      final api = _FakeMusicApi(failHot: true);
      await tester.pumpWidget(buildSearchPage(api));
      await tester.pumpAndSettle();
      expect(find.text('加载失败，点击重试'), findsOneWidget);

      await settings.setShowHotSearch(false);
      await tester.pump();
      expect(find.text('加载失败，点击重试'), findsNothing);

      // 打开时重置 _hotFailed 并重新请求（改为成功响应由新 api 验证）。
      final okApi = _FakeMusicApi();
      await tester.pumpWidget(buildSearchPage(okApi));
      await tester.pumpAndSettle();
      expect(okApi.hotRequests, 0);

      await settings.setShowHotSearch(true);
      await tester.pumpAndSettle();
      expect(okApi.hotRequests, 1);
      expect(find.text('热搜'), findsOneWidget);
    });

    testWidgets('车机三列热搜布局在关闭时不渲染', (tester) async {
      final theme = ThemeController.instance;
      final previousCarMode = await theme.setCarModeEnabled(true);
      addTearDown(() => theme.setCarModeEnabled(false));
      expect(previousCarMode, isTrue);

      SharedPreferences.setMockInitialValues({
        'search_history': jsonEncode(['周杰伦']),
        'settings.show_hot_search': false,
      });
      settings.showHotSearch.value = false;
      final api = _FakeMusicApi();

      await tester.pumpWidget(
        buildSearchPage(api, size: const Size(1200, 600)),
      );
      await tester.pumpAndSettle();

      expect(api.hotRequests, 0);
      expect(find.text('热搜'), findsNothing);
      expect(find.text('搜索历史'), findsOneWidget);

      await settings.setShowHotSearch(true);
      await tester.pumpAndSettle();
      expect(api.hotRequests, 1);
      // 车机三列布局展示分类名与热搜词，不展示标准面板的「热搜」标题。
      expect(find.text('热歌榜'), findsOneWidget);
      expect(find.text('热门词一'), findsOneWidget);
    });

    testWidgets('个性化设置页的「显示热搜」开关与全局偏好实时同步',
        (tester) async {
      tester.view.physicalSize = const Size(1080, 20000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final theme = ThemeController();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: PersonalizationSettingsPage(themeController: theme),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('搜索偏好'), findsOneWidget);
      expect(find.text('显示热搜'), findsOneWidget);
      final tile = tester.widget<SettingsSwitchTile>(
        find.ancestor(
          of: find.text('显示热搜'),
          matching: find.byType(SettingsSwitchTile),
        ),
      );
      expect(tile.value, isTrue);

      await tester.tap(find.text('显示热搜'));
      await tester.pumpAndSettle();
      expect(settings.showHotSearch.value, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('settings.show_hot_search'), isFalse);

      await settings.setShowHotSearch(true);
      await tester.pumpAndSettle();
      final syncedTile = tester.widget<SettingsSwitchTile>(
        find.ancestor(
          of: find.text('显示热搜'),
          matching: find.byType(SettingsSwitchTile),
        ),
      );
      expect(syncedTile.value, isTrue);
    });
  });
}
