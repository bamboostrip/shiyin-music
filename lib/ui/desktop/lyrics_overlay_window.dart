// 桌面歌词悬浮窗（desktop_multi_window 子窗口入口 + UI）。
//
// 仅在 Windows 桌面形态由主窗经 WindowsDesktopLyricsBridge 创建；
// 子窗口引擎会重新执行 main()（desktop_multi_window 约定），main.dart
// 顶部按 `multi_window` 参数分流到本文件 [runLyricsOverlayWindow]。
//
// 消息协议（main -> sub）：
// - updateLyric    {current, next, isPlaying}
// - updatePlayState {isPlaying}（仅播放态变化；不触发换句重置进度）
// - updateSettings {DesktopLyricsSettings.toMap()}
// - updateLikeState {liked, canLike, songHash}（收藏态：红心按钮是否显示/
//   是否点亮；songHash 点击时原样回传，主窗校验歌曲未变）
// 消息协议（sub -> main）：
// - windowClosed   {}（用户手动关闭悬浮窗）
// - overlayReady   {}（子引擎消息通道就绪，主窗收到后补发缓存的歌词与设置，
//   消除 createWindow 到 setMethodHandler 之间启动窗口期的消息丢失）
// - controlPlayback (action: 'previous' | 'togglePlay' | 'next')（悬停播控条触发主窗播控）
// - setLyricsLocked (locked: bool)（工具栏锁定按钮请求切换锁定状态；子窗不本地
//   直改，由主窗落盘并经 updateSettings 回推后统一重建 + 重设穿透）
// - toggleLike     (songHash: String)（工具栏红心被点；主窗校验后切换收藏，
//   收藏态经 updateLikeState 回流，子窗不本地直改）
// - overlayPosition {left, bottom}（拖动结束/关窗前上报窗口底边左角；主窗
//   写入独立位置小文件 OverlayPositionStore。子窗不读不写 prefs：Windows
//   上两引擎各缓存一份整文件快照，跨引擎写盘互相覆盖；且大 prefs 每次整
//   文件同步写盘会卡主窗 isolate。位置恢复由主窗 createWindow 后 setFrame
//   完成，子窗启动不再自行恢复位置）
import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodCall;
import 'package:window_manager/window_manager.dart';

import '../../services/desktop_lyrics_service.dart';
import '../../services/windows_desktop_lyrics_bridge.dart';
import '../app_theme.dart';
import '../design_tokens.dart';
import 'lyrics_karaoke_line.dart';

/// 子窗口控制器（入口函数创建后模块级持有，供关闭流程使用）。
WindowController? _overlayWindowController;

/// 拖动结束后位置持久化的防抖间隔（WM_MOVE 风暴下合并落盘）。
const Duration _kPersistDebounce = Duration(milliseconds: 500);

/// 关闭流程重入 guard：closeLyricsOverlayWindow 可能由用户点 X、
/// Alt+F4（onWindowClose 漏斗）与主窗侧 hide（window.close 被
/// preventClose 拦截后转入漏斗）并发触发，只执行一次。
bool _overlayCloseInFlight = false;

/// 快捷菜单展开时为让菜单带可见而对窗口做的临时下移量（逻辑 px，
/// 收起态恒为 [Offset.zero]）。
///
/// 卡片贴屏幕顶时，窗口顶边本就在屏幕上沿之外（见 issue #23），窗口顶部
/// 的常驻菜单带整体在屏外，点齿轮会"没反应"。此时把窗口临时下移
/// （[WindowsDesktopLyricsBridge.menuNudgeForMenuVisibility]），菜单收起后
/// 原路移回。落盘位置必须扣掉这笔临时位移——用户记忆的是"菜单收起时的
/// 歌词位置"，否则每次展开菜单后关窗，下次启动歌词就矮了一截。
Offset _overlayMenuNudge = Offset.zero;

/// 上报当前窗口位置给主窗落盘（防抖取消失效时与关闭前补存共用）。
///
/// 上报**窗口底边左角**（逻辑坐标）。窗口高度现恒定
/// （[WindowsDesktopLyricsBridge.overlayFixedWindowHeight]），底边语义是
/// 迁移（四）引入并保留的锚点——对窗口高度未来演进免疫；恢复时按恒定
/// 窗口高度反推顶边。高度取自活窗口实测值，不直读常量，窗口高度若再
/// 演进此处无需改动。
///
/// 为什么不在子窗直接写 SharedPreferences：Windows 上主窗与歌词悬浮窗是
/// 两个独立 Flutter 引擎，`shared_preferences_windows` 在每个引擎各自缓存
/// 一份**整文件快照**，每次 `set*` 都把自己那份旧快照整份写回文件。子窗
/// 落盘后主窗随后任意一次写盘（开关桌面歌词、保存设置等）就会把位置覆盖
/// 回旧值，且主窗自己的缓存永远读不到新位置——重开悬浮窗总是回到启动时
/// 的落点。因此位置统一经 `overlayPosition` 消息交给主窗写入独立小文件
/// （`OverlayPositionStore`，不碰大 prefs 文件，见
/// [WindowsDesktopLyricsBridge.persistOverlayPosition]）。
///
/// 等待主窗回包设 500ms 超时：关窗漏斗会 `await` 本函数，主窗极忙时不能
/// 让关闭悬浮窗卡住（拖动结束已上报过位置，丢的只是关窗这一笔补存）。
Future<void> persistOverlayWindowPosition() async {
  try {
    // 单次 getBounds 取全量几何：getPosition/getSize 底层各自再发一次
    // getBounds 原生调用，拆开是两次往返，读数间窗口若在移动可能撕裂。
    final bounds = await windowManager.getBounds();
    // 临时菜单位移同步捕获（await 之后可能已被收起清零）。
    final nudge = _overlayMenuNudge;
    await DesktopMultiWindow.invokeMethod(
      0,
      'overlayPosition',
      <String, dynamic>{
        'left': bounds.left - nudge.dx,
        'bottom': bounds.bottom - nudge.dy,
      },
    ).timeout(const Duration(milliseconds: 500));
  } on Exception {
    // 位置持久化失败不影响展示（主窗退出中/超时/测试无通道等）。
  }
}

/// 仅供单测固定"菜单临时位移"状态（生产路径由 `_HoverableOverlayState`
/// 的快捷菜单收展维护，见 [_overlayMenuNudge]）。
@visibleForTesting
void debugSetOverlayMenuNudge(Offset nudge) => _overlayMenuNudge = nudge;

/// desktop_multi_window 子窗口参数判定（约定见包源码：
/// args = ['multi_window', windowId, argumentsJson]）。
bool isLyricsOverlayWindowArgs(List<String> args) {
  return args.length >= 2 && args.first == 'multi_window';
}

