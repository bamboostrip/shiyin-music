import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/services/system_ui_mode_controller.dart';
import 'package:shiyin_music/ui/form_factor.dart';

/// [SystemUiModeController]：全局唯一的系统栏模式 owner（issue #48）。
///
/// 背景：此前播放页私自 `setEnabledSystemUIMode(edgeToEdge)`，进过一次播放页
/// 就把整个窗口切成铺满整屏且永不回退，车机主界面左侧面板被系统按键条压住。
/// 现在按「车机模式 + 隐藏系统栏」一条规则集中下发，这里用 mock 平台通道逐条
/// 校验真正打到原生侧的模式，避免以后再有人绕开这个入口。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 真正下发到平台通道的模式名（如 `SystemUiMode.edgeToEdge`）。
  late List<String> modes;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDesktopFormFactorOverride = false;
    modes = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
            modes.add(call.arguments as String);
          }
          return null;
        });
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  /// 下发走的是 unawaited 的平台调用：断言前先把事件队列跑干净。
  Future<void> settle() => pumpEventQueue();

  /// 读盘完成 + 按需预置车机模式/隐藏开关的主题控制器。
  ///
  /// 预置阶段会经 setter 通知一次，但此时 controller 还没 start，不会有下发；
  /// 记得清空 modes 再断言。
  Future<ThemeController> loadedTheme({
    bool carMode = false,
    bool hideSystemBar = false,
  }) async {
    final theme = ThemeController();
    await theme.load();
    if (carMode) await theme.setCarModeEnabled(true);
    if (hideSystemBar) await theme.setCarHideSystemBar(true);
    modes.clear();
    return theme;
  }

  test('非车机模式：统一 edgeToEdge，且只下发一次', () async {
    final theme = await loadedTheme();

    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();

    expect(modes, ['SystemUiMode.edgeToEdge']);
    expect(controller.appliedMode, SystemUiMode.edgeToEdge);
  });

  test('车机模式 + 隐藏系统栏：下发 immersiveSticky', () async {
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);

    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();

    expect(modes, ['SystemUiMode.immersiveSticky']);
  });

  test('运行中翻转开关：隐藏 → immersiveSticky，再关 → 回到 edgeToEdge', () async {
    final theme = await loadedTheme(carMode: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();
    expect(modes, ['SystemUiMode.edgeToEdge']);

    await theme.setCarHideSystemBar(true);
    await settle();
    expect(modes.last, 'SystemUiMode.immersiveSticky');

    await theme.setCarHideSystemBar(false);
    await settle();
    expect(modes, [
      'SystemUiMode.edgeToEdge',
      'SystemUiMode.immersiveSticky',
      'SystemUiMode.edgeToEdge',
    ]);
  });

  test('关掉车机模式后：隐藏开关残留也不再生效', () async {
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();
    expect(modes, ['SystemUiMode.immersiveSticky']);

    await theme.setCarModeEnabled(false);
    await settle();
    expect(modes.last, 'SystemUiMode.edgeToEdge');
    // 开关值保留（用户下次开车机模式仍按他的选择），只是暂时不生效。
    expect(theme.carHideSystemBar, isTrue);
  });

  test('同值去重：外观/字号等无关通知不会重复打平台通道', () async {
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();
    expect(modes.length, 1);

    controller.sync();
    controller.sync();
    await theme.setFontScale(1.2);
    await theme.setCarMarginTop(20);
    await settle();
    expect(modes.length, 1);

    // 真正变化时才补一发。
    await theme.setCarHideSystemBar(false);
    await settle();
    expect(modes.length, 2);
  });

  test('回前台重放一次：系统可能在锁屏/切后台期间把系统栏放回来', () async {
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();
    expect(modes.length, 1);

    // 非 resumed 状态不重放。
    controller.didChangeAppLifecycleState(AppLifecycleState.inactive);
    controller.didChangeAppLifecycleState(AppLifecycleState.paused);
    await settle();
    expect(modes.length, 1);

    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await settle();
    expect(modes.length, 2);
    expect(modes.last, 'SystemUiMode.immersiveSticky');
  });

  test('start 幂等、dispose 后不再下发', () async {
    final theme = await loadedTheme();
    final controller = SystemUiModeController(theme: theme)
      ..start()
      ..start();
    await settle();
    expect(modes.length, 1);

    controller.dispose();
    await theme.setCarModeEnabled(true);
    await theme.setCarHideSystemBar(true);
    await settle();
    expect(modes.length, 1);
  });

  test('桌面形态完全不碰系统栏（PC 标题栏/边框由原生管理）', () async {
    debugDesktopFormFactorOverride = true;
    SharedPreferences.setMockInitialValues({
      'theme.car_mode_enabled': true,
      'theme.car_hide_system_bar': true,
    });
    final theme = ThemeController();
    await theme.load();
    modes.clear();

    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();

    expect(modes, isEmpty);
    expect(controller.appliedMode, isNull);
  });

  test('全仓库只有 SystemUiModeController 下发系统栏模式（防止再次散落回页面）', () {
    // issue #48 的根因就是播放页私自下发；这条守卫让「又有人加一处
    // setEnabledSystemUIMode」在 CI 立刻暴露，而不是等用户报「返回后左边
    // 显示不全」。
    const allowed = 'lib/services/system_ui_mode_controller.dart';
    final lib = Directory('lib');
    expect(lib.existsSync(), isTrue, reason: 'flutter test 的工作目录应是工程根');
    final offenders = <String>[];
    for (final entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll(r'\', '/');
      if (path == allowed) continue;
      if (entity.readAsStringSync().contains('setEnabledSystemUIMode')) {
        offenders.add(path);
      }
    }
    expect(offenders, isEmpty);
  });
}
