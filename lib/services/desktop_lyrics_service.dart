import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'windows_desktop_lyrics_bridge.dart';

typedef DesktopLyricsVisibilityChanged =
    void Function({required bool visible, required bool userClosed});

typedef DesktopLyricsPlaybackAction = void Function(String action);

/// 子窗工具栏请求切换锁定状态（true=锁定，false=解锁）。
/// 锁定语义 = QQ 音乐式全穿透，锁定/解锁统一由主窗落盘并回推子窗。
typedef DesktopLyricsLockChanged = void Function(bool locked);

/// 子窗红心被点（参数为点击时刻的歌曲 hash，主窗校验后切换收藏）。
typedef DesktopLyricsLikeToggle = void Function(String songHash);

/// 歌词对齐方式取值（[DesktopLyricsSettings.alignment]）。
///
/// - [split]（默认）：双行交错 —— 上行居左、下行居右（QQ 音乐经典对角排版）；
///   单行下与 [center] 渲染完全一致（无左右两行可分）。
/// - [center] / [left] / [right]：单行与双行统一锚点（双行两行同侧）。
///
/// 历史版本里 alignment 对双行**无效**（双行恒为左右分离），[split] 是本次
/// 新增的第 4 种取值；存量 `center` 由 settings 加载路径做一次性行为等价
/// 迁移（单行下两者渲染相同、双行下 `center` 不可能是用户的选择）。
class DesktopLyricsAlignment {
  const DesktopLyricsAlignment._();

  static const String split = 'split';
  static const String center = 'center';
  static const String left = 'left';
  static const String right = 'right';

  /// 全部合法取值（设置页选项与断言共用）。
  static const List<String> values = [center, left, right, split];

  /// 双行排布的左右锚点：交错（split）时上下行分居两侧。
  static bool isSplit(String alignment) => alignment == split;

  /// 取移动端原生悬浮窗实际渲染的锚点：存量 `split`（旧默认）在移动端
  /// 没有左右两行可分，按与原生历史行为一致的左对齐渲染，避免升级后
  /// 突然跳到用户没选过的居中。
  static String forMobile(String alignment) =>
      alignment == split ? left : alignment;
}

class DesktopLyricsSettings {
  // 桌面默认 QQ 音乐式悬浮：双行两端对齐（上行居左/下行居右 split），
  // 无底色（透明度 0），靠文字阴影保证可读性；
  // 字号 24 在 780x124 悬浮窗内展示效果最佳。用户可在设置页调回底色/单行。
  // 移动端（Android 原生悬浮窗）默认同样双行，但背景透明度 50%，见
  // defaultMobileOpacity/defaultMobileSingleLine。
  // 默认经典金黄（已播放 0xFFFFD700）与天蓝（未播放 0xFF00BFFF）卡拉OK双色，
  // 双行默认左右分离（split）、单行等价居中。

  /// 字号允许范围：设置页滑杆与悬浮窗快捷菜单共用的唯一定义处。
  /// 两处此前各自硬编码（12–48 vs 16–40），设为 12 后点快捷菜单 [-]
  /// 会直接跳回 16。
  static const double fontSizeMin = 12.0;
  static const double fontSizeMax = 48.0;

  /// 外观默认值：构造参数、fromMap 兜底与设置页「恢复默认」共用的
  /// 唯一定义处，改动默认配色/字号只需改这里。
  ///
  /// 桌面（Windows/Linux 悬浮窗）默认双行两端对齐 + 透明悬浮（透明度 0）；
  /// 移动端（Android 原生悬浮窗）默认同样双行，但背景透明度 50%（小屏上
  /// 半透底保证浅色壁纸下的可读性）。两套默认分离维护，恢复默认按钮
  /// 按平台取对应值（见 [withPlatformDefaultAppearance]）。
  static const double defaultOpacity = 0.0;
  static const int defaultBackgroundColor = 0xFF1A1A2E;
  static const double defaultFontSize = 24.0;
  static const bool defaultSingleLine = false;
  static const String defaultAlignment = DesktopLyricsAlignment.split;
  static const double defaultTextOpacity = 1.0;
  static const int defaultPlayedTextColor = 0xFFFFD700;
  static const int defaultUnplayedTextColor = 0xFF00BFFF;