/// 子窗口入口：桌面歌词悬浮窗。
///
/// 注意：必须在 main() 任何重量级初始化（音频服务/窗口管理/DesktopWindow）
/// 之前调用并 return；本函数自带子引擎所需的最小初始化。
@pragma("vm:entry-point")
Future<void> runLyricsOverlayWindow(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // 参数解析失败直接返回，不让子引擎带病启动（此前 jsonDecode/int.parse
  // 无保护，畸形参数会导致子引擎未处理异常）。
  WindowController? windowController;
  try {
    if (args.length < 2) {
      return;
    }
    windowController = WindowController.fromWindowId(int.parse(args[1]));
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] 解析窗口ID失败: $e');
    return;
  }
  _overlayWindowController = windowController;
  final shownController = windowController;
  // 穿透调度器：显示前登记、显示后施加（防隐藏期 WS_EX_LAYERED 空白窗）。
  _overlayPassthroughScheduler = OverlayPassthroughScheduler(
    onApply: applyDesktopLyricsPassthrough,
  );

  var settings = const DesktopLyricsSettings();
  var current = '';
  var next = '';
  var isPlaying = false;
  var progress = 0.0;
  var activeOnBottom = false;
  // 收藏红心：初始态随 createWindow 参数下发，之后由 updateLikeState 推送。
  var liked = false;
  var canLike = false;
  var likeSongHash = '';
  // 显示器可见区（主窗下发，逻辑坐标）：自定义拖动与菜单展开让位用。
  // 为空（主窗拿不到显示器信息）时退回原生 DragToMoveArea 拖动。
  var visibleAreas = const <Rect>[];
  // 记忆位置（底边左角逻辑坐标，主窗下发）：只做逻辑恢复兜底，子窗不读
  // 不写任何位置存储（prefs 大文件跨引擎快照互相覆盖，见
  // OverlayPositionStore 注释）。
  Offset? restoreOrigin;
  if (args.length > 2 && args[2].isNotEmpty) {
    try {
      // 包 0.2.1 的 WindowController 无 arguments getter，
      // 初始参数经 createWindow 的 arguments 字符串由 main(args[2]) 传入。
      final initialArgs = jsonDecode(args[2]) as Map<String, dynamic>;
      settings = DesktopLyricsSettings.fromMap(
        (initialArgs['settings'] as Map?)?.cast<String, dynamic>() ??
            const <String, dynamic>{},
      );
      current = initialArgs['current'] as String? ?? '';
      next = initialArgs['next'] as String? ?? '';
      isPlaying = initialArgs['isPlaying'] as bool? ?? false;
      progress = (initialArgs['progress'] as num?)?.toDouble() ?? 0.0;
      activeOnBottom = initialArgs['activeOnBottom'] as bool? ?? false;
      liked = initialArgs['liked'] as bool? ?? false;
      canLike = initialArgs['canLike'] as bool? ?? false;
      likeSongHash = initialArgs['songHash'] as String? ?? '';
      visibleAreas = WindowsDesktopLyricsBridge.decodeVisibleAreas(
        initialArgs['visibleAreas'],
      );
      final restore = initialArgs['restoreOrigin'];
      if (restore is List &&
          restore.length >= 2 &&
          restore[0] is num &&
          restore[1] is num) {
        restoreOrigin = Offset(
          (restore[0] as num).toDouble(),
          (restore[1] as num).toDouble(),
        );
      }
    } catch (e) {
      debugPrint('[桌面歌词悬浮窗] 解析初始参数失败，使用默认值: $e');
    }
  }

  // 每个原生窗口调用独立 try/catch：此前任何一步抛异常都会中断整个
  // 子引擎启动。互不干扰。
  // 子引擎内 window_manager 作用于本悬浮窗自身（ensureInitialized 将
  // native_window 绑定为当前引擎根 HWND，见 window_manager 源码）。
  try {
    await windowManager.ensureInitialized();
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] ensureInitialized 失败: $e');
  }
  try {
    await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] setTitleBarStyle 失败: $e');
  }
  try {
    await windowManager.setAsFrameless();
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] setAsFrameless 失败: $e');
  }
  try {
    await windowManager.setHasShadow(false);
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] setHasShadow 失败: $e');
  }
  try {
    await windowManager.setBackgroundColor(Colors.transparent);
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] setBackgroundColor 失败: $e');
  }
  try {
    await windowManager.setAlwaysOnTop(true);
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] setAlwaysOnTop 失败: $e');
  }
  // 注意：setPreventClose(true) 不在这里开启，必须延后到首帧完成
  // （_LyricsOverlayHomeState.initState 已注册 WindowListener）之后，见
  // 下方 addPostFrameCallback。启动窗口期若先拦截关闭而监听未挂载，主窗
  // 快速关窗发出的 WM_CLOSE 会被原生拦下且 onWindowClose 事件丢失，旧窗
  // 永远关不掉（快速连点开关会堆出多个桌面歌词窗）；在那之前
  // preventClose=false，WM_CLOSE 直接由系统销毁窗口，不会留下孤儿窗。
  // 桌面歌词属于纯悬浮组件，不应在系统任务栏占据独立图标。
  try {
    await windowManager.setSkipTaskbar(true);
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] setSkipTaskbar 失败: $e');
  }
  try {
    await windowManager.setTitle('桌面歌词');
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] setTitle 失败: $e');
  }
  try {
    // 窗口高度恒定（容纳最大卡片）：设置（模式/字号）变化只在 Flutter 层
    // 重排，原生窗口永不因此 resize —— 透明无框窗原生 resize 时 DWM 会
    // 用旧帧拉伸合成新尺寸，步进连点表现为一卡一卡（历史上菜单收展
    // 原生 124↔296 切换闪帧同源，当时已改为常驻高度）。
    await windowManager.setSize(
      const Size(
        WindowsDesktopLyricsBridge.overlayWidth,
        WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      ),
    );
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] setSize 失败: $e');
  }
  // 启动即按应用设置准备穿透（锁定=全穿透；主窗缓存的 settings 随
  // createWindow 参数传入，重建路径上穿透状态与应用设置一致）。
  // 注意：穿透样式必须延迟到窗口 show() 之后再施加——
  // windowManager.setIgnoreMouseEvents 会给窗口加 WS_EX_LAYERED，
  // 若在窗口仍隐藏时设置，Flutter 的 DComp 内容面将永久无法呈现
  // （表现为锁定状态下重开/重启后歌词窗口空白），故此处只登记待应用。
  schedulePassthroughAfterShown(settings);

  // 记忆位置（底边左角逻辑坐标）由主窗随 createWindow 参数下发（主窗已按
  // 可见区钳制）：子窗不读不写任何位置存储/prefs（跨引擎整文件快照会互相
  // 覆盖）。主窗已用 setFrame 按物理像素预置位置，这里再按 window_manager
  // 逻辑坐标 setPosition 兜底 screen_retriever 拿不到可见区时的 DPI 换算
  // 与混合缩放多屏的落点精度。
  final savedOrigin = restoreOrigin;
  if (savedOrigin != null) {
    try {
      await windowManager.setPosition(
        Offset(
          savedOrigin.dx,
          savedOrigin.dy - WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
        ),
      );
    } catch (e) {
      debugPrint('[桌面歌词悬浮窗] 恢复窗口位置失败: $e');
    }
  }

  final model = _OverlayModel(
    settings: settings,
    current: current,
    next: next,
    isPlaying: isPlaying,
    progress: progress,
    activeOnBottom: activeOnBottom,
    liked: liked,
    canLike: canLike,
    likeSongHash: likeSongHash,
    visibleAreas: visibleAreas,
  );

  // 尽早注册消息处理，缩短主窗早期消息的丢失窗口期
  // （主窗 createWindow 后立即推送初始内容）。
  try {
    DesktopMultiWindow.setMethodHandler((
      MethodCall call,
      int fromWindowId,
    ) async {
      switch (call.method) {
        case 'updateLyric':
          final message = (call.arguments as Map?)?.cast<String, dynamic>();
          if (message != null) {
            model
              ..current = message['current'] as String? ?? model.current
              ..next = message['next'] as String? ?? model.next
              ..isPlaying = message['isPlaying'] as bool? ?? model.isPlaying
              ..activeOnBottom = message['activeOnBottom'] as bool? ?? false
              // 换句即重置逐字进度：新句从 0 开始（进度由随后的
              // updateProgress 帧驱动）。
              ..progress = 0.0;
          }
        case 'updatePlayState':
          // 仅播放态变化：不得走 updateLyric 的换句重置，否则每次
          // 暂停/缓冲都清掉当前句已唱的高亮进度。
          final message = (call.arguments as Map?)?.cast<String, dynamic>();
          if (message != null) {
            model.isPlaying = message['isPlaying'] as bool? ?? model.isPlaying;
          }
        case 'updateProgress':
          final message = (call.arguments as Map?)?.cast<String, dynamic>();
          if (message != null) {
            model.progress = (message['progress'] as num?)?.toDouble() ?? 0.0;
            model.isPlaying = message['isPlaying'] as bool? ?? model.isPlaying;
          }
        case 'updateSettings':
          final message = (call.arguments as Map?)?.cast<String, dynamic>();
          if (message != null) {
            model.settings = DesktopLyricsSettings.fromMap(message);
            // 同样经调度器：显示前只登记，避免隐藏期加 WS_EX_LAYERED
            // 导致的空白窗（见 OverlayPassthroughScheduler 注释）。
            await schedulePassthroughAfterShown(model.settings);
          }
        case 'updateLikeState':
          final message = (call.arguments as Map?)?.cast<String, dynamic>();
          if (message != null) {
            model
              ..liked = message['liked'] as bool? ?? false
              ..canLike = message['canLike'] as bool? ?? false
              ..likeSongHash = message['songHash'] as String? ?? '';
          }
      }
      return null;
    });
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] 注册消息处理失败: $e');
  }

  // 向主窗上报就绪：启动窗口期内主窗的推送会因通道未就绪而丢失，
  // 主窗收到后会补发缓存的歌词与设置。
  try {
    await DesktopMultiWindow.invokeMethod(0, 'overlayReady');
  } catch (e) {
    debugPrint('[桌面歌词悬浮窗] overlayReady 上报失败: $e');
  }

  // 子引擎异常上报：必须与 binding 同 zone，不能用 runZonedGuarded 包 runApp
  // （binding 在根 zone 初始化，换 zone 会触发 Zone mismatch 断言）。
  final flutterOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    debugPrint(
      '[桌面歌词悬浮窗] FlutterError: ${details.exception}\n${details.stack}',
    );
    flutterOnError?.call(details);
  };
  WidgetsBinding.instance.platformDispatcher.onError = (error, stack) {
    debugPrint('[桌面歌词悬浮窗] 未捕获异步异常: $error\n$stack');
    return true;
  };
  runApp(_LyricsOverlayApp(model: model));
  // 插件创建的窗口初始隐藏（源码 ShowWindow(SW_HIDE)）。首帧渲染完成
  // 后再显示：此前 show() 在 runApp 之前调用，空窗口先行贴屏，
  // 既闪现白底默认窗，也可能与引擎首帧初始化竞态。
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    try {
      // 此刻 runApp 已构建 _LyricsOverlayHomeState.initState 注册好
      // WindowListener，再开启关闭拦截并显示：之后主窗 hide / Alt+F4 的
      // WM_CLOSE 才会被拦下并可靠送到 onWindowClose → 关闭漏斗。启动
      // 窗口期保持 preventClose=false，主窗快速关窗时系统直接销毁窗口，
      // 不会留下关不掉的孤儿窗（快速连点开关堆出多个桌面歌词）。
      final shown = await showOverlayAfterPreventCloseArmed(
        isClosing: () => _overlayCloseInFlight,
        preventClose: () async {
          try {
            await windowManager.setPreventClose(true);
          } catch (e) {
            // 拦截能力不可用不应阻塞显示（退化为原生直接销毁，不产生孤儿窗）。
            debugPrint('[桌面歌词悬浮窗] setPreventClose 失败: $e');
          }
        },
        show: () => shownController.show(),
      );
      if (!shown) return;
      // 窗口已可见：现在施加穿透样式才安全（隐藏期设置会导致内容面
      // 永久空白），并补施显示前登记的锁定穿透。
      _overlayPassthroughScheduler?.markShown();
      await _overlayPassthroughScheduler?.flushPending();
      // 窗口显示后确认跳过任务栏（防 Windows Shell 在 ShowWindow 阶段补加 Tab）
      try {
        await windowManager.setSkipTaskbar(true);
      } catch (_) {}
    } catch (e) {
      debugPrint('[桌面歌词悬浮窗] show 失败: $e');
    }
  });
}

/// 首帧后的显示准备：先开启关闭拦截（preventClose），再 show 窗口。
///
/// 契约（防止"快速连续点开关堆出多个桌面歌词窗"）：
/// - 必须在首帧 postFrame（[WindowListener] 已在 initState 注册）之后调用，
///   保证 `WM_CLOSE` 被拦截后事件一定有监听器接收 → 关闭漏斗可靠执行；
/// - `preventClose` 必须先于 `show` 完成；
/// - 任一时刻若窗口已进入关闭漏斗（[isClosing] 为 true），不得再 show
///   （主窗 hide 的关闭可能正与首帧竞态）。
///
/// 返回是否真正执行了 show（false = 已进入关闭流程，跳过显示）。
Future<bool> showOverlayAfterPreventCloseArmed({
  required bool Function() isClosing,
  required Future<void> Function() preventClose,
  required Future<void> Function() show,
}) async {
  if (isClosing()) return false;
  await preventClose();
  if (isClosing()) return false;
  await show();
  return true;
}

/// 锁定即全穿透（QQ 音乐式基准）：locked ⇒ setIgnoreMouseEvents(true)，
/// 歌词纯文字常显、窗口不接收任何鼠标事件；解锁（locked=false）的命中
/// 测试不再在此整体开启 —— 窗口常驻展开高度后上方菜单带平时必须穿透
/// （否则挡下层应用点击），由未锁定态的光标轮询按区域切换（见
/// _HoverableOverlayState._pollCursor）。
/// 旧持久化字段 passthrough 仅保留兼容解析，不再参与穿透判定
/// （"触摸穿透"开关的语义已被锁定吸收）。
/// 公开为顶层函数以便单测固定锁定/解锁的穿透行为。
///
/// ⚠️ 只允许在窗口已经显示后调用（见 [schedulePassthroughAfterShown]）。
Future<void> applyDesktopLyricsPassthrough(
  DesktopLyricsSettings settings,
) async {
  if (!settings.locked) {
    // 解锁：区域穿透由 _HoverableOverlay 的轮询接管（子树 initState
    // 首拍即校准），此处直接整体开启接收会让菜单带挡住下层点击。
    return;
  }
  try {
    await windowManager.setIgnoreMouseEvents(true);
  } on Exception {
    // setIgnoreMouseEvents 失败不影响歌词展示。
  }
}

/// 穿透调度器：窗口显示前只登记最新设置，显示后再真正施加。
///
/// 根因：windowManager.setIgnoreMouseEvents 在 Windows 原生层给窗口加
/// WS_EX_TRANSPARENT | WS_EX_LAYERED。若在窗口仍处于隐藏状态（插件创建
/// 子窗后默认 SW_HIDE）时加 WS_EX_LAYERED，Flutter 子窗的 DComp 内容面
/// 将永久无法呈现——锁定状态下关闭后重开/随应用重启重建的歌词窗口一片
/// 空白即由此而来。窗口可见后增删该样式则安全（工具栏锁定/解锁已验证）。
/// 公开为类以便单测固定「显示前登记、显示后补施」的行为。
class OverlayPassthroughScheduler {
  OverlayPassthroughScheduler({required this.onApply});

  /// 实际施加函数（注入 windowManager 版本；单测注入记录桩）。
  final Future<void> Function(DesktopLyricsSettings settings) onApply;

  bool _shown = false;
  DesktopLyricsSettings? _pending;

  /// 窗口已显示：此后每次调用立即施加。
  void markShown() {
    _shown = true;
  }

  /// 请求施加穿透；窗口尚未显示时仅登记，待 markShown 后补施。
  Future<void> apply(DesktopLyricsSettings settings) async {
    if (!_shown) {
      _pending = settings;
      return;
    }
    _pending = null;
    await onApply(settings);
  }

  /// markShown 后补施显示前登记的最后一笔设置（可能为 null = 无需施加）。
  Future<void> flushPending() async {
    final pending = _pending;
    _pending = null;
    if (pending != null) {
      await onApply(pending);
    }
  }
}

/// 本子窗口的穿透调度器（入口函数创建，updateSettings 与 show 流程共用）。
OverlayPassthroughScheduler? _overlayPassthroughScheduler;

/// 窗口显示前的穿透登记入口（供启动流程与 updateSettings 消息复用）。
Future<void> schedulePassthroughAfterShown(
  DesktopLyricsSettings settings,
) async {
  await _overlayPassthroughScheduler?.apply(settings);
}

/// 关闭悬浮窗的统一漏斗：补存位置 → 通知主窗 → 解除关闭拦截 → 销毁自身。
///
/// 触发来源：卡片关闭按钮、Alt+F4/任务栏关闭（首帧后 preventClose 拦截经
/// [_LyricsOverlayHomeState.onWindowClose] 转入）、主窗侧 hide 的
/// window.close()（首帧后同样被拦截转入；主窗凭 _visible=false 识别并忽略
/// 其 windowClosed 上报，不会误翻持久化开关。首帧完成前的 hide 由系统直接
/// 原生销毁窗口，不进入本漏斗）。
Future<void> closeLyricsOverlayWindow() async {
  if (_overlayCloseInFlight) return;
  _overlayCloseInFlight = true;
  // 原生销毁不会执行 Dart dispose：先补存位置（拖动防抖 500ms 内的
  // 最后一次移动在此落盘；落盘自带语义键，见 persistOverlayWindowPosition）。
  await persistOverlayWindowPosition();
  try {
    await DesktopMultiWindow.invokeMethod(0, 'windowClosed');
  } on Exception {
    // 主窗可能已退出；仍然销毁自身。
  }
  // 必须用 WindowController.close()（原生 PostMessage(WM_SYSCOMMAND, SC_CLOSE)，
  // 仅销毁本子窗口并正确清理 WindowChannel/FlutterWindow）。子引擎内绝不可
  // 调用 window_manager.destroy()：其 Windows 实现为 PostQuitMessage(0)
  // （window_manager.cpp Destroy()），子引擎与主窗共享平台线程消息循环，
  // WM_QUIT 会连带退出整个应用。上游 destroy 相关崩溃记录
  // （MixinNetwork/flutter-plugins#137、window_manager#549）仅适用于
  // destroy() 关闭路径，本文件已不再使用。
  // 关闭拦截此时仍开着：SC_CLOSE 会被 preventClose 再次拦下，必须先解除。
  try {
    await windowManager.setPreventClose(false);
  } on Exception {
    // window_manager 不可用时 controller.close() 本就直接销毁。
  }
  final controller = _overlayWindowController;
  if (controller != null) {
    await controller.close();
  }
}

