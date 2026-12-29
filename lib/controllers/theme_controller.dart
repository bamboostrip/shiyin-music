import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/home_identify_icon.dart';
import '../models/library_layout.dart';
import '../models/startup_page.dart';
import '../services/device_info_service.dart';
import '../ui/adaptive_layout.dart';
import '../ui/background_crop.dart';
import '../ui/form_factor.dart';

/// 背景图解码上限（最长边，像素），桌面形态。
///
/// 桌面窗口常见 2K/4K，取 1920 尽量清晰；再往上基本都是白占内存（4K 原图
/// 解码后单张可到 30MB+）。缩放走解码阶段（见 [buildBackgroundImageProvider]），
/// 省的是真实位图内存。
const int backgroundImageDecodeCapDesktop = 1920;

/// 背景图解码上限（最长边，像素），移动/车机形态。
///
/// 手机与车机屏幕物理宽度多在 1080~1440，按 1440 解码已够铺满且省内存
/// （单张约 3.7~4.7MB）；竖屏被 cover 放大后略软，但背景上叠着遮罩，
/// 实际观感不受影响。
const int backgroundImageDecodeCapMobile = 1440;

/// 预览缩略图解码上限：设置页卡片只有 160 逻辑像素高，
/// 没必要按整屏尺寸解码（背景开关关闭时全局层不渲染，这张就是唯一解码）。
const int backgroundPreviewDecodeCap = 800;

/// 当前设备形态下的背景图解码上限。
int get backgroundImageDecodeCap => isDesktopFormFactor
    ? backgroundImageDecodeCapDesktop
    : backgroundImageDecodeCapMobile;

/// 背景图统一使用的 [ImageProvider]（全局背景层、设置页预览、启动预缓存共用）。
///
/// 必须显式用 [ResizeImagePolicy.fit]：默认的 `exact` 会把图片硬拉到
/// width×height（等价 `BoxFit.fill`），横图被压成正方形——这正是全局背景层
/// 与两个预览「一换图就变形」的根因（issue #13 第 1 点）。等比例降采样后再
/// 交给 `BoxFit.cover` 裁剪铺满，才是「铺满整屏 + 不拉伸」的正确组合。
///
/// 三处共用本函数、各自通过 [cap] 选解码档位：主背景层与全屏预览用默认档
/// （provider 相同 → 缓存键相同 → 只解一份），设置页缩略图用小档，避免为一个
/// 160 逻辑像素高的卡片解整屏大图。[cap] 为空时按设备形态取
/// [backgroundImageDecodeCap]。
ImageProvider buildBackgroundImageProvider(String path, {int? cap}) {
  final size = cap ?? backgroundImageDecodeCap;
  return ResizeImage(
    FileImage(File(path)),
    width: size,
    height: size,
    policy: ResizeImagePolicy.fit,
  );
}

/// 背景图选择/安装失败（[message] 可直接展示给用户）。
class BackgroundImageException implements Exception {
  BackgroundImageException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 全局个性化设置控制器。
///
/// 管理：
/// - 全局种子色（影响配色方案）
/// - 外观模式（跟随系统/浅色/深色）
/// - 自定义全局背景图（开关 + 图片路径 + 透明度）
///
/// 通过 SharedPreferences 持久化，通过 ChangeNotifier 驱动 UI 重建。
class ThemeController extends ChangeNotifier {
  ThemeController() {
    _instance = this;
  }

  static ThemeController? _instance;
  static ThemeController get instance => _instance ??= ThemeController();

  // ===== SharedPreferences keys =====
  static const _seedColorKey = 'theme.seed_color';
  static const _bgEnabledKey = 'theme.bg_enabled';
  static const _bgImagePathKey = 'theme.bg_image_path';
  static const _bgOpacityKey = 'theme.bg_opacity';
  static const _bgCropKey = 'theme.bg_crop';
  static const _landscapeEnabledKey = 'theme.landscape_enabled';
  static const _homeIdentifyIconKey = 'theme.home_identify_icon';
  static const _startupPageKey = 'theme.startup_page';

  /// 「我的」页布局：`concept` = 概念版分组，`cards` = 顶部卡片。
  static const _libraryLayoutKey = 'theme.library_layout';

  /// 旧版「我的」页云盘位置开关（issue #45 留下的产物）：只用于读取存量
  /// 配置，并在写入新布局时同步一份，方便回退到旧版本后仍能读懂。
  /// true 等价于 [LibraryLayout.cards]，false 等价于 [LibraryLayout.concept]。
  static const _libraryCloudInQuickGridKey =
      'theme.library_cloud_in_quick_grid';

  /// 用户**显式**选择的车机模式（设置页开关写入；键不存在 = 用户从未选择）。
  static const _carModeEnabledKey = 'theme.car_mode_enabled';

  /// 自动判定出来的车机模式（车机检测成功后写入；用户显式选择优先）。
  ///
  /// 必须落盘：车机检测依赖 `shiyin_music/device` 通道，而该通道可能晚于
  /// Dart 入口就绪（见 [DeviceInfoService] 注释）。过去判定结果只存内存、
  /// 从不回写，于是每次冷启动都重新猜一次，猜错就把车机模式判成关闭
  /// （issue #24）。
  static const _carModeAutoKey = 'theme.car_mode_auto_resolved';
  static const _fontScaleKey = 'theme.font_scale';
  static const _themeModeKey = 'theme.mode';
  static const _carDisplayScaleKey = 'theme.car_display_scale';
  static const _carMarginTopKey = 'theme.car_margin_top';
  static const _carMarginBottomKey = 'theme.car_margin_bottom';

  /// 车机模式「隐藏系统栏」（issue #48）：把状态栏 / 导航栏整个藏起来。
  ///
  /// 后装车机的系统栏可能贴在左右侧（本例是左侧竖排按键条），而且播放页
  /// 一旦切到 edge-to-edge，主界面就会落到系统栏下面。隐藏系统栏是最直接
  /// 的回避方式；默认关闭——藏起来后部分车机要从屏幕边缘滑入才能找回
  /// Home/返回键。
  static const _carHideSystemBarKey = 'theme.car_hide_system_bar';

