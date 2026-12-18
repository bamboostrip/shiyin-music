import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../../widgets/folia_lyrics/folia_lyrics_view.dart';

/// 把 [PlayerController] 接到纯绘制的 [FoliaLyricsView]（issue #50）。
///
/// 只负责进度桥接与跳播回调：
/// - 同时监听 player（暂停调偏移等通知）与 positionListenable（约 200ms
///   高频进度）；
/// - 使用 `lyricPosition`，与标准/灵动/景深/车机歌词共用同一份平滑与偏移；
/// - 页面是否可见由外层传入，FoliaLyricsView 自己决定是否订阅共享帧驱动。
class ShiyinFoliaLyrics extends StatelessWidget {
  const ShiyinFoliaLyrics({
    super.key,
    required this.player,
    required this.songHash,
    required this.lyrics,
    required this.showTranslation,
    required this.showRomanization,
    required this.lyricScale,
    required this.isPageVisible,
    this.onLongPressLine,
  });

  final PlayerController player;
  final String songHash;
  final List<LyricLine> lyrics;
  final bool showTranslation;
  final bool showRomanization;
  final double lyricScale;
  final bool isPageVisible;
  final VoidCallback? onLongPressLine;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([player, player.positionListenable]),
      builder: (context, _) {
        return FoliaLyricsView(
          lines: lyrics,
          currentPosition: player.lyricPosition,
          isPlaying: player.isPlaying,
          isPageVisible: isPageVisible,
          lyricScale: lyricScale,
          paletteSeed: songHash,
          showTranslation: showTranslation,
          showRomanization: showRomanization,
          onSeek: (position) => unawaited(player.seekToAndPlay(position)),
          onLongPress: onLongPressLine,
        );
      },
    );
  }
}
