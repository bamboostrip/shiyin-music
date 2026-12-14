import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/services/system_ui_mode_controller.dart';
import 'package:shiyin_music/ui/form_factor.dart';

const _edge = 'SystemUiMode.edgeToEdge';
const _sticky = 'SystemUiMode.immersiveSticky';
const _manual = 'manual(top,bottom)';

/// 与 `SystemUiModeController` 里的重放延迟保持一致。
const _rehideDelay = Duration(milliseconds: 1500);

/// 把一次平台调用记成可读标记。
String _describe(MethodCall call) => switch (call.method) {
  'SystemChrome.setEnabledSystemUIMode' => call.arguments as String,
  _ =>
    'manual(${(call.arguments as List<Object?>).map((e) => '$e'.split('.').last).join(',')})',
};

/// Flutter 3.44.8 引擎 `PlatformPlugin` 里与系统栏模式相关的最小模型。
///
/// 分支结构照抄引擎源码的 `setSystemChromeEnabledSystemUIMode` /
/// `setSystemChromeEnabledSystemUIOverlays`，不追求还原窗口细节，只回答一个
/// 问题——此刻系统栏是显示着，还是被应用藏起来了。用来证明控制器发出的
/// 调用序列在各 SDK 上都等价于「关掉开关后系统栏可见」。
class _EngineModel {
  _EngineModel(this.sdkInt);

  final int sdkInt;

  // 引擎的 DEFAULT_SYSTEM_UI：LAYOUT_STABLE | LAYOUT_FULLSCREEN。
  static const _defaultOverlays = 1280;

  // SYSTEM_UI_FLAG_FULLSCREEN | SYSTEM_UI_FLAG_HIDE_NAVIGATION。
  static const _hidingFlags = 0x6;

  int _enabledOverlays = _defaultOverlays;
  bool _isEdgeToEdge = false;

  /// decorView 当前生效的 systemUiVisibility。
  int visibility = _defaultOverlays;

  bool get barsHidden => (visibility & _hidingFlags) != 0;

  void setEnabledSystemUIMode(String mode) {
    if (mode != 'SystemUiMode.edgeToEdge') _disableEdgeToEdge();
    switch (mode) {
      case 'SystemUiMode.leanBack':
        _enabledOverlays = 1798;
      case 'SystemUiMode.immersive':
        _enabledOverlays = 3846;
      case 'SystemUiMode.immersiveSticky':
        _enabledOverlays = 5894;
      case 'SystemUiMode.edgeToEdge':
        // 引擎只在 API 29+ 处理；更早的版本直接 return。
        if (sdkInt >= 29) {
          _isEdgeToEdge = true;
          visibility = 0;
        }
        return;
      default:
        return;
    }
    _updateSystemUiOverlays();
  }

  void setEnabledSystemUIOverlays(List<Object?> overlays) {
    _disableEdgeToEdge();
    var enabled = _defaultOverlays | 0x4 | 0x200 | 0x2;
    for (final overlay in overlays) {
      if (overlay == 'SystemUiOverlay.top') enabled &= ~0x4;
      if (overlay == 'SystemUiOverlay.bottom') {
        enabled &= ~0x200;
        enabled &= ~0x2;
      }
    }
    _enabledOverlays = enabled;
    _updateSystemUiOverlays();
  }

  void _updateSystemUiOverlays() {
    visibility = _isEdgeToEdge ? 0 : _enabledOverlays;
  }

  void _disableEdgeToEdge() {
    if (_isEdgeToEdge) _isEdgeToEdge = false;
  }
}