  /// 全局字体大小档位（1.0 标准 / 1.1 大 / 1.2 特大 / 1.3 超大）。
  ///
  /// 车机模式会再乘 [carModeFontScaleFactor]（1.12），四档在车机上分别是
  /// 1.12 / 1.232 / 1.344 / 1.456——每一档都保留，不再做任何「补档」：
  /// 低分车机的用户会觉得「大」偏大，默认必须能回到 1.12。
  static const fontScaleOptions = [1.0, 1.1, 1.2, 1.3];

  /// 车机模式下文字放大倍数（远距离观看更清晰）。
  static const double carModeFontScaleFactor = 1.12;

  /// 车机显示缩放档位（仅车机模式生效，1.0 = 标准）。
  ///
  /// 车机屏幕分辨率与 DPI 差异极大：低分屏 100% 观感偏大、高分屏偏小。
  /// 用档位而非连续滑杆，保证每一档都能做布局回归（缩放过度会让触控
  /// 目标过小或撞上网格/侧栏断点）。
  static const carDisplayScaleOptions = [0.8, 0.9, 1.0, 1.15, 1.3];

  /// 车机安全留白上限（逻辑像素）。
  ///
  /// 车机 dpr 常见 1~2，100 逻辑像素足以让出悬浮状态栏/底部悬浮条。
  static const double carMarginMax = 100;

  /// 预设种子色列表（首位即默认配色）。
  static const presetColors = <_PresetColor>[
    _PresetColor(name: '拾音金', color: Color(0xFFF6A200)),
    _PresetColor(name: '经典蓝', color: Color(0xFF1478FF)),
    _PresetColor(name: '酷狗红', color: Color(0xFFFF2D55)),
    _PresetColor(name: '清新绿', color: Color(0xFF24C768)),
    _PresetColor(name: '优雅紫', color: Color(0xFF8B5CF6)),
    _PresetColor(name: '暖阳橙', color: Color(0xFFF59E0B)),
    _PresetColor(name: '樱花粉', color: Color(0xFFEC4899)),
    _PresetColor(name: '天际青', color: Color(0xFF06B6D4)),
    _PresetColor(name: '石墨灰', color: Color(0xFF64748B)),
  ];

  /// 项目默认种子色（新 Logo 金）。
  static const defaultSeedColor = Color(0xFFF6A200);

  Color _seedColor = defaultSeedColor;
  ThemeMode _themeMode = ThemeMode.system;
  bool _backgroundEnabled = false;
  String? _backgroundImagePath;
  double _backgroundOpacity = 0.15;
  BackgroundCrop _backgroundCrop = BackgroundCrop.center;
  bool _landscapeEnabled = false;

  /// 首页识曲入口图标：默认波形（与搜索页统一），可切回品牌 Logo。
  HomeIdentifyIconStyle _homeIdentifyIconStyle = HomeIdentifyIconStyle.waveform;

  /// 启动打开页面：默认推荐，保持升级前行为（issue #45）。
  StartupPage _startupPage = StartupPage.recommended;

  /// 「我的」页布局，默认 [LibraryLayout.concept]（概念版分组）。
  LibraryLayout _libraryLayout = LibraryLayout.concept;

  /// 用户显式选择的车机模式；null 表示从未手动选择过（走自动判定）。
  bool? _carModeExplicit;

  /// 自动判定的车机模式结果；null 表示尚未成功判定过。
  bool? _carModeAutoResolved;
  double _fontScale = 1.0;
  double _carDisplayScale = 1.0;
  double _carMarginTop = 0;
  double _carMarginBottom = 0;
  bool _carHideSystemBar = false;
  // 车机检测结果缓存（设备不变，启动时检测一次）。
  bool _isAutomotiveDevice = false;

  /// 本次启动的车机检测还没问出结果（通道未就绪等），需在首帧后 / 回前台重试。
  bool _automotiveDetectionPending = false;

  /// 补判链是否正在跑（防止首帧与回前台同时触发、并发打通道）。
  bool _recheckInFlight = false;

  /// 检测所用的服务；[detectAutomotive] 注入，供 [recheckAutomotiveIfPending] 重试。
  DeviceInfoService? _deviceInfo;

  bool? _lastAppliedIsTablet;
  bool? _lastAppliedLandscapeEnabled;
  bool? _lastAppliedCarModeEnabled;

  Color get seedColor => _seedColor;

  /// 当前外观模式（跟随系统/浅色/深色）。
  ThemeMode get themeMode => _themeMode;

  /// 外观模式的中文标签（设置页选项文案）。
  String get themeModeLabel => switch (_themeMode) {
    ThemeMode.system => '跟随系统',
    ThemeMode.light => '浅色模式',
    ThemeMode.dark => '深色模式',
  };

  bool get backgroundEnabled => _backgroundEnabled;
  String? get backgroundImagePath => _backgroundImagePath;
  double get backgroundOpacity => _backgroundOpacity;

  /// 当前背景图构图（焦点 + 相对缩放），默认居中且不放大。
  ///
  /// 只存参数不存裁好的图：窗口比例变化时仍能按新比例重新框取，见
  /// [BackgroundCrop]。
  BackgroundCrop get backgroundCrop => _backgroundCrop;

  bool get landscapeEnabled => _landscapeEnabled;

  HomeIdentifyIconStyle get homeIdentifyIconStyle => _homeIdentifyIconStyle;

  StartupPage get startupPage => _startupPage;

  /// 「我的」页布局：概念版分组 / 顶部卡片。
  LibraryLayout get libraryLayout => _libraryLayout;

  /// 旧版云盘入口位置开关（兼容旧调用点）：
  /// true = 顶部卡片布局，false = 概念版分组布局。
  bool get libraryCloudInQuickGrid => _libraryLayout == LibraryLayout.cards;

