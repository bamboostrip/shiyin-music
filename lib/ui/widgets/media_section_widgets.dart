import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../models/media_extras.dart';
import '../../models/model_parsing.dart';
import '../../models/song.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import 'app_feedback.dart';
import 'app_section.dart';
import 'app_song_row.dart';
import 'artwork.dart';
import 'toast.dart';

/// 媒体目录单个板块的展示状态（每个板块独立维护，互不影响）。
enum MediaSectionStatus { loading, ready, failed, empty }

/// 板块加载结果：loading 占位 / ready 数据 / failed 可重试 / empty 隐藏。
class MediaSectionLoad<T> {
  const MediaSectionLoad.loading()
      : status = MediaSectionStatus.loading,
        data = null,
        message = null;

  const MediaSectionLoad.ready(T value)
      : status = MediaSectionStatus.ready,
        data = value,
        message = null;

  const MediaSectionLoad.failed(String error)
      : status = MediaSectionStatus.failed,
        data = null,
        message = error;

  const MediaSectionLoad.empty()
      : status = MediaSectionStatus.empty,
        data = null,
        message = null;

  final MediaSectionStatus status;
  final T? data;
  final String? message;
}

/// 执行一次板块请求并按统一口径归为 ready / failed / empty。
Future<MediaSectionLoad<T>> loadMediaSection<T>({
  required Future<Map<String, dynamic>> Function() request,
  required MediaParseResult<T> Function(Map<String, dynamic> raw) parse,
  required bool Function(T value) isEmpty,
}) async {
  try {
    final raw = await request();
    final parsed = parse(raw);
    if (parsed.failed) {
      return MediaSectionLoad<T>.failed(parsed.error ?? '加载失败');
    }
    final data = parsed.data;
    if (data == null || isEmpty(data)) {
      return MediaSectionLoad<T>.empty();
    }
    return MediaSectionLoad<T>.ready(data);
  } catch (error) {
    return MediaSectionLoad<T>.failed(error.toString());
  }
}

/// 紧凑行内失败提示 + 重试按钮（板块头部 / 详情页头部复用）。
class MediaInlineRetry extends StatelessWidget {
  const MediaInlineRetry({
    super.key,
    required this.message,
    this.onRetry,
    this.retryLabel = '重试',
  });

  final String message;
  final VoidCallback? onRetry;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.only(left: AppSpacing.md, right: 4),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: colorScheme.error),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (onRetry != null)
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                foregroundColor: colorScheme.primary,
              ),
              child: Text(retryLabel, maxLines: 1),
            ),
        ],
      ),
    );
  }
}

/// 媒体目录板块外壳：统一分区标题 + 独立的加载占位 / 紧凑失败重试行；
/// [MediaSectionStatus.empty] 时整块隐藏（返回 SizedBox.shrink）。
class MediaSection extends StatelessWidget {
  const MediaSection({
    super.key,
    required this.title,
    required this.status,
    this.child,
    this.errorMessage,
    this.onRetry,
    this.action,
    this.topPadding = 16,
  });

  final String title;
  final MediaSectionStatus status;
  final Widget? child;
  final String? errorMessage;
  final VoidCallback? onRetry;
  final Widget? action;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    if (status == MediaSectionStatus.empty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final Widget body;
    switch (status) {
      case MediaSectionStatus.loading:
        body = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '加载中…',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      case MediaSectionStatus.failed:
        body = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: MediaInlineRetry(
            message: '加载失败，${friendlyServiceErrorMessage(errorMessage ?? '')}',
            onRetry: onRetry,
          ),
        );
      case MediaSectionStatus.ready:
        body = child ?? const SizedBox.shrink();
      case MediaSectionStatus.empty:
        body = const SizedBox.shrink();
    }

    return Padding(
      padding: EdgeInsets.only(top: topPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: AppSectionHeader(title: title, action: action),
          ),
          const SizedBox(height: AppSpacing.md),
          body,
        ],
      ),
    );
  }
}

/// 整块空态 + 下拉刷新：用于整页 / 整 Tab 无数据时（仍可下拉刷新）。
class MediaRefreshableEmpty extends StatelessWidget {
  const MediaRefreshableEmpty({
    super.key,
    required this.onRefresh,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
  });

