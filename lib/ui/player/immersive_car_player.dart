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
  });

  final PlayerController player;
  final AuthController auth;
  final Song song;
  final VoidCallback onClose;
  final VoidCallback onQueue;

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
                  // 左栏宽度跟着封面走，不用固定 flex：1280/1920 这类超宽车机上
                  // 封面受高度限制（宽高比 1:1），固定 10:11 会在封面右侧留下
                  // 一大片空白（1920x720 实测空 365dp），歌词却被挤在右半屏。
                  child: LayoutBuilder(
                    builder: (context, rowConstraints) {
                      final coverSide = immersiveCoverSide(
                        availableWidth: rowConstraints.maxWidth,
                        availableHeight: rowConstraints.maxHeight,
                        compact: compact,
                      );
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 左：大封面 + 歌名/歌手·专辑（md3Music 的压字位置）
                          SizedBox(
                            width: coverSide,
                            child: _ImmersiveCoverBlock(
                              song: widget.song,
                              maxSide: coverSide,
                              compact: compact,
                              onSwipedNext: player.next,
                              onSwipedPrevious: player.previous,
                            ),
                          ),
                          SizedBox(width: compact ? 16 : 30),
                          // 右：歌词 + 进度 + 控制
                          Expanded(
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
                                Progress(
                                  player: player,
                                  bright: true,
                                  compact: true,
                                ),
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
                      );
                    },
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

/// 沉浸版式左栏宽度（= 封面边长，issue #42）。
///
/// 三条约束取最小：
/// - 跟随高度：封面是 1:1 方图，高度定死边长（非紧凑 .86、紧凑 .92）；
/// - 让出歌词：宽屏上最多占可用宽度的 46%，右栏永远拿到剩下的；
/// - 解码档：上限 600（与播放页大图 2x/600 对齐，再大只会把位图拉糊）。
///
/// 抽成纯函数便于单测：这里错了就是「封面旁边一大片空白」或「歌词被压没」，
/// 1280x720 肉眼看不出问题，1920x720 却能空出 365dp。
double immersiveCoverSide({
  required double availableWidth,
  required double availableHeight,
  required bool compact,
}) {
  final heightBound = availableHeight * (compact ? .92 : .86);
  final widthBound = availableWidth * .46;
  return math
      .min(math.min(heightBound, widthBound), 600.0)
      .clamp(120.0, 600.0)
      .toDouble();
}
/// 沉浸版式左栏：方形大封面 + 左下歌名/歌手·专辑，支持左右滑动切歌。
class _ImmersiveCoverBlock extends StatelessWidget {
  const _ImmersiveCoverBlock({
    required this.song,
    required this.maxSide,
    required this.compact,
    required this.onSwipedNext,
    required this.onSwipedPrevious,
  });

  final Song song;

  /// 封面边长上限（= 左栏宽度，由 [immersiveCoverSide] 算出）。
  final double maxSide;
  final bool compact;
  final VoidCallback onSwipedNext;
  final VoidCallback onSwipedPrevious;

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
                // 大字号（系统 2.0 倍）时文字块会长高，这里是最后一道退让：
                // 封面按实际剩余高度再收一次，绝不把歌名挤出屏幕。
                final available = math.min(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                final side = math.min(available, maxSide);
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
          // 纯展示，不做点击：车机的歌曲/歌手详情页是桌面版式，
          // 分栏版式同样只显示不跳转（见 LandscapeHeader 同一取舍）。
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Colors.white.withValues(alpha: .70),
              fontSize: compact ? 12 : 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
