import 'package:flutter/material.dart';

import '../../models/playlist.dart';
import '../../models/playlist_extras.dart';
import '../design_tokens.dart';
import 'artwork.dart';

/// 紧凑计数：12345 → 1.2万；空/非正数返回空串。
String playlistExtrasFormatCount(int? count) {
  if (count == null || count <= 0) return '';
  if (count >= 100000000) {
    return '${(count / 100000000).toStringAsFixed(1)}亿';
  }
  if (count >= 10000) return '${(count / 10000).toStringAsFixed(1)}万';
  return '$count';
}

/// 标签 / 分类 / 曲谱类型统一的单选胶囊。
class PlaylistExtrasChoiceChip extends StatelessWidget {
  const PlaylistExtrasChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.icon,
  });

  final String label;
  final bool selected;
  final ValueChanged<bool> onSelected;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ChoiceChip(
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      selected: selected,
      onSelected: onSelected,
      showCheckmark: false,
      avatar: icon == null
          ? null
          : Icon(
              icon,
              size: 16,
              color: selected ? cs.onPrimary : cs.onSurfaceVariant,
            ),
      selectedColor: cs.primary,
      backgroundColor: cs.surfaceContainerHigh,
      labelStyle: TextStyle(
        fontSize: 13,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        color: selected ? cs.onPrimary : cs.onSurfaceVariant,
      ),
      side: BorderSide(
        color: selected ? cs.primary : cs.outlineVariant.withValues(alpha: .7),
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    );
  }
}

/// 只读小标签（歌单标签 / 曲谱类型）。
class PlaylistExtrasPill extends StatelessWidget {
  const PlaylistExtrasPill({super.key, required this.label, this.icon});

  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: cs.primary),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: cs.primary,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// 歌单广场 / 音效歌单共用的歌单封面卡片（网格项；网格用 mainAxisExtent 约束高度）。
class PlaylistExtrasPlaylistGridCard extends StatelessWidget {
  const PlaylistExtrasPlaylistGridCard({
    super.key,
    required this.playlist,
    this.onTap,
  });

  final PlaylistSummary playlist;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final playCount = playlistExtrasFormatCount(playlist.playCount);
    return InkWell(
      onTap: onTap,
      mouseCursor: SystemMouseCursors.click,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: .45),
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    child: Artwork(
                      url: playlist.coverUrl,
                      size: double.infinity,
                      borderRadius: AppRadius.md,
                    ),
                  ),
                ),
                if (playCount.isNotEmpty)
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: cs.inverseSurface.withValues(alpha: .82),
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                      child: Text(
                        '▶ $playCount',
                        maxLines: 1,
                        style: TextStyle(
                          color: cs.onInverseSurface,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          height: 1.15,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            playlist.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            playlist.subtitle ?? playlist.creatorName ?? '精选歌单',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: cs.onSurfaceVariant,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }
}

/// 音效歌单卡片：封面 + 标题 + 标签 + 歌曲数 / 创建者 / 热度。
class PlaylistExtrasEffectCard extends StatelessWidget {
  const PlaylistExtrasEffectCard({super.key, required this.entry, this.onTap});

  final EffectPlaylistEntry entry;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final playlist = entry.playlist;
    final meta = <String>[
      if (playlist.songCount != null) '${playlist.songCount} 首歌曲',
      if (playlist.creatorName != null && playlist.creatorName!.isNotEmpty)
        playlist.creatorName!,
      if (playlistExtrasFormatCount(playlist.playCount).isNotEmpty)
        '${playlistExtrasFormatCount(playlist.playCount)} 播放',
    ];
    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 84,
                child: Artwork(
                  url: playlist.coverUrl,
                  size: 84,
                  borderRadius: AppRadius.md,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      playlist.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    if (entry.tags.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final tag in entry.tags.take(4))
                            PlaylistExtrasPill(label: tag),
                        ],
                      ),
                    ],
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        meta.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                color: cs.onSurfaceVariant.withValues(alpha: .75),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 曲谱条目卡片（热门曲谱 / 歌曲曲谱清单 / 合集内曲谱共用）。
class PlaylistExtrasSheetCard extends StatelessWidget {
  const PlaylistExtrasSheetCard({
    super.key,
    required this.item,
    this.onTap,
    this.fallbackTitle,
    this.fallbackCoverUrl,
  });