  final Future<void> Function() onRefresh;
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: AppEmptyState(
                icon: icon,
                title: title,
                subtitle: subtitle,
                action: action,
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 通用封面卡片横轨：手机 / 竖屏横向滑动，宽屏（≥840）自动收敛为网格。
class MediaCoverRail<T> extends StatelessWidget {
  const MediaCoverRail({
    super.key,
    required this.items,
    required this.itemWidth,
    required this.titleOf,
    required this.coverOf,
    required this.onTapOf,
    this.subtitleOf,
    this.badgeOf,
    this.icon = Icons.music_note_rounded,
    this.showPlayBadge = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 18),
    this.separator = 12,
  });

  final List<T> items;
  final double itemWidth;
  final String Function(T item) titleOf;
  final String? Function(T item)? subtitleOf;
  final String? Function(T item)? coverOf;
  final String? Function(T item)? badgeOf;
  final VoidCallback? Function(T item) onTapOf;
  final IconData icon;
  final bool showPlayBadge;
  final EdgeInsetsGeometry padding;
  final double separator;

  /// 卡片高度 = 封面宽 + 文字区。文字区按有效字号倍率线性增长，
  /// 保证大字号下两行标题 + 一行副标题不被裁切 / 溢出。
  static double _cardHeight(double width, double textScale) {
    final scale = textScale.clamp(0.8, 4.0);
    return width + 18 + 50 * scale;
  }

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        if (AdaptiveLayout.isGridWidth(maxWidth)) {
          const horizontal = 18.0 * 2;
          final columns = AdaptiveLayout.gridColumnsForWidth(
            maxWidth,
            minItemWidth: itemWidth + 48,
            min: 2,
            max: 8,
          );
          final rawCellWidth =
              (maxWidth - horizontal - separator * (columns - 1)) / columns;
          final cellWidth = rawCellWidth < itemWidth ? itemWidth : rawCellWidth;
          final height = _cardHeight(cellWidth, textScale);
          return GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 18),
            itemCount: items.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 16,
              crossAxisSpacing: separator,
              mainAxisExtent: height,
            ),
            itemBuilder: (context, index) => _buildCard(items[index], cellWidth),
          );
        }
        final height = _cardHeight(itemWidth, textScale);
        return SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: padding,
            itemCount: items.length,
            separatorBuilder: (_, _) => SizedBox(width: separator),
            itemBuilder: (context, index) => _buildCard(items[index], itemWidth),
          ),
        );
      },
    );
  }

  Widget _buildCard(T item, double width) {
    final rawTitle = titleOf(item).trim();
    final rawSubtitle = (subtitleOf?.call(item) ?? '').trim();
    return _MediaCoverCard(
      width: width,
      title: rawTitle.isEmpty ? '精选内容' : rawTitle,
      subtitle: rawSubtitle,
      coverUrl: coverOf?.call(item),
      badgeText: badgeOf?.call(item),
      icon: icon,
      showPlayBadge: showPlayBadge && onTapOf(item) != null,
      onTap: onTapOf(item),
    );
  }
}

class _MediaCoverCard extends StatelessWidget {
  const _MediaCoverCard({
    required this.width,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.showPlayBadge,
    this.coverUrl,
    this.badgeText,
    this.onTap,
  });

  final double width;
  final String title;
  final String subtitle;
  final String? coverUrl;
  final String? badgeText;
  final IconData icon;
  final bool showPlayBadge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final badge = badgeText?.trim();
    return MouseRegion(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  Artwork(
                    url: coverUrl,
                    size: width,
                    borderRadius: AppRadius.md,
                    icon: icon,
                  ),
                  if (badge != null && badge.isNotEmpty)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.primary,
                          borderRadius: BorderRadius.circular(AppRadius.xs),
                        ),
                        child: Text(
                          badge,
                          maxLines: 1,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 10,
                            height: 1.1,
                          ),
                        ),
                      ),
                    ),
                  if (showPlayBadge)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: colorScheme.primary,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.play_arrow_rounded,
                          size: 18,
                          color: colorScheme.onPrimary,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontSize: 13.5,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface,
                ),
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11.5,
                    height: 1.25,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 视频横轨（16:9 封面卡片）：手机横滑，宽屏转网格。
class MediaVideoRail extends StatelessWidget {
  const MediaVideoRail({
    super.key,
    required this.videos,
    required this.openingKey,
    required this.onTap,
    this.itemWidth = 208,
    this.padding = const EdgeInsets.symmetric(horizontal: 18),
    this.separator = 12,
  });

