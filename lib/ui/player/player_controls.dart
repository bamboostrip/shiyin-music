import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../../models/music_models.dart';
import '../../services/playback_quality_status.dart';
import '../form_factor.dart';
import '../widgets/audio_quality_sheet.dart';
import '../widgets/climax_slider_track.dart';
import '../widgets/desktop_anchored_menu.dart';
import '../widgets/song_action_sheets.dart' show toggleLikeWithFeedback;
import '../widgets/toast.dart';

/// 网格音质入口的一行副标题：服务端降级时显示 `FLAC → 320K`，
/// 一致或接口未返回实际档位时只显示设置档位，避免无信息量的提示挤占空间。
String audioQualityGridSubtitle(PlayerController player) {
  final badge = player.audioQuality.badge;
  final actual = PlaybackQualityStatus.instance.labelFor(player.audioQuality);
  if (actual.isEmpty || actual == badge) return badge;
  return '$badge → $actual';
}

/// 列表/弹层音质入口的副标题：服务端降级时显示「请求 X，实际 Y」。
String audioQualityDetailSubtitle(PlayerController player) {
  final actual = PlaybackQualityStatus.instance.labelFor(player.audioQuality);
  if (actual.isEmpty) return '切换当前播放音质';
  return '请求 ${player.audioQuality.badge}，实际 $actual';
}

Future<void> showAudioQualityPicker(
  BuildContext context,
  PlayerController player, {
  Offset? anchor,
}) async {
  final actual = PlaybackQualityStatus.instance.labelFor(player.audioQuality);
  final quality = await showAudioQualitySheet(
    context: context,
    selected: player.audioQuality,
    title: '切换音质',
    subtitle: actual.isEmpty
        ? '会重新加载当前歌曲并尽量保持播放进度'
        : '当前请求 ${player.audioQuality.badge}，服务端实际返回 $actual；'
              '切换会重新加载当前歌曲并尽量保持播放进度',
    anchor: anchor,
  );
  if (quality == null) {
    return;
  }

  await player.setAudioQuality(quality, reloadCurrent: true);
  Toast.success('已切换到 ${quality.label}');
}

class PlayerAudioQualityPill extends StatelessWidget {
  const PlayerAudioQualityPill({
    super.key,
    required this.player,
    this.compact = false,
  });

