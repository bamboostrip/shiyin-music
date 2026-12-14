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
/// 各 Android 版本上的实际效果（Flutter 3.44.8 引擎 `PlatformPlugin` 源码核实，
/// 改 Flutter 版本时需重新核对）：
/// - Android 10–14（API 29–34）：`edgeToEdge` 与 `immersiveSticky` 都生效；
/// - Android 8.0–9（API 26–28，在本仓 minSdk 之内）：`edgeToEdge` 是**空操作**
///   （引擎只在 API 29+ 处理它），窗口永远停在系统默认的 fitted 形态，
///   `MediaQuery.padding` 左右恒为 0；`immersiveSticky` 照常生效。所以从沉浸
///   退回时不能只发 `edgeToEdge`，必须先用 [SystemUiMode.manual] 让引擎把记的
///   flag 复位——否则系统栏藏起来就再也回不来（见 [_apply]）；
/// - Android 15+（API 35+）：系统强制 edge-to-edge，`immersiveSticky` 被忽略。
///
/// 注意：`immersiveSticky` 是**尽力而为**。本仓用 Flutter 默认的 targetSdk 36，
/// Flutter 文档写明：targetSdk 35+ 要走 edge-to-edge 迁移，targetSdk 36+ 起
/// 系统直接忽略 leanBack / immersive / immersiveSticky —— 老车机
/// （Android ≤14）能藏起来，新的 Android 15/16 设备藏不住。因此真正兜住
/// issue #48 的是壳子对左右 `MediaQuery.padding` 的消费（见
/// ui/pages/app_shell.dart），隐藏开关只是车机用户的可选增强。
///
/// 为什么默认也要 edgeToEdge：这是 App 打开过播放页之后本来就一直所处的
/// 状态（也是 Android 15+ / targetSdk 35+ 的默认形态），统一到这里可以
/// 顺带消掉「首次进入与之后不一致」以及播放页切换时整窗重排一次的跳变。
/// 必须配合壳子消费 `MediaQuery.padding`（AppShell，issue #48 已加）。
///
/// 软键盘：Android 上键盘一弹出，系统就会强制放回状态栏 / 导航栏，收起后
/// 不会自己再藏起来；且收起后 1 秒内不受理「隐藏系统栏」的请求（防恶意软件
/// 锁死导航键）。本类在键盘收起后延迟重放，见 [didChangeMetrics]。
///
/// 桌面形态完全不碰系统栏（Windows 的标题栏/边框由原生窗口管理）。
class SystemUiModeController with WidgetsBindingObserver {
  SystemUiModeController({required ThemeController theme}) : _theme = theme;

  /// 软键盘收起后，隔多久才重新隐藏系统栏。
  ///
  /// Android 只保证「键盘收起 1 秒后」才受理隐藏请求；收起动画期间 inset
  /// 逐帧回落，检测点可能早于系统认定的收起时刻，这里再留半秒余量。
  static const Duration _imeClosedRehideDelay = Duration(milliseconds: 1500);

  final ThemeController _theme;

  /// 最近一次真正下发的模式（同值去重；`null` = 本次会话还没下发过）。
  ///
  /// 播放态/进度条之类的高频通知不会走到这里——本类只监听 ThemeController，
  /// 但它仍会在外观切换等场景被通知，去重让平台通道只吃「真正变化」那一次。
  SystemUiMode? _applied;

  bool _started = false;

  /// 平台侧是否停在沉浸态（最近一次下发的是 [SystemUiMode.immersiveSticky]）。
  ///
  /// 与 [_applied] 分开记：[reapply] / 回前台会清掉 [_applied] 用于去重，但
  /// 「平台现在是沉浸的」不随之改变；退出沉浸时仍要靠它判断是否需要复位。
  bool _immersiveOnPlatform = false;

  /// 软键盘当前是否可见（根视图 `viewInsets.bottom > 0`）。
  bool _imeVisible = false;

  /// 键盘收起后的等待定时器，兼作「隐藏系统栏」的锁定期，见 [didChangeMetrics]。
  Timer? _imeClosedTimer;

  /// 请求序号：每次真正下发时自增。回包后用它判断自己是否已被更新的请求
  /// 取代（取代了就不该再改任何状态）。
  int _requestSeq = 0;

  /// 测试用：最近一次下发的模式。
  @visibleForTesting
  SystemUiMode? get appliedMode => _applied;

  /// 按当前设置应当处于的模式。
  SystemUiMode get _desiredMode => _theme.carModeEnabled && _theme.carHideSystemBar
      ? SystemUiMode.immersiveSticky
      : SystemUiMode.edgeToEdge;

  /// 开始接管：随主题设置变化重算，并在回前台 / 键盘收起后重放。
  ///
  /// 幂等：重复调用不会重复挂监听。
  void start() {
    if (_started) return;
    _started = true;
    _theme.addListener(sync);
    WidgetsBinding.instance.addObserver(this);
    _imeVisible = _readImeVisible();
    sync();
  }