class _OverlayModel extends ChangeNotifier {
  _OverlayModel({
    required DesktopLyricsSettings settings,
    required String current,
    required String next,
    required bool isPlaying,
    double progress = 0.0,
    bool activeOnBottom = false,
    bool liked = false,
    bool canLike = false,
    String likeSongHash = '',
    List<Rect> visibleAreas = const <Rect>[],
  }) : _settings = settings,
       _current = current,
       _next = next,
       _isPlaying = isPlaying,
       _progress = progress,
       _activeOnBottom = activeOnBottom,
       _liked = liked,
       _canLike = canLike,
       _likeSongHash = likeSongHash,
       visibleAreas = List<Rect>.unmodifiable(visibleAreas);

  DesktopLyricsSettings _settings;
  String _current;
  String _next;
  bool _isPlaying;
  double _progress;
  bool _activeOnBottom;
  bool _liked;
  bool _canLike;
  String _likeSongHash;

  /// 显示器可见区（主窗随 createWindow 下发，逻辑坐标）：自定义拖动与
  /// 快捷菜单展开让位共用。会话内不刷新（显示器热插拔后需重开窗口）。
  final List<Rect> visibleAreas;

  DesktopLyricsSettings get settings => _settings;
  String get current => _current;
  String get next => _next;
  bool get isPlaying => _isPlaying;
  double get progress => _progress;

  /// 双行交替高亮：当前句是否落在下行（主窗按歌词行下标奇偶下发）。
  bool get activeOnBottom => _activeOnBottom;

  /// 当前歌曲是否已收藏（决定红心实心/空心）。
  bool get liked => _liked;

  /// 当前是否可收藏（未登录/本地歌/收藏歌单未就绪时为 false：不显示红心）。
  bool get canLike => _canLike;

  /// 收藏态对应的歌曲 hash：点击红心时原样回传，主窗校验后切换。
  String get likeSongHash => _likeSongHash;

  set settings(DesktopLyricsSettings value) {
    if (_settings == value) return;
    _settings = value;
    notifyListeners();
  }

  set current(String value) {
    if (_current == value) return;
    _current = value;
    notifyListeners();
  }

  set next(String value) {
    if (_next == value) return;
    _next = value;
    notifyListeners();
  }

  set isPlaying(bool value) {
    if (_isPlaying == value) return;
    _isPlaying = value;
    notifyListeners();
  }

  set progress(double value) {
    if (_progress == value) return;
    _progress = value;
    notifyListeners();
  }

  set activeOnBottom(bool value) {
    if (_activeOnBottom == value) return;
    _activeOnBottom = value;
    notifyListeners();
  }

  set liked(bool value) {
    if (_liked == value) return;
    _liked = value;
    notifyListeners();
  }

  set canLike(bool value) {
    if (_canLike == value) return;
    _canLike = value;
    notifyListeners();
  }

  set likeSongHash(String value) {
    if (_likeSongHash == value) return;
    _likeSongHash = value;
    notifyListeners();
  }
}

class _LyricsOverlayApp extends StatelessWidget {
  const _LyricsOverlayApp({required this.model});

  final _OverlayModel model;

  @override
  Widget build(BuildContext context) {
    // 与主窗一致：Windows 桌面排除语义树，规避 AXTree 竞态崩溃
    // （上游 flutter/flutter#190357 / #192180 未修复，详见 main.dart）。
    return ExcludeSemantics(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        home: _LyricsOverlayHome(model: model),
      ),
    );
  }
}

class _LyricsOverlayHome extends StatefulWidget {
  const _LyricsOverlayHome({required this.model});

  final _OverlayModel model;

  @override
  State<_LyricsOverlayHome> createState() => _LyricsOverlayHomeState();
}

class _LyricsOverlayHomeState extends State<_LyricsOverlayHome>
    with WindowListener {
  Timer? _persistDebounce;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    // 取消未触发的防抖保存并立即补存一次，避免最后一次移动丢失。
    _persistDebounce?.cancel();
    unawaited(persistOverlayWindowPosition());
    windowManager.removeListener(this);
    super.dispose();
  }

  // 拖动为原生模态循环，PointerUp 不一定派发回 Flutter；
  // onWindowMoved（原生 WM_EXITSIZEMOVE，**每次拖动只有一条**）在移动循环
  // 结束后触发，是持久化位置的唯一可靠时机；移动过程中的 WM_MOVING
  // （onWindowMove）本文件不监听。防抖只为合并连续多次拖动，不再承担
  // "合并 move 流"的职责。
  @override
  void onWindowMoved() {
    _persistDebounce?.cancel();
    _persistDebounce = Timer(_kPersistDebounce, () {
      unawaited(persistOverlayWindowPosition());
    });
  }

  /// 外部关闭（Alt+F4/任务栏关闭）或主窗 hide 关闭：首帧后已
  /// setPreventClose(true)，WM_CLOSE 被拦截转到这里而非直接销毁——
  /// 否则主窗零感知（包的 OnWindowClose 是空实现），桥接状态失步、
  /// 歌词静默冻结。统一走 closeLyricsOverlayWindow 漏斗。
  ///
  /// （首帧完成前 preventClose 仍为 false：启动窗口期的关闭由系统直接
  /// 销毁窗口，不会进入本回调，也不会遗留孤儿窗。）
  @override
  void onWindowClose() {
    unawaited(closeLyricsOverlayWindow());
  }

  Future<void> _controlPlayback(String action) async {
    try {
      await DesktopMultiWindow.invokeMethod(0, 'controlPlayback', action);
    } catch (e) {
      debugPrint('[桌面歌词悬浮窗] 发送播控指令 $action 失败: $e');
    }
  }

  /// 工具栏锁定按钮：只上报主窗，不本地直改锁定状态。由主窗落盘并经
  /// updateSettings 回推后统一重建子树 + 重设穿透（QQ 音乐式语义：
  /// 锁定即全穿透，解锁入口在主窗设置页/托盘）。
  Future<void> _setLocked(bool locked) async {
    try {
      await DesktopMultiWindow.invokeMethod(0, 'setLyricsLocked', locked);
    } catch (e) {
      debugPrint('[桌面歌词悬浮窗] 上报锁定状态 locked=$locked 失败: $e');
    }
  }

  Future<void> _updateSettings(DesktopLyricsSettings settings) async {
    widget.model.settings = settings;
    try {
      await DesktopMultiWindow.invokeMethod(
        0,
        'updateOverlaySettings',
        settings.toMap(),
      );
    } catch (e) {
      debugPrint('updateOverlaySettings failed: $e');
    }
  }

  Future<void> _openDetailedSettings() async {
    try {
      await DesktopMultiWindow.invokeMethod(0, 'openLyricsSettings');
    } catch (e) {
      debugPrint('openLyricsSettings failed: $e');
    }
  }

  /// 工具栏红心：只上报，不本地直改收藏态。主窗校验歌曲未变后切换收藏
  /// （乐观更新 + 失败回滚），结果经 updateLikeState 回推统一刷新。
  Future<void> _toggleLike() async {
    final songHash = widget.model.likeSongHash;
    if (songHash.isEmpty) return;
    try {
      await DesktopMultiWindow.invokeMethod(0, 'toggleLike', songHash);
    } catch (e) {
      debugPrint('[桌面歌词悬浮窗] 发送收藏指令失败: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.model,
      builder: (context, _) {
        final model = widget.model;
        return DesktopLyricsOverlayContent(
          settings: model.settings,
          current: model.current,
          next: model.next,
          isPlaying: model.isPlaying,
          progress: model.progress,
          activeOnBottom: model.activeOnBottom,
          isLiked: model.liked,
          canLike: model.canLike,
          onToggleLike: () => unawaited(_toggleLike()),
          visibleAreas: model.visibleAreas,
          onControlPlayback: (action) => unawaited(_controlPlayback(action)),
          onToggleLock: (locked) => unawaited(_setLocked(locked)),
          onClose: () => unawaited(closeLyricsOverlayWindow()),
          onUpdateSettings: (settings) => unawaited(_updateSettings(settings)),
          onOpenDetailedSettings: () => unawaited(_openDetailedSettings()),
        );
      },
    );
  }
}

/// 悬浮窗内容（公开以便桌面歌词单测直接校验锁定/解锁两套子树）。
///
/// - locked：纯歌词常显（QQ 音乐式全穿透）——**无** MouseRegion、无工具栏、
///   无容器背景/边框/hover 卡片；穿透后窗口收不到任何鼠标事件，独立子树
///   用于杜绝过渡帧残留任何 hover UI。
/// - 未锁定：保留悬停卡片 + 工具栏（播控/锁定/关闭），整卡可拖动。
class DesktopLyricsOverlayContent extends StatelessWidget {
  const DesktopLyricsOverlayContent({
    super.key,
    required this.settings,
    required this.current,
    required this.next,
    required this.isPlaying,
    this.progress = 0.0,
    this.activeOnBottom = false,
    this.isLiked = false,
    this.canLike = false,
    this.onToggleLike,
    required this.onControlPlayback,
    required this.onToggleLock,
    required this.onClose,
    this.onUpdateSettings,
    this.onOpenDetailedSettings,
    this.visibleAreas = const <Rect>[],
    this.cursorPositionProvider,
    this.windowPositionProvider,
    this.windowPositionSetter,
    this.ignoreMouseEventsSetter,
    this.appFocusedProvider,
    this.mouseCapturedProvider,
  });

  final DesktopLyricsSettings settings;
  final String current;
  final String next;
  final bool isPlaying;
  final double progress;

  /// 双行交替高亮：当前句是否落在下行（主窗按歌词行下标奇偶下发）。
  final bool activeOnBottom;

  /// 当前歌曲是否已收藏（红心实心/空心）。
  final bool isLiked;

  /// 当前是否可收藏：false 时工具栏不显示红心（与通知卡片同门槛）。
  final bool canLike;

  /// 红心被点：只上报主窗，收藏态由 updateLikeState 回流。
  final VoidCallback? onToggleLike;

  final ValueChanged<String> onControlPlayback;

  /// 参数为目标锁定状态（true=锁定）。
  final ValueChanged<bool> onToggleLock;
  final VoidCallback onClose;
  final ValueChanged<DesktopLyricsSettings>? onUpdateSettings;
  final VoidCallback? onOpenDetailedSettings;

  /// 显示器可见区（逻辑坐标，主窗下发）：为空时拖动退回原生
  /// `DragToMoveArea`（拿不到屏边界时不做自定义拖动，避免把窗口拖丢）。
  final List<Rect> visibleAreas;
  final Future<Offset?> Function()? cursorPositionProvider;
  final Future<Offset?> Function()? windowPositionProvider;

  /// 设置窗口逻辑坐标（默认 windowManager.setPosition；拖动与菜单让位用）。
  final Future<void> Function(Offset position)? windowPositionSetter;
  final Future<void> Function(bool ignore)? ignoreMouseEventsSetter;
  final Future<bool> Function()? appFocusedProvider;

  /// 本线程是否仍持有鼠标捕获（默认 `windowManager.isMouseCaptured`）。
  ///
  /// 拖动看门狗用：捕获丢失后引擎不再补发 pointer up，只能靠它收尾。
  final Future<bool> Function()? mouseCapturedProvider;