  /// 桌面歌词是否在当前句下方显示翻译（issue #36）。默认关闭：存量用户
  /// 升级后悬浮窗观感不变，需要的人到桌面歌词设置里打开。
  ///
  /// 目前仅移动端原生悬浮窗生效（设置页开关也只在移动端提供）；PC 悬浮
  /// 窗子窗尚未渲染翻译，桌面端不提供开关、该值也不参与排版。
  static const bool defaultShowTranslation = false;

  /// 移动端外观默认值（Android 原生悬浮窗）：双行显示 + 背景透明度 50%。
  /// 其余外观（配色/字号/对齐/文字透明度）与桌面默认一致。
  static const double defaultMobileOpacity = 0.5;
  static const bool defaultMobileSingleLine = false;

  /// 移动端对齐默认值：左对齐（与原生悬浮窗历史行为一致，老用户升级无感）。
  /// 桌面默认仍是 `split`（上行居左/下行居右），两者语义不同，不能共用。
  static const String defaultMobileAlignment = DesktopLyricsAlignment.left;

  const DesktopLyricsSettings({
    this.opacity = defaultOpacity,
    this.locked = false,
    this.passthrough = false,
    int? textColor,
    this.backgroundColor = defaultBackgroundColor,
    this.fontSize = defaultFontSize,
    this.singleLine = defaultSingleLine,
    this.alignment = defaultAlignment,
    this.textOpacity = defaultTextOpacity,
    this.playedTextColor = defaultPlayedTextColor,
    int? unplayedTextColor,
    this.showTranslation = defaultShowTranslation,
    this.hideOnPause = false,
  }) : unplayedTextColor =
           unplayedTextColor ?? textColor ?? defaultUnplayedTextColor;

  /// 外观恢复出厂默认（配色/字号/行数/翻译/对齐/透明度），设置页
  /// 「恢复默认」按钮使用。锁定与触摸穿透是行为状态，不在此重置——正在
  /// 使用的悬浮窗不应因恢复外观而突然解锁或改变穿透。
  ///
  /// 桌面默认见 [defaultOpacity]/[defaultSingleLine]；移动端默认见
  /// [defaultMobileOpacity]/[defaultMobileSingleLine]（双行 + 50% 背景）。
  DesktopLyricsSettings withDefaultAppearance() => copyWith(
    opacity: defaultOpacity,
    backgroundColor: defaultBackgroundColor,
    fontSize: defaultFontSize,
    singleLine: defaultSingleLine,
    alignment: defaultAlignment,
    textOpacity: defaultTextOpacity,
    playedTextColor: defaultPlayedTextColor,
    unplayedTextColor: defaultUnplayedTextColor,
    showTranslation: defaultShowTranslation,
  );

  /// 移动端外观恢复出厂默认：与 [withDefaultAppearance] 相同的字段集合，
  /// 仅行数与背景透明度取移动端默认值（双行 + 50% 背景），对齐取移动端
  /// 左对齐（原生悬浮窗历史行为）。
  DesktopLyricsSettings withDefaultMobileAppearance() => copyWith(
    opacity: defaultMobileOpacity,
    backgroundColor: defaultBackgroundColor,
    fontSize: defaultFontSize,
    singleLine: defaultMobileSingleLine,
    alignment: defaultMobileAlignment,
    textOpacity: defaultTextOpacity,
    playedTextColor: defaultPlayedTextColor,
    unplayedTextColor: defaultUnplayedTextColor,
    showTranslation: defaultShowTranslation,
  );