  final List<MediaVideo> videos;
  final String? openingKey;
  final ValueChanged<MediaVideo> onTap;
  final double itemWidth;
  final EdgeInsetsGeometry padding;
  final double separator;

  static double _cardHeight(double width, double textScale) {
    final scale = textScale.clamp(0.8, 4.0);
    return width * 9 / 16 + 18 + 50 * scale;
  }

  @override
  Widget build(BuildContext context) {
    if (videos.isEmpty) return const SizedBox.shrink();
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        if (AdaptiveLayout.isGridWidth(maxWidth)) {
          const horizontal = 18.0 * 2;
          final columns = AdaptiveLayout.gridColumnsForWidth(
            maxWidth,
            minItemWidth: 260,
            min: 2,
            max: 5,
          );
          final rawCellWidth =
              (maxWidth - horizontal - separator * (columns - 1)) / columns;
          final cellWidth = rawCellWidth < itemWidth ? itemWidth : rawCellWidth;
          final height = _cardHeight(cellWidth, textScale);
          return GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 18),
            itemCount: videos.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 16,
              crossAxisSpacing: separator,
              mainAxisExtent: height,
            ),
            itemBuilder: (context, index) =>
                _buildCard(videos[index], cellWidth, textScale),
          );
        }
        final height = _cardHeight(itemWidth, textScale);
        return SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: padding,
            itemCount: videos.length,
            separatorBuilder: (_, _) => SizedBox(width: separator),
            itemBuilder: (context, index) =>
                _buildCard(videos[index], itemWidth, textScale),
          ),
        );
      },
    );
  }

  Widget _buildCard(MediaVideo video, double width, double textScale) {
    final key = mediaVideoKey(video);
    final opening = openingKey == key;
    return SizedBox(
      width: width,
      child: _MediaVideoCard(
        video: video,
        opening: opening,
        onTap: () => onTap(video),
      ),
    );
  }
}

class _MediaVideoCard extends StatelessWidget {
  const _MediaVideoCard({
    required this.video,
    required this.opening,
    required this.onTap,
  });