  @override
  Widget build(BuildContext context) {
    final Widget child = settings.locked
        ? _LockedLyricsBody(
            settings: settings,
            current: current,
            next: next,
            progress: progress,
            activeOnBottom: activeOnBottom,
            onToggleLock: onToggleLock,
            cursorPositionProvider: cursorPositionProvider,
            windowPositionProvider: windowPositionProvider,
            ignoreMouseEventsSetter: ignoreMouseEventsSetter,
          )
        : _HoverableOverlay(
            settings: settings,
            current: current,
            next: next,
            isPlaying: isPlaying,
            progress: progress,
            activeOnBottom: activeOnBottom,
            isLiked: isLiked,
            canLike: canLike,
            onToggleLike: onToggleLike,
            onControlPlayback: onControlPlayback,
            onToggleLock: onToggleLock,
            onClose: onClose,
            onUpdateSettings: onUpdateSettings,
            onOpenDetailedSettings: onOpenDetailedSettings,
            visibleAreas: visibleAreas,
            cursorPositionProvider: cursorPositionProvider,
            windowPositionProvider: windowPositionProvider,
            windowPositionSetter: windowPositionSetter,
            ignoreMouseEventsSetter: ignoreMouseEventsSetter,
            appFocusedProvider: appFocusedProvider,
            mouseCapturedProvider: mouseCapturedProvider,
          );
    return Material(type: MaterialType.transparency, child: child);
  }
}

/// 锁定态：歌词文字常显，悬停窗口淡入「🔒 解锁」胶囊徽标，悬停徽标临时解除穿透以响应点击解锁。
@visibleForTesting
class LockedLyricsBody extends StatefulWidget {
  const LockedLyricsBody({
    super.key,
    required this.settings,
    required this.current,
    required this.next,
    this.progress = 0.0,
    this.activeOnBottom = false,
    required this.onToggleLock,
    this.cursorPositionProvider,
    this.windowPositionProvider,
    this.ignoreMouseEventsSetter,
  });

  final DesktopLyricsSettings settings;
  final String current;
  final String next;
  final double progress;
  final bool activeOnBottom;
  final ValueChanged<bool> onToggleLock;
  final Future<Offset?> Function()? cursorPositionProvider;
  final Future<Offset?> Function()? windowPositionProvider;
  final Future<void> Function(bool ignore)? ignoreMouseEventsSetter;

  @override
  State<LockedLyricsBody> createState() => _LockedLyricsBodyState();
}

typedef _LockedLyricsBody = LockedLyricsBody;

class _LockedLyricsBodyState extends State<LockedLyricsBody> {
  bool _isHoveringWindow = false;
  bool _isHoveringPill = false;
  bool _polling = false;
  Timer? _pollTimer;
  int _pollTickCount = 0;
  Offset? _cachedWindowPos;

