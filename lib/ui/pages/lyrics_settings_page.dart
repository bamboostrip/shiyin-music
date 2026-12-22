import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../settings/lyrics_settings_section.dart';
import '../widgets/lyric_motion_style_sheet.dart';
import '../widgets/lyric_style_sheet.dart';

/// 「歌词设置」二级页（设置一级入口「歌词设置」）。
///
/// issue #51：歌词相关设置原散落在「播放设置 → 歌词与设备」与
/// 「外观与个性化」，用户找不到也不成体系；现统一收敛到本页，
/// 承载歌词动效 / 样式 / 偏移与桌面、蓝牙、状态栏歌词设备开关。
class LyricsSettingsPage extends StatelessWidget {
  const LyricsSettingsPage({
    super.key,
    required this.player,
    required this.showLyricPageSkipButtons,
  });

  final PlayerController player;

  /// 由入口页按形态/车机模式计算后传入，见 [LyricsSettingsSection]。
  final bool showLyricPageSkipButtons;

  Future<void> _selectLyricMotionStyle(BuildContext context) async {
    final style = await showLyricMotionStyleSheet(
      context: context,
      selected: player.lyricMotionStyle,
    );
    if (style == null) return;
    await player.setLyricMotionStyle(style);
  }

  Future<void> _selectLyricStyle(BuildContext context) async {
    final appearance = await showLyricStyleSheet(
      context: context,
      selected: player.lyricAppearance,
    );
    if (appearance == null) return;
    await player.setLyricAppearance(appearance);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('歌词设置')),
      body: AnimatedBuilder(
        animation: player,
        builder: (context, _) {
          // 底部留白之外再给系统导航栏让位（窗口在系统栏下面时，issue #48）。
          return ListView(
            padding: EdgeInsets.fromLTRB(
              18,
              10,
              18,
              32 + MediaQuery.paddingOf(context).bottom,
            ),
            children: [
              LyricsSettingsSection(
                player: player,
                showLyricPageSkipButtons: showLyricPageSkipButtons,
                onSelectLyricMotionStyle: () =>
                    _selectLyricMotionStyle(context),
                onSelectLyricStyle: () => _selectLyricStyle(context),
              ),
            ],
          );
        },
      ),
    );
  }
}
