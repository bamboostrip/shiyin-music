import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../services/music_api.dart';
import '../player/folia_lyrics_availability.dart';
import '../settings/playback_settings_section.dart';
import '../widgets/audio_quality_sheet.dart';
import '../widgets/lyric_motion_style_sheet.dart';
import '../widgets/lyric_style_sheet.dart';

/// 「播放设置」二级页。
///
/// 主设置页只保留入口，本页承载音质/音效、播放行为、后台与网络、歌词与设备、
/// 内容与数据五组选项。设置页主体保持单列滚动，桌面端加最大宽度避免卡片
/// 横跨整个窗口。
class PlaybackSettingsPage extends StatelessWidget {
  const PlaybackSettingsPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.showLyricPageSkipButtons,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 由入口页按形态/车机模式计算后传入，见 [PlaybackSettingsSection]。
  final bool showLyricPageSkipButtons;

  Future<void> _selectDefaultAudioQuality(BuildContext context) async {
    final quality = await showAudioQualitySheet(
      context: context,
      selected: player.audioQuality,
      title: '默认音质',
      subtitle: '新播放的歌曲会使用这个音质',
    );
    if (quality == null) return;
    await player.setAudioQuality(quality);
  }

  Future<void> _selectLyricMotionStyle(BuildContext context) async {
    final style = await showLyricMotionStyleSheet(
      context: context,
      selected: effectiveLyricMotionStyle(player.lyricMotionStyle),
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
      appBar: AppBar(title: const Text('播放设置')),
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
              PlaybackSettingsSection(
                api: api,
                auth: auth,
                player: player,
                showLyricPageSkipButtons: showLyricPageSkipButtons,
                onSelectDefaultAudioQuality: () =>
                    _selectDefaultAudioQuality(context),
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