  final PlayerController player;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: player,
      builder: (context, _) {
        final quality = player.audioQuality;
        final isLossless = quality == AudioQuality.lossless;
        final label = switch (quality) {
          AudioQuality.standard => '标准',
          AudioQuality.high => '高品',
          AudioQuality.lossless => '无损',
        };
        final tooltip = '音质：${quality.label} (${quality.badge}) - 点击切换';

        return Tooltip(
          message: tooltip,
          child: Material(
            color: Colors.white.withValues(alpha: .14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: isLossless
                    ? Theme.of(
                        context,
                      ).colorScheme.primary.withValues(alpha: .6)
                    : Colors.white.withValues(alpha: .18),
                width: 0.8,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Builder(
              builder: (pillContext) => InkWell(
                mouseCursor: SystemMouseCursors.click,
                onTap: () {
                  final anchor = isDesktopFormFactor
                      ? anchorBelow(pillContext)
                      : null;
                  showAudioQualityPicker(pillContext, player, anchor: anchor);
                },
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 8 : 10,
                    vertical: compact ? 4 : 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isLossless) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 3,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(
                              context,
                            ).colorScheme.primary.withValues(alpha: .28),
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            'SQ',
                            style: TextStyle(
                              fontSize: compact ? 8 : 9,
                              fontWeight: FontWeight.w900,
                              color: Theme.of(context).colorScheme.primary,
                              height: 1.1,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: compact ? 11 : 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.white.withValues(alpha: .92),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class Progress extends StatefulWidget {
  const Progress({
    super.key,
    required this.player,
    this.bright = false,
    this.compact = false,
  });

  final PlayerController player;
  final bool bright;
  final bool compact;

  @override
  State<Progress> createState() => _ProgressState();
}

/// 拖拽值保存在本 State 局部，不触碰 controller 的 scrub 锁：
/// 即使拖拽中组件被移除（如 Esc 关闭页面导致 onChangeEnd 不触发），
/// 也不会残留 scrubbing 状态导致进度/歌词冻结
/// （与桌面底部播放栏 `_ProgressBar` 同一套方案）。
class _ProgressState extends State<Progress> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final textColor = widget.bright
        ? Colors.white.withValues(alpha: .64)
        : Theme.of(context).colorScheme.onSurfaceVariant;

    return ValueListenableBuilder<Duration>(
      valueListenable: player.positionListenable,
      builder: (context, _, _) {
        final max = player.duration.inMilliseconds <= 0
            ? 1.0
            : player.duration.inMilliseconds.toDouble();
        final pos = player.smoothPosition;
        // 拖拽中显示拖拽位置，其余时刻跟随播放进度。
        final value = (_dragValue ?? pos.inMilliseconds)
            .clamp(0, max.toInt())
            .toDouble();
        final shownPosition = _dragValue != null
            ? Duration(milliseconds: _dragValue!.round())
            : pos;
        // 高潮起始位置映射为 0..1，在轨道内部画一个小标记。
        final climax = player.climax;
        final durationMs = player.duration.inMilliseconds;
        double? climaxStart;
        if (climax != null && climax.isValid && durationMs > 0) {
          final start = (climax.startTime.inMilliseconds / durationMs).clamp(
            0.0,
            1.0,
          );
          if (start > 0 && start < 1.0) {
            climaxStart = start;
          }
        }

        return Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: widget.compact ? 3 : 5,
                thumbShape: RoundSliderThumbShape(
                  enabledThumbRadius: widget.compact ? 4 : 5,
                ),
                overlayShape: RoundSliderOverlayShape(
                  overlayRadius: widget.compact ? 10 : 14,
                ),
                activeTrackColor: widget.bright
                    ? Colors.white.withValues(alpha: .86)
                    : Theme.of(context).colorScheme.primary,
                inactiveTrackColor: widget.bright
                    ? Colors.white.withValues(alpha: .25)
                    : Theme.of(context).colorScheme.surfaceContainerHighest,
                thumbColor: Colors.white,
                trackShape: _ClimaxSliderTrackShape(
                  climaxStart: climaxStart,
                  markerColor: widget.bright
                      ? Colors.white.withValues(alpha: .55)
                      : Theme.of(
                          context,
                        ).colorScheme.primary.withValues(alpha: .45),
                ),
              ),
              child: Slider(
                value: value,
                max: max,
                onChanged: (value) => setState(() => _dragValue = value),
                onChangeEnd: (value) async {
                  try {
                    await player.seek(
                      Duration(milliseconds: value.round()),
                    );
                  } catch (_) {
                    Toast.error('定位失败，请重试');
                  }
                  if (mounted) {
                    setState(() => _dragValue = null);
                  }
                },
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: widget.compact ? 2 : 4),
              child: Row(
                children: [
                  Text(
                    formatDuration(shownPosition),
                    style: TextStyle(
                      color: textColor,
                      fontSize: widget.compact ? 12 : null,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    formatDuration(player.duration),
                    style: TextStyle(
                      color: textColor,
                      fontSize: widget.compact ? 12 : null,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 播放页进度条的高潮标记轨道已抽到共享组件 [ClimaxSliderTrackShape]
/// （`lib/ui/widgets/climax_slider_track.dart`），与桌面底部播放栏共用，
/// 此处保留别名以收敛改动。
typedef _ClimaxSliderTrackShape = ClimaxSliderTrackShape;

class Controls extends StatelessWidget {
  const Controls({
    super.key,
    required this.player,
    required this.onQueue,
    this.bright = false,
    this.compactOverride = false,
    this.denseOverride = false,
    this.likeAuth,
    this.likeSong,
  });

  final PlayerController player;
  final VoidCallback onQueue;
  final bool bright;
  final bool compactOverride;
  final bool denseOverride;
  final AuthController? likeAuth;
  final Song? likeSong;

  @override
  Widget build(BuildContext context) {
    final color = bright
        ? Colors.white
        : Theme.of(context).colorScheme.onSurface;
    final size = MediaQuery.sizeOf(context);
    final isLandscape = size.width > size.height;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = compactOverride || constraints.maxWidth < 360;
        final dense = denseOverride;
        // 超大按钮仅在车机模式开启时使用，普通横屏用标准尺寸。
        final isCar = isLandscape && ThemeController.instance.carModeEnabled;
        final likeAuth = this.likeAuth;
        final likeSong = this.likeSong;
        final showLike = isCar && likeAuth != null && likeSong != null;
        // 车机播放页（沉浸/分栏）：常用三键（上一首/播放暂停/下一首）居中，
        // 播放模式、收藏、队列收小一档放两边（issue #42 复核）。
        final centeredTransport = isCar;
        final sideScale = centeredTransport ? .8 : 1.0;

        // 车机那一套尺寸是按 1280 宽屏定的：800x480、1024x600 这类窄屏塞不下
        // 同一排（实测分别溢出 144 / 26dp，黄黑条纹直接糊在控制键上）。
        // 按可用宽度等比缩一档，保住一排不换行、也不把播放键缩没。
        //
        // 不设下限：分栏版式在 480x320 这类极窄车机窗口里右栏只有 ~230dp，
        // 原先的 .5 下限会把这一排锁在 264dp，反而制造 34dp 溢出。宁可极端
        // 窄屏上按钮更小，也不能溢出。
        final carNeededWidth = centeredTransport
            // 中间：上一首 + 间隙 + 播放 + 间隙 + 下一首。
            ? (72.0 + 24.0 + 96.0 + 24.0 + 72.0) +
                  // 两侧各分一半剩余宽度，取更宽的一侧（右侧多了收藏）。
                  2.0 *
                      ((showLike ? 56.0 * sideScale + 24.0 : 0.0) +
                          56.0 * sideScale)
            : (showLike ? 56.0 : 0.0) +
                  56.0 +
                  72.0 +
                  96.0 +
                  72.0 +
                  56.0 +
                  24.0 * (showLike ? 5 : 4);
        final carFit = !isCar ||
                !constraints.maxWidth.isFinite ||
                constraints.maxWidth >= carNeededWidth
            ? 1.0
            : (constraints.maxWidth / carNeededWidth).clamp(0.0, 1.0);
        final edgeButtonSize =
            (dense ? 34.0 : (isCar ? 56.0 : (compact ? 40.0 : 44.0))) *
            carFit *
            sideScale;
        final edgeIconSize =
            (dense ? 21.0 : (isCar ? 34.0 : (compact ? 24.0 : 27.0))) *
            carFit *
            sideScale;
        final skipButtonSize =
            (dense ? 42.0 : (isCar ? 72.0 : (compact ? 50.0 : 56.0))) * carFit;
        final skipIconSize =
            (dense ? 33.0 : (isCar ? 54.0 : (compact ? 40.0 : 46.0))) * carFit;
        final playButtonSize =
            (dense ? 58.0 : (isCar ? 96.0 : (compact ? 72.0 : 82.0))) * carFit;
        final playIconSize =
            (dense ? 46.0 : (isCar ? 72.0 : (compact ? 56.0 : 64.0))) * carFit;
        final gap =
            (dense ? 3.0 : (isCar ? 24.0 : (compact ? 5.0 : 9.0))) * carFit;

        // ---- 各按钮 ----
        final modeButton = SizedBox.square(
          dimension: edgeButtonSize,
          child: IconButton(
            tooltip: player.playbackModeLabel,
            color: color,
            iconSize: edgeIconSize,
            padding: EdgeInsets.zero,
            onPressed: () {
              player.cyclePlaybackMode();
              Toast.show(
                '已切换到${player.playbackModeLabel}',
                duration: const Duration(milliseconds: 1100),
              );
            },
            icon: Icon(_playbackModeIcon(player.playbackMode)),
          ),
        );
        final previousButton = SizedBox.square(
          dimension: skipButtonSize,
          child: IconButton(
            tooltip: '上一首',
            color: color,
            iconSize: skipIconSize,
            padding: EdgeInsets.zero,
            onPressed: player.previous,
            icon: const Icon(Icons.skip_previous_rounded),
          ),
        );
        final playButton = SizedBox.square(
          dimension: playButtonSize,
          child: IconButton(
            tooltip: player.isPlaying ? '暂停' : '播放',
            color: color,
            padding: EdgeInsets.zero,
            onPressed: player.isPreparing ? null : player.togglePlay,
            iconSize: playIconSize,
            icon: player.isPreparing
                ? SizedBox.square(
                    dimension: isCar ? 36 : (compact ? 24 : 28),
                    child: const CircularProgressIndicator(
                      strokeWidth: 3,
                      color: Colors.white,
                    ),
                  )
                : Icon(
                    player.isPlaying
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                  ),
          ),
        );
        final nextButton = SizedBox.square(
          dimension: skipButtonSize,
          child: IconButton(
            tooltip: '下一首',
            color: color,
            iconSize: skipIconSize,
            padding: EdgeInsets.zero,
            onPressed: player.next,
            icon: const Icon(Icons.skip_next_rounded),
          ),
        );
        final queueButton = SizedBox.square(
          dimension: edgeButtonSize,
          child: IconButton(
            tooltip: '播放列表',
            color: color,
            iconSize: edgeIconSize,
            padding: EdgeInsets.zero,
            onPressed: onQueue,
            icon: const Icon(Icons.queue_music_rounded),
          ),
        );
        // 收藏只在车机模式、且有歌曲/登录态时出现（与原先同一门槛）。
        Widget? buildLikeButton() {
          final auth = likeAuth;
          final song = likeSong;
          if (!showLike || auth == null || song == null) return null;
          return AnimatedBuilder(
            animation: auth,
            builder: (context, _) {
              final liked = auth.isLiked(song);
              return SizedBox.square(
                dimension: edgeButtonSize,
                child: IconButton(
                  tooltip: liked ? '取消喜欢' : '喜欢',
                  color: color,
                  iconSize: edgeIconSize,
                  padding: EdgeInsets.zero,
                  onPressed: song.source == SongSource.kugou
                      ? () => toggleLikeWithFeedback(auth, song)
                      : null,
                  icon: Icon(
                    liked
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                  ),
                ),
              );
            },
          );
        }

        final likeButton = buildLikeButton();

        if (centeredTransport) {
          // 常用三键居中：两侧各一个等宽 Expanded，主控组永远落在整行正中。
          return Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: modeButton,
                ),
              ),
              previousButton,
              SizedBox(width: gap),
              playButton,
              SizedBox(width: gap),
              nextButton,
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (likeButton != null) ...[
                        likeButton,
                        SizedBox(width: gap),
                      ],
                      queueButton,
                    ],
                  ),
                ),
              ),
            ],
          );
        }

        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (likeButton != null) ...[
              likeButton,
              SizedBox(width: gap),
            ],
            modeButton,
            SizedBox(width: gap),
            previousButton,
            SizedBox(width: gap),
            playButton,
            SizedBox(width: gap),
            nextButton,
            SizedBox(width: gap),
            queueButton,
          ],
        );
      },
    );
  }

  IconData _playbackModeIcon(PlaybackMode mode) {
    return switch (mode) {
      PlaybackMode.playlistLoop => Icons.repeat_rounded,
      PlaybackMode.shuffle => Icons.shuffle_rounded,
      PlaybackMode.singleLoop => Icons.repeat_one_rounded,
    };
  }
}

class GlassIconButton extends StatelessWidget {
  const GlassIconButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
    required this.icon,
  });

  final String tooltip;
  final VoidCallback? onPressed;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white.withValues(alpha: .14),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: IconButton(
          color: Colors.white,
          onPressed: onPressed,
          icon: Icon(icon),
        ),
      ),
    );
  }
}