  /// 按平台取外观默认：[isDesktop] 为 true 用桌面默认，否则用移动端默认。
  /// 设置页「恢复默认」与新安装首启共用，避免两处各写一套分支。
  DesktopLyricsSettings withPlatformDefaultAppearance({
    required bool isDesktop,
  }) => isDesktop
      ? withDefaultAppearance()
      : withDefaultMobileAppearance();

  /// 平台出厂默认实例：新安装尚无持久化时用它（桌面透明双行 / 移动半透双行）。
  ///
  /// 默认锁定（issue #45）：锁定态只显示歌词、不显示操作按钮，用户主动
  /// 解锁后才出现播控/缩放等控件。桌面悬停歌词会出现「🔒 解锁」胶囊，托盘
  /// 与设置页也有解锁入口；存量用户已持久化的选择不受影响。
  static DesktopLyricsSettings platformDefault({required bool isDesktop}) =>
      isDesktop
          ? const DesktopLyricsSettings(locked: true)
          : const DesktopLyricsSettings(
              opacity: defaultMobileOpacity,
              singleLine: defaultMobileSingleLine,
              alignment: defaultMobileAlignment,
              locked: true,
            );

  final double opacity;
  final bool locked;
  final bool passthrough;
  final int backgroundColor;
  final double fontSize;
  final bool singleLine;
  final String alignment;
  final double textOpacity;
  final int playedTextColor;
  final int unplayedTextColor;

  /// 当前句下方是否显示歌词翻译（仅移动端原生悬浮窗生效，见
  /// [defaultShowTranslation]）。
  final bool showTranslation;

  /// 暂停时是否自动隐藏桌面歌词（issue #45）。默认关闭：存量用户升级后
  /// 行为不变。缓冲/加载不算暂停，继续播放时自动恢复显示。
  final bool hideOnPause;

  /// 向下兼容别名，映射至 [unplayedTextColor]
  int get textColor => unplayedTextColor;

  DesktopLyricsSettings copyWith({
    double? opacity,
    bool? locked,
    bool? passthrough,
    int? textColor,
    int? backgroundColor,
    double? fontSize,
    bool? singleLine,
    String? alignment,
    double? textOpacity,
    int? playedTextColor,
    int? unplayedTextColor,
    bool? showTranslation,
    bool? hideOnPause,
  }) {
    return DesktopLyricsSettings(
      opacity: opacity ?? this.opacity,
      locked: locked ?? this.locked,
      passthrough: passthrough ?? this.passthrough,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      fontSize: fontSize ?? this.fontSize,
      singleLine: singleLine ?? this.singleLine,
      alignment: alignment ?? this.alignment,
      textOpacity: textOpacity ?? this.textOpacity,
      playedTextColor: playedTextColor ?? this.playedTextColor,
      unplayedTextColor:
          unplayedTextColor ?? textColor ?? this.unplayedTextColor,
      showTranslation: showTranslation ?? this.showTranslation,
      hideOnPause: hideOnPause ?? this.hideOnPause,
    );
  }

  Map<String, dynamic> toMap() => {
    'opacity': opacity,
    'locked': locked,
    'passthrough': passthrough,
    'textColor': unplayedTextColor,
    'backgroundColor': backgroundColor,
    'fontSize': fontSize,
    'singleLine': singleLine,
    'alignment': alignment,
    'textOpacity': textOpacity,
    'playedTextColor': playedTextColor,
    'unplayedTextColor': unplayedTextColor,
    'showTranslation': showTranslation,
    'hideOnPause': hideOnPause,
  };

  @override
  bool operator ==(Object other) =>
      other is DesktopLyricsSettings &&
      other.opacity == opacity &&
      other.locked == locked &&
      other.passthrough == passthrough &&
      other.backgroundColor == backgroundColor &&
      other.fontSize == fontSize &&
      other.singleLine == singleLine &&
      other.alignment == alignment &&
      other.textOpacity == textOpacity &&
      other.playedTextColor == playedTextColor &&
      other.unplayedTextColor == unplayedTextColor &&
      other.showTranslation == showTranslation &&
      other.hideOnPause == hideOnPause;

