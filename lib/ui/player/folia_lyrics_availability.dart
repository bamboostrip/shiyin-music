import 'package:flutter/foundation.dart' show defaultTargetPlatform;

import '../../controllers/theme_controller.dart';
import '../../models/folia_lyrics_policy.dart';
import '../../models/lyric_motion_style.dart';
import '../form_factor.dart';

/// 当前设备是否允许展示 Folia 歌词特效。
///
/// Android 手机、平板与车机的 `isDesktopFormFactor` 都是 false，所以不能
/// 只看平台。这里同时消费既有车机判定：
/// - 手动开启车机模式（任意方向都保守禁用）；
/// - 原生识别的 Android Automotive 设备；
/// - 桌面形态及其他移动平台。
bool get isFoliaLyricsAvailable {
  final theme = ThemeController.instance;
  return supportsFoliaLyrics(
    targetPlatform: defaultTargetPlatform,
    isDesktopLayout: isDesktopFormFactor,
    carModeEnabled: theme.carModeEnabled,
    isAutomotiveDevice: theme.isAutomotiveDevice,
  );
}

/// 当前环境实际生效的歌词动效样式（Folia 不可用时回退标准样式）。
LyricMotionStyle effectiveLyricMotionStyle(LyricMotionStyle requested) {
  final theme = ThemeController.instance;
  return resolveLyricMotionStyle(
    requested: requested,
    targetPlatform: defaultTargetPlatform,
    isDesktopLayout: isDesktopFormFactor,
    carModeEnabled: theme.carModeEnabled,
    isAutomotiveDevice: theme.isAutomotiveDevice,
  );
}
