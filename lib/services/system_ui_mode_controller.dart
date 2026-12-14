import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../controllers/theme_controller.dart';
import '../ui/form_factor.dart';

/// 全局唯一的「系统栏（状态栏 / 导航栏）模式」owner（issue #48）。
///
/// 背景：此前 `SystemChrome.setEnabledSystemUIMode` 散落在播放页（首帧、
/// dispose 各一处），进过一次播放页就把整个 Activity 切成 edge-to-edge 且
/// 再也不会切回来。车机横屏布局左侧是 30% 宽的播放面板，窗口一旦铺满整屏，
/// 面板左半截就被车机的左侧系统按键条压住（标题/歌手/最左控制键整块消失），
/// 也就是 issue #48「第一次进正常、切到播放页再返回就显示不全」。
///
/// 现在收敛成一条规则、一个下发点：
/// - 车机模式 + 用户开了「隐藏系统栏」→ [SystemUiMode.immersiveSticky]；
/// - 其余情况一律 [SystemUiMode.edgeToEdge]。
///
/// 注意：`immersiveSticky` 是**尽力而为**。Flutter 文档明确写着 targetSdk
/// 35+ 需要走 edge-to-edge 迁移、API 36+ 起系统会直接忽略 leanBack /
/// immersive / immersiveSticky —— 老车机（Android ≤14）能藏起来，新的
/// Android 15/16 设备可能藏不住。因此真正兜住 issue #48 的是壳子对左右
/// `MediaQuery.padding` 的消费（见 ui/pages/app_shell.dart），隐藏开关只是
/// 车机用户的可选增强。
///
/// 为什么默认也要 edgeToEdge：这是 App 打开过播放页之后本来就一直所处的
/// 状态（也是 Android 15+ / targetSdk 35+ 的默认形态），统一到这里可以
/// 顺带消掉「首次进入与之后不一致」以及播放页切换时整窗重排一次的跳变。
/// 必须配合壳子消费 `MediaQuery.padding`（AppShell，issue #48 已加）。
///
/// 桌面形态完全不碰系统栏（Windows 的标题栏/边框由原生窗口管理）。
class SystemUiModeController with WidgetsBindingObserver {
  SystemUiModeController({required ThemeController theme}) : _theme = theme;

  final ThemeController _theme;

  /// 最近一次真正下发的模式（同值去重；`null` = 本次会话还没下发过）。
  ///
  /// 播放态/进度条之类的高频通知不会走到这里——本类只监听 ThemeController，
  /// 但它仍会在外观切换等场景被通知，去重让平台通道只吃「真正变化」那一次。
  SystemUiMode? _applied;

  bool _started = false;

  /// 测试用：最近一次下发的模式。
  @visibleForTesting
  SystemUiMode? get appliedMode => _applied;

  /// 开始接管：随主题设置变化重算，并在回前台时重放一次。
  ///
  /// 幂等：重复调用不会重复挂监听。
  void start() {
    if (_started) return;
    _started = true;
    _theme.addListener(sync);
    WidgetsBinding.instance.addObserver(this);
    sync();
  }

  /// 停止接管（不主动恢复系统栏：进程即将结束，改与不改都无意义）。
  void dispose() {
    if (!_started) return;
    _started = false;
    _theme.removeListener(sync);
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // 锁屏、下拉通知栏、切后台再回来时，系统可能已把系统栏放回来；此时内存
    // 里的 _applied 还是旧值，不去重会误判「已经是我要的状态」而不再下发。
    _applied = null;
    sync();
  }

  /// 忽略去重再下发一次。
  ///
  /// 用于「引擎可能还没就绪」的时机（车机开机自启时引擎先于 Activity 起来，
  /// 生命周期已经是 resumed，不会再回调一次）：首帧后补一发即可，不必等用户
  /// 切前台。
  void reapply() {
    _applied = null;
    sync();
  }

  /// 按当前设置计算并下发系统栏模式（同值去重）。
  ///
  /// 车机模式下两个设置项任一翻转都会经 ThemeController 通知触发本方法，
  /// 因此不额外监听设置页。
  void sync() {
    if (isDesktopFormFactor) return;
    final carMode = _theme.carModeEnabled;
    final hide = carMode && _theme.carHideSystemBar;
    final mode = hide ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge;
    if (_applied == mode) return;
    _applied = mode;
    debugPrint(
      '[CAR] 系统栏模式 → ${mode.name}（carMode=$carMode '
      'hideSystemBar=${_theme.carHideSystemBar}）',
    );
    unawaited(_apply(mode));
  }

  /// 下发到平台；web / 未实现该通道的宿主只记一行日志，不让异常冒到 zone。
  Future<void> _apply(SystemUiMode mode) async {
    try {
      await SystemChrome.setEnabledSystemUIMode(mode);
    } catch (e) {
      // 下发失败：清掉去重标记，等下一次 sync（设置变化 / 回前台 / reapply）
      // 重试；否则会一直认为「已经是我要的状态」而再也不发。
      if (_applied == mode) _applied = null;
      debugPrint('[CAR] 系统栏模式下发失败（宿主无实现则忽略），下次重试：$e');
    }
  }
}