  @override
  int get hashCode => Object.hash(
    opacity,
    locked,
    passthrough,
    backgroundColor,
    fontSize,
    singleLine,
    alignment,
    textOpacity,
    playedTextColor,
    unplayedTextColor,
    showTranslation,
    hideOnPause,
  );

  factory DesktopLyricsSettings.fromMap(Map<String, dynamic> map) {
    return DesktopLyricsSettings(
      opacity: (map['opacity'] as num?)?.toDouble() ?? defaultOpacity,
      locked: map['locked'] as bool? ?? false,
      passthrough: map['passthrough'] as bool? ?? false,
      backgroundColor:
          (map['backgroundColor'] as num?)?.toInt() ?? defaultBackgroundColor,
      fontSize: (map['fontSize'] as num?)?.toDouble() ?? defaultFontSize,
      singleLine: map['singleLine'] as bool? ?? defaultSingleLine,
      alignment: map['alignment'] as String? ?? defaultAlignment,
      textOpacity: (map['textOpacity'] as num?)?.toDouble() ?? defaultTextOpacity,
      playedTextColor:
          (map['playedTextColor'] as num?)?.toInt() ?? defaultPlayedTextColor,
      unplayedTextColor:
          (map['unplayedTextColor'] as num?)?.toInt() ??
          (map['textColor'] as num?)?.toInt() ??
          defaultUnplayedTextColor,
      // 旧版持久化没有该键：按默认关闭解析，存量用户升级后行为不变。
      hideOnPause: map['hideOnPause'] as bool? ?? false,
      showTranslation:
          map['showTranslation'] as bool? ?? defaultShowTranslation,
    );
  }
}

/// 歌词配色方案：「歌词颜色（未播放）+ 高亮颜色（已播放）」成组预设。
///
/// 悬浮窗快捷菜单按方案一键切换两项颜色；两色由方案统一给出且保证
/// 对比明显，避免用户分别挑色时把高亮与歌词选成同色、卡拉OK进度
/// 看不出来。设置页的独立取色器仍可细调（自定义后不再命中任何方案）。
class DesktopLyricsColorScheme {
  const DesktopLyricsColorScheme({
    required this.name,
    required this.unplayedTextColor,
    required this.playedTextColor,
  });

  final String name;
  final int unplayedTextColor;
  final int playedTextColor;

  /// 内置方案：首个与 [DesktopLyricsSettings] 的出厂默认配色一致。
  static const List<DesktopLyricsColorScheme> presets = [
    // 经典卡拉OK：天蓝未播放 + 金黄已播放（QQ 音乐式默认）。
    DesktopLyricsColorScheme(
      name: '经典',
      unplayedTextColor: 0xFF00BFFF,
      playedTextColor: 0xFFFFD700,
    ),
    // 以下为白词 + 彩色高亮的常见配色。
    DesktopLyricsColorScheme(
      name: '鎏金',
      unplayedTextColor: 0xFFFFFFFF,
      playedTextColor: 0xFFFFD700,
    ),
    DesktopLyricsColorScheme(
      name: '樱粉',
      unplayedTextColor: 0xFFFFFFFF,
      playedTextColor: 0xFFFF69B4,
    ),
    DesktopLyricsColorScheme(
      name: '青柠',
      unplayedTextColor: 0xFFFFFFFF,
      playedTextColor: 0xFF00FF7F,
    ),
    DesktopLyricsColorScheme(
      name: '落日',
      unplayedTextColor: 0xFFFFFFFF,
      playedTextColor: 0xFFFF6347,
    ),
    // 黑白灰极简：蓝灰未播放 + 纯白高亮。
    DesktopLyricsColorScheme(
      name: '月白',
      unplayedTextColor: 0xFF90A4AE,
      playedTextColor: 0xFFFFFFFF,
    ),
  ];

