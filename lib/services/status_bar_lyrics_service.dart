import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 状态栏歌词显示内容（QQ 音乐式「显示内容」二选一）。
enum StatusBarLyricsContentMode {
  lyric('lyric', '歌词'),
  songName('song_name', '歌名');

  const StatusBarLyricsContentMode(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static StatusBarLyricsContentMode fromStorage(String? value) =>
      values.firstWhere(
        (mode) => mode.storageValue == value,
        orElse: () => StatusBarLyricsContentMode.lyric,
      );
}

/// 状态栏歌词在窗口内的对齐方式。
enum StatusBarLyricsAlignment {
  left('left', '居左'),
  center('center', '居中');

  const StatusBarLyricsAlignment(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static StatusBarLyricsAlignment fromStorage(String? value) =>
      values.firstWhere(
        (alignment) => alignment.storageValue == value,
        orElse: () => StatusBarLyricsAlignment.center,
      );
}

/// 颜色预设（与 QQ 音乐设置页的色块同一用途：一键换歌词颜色）。
///
/// 只存 ARGB int，UI 层再转 `Color`，服务层不依赖 material。
const List<int> statusBarLyricColorPresets = <int>[
  0xFF4ADE80, // 青绿
  0xFFF472B6, // 粉红
  0xFF60A5FA, // 天蓝
  0xFFA78BFA, // 紫
  0xFFFBBF24, // 金黄
  0xFFFFFFFF, // 白
  0xFF111111, // 黑
];

/// 状态栏悬浮歌词设置（issue #45）。
///
/// 全部由 Flutter 侧持久化并下发；原生只按值渲染。字段对应 QQ 音乐状态栏
/// 歌词设置页：开关、点击播放暂停、暂停时显示、显示内容、对齐、位置/宽度/
/// 透明度/字号/颜色。
class StatusBarLyricsSettings {
  const StatusBarLyricsSettings({
    this.enabled = false,
    this.tapToToggle = false,
    this.showWhenPaused = false,
    this.contentMode = StatusBarLyricsContentMode.lyric,
    this.alignment = StatusBarLyricsAlignment.center,
    this.offsetX = 0,
    // 前置挖孔摄像头的常见下沿约 36dp：默认 40dp 落在它下方。
    // 各机型状态栏高度不同，用户可用「上下」滑杆微调。
    this.offsetY = 40,
    this.width = 320,
    this.textOpacity = 1,
    this.fontSize = 16,
    // 默认绿色（与首个颜色预设一致）：纯白压在任意壁纸上都不稳。
    this.textColor = 0xFF4ADE80,
  });

  // 滑杆范围：与 QQ 音乐设置页同粒度，宁可窄一点也别让用户把歌词拖丢。
  static const double offsetXMin = -40;
  static const double offsetXMax = 200;
  static const double offsetYMin = -10;
  static const double offsetYMax = 120;
  static const double widthMin = 120;
  static const double widthMax = 420;
  static const double textOpacityMin = 0.1;
  static const double textOpacityMax = 1;
  static const double fontSizeMin = 10;
  static const double fontSizeMax = 32;

  final bool enabled;

  /// 点击歌词切换播放/暂停（开启后窗口才接收触摸）。
  final bool tapToToggle;

  /// 暂停时是否继续显示（关闭时暂停即收起）。
  final bool showWhenPaused;

  final StatusBarLyricsContentMode contentMode;
  final StatusBarLyricsAlignment alignment;

  /// 相对屏幕左上角的偏移（dp）。
  final double offsetX;
  final double offsetY;

  /// 窗口宽度（dp）。
  final double width;

  /// 文字透明度（0.1–1）。
  final double textOpacity;

  /// 字号（sp）。
  final double fontSize;

  /// 歌词颜色（ARGB int）。
  final int textColor;

  StatusBarLyricsSettings copyWith({
    bool? enabled,
    bool? tapToToggle,
    bool? showWhenPaused,
    StatusBarLyricsContentMode? contentMode,
    StatusBarLyricsAlignment? alignment,
    double? offsetX,
    double? offsetY,
    double? width,
    double? textOpacity,
    double? fontSize,
    int? textColor,
  }) {
    return StatusBarLyricsSettings(
      enabled: enabled ?? this.enabled,
      tapToToggle: tapToToggle ?? this.tapToToggle,
      showWhenPaused: showWhenPaused ?? this.showWhenPaused,
      contentMode: contentMode ?? this.contentMode,
      alignment: alignment ?? this.alignment,
      offsetX: offsetX ?? this.offsetX,
      offsetY: offsetY ?? this.offsetY,
      width: width ?? this.width,
      textOpacity: textOpacity ?? this.textOpacity,
      fontSize: fontSize ?? this.fontSize,
      textColor: textColor ?? this.textColor,
    );
  }

