// 状态栏悬浮歌词设置页（issue #45）：控件齐全、改动即时写回控制器、
// 无悬浮窗权限时开启会拉起权限申请。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/services/status_bar_lyrics_service.dart';
import 'package:shiyin_music/ui/pages/status_bar_lyrics_settings_page.dart';

class _FakePlayerController extends ChangeNotifier
    implements PlayerController {
  @override
  StatusBarLyricsSettings statusBarLyricsSettings =
      const StatusBarLyricsSettings(enabled: true);

  final List<StatusBarLyricsSettings> updates = [];
  bool overlayPermission = true;
  int permissionRequests = 0;

  @override
  Future<void> updateStatusBarLyricsSettings(
    StatusBarLyricsSettings settings,
  ) async {
    statusBarLyricsSettings = settings;
    updates.add(settings);
    notifyListeners();
  }

  @override
  Future<bool> hasStatusBarLyricsOverlayPermission() async => overlayPermission;

  @override
  Future<bool> requestStatusBarLyricsOverlayPermission() async {
    permissionRequests++;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<_FakePlayerController> pumpPage(
    WidgetTester tester, {
    _FakePlayerController? player,
  }) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final controller = player ?? _FakePlayerController();
    await tester.pumpWidget(
      MaterialApp(home: StatusBarLyricsSettingsPage(player: controller)),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets('渲染截图里的全部设置项', (tester) async {
    await pumpPage(tester);

    for (final label in const [
      '开启状态栏歌词',
      '点击播放暂停',
      '暂停时显示歌词/歌名',
      '显示内容',
      '对齐方式',
      '左右',
      '上下',
      '宽度',
      '透明度',
      '字号',
      '颜色',
    ]) {
      expect(find.text(label), findsOneWidget, reason: '缺少「$label」');
    }
    expect(find.text('重置所有参数'), findsOneWidget);
  });

  testWidgets('总开关改动即时写回控制器', (tester) async {
    final player = await pumpPage(tester);

    await tester.tap(find.text('开启状态栏歌词'));
    await tester.pumpAndSettle();

    expect(player.updates, isNotEmpty);
    expect(player.updates.last.enabled, isFalse);
  });

  testWidgets('无悬浮窗权限时开启会拉起权限申请', (tester) async {
    final player = _FakePlayerController()
      ..statusBarLyricsSettings = const StatusBarLyricsSettings()
      ..overlayPermission = false;
    await pumpPage(tester, player: player);

    await tester.tap(find.text('开启状态栏歌词'));
    await tester.pumpAndSettle();

    expect(player.permissionRequests, 1);
    // 权限未授予也先记住开关：授权后下一句歌词自动展示。
    expect(player.updates.last.enabled, isTrue);
  });

  testWidgets('滑杆拖动写回对应字段', (tester) async {
    final player = await pumpPage(tester);

    // 字号是最后一条滑杆。
    final slider = find.byType(Slider).last;
    await tester.drag(slider, const Offset(120, 0));
    await tester.pumpAndSettle();

    expect(player.updates, isNotEmpty);
    expect(
      player.updates.last.fontSize,
      greaterThan(const StatusBarLyricsSettings().fontSize),
    );
  });

  testWidgets('底部留白叠加系统导航栏 inset（issue #48）', (tester) async {
    Future<EdgeInsets> scrollPadding(double bottomInset) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => bottomInset == 0
              ? child!
              : MediaQuery(
                  // 三键导航栏 48dp：窗口铺到它下面时，列表末尾要能让开。
                  data: MediaQuery.of(
                    context,
                  ).copyWith(padding: EdgeInsets.only(bottom: bottomInset)),
                  child: child!,
                ),
          home: StatusBarLyricsSettingsPage(player: _FakePlayerController()),
        ),
      );
      await tester.pumpAndSettle();
      final padding = tester.widget<ListView>(find.byType(ListView)).padding;
      return padding!.resolve(TextDirection.ltr);
    }

    expect(await scrollPadding(0), const EdgeInsets.fromLTRB(16, 8, 16, 40));
    expect(
      await scrollPadding(48),
      const EdgeInsets.fromLTRB(16, 8, 16, 40 + 48),
    );
  });
}