  /// 当前设置命中的内置方案；颜色被单独细调过（非方案组合）时返回 null。
  static DesktopLyricsColorScheme? matchFor(DesktopLyricsSettings settings) {
    for (final scheme in presets) {
      if (scheme.unplayedTextColor == settings.unplayedTextColor &&
          scheme.playedTextColor == settings.playedTextColor) {
        return scheme;
      }
    }
    return null;
  }
}

class DesktopLyricsService {
  static const _channel = MethodChannel('shiyin_music/desktop_lyrics');
  static bool _handlerAttached = false;
  static DesktopLyricsVisibilityChanged? _visibilityChanged;
  static DesktopLyricsPlaybackAction? _playbackAction;
  static DesktopLyricsLockChanged? _lockChanged;
  static ValueChanged<DesktopLyricsSettings>? _settingsChanged;
  static VoidCallback? _openSettingsRequested;
  static DesktopLyricsLikeToggle? _likeToggle;

  /// 主窗侧歌词缓存（最近一次 show/updateLyrics 的内容）。
  ///
  /// Android 悬浮窗是按需创建/销毁的原生 View：回桌面重建窗口那一刻必须知道
  /// “现在该显示哪一句”。伴奏（间奏）期间不会再有换句推送，若重建时依赖
  /// “show 之后再补一次 updateLyrics”，那次补发一旦被系统的服务 stop/start
  /// 竞态吞掉，悬浮窗就会空到下一句才突然出现。因此 show 请求直接带上当前
  /// 歌词内容，窗口一建出来就有字。Windows 桥接早就是这套语义（子窗创建
  /// 参数里带 current/next）。
  String _cachedCurrent = '';
  String _cachedNext = '';
  bool _cachedActiveOnBottom = false;

  /// 主窗侧翻译缓存（随 [cacheLyrics] / [updateLyrics] 一起刷新，issue #36）：
  /// 当前句的翻译原文（没有翻译即空串）与「这首歌是否带翻译」。Android
  /// 原生悬浮窗据此在当前句下方显示一行翻译：只要歌带翻译就常驻占位
  /// （没翻译的句子留白），悬浮窗高度不会逐句抖动。仅 Android 原生悬浮窗
  /// 消费；PC 子窗桥接不透传这两个字段。
  String _cachedCurrentTranslation = '';
  bool _cachedHasTranslation = false;

  /// 桌面形态的悬浮窗桥接（进程级单例；Android 分支不使用）。
  /// Windows/Linux 共用（实现基于 desktop_multi_window + window_manager，
  /// 平台无关）；可见性、播控与锁定回调经静态转发交给实例级
  /// [_visibilityChanged] / [_playbackAction] / [_lockChanged] /
  /// [_settingsChanged] / [_openSettingsRequested]。
  static final WindowsDesktopLyricsBridge? _windowsBridge = _isDesktopBridge
      ? WindowsDesktopLyricsBridge(
          onVisibilityChanged: _forwardVisibilityChanged,
          onPlaybackAction: _forwardPlaybackAction,
          onLockChanged: _forwardLockChanged,
          onSettingsChanged: _forwardSettingsChanged,
          onOpenSettings: _forwardOpenSettings,
          onToggleLike: _forwardLikeToggle,
        )
      : null;