  Map<String, dynamic> toMap() => {
        'enabled': enabled,
        'tapToToggle': tapToToggle,
        'showWhenPaused': showWhenPaused,
        'contentMode': contentMode.storageValue,
        'alignment': alignment.storageValue,
        'offsetX': offsetX,
        'offsetY': offsetY,
        'width': width,
        'textOpacity': textOpacity,
        'fontSize': fontSize,
        'textColor': textColor,
      };

  factory StatusBarLyricsSettings.fromMap(Map<String, dynamic> map) {
    return StatusBarLyricsSettings(
      enabled: map['enabled'] as bool? ?? false,
      tapToToggle: map['tapToToggle'] as bool? ?? false,
      showWhenPaused: map['showWhenPaused'] as bool? ?? false,
      contentMode: StatusBarLyricsContentMode.fromStorage(
        map['contentMode'] as String?,
      ),
      alignment: StatusBarLyricsAlignment.fromStorage(
        map['alignment'] as String?,
      ),
      offsetX: ((map['offsetX'] as num?)?.toDouble() ?? 0)
          .clamp(offsetXMin, offsetXMax),
      offsetY: ((map['offsetY'] as num?)?.toDouble() ?? 40)
          .clamp(offsetYMin, offsetYMax),
      width: ((map['width'] as num?)?.toDouble() ?? 320)
          .clamp(widthMin, widthMax),
      textOpacity: ((map['textOpacity'] as num?)?.toDouble() ?? 1)
          .clamp(textOpacityMin, textOpacityMax),
      fontSize: ((map['fontSize'] as num?)?.toDouble() ?? 16)
          .clamp(fontSizeMin, fontSizeMax),
      textColor: (map['textColor'] as num?)?.toInt() ?? 0xFF4ADE80,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is StatusBarLyricsSettings &&
      other.enabled == enabled &&
      other.tapToToggle == tapToToggle &&
      other.showWhenPaused == showWhenPaused &&
      other.contentMode == contentMode &&
      other.alignment == alignment &&
      other.offsetX == offsetX &&
      other.offsetY == offsetY &&
      other.width == width &&
      other.textOpacity == textOpacity &&
      other.fontSize == fontSize &&
      other.textColor == textColor;

  @override
  int get hashCode => Object.hash(
        enabled,
        tapToToggle,
        showWhenPaused,
        contentMode,
        alignment,
        offsetX,
        offsetY,
        width,
        textOpacity,
        fontSize,
        textColor,
      );
}

/// 状态栏悬浮歌词桥（Android）。
///
/// 原生侧是 `StatusBarLyricsService`：贴状态栏的独立悬浮层，与桌面歌词互不
/// 影响。非 Android 平台全部是安全 no-op。
class StatusBarLyricsService {
  static const _channel = MethodChannel('shiyin_music/status_bar_lyrics');

  static bool get isSupportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 悬浮窗权限（与桌面歌词共用 SYSTEM_ALERT_WINDOW）。
  Future<bool> hasOverlayPermission() async {
    if (!isSupportedPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('hasOverlayPermission') ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// 打开系统的悬浮窗权限页；返回是否成功拉起。
  Future<bool> requestOverlayPermission() async {
    if (!isSupportedPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('requestOverlayPermission') ??
          false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// 显示/更新歌词行（同时下发全部设置）。
  Future<void> update({
    required String text,
    required StatusBarLyricsSettings settings,
  }) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('update', {
        'text': text,
        ...settings.toMap(),
      });
    } on MissingPluginException {
      // ignore
    } catch (_) {
      // ignore
    }
  }

  /// 只更新设置（滑杆调节时歌词文本未变，避免整条重建）。
  Future<void> updateSettings(StatusBarLyricsSettings settings) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>(
        'updateSettings',
        settings.toMap(),
      );
    } on MissingPluginException {
      // ignore
    } catch (_) {
      // ignore
    }
  }

  /// 收起状态栏歌词。
  Future<void> hide() async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('hide');
    } on MissingPluginException {
      // ignore
    } catch (_) {
      // ignore
    }
  }
}