  final MediaVideo video;
  final bool opening;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final meta = mediaMetaLine([
      video.author,
      if (video.duration != null) formatDuration(video.duration),
    ]);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Artwork(
                    url: video.coverUrl,
                    size: double.infinity,
                    borderRadius: AppRadius.md,
                    icon: Icons.movie_outlined,
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      color: colorScheme.scrim.withValues(alpha: 0.10),
                    ),
                  ),
                  if (video.duration != null)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.scrim.withValues(alpha: 0.66),
                          borderRadius: BorderRadius.circular(AppRadius.xs),
                        ),
                        child: Text(
                          formatDuration(video.duration),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onPrimary,
                            fontSize: 10,
                            height: 1.1,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  Center(
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: colorScheme.primary,
                        shape: BoxShape.circle,
                      ),
                      child: opening
                          ? Padding(
                              padding: const EdgeInsets.all(10),
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: colorScheme.onPrimary,
                              ),
                            )
                          : Icon(
                              Icons.play_arrow_rounded,
                              size: 26,
                              color: colorScheme.onPrimary,
                            ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              video.title.trim().isEmpty ? '未命名视频' : video.title.trim(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 13.5,
                height: 1.25,
                fontWeight: FontWeight.w600,
                color: colorScheme.onSurface,
              ),
            ),
            if (meta.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 11.5,
                  height: 1.25,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 视频列表行（IP 详情 / 场景视频等列表场景）：左 16:9 缩略图 + 右文案。
class MediaVideoTile extends StatelessWidget {
  const MediaVideoTile({
    super.key,
    required this.video,
    this.opening = false,
    this.onTap,
  });

  final MediaVideo video;
  final bool opening;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final meta = mediaMetaLine([
      video.author,
      if (video.duration != null) formatDuration(video.duration),
      video.tag,
    ]);
    return Material(
      color: colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 128,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Artwork(
                        url: video.coverUrl,
                        size: double.infinity,
                        borderRadius: AppRadius.sm,
                        icon: Icons.movie_outlined,
                      ),
                      Center(
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: colorScheme.primary,
                            shape: BoxShape.circle,
                          ),
                          child: opening
                              ? Padding(
                                  padding: const EdgeInsets.all(8),
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: colorScheme.onPrimary,
                                  ),
                                )
                              : Icon(
                                  Icons.play_arrow_rounded,
                                  size: 20,
                                  color: colorScheme.onPrimary,
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      video.title.trim().isEmpty ? '未命名视频' : video.title.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        meta,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Icon(
                Icons.open_in_new_rounded,
                size: 18,
                color: colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 通用横向信息卡：左封面 / 图标 + 右标题 / 副标题 + 尾部箭头或自定义槽。
class MediaListCard extends StatelessWidget {
  const MediaListCard({
    super.key,
    required this.title,
    this.subtitle,
    this.coverUrl,
    this.icon = Icons.music_note_rounded,
    this.coverSize = 56,
    this.trailing,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final String? coverUrl;
  final IconData icon;
  final double coverSize;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final sub = subtitle?.trim() ?? '';
    final body = Padding(
      padding: const EdgeInsets.all(10),
      child: Row(
        children: [
          Artwork(
            url: coverUrl,
            size: coverSize,
            borderRadius: AppRadius.md,
            icon: icon,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title.trim().isEmpty ? '未命名内容' : title.trim(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (sub.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    sub,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null)
            trailing!
          else if (onTap != null)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Icon(
                Icons.chevron_right_rounded,
                size: 22,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
    return Material(
      color: colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      clipBehavior: Clip.antiAlias,
      child: onTap == null ? body : InkWell(onTap: onTap, child: body),
    );
  }
}

/// 可播放歌曲行：映射失败 / 无 hash 的条目安全降级为置灰不可播。
class MediaSongRow extends StatelessWidget {
  const MediaSongRow({
    super.key,
    required this.song,
    required this.queue,
    required this.player,
  });

  final Song song;
  final List<Song> queue;
  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    final playable = song.hash.isNotEmpty;
    return AppSongRow(
      song: song,
      player: player,
      unavailable: !playable,
      onTap: () => playMediaSong(player: player, song: song, queue: queue),
    );
  }
}

/// 经现有播放入口播放一首媒体目录歌曲；只把可播放（有 hash）的曲目编入队列。
void playMediaSong({
  required PlayerController player,
  required Song song,
  required List<Song> queue,
}) {
  if (song.hash.isEmpty) {
    Toast.info('该歌曲暂无可用音源');
    return;
  }
  final playable = queue
      .where((item) => item.hash.isNotEmpty)
      .toList(growable: false);
  final effectiveQueue = playable.any((item) => item.hash == song.hash)
      ? List<Song>.of(playable)
      : <Song>[song];
  try {
    player.playSong(song, queue: effectiveQueue);
  } catch (_) {
    Toast.error('播放失败，请稍后重试');
  }
}

/// 轻量标签小件（VIP / 分类 / 标签）：颜色全部取自 ColorScheme。
class MediaTagChip extends StatelessWidget {
  const MediaTagChip({super.key, required this.label, this.highlighted = false});

  final String label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: highlighted
            ? colorScheme.primary
            : colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(AppRadius.xs),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(
          color: highlighted
              ? colorScheme.onPrimary
              : colorScheme.onSecondaryContainer,
          fontWeight: FontWeight.w700,
          height: 1.15,
        ),
      ),
    );
  }
}

/// 场景讨论区卡片（`/scene/lists/v2`）：作者头像 + 标题 / 正文 + 互动计数。
class MediaFeedCard extends StatelessWidget {
  const MediaFeedCard({super.key, required this.item});

  final MediaSceneFeedItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final title = item.title?.trim() ?? '';
    final content = item.content.trim();
    final showTitle = title.isNotEmpty && title != content;
    final author = item.author?.trim() ?? '';
    final tag = item.tag?.trim() ?? '';
    final meta = mediaMetaLine([
      item.time?.trim(),
      if (item.likeCount != null) '赞 ${item.likeCount}',
      if (item.commentCount != null) '评论 ${item.commentCount}',
    ]);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ClipOval(
                child: Artwork(
                  url: item.avatarUrl,
                  size: 30,
                  borderRadius: 15,
                  icon: Icons.person_rounded,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  author.isEmpty ? '匿名用户' : author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (tag.isNotEmpty) ...[
                const SizedBox(width: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(AppRadius.xs),
                  ),
                  child: Text(
                    tag,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (showTitle) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          if (content.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              content,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
            ),
          ],
          if (item.coverUrl != null && item.coverUrl!.isNotEmpty) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.md),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Artwork(
                  url: item.coverUrl,
                  size: double.infinity,
                  borderRadius: AppRadius.md,
                  icon: Icons.image_outlined,
                ),
              ),
            ),
          ],
          if (meta.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              meta,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