  /// 停止接管（不主动恢复系统栏：进程即将结束，改与不改都无意义）。
  void dispose() {
    if (!_started) return;
    _started = false;
    _cancelImeClosedTimer();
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

  /// 键盘收起后重放沉浸态。
  ///
  /// 只认「弹出 ↔ 收起」的翻边；键盘动画期间 inset 逐帧变化不触发。
  /// 收起后不立刻重放，而是起一个 [_imeClosedRehideDelay] 的定时器：
  /// - 到点时如果仍要沉浸，[reapply] 把系统栏再藏回去；
  /// - 期间任何切到沉浸的请求（刚搜完歌就打开开关，或者关了又开），[sync]
  ///   都会压着不发，等定时器到点——现在发会被系统静默忽略，造成「以为藏了
  ///   其实没藏」。
  @override
  void didChangeMetrics() {
    if (!_started || isDesktopFormFactor) return;
    final imeVisible = _readImeVisible();
    if (imeVisible == _imeVisible) return;
    _imeVisible = imeVisible;
    _cancelImeClosedTimer();
    // 键盘弹出：系统栏本来就该显示，等收起再说。
    if (imeVisible) return;
    _imeClosedTimer = Timer(_imeClosedRehideDelay, () {
      _imeClosedTimer = null;
      if (_desiredMode == SystemUiMode.immersiveSticky) reapply();
    });
  }

  /// 忽略去重再下发一次。
  ///
  /// 用于「引擎可能还没就绪」的时机（车机开机自启时引擎先于 Activity 起来，
  /// 生命周期已经是 resumed，不会再回调一次）：首帧后补一发即可，不必等用户
  /// 切前台。
  void reapply() {
    if (!_started) return;
    _applied = null;
    sync();
  }

  /// 按当前设置计算并下发系统栏模式（同值去重）。
  ///
  /// 车机模式下两个设置项任一翻转都会经 ThemeController 通知触发本方法，
  /// 因此不额外监听设置页。
  void sync() {
    if (!_started || isDesktopFormFactor) return;
    final carMode = _theme.carModeEnabled;
    final mode = _desiredMode;
    if (_applied == mode) return;
    // 键盘刚收起的锁定期内不发隐藏请求，等定时器到点。定时器在这里刻意不
    // 取消：关了又开同样要受锁定期约束，否则那次「开」会被系统静默忽略，
    // 造成「以为藏了、其实系统栏还亮着」。
    if (mode == SystemUiMode.immersiveSticky && _imeClosedTimer != null) return;
    _applied = mode;
    debugPrint(
      '[CAR] 系统栏模式 → ${mode.name}（carMode=$carMode '
      'hideSystemBar=${_theme.carHideSystemBar}）',
    );
    unawaited(_apply(mode, ++_requestSeq));
  }

  /// 下发到平台；web / 未实现该通道的宿主只记一行日志，不让异常冒到 zone。
  ///
  /// [seq] 是本次请求的序号，回包后用来判断自己是否仍是最新请求。
  Future<void> _apply(SystemUiMode mode, int seq) async {
    try {
      if (mode == SystemUiMode.immersiveSticky) {
        _immersiveOnPlatform = true;
        await SystemChrome.setEnabledSystemUIMode(mode);
        return;
      }
      if (!_immersiveOnPlatform) {
        await SystemChrome.setEnabledSystemUIMode(mode);
        return;
      }
      // 退出沉浸：先让引擎把它记的 flag 复位回默认（系统栏可见），再切目标
      // 模式。这一步在 Android 8–9 上是唯一的恢复途径（edgeToEdge 在那里是
      // 空操作）。
      //
      // 两条必须连发、中间不等回包：`manual` 会让窗口先缩回 fitted（让开
      // 导航栏、读不到 inset），`edgeToEdge` 再铺回整屏。两条之间若隔一次
      // 平台往返，主线程可能刚好遍历一次，屏幕上就是一帧宽度不同的布局
      // （MediaQuery.size 变了）；连发时两条在同一段主线程消息里处理完，
      // 窗口管理器只看到终态。
      await Future.wait([
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: const [SystemUiOverlay.top, SystemUiOverlay.bottom],
        ),
        SystemChrome.setEnabledSystemUIMode(mode),
      ]);
      // 等回包期间有了更新的请求：沉浸标记归它管，这里不动。
      if (seq != _requestSeq) return;
      _immersiveOnPlatform = false;
    } catch (e) {
      // 下发失败：清掉去重标记，等下一次 sync（设置变化 / 回前台 / reapply）
      // 重试；否则会一直认为「已经是我要的状态」而再也不发。沉浸标记保持
      // 为真，重试时仍会先复位。
      if (seq == _requestSeq) _applied = null;
      debugPrint('[CAR] 系统栏模式下发失败（宿主无实现则忽略），下次重试：$e');
    }
  }

  /// 引擎在 API 30+ 直接上报 ime() inset；API <30 用「底部 inset ≥ 屏高 18%」
  /// 判定键盘（`FlutterView.guessBottomKeyboardInset`），导航栏那几十像素不算。
  /// 所以两种版本上，键盘收起后 `viewInsets.bottom` 都会回到 0。
  bool _readImeVisible() {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    return view != null && view.viewInsets.bottom > 0;
  }

  void _cancelImeClosedTimer() {
    _imeClosedTimer?.cancel();
    _imeClosedTimer = null;
  }
}
