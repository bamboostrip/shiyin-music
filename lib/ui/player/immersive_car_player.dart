import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../widgets/marquee_text.dart' show MarqueeText;
import '../widgets/queue_sheet.dart' show QueueTile;
import 'landscape_player.dart' show LandscapeHeader, LandscapeLyricPanel;
import 'lyric_offset_sheet.dart';
import 'lyric_toggle_controller.dart';
import 'player_controls.dart';
import 'song_tap_handler.dart' show isSameSong;
import 'square_cover_art.dart';

/// 车机「沉浸」播放页（issue #42 第三条：照 md3Music 的全屏样式）。
///
/// 与分栏版式的差别都在这层壳上：
/// - 顶栏只剩返回 + 音质胶囊 + 更多，歌名不在顶部重复出现；
/// - 左栏是一张完整播放卡：方形封面 + 歌名/歌手·专辑 + 进度 + 控制，
///   自上而下排开（issue #42 复核：控制不再横在右栏底部，封面也不再
///   吃掉大半屏高）；
/// - 歌词独占右栏整列；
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

  /// Zen 沉浸模式：长按封面收起顶栏与左栏 chrome，只留封面 + 歌词。
  /// 车机行驶中想少点视觉噪声时用，再长按一次恢复。
  bool _zenMode = false;

  void _toggleZen() => setState(() => _zenMode = !_zenMode);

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
                // Zen 下顶栏折成 0 高：AnimatedSize 让封面在折叠过程中平滑长高。
                AnimatedSize(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: _zenMode
                      ? const SizedBox(width: double.infinity)
                      : Column(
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
                              onToggleRomanization:
                                  _toggles.setShowRomanization,
                            ),
                            SizedBox(height: compact ? 4 : 10),
                          ],
                        ),
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, rowConstraints) {
                      // 左栏固定占 46%（封顶 640）：里面的封面自己让位给
                      // 歌名/进度/控制，右栏歌词始终拿到过半宽度。
                      final leftWidth = immersiveLeftColumnWidth(
                        availableWidth: rowConstraints.maxWidth,
                      );
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 左：完整播放卡（封面 + 歌名 + 进度 + 控制）
                          SizedBox(
                            width: leftWidth,
                            child: _ImmersivePlayerColumn(
                              song: widget.song,
                              player: player,
                              auth: widget.auth,
                              compact: compact,
                              zenMode: _zenMode,
                              onToggleZen: _toggleZen,
                              onQueue: widget.onQueue,
                              onSwipedNext: player.next,
                              onSwipedPrevious: player.previous,
                            ),
                          ),
                          SizedBox(width: compact ? 16 : 30),
                          // 右：歌词 / 播放队列 两页（页签在底部，参考
                          // md3Music 的右栏结构；两页保活，切回来不丢滚动位置）
                          Expanded(
                            child: _ImmersiveRightPane(
                              player: player,
                              songHash: widget.song.hash,
                              lyrics: lyrics,
                              compact: compact,
                              showTranslation: _toggles.showTranslation,
                              showRomanization: _toggles.showRomanization,
                              onOpenLyricOffset: _openLyricOffsetMenu,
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

/// 沉浸版式左栏宽度（播放卡：封面 + 歌名 + 进度 + 控制，issue #42 复核）。
///
/// 取可用宽度的 46%，超宽车机封顶 640：
/// - 46% 与参考版式一致，右栏歌词始终拿到过半宽度；
/// - 640 上限足够放下车机尺寸的控制行（含收藏时约 528dp），再宽只会把
///   封面推到 600 解码档之外白占地方。
///
/// 封面边长不再由它决定：左栏里扣掉文字/进度/控制后，剩余宽高取小即封面。
/// 抽成纯函数便于单测（1280x720 肉眼难看出问题，比例错了就是歌词被挤没）。
double immersiveLeftColumnWidth({required double availableWidth}) =>
    math.min(availableWidth * .46, 640.0);

/// 沉浸版式左栏播放卡：方形封面 + 居中歌名/歌手·专辑 + 进度 + 控制。
///
/// 封面放在 Expanded 里，自动让位给下方固定高度的进度/控制区（issue #42
/// 复核：原先把进度/控制横在右栏底部，封面能长到行高的 83%，头重脚轻）。
class _ImmersivePlayerColumn extends StatelessWidget {
  const _ImmersivePlayerColumn({
    required this.song,
    required this.player,
    required this.auth,
    required this.compact,
    required this.zenMode,
    required this.onToggleZen,
    required this.onQueue,
    required this.onSwipedNext,
    required this.onSwipedPrevious,
  });

  final Song song;
  final PlayerController player;
  final AuthController auth;
  final bool compact;

  /// Zen 沉浸模式：只留封面，歌名/进度/控制折叠为 0。
  final bool zenMode;
  final VoidCallback onToggleZen;
  final VoidCallback onQueue;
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
      // Zen 沉浸：长按封面收起/恢复 chrome（再长按一次退出）。
      onLongPress: onToggleZen,
      // 与分栏版式一致：封面横向滑动切歌（车机触屏肌肉记忆）。
      onHorizontalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0.0;
        if (velocity < -200) {
          onSwipedNext();
        } else if (velocity > 200) {
          onSwipedPrevious();
        }
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 高度紧张时（矮窗口，或大字号把行高吃掉）再收一档：控制行用
          // dense、间距压紧，保证进度/控制不被封面挤出去。只看屏幕高度
          // 不够——640x360 在系统字号 2.0 下仍会溢出。
          final tight = compact || constraints.maxHeight < 360;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, coverConstraints) {
                    // 封面吃剩余空间里较小的边（1:1），上限 600 = 播放页
                    // 大图的 2x/600 解码档；大字号时文字块长高，这里自然
                    // 让位，绝不把进度/控制挤出屏幕。
                    final side = math.min(
                      math.min(
                        coverConstraints.maxWidth,
                        coverConstraints.maxHeight,
                      ),
                      600.0,
                    );
                    return Center(
                      // 暂停时轻收一档（md3Music 同款节奏）：车机远看也能
                      // 感知播放态，但不至于像手机播放页缩得那么多。
                      child: AnimatedScale(
                        scale: player.isPlaying ? 1.0 : .92,
                        duration: const Duration(milliseconds: 400),
                        curve: Curves.easeOutBack,
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 320),
                          switchInCurve: Curves.easeOut,
                          switchOutCurve: Curves.easeIn,
                          child: KeyedSubtree(
                            key: ValueKey('cover-${song.hash}'),
                            child: SquareCoverArt(
                              coverUrl: song.coverUrl,
                              side: side,
                              // 压在模糊封面上，投影要重一点才压得住。
                              shadowAlpha: .42,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              // Zen 下整块 chrome 折成 0 高：封面在 AnimatedSize 的折叠
              // 过程中平滑吃满左栏，而不是先跳一下再长。
              AnimatedSize(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                alignment: Alignment.bottomCenter,
                child: zenMode
                    ? const SizedBox(width: double.infinity)
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(height: tight ? 8 : 18),
                          Center(
                            child: MarqueeText.text(
                              song.title,
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(
                                    color: Colors.white,
                                    fontSize: tight ? 20 : 30,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -0.4,
                                  ),
                            ),
                          ),
                          SizedBox(height: tight ? 2 : 6),
                          // 纯展示，不做点击：车机的歌曲/歌手详情页是桌面版式，
                          // 分栏版式同样只显示不跳转（见 LandscapeHeader 同一取舍）。
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: Colors.white.withValues(alpha: .70),
                                  fontSize: tight ? 12 : 15,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                          SizedBox(height: tight ? 6 : 12),
                          Progress(
                            player: player,
                            bright: true,
                            compact: true,
                          ),
                          SizedBox(height: tight ? 0 : 2),
                          Controls(
                            player: player,
                            bright: true,
                            onQueue: onQueue,
                            compactOverride: true,
                            denseOverride: tight,
                            likeAuth: auth,
                            likeSong: song,
                          ),
                        ],
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 沉浸版式右栏：歌词 / 播放队列 两页 + 底部页签。
///
/// 两页都用 [Visibility] 保活（`maintainState`）：切到队列再切回歌词，
/// 歌词滚动位置和 flutter_lyric 的控制器状态都还在。隐藏页是 Offstage，
/// 不参与命中测试与 finder 查找。
class _ImmersiveRightPane extends StatefulWidget {
  const _ImmersiveRightPane({
    required this.player,
    required this.songHash,
    required this.lyrics,
    required this.compact,
    required this.showTranslation,
    required this.showRomanization,
    required this.onOpenLyricOffset,
  });

  final PlayerController player;
  final String songHash;
  final List<LyricLine> lyrics;
  final bool compact;
  final bool showTranslation;
  final bool showRomanization;
  final ValueChanged<Offset> onOpenLyricOffset;

  @override
  State<_ImmersiveRightPane> createState() => _ImmersiveRightPaneState();
}

class _ImmersiveRightPaneState extends State<_ImmersiveRightPane> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: Visibility(
                  visible: _tab == 0,
                  maintainState: true,
                  child: LandscapeLyricPanel(
                    player: widget.player,
                    songHash: widget.songHash,
                    lyrics: widget.lyrics,
                    compact: widget.compact,
                    showTranslation: widget.showTranslation,
                    showRomanization: widget.showRomanization,
                    onOpenLyricOffset: widget.onOpenLyricOffset,
                  ),
                ),
              ),
              Positioned.fill(
                child: Visibility(
                  visible: _tab == 1,
                  maintainState: true,
                  child: _ImmersiveQueuePage(player: widget.player),
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: widget.compact ? 2 : 6),
        _buildTabStrip(),
      ],
    );
  }

  Widget _buildTabStrip() {
    Widget tab(int index, IconData icon, String label) {
      final active = _tab == index;
      final color = active ? Colors.white : Colors.white.withValues(alpha: .48);
      return InkWell(
        onTap: () => setState(() => _tab = index),
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: EdgeInsets.symmetric(
            horizontal: widget.compact ? 10 : 14,
            vertical: 5,
          ),
          decoration: BoxDecoration(
            color: active
                ? Colors.white.withValues(alpha: .14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: widget.compact ? 14 : 16, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: widget.compact ? 11 : 12.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        tab(0, Icons.lyrics_rounded, '歌词'),
        const SizedBox(width: 8),
        tab(1, Icons.queue_music_rounded, '播放队列'),
      ],
    );
  }
}

/// 右栏「播放队列」页：复用移动端 [QueueTile]，点行切歌。
class _ImmersiveQueuePage extends StatelessWidget {
  const _ImmersiveQueuePage({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    return AnimatedBuilder(
      animation: player,
      builder: (context, _) {
        final queue = player.queue;
        final current = player.currentSong;
        if (queue.isEmpty) {
          return Center(
            child: Text(
              '播放队列为空',
              style: TextStyle(color: Colors.white.withValues(alpha: .6)),
            ),
          );
        }
        // 车机页压在模糊深色背景上，QueueTile 默认吃主题色；这里把
        // onSurface 系列改成白色，浅色主题下也不会出现黑字。
        return Theme(
          data: base.copyWith(
            colorScheme: base.colorScheme.copyWith(
              primary: Colors.white,
              onSurface: Colors.white,
              onSurfaceVariant: Colors.white.withValues(alpha: .70),
            ),
          ),
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            itemCount: queue.length,
            itemBuilder: (context, index) {
              final song = queue[index];
              final active = isSameSong(current, song);
              return QueueTile(
                song: song,
                index: index + 1,
                active: active,
                isPlaying: active && player.isPlaying,
                onTap: () => player.playSong(song, queue: queue),
              );
            },
          ),
        );
      },
    );
  }
}
