import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../widgets/marquee_text.dart' show MarqueeText;
import 'landscape_player.dart' show LandscapeHeader, LandscapeLyricPanel;
import 'lyric_offset_sheet.dart';
import 'lyric_toggle_controller.dart';
import 'player_controls.dart';
import 'square_cover_art.dart';

/// 车机「沉浸」播放页（issue #42 第三条：照 md3Music 的全屏样式）。
///
/// 与分栏版式的差别都在这层壳上：
/// - 顶栏只剩返回 + 音质胶囊 + 更多，歌名不在顶部重复出现；
/// - 歌名/歌手·专辑压到大封面下方，左对齐；
/// - 歌词独占右栏，进度与控制在右栏底部连成一条（md3Music 的排布）；
/// - 背景沿用播放页原来的全屏模糊封面（[ArtworkBackground]），这里不再铺底。
///
/// 与分栏版式共用：译/音开关（[LyricToggleController]，同一份持久化键）、
/// 歌词面板（[LandscapeLyricPanel]，含灵动样式与歌词样式设置）、进度与
/// 控制（Progress / Controls，车机尺寸在后者内部判定）。
class ImmersiveCarPlayerContent extends StatefulWidget {
  const ImmersiveCarPlayerContent({
    super.key,
    required this.player,
    required this.auth,
    required this.song,
    required this.onClose,
    required this.onQueue,
    required this.onArtistTap,
  });

  final PlayerController player;
  final AuthController auth;
  final Song song;
  final VoidCallback onClose;
  final VoidCallback onQueue;
  final ValueChanged<Song> onArtistTap;

  @override
  State<ImmersiveCarPlayerContent> createState() =>
      _ImmersiveCarPlayerContentState();
}

class _ImmersiveCarPlayerContentState extends State<ImmersiveCarPlayerContent> {
  final _toggles = LyricToggleController();

  @override
  void initState() {
    super.initState();
    unawaited(_toggles.load());
  }

  @override
  void dispose() {
    _toggles.dispose();
    super.dispose();
  }

  /// 长按/右键歌词打开「歌词进度」锚定面板（与分栏版式同一弹层）。
  void _openLyricOffsetMenu(Offset anchor) {
    unawaited(
      showLyricOffsetMenu(context, player: widget.player, anchor: anchor),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final lyrics = player.lyrics;
    final hasTranslation = lyrics.any((l) => l.translation?.isNotEmpty == true);
    final hasRomanization = lyrics.any(
      (l) => l.romanization?.isNotEmpty == true,
    );

    return AnimatedBuilder(
      animation: _toggles,
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxHeight < 350;
          return Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? 14 : 22,
              compact ? 4 : 10,
              compact ? 16 : 26,
              compact ? 10 : 24,
            ),
            child: Column(
              children: [
                LandscapeHeader(
                  player: player,
                  auth: widget.auth,
                  song: widget.song,
                  onClose: widget.onClose,
                  compact: compact,
                  onArtistTap: widget.onArtistTap,
                  // 沉浸版式：歌名压在封面下方，顶部只留返回 / 音质 / 更多。
                  showTitle: false,
                  showQualityPill: true,
                  showTranslation: _toggles.showTranslation,
                  showRomanization: _toggles.showRomanization,
                  hasTranslation: hasTranslation,
                  hasRomanization: hasRomanization,
                  onToggleTranslation: _toggles.setShowTranslation,
                  onToggleRomanization: _toggles.setShowRomanization,
                ),
                SizedBox(height: compact ? 4 : 10),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 左：大封面 + 歌名/歌手·专辑（md3Music 的压字位置）
                      Expanded(
                        flex: 10,
                        child: _ImmersiveCoverBlock(
                          song: widget.song,
                          compact: compact,
                          onSwipedNext: player.next,
                          onSwipedPrevious: player.previous,
                          onArtistTap: () => widget.onArtistTap(widget.song),
                        ),
                      ),
                      SizedBox(width: compact ? 16 : 30),
                      // 右：歌词 + 进度 + 控制
                      Expanded(
                        flex: 11,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: LandscapeLyricPanel(
                                player: player,
                                songHash: widget.song.hash,
                                lyrics: lyrics,
                                compact: compact,
                                showTranslation: _toggles.showTranslation,
                                showRomanization: _toggles.showRomanization,
                                onOpenLyricOffset: _openLyricOffsetMenu,
                              ),
                            ),
                            SizedBox(height: compact ? 2 : 6),
                            Progress(player: player, bright: true, compact: true),
                            SizedBox(height: compact ? 0 : 2),
                            Controls(
                              player: player,
                              bright: true,
                              onQueue: widget.onQueue,
                              compactOverride: true,
                              denseOverride: compact,
                              likeAuth: widget.auth,
                              likeSong: widget.song,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 沉浸版式左栏：方形大封面 + 左下歌名/歌手·专辑，支持左右滑动切歌。
class _ImmersiveCoverBlock extends StatelessWidget {
  const _ImmersiveCoverBlock({
    required this.song,
    required this.compact,
    required this.onSwipedNext,
    required this.onSwipedPrevious,
    required this.onArtistTap,
  });

  final Song song;
  final bool compact;
  final VoidCallback onSwipedNext;
  final VoidCallback onSwipedPrevious;
  final VoidCallback onArtistTap;

  @override
  Widget build(BuildContext context) {
    final album = song.albumName?.trim();
    final subtitle = (album == null || album.isEmpty)
        ? song.artist
        : '${song.artist} · $album';

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // 与分栏版式一致：封面横向滑动切歌（车机触屏肌肉记忆）。
      onHorizontalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0.0;
        if (velocity < -200) {
          onSwipedNext();
        } else if (velocity > 200) {
          onSwipedPrevious();
        }
      },
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final available = math.min(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                // 上限 600 = 播放页大图 2x/600 解码档，再大只会把位图拉糊。
                // 系数 .86：封面占左栏约八成高，剩下的留白给歌名/歌手，
                // 否则 1280x720 上封面会把文字挤到贴底（对照 md3Music 截
                // 图，封面下方还有一截留白）。
                final side = (available * (compact ? .92 : .86))
                    .clamp(120.0, 600.0)
                    .toDouble();
                return Align(
                  alignment: Alignment.centerLeft,
                  child: SquareCoverArt(
                    coverUrl: song.coverUrl,
                    side: side,
                    // 压在模糊封面上，投影要重一点才压得住。
                    shadowAlpha: .42,
                  ),
                );
              },
            ),
          ),
          SizedBox(height: compact ? 8 : 18),
          MarqueeText.text(
            song.title,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              color: Colors.white,
              fontSize: compact ? 20 : 30,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.4,
            ),
          ),
          SizedBox(height: compact ? 2 : 6),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onArtistTap,
            child: Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Colors.white.withValues(alpha: .70),
                fontSize: compact ? 12 : 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}


