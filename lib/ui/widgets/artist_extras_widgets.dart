import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../models/artist_extras.dart';
import '../../models/music_models.dart';
import '../design_tokens.dart';
import '../form_factor.dart';
import 'app_section.dart';
import 'app_song_row.dart';
import 'artwork.dart';
import 'horizontal_wheel_scroll.dart';

// ============================================================================
// 筛选 / 排序 Chip 条
// ============================================================================

/// 一枚筛选/排序 chip 的数据。
class ArtistChipOption {
  const ArtistChipOption({required this.value, required this.label, this.icon});

  final String value;
  final String label;
  final IconData? icon;
}

/// 横向可滚动的单选 chip 条（歌手页排序/视频标签、歌手列表筛选共用）。
class ArtistChipBar extends StatelessWidget {
  const ArtistChipBar({
    super.key,
    required this.options,
    required this.selectedValue,
    required this.onSelected,
    this.prefixLabel,
    this.keyPrefix,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
  });

  final List<ArtistChipOption> options;
  final String selectedValue;
  final ValueChanged<String> onSelected;
  final String? prefixLabel;
  final String? keyPrefix;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: padding,
      child: Row(
        children: [
          if (prefixLabel != null) ...[
            Text(
              prefixLabel!,
              maxLines: 1,
              style: theme.textTheme.labelMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
          ],
          for (final option in options) ...[
            Builder(
              builder: (context) {
                final prefix = keyPrefix;
                final optionValue = option.value;
                final optionKey = prefix == null
                    ? null
                    : ValueKey('$prefix-$optionValue');
                return ArtistFilterChip(
                  key: optionKey,
                  label: option.label,
                  icon: option.icon,
                  selected: option.value == selectedValue,
                  onTap: () => onSelected(option.value),
                );
              },
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }
}

/// 药丸形筛选 chip，选中态沿用搜索页类型切换的主色描边 + 12% 主色底。
class ArtistFilterChip extends StatelessWidget {
  const ArtistFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final foreground = selected
        ? colorScheme.primary
        : colorScheme.onSurfaceVariant;
    return MouseRegion(
      cursor: isDesktopFormFactor
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: selected
                  ? colorScheme.primary.withValues(alpha: .12)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected
                    ? colorScheme.primary.withValues(alpha: .4)
                    : colorScheme.outlineVariant.withValues(alpha: .5),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 14, color: foreground),
                  const SizedBox(width: 4),
                ],
                Text(
                  label,
                  maxLines: 1,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 13,
                    color: foreground,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// 分页页脚（加载更多 / 加载中 / 失败重试 / 已加载全部）
// ============================================================================

class ArtistExtrasLoadMoreFooter extends StatelessWidget {
  const ArtistExtrasLoadMoreFooter({
    super.key,
    required this.hasMore,
    required this.loading,
    required this.errorMessage,
    required this.onLoadMore,
    required this.onRetry,
    this.moreLabel = '加载更多',
    this.endLabel = '已加载全部',
    this.bottomPadding = 28,
  });

  final bool hasMore;
  final bool loading;
  final String? errorMessage;
  final VoidCallback onLoadMore;
  final VoidCallback onRetry;
  final String moreLabel;
  final String endLabel;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (errorMessage != null) {
      return Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, bottomPadding),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                errorMessage!,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              TextButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('加载失败，点击重试'),
              ),
            ],
          ),
        ),
      );
    }

    if (loading) {
      return Padding(
        padding: EdgeInsets.fromLTRB(16, 14, 16, bottomPadding),
        child: const Center(
          child: SizedBox.square(
            dimension: 22,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
        ),
      );
    }

    if (hasMore) {
      return Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, bottomPadding),
        child: Center(
          child: TextButton.icon(
            onPressed: onLoadMore,
            icon: const Icon(Icons.expand_more_rounded),
            label: Text(moreLabel),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 10, 16, bottomPadding),
      child: Center(
        child: Text(
          endLabel,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// 写真横轨 + 全屏左右滑动预览
// ============================================================================

/// 歌手写真横向缩略图轨道；无图时不渲染（页面按需隐藏整块）。
class ArtistPhotoRail extends StatelessWidget {
  const ArtistPhotoRail({
    super.key,
    required this.photos,
    required this.artistName,
  });

  final List<ArtistExtendImage> photos;
  final String artistName;

  @override
  Widget build(BuildContext context) {
    if (photos.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final photoCount = photos.length;
    final countText = '$photoCount 张';
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: AppSectionHeader(
              title: '写真',
              action: Text(
                countText,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 148,
            child: HorizontalWheelScroll(
              builder: (context, controller) => ListView.separated(
                controller: controller,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                itemCount: photos.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (context, index) {
                  final photo = photos[index];
                  return MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: ValueKey('artist-photo-thumb-$index'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => ArtistPhotoViewerPage(
                              photos: photos,
                              initialIndex: index,
                              artistName: artistName,
                            ),
                          ),
                        );
                      },
                      child: SizedBox(
                        width: 106,
                        height: 148,
                        child: Artwork(
                          url: photo.url,
                          size: double.infinity,
                          borderRadius: AppRadius.md,
                          icon: Icons.photo_camera_back_outlined,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 全屏写真预览：PageView 左右滑动切换，双击 / 工具按钮切换放大（InteractiveViewer）。
class ArtistPhotoViewerPage extends StatefulWidget {
  const ArtistPhotoViewerPage({
    super.key,
    required this.photos,
    this.initialIndex = 0,
    this.artistName = '',
  });

  final List<ArtistExtendImage> photos;
  final int initialIndex;
  final String artistName;

  @override
  State<ArtistPhotoViewerPage> createState() => _ArtistPhotoViewerPageState();
}

class _ArtistPhotoViewerPageState extends State<ArtistPhotoViewerPage> {
  late final PageController _pageController;
  final TransformationController _transformController =
      TransformationController();
  late int _index;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    final count = widget.photos.length;
    _index = count <= 0 ? 0 : widget.initialIndex.clamp(0, count - 1);
    _pageController = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _pageController.dispose();
    _transformController.dispose();
    super.dispose();
  }

  void _goTo(int target) {
    if (target < 0 || target >= widget.photos.length) return;
    _pageController.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
    if (_zoomed) {
      _transformController.value = Matrix4.identity();
      setState(() {
        _zoomed = false;
        _index = target;
      });
    } else {
      setState(() => _index = target);
    }
  }

  void _onPageChanged(int value) {
    if (_zoomed) {
      _transformController.value = Matrix4.identity();
    }
    setState(() {
      _index = value;
      _zoomed = false;
    });
  }

  void _toggleZoom() {
    if (_zoomed) {
      _transformController.value = Matrix4.identity();
      setState(() => _zoomed = false);
    } else {
      _transformController.value = Matrix4.diagonal3Values(2.2, 2.2, 1.0);
      setState(() => _zoomed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final photos = widget.photos;
    if (photos.isEmpty) {
      return Scaffold(
        backgroundColor: colorScheme.surface,
        appBar: AppBar(
          backgroundColor: colorScheme.surface,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          foregroundColor: colorScheme.onSurface,
          title: const Text('写真'),
        ),
        body: const Center(child: Text('暂无写真')),
      );
    }
    final current = photos[_index];
    final currentNumber = _index + 1;
    final totalNumber = photos.length;
    final indexText = '$currentNumber / $totalNumber';
    final artistName = widget.artistName.trim();
    final title = artistName.isEmpty ? '写真' : '$artistName · 写真';
    final caption = current.caption;

    return Scaffold(
      key: const ValueKey('artist-photo-viewer'),
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        foregroundColor: colorScheme.onSurface,
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            key: const ValueKey('artist-photo-zoom'),
            tooltip: _zoomed ? '还原' : '放大',
            onPressed: _toggleZoom,
            icon: Icon(
              _zoomed ? Icons.zoom_out_map_rounded : Icons.zoom_in_map_rounded,
            ),
          ),
          IconButton(
            key: const ValueKey('artist-photo-prev'),
            tooltip: '上一张',
            onPressed: _index > 0 ? () => _goTo(_index - 1) : null,
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          IconButton(
            key: const ValueKey('artist-photo-next'),
            tooltip: '下一张',
            onPressed: _index < photos.length - 1
                ? () => _goTo(_index + 1)
                : null,
            icon: const Icon(Icons.chevron_right_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _pageController,
              physics: _zoomed
                  ? const NeverScrollableScrollPhysics()
                  : const PageScrollPhysics(),
              itemCount: photos.length,
              onPageChanged: _onPageChanged,
              itemBuilder: (context, index) {
                final photo = photos[index];
                final image = Center(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: AspectRatio(
                      aspectRatio: 3 / 4,
                      child: Artwork(
                        url: photo.url,
                        size: double.infinity,
                        borderRadius: AppRadius.lg,
                        icon: Icons.photo_camera_back_outlined,
                        highRes: true,
                      ),
                    ),
                  ),
                );
                return GestureDetector(
                  key: ValueKey('artist-photo-page-$index'),
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: _toggleZoom,
                  child: _zoomed && index == _index
                      ? InteractiveViewer(
                          transformationController: _transformController,
                          minScale: 1,
                          maxScale: 4,
                          child: image,
                        )
                      : image,
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    indexText,
                    key: const ValueKey('artist-photo-index'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colorScheme.onSurface,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (caption.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      caption,
                      textAlign: TextAlign.center,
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
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 关注新歌卡片
// ============================================================================

class ArtistFollowNewsongCard extends StatelessWidget {
  const ArtistFollowNewsongCard({
    super.key,
    required this.group,
    required this.player,
    required this.onPlay,
  });

  final ArtistFollowNewSongGroup group;
  final PlayerController player;
  final ValueChanged<Song> onPlay;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final title = group.displayTitle;
    final declaredCount = group.songCount > 0
        ? group.songCount
        : group.songs.length;
    final metaParts = <String>[
      if (group.authorName.trim().isNotEmpty) group.authorName.trim(),
      if (group.publishTime?.trim().isNotEmpty == true)
        group.publishTime!.trim(),
      if (declaredCount > 0) '$declaredCount 首新歌',
    ];
    final songs = group.songs;
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Artwork(
                url: group.coverUrl,
                size: 56,
                borderRadius: AppRadius.sm,
                icon: Icons.album_rounded,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: colorScheme.onSurface,
                      ),
                    ),
                    if (metaParts.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        metaParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (songs.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final song in songs)
              AppSongRow(
                song: song,
                player: player,
                subtitle: [
                  if (group.authorName.trim().isNotEmpty)
                    group.authorName.trim(),
                  if (song.albumName?.isNotEmpty == true) song.albumName!,
                ].join(' · '),
                onTap: () => onPlay(song),
              ),
          ] else if (group.songNames.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final name in group.songNames)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: Row(
                  children: [
                    Icon(
                      Icons.music_note_rounded,
                      size: 18,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

// ============================================================================
// 视频卡片
// ============================================================================

class ArtistVideoTile extends StatelessWidget {
  const ArtistVideoTile({super.key, required this.video, required this.onTap});

  final ArtistVideo video;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final metaParts = <String>[
      if (video.authorName?.trim().isNotEmpty == true) video.authorName!.trim(),
      if (video.tag?.trim().isNotEmpty == true) video.tag!.trim(),
      if (video.playCount != null && video.playCount! > 0)
        _playCountLabel(video.playCount!),
    ];
    return Material(
      color: colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AppRadius.md),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Artwork(
                    url: video.coverUrl,
                    size: double.infinity,
                    borderRadius: 0,
                    icon: Icons.movie_outlined,
                  ),
                  Center(
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: colorScheme.surface.withValues(alpha: .82),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.play_arrow_rounded,
                        color: colorScheme.primary,
                        size: 26,
                      ),
                    ),
                  ),
                  if (video.duration != null)
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.surface.withValues(alpha: .82),
                          borderRadius: BorderRadius.circular(AppRadius.xs),
                        ),
                        child: Text(
                          formatDuration(video.duration),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onSurface,
                            fontWeight: FontWeight.w700,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    video.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: colorScheme.onSurface,
                      height: 1.25,
                    ),
                  ),
                  if (metaParts.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      metaParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        height: 1.2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _playCountLabel(int count) {
  final text = _formatPlayCount(count);
  return '$text 次播放';
}

String _formatPlayCount(int count) {
  if (count >= 100000000) {
    final value = count / 100000000;
    final text = value.toStringAsFixed(1).replaceAll('.0', '');
    const suffix = '亿';
    return '$text$suffix';
  }
  if (count >= 10000) {
    final value = count / 10000;
    final text = value.toStringAsFixed(1).replaceAll('.0', '');
    const suffix = '万';
    return '$text$suffix';
  }
  return count.toString();
}

// ============================================================================
// 荣誉卡片
// ============================================================================

class ArtistHonourTile extends StatelessWidget {
  const ArtistHonourTile({super.key, required this.honour});

  final ArtistHonourItem honour;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final subtitle = honour.subtitle?.trim();
    final description = honour.description?.trim();
    final date = honour.date?.trim();
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Artwork(
            url: honour.iconUrl,
            size: 48,
            borderRadius: AppRadius.sm,
            icon: Icons.emoji_events_outlined,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  honour.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: colorScheme.onSurface,
                    height: 1.3,
                  ),
                ),
                if (subtitle != null && subtitle.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (description != null && description.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    description,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                ],
                if (date != null && date.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.primary.withValues(alpha: .10),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      date,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
