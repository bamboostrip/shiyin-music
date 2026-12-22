import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../services/music_api.dart';
import '../settings/playback_settings_section.dart';
import '../widgets/audio_quality_sheet.dart';

/// 「播放设置」二级页。
///
/// 主设置页只保留入口，本页承载音质/音效、播放行为、后台与网络、
/// 内容与数据四组选项；歌词相关设置已独立到设置一级入口「歌词设置」
/// （issue #51）。设置页主体保持单列滚动，桌面端加最大宽度避免卡片
/// 横跨整个窗口。
class PlaybackSettingsPage extends StatelessWidget {
  const PlaybackSettingsPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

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
                onSelectDefaultAudioQuality: () =>
                    _selectDefaultAudioQuality(context),
              ),
            ],
          );
        },
      ),
    );
  }
}