  /// 车机模式开关（仅移动形态生效：桌面恒 false）。
  ///
  /// 取值顺序：用户显式选择 > 自动判定结果 > 关闭。
  ///
  /// PC 窗口恒横屏，若把移动端残留的开关值当真，全项目约 18 处
  /// `横屏 && carModeEnabled` 的车机分支会把车机/移动布局整套套到桌面
  /// （AppShell 早已桌面先行返回，页面层缺同款护栏）；与该契约收敛到
  /// 本唯一判定入口。开关 UI 本就只在移动端展示，桌面读到的必为残留值。
  bool get carModeEnabled => _rawCarModeEnabled && !isDesktopFormFactor;

  /// 未经桌面门控的原始车机模式（供旋转锁定等原生侧逻辑使用）。
  bool get _rawCarModeEnabled =>
      _carModeExplicit ?? _carModeAutoResolved ?? false;

  /// 用户是否显式选择过车机模式（设置页开关写过值）。
  ///
  /// 用于区分「用户主动关掉」与「从没选过、只是自动判定没跑出来」——
  /// 二者在 UI 上都表现为关闭，但后者需要自动补判。
  bool get hasExplicitCarModeChoice => _carModeExplicit != null;

  /// 自动判定的车机模式结果（null = 还没成功判定过）。
  bool? get resolvedCarMode => _carModeAutoResolved;

  /// 本次启动的车机检测是否仍待重试（原生通道晚于 Dart 入口就绪时会发生）。
  bool get automotiveDetectionPending => _automotiveDetectionPending;

  double get fontScale => _fontScale;
  bool get isAutomotiveDevice => _isAutomotiveDevice;

  /// 车机显示缩放（仅移动形态；桌面恒 1.0，避免移动端残留值劫持 PC 布局）。
  double get carDisplayScale => isDesktopFormFactor ? 1.0 : _carDisplayScale;

  /// 车机顶部安全留白（逻辑像素，0 = 仅依赖系统 inset）。
  double get carMarginTop => isDesktopFormFactor ? 0 : _carMarginTop;

  /// 车机底部安全留白（逻辑像素，0 = 仅依赖系统 inset）。
  double get carMarginBottom => isDesktopFormFactor ? 0 : _carMarginBottom;

  /// 车机模式是否隐藏系统栏（issue #48；桌面恒 false）。
  ///
  /// 由 SystemUiModeController 消费：开启且车机模式生效时整个 App 切到
  /// `immersiveSticky`，系统栏不再压住界面。
  bool get carHideSystemBar => isDesktopFormFactor ? false : _carHideSystemBar;

  /// 车机显示是否偏离默认值（用于设置页「恢复默认」置灰与副标题）。
  bool get hasCustomCarDisplay =>
      carDisplayScale != 1.0 ||
      carMarginTop != 0 ||
      carMarginBottom != 0 ||
      carHideSystemBar;

  /// 是否使用了非默认种子色。
  bool get hasCustomSeedColor => _seedColor != defaultSeedColor;

  /// 检测是否为 Android Automotive 车机并缓存结果。
  /// 设备类型不变，启动时调用一次即可。须在 [load] 之前调用，
  /// 以便首次安装时据检测结果决定车机模式默认值。
  ///
  /// 通道未就绪时只把 [automotiveDetectionPending] 置位，不落盘、不判死；
  /// 由 `main()` 在首帧后调用 [recheckAutomotiveIfPending] 补判。
  Future<void> detectAutomotive(DeviceInfoService deviceInfo) async {
    _deviceInfo = deviceInfo;
    final result = await deviceInfo.isAutomotive();
    _applyAutomotiveResult(result);
  }

  /// 把检测结果落到内存（null = 未知，保持待重试状态）。
  void _applyAutomotiveResult(bool? result) {
    if (result == null) {
      _automotiveDetectionPending = true;
      return;
    }
    _automotiveDetectionPending = false;
    _isAutomotiveDevice = result;
    // 用户显式选择优先：自动结果只作为「从未选择过」时的默认值。
    if (_carModeExplicit == null) {
      _carModeAutoResolved = result;
    }
  }

  /// 车机检测待重试时补判（首帧后 / 回前台调用，幂等且不会并发叠加）。
  ///
  /// **为什么用递增间隔而不是固定短重试**：原生通道就绪分两种情形——
  /// 1. 同一进程里 Activity 正常 attach：通道几百毫秒内就绪，首帧后的头两次
  ///    重试即可命中；
  /// 2. 引擎由音频服务在**没有 Activity** 的情况下先跑起来（车机开机自启、
  ///    后台续播），此时通道要等用户真正打开界面才注册，可能滞后数秒甚至
  ///    更久；而这种情形下 `resumed` 未必会再回调（引擎启动时生命周期状态
  ///    已经是 resumed，状态没变就不会通知 observer）。
  ///
  /// 所以默认按 0 / 0.4 / 0.8 / 1.6 / 3.2 / 6.4 秒递增重试，覆盖「界面晚
  /// 挂上来」的情况；一旦判定成功立即落盘并通知 UI 切换布局。
  ///
  /// [attempts] / [delay] 供单测指定固定节奏（`delay` 为间隔基数，按 2 的
  /// 幂次递增）；[delays] 显式给出时优先。
  Future<void> recheckAutomotiveIfPending({
    int attempts = 6,
    Duration delay = const Duration(milliseconds: 400),
    List<Duration>? delays,
  }) async {
    if (!_automotiveDetectionPending || _recheckInFlight) return;
    final info = _deviceInfo;
    if (info == null) return;

    final schedule =
        delays ??
        <Duration>[
          Duration.zero,
          for (var i = 1; i < attempts; i++) delay * (1 << (i - 1)),
        ];
    _recheckInFlight = true;
    try {
      for (var i = 0; i < schedule.length; i++) {
        if (!_automotiveDetectionPending) return;
        if (schedule[i] > Duration.zero) {
          await Future<void>.delayed(schedule[i]);
          if (!_automotiveDetectionPending) return;
        }
        final result = await info.isAutomotive();
        if (result == null) continue;

        final beforeAutomotive = _isAutomotiveDevice;
        final beforeMode = _rawCarModeEnabled;
        _applyAutomotiveResult(result);
        await _persistAutoCarMode(result);
        final changed =
            beforeAutomotive != _isAutomotiveDevice ||
            beforeMode != _rawCarModeEnabled;
        debugPrint(
          '[CAR] 车机检测补判成功: automotive=$result '
          'carMode=$carModeEnabled explicit=$_carModeExplicit changed=$changed',
        );
        if (changed) {
          applyOrientations(AdaptiveLayout.isTabletByPlatform());
          notifyListeners();
        }
        return;
      }
      debugPrint('[CAR] 车机检测补判失败：通道始终未就绪，本次按非车机处理');
    } finally {
      _recheckInFlight = false;
    }
  }