  final SheetOpernItem item;
  final VoidCallback? onTap;
  final String? fallbackTitle;
  final String? fallbackCoverUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final title =
        item.opernName ?? item.versionInfo ?? item.songName ??
        fallbackTitle ?? '曲谱';
    final subtitleParts = <String>[];
    final author = item.author;
    if (author != null && author.isNotEmpty && author != title) {
      subtitleParts.add(author);
    }
    final songName = item.songName;
    if (songName != null &&
        songName.isNotEmpty &&
        songName != title &&
        songName != author) {
      subtitleParts.add(songName);
    }
    final badges = <String>[
      sheetOpernTypeLabel(item.opernType),
      if (item.opernTune != null && item.opernTune!.isNotEmpty)
        '${item.opernTune}调',
      if (item.versionInfo != null &&
          item.versionInfo!.isNotEmpty &&
          item.versionInfo != title)
        item.versionInfo!,
    ];
    final meta = <String>[
      if (item.viewNum != null && item.viewNum! > 0)
        '${playlistExtrasFormatCount(item.viewNum)} 次浏览',
      if (item.avgScore != null && item.avgScore! > 0)
        '${item.avgScore!.toStringAsFixed(1)} 分',
    ];
    final cover = item.coverUrl ?? fallbackCoverUrl;
    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 68,
                child: Artwork(
                  url: cover,
                  size: 68,
                  borderRadius: AppRadius.md,
                  icon: Icons.library_music_rounded,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    if (subtitleParts.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (badges.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final badge in badges)
                            PlaylistExtrasPill(label: badge),
                        ],
                      ),
                    ],
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        meta.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                color: cs.onSurfaceVariant.withValues(alpha: .75),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 曲谱合集卡片（合集封面 + 标题 + 标签 + 预览歌曲 + 歌曲数/浏览数）。
class PlaylistExtrasCollectionCard extends StatelessWidget {
  const PlaylistExtrasCollectionCard({
    super.key,
    required this.collection,
    this.onTap,
  });

  final SheetCollectionItem collection;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final previewNames = collection.songPreview
        .map((song) => song.name)
        .where((name) => name.isNotEmpty)
        .take(3)
        .join(' / ');
    final songCount =
        collection.total ??
        (collection.songPreview.isEmpty ? null : collection.songPreview.length);
    final meta = <String>[
      if (songCount != null && songCount > 0) '$songCount 首歌曲',
      if (playlistExtrasFormatCount(collection.viewNum).isNotEmpty)
        '${playlistExtrasFormatCount(collection.viewNum)} 次浏览',
    ];
    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 92,
                child: Artwork(
                  url: collection.coverUrl,
                  size: 92,
                  borderRadius: AppRadius.md,
                  icon: Icons.auto_stories_rounded,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      collection.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    if (collection.tags.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final tag in collection.tags.take(4))
                            PlaylistExtrasPill(label: tag),
                        ],
                      ),
                    ],
                    if (previewNames.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        previewNames,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        meta.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                color: cs.onSurfaceVariant.withValues(alpha: .75),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 曲谱 / 歌单详情页的文件头占位（封面 + 标题 + 作者 + 元信息）。
class PlaylistExtrasHeaderCard extends StatelessWidget {
  const PlaylistExtrasHeaderCard({
    super.key,
    required this.title,
    this.subtitle,
    this.coverUrl,
    this.coverIcon = Icons.library_music_rounded,
    this.tags = const [],
    this.info,
    this.meta = const [],
    this.coverSize = 92,
  });

  final String title;
  final String? subtitle;
  final String? coverUrl;
  final IconData coverIcon;
  final List<String> tags;
  final String? info;
  final List<String> meta;
  final double coverSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox.square(
                dimension: coverSize,
                child: Artwork(
                  url: coverUrl,
                  size: coverSize,
                  borderRadius: AppRadius.md,
                  icon: coverIcon,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: cs.onSurface,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (tags.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final tag in tags) PlaylistExtrasPill(label: tag),
                        ],
                      ),
                    ],
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        meta.join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (info != null && info!.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              info!.trim(),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
                height: 1.45,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 分区标题 + 说明文案。
class PlaylistExtrasSectionIntro extends StatelessWidget {
  const PlaylistExtrasSectionIntro({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
  });

  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  color: cs.onSurface,
                ),
              ),
            ),
            ?action,
          ],
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            subtitle!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}