/// [SystemUiModeController]：全局唯一的系统栏模式 owner（issue #48）。
///
/// 背景：此前播放页私自 `setEnabledSystemUIMode(edgeToEdge)`，进过一次播放页
/// 就把整个窗口切成铺满整屏且永不回退，车机主界面左侧面板被系统按键条压住。
/// 现在按「车机模式 + 隐藏系统栏」一条规则集中下发，这里用 mock 平台通道逐条
/// 校验真正打到原生侧的调用，避免以后再有人绕开这个入口。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 平台侧收到的调用序列。
  late List<String> modes;

  /// 换掉平台通道桩：两种系统栏调用都先记进 [modes]，再交给 [onCall]。
  /// [onCall] 可以返回挂起的 Future（模拟慢回包）或抛异常（模拟下发失败）。
  void stubPlatform(Future<Object?>? Function(MethodCall call) onCall) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          final isSystemUiMode = switch (call.method) {
            'SystemChrome.setEnabledSystemUIMode' ||
            'SystemChrome.setEnabledSystemUIOverlays' => true,
            _ => false,
          };
          if (!isSystemUiMode) return null;
          modes.add(_describe(call));
          return onCall(call);
        });
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDesktopFormFactorOverride = false;
    modes = <String>[];
    stubPlatform((_) => null);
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

  test('非车机模式：统一 edgeToEdge，重放也不会多发一次 manual', () async {
    final theme = await loadedTheme();

    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();

    expect(modes, [_edge]);
    expect(controller.appliedMode, SystemUiMode.edgeToEdge);

    controller.reapply();
    await settle();
    // 从没进过沉浸就不需要复位；Android 8–9 上那还是一次多余的通道调用。
    expect(modes, [_edge, _edge]);
  });

  test('车机模式 + 隐藏系统栏：下发 immersiveSticky', () async {
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);

    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();

    expect(modes, [_sticky]);
  });

  test('运行中翻转开关：隐藏 → immersiveSticky，再关 → 先复位再回 edgeToEdge',
      () async {
    final theme = await loadedTheme(carMode: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();
    expect(modes, [_edge]);

    await theme.setCarHideSystemBar(true);
    await settle();
    expect(modes.last, _sticky);

    await theme.setCarHideSystemBar(false);
    await settle();
    // 退出沉浸必须先发 manual：只发 edgeToEdge 的话，Android 8–9 上是空操作，
    // 系统栏藏起来就再也回不来。
    expect(modes, [_edge, _sticky, _manual, _edge]);
  });

  test('关掉车机模式后：隐藏开关残留不再生效，但同样要先复位', () async {
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();
    expect(modes, [_sticky]);

    await theme.setCarModeEnabled(false);
    await settle();
    expect(modes, [_sticky, _manual, _edge]);
    // 开关值保留（用户下次开车机模式仍按他的选择），只是暂时不生效。
    expect(theme.carHideSystemBar, isTrue);
  });

  test('各 Android 版本：关掉「隐藏系统栏」后系统栏必须回到可见', () async {
    // 模型自检：钉住「edgeToEdge 在 API 29 以下是空操作」这个前提。
    // 少了 manual 那一步，SDK 26/28 会卡在隐藏态。
    for (final (sdkInt, restoredByEdge) in [(26, false), (28, false), (29, true)]) {
      final engine = _EngineModel(sdkInt);
      engine.setEnabledSystemUIMode('SystemUiMode.immersiveSticky');
      engine.setEnabledSystemUIMode('SystemUiMode.edgeToEdge');
      expect(engine.barsHidden, !restoredByEdge, reason: 'SDK $sdkInt 自检');
    }

    for (final sdkInt in [26, 28, 29, 30, 33]) {
      final engine = _EngineModel(sdkInt);
      stubPlatform((call) async {
        if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
          engine.setEnabledSystemUIMode(call.arguments as String);
        } else {
          engine.setEnabledSystemUIOverlays(call.arguments as List<Object?>);
        }
        return null;
      });
      SharedPreferences.setMockInitialValues({});
      final theme = await loadedTheme(carMode: true);
      final controller = SystemUiModeController(theme: theme)..start();
      addTearDown(controller.dispose);
      await settle();
      expect(engine.barsHidden, isFalse, reason: 'SDK $sdkInt 启动时');

      await theme.setCarHideSystemBar(true);
      await settle();
      expect(engine.barsHidden, isTrue, reason: 'SDK $sdkInt 打开隐藏');

      await theme.setCarHideSystemBar(false);
      await settle();
      expect(engine.barsHidden, isFalse, reason: 'SDK $sdkInt 关掉隐藏');
    }
  });

  test('退出沉浸的两条调用连发：不等 manual 回包就发 edgeToEdge', () async {
    // 把两条回包都挂住：只要 edgeToEdge 已经到达平台，就证明它没有等 manual。
    final replies = <Completer<Object?>>[];
    stubPlatform((call) {
      if (call.method == 'SystemChrome.setEnabledSystemUIOverlays' ||
          call.arguments == _edge) {
        final gate = Completer<Object?>();
        replies.add(gate);
        return gate.future;
      }
      return null;
    });
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();
    expect(modes, [_sticky]);

    await theme.setCarHideSystemBar(false);
    await settle();
    // manual 会让窗口缩回 fitted（读不到 inset），edgeToEdge 再铺回整屏；两条
    // 之间隔一次平台往返，就可能渲染一帧 MediaQuery.size 不同的布局。
    expect(modes, [_sticky, _manual, _edge]);
    expect(replies, hasLength(2), reason: '两条都已发出，只是回包还挂着');

    for (final gate in replies) {
      gate.complete(null);
    }
    await settle();
    expect(controller.appliedMode, SystemUiMode.edgeToEdge);
  });

  test('退出沉浸时 manual 下发失败：不算已恢复，下一次同步两条重来', () async {
    var failNextManual = true;
    stubPlatform((call) {
      if (failNextManual && call.method == 'SystemChrome.setEnabledSystemUIOverlays') {
        failNextManual = false;
        throw PlatformException(code: 'no_activity');
      }
      return null;
    });
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();

    await theme.setCarHideSystemBar(false);
    await settle();
    // 连发的 edgeToEdge 照常发出（Android 8–9 上它是空操作，无害），但 manual
    // 没成功就不能算恢复：去重标记清掉、沉浸标记保持，下一次同步两条重来。
    expect(modes, [_sticky, _manual, _edge]);
    expect(controller.appliedMode, isNull);

    controller.reapply();
    await settle();
    expect(modes, [_sticky, _manual, _edge, _manual, _edge]);
  });

  test('退出沉浸时 edgeToEdge 下发失败：下一次同步同样两条重来', () async {
    var failNextEdge = false;
    stubPlatform((call) {
      if (failNextEdge && call.arguments == _edge) {
        failNextEdge = false;
        throw PlatformException(code: 'no_activity');
      }
      return null;
    });
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();

    failNextEdge = true;
    await theme.setCarHideSystemBar(false);
    await settle();
    expect(modes, [_sticky, _manual, _edge]);
    expect(controller.appliedMode, isNull);

    controller.reapply();
    await settle();
    // 恢复是一个整体：任一条失败都保持沉浸标记，重试时两条都发。
    expect(modes, [_sticky, _manual, _edge, _manual, _edge]);
  });

  test('恢复成功后再重放：只发 edgeToEdge，不再复位', () async {
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();

    await theme.setCarHideSystemBar(false);
    await settle();
    expect(modes, [_sticky, _manual, _edge]);

    // 平台已不在沉浸态：之后的回前台 / 首帧重放不能再带 manual，否则每次
    // 回前台都会经历一次 fitted → 整屏的重排。
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    controller.reapply();
    await settle();
    expect(modes, [_sticky, _manual, _edge, _edge, _edge]);
  });

  test('退出沉浸时两条都失败：不冒未处理异常，下一次同步两条重来', () async {
    var failNextRestore = true;
    stubPlatform((call) {
      if (failNextRestore &&
          (call.method == 'SystemChrome.setEnabledSystemUIOverlays' ||
              call.arguments == _edge)) {
        if (call.arguments == _edge) failNextRestore = false;
        throw PlatformException(code: 'no_activity');
      }
      return null;
    });
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();

    await theme.setCarHideSystemBar(false);
    await settle();
    expect(modes, [_sticky, _manual, _edge]);
    expect(controller.appliedMode, isNull);

    controller.reapply();
    await settle();
    expect(modes, [_sticky, _manual, _edge, _manual, _edge]);
    expect(controller.appliedMode, SystemUiMode.edgeToEdge);
  });

  test('恢复两条发出后还没回包就改回沉浸：旧请求的回包不动平台的沉浸标记', () async {
    final gate = Completer<Object?>();
    stubPlatform(
      (call) => call.method == 'SystemChrome.setEnabledSystemUIOverlays'
          ? gate.future
          : null,
    );
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();
    expect(modes, [_sticky]);

    await theme.setCarHideSystemBar(false);
    await settle();
    expect(modes, [_sticky, _manual, _edge]);

    await theme.setCarHideSystemBar(true);
    await settle();
    expect(modes, [_sticky, _manual, _edge, _sticky]);

    gate.complete(null);
    await settle();
    expect(modes, hasLength(4), reason: '回包不该补发任何东西');

    // 平台消息按发送顺序处理，后发的沉浸请求最后落地：平台确实停在沉浸态，
    // 再关一次仍要先复位。
    await theme.setCarHideSystemBar(false);
    await settle();
    expect(modes.sublist(4), [_manual, _edge]);
  });

  test('刚发沉浸、还没回包就关掉：仍先 manual 再 edgeToEdge', () async {
    final gate = Completer<Object?>();
    var holdNextSticky = true;
    stubPlatform((call) {
      if (holdNextSticky && call.arguments == _sticky) {
        holdNextSticky = false;
        return gate.future;
      }
      return null;
    });
    final theme = await loadedTheme(carMode: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await settle();
    expect(modes, [_edge]);

    await theme.setCarHideSystemBar(true);
    await settle();
    await theme.setCarHideSystemBar(false);
    await settle();
    // 沉浸那一次还没回包：恢复不能等它，也不能因为「还没算沉浸成功」就跳过
    // 复位（跳过的话 Android 8–9 上会卡在隐藏态）。
    expect(modes, [_edge, _sticky, _manual, _edge]);

    gate.complete(null);
    await settle();
    expect(modes, [_edge, _sticky, _manual, _edge], reason: '迟到的回包不能再补发任何东西');
  });

  test('恢复序列进行中 dispose：回包后不再有任何动作', () async {
    final replies = <Completer<Object?>>[];
    stubPlatform((call) {
      if (call.method == 'SystemChrome.setEnabledSystemUIOverlays' ||
          call.arguments == _edge) {
        final gate = Completer<Object?>();
        replies.add(gate);
        return gate.future;
      }
      return null;
    });
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    await settle();
    expect(modes, [_sticky]);

    await theme.setCarHideSystemBar(false);
    await settle();
    expect(modes, [_sticky, _manual, _edge]);

    controller.dispose();
    for (final gate in replies) {
      gate.complete(null);
    }
    await settle();
    expect(modes, [_sticky, _manual, _edge], reason: 'dispose 之后不该再有动作');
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

    // 真正变化时才补：复位一条 + 目标模式一条。
    await theme.setCarHideSystemBar(false);
    await settle();
    expect(modes.length, 3);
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
    // 一直在沉浸态里，重放不带 manual。
    expect(modes, [_sticky, _sticky]);
  });

  test('start 幂等、dispose 后不再下发（含迟到的 reapply）', () async {
    final theme = await loadedTheme();
    final controller = SystemUiModeController(theme: theme)
      ..start()
      ..start();
    await settle();
    expect(modes.length, 1);

    controller.dispose();
    await theme.setCarModeEnabled(true);
    await theme.setCarHideSystemBar(true);
    controller.reapply();
    await settle();
    expect(modes, [_edge]);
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

  // ---- 软键盘 ----
  //
  // Android 上键盘一弹出系统就强制放回系统栏，收起后不恢复，且收起后 1 秒内
  // 不受理隐藏请求。用 tester.view 的 viewInsets 模拟键盘开合（赋值即触发
  // didChangeMetrics）。

  Future<void> setIme(WidgetTester tester, {required bool visible}) async {
    tester.view.viewInsets = visible
        ? const FakeViewPadding(bottom: 300)
        : const FakeViewPadding();
    await tester.pump();
  }

  testWidgets('开着隐藏系统栏时键盘收起：延迟重放 immersiveSticky', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await tester.pump();
    expect(modes, [_sticky]);

    await setIme(tester, visible: true);
    expect(modes, [_sticky]);
    await setIme(tester, visible: false);
    expect(modes, [_sticky], reason: '键盘刚收起：系统 1 秒内不受理，不重放');

    await tester.pump(_rehideDelay - const Duration(milliseconds: 1));
    expect(modes, [_sticky]);
    await tester.pump(const Duration(milliseconds: 1));
    expect(modes, [_sticky, _sticky]);
  });

  testWidgets('键盘弹出会取消待重放，再收起只重放一次', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await tester.pump();

    await setIme(tester, visible: true);
    await setIme(tester, visible: false);
    await tester.pump(const Duration(milliseconds: 500));
    await setIme(tester, visible: true);
    await tester.pump(_rehideDelay);
    expect(modes, [_sticky], reason: '键盘还开着，不该重放');

    await setIme(tester, visible: false);
    await tester.pump(_rehideDelay);
    expect(modes, [_sticky, _sticky]);
  });

  testWidgets('没开隐藏系统栏：键盘收起不打平台通道', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    final theme = await loadedTheme(carMode: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await tester.pump();
    expect(modes, [_edge]);

    await setIme(tester, visible: true);
    await setIme(tester, visible: false);
    await tester.pump(_rehideDelay);
    expect(modes, [_edge]);
  });

  testWidgets('键盘收起锁定期内打开隐藏系统栏：压着到点再发', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    final theme = await loadedTheme(carMode: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await tester.pump();

    await setIme(tester, visible: true);
    await setIme(tester, visible: false);
    await theme.setCarHideSystemBar(true);
    await tester.pump();
    expect(modes, [_edge], reason: '锁定期内发会被系统静默忽略');
    expect(controller.appliedMode, SystemUiMode.edgeToEdge);

    await tester.pump(_rehideDelay);
    expect(modes, [_edge, _sticky]);
    expect(controller.appliedMode, SystemUiMode.immersiveSticky);
  });

  testWidgets('锁定期内开了又关：什么都不发', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    final theme = await loadedTheme(carMode: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await tester.pump();

    await setIme(tester, visible: true);
    await setIme(tester, visible: false);
    await theme.setCarHideSystemBar(true);
    await theme.setCarHideSystemBar(false);
    await tester.pump(_rehideDelay);
    expect(modes, [_edge]);
  });

  testWidgets('键盘收起锁定期内关了再开：仍压着到点再发', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    addTearDown(controller.dispose);
    await tester.pump();
    expect(modes, [_sticky]);

    await setIme(tester, visible: true);
    await setIme(tester, visible: false);
    await theme.setCarHideSystemBar(false);
    await tester.pump();
    expect(modes, [_sticky, _manual, _edge]);

    await theme.setCarHideSystemBar(true);
    await tester.pump();
    // 仍在锁定期内：离开沉浸不能把锁定定时器一并取消，否则这次「开」会
    // 立刻发出去、被系统忽略，然后一直以为藏好了。
    expect(modes, [_sticky, _manual, _edge]);
    expect(controller.appliedMode, SystemUiMode.edgeToEdge);

    await tester.pump(_rehideDelay);
    expect(modes, [_sticky, _manual, _edge, _sticky]);
    expect(controller.appliedMode, SystemUiMode.immersiveSticky);
  });

  testWidgets('桌面形态：键盘收起不重放', (tester) async {
    addTearDown(tester.view.resetViewInsets);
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
    await tester.pump();

    await setIme(tester, visible: true);
    await setIme(tester, visible: false);
    await tester.pump(_rehideDelay);
    expect(modes, isEmpty);
  });

  testWidgets('dispose 取消待重放', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    final theme = await loadedTheme(carMode: true, hideSystemBar: true);
    final controller = SystemUiModeController(theme: theme)..start();
    await tester.pump();

    await setIme(tester, visible: true);
    await setIme(tester, visible: false);
    controller.dispose();
    await tester.pump(_rehideDelay);
    expect(modes, [_sticky]);
  });

  test('全仓库只有 SystemUiModeController 下发系统栏模式（防止再次散落回页面）', () {
    // issue #48 的根因就是播放页私自下发；这条守卫让「又有人加一处
    // setEnabledSystemUIMode」在 CI 立刻暴露，而不是等用户报「返回后左边
    // 显示不全」。退出沉浸用的 manual 走同一个 API，一并守住。
    const allowed = 'lib/services/system_ui_mode_controller.dart';
    final lib = Directory('lib');
    expect(lib.existsSync(), isTrue, reason: 'flutter test 的工作目录应是工程根');
    final offenders = <String>[];
    for (final entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll(r'\', '/');
      if (path == allowed) continue;
      final source = entity.readAsStringSync();
      if (source.contains('setEnabledSystemUIMode') ||
          source.contains('SystemChrome.setEnabledSystemUI')) {
        offenders.add(path);
      }
    }
    expect(offenders, isEmpty);
  });
}