  /// 落盘自动判定结果（失败静默：只影响下次启动的默认值）。
  Future<void> _persistAutoCarMode(bool automotive) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_carModeAutoKey, automotive);
    } catch (_) {}
  }

  /// 加载持久化设置。
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final colorValue = prefs.getInt(_seedColorKey);
    if (colorValue != null) {
      _seedColor = Color(colorValue);
    }
    _backgroundEnabled = prefs.getBool(_bgEnabledKey) ?? false;
    final storedBgPath = prefs.getString(_bgImagePathKey);
    if (storedBgPath == null) {
      _backgroundImagePath = null;
    } else if (await File(storedBgPath).exists()) {
      _backgroundImagePath = storedBgPath;
    } else {
      // 文件已不在（被用户/系统清理、换图被中断、prefs 被并发写回旧值）：
      // 清掉脏设置，避免设置页显示「已选择背景图」却一直是破图，也避免每次
      // 启动都去解析一个不存在的文件。构图参数只服务于那张图，一起清掉。
      _backgroundImagePath = null;
      _backgroundEnabled = false;
      _backgroundCrop = BackgroundCrop.center;
      try {
        await prefs.remove(_bgImagePathKey);
        await prefs.setBool(_bgEnabledKey, false);
        await prefs.remove(_bgCropKey);
      } catch (_) {}
    }
    // 背景构图：缺省、坏 JSON、类型不符、NaN/Infinity 或越界，读取与解析
    // 全程兜底。构图只是观感，坏数据绝不能冒泡打断启动。
    try {
      _backgroundCrop = _decodeBackgroundCrop(prefs.getString(_bgCropKey));
    } catch (_) {
      // prefs 里同名键存了非 String（手改/旧版本残留）时 getString 自身会抛。
      _backgroundCrop = BackgroundCrop.center;
    }
    _landscapeEnabled = prefs.getBool(_landscapeEnabledKey) ?? false;
    try {
      _homeIdentifyIconStyle = HomeIdentifyIconStyle.fromStorageValue(
        prefs.getString(_homeIdentifyIconKey),
      );
    } catch (_) {
      // 同名键被手改成非 String 时 getString 自身会抛：回落默认，不中断恢复。
      _homeIdentifyIconStyle = HomeIdentifyIconStyle.waveform;
    }
    try {
      _startupPage = StartupPage.fromStorageValue(
        prefs.getString(_startupPageKey),
      );
    } catch (_) {
      // 同上：坏类型只丢这一项，默认打开推荐。
      _startupPage = StartupPage.recommended;
    }
    // 「我的」页布局：优先读新键；没有新键（或值非法）时迁移旧版云盘位置
    // 开关（true = 顶部卡片，false/缺省 = 概念版分组）。读盘失败一律回落
    // 默认布局，绝不中断其余设置的恢复。
    try {
      final storedLayout = LibraryLayout.tryParse(
        prefs.getString(_libraryLayoutKey),
      );
      if (storedLayout != null) {
        _libraryLayout = storedLayout;
      } else {
        var legacyInQuickGrid = false;
        try {
          legacyInQuickGrid =
              prefs.getBool(_libraryCloudInQuickGridKey) ?? false;
        } catch (_) {
          // 旧键被写成非布尔值：按未设置处理。
        }
        _libraryLayout = legacyInQuickGrid
            ? LibraryLayout.cards
            : LibraryLayout.concept;
      }
    } catch (_) {
      _libraryLayout = LibraryLayout.concept;
    }
    // 车机模式：显式选择优先，其次自动判定。
    //
    // 老键 `theme.car_mode_enabled` 存在 = 用户手动开关过，语义不变；
    // 新键 `theme.car_mode_auto_resolved` 记录自动判定结果。
    //
    // 关键修复（issue #24）：过去键不存在时直接取本次检测结果、且从不回写，
    // 而检测通道可能晚于 Dart 入口就绪（返回 false），于是车机首次安装 /
    // 清数据后被判成手机，车机模式默认关闭，每次冷启动又重新赌一次。
    // 现在：明确检测到结果就落盘；检测「没问出来」时保持未知，等补判。
    _carModeExplicit = prefs.containsKey(_carModeEnabledKey)
        ? (prefs.getBool(_carModeEnabledKey) ?? false)
        : null;
    _carModeAutoResolved = prefs.getBool(_carModeAutoKey);
    if (!_automotiveDetectionPending) {
      // 已拿到确定结果：以本次为准并落盘（设备检测结果稳定，重复写幂等）。
      final automotive = _isAutomotiveDevice;
      if (_carModeAutoResolved != automotive) {
        _carModeAutoResolved = automotive;
        try {
          await prefs.setBool(_carModeAutoKey, automotive);
        } catch (_) {}
      }
    }
    final storedFontScale = prefs.getDouble(_fontScaleKey) ?? 1.0;
    _fontScale = fontScaleOptions.contains(storedFontScale)
        ? storedFontScale
        : 1.0;
    // 车机显示微调：默认中性值（缩放 1.0 / 留白 0），老用户升级无感；
    // 手改 prefs 或旧版本残留的非法值一律回落。
    final storedCarScale = prefs.getDouble(_carDisplayScaleKey) ?? 1.0;
    _carDisplayScale = carDisplayScaleOptions.contains(storedCarScale)
        ? storedCarScale
        : 1.0;
    _carMarginTop = (prefs.getDouble(_carMarginTopKey) ?? 0.0)
        .clamp(0.0, carMarginMax)
        .toDouble();
    _carMarginBottom = (prefs.getDouble(_carMarginBottomKey) ?? 0.0)
        .clamp(0.0, carMarginMax)
        .toDouble();
    _carHideSystemBar = prefs.getBool(_carHideSystemBarKey) ?? false;
    final opacity = prefs.getDouble(_bgOpacityKey);
    if (opacity != null) {
      _backgroundOpacity = opacity.clamp(0.0, 0.8);
    }
    // 外观模式：键不存在（老用户）或存了非法值时回落跟随系统。
    final themeModeValue = prefs.getString(_themeModeKey);
    _themeMode = switch (themeModeValue) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    applyOrientations(AdaptiveLayout.isTabletByPlatform());
    notifyListeners();

    // 预缓存自定义背景图，避免页面切换时出现纯色闪烁。
    // 必须与全局背景层用同一个 provider：缓存键 = provider + 解码尺寸，
    // 这里若用裸 FileImage，预缓存的就是另一份全尺寸解码（既不命中、
    // 又多占一份内存）。
    if (_backgroundEnabled && _backgroundImagePath != null) {
      buildBackgroundImageProvider(
        _backgroundImagePath!,
      ).resolve(ImageConfiguration.empty);
    }
  }

  /// 设置全局种子色。
  Future<void> setSeedColor(Color color) async {
    if (_seedColor == color) return;
    _seedColor = color;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_seedColorKey, color.toARGB32());
    notifyListeners();
  }

  /// 设置外观模式（跟随系统/浅色/深色），持久化并通知 UI 重建。
  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeModeKey, mode.name);
    notifyListeners();
  }

  /// 开启/关闭自定义背景图。
  ///
  /// 写盘失败不回滚也不抛：开关是「本次会话先按用户选择显示」的弱设置，
  /// 强行抛异常会把清除/安装链路（它们会删旧文件）拦腰打断。
  Future<void> setBackgroundEnabled(bool enabled) async {
    if (_backgroundEnabled == enabled) return;
    _backgroundEnabled = enabled;
    await _persistBackgroundEnabled(enabled);
    notifyListeners();
  }

  /// 只落盘背景开关、不改内存、不发通知；失败（含异常）返回 false。
  Future<bool> _persistBackgroundEnabled(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setBool(_bgEnabledKey, enabled);
    } catch (_) {
      return false;
    }
  }

  /// 开启/关闭横屏模式。
  Future<void> setLandscapeEnabled(bool enabled, bool isTablet) async {
    if (_landscapeEnabled == enabled) return;
    _landscapeEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_landscapeEnabledKey, enabled);
    applyOrientations(isTablet);
    notifyListeners();
  }

  /// 设置首页识曲入口图标样式（波形 / 品牌 Logo）；同值幂等。
  Future<void> setHomeIdentifyIconStyle(HomeIdentifyIconStyle style) async {
    if (_homeIdentifyIconStyle == style) return;
    _homeIdentifyIconStyle = style;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_homeIdentifyIconKey, style.storageValue);
    } catch (_) {
      // 写盘失败不阻断本次会话生效。
    }
    notifyListeners();
  }

  /// 设置启动打开页面（issue #45）；同值幂等。
  ///
  /// 只影响下次冷启动：当前 shell 不跳页，避免设置完立刻把用户从设置页
  /// 弹回首页。
  Future<void> setStartupPage(StartupPage page) async {
    if (_startupPage == page) return;
    _startupPage = page;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_startupPageKey, page.storageValue);
    } catch (_) {
      // 写盘失败不阻断本次会话生效。
    }
    notifyListeners();
  }

  /// 设置「我的」页布局（概念版分组 / 顶部卡片）；同值幂等。
  ///
  /// 立即生效，不需要重启：通知后 MaterialApp 重建，「我的」页按新布局渲染。
  Future<void> setLibraryLayout(LibraryLayout layout) async {
    if (_libraryLayout == layout) return;
    _libraryLayout = layout;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_libraryLayoutKey, layout.storageValue);
      // 同步旧键，回退到旧版本时仍按同一套布局显示。
      await prefs.setBool(
        _libraryCloudInQuickGridKey,
        layout == LibraryLayout.cards,
      );
    } catch (_) {
      // 写盘失败不阻断本次会话生效（重启后回到默认布局）。
    }
    notifyListeners();
  }

  /// 旧版入口：按云盘是否并入快捷网格设置布局；语义与
  /// [setLibraryLayout] 一致（true = 顶部卡片，false = 概念版分组）。
  Future<void> setLibraryCloudInQuickGrid(bool enabled) =>
      setLibraryLayout(enabled ? LibraryLayout.cards : LibraryLayout.concept);

  /// 设置全局字体大小档位（仅接受 [fontScaleOptions] 中的值）。
  Future<void> setFontScale(double scale) async {
    final clamped = fontScaleOptions.contains(scale) ? scale : 1.0;
    if (_fontScale == clamped) return;
    _fontScale = clamped;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_fontScaleKey, clamped);
    notifyListeners();
  }

  /// 设置车机显示缩放档位（仅接受 [carDisplayScaleOptions] 中的值）。
  ///
  /// 档位由 [CarDisplayViewport] 消费：缩小布局视口 + 变换放大还原，
  /// 因此改变的不仅是文字，网格列数、按钮物理尺寸同步变化。
  Future<void> setCarDisplayScale(double scale) async {
    final clamped = carDisplayScaleOptions.contains(scale) ? scale : 1.0;
    if (_carDisplayScale == clamped) return;
    _carDisplayScale = clamped;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_carDisplayScaleKey, clamped);
    notifyListeners();
  }

  /// 设置车机顶部安全留白（逻辑像素，0~[carMarginMax]）。
  Future<void> setCarMarginTop(double margin) async {
    final clamped = margin.clamp(0.0, carMarginMax).toDouble();
    if (_carMarginTop == clamped) return;
    _carMarginTop = clamped;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_carMarginTopKey, clamped);
    notifyListeners();
  }

  /// 设置车机底部安全留白（逻辑像素，0~[carMarginMax]）。
  Future<void> setCarMarginBottom(double margin) async {
    final clamped = margin.clamp(0.0, carMarginMax).toDouble();
    if (_carMarginBottom == clamped) return;
    _carMarginBottom = clamped;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_carMarginBottomKey, clamped);
    notifyListeners();
  }

  /// 设置车机模式是否隐藏系统栏（issue #48）。
  ///
  /// 返回是否已成功落盘。写失败时本次会话仍按用户选择生效（同
  /// [setCarModeEnabled]），由调用方提示用户——否则「重启后自己又变回去」
  /// 又会变成一个无解谜案（issue #24）。
  Future<bool> setCarHideSystemBar(bool enabled) async {
    // 与 getter 对齐：桌面形态恒中性，不写盘（否则会出现「写得进、读不出」，
    // 「恢复默认」瓦片还一直是灰的）。
    if (isDesktopFormFactor) return true;
    if (_carHideSystemBar == enabled) return true;
    _carHideSystemBar = enabled;
    final persisted = await _persistBool(_carHideSystemBarKey, enabled);
    notifyListeners();
    return persisted;
  }

  /// 恢复车机显示默认值（缩放 1.0、上下留白 0、关闭隐藏系统栏）。
  Future<void> resetCarDisplay() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_carDisplayScaleKey);
    await prefs.remove(_carMarginTopKey);
    await prefs.remove(_carMarginBottomKey);
    await prefs.remove(_carHideSystemBarKey);
    if (_carDisplayScale == 1.0 &&
        _carMarginTop == 0.0 &&
        _carMarginBottom == 0.0 &&
        !_carHideSystemBar) {
      return;
    }
    _carDisplayScale = 1.0;
    _carMarginTop = 0;
    _carMarginBottom = 0;
    _carHideSystemBar = false;
    notifyListeners();
  }

  /// 开启/关闭车机模式：横屏时启用左侧播放面板 + 顶栏布局，并放大文字。
  /// 关闭时回到普通横屏（NavigationRail），竖屏始终不受影响。
  ///
  /// 返回是否已成功落盘。写失败时本次会话仍按用户选择生效（避免"点了没反应"），
  /// 但重启后会回退，调用方必须提示用户——此前返回值被丢弃，用户只看到
  /// "车机模式又自己变回关闭"却没有任何提示（issue #24）。
  Future<bool> setCarModeEnabled(bool enabled) async {
    final beforeMode = _rawCarModeEnabled;
    _carModeExplicit = enabled;
    var persisted = await _persistBool(_carModeEnabledKey, enabled);
    if (!persisted) {
      // 车机存储偶发繁忙（写入排队/空间紧张），重试一次通常就能过。
      persisted = await _persistBool(_carModeEnabledKey, enabled);
    }
    if (!persisted) {
      debugPrint('[CAR] 车机模式写盘失败: enabled=$enabled（本次会话生效，重启后可能回退）');
    }
    if (beforeMode != _rawCarModeEnabled) {
      applyOrientations(AdaptiveLayout.isTabletByPlatform());
      notifyListeners();
    }
    return persisted;
  }

  /// 写一个布尔设置，失败（含异常）返回 false。
  Future<bool> _persistBool(String key, bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setBool(key, value);
    } catch (_) {
      return false;
    }
  }

  /// 动态应用屏幕方向锁定/解锁。
  void applyOrientations(bool isTablet) {
    if (_lastAppliedIsTablet == isTablet &&
        _lastAppliedLandscapeEnabled == _landscapeEnabled &&
        _lastAppliedCarModeEnabled == _rawCarModeEnabled) {
      return;
    }
    _lastAppliedIsTablet = isTablet;
    _lastAppliedLandscapeEnabled = _landscapeEnabled;
    _lastAppliedCarModeEnabled = _rawCarModeEnabled;

    if (isTablet || _landscapeEnabled || _rawCarModeEnabled) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
    }
  }

  /// 设置背景图路径（null 表示清除）。
  ///
  /// 返回是否已持久化成功。平台层写失败时 [SharedPreferences] 可能只返回
  /// false 而不抛异常（同 `CacheService.write` 的处理），调用方必须据此决定
  /// 能否删除旧图：写失败还删旧文件，重启后 prefs 会回退到旧路径、文件却已
  /// 不在，背景就永久丢了。
  Future<bool> setBackgroundImagePath(String? path) async {
    final previous = _backgroundImagePath;
    _backgroundImagePath = path;
    final persisted = await _persistBackgroundImagePath(path);
    if (!persisted) {
      // 回滚内存态：不要让界面显示一个重启后会消失的状态。
      _backgroundImagePath = previous;
      notifyListeners();
      return false;
    }
    notifyListeners();
    return true;
  }

  /// 只落盘路径、不改内存、不发通知；失败（含异常）返回 false。
  Future<bool> _persistBackgroundImagePath(String? path) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return path != null
          ? await prefs.setString(_bgImagePathKey, path)
          : await prefs.remove(_bgImagePathKey);
    } catch (_) {
      return false;
    }
  }

  /// 设置背景图构图（焦点 + 相对缩放）。
  ///
  /// 返回是否已持久化成功。写失败时回滚内存并通知 UI——不能让界面显示一个
  /// 重启后又会变回旧值、用户却以为已保存的构图。输入先经过
  /// [BackgroundCrop.normalized]：即使调用方传进越界/NaN 等脏值，内存与
  /// 落盘的也永远是可直接渲染的合法参数。
  Future<bool> setBackgroundCrop(BackgroundCrop crop) async {
    final normalized = crop.normalized();
    // 打开「调整背景位置」不改就点完成：参数没变就不写盘、不通知，
    // 免得白白触发一次全局背景层重建与预缓存。
    if (normalized == _backgroundCrop) return true;
    final previous = _backgroundCrop;
    _backgroundCrop = normalized;
    final persisted = await _persistBackgroundCrop(normalized);
    if (!persisted) {
      _backgroundCrop = previous;
      notifyListeners();
      return false;
    }
    notifyListeners();
    return true;
  }

  /// 只落盘构图、不改内存、不发通知；失败（含异常）返回 false。
  Future<bool> _persistBackgroundCrop(BackgroundCrop crop) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setString(_bgCropKey, _encodeBackgroundCrop(crop));
    } catch (_) {
      return false;
    }
  }

  /// 背景构图的持久化形态：单个 JSON 字符串，一次性写入。
  ///
  /// 不拆成 fx/fy/z 三个 prefs 键：三键写入不是原子的，进程在中途被杀会留下
  /// 「新焦点配旧缩放」的半写状态，重启后构图会莫名跳一下。
  static String _encodeBackgroundCrop(BackgroundCrop crop) {
    final normalized = crop.normalized();
    return jsonEncode(<String, double>{
      'fx': normalized.focusX,
      'fy': normalized.focusY,
      'z': normalized.zoom,
    });
  }

  /// 解析 [_bgCropKey]；缺省/非法 JSON/类型不符一律回落默认构图。
  ///
  /// 越界与非有限值交给 [BackgroundCrop.normalized] 夹紧/回落，因此返回值
  /// 永远可直接用于渲染；解析失败只丢构图，绝不冒泡打断启动。
  static BackgroundCrop _decodeBackgroundCrop(String? raw) {
    if (raw == null) return BackgroundCrop.center;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return BackgroundCrop.center;
      final fx = decoded['fx'];
      final fy = decoded['fy'];
      final zoom = decoded['z'];
      if (fx is! num || fy is! num || zoom is! num) {
        return BackgroundCrop.center;
      }
      return BackgroundCrop(
        focusX: fx.toDouble(),
        focusY: fy.toDouble(),
        zoom: zoom.toDouble(),
      ).normalized();
    } catch (_) {
      return BackgroundCrop.center;
    }
  }

  /// 设置背景透明度（0.0 ~ 0.8，值越大背景越明显）。
  Future<void> setBackgroundOpacity(double opacity) async {
    _backgroundOpacity = opacity.clamp(0.0, 0.8);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_bgOpacityKey, _backgroundOpacity);
    notifyListeners();
  }

  /// 从相册选一张图，返回本地临时文件；取消选择或文件已不存在时返回 null。
  ///
  /// 与安装拆开：设置页要先进裁剪页拿到用户确认的构图，再调用
  /// [installBackgroundImage] 一步落盘；取消裁剪就什么都不写，旧背景原样
  /// 保留。只想「选完即装」的旧入口见 [pickAndSetBackgroundImage]。
  Future<File?> pickBackgroundSourceFile() async {
    // 延迟导入避免非必要平台初始化
    final ImagePicker picker = ImagePicker();
    final xFile = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 90,
    );
    if (xFile == null) return null;

    final sourceFile = File(xFile.path);
    // 选择器返回后文件可能已被系统清理/移动，交给安装层只会复制失败并弹错，
    // 与「取消选择」对用户是同一结果，这里直接归一为 null。
    if (!await sourceFile.exists()) return null;

    return sourceFile;
  }

  /// 从相册选择图片并复制到应用永久目录（保持「选完即装、默认构图」语义）。
  ///
  /// 返回是否成功设置。
  Future<bool> pickAndSetBackgroundImage() async {
    final sourceFile = await pickBackgroundSourceFile();
    if (sourceFile == null) return false;

    return installBackgroundImage(sourceFile);
  }

  /// 把 [source] 安装为当前背景图：复制进应用文档目录、验证可解码、写入设置。
  ///
  /// 设置页「选图 → 裁剪 → 安装」在拿到用户确认的构图后调用这里；
  /// [targetDir] 仅测试用（传临时目录可绕开 path_provider 平台通道），
  /// [crop] 是新图的初始构图。
  /// 返回是否成功设置；失败时抛 [BackgroundImageException] 且旧背景原样保留。
  Future<bool> installBackgroundImage(
    File source, {
    Directory? targetDir,
    BackgroundCrop crop = BackgroundCrop.center,
  }) async {
    // 复制到应用文档目录，避免临时文件被系统清理
    final docsDir = targetDir ?? await getApplicationDocumentsDirectory();
    final permanentPath = await saveBackgroundImageCopy(source, docsDir);
    final previousPath = _backgroundImagePath;
    final previousCrop = _backgroundCrop;
    final normalizedCrop = crop.normalized();

    // 先确认能解码再上位：Windows 选择器允许 tif/tiff 等 Flutter 解不了的
    // 格式，损坏文件也会走到这里；直接提交会「提示设置成功但界面一片空白」，
    // 而旧图此时已经被删。探测用的就是背景层同一个 provider，解码结果进
    // 缓存，真正显示时不再重复解码。
    try {
      await _probeDecodable(permanentPath);
    } catch (_) {
      await deleteBackgroundImageFile(permanentPath);
      throw BackgroundImageException('这张图片无法解码，请换一张');
    }

    // 图与构图必须成对生效，所以先全部落盘再一次性切内存/通知：
    // - 不会出现「新图先按上一张图的构图闪一帧」；
    // - 两次写之间被杀最坏是「旧图 + 新构图」，图片本身不会丢；
    // - 任一写失败都回滚已写的键并删掉新副本，旧图与旧设置保持原样，
    //   同时把失败抛给调用方，绝不出现「提示设置成功但构图是错的」。
    if (!await _persistBackgroundCrop(normalizedCrop)) {
      await deleteBackgroundImageFile(permanentPath);
      throw BackgroundImageException('背景图保存失败，请重试');
    }
    if (!await _persistBackgroundImagePath(permanentPath)) {
      // 回滚已写入的构图键。回滚本身也可能失败（prefs 整体不可用）：
      // 那只能接受「旧图 + 新构图」并在日志里留下证据，不能假装成功。
      if (!await _persistBackgroundCrop(previousCrop)) {
        debugPrint('[时音][背景] 构图回滚失败，重启后旧图可能沿用新构图');
      }
      await deleteBackgroundImageFile(permanentPath);
      throw BackgroundImageException('背景图保存失败，请重试');
    }

    _backgroundImagePath = permanentPath;
    _backgroundCrop = normalizedCrop;
    if (!_backgroundEnabled) {
      _backgroundEnabled = true;
      // 开关写失败不影响本次安装：图与构图已经可用，重启后只是回到关闭态。
      await _persistBackgroundEnabled(true);
    }
    notifyListeners();

    // 新图已经上位后再清旧文件：顺序反过来，切换瞬间背景层会读到已被删除
    // 的文件，界面先闪一下空白再出新图。
    if (previousPath != null && previousPath != permanentPath) {
      await deleteBackgroundImageFile(previousPath);
    }
    return true;
  }

  /// 试解码一次，确认图片格式与内容可用（TIFF 等不支持格式、损坏文件会被拦下）。
  ///
  /// 解码与背景层共用同一 provider，因此这次解码结果会被图像缓存复用。
  static Future<void> _probeDecodable(String path) async {
    final stream = buildBackgroundImageProvider(
      path,
    ).resolve(ImageConfiguration.empty);
    final completer = Completer<void>();
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        // 监听器拿到的是 clone，探测结束必须自己释放，否则每装一张图就多
        // 持有一个全尺寸解码句柄，要等 GC/finalizer 才回收（大图几十 MB）。
        info.dispose();
        if (!completer.isCompleted) completer.complete();
      },
      onError: (Object error, StackTrace? stackTrace) {
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      },
    );
    stream.addListener(listener);
    try {
      // 超大图在低端设备上解码也要几百毫秒，给足余量；超时按失败处理。
      await completer.future.timeout(const Duration(seconds: 8));
    } finally {
      stream.removeListener(listener);
    }
  }

  /// 把背景图复制到 [dir]，返回一个**每次都不相同**的新路径。
  ///
  /// 文件名必须带唯一后缀：Flutter 的 ImageCache 以「provider（文件路径）
  /// + 解码尺寸」为键。此前固定写 `bg_custom.jpg`，换图（甚至清除后重新
  /// 选择）路径没变，缓存直接命中上一张的解码结果，界面继续显示旧背景
  /// （issue #13 第 2 点）。时间戳 + 进程内自增序号保证连续选择也不撞名。
  @visibleForTesting
  static Future<String> saveBackgroundImageCopy(
    File source,
    Directory dir,
  ) async {
    final ext = _backgroundImageExtension(source.path);
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final target = File(
      '${dir.path}/bg_custom_${stamp}_${_bgImageNameSeq++}$ext',
    );
    await source.copy(target.path);
    return target.path;
  }

  /// 删除背景图文件，并清掉它留在 [ImageCache] 里的解码结果。
  ///
  /// 文件可能已被系统/用户删掉，删除失败一律静默；缓存也要清，否则换图后
  /// 旧位图会继续占内存直到被容量策略淘汰。同一张图可能按三种上限各存过一
  /// 份：主背景（桌面/移动两档，取当前形态）与设置页缩略图，逐个键逐出；
  /// 没出现过的键是幂等空操作。裸 [FileImage] 那层当前渲染已不再使用，
  /// 一并逐出作为历史键兜底。
  @visibleForTesting
  static Future<void> deleteBackgroundImageFile(String? path) async {
    if (path == null) return;
    final file = File(path);
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
    for (final cap in <int>{
      backgroundImageDecodeCapDesktop,
      backgroundImageDecodeCapMobile,
      backgroundPreviewDecodeCap,
    }) {
      await buildBackgroundImageProvider(path, cap: cap).evict();
    }
    await FileImage(file).evict();
  }

  /// 进程内自增序号，配合时间戳保证背景图文件名唯一。
  static int _bgImageNameSeq = 0;

  /// 安全扩展名：只接受 `.jpg` 这类形态，其余回落 `.jpg`。
  static final RegExp _safeImageExtPattern = RegExp(r'^\.[A-Za-z0-9]{1,5}$');

  /// 从源路径取扩展名（小写）；路径里没有或形态异常时回落 `.jpg`。
  static String _backgroundImageExtension(String sourcePath) {
    final dot = sourcePath.lastIndexOf('.');
    if (dot <= 0 || dot == sourcePath.length - 1) return '.jpg';
    final ext = sourcePath.substring(dot);
    return _safeImageExtPattern.hasMatch(ext) ? ext.toLowerCase() : '.jpg';
  }

  /// 清除自定义背景图。
  ///
  /// 返回是否已真正清除（路径持久化成功）。false 时开关、文件、构图全部保持
  /// 原样，调用方应提示失败让用户重试——不能出现「提示已移除、重启又回来」，
  /// 也不能出现「路径还在但开关被关、构图被清」的半状态。
  Future<bool> clearBackgroundImage() async {
    final path = _backgroundImagePath;
    // 先关掉背景层再删文件：反过来背景层会短暂读到不存在的文件。
    final cleared = await setBackgroundImagePath(null);
    // 路径没清掉就什么都不动：文件与构图仍被这次开机后的 prefs 指向，删了
    // 就会变成破图；开关也不能先关，否则重启后「图还在、背景却没了」。
    if (!cleared) return false;

    await setBackgroundEnabled(false);
    // 持久化失败时保留文件：宁可下次启动「背景又回来了」，也不能留下一个
    // 指向已删除文件的设置（设置页会变成破图）。
    await deleteBackgroundImageFile(path);
    // 构图只服务于那张图：清除后回默认，否则下次装图（或重新开启开关）会先
    // 闪一下上次的构图。键删除是 best-effort：清除本身已经完成，prefs 里
    // 残留一个没人指向的构图参数不值得把操作报成失败。
    if (_backgroundCrop != BackgroundCrop.center) {
      _backgroundCrop = BackgroundCrop.center;
      notifyListeners();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_bgCropKey);
    } catch (_) {}
    return true;
  }
}

/// 预设颜色项。
class _PresetColor {
  const _PresetColor({required this.name, required this.color});

  final String name;
  final Color color;
}