  @override
  void initState() {
    super.initState();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 80), (_) {
      _pollCursor();
    });
  }

  @override
  void didUpdateWidget(covariant LockedLyricsBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 外部（主窗设置推送）收到 updateSettings 会无条件重施
    // setIgnoreMouseEvents(locked)：用户正悬浮胶囊时穿透被加了回去，而本地
    // hover 标记仍为 true，轮询只认"状态迁移"就永远不会再恢复点击（胶囊
    // 死锁到光标移出再进）。重置标记后，下一轮轮询（≤80ms）按"新进入
    // 胶囊"重新解除穿透。
    if (oldWidget.settings != widget.settings) {
      _isHoveringWindow = false;
      _isHoveringPill = false;
      _cachedWindowPos = null;
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _setIgnoreMouseEvents(bool ignore) async {
    try {
      if (widget.ignoreMouseEventsSetter != null) {
        await widget.ignoreMouseEventsSetter!(ignore);
      } else {
        await windowManager.setIgnoreMouseEvents(ignore);
      }
    } catch (_) {}
  }

  Future<void> _pollCursor() async {
    if (_polling) return;
    _polling = true;
    try {
      Offset? cursorPos;
      try {
        cursorPos = widget.cursorPositionProvider != null
            ? await widget.cursorPositionProvider!()
            : await windowManager.getCursorScreenPoint();
      } catch (_) {}

      // 窗口位置只在拖动/主窗复位时变化（锁定态穿透后根本无法拖动），
      // 每轮都查纯是平台通道往返浪费：缓存并每 ~1s 校准一次，
      // 平时每轮只查光标（通道调用从 2 次/轮降到 1 次/轮）。
      _pollTickCount++;
      if (_cachedWindowPos == null || _pollTickCount % 12 == 0) {
        try {
          _cachedWindowPos = widget.windowPositionProvider != null
              ? await widget.windowPositionProvider!()
              : await windowManager.getPosition();
        } catch (_) {}
      }
      final windowPos = _cachedWindowPos;

      if (!mounted || cursorPos == null || windowPos == null) return;

      // 命中判定只认卡片带（窗口底部 overlayHeightFor 高，随设置伸缩）：
      // 其上是常驻菜单带与卡片伸缩预留的透明死区，锁定态无内容且穿透，
      // 光标扫过不应触发解锁胶囊淡入。
      final cardBandHeight = WindowsDesktopLyricsBridge.overlayHeightFor(
        widget.settings,
      );
      final cardBandTop =
          windowPos.dy +
          WindowsDesktopLyricsBridge.overlayFixedWindowHeight -
          cardBandHeight;
      final winRect = Rect.fromLTWH(
        windowPos.dx,
        cardBandTop,
        WindowsDesktopLyricsBridge.overlayWidth,
        cardBandHeight,
      );
      const pillWidth = 84.0;
      const pillHeight = 24.0;
      final pillLeft =
          windowPos.dx +
          (WindowsDesktopLyricsBridge.overlayWidth - pillWidth) / 2;
      final pillTop = cardBandTop + 2.0;
      final pillRect = Rect.fromLTWH(pillLeft, pillTop, pillWidth, pillHeight);

      if (winRect.contains(cursorPos)) {
        var stateChanged = false;
        if (!_isHoveringWindow) {
          _isHoveringWindow = true;
          stateChanged = true;
        }
        if (pillRect.contains(cursorPos)) {
          if (!_isHoveringPill) {
            _isHoveringPill = true;
            stateChanged = true;
            await _setIgnoreMouseEvents(false);
          }
        } else {
          if (_isHoveringPill) {
            _isHoveringPill = false;
            stateChanged = true;
            await _setIgnoreMouseEvents(true);
          }
        }
        if (!mounted) return;
        if (stateChanged) {
          setState(() {});
        }
      } else {
        if (_isHoveringWindow || _isHoveringPill) {
          _isHoveringWindow = false;
          _isHoveringPill = false;
          await _setIgnoreMouseEvents(true);
          if (!mounted) return;
          setState(() {});
        }
      }
    } finally {
      _polling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    return SizedBox(
      width: WindowsDesktopLyricsBridge.overlayWidth,
      // 窗口恒高（容纳最大卡片）；卡片贴窗口底，设置变化只在 Flutter 层
      // 把卡片在本 SizedBox 内伸缩，原生窗口不 resize（避免 DWM 撕裂）。
      height: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      child: Stack(
        children: [
          // 歌词主体限定在卡片带（窗口底部，高度随模式/字号动态）：上方
          // 是常驻菜单带 + 伸缩预留死区（锁定态无内容且穿透）。
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: WindowsDesktopLyricsBridge.overlayHeightFor(settings),
            child: buildOverlayLyricsBody(
              settings: settings,
              current: widget.current,
              next: widget.next,
              progress: widget.progress,
              activeOnBottom: widget.activeOnBottom,
            ),
          ),
          // 解锁胶囊：卡片顶之上的专属带内顶部居中（与未锁定态工具栏同带）。
          Positioned(
            left: 0,
            right: 0,
            bottom: WindowsDesktopLyricsBridge.overlayLyricsHeightFor(settings),
            height: WindowsDesktopLyricsBridge.lyricsTopInset,
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 2.0),
                child: AnimatedOpacity(
                  opacity: _isHoveringWindow ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 180),
                  child: IgnorePointer(
                    ignoring: !_isHoveringWindow,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => widget.onToggleLock(false),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Container(
                          width: 84.0,
                          height: 24.0,
                          decoration: BoxDecoration(
                            color: const Color(0xCC333333),
                            borderRadius: BorderRadius.circular(12.0),
                            border: Border.all(
                              color: Colors.white.withValues(
                                alpha: _isHoveringPill ? 0.35 : 0.15,
                              ),
                              width: 0.5,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.lock_rounded,
                                size: 13.0,
                                color: Colors.white,
                              ),
                              SizedBox(width: 4.0),
                              Text(
                                '解锁',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12.0,
                                  fontWeight: FontWeight.w500,
                                  decoration: TextDecoration.none,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

@visibleForTesting
typedef HoverableOverlay = _HoverableOverlay;

/// 未锁定态：卡片带贴窗口底常显，悬停淡入暗色卡片 + 顶部工具栏，整卡可拖动；
/// 快捷菜单在卡片上方的常驻菜单带内淡入/滑出（窗口尺寸不变，零原生
/// resize —— 消除 DWM 拉伸中间帧导致的"闪一下"）。
///
/// 命中测试（穿透）由光标轮询驱动：菜单带平时整带穿透（不挡下层应用
/// 点击），光标进入卡片带或菜单展开期间进入窗口才解除穿透。
class _HoverableOverlay extends StatefulWidget {
  const _HoverableOverlay({
    required this.settings,
    required this.current,
    required this.next,
    required this.isPlaying,
    this.progress = 0.0,
    this.activeOnBottom = false,
    this.isLiked = false,
    this.canLike = false,
    this.onToggleLike,
    required this.onControlPlayback,
    required this.onToggleLock,
    required this.onClose,
    this.onUpdateSettings,
    this.onOpenDetailedSettings,
    this.visibleAreas = const <Rect>[],
    this.cursorPositionProvider,
    this.windowPositionProvider,
    this.windowPositionSetter,
    this.ignoreMouseEventsSetter,
    this.appFocusedProvider,
    this.mouseCapturedProvider,
  });

  final DesktopLyricsSettings settings;
  final String current;
  final String next;
  final bool isPlaying;
  final double progress;
  final bool activeOnBottom;

  /// 当前歌曲是否已收藏（红心实心/空心）。
  final bool isLiked;

  /// 当前是否可收藏：false 时工具栏不显示红心（与通知卡片同门槛）。
  final bool canLike;

  /// 红心被点：只上报主窗，收藏态由 updateLikeState 回流。
  final VoidCallback? onToggleLike;

  final ValueChanged<String> onControlPlayback;
  final ValueChanged<bool> onToggleLock;
  final VoidCallback onClose;
  final ValueChanged<DesktopLyricsSettings>? onUpdateSettings;
  final VoidCallback? onOpenDetailedSettings;

  /// 显示器可见区（逻辑坐标，主窗下发）：非空时卡片自定义拖动，可越过
  /// 屏幕上沿把卡片带贴到屏幕顶（issue #23）；为空时退回原生拖动。
  final List<Rect> visibleAreas;

  /// 光标屏幕坐标（默认 windowManager.getCursorScreenPoint）。
  final Future<Offset?> Function()? cursorPositionProvider;

  /// 窗口逻辑坐标（默认 windowManager.getPosition）。
  final Future<Offset?> Function()? windowPositionProvider;

  /// 设置窗口逻辑坐标（默认 windowManager.setPosition）。
  final Future<void> Function(Offset position)? windowPositionSetter;

  /// 设置整窗穿透（默认 windowManager.setIgnoreMouseEvents）。
  final Future<void> Function(bool ignore)? ignoreMouseEventsSetter;

  /// 本窗口是否为系统前台窗口（默认 windowManager.isFocused()）。
  final Future<bool> Function()? appFocusedProvider;

  /// 本线程是否仍持有鼠标捕获（默认 windowManager.isMouseCaptured）。
  ///
  /// 拖动看门狗用：悬浮窗虽是 WS_EX_NOACTIVATE，但程序化移动窗口仍会触发
  /// window_manager 的 blur（WM_NCACTIVATE(FALSE)），不能把失焦当作捕获
  /// 丢失。捕获真丢失后引擎既不补发 pointer up 也会丢弃后续 move
  /// （flutter/flutter#189583），只能靠这个信号结束拖动。
  final Future<bool> Function()? mouseCapturedProvider;

  @override
  State<_HoverableOverlay> createState() => _HoverableOverlayState();
}

class _HoverableOverlayState extends State<_HoverableOverlay> with WindowListener {
  /// 光标位于卡片带内（驱动卡片背景与工具栏淡入）。
  bool _hovering = false;

  /// 快捷菜单展开中。
  bool _showSettingsMenu = false;

  /// 当前窗口是否处于"接收鼠标"状态（false = 整窗穿透）。
  /// 光标轮询驱动：卡片带命中或菜单展开期间命中窗口即解除穿透。
  bool _windowInteractive = false;

  bool _polling = false;
  Timer? _pollTimer;

  /// 菜单展开期间是否至少观察到一次"本窗是前台窗口"。
  /// 悬浮窗在不抢焦点的环境下 isFocused 恒为 false，不能据此直接关菜单，
  /// 否则菜单一开就被立刻收起。
  bool _menuSawFocus = false;
  Timer? _menuFocusTimer;
  Timer? _mouseOutCloseTimer;

  /// 光标轮询间隔：命中区域判定（穿透切换、hover、移出收起）的节拍。
  /// 与锁定态解锁胶囊轮询同款（80ms 在交互延迟与通道开销间折中）。
  static const Duration _kPollInterval = Duration(milliseconds: 80);

  /// 菜单展开后光标移出整窗多久自动收起（覆盖失焦判定失效的环境）。
  static const Duration _kMenuMouseOutCloseDelay = Duration(milliseconds: 800);

  /// 快捷菜单淡入/滑出时长：纯 Flutter 隐式动画（窗口几何不动）。
  static const Duration _kMenuTransition = Duration(milliseconds: 160);

  // ---- 卡片自定义拖动状态（issue #23） ----
  // 原生 SC_MOVE 拖动（DragToMoveArea）会把窗口顶边钳在显示器顶边，而可见
  // 卡片贴窗口底边，卡片因此永远停在下方的菜单带 + 工具栏带之下；改为
  // Flutter 侧驱动：按光标绝对屏幕坐标逐帧 setPosition，窗口顶边可越过
  // 屏幕上沿。
  /// 指针已按下、但还没真正移动：**只预备、不动窗口**。
  ///
  /// 卡片上只有一个 pan 识别器，单成员手势竞技场在按下瞬间就会把它判胜
  /// （`gestureArena.close` → `_resolveByDefault`），`onPanStart` 因此会在
  /// 鼠标按下（一次单击）时就触发。若不区分"按下"和"移动中"，单击歌词
  /// 也会改写窗口位置、清掉菜单临时让位、并把让位后的坐标落盘。
  bool _dragArmed = false;

  /// 已发生移动、窗口正在跟随光标：抑制光标轮询的穿透切换（拖动中途把
  /// 窗口改成整窗穿透会丢指针事件 / 卡片 hover 态闪断）。
  bool _dragging = false;

  /// 本次拖动由哪种指针发起：只有鼠标拖动才需要捕获看门狗（触摸/笔不依赖
  /// 引擎的 `SetCapture`）。
  PointerDeviceKind? _dragPointerKind;

  /// 拖动期间的捕获看门狗（仅鼠标）。
  Timer? _dragCaptureTimer;

  /// 本次拖动里是否**观测到过**"本线程持有鼠标捕获"。
  ///
  /// 只有观测到过，"未持有"才能判定为丢失；否则说明这个环境查不到该状态，
  /// 看门狗必须保持沉默，不能反过来打断正常拖动。
  bool _dragCaptureSeenHeld = false;

  /// 捕获状态的轮询间隔：丢失捕获后最多卡这么久，代价是拖动期间每拍一次
  /// 只读方法通道调用。
  static const Duration _kDragCaptureCheckInterval = Duration(milliseconds: 400);

  /// 拖动起手时固定的「光标逻辑屏幕坐标 − 窗口顶边逻辑坐标」偏移。
  ///
  /// 不能用 `DragUpdateDetails.delta` 累加：Flutter 指针坐标是**客户区**
  /// 坐标，窗口跟着指针移动后，下一帧 delta 已把窗口位移扣掉，累加会变成
  /// "追不上指针 / 半速 / 抖动"（window_manager#513 同款）。这里每帧读
  /// 光标绝对坐标，落点 = 光标 − 起手偏移，与窗口自身移动无关。
  Offset? _dragGrabOffset;

  /// 最近一次下发的窗口写入：拖动结束时先等它落地再落盘位置。
  Future<void>? _lastDragWrite;

  /// 拖动落点计算的合并锁：一帧内可能来多个 pointer move，只保留最新
  /// 光标位置驱动写入，避免平台通道被 setPosition 灌满。
  bool _dragTickInFlight = false;
  bool _dragTickPending = false;

  /// 窗口所在显示器的 devicePixelRatio（拖动中用于跨混合缩放屏重锚抓取
  /// 偏移，见 [didChangeDependencies]）。
  double? _dragDevicePixelRatio;

  /// 菜单让位竞态代次：展开/收起/开始拖动都会 +1，异步取位置后据此丢弃
  /// 过期动作（避免"快速开合菜单导致移错方向"）。
  int _menuNudgeGeneration = 0;

  /// 菜单让位动作串行队列：展开、收起、拖动开始都可能并发改写窗口位置，
  /// 交错执行会把窗口移到错误的位置（快速连点齿轮时菜单直接看不见）。
  Future<void> _menuNudgeQueue = Future.value();

  Future<void> _enqueueMenuAction(Future<void> Function() action) {
    final next = _menuNudgeQueue
        .then((_) => action())
        .catchError((Object _) {});
    _menuNudgeQueue = next;
    return next;
  }

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    // 只用周期轮询、不做 initState 首拍：子窗启动路径上窗口尚未 show()，
    // 隐藏期施加 setIgnoreMouseEvents(true) 会给窗口加 WS_EX_LAYERED，
    // 导致 DComp 内容面永久空白（见 OverlayPassthroughScheduler 注释）。
    // show() 在首帧后的 postFrameCallback 里完成，远早于 80ms 后的
    // 首个轮询拍，穿透校准不受影响。
    _pollTimer = Timer.periodic(_kPollInterval, (_) {
      unawaited(_pollCursor());
    });
  }

  /// 失焦兜底：拖动是左键按住不放的模态交互，若中途 Alt+Tab 等操作让窗口
  /// 丢掉鼠标捕获，Flutter 收不到 pointer up（onPanEnd 不触发），
  /// `_dragging` 会一直为真、光标轮询被永久冻结。
  ///
  /// 但不能直接把 `onWindowBlur` 当作拖动结束：Windows 悬浮窗虽是
  /// `WS_EX_NOACTIVATE`，程序化 `setPosition` 移动窗口仍会让 window_manager
  /// 的 `WM_NCACTIVATE(FALSE)` 发出 `blur`（拖动时每次移动窗口都会触发）——
  /// 无条件收尾会让窗口只跟光标移动一帧就停住。失焦后先查询线程级鼠标
  /// 捕获：仍持有说明只是移动窗口带来的伪 blur，继续拖动；确实丢了捕获
  /// （或拿不到查询能力）才收尾。
  @override
  void onWindowBlur() {
    if (!_dragging && !_dragArmed) return;
    unawaited(_endDragIfCaptureLost());
  }

  Future<void> _endDragIfCaptureLost() async {
    var captured = false;
    try {
      captured = await _mouseCaptured();
    } on Exception {
      // 查询能力不可用（非 Windows/插件未移植）：退回失焦即收尾。
    }
    if (!mounted || (!_dragging && !_dragArmed)) return;
    if (captured) return;
    _handleDragEnd();
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    _stopMenuDismissWatch();
    _pollTimer?.cancel();
    _stopDragCaptureGuard();
    _releaseMenuNudgeOnDispose();
    super.dispose();
  }

  /// 锁定切换会用 [LockedLyricsBody] 整棵替换未锁定子树（本 State 随之
  /// dispose）。若此刻窗口正为展开快捷菜单而临时下移，必须先把位置还原
  /// 再交棒：否则锁定态歌词凭空矮 216px，且下一次落盘会把临时位置当成
  /// 用户位置写进 prefs，贴顶设置被永久改掉。
  void _releaseMenuNudgeOnDispose() {
    final nudge = _overlayMenuNudge;
    if (nudge == Offset.zero) return;
    _overlayMenuNudge = Offset.zero;
    unawaited(_restoreWindowAfterNudge(nudge));
  }

  Future<void> _restoreWindowAfterNudge(Offset nudge) async {
    final position = await _getWindowPosition();
    if (position == null) return;
    await _setWindowPosition(position - nudge);
  }

  Future<Offset?> _getCursorPosition() async {
    try {
      final provider = widget.cursorPositionProvider;
      if (provider != null) return await provider();
      return await windowManager.getCursorScreenPoint();
    } on Exception {
      return null;
    }
  }

  Future<Offset?> _getWindowPosition() async {
    try {
      final provider = widget.windowPositionProvider;
      if (provider != null) return await provider();
      return await windowManager.getPosition();
    } on Exception {
      return null;
    }
  }

  Future<void> _setWindowPosition(Offset position) async {
    try {
      final setter = widget.windowPositionSetter;
      if (setter != null) {
        await setter(position);
      } else {
        await windowManager.setPosition(position);
      }
    } on Exception {
      // 位置设置失败不影响歌词展示（下一次拖动会再次校准）。
    }
  }

  // ---- 卡片拖动（issue #23） ----
  //
  // 不用 window_manager 的 DragToMoveArea：它走原生 SC_MOVE 模态移动循环，
  // Windows 会把窗口顶边钳在显示器顶边（WPF DragMove 同款行为），而本
  // 悬浮窗可见卡片贴窗口底边、上方还压着 212px 常驻菜单带 + 36px 工具栏带，
  // 卡片最高只能到屏幕顶下方近 300px；存量位置迁移出来的负顶边窗口还会在
  // 下一次拖动时被原生循环瞬间拽回 0 —— 即 issue #23 的"拖到顶部会弹下来
  // 不少、无法固定在屏幕顶部"。
  //
  // 这里按**光标绝对屏幕坐标**驱动（不是指针 delta）：起手记录
  // 「光标 − 窗口顶边」偏移，之后每帧读光标落点 → setPosition，落点用
  // [WindowsDesktopLyricsBridge.clampOverlayDragOrigin] 约束（卡片带完整
  // 可见；窗口顶边允许为负）。拖动时窗口跟着指针走，指针始终停在卡片带内，
  // 加上 Flutter 在左键按下时会 SetCapture，不会因为移出窗口丢事件。
  void _handleDragStart(DragStartDetails details) {
    // 按下即触发（单成员竞技场默认判胜），这里只"预备"：真正开始拖动要等
    // 第一次 onPanUpdate。同时收起快捷菜单——按在卡片上属于"点别处"，
    // 菜单收起会把贴顶时的临时让位移回原位（[_clearMenuNudge]）。
    final nudge = _overlayMenuNudge;
    if (_showSettingsMenu) {
      _setSettingsMenuVisible(false);
    }
    // 允许"重启"：若上一次拖动因为丢指针事件（如拖动中 Alt+Tab 丢捕获）
    // 没收到 onPanEnd，这里以新一轮拖动为准恢复，而不是永久卡死。
    _dragging = false;
    _dragArmed = true;
    _dragPointerKind = details.kind;
    // 抓取偏移 = 按下瞬间光标相对窗口左上角的偏移。details.globalPosition
    // 是客户区坐标（无边框窗即窗口坐标），直接用就与窗口是否移动无关；
    // 若菜单让位还在生效，等它移回原位后同一光标的相对偏移会再加上 nudge。
    _dragGrabOffset = details.globalPosition + nudge;
  }

  Future<void> _beginDrag() async {
    // 先等菜单让位/复位的异步写入落地（含上面收起菜单触发的移回），
    // 否则拖动会从"让位后的临时位置"起算。
    await _menuNudgeQueue;
    final position = await _getWindowPosition();
    if (!mounted || !_dragging) return;
    if (position == null || _dragGrabOffset == null) {
      _stopDragCaptureGuard();
      setState(() {
        _dragging = false;
        _dragArmed = false;
      });
      return;
    }
    unawaited(_dragToCursor());
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    // details.delta 不可用（客户区坐标，见 [_dragGrabOffset] 注释）。
    if (_dragging) {
      unawaited(_dragToCursor());
      return;
    }
    if (!_dragArmed) return;
    // 第一次真正移动：此刻才开始拖动（见 [_dragArmed]）。
    _dragArmed = false;
    setState(() => _dragging = true);
    _startDragCaptureGuard();
    unawaited(_beginDrag());
  }

  /// 读光标绝对坐标 → 钳制 → 下发窗口位置；同一时刻只跑一轮，期间到达的
  /// 新移动合并到下一拍。
  Future<void> _dragToCursor() async {
    if (_dragTickInFlight) {
      _dragTickPending = true;
      return;
    }
    _dragTickInFlight = true;
    try {
      do {
        _dragTickPending = false;
        final grabOffset = _dragGrabOffset;
        if (grabOffset == null) return;
        final cursor = await _getCursorPosition();
        if (!mounted || !_dragging) return;
        if (cursor == null) continue;
        const windowHeight = WindowsDesktopLyricsBridge.overlayFixedWindowHeight;
        final desiredTopLeft = cursor - grabOffset;
        final desiredOrigin = desiredTopLeft + const Offset(0, windowHeight);
        final clampedOrigin = WindowsDesktopLyricsBridge.clampOverlayDragOrigin(
          desiredOrigin,
          widget.visibleAreas,
          cardBandHeight: WindowsDesktopLyricsBridge.overlayHeightFor(
            widget.settings,
          ),
        );
        final targetTopLeft = clampedOrigin - const Offset(0, windowHeight);
        if (clampedOrigin != desiredOrigin) {
          // 被边界拦下：把抓取偏移锚回实际落点，反向拖动立即跟手，
          // 否则要先"抵消"越界的那段位移窗口才动。
          _dragGrabOffset = cursor - targetTopLeft;
        }
        final write = _setWindowPosition(targetTopLeft);
        _lastDragWrite = write;
        await write;
      } while (_dragTickPending && mounted && _dragging);
    } finally {
      _dragTickInFlight = false;
    }
  }

  void _handleDragEnd() {
    final wasDragging = _dragging;
    _dragArmed = false;
    _stopDragCaptureGuard();
    if (!wasDragging) return; // 只是单击：不改窗口、不落盘。
    setState(() => _dragging = false);
    _dragGrabOffset = null;
    unawaited(_persistAfterDrag());
    // 拖动结束后立即校准 hover/穿透（拖动期间被抑制）。
    unawaited(_pollCursor());
  }

  /// 拖动期间的捕获看门狗（仅鼠标拖动）。
  ///
  /// 左键拖动是模态交互，引擎在按下时 `SetCapture(FLUTTERVIEW)`。一旦捕获
  /// 被系统或其它窗口抢走（Alt+Tab、弹出其它捕获窗口等），引擎会**丢弃**
  /// 后续 mouse move 且不补发 pointer up（flutter_window.cc 的
  /// `GetCapture()` 守卫，flutter/flutter#189583）——`onPanEnd` 永远不来，
  /// `_dragging` 卡真 → [_pollCursor] 被门禁冻结（hover/穿透/解锁胶囊全部
  /// 失灵）、位置也不落盘。
  ///
  /// [onWindowBlur] 在 Windows 上并不可靠：移动窗口本身就会触发伪 blur，
  /// 不能作为丢失捕获的判据（见 [_endDragIfCaptureLost]）。这里用只读查询
  /// "本线程是否仍持有捕获"（与引擎判据同源），丢失即收尾；不注入任何
  /// 合成输入，也不依赖窗口激活。
  ///
  /// 防误伤：只有**观测到过**"持有捕获"之后，才把"未持有"当成丢失
  /// （[_dragCaptureSeenHeld]）。若查询本身取不到值（插件未移植/线程不符），
  /// 永远看不到"持有"，看门狗自动退化为不作用——最坏情况等同修改前，
  /// 不会反过来打断正常拖动。
  void _startDragCaptureGuard() {
    _stopDragCaptureGuard();
    // 触摸/笔不依赖引擎的 SetCapture，查询真值也会是"未捕获"，
    // 直接跳过，避免把触摸拖动误判成丢捕获。
    if (_dragPointerKind != PointerDeviceKind.mouse) return;
    _dragCaptureSeenHeld = false;
    // 起手先查一次：既建立"这台机器查得到"的基线，也让 400ms 内的丢失
    // 能在第一拍就被识别。
    unawaited(_checkDragCapture());
    _dragCaptureTimer = Timer.periodic(_kDragCaptureCheckInterval, (_) {
      unawaited(_checkDragCapture());
    });
  }

  void _stopDragCaptureGuard() {
    _dragCaptureTimer?.cancel();
    _dragCaptureTimer = null;
  }

  Future<void> _checkDragCapture() async {
    if (!mounted || !_dragging) {
      _stopDragCaptureGuard();
      return;
    }
    bool captured;
    try {
      captured = await _mouseCaptured();
    } catch (e) {
      // 查询失败（插件未移植/非 Windows）：这条兜底不可用，停掉看门狗，
      // 既不每拍刷日志，也绝不误结束用户正在进行的拖动。
      debugPrint('[桌面歌词悬浮窗] 鼠标捕获状态查询失败，本次拖动不启用捕获兜底: $e');
      _stopDragCaptureGuard();
      return;
    }
    if (!mounted || !_dragging) return;
    if (captured) {
      _dragCaptureSeenHeld = true;
      return;
    }
    // 从未观测到"持有"：无法区分"真丢了捕获"和"这个环境根本查不到"，
    // 保守按后者处理（退化为修改前的行为）。
    if (!_dragCaptureSeenHeld) return;
    debugPrint('[桌面歌词悬浮窗] 拖动中丢失鼠标捕获，结束拖动');
    _handleDragEnd();
  }

  Future<bool> _mouseCaptured() async {
    final provider = widget.mouseCapturedProvider;
    if (provider != null) return await provider();
    return await windowManager.isMouseCaptured();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 跨"混合缩放"多屏拖动：抓取偏移是**窗口逻辑坐标**，窗口 DPR 一变
    // （拖到另一块缩放不同的屏），同一段物理偏移对应的逻辑值要按比例缩放，
    // 否则跨屏瞬间窗口会按 grabOffset×(sB/sA−1) 跳一下（100%→150% 且抓取
    // 偏移 390px 时约 195px）。物理抓取点不变 → 逻辑偏移按 DPR 反比换算。
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final previous = _dragDevicePixelRatio;
    _dragDevicePixelRatio = dpr;
    if (previous == null || previous == dpr || previous <= 0 || dpr <= 0) {
      return;
    }
    final grabOffset = _dragGrabOffset;
    if ((_dragging || _dragArmed) && grabOffset != null) {
      _dragGrabOffset = grabOffset * (previous / dpr);
    }
  }

  Future<void> _persistAfterDrag() async {
    final write = _lastDragWrite;
    _lastDragWrite = null;
    if (write != null) await write;
    await persistOverlayWindowPosition();
  }

  // ---- 快捷菜单展开让位（issue #23 的贴顶连带问题） ----
  //
  // 卡片贴顶后窗口顶边在屏幕上沿之外，窗口顶部的常驻菜单带整体在屏外，
  // 点齿轮等于点了个寂寞。展开前把窗口临时下移
  // [WindowsDesktopLyricsBridge.menuNudgeForMenuVisibility] 算出的距离，
  // 收起（或开始拖动、组件销毁）时原路移回；落盘位置始终按位移前算。
  Future<void> _nudgeForMenu() async {
    if (_dragging) return;
    final generation = ++_menuNudgeGeneration;
    if (widget.visibleAreas.isEmpty || _overlayMenuNudge != Offset.zero) {
      return;
    }
    final position = await _getWindowPosition();
    if (!mounted || _dragging || generation != _menuNudgeGeneration) return;
    if (position == null) return;
    final nudge = WindowsDesktopLyricsBridge.menuNudgeForMenuVisibility(
      origin: Offset(
        position.dx,
        position.dy + WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      ),
      visibleAreas: widget.visibleAreas,
      cardBandHeight: WindowsDesktopLyricsBridge.overlayHeightFor(
        widget.settings,
      ),
    );
    if (nudge <= 0) return;
    _overlayMenuNudge = Offset(0, nudge);
    await _setWindowPosition(position + Offset(0, nudge));
  }

  Future<void> _clearMenuNudge() async {
    final generation = ++_menuNudgeGeneration;
    final nudge = _overlayMenuNudge;
    if (nudge == Offset.zero) return;
    _overlayMenuNudge = Offset.zero;
    final position = await _getWindowPosition();
    if (!mounted || generation != _menuNudgeGeneration) return;
    if (position == null) return;
    await _setWindowPosition(position - nudge);
  }

  Future<void> _setIgnoreMouseEvents(bool ignore) async {
    try {
      final setter = widget.ignoreMouseEventsSetter;
      if (setter != null) {
        await setter(ignore);
      } else {
        await windowManager.setIgnoreMouseEvents(ignore);
      }
    } on Exception {
      // 穿透设置失败不影响展示（与锁定态胶囊同策略）。
    }
  }

  /// 光标轮询：命中测试 + hover + 移出收起。
  ///
  /// 命中区域（窗口逻辑坐标；卡片带高度随设置伸缩，恒定窗口的其余部分
  /// 是菜单带与透明死区）：
  /// - 卡片带 = 窗口底部 [overlayHeightFor] 高 —— 恒为交互区
  ///   （hover 卡片/工具栏/拖动）；
  /// - 菜单带 + 死区 = 卡片带上方 —— 仅在菜单展开时并入交互区（点菜单
  ///   项/点空白收起）；收起态穿透，不挡下层应用点击。
  Future<void> _pollCursor() async {
    if (_polling) return;
    // 拖动期间冻结命中判定：窗口正跟着指针移动，此刻若把整窗切成穿透
    // （WS_EX_TRANSPARENT）会立刻丢指针事件、卡片 hover 也闪断；拖动结束
    // 后会补一拍校准（见 [_handleDragEnd]）。
    // 已按下但尚未产生第一次 move（_dragArmed）同样冻结：此时窗口还没有
    // 开始跟随光标，光标一旦快速移出卡片带，命中判定会把整窗切成穿透，
    // Flutter 后续的 pointer move 直接断流——表现为"按住一拖就松手"。
    if (_dragging || _dragArmed) return;
    _polling = true;
    try {
      final cursorPos = await _getCursorPosition();
      final windowPos = await _getWindowPosition();
      if (!mounted || cursorPos == null || windowPos == null) return;
      // 读取坐标期间可能已按下滑动：异步返回后必须再判一次，否则用按下前
      // 读到的旧光标/旧窗口位置把正在拖动的窗口切回穿透。
      if (_dragging || _dragArmed) return;

      const windowHeight = WindowsDesktopLyricsBridge.overlayFixedWindowHeight;
      final cardBandHeight = WindowsDesktopLyricsBridge.overlayHeightFor(
        widget.settings,
      );
      final cardBandTop = windowPos.dy + windowHeight - cardBandHeight;
      final inCard =
          cursorPos.dy >= cardBandTop &&
          cursorPos.dy <= windowPos.dy + windowHeight &&
          cursorPos.dx >= windowPos.dx &&
          cursorPos.dx <=
              windowPos.dx + WindowsDesktopLyricsBridge.overlayWidth;
      final inWindow =
          cursorPos.dy >= windowPos.dy &&
          cursorPos.dy <= windowPos.dy + windowHeight &&
          cursorPos.dx >= windowPos.dx &&
          cursorPos.dx <=
              windowPos.dx + WindowsDesktopLyricsBridge.overlayWidth;

      // 菜单展开期间整窗可交互（菜单在菜单带）；收起后仅卡片带可交互，
      // 菜单带恢复穿透，不挡下层应用点击。
      final wantInteractive = inCard || (_showSettingsMenu && inWindow);
      if (wantInteractive != _windowInteractive) {
        _windowInteractive = wantInteractive;
        await _setIgnoreMouseEvents(!wantInteractive);
        if (!mounted) return;
      }

      if (inCard != _hovering) {
        setState(() => _hovering = inCard);
      }

      // 移出收起：菜单展开且光标已离开整窗一段时间。
      if (_showSettingsMenu && !inWindow) {
        _mouseOutCloseTimer ??= Timer(_kMenuMouseOutCloseDelay, () {
          _mouseOutCloseTimer = null;
          if (!mounted || _hovering || !_showSettingsMenu) return;
          _setSettingsMenuVisible(false);
        });
      } else {
        _mouseOutCloseTimer?.cancel();
        _mouseOutCloseTimer = null;
      }
    } finally {
      _polling = false;
    }
  }

  void _setSettingsMenuVisible(bool visible) {
    if (_showSettingsMenu == visible) return;
    setState(() => _showSettingsMenu = visible);
    if (visible) {
      _startMenuDismissWatch();
      // 卡片贴屏幕顶时菜单带整体在屏外：临时下移窗口让菜单完整可见。
      unawaited(_enqueueMenuAction(_nudgeForMenu));
    } else {
      _stopMenuDismissWatch();
      // 收起即复位；期间若用户拖动过卡片（[_handleDragStart] 已清位移），
      // 这里不会再多移一次。
      unawaited(_enqueueMenuAction(_clearMenuNudge));
    }
    // 菜单收展改变命中区域（整窗 ↔ 仅卡片带）：立即轮询一拍，不等下个
    // 周期，收起瞬间菜单带即刻恢复穿透。
    unawaited(_pollCursor());
  }

  /// 菜单展开期间的关闭看门狗：
  /// 1) 轮询本窗是否仍是系统前台窗口 —— 用户点了别的软件即刻收起；
  /// 2) 鼠标移出整个窗口并停留 800ms —— 覆盖"窗口从不被激活、isFocused
  ///    恒为 false"的环境（此时第 1 条永远无法判定）。
  void _startMenuDismissWatch() {
    _menuSawFocus = false;
    _menuFocusTimer?.cancel();
    _menuFocusTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      unawaited(_checkMenuFocus());
    });
  }

  void _stopMenuDismissWatch() {
    _menuFocusTimer?.cancel();
    _menuFocusTimer = null;
    _mouseOutCloseTimer?.cancel();
    _mouseOutCloseTimer = null;
    _menuSawFocus = false;
  }

  Future<void> _checkMenuFocus() async {
    if (!_showSettingsMenu) {
      _stopMenuDismissWatch();
      return;
    }
    final focused = await _isAppFocused();
    if (!mounted || !_showSettingsMenu) return;
    if (focused) {
      _menuSawFocus = true;
      return;
    }
    if (_menuSawFocus) {
      _setSettingsMenuVisible(false);
    }
  }

  Future<bool> _isAppFocused() async {
    try {
      final provider = widget.appFocusedProvider;
      if (provider != null) return await provider();
      return await windowManager.isFocused();
    } catch (e) {
      // 查询失败（插件未就绪等）：保守认为仍在前台，绝不误关菜单。
      debugPrint('[桌面歌词悬浮窗] 前台状态查询失败: $e');
      return true;
    }
  }

  void _updateSettings(DesktopLyricsSettings newSettings) {
    // Update local model for immediate response
    widget.onUpdateSettings?.call(newSettings);
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;

    // 常态：背景纯透明（若用户在设置中显式调高 opacity 则兼容展示）
    // 悬停：平滑淡入现代半透暗调卡片背景（0xCC141823）
    final cardColor = _hovering
        ? const Color(0xCC141823)
        : (settings.opacity > 0
              ? Color(
                  settings.backgroundColor,
                ).withValues(alpha: settings.opacity.clamp(0.0, 1.0))
              : Colors.transparent);

    final cardBorder = _hovering
        ? Border.all(color: Colors.white.withValues(alpha: 0.12), width: 1.0)
        : null;

    final cardShadows = _hovering
        ? [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.35),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ]
        : null;

    final showToolbar = _hovering || _showSettingsMenu;

    // 布局契约：窗口恒高（菜单带 + 最大卡片带，原生不随设置 resize），
    // 卡片带贴窗口底、在预分配空间内随模式/字号伸缩，全部锚点以窗口
    // 底边为基准 —— 与 MediaQuery 无关，彻底杜绝"窗口几何与 metrics
    // 到达时序不同步"的中间帧（历史实现读 MediaQuery.sizeOf，resize
    // 落地与 metrics 更新之间的任何 rebuild 都会按旧高度推卡片位置，
    // 跳一帧）。
    return SizedBox(
      width: WindowsDesktopLyricsBridge.overlayWidth,
      height: WindowsDesktopLyricsBridge.overlayFixedWindowHeight,
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // 菜单带（含卡片伸缩预留死区）：快捷菜单在此淡入/滑出，底边
            // 恰为卡片顶（菜单内容 bottomRight 对齐）。收起态整带透明且
            // IgnorePointer + 原生穿透（见 _pollCursor），不挡下层应用
            // 点击；展开态点带内空白即收起。
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height:
                  WindowsDesktopLyricsBridge.overlayFixedWindowHeight -
                  WindowsDesktopLyricsBridge.overlayHeightFor(settings),
              child: IgnorePointer(
                ignoring: !_showSettingsMenu,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _setSettingsMenuVisible(false),
                  child: AnimatedOpacity(
                    opacity: _showSettingsMenu ? 1.0 : 0.0,
                    duration: _kMenuTransition,
                    child: AnimatedSlide(
                      offset: _showSettingsMenu
                          ? Offset.zero
                          : const Offset(0, -0.15),
                      duration: _kMenuTransition,
                      curve: Curves.easeOutCubic,
                      child: Align(
                        alignment: Alignment.bottomRight,
                        child: Padding(
                          // 底边间隙必须与
                          // [WindowsDesktopLyricsBridge.overlayMenuPanelGap]
                          // 一致：贴顶让位量按它算菜单能否完整展开。
                          padding: const EdgeInsets.only(
                            bottom:
                                WindowsDesktopLyricsBridge.overlayMenuPanelGap,
                            right: 8,
                          ),
                          child: _OverlayQuickSettingsMenu(
                            settings: settings,
                            onControlPlayback: widget.onControlPlayback,
                            onUpdateSettings: (newSettings) {
                              _updateSettings(newSettings);
                            },
                            onOpenDetailedSettings: () {
                              // 先让主窗把设置页带起来（用户注意力随之
                              // 切走），再淡出菜单 —— 收起动作在背后完成。
                              widget.onOpenDetailedSettings?.call();
                              _setSettingsMenuVisible(false);
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 卡片带：贴窗口底（高度随模式/字号动态，菜单收展不影响其几何）。
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: WindowsDesktopLyricsBridge.overlayHeightFor(settings),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(16),
                  border: cardBorder,
                  boxShadow: cardShadows,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: _buildDragSurface(
                    Container(
                      color: Colors.transparent,
                      child: buildOverlayLyricsBody(
                        settings: settings,
                        current: widget.current,
                        next: widget.next,
                        progress: widget.progress,
                        activeOnBottom: widget.activeOnBottom,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 工具栏专属带：卡片顶之上 [lyricsTopInset] 高的带子，右下锚定
            // （右 8、底 2 = 历史的卡片顶 +2）。
            Positioned(
              left: 0,
              right: 0,
              bottom: WindowsDesktopLyricsBridge.overlayLyricsHeightFor(
                settings,
              ),
              height: WindowsDesktopLyricsBridge.lyricsTopInset,
              child: AnimatedOpacity(
                opacity: showToolbar ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeInOut,
                child: IgnorePointer(
                  ignoring: !showToolbar,
                  child: Align(
                    alignment: Alignment.bottomRight,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8, bottom: 2),
                      child: _buildOverlayToolbar(context),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 卡片拖动区（issue #23）。
  ///
  /// 有显示器可见区时用 Flutter 侧自定义拖动（见 [_handleDragStart] 的
  /// 注释：窗口顶边可以越过屏幕上沿，卡片带才能贴到屏幕顶）；可见区为空
  /// （主窗拿不到显示器信息）时退回原生 [DragToMoveArea]——没有屏边界就
  /// 无法钳制落点，宁可保持旧的"拖不到最顶"，也不能让窗口被拖出屏幕后
  /// 找不回来（锁定态全穿透，没有入口找回）。
  Widget _buildDragSurface(Widget child) {
    if (widget.visibleAreas.isEmpty) {
      return DragToMoveArea(child: child);
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: _handleDragStart,
      onPanUpdate: _handleDragUpdate,
      onPanEnd: (_) => _handleDragEnd(),
      onPanCancel: _handleDragEnd,
      child: MouseRegion(
        cursor: SystemMouseCursors.move,
        child: child,
      ),
    );
  }

  Widget _buildOverlayToolbar(BuildContext context) {
    final settings = widget.settings;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ToolbarButton(
            icon: Icons.skip_previous_rounded,
            tooltip: '上一曲',
            iconSize: 20,
            onPressed: () => widget.onControlPlayback('previous'),
          ),
          const SizedBox(width: 2),
          _ToolbarButton(
            icon: widget.isPlaying
                ? Icons.pause_rounded
                : Icons.play_arrow_rounded,
            tooltip: widget.isPlaying ? '暂停' : '播放',
            iconSize: 20,
            onPressed: () => widget.onControlPlayback('togglePlay'),
          ),
          const SizedBox(width: 2),
          _ToolbarButton(
            icon: Icons.skip_next_rounded,
            tooltip: '下一曲',
            iconSize: 20,
            onPressed: () => widget.onControlPlayback('next'),
          ),
          Container(
            width: 1,
            height: 14,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            color: Colors.white.withValues(alpha: 0.18),
          ),
          // 收藏红心：与通知卡片同门槛（不可收藏时不显示）；实心粉色 =
          // 当前歌曲已收藏。只上报主窗，不本地直改。
          if (widget.canLike && widget.onToggleLike != null) ...[
            _ToolbarButton(
              icon: widget.isLiked
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
              tooltip: widget.isLiked ? '取消喜欢' : '喜欢',
              iconSize: 20,
              iconColor: widget.isLiked ? const Color(0xFFFF5C8A) : null,
              onPressed: widget.onToggleLike!,
            ),
            const SizedBox(width: 2),
          ],
          _ToolbarButton(
            icon: settings.locked
                ? Icons.lock_rounded
                : Icons.lock_open_rounded,
            tooltip: settings.locked ? '解锁歌词' : '锁定歌词',
            iconSize: 20,
            onPressed: () => widget.onToggleLock(!settings.locked),
          ),
          const SizedBox(width: 2),
          _ToolbarButton(
            icon: Icons.settings_rounded,
            tooltip: '桌面歌词设置',
            iconSize: 20,
            isActive: _showSettingsMenu,
            onPressed: () => _setSettingsMenuVisible(!_showSettingsMenu),
          ),
          const SizedBox(width: 2),
          _ToolbarButton(
            icon: Icons.close_rounded,
            tooltip: '关闭桌面歌词',
            iconSize: 20,
            onPressed: widget.onClose,
          ),
        ],
      ),
    );
  }
}

/// 歌词主体（锁定/未锁定两套子树共用）：单行居中或双行交替（乒乓）高亮排版。
///
/// 布局契约：紧约束 SizedBox(780 x overlayHeightFor(settings)) + 顶部
/// [WindowsDesktopLyricsBridge.lyricsTopInset] 留给工具栏/解锁胶囊 + 水平
/// 24 Padding + FittedBox(scaleDown) + 固定宽度（悬浮窗宽 - 48）的容器。
/// 顶部留白是"按钮不再压住歌词"的关键：历史 88px 单带布局下 30px 按钮
/// （y2~36）与双行歌词渲染区（约 y20~74）恒重叠约 16px，调位置无解。
/// 紧约束保证内容超过歌词带高度（系统字体缩放/超大字号）时整体等比
/// 缩小，而不是 RenderFlex 垂直溢出（溢出黄黑条纹会常驻窗口底部）。
///
/// 双行排布（[activeOnBottom] 由主窗按"当前句下标奇偶"下发）：
/// - 正在唱的那行带动画进度（已播放色逐字变色 + 跑马灯），另一行是下一句
///   （未播放色轻度弱化、progress 0）；
/// - 高亮在上下两行之间**交替**：唱到下行时上行换成下一句、唱到上行时下行
///   换成下一句 —— 正在唱的那句文字永远留在原地，消除历史实现里
///   "每句都要从下行搬到上行"的跳行观感；
/// - 横向锚点由 alignment 决定：split = 上行居左/下行居右（对角交错），
///   center/left/right = 上下两行同侧（此时交替完全没有位移）。
Widget buildOverlayLyricsBody({
  required DesktopLyricsSettings settings,
  required String current,
  required String next,
  double progress = 0.0,
  bool activeOnBottom = false,
}) {
  final playedColor = Color(settings.playedTextColor);
  final unplayedColor = Color(settings.unplayedTextColor);
  // 子窗是独立 Flutter 引擎，不继承主窗 ThemeData：显式复用主窗字体族与
  // CJK 回退链，否则每个汉字都要走引擎逐字 fallback（同一行混多种字形）。
  final isWindows = defaultTargetPlatform == TargetPlatform.windows;
  final lyricFontFamily = isWindows ? AppTheme.windowsFontFamily : null;
  final lyricFontFamilyFallback =
      isWindows ? AppTheme.fontFamilyFallback : null;
  final isSplit = DesktopLyricsAlignment.isSplit(settings.alignment);
  // 单行下 split 无"上下两行"可分，渲染等价居中。
  final singleLineAlign = switch (settings.alignment) {
    DesktopLyricsAlignment.left => TextAlign.left,
    DesktopLyricsAlignment.right => TextAlign.right,
    _ => TextAlign.center,
  };
  // 双行同侧对齐时的共享锚点（split 走各自的对角锚点，不取此值）。
  final sharedAlign = switch (settings.alignment) {
    DesktopLyricsAlignment.left => Alignment.centerLeft,
    DesktopLyricsAlignment.right => Alignment.centerRight,
    _ => Alignment.center,
  };
  final sharedTextAlign = switch (settings.alignment) {
    DesktopLyricsAlignment.left => TextAlign.left,
    DesktopLyricsAlignment.right => TextAlign.right,
    _ => TextAlign.center,
  };

  const horizontalPadding = 24.0;
  final contentWidth =
      WindowsDesktopLyricsBridge.overlayWidth - (horizontalPadding * 2);

  final Widget body;
  if (settings.singleLine) {
    // 单行模式：歌词带内垂直居中展示单行逐字变色/跑马灯歌词
    body = LyricsKaraokeLine(
      text: current.isEmpty ? '暂无歌词' : current,
      fontSize: settings.fontSize,
      playedColor: playedColor,
      unplayedColor: unplayedColor,
      progress: progress,
      availableWidth: contentWidth,
      alignment: singleLineAlign,
      textOpacity: settings.textOpacity,
      fontWeight: FontWeight.bold,
      fontFamily: lyricFontFamily,
      fontFamilyFallback: lyricFontFamilyFallback,
    );
  } else {
    // 双行交替排版：上行取设置字号原值，下行打 [dualLineStaggerFactor]
    // 折扣（QQ 音乐式上下行错落；行位置定字号，乒乓换句时正在唱的行
    // 不跳字号），bold 字重，仅用"已播放金黄高亮 / 未播放天蓝降透明度"
    // 区分正在唱与下一句。
    final dualLineWidth = contentWidth - 60.0;
    final topFontSize = settings.fontSize;
    final bottomFontSize =
        settings.fontSize * WindowsDesktopLyricsBridge.dualLineStaggerFactor;
    final activeText = current.isEmpty ? '暂无歌词' : current;

    Widget dualLine({
      required String text,
      required double fontSize,
      required bool active,
      required Alignment align,
      required TextAlign textAlign,
    }) {
      // 下一句只做轻度弱化（颜色 alpha 0.85），不再叠 textOpacity 折扣：
      // 悬浮窗背景默认全透明，双重压暗会让下一句糊在桌面上看不清
      //（用户反馈）。层级区分靠 1.0 与 0.85 的轻微差异即可。
      return Align(
        alignment: align,
        child: LyricsKaraokeLine(
          text: text,
          fontSize: fontSize,
          playedColor: playedColor,
          unplayedColor: active
              ? unplayedColor
              : unplayedColor.withValues(alpha: 0.85),
          progress: active ? progress : 0.0,
          availableWidth: dualLineWidth,
          alignment: textAlign,
          textOpacity: settings.textOpacity,
          fontWeight: FontWeight.bold,
          fontFamily: lyricFontFamily,
          fontFamilyFallback: lyricFontFamilyFallback,
        ),
      );
    }

    body = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        dualLine(
          text: activeOnBottom ? next : activeText,
          fontSize: topFontSize,
          active: !activeOnBottom,
          align: isSplit ? Alignment.centerLeft : sharedAlign,
          textAlign: isSplit ? TextAlign.left : sharedTextAlign,
        ),
        const SizedBox(height: 4),
        dualLine(
          text: activeOnBottom ? activeText : next,
          fontSize: bottomFontSize,
          active: activeOnBottom,
          align: isSplit ? Alignment.centerRight : sharedAlign,
          textAlign: isSplit ? TextAlign.right : sharedTextAlign,
        ),
      ],
    );
  }

  // RepaintBoundary：逐字进度消息以最高 30Hz 到达，每次都会触发歌词行
  // 重绘；独立成层后工具栏/解锁胶囊/快捷菜单不必随之重新光栅化。
  return RepaintBoundary(
    child: SizedBox(
      width: WindowsDesktopLyricsBridge.overlayWidth,
      // 卡片带随模式/字号在 Flutter 层伸缩（单行恒 88，双行随字号长高）；
      // 窗口原生高度恒定（overlayFixedWindowHeight）、卡片贴窗口底，设置
      // 变化绝不触发原生 resize。此处必须与穿透轮询的命中区取同一函数值，
      // 两处不一致会出现死区穿透错位或 FittedBox 无谓缩小。
      height: WindowsDesktopLyricsBridge.overlayHeightFor(settings),
      child: Padding(
        // 顶部 lyricsTopInset 是工具栏/解锁胶囊的专属带（锁定态为负空间）：
        // 歌词只在下方歌词带内居中，与按钮彻底脱开。
        padding: const EdgeInsets.only(
          top: WindowsDesktopLyricsBridge.lyricsTopInset,
          bottom: 2.0,
          left: horizontalPadding,
          right: horizontalPadding,
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(width: contentWidth, child: body),
          ),
        ),
      ),
    ),
  );
}

class _ToolbarButton extends StatefulWidget {
  const _ToolbarButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.iconSize = 20,
    this.isActive = false,
    this.iconColor,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final double iconSize;
  final bool isActive;

  /// 图标常色（如已收藏红心的粉色）；为空时跟随 hover/active 的白/半白。
  final Color? iconColor;

  @override
  State<_ToolbarButton> createState() => _ToolbarButtonState();
}

class _ToolbarButtonState extends State<_ToolbarButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      waitDuration: AppDesktopTheme.tooltipWaitDuration,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: (widget.isActive || _hovered)
                  ? Colors.white.withValues(
                      alpha: widget.isActive ? 0.28 : 0.18,
                    )
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            alignment: Alignment.center,
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: widget.iconColor ??
                  ((widget.isActive || _hovered)
                      ? Colors.white
                      : Colors.white.withValues(alpha: 0.88)),
            ),
          ),
        ),
      ),
    );
  }
}

@visibleForTesting
typedef OverlayQuickSettingsMenu = _OverlayQuickSettingsMenu;

/// 桌面歌词悬浮工具栏快捷调节菜单（字号加减、歌词进度、歌词配色方案、
/// 单双行切换、更多设置）。
class _OverlayQuickSettingsMenu extends StatelessWidget {
  const _OverlayQuickSettingsMenu({
    required this.settings,
    required this.onControlPlayback,
    required this.onUpdateSettings,
    required this.onOpenDetailedSettings,
  });

  final DesktopLyricsSettings settings;

  /// 播控/进度指令下发通道（复用悬浮窗既有的 controlPlayback 动作通道，
  /// 由主窗把它们落到 PlayerController.lyricOffset）。
  final ValueChanged<String> onControlPlayback;
  final ValueChanged<DesktopLyricsSettings> onUpdateSettings;
  final VoidCallback onOpenDetailedSettings;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 240,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xEE1A1E2C),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.15),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. 字体大小
          Row(
            children: [
              const Text(
                '字体大小',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const Spacer(),
              _buildStepButton(
                icon: Icons.remove,
                onTap: () {
                  final newSize = (settings.fontSize - 2).clamp(
                    DesktopLyricsSettings.fontSizeMin,
                    DesktopLyricsSettings.fontSizeMax,
                  );
                  onUpdateSettings(settings.copyWith(fontSize: newSize));
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '${settings.fontSize.round()}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              _buildStepButton(
                icon: Icons.add,
                onTap: () {
                  final newSize = (settings.fontSize + 2).clamp(
                    DesktopLyricsSettings.fontSizeMin,
                    DesktopLyricsSettings.fontSizeMax,
                  );
                  onUpdateSettings(settings.copyWith(fontSize: newSize));
                },
              ),
            ],
          ),
          Divider(
            height: 12,
            thickness: 0.5,
            color: Colors.white.withValues(alpha: 0.10),
          ),
          // 2. 歌词进度（时间偏移）：与播放页共用同一份偏移状态，子窗只发
          //    指令，结果沿既有歌词推送回流（见 PlayerController 的
          //    lyricOffsetEarlier/Later/Reset）。
          Row(
            children: [
              const Text(
                '歌词进度',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const Spacer(),
              _buildStepButton(
                icon: Icons.keyboard_double_arrow_left_rounded,
                tooltip: '歌词延后 0.5 秒',
                onTap: () => onControlPlayback('lyricOffsetLater'),
              ),
              const SizedBox(width: 6),
              _buildStepButton(
                icon: Icons.restart_alt_rounded,
                tooltip: '恢复歌词原始进度',
                onTap: () => onControlPlayback('lyricOffsetReset'),
              ),
              const SizedBox(width: 6),
              _buildStepButton(
                icon: Icons.keyboard_double_arrow_right_rounded,
                tooltip: '歌词提前 0.5 秒',
                onTap: () => onControlPlayback('lyricOffsetEarlier'),
              ),
            ],
          ),
          Divider(
            height: 12,
            thickness: 0.5,
            color: Colors.white.withValues(alpha: 0.10),
          ),
          // 3. 歌词配色：歌词（未播放）+ 高亮（已播放）成组切换，
          //    避免只改字体颜色导致高亮不跟随、甚至两色相同看不清。
          Row(
            children: [
              const Text(
                '歌词配色',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const Spacer(),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final scheme in DesktopLyricsColorScheme.presets) ...[
                    _buildSchemeChip(scheme),
                    if (scheme != DesktopLyricsColorScheme.presets.last)
                      const SizedBox(width: 6),
                  ],
                ],
              ),
            ],
          ),
          Divider(
            height: 12,
            thickness: 0.5,
            color: Colors.white.withValues(alpha: 0.10),
          ),
          // 5. 切换单/双行
          InkWell(
            onTap: () {
              onUpdateSettings(
                settings.copyWith(singleLine: !settings.singleLine),
              );
            },
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
              child: Row(
                children: [
                  Icon(
                    settings.singleLine
                        ? Icons.view_headline_rounded
                        : Icons.view_agenda_rounded,
                    size: 16,
                    color: Colors.white70,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    settings.singleLine ? '切换双行' : '切换单行',
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          Divider(
            height: 12,
            thickness: 0.5,
            color: Colors.white.withValues(alpha: 0.10),
          ),
          // 7. 更多设置
          InkWell(
            onTap: onOpenDetailedSettings,
            borderRadius: BorderRadius.circular(6),
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 4, horizontal: 2),
              child: Row(
                children: [
                  Icon(Icons.tune_rounded, size: 16, color: Colors.white70),
                  SizedBox(width: 8),
                  Text(
                    '更多设置',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  Spacer(),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: Colors.white38,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepButton({
    required IconData icon,
    required VoidCallback onTap,
    String? tooltip,
  }) {
    final button = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(4),
        ),
        alignment: Alignment.center,
        child: Icon(icon, size: 14, color: Colors.white),
      ),
    );
    if (tooltip == null) return button;
    return Tooltip(message: tooltip, child: button);
  }

  /// 配色方案圆点：左右对半双色（左=歌词色，右=高亮色），一眼看出
  /// 该方案切换的两项颜色；命中当前设置时白圈高亮。
  Widget _buildSchemeChip(DesktopLyricsColorScheme scheme) {
    final isSelected =
        settings.unplayedTextColor == scheme.unplayedTextColor &&
        settings.playedTextColor == scheme.playedTextColor;
    return Tooltip(
      message: scheme.name,
      child: InkWell(
        key: ValueKey('scheme_${scheme.name}'),
        onTap: () {
          onUpdateSettings(
            settings.copyWith(
              unplayedTextColor: scheme.unplayedTextColor,
              textColor: scheme.unplayedTextColor,
              playedTextColor: scheme.playedTextColor,
            ),
          );
        },
        borderRadius: BorderRadius.circular(9),
        child: Container(
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [
                Color(scheme.unplayedTextColor),
                Color(scheme.playedTextColor),
              ],
              stops: const [0.5, 0.5],
            ),
            shape: BoxShape.circle,
            border: Border.all(
              color: isSelected
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.3),
              width: isSelected ? 2 : 1,
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: Color(
                        scheme.playedTextColor,
                      ).withValues(alpha: 0.6),
                      blurRadius: 4,
                    ),
                  ]
                : null,
          ),
        ),
      ),
    );
  }
}