  /// 桌面分支（悬浮窗桥接）：Windows 与 Linux。两侧 runner 均已注册
  /// desktop_multi_window 子窗的 window_manager 插件
  /// （windows/runner/main.cpp 与 linux/runner/my_application.cc 的
  /// SetWindowCreatedCallback），悬浮窗的 frameless/置顶/跳过任务栏可用。
  static bool get _isDesktopBridge =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux);

  static void _forwardVisibilityChanged({
    required bool visible,
    required bool userClosed,
  }) {
    _visibilityChanged?.call(visible: visible, userClosed: userClosed);
  }

  static void _forwardPlaybackAction(String action) {
    _playbackAction?.call(action);
  }

  static void _forwardLockChanged(bool locked) {
    _lockChanged?.call(locked);
  }

  static void _forwardSettingsChanged(DesktopLyricsSettings settings) {
    _settingsChanged?.call(settings);
  }

  static void _forwardOpenSettings() {
    _openSettingsRequested?.call();
  }

  static void _forwardLikeToggle(String songHash) {
    _likeToggle?.call(songHash);
  }

  DesktopLyricsService() {
    _attachHandler();
  }

  static bool get isSupportedPlatform {
    return !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            // 桌面歌词子窗（desktop_multi_window + window_manager 组合）需要
            // runner 侧注册子窗插件（子引擎默认只注册 desktop_multi_window
            // 自身）：Windows（windows/runner/main.cpp）与 Linux
            // （linux/runner/my_application.cc）均已通过
            // SetWindowCreatedCallback 补注册 window_manager。
            // macOS runner 未配置（非发布目标），保持不支持。
            // Linux 已知限制：window_manager Linux 侧无 setIgnoreMouseEvents
            // （点击穿透）实现，锁定模式下窗口仍会接收鼠标（已 catch 降级，
            // 不影响展示与拖动）。
            defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux);
  }

  /// 主窗侧直接关闭悬浮子窗（不翻转持久化的开关状态）。
  ///
  /// 注意：应用退出不再走本方法——quitGracefully 直接终止进程，子窗引擎
  /// 随进程被内核回收（其 teardown 在 IME/UIA 环境下会崩溃，见
  /// DesktopWindow.quitGracefully 注释）。本方法保留给需要单独关闭
  /// 子窗的非退出场景。
  static Future<void> shutdown() async {
    await _windowsBridge?.hide();
  }

  void setVisibilityChangedHandler(DesktopLyricsVisibilityChanged? handler) {
    _visibilityChanged = handler;
  }

  void setPlaybackActionHandler(DesktopLyricsPlaybackAction? handler) {
    _playbackAction = handler;
  }

  void setLockChangedHandler(DesktopLyricsLockChanged? handler) {
    _lockChanged = handler;
  }

  void setSettingsChangedHandler(ValueChanged<DesktopLyricsSettings>? handler) {
    _settingsChanged = handler;
  }

  void setOpenSettingsHandler(VoidCallback? handler) {
    _openSettingsRequested = handler;
  }

  void setLikeToggleHandler(DesktopLyricsLikeToggle? handler) {
    _likeToggle = handler;
  }

  static void _attachHandler() {
    if (_handlerAttached) return;
    _handlerAttached = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onVisibilityChanged') {
        final args = call.arguments;
        if (args is! Map) {
          return;
        }
        _visibilityChanged?.call(
          visible: args['visible'] as bool? ?? false,
          userClosed: args['userClosed'] as bool? ?? false,
        );
      } else if (call.method == 'controlPlayback') {
        final action = call.arguments?.toString();
        if (action != null && action.isNotEmpty) {
          _playbackAction?.call(action);
        }
      }
    });
  }

  Future<bool> checkPermission() async {
    if (!isSupportedPlatform) return false;
    // Windows：悬浮窗无需特殊权限。
    if (_isDesktopBridge) return true;
    try {
      final result = await _channel.invokeMethod<bool>('checkPermission');
      return result ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> requestPermission() async {
    if (!isSupportedPlatform) return;
    // Windows：无权限流程，no-op。
    if (_isDesktopBridge) return;
    try {
      await _channel.invokeMethod<void>('requestPermission');
    } on MissingPluginException {
      // ignore
    }
  }

  Future<bool> show({required String title, required String artist}) async {
    if (!isSupportedPlatform) return false;
    if (_isDesktopBridge) {
      return await _windowsBridge?.show(title: title, artist: artist) ?? false;
    }
    try {
      await _channel.invokeMethod<void>('show', {
        'title': title,
        'artist': artist,
        // 带上当前歌词：新建窗口即刻有字，不依赖紧随其后的 updateLyrics。
        'current': _cachedCurrent,
        'next': _cachedNext,
        'activeOnBottom': _cachedActiveOnBottom,
        'currentTranslation': _cachedCurrentTranslation,
        'hasTranslation': _cachedHasTranslation,
        'lyricPayload': true,
      });
      return true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 只更新主窗侧歌词缓存，不发平台调用。
  ///
  /// 悬浮窗因 App 在前台被原生隐藏期间仍要跟随播放推进缓存：回桌面重建时
  /// 拿到的才是当前句，而不是切前台那一刻的旧句。
  ///
  /// [currentTranslation] / [hasTranslation] 见 [_cachedCurrentTranslation]。
  void cacheLyrics({
    required String current,
    required String next,
    required bool activeOnBottom,
    String currentTranslation = '',
    bool hasTranslation = false,
  }) {
    _cachedCurrent = current;
    _cachedNext = next;
    _cachedActiveOnBottom = activeOnBottom;
    _cachedCurrentTranslation = currentTranslation;
    _cachedHasTranslation = hasTranslation;
  }

  /// 把当前歌词写进原生缓存，只缓存、绝不建窗。
  ///
  /// App 在前台时悬浮窗必须保持隐藏，但原生侧"回桌面自愈重建"用的缓存也要
  /// 跟着播放走：否则切歌后回桌面会先拿旧句把窗口画出来，等下一次推送才纠正，
  /// 而伴奏（间奏）期根本没有下一次推送。
  Future<void> cacheNativeLyrics({
    required String current,
    required String next,
    required bool activeOnBottom,
    String currentTranslation = '',
    bool hasTranslation = false,
  }) async {
    cacheLyrics(
      current: current,
      next: next,
      activeOnBottom: activeOnBottom,
      currentTranslation: currentTranslation,
      hasTranslation: hasTranslation,
    );
    if (!isSupportedPlatform || _isDesktopBridge) return;
    try {
      await _channel.invokeMethod<void>('cacheLyrics', {
        'current': current,
        'next': next,
        'activeOnBottom': activeOnBottom,
        'currentTranslation': currentTranslation,
        'hasTranslation': hasTranslation,
      });
    } on MissingPluginException {
      // ignore
    }
  }

  /// 关闭悬浮窗。
  ///
  /// [transient] 为 true 表示“切前台”这类临时隐藏：原生侧保留自愈标记
  /// 与缓存歌词，回桌面时可即时重建（伴奏空白期无歌词推送，show 一旦丢失
  /// 就会“消失到下一句才突然弹出”）；显式关闭（关开关/无歌/退出）必须用
  /// false，原生侧会清除标记与缓存，避免把已关闭的悬浮窗复活。
  Future<void> hide({bool transient = false}) async {
    if (!isSupportedPlatform) return;
    if (_isDesktopBridge) {
      await _windowsBridge?.hide();
      return;
    }
    try {
      await _channel.invokeMethod<void>('hide', {'transient': transient});
    } on MissingPluginException {
      // ignore
    }
  }

  /// 原生 Toast：通知卡片的桌面歌词按钮在应用后台触发，应用内 Toast
  /// 组件被通知栏遮挡不可见，只能走原生提示（桌面平台无此方法，跳过）。
  Future<void> showToast(String message) async {
    if (!isSupportedPlatform || _isDesktopBridge) return;
    try {
      await _channel.invokeMethod<void>('showToast', {'message': message});
    } on MissingPluginException {
      // ignore
    }
  }

  /// 推送当前句/下一句。Android 另带 [currentTranslation] / [hasTranslation]
  /// （见 [_cachedCurrentTranslation]）；PC 子窗暂不渲染翻译，只收 current/next。
  Future<void> updateLyrics({
    required String current,
    required String next,
    required bool activeOnBottom,
    String currentTranslation = '',
    bool hasTranslation = false,
  }) async {
    // 无论平台是否支持、窗口是否可见，主窗侧缓存都要跟上（见字段注释）。
    cacheLyrics(
      current: current,
      next: next,
      activeOnBottom: activeOnBottom,
      currentTranslation: currentTranslation,
      hasTranslation: hasTranslation,
    );
    if (!isSupportedPlatform) return;
    if (_isDesktopBridge) {
      await _windowsBridge?.updateLyrics(
        current: current,
        next: next,
        activeOnBottom: activeOnBottom,
      );
      return;
    }
    try {
      await _channel.invokeMethod<void>('updateLyrics', {
        'current': current,
        'next': next,
        'activeOnBottom': activeOnBottom,
        'currentTranslation': currentTranslation,
        'hasTranslation': hasTranslation,
      });
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> updatePlayState({required bool isPlaying}) async {
    if (!isSupportedPlatform) return;
    if (_isDesktopBridge) {
      await _windowsBridge?.updatePlayState(isPlaying: isPlaying);
      return;
    }
    try {
      await _channel.invokeMethod<void>('updatePlayState', {
        'isPlaying': isPlaying,
      });
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> updateKaraokeProgress({
    required double progress,
    required Duration? lineDuration,
    required bool isPlaying,
  }) async {
    if (!isSupportedPlatform) return;
    // Windows：v1 整行展示，不做逐字进度。
    if (_isDesktopBridge) {
      await _windowsBridge?.updateKaraokeProgress(
        progress: progress,
        lineDuration: lineDuration,
        isPlaying: isPlaying,
      );
      return;
    }
    try {
      await _channel.invokeMethod<void>('updateKaraokeProgress', {
        'progress': progress,
        'lineDurationMs': lineDuration?.inMilliseconds ?? 0,
        'isPlaying': isPlaying,
      });
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> updateSettings(DesktopLyricsSettings settings) async {
    if (!isSupportedPlatform) return;
    if (_isDesktopBridge) {
      await _windowsBridge?.updateSettings(settings);
      return;
    }
    // Android 原生悬浮窗只支持左/中/右；存量 `split` 按左对齐下发，与
    // 原生历史渲染一致（原生侧另有兜底归一化）。
    final payload = settings.toMap();
    payload['alignment'] = DesktopLyricsAlignment.forMobile(settings.alignment);
    try {
      await _channel.invokeMethod<void>('updateSettings', payload);
    } on MissingPluginException {
      // ignore
    }
  }

  /// 收藏态同步（桌面悬浮窗红心）：仅在桌面桥接生效，Android 原生悬浮窗
  /// 暂无红心按钮。
  Future<void> updateLikeState({
    required bool liked,
    required bool canLike,
    required String songHash,
  }) async {
    if (!isSupportedPlatform) return;
    if (_isDesktopBridge) {
      await _windowsBridge?.updateLikeState(
        liked: liked,
        canLike: canLike,
        songHash: songHash,
      );
    }
  }

  Future<void> setAppForeground({required bool isForeground}) async {
    if (!isSupportedPlatform) return;
    if (_isDesktopBridge) {
      await _windowsBridge?.setAppForeground(isForeground: isForeground);
      return;
    }
    try {
      await _channel.invokeMethod<void>('setAppForeground', {
        'isForeground': isForeground,
      });
    } on MissingPluginException {
      // ignore
    }
  }

  Future<bool> isVisible() async {
    if (!isSupportedPlatform) return false;
    if (_isDesktopBridge) return _windowsBridge?.isVisible ?? false;
    try {
      final result = await _channel.invokeMethod<bool>('isVisible');
      return result ?? false;
    } on MissingPluginException {
      return false;
    }
  }
}
