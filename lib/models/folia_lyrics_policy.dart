import 'package:flutter/foundation.dart' show TargetPlatform;

import 'lyric_motion_style.dart';

/// Folia 歌词特效的可用性判定（issue #50）。
///
/// 这是纯函数，便于对平台/车机/布局的组合做穷举单测。运行时设备字段由
/// `ui/player/folia_lyrics_availability.dart` 注入。
///
/// 首版只开放给 Android 非车机：桌面与车机继续沿用既有歌词渲染器。
bool supportsFoliaLyrics({
  required TargetPlatform targetPlatform,
  required bool isDesktopLayout,
  required bool carModeEnabled,
  required bool isAutomotiveDevice,
}) {
  return targetPlatform == TargetPlatform.android &&
      !isDesktopLayout &&
      !carModeEnabled &&
      !isAutomotiveDevice;
}

/// 当前环境实际应使用的歌词动效。
///
/// 只有 Folia 会在不可用环境回退到标准样式；其余样式保持原行为，避免
/// 影响已有的灵动/景深与车机、PC 分栏。这里只做展示层回退，不改
/// `PlayerController.lyricMotionStyle`，因此临时开启车机模式不会覆盖用户
/// 在手机上保存的选择。
LyricMotionStyle resolveLyricMotionStyle({
  required LyricMotionStyle requested,
  required TargetPlatform targetPlatform,
  required bool isDesktopLayout,
  required bool carModeEnabled,
  required bool isAutomotiveDevice,
}) {
  if (requested != LyricMotionStyle.folia) return requested;
  return supportsFoliaLyrics(
        targetPlatform: targetPlatform,
        isDesktopLayout: isDesktopLayout,
        carModeEnabled: carModeEnabled,
        isAutomotiveDevice: isAutomotiveDevice,
      )
      ? LyricMotionStyle.folia
      : LyricMotionStyle.standard;
}
