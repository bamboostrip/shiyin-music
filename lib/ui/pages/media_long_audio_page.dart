import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../models/media_extras.dart';
import '../../models/song.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../widgets/app_feedback.dart';
import '../widgets/artwork.dart';
import '../widgets/media_paged_view.dart';
import '../widgets/media_section_widgets.dart';

/// 长音频专辑详情页：专辑信息 + 分页章节列表 + 播放闭环。
///
/// 数据来源：
/// - 头部：`longAudioAlbumDetail(albumId)`（独立加载，失败保留入口带来的
///   [initial] 并给出重试入口，不影响下方章节列表）；
/// - 章节：`longAudioAlbumAudios(albumId, page, pageSize)` 分页，四态 /
///   下拉刷新 / 加载更多 / 失败重试 / 跨页去重 / 旧响应丢弃由
///   [MediaPagedView] 统一处理；
/// - 点击可播放章节经 `player.playSong(song, queue: ...)` 播放，无 hash
///   的章节置灰降级（不崩溃）。
class MediaLongAudioAlbumPage extends StatefulWidget {
  const MediaLongAudioAlbumPage({
    super.key,
    required this.api,
    required this.player,
    required this.albumId,
    this.initial,
    this.pageSize = 30,
  });

  final MusicApi api;
  final PlayerController player;
  final String albumId;
  final MediaAlbum? initial;
  final int pageSize;

  @override
  State<MediaLongAudioAlbumPage> createState() =>
      _MediaLongAudioAlbumPageState();
}

class _MediaLongAudioAlbumPageState extends State<MediaLongAudioAlbumPage> {
  MediaAlbum? _detail;
  bool _detailLoading = false;
  String? _detailError;
  int _detailGen = 0;

  @override
  void initState() {
    super.initState();
    _detail = widget.initial;
    _loadDetail();
  }

  @override
  void dispose() {
    _detailGen++;
    super.dispose();
  }

  Future<void> _loadDetail({bool silent = false}) async {
    final gen = ++_detailGen;
    if (!silent) {
      setState(() {
        _detailLoading = true;
        _detailError = null;
      });
    }
    try {
      final raw = await widget.api.longAudioAlbumDetail(widget.albumId);
      if (!mounted || gen != _detailGen) return;
      final parsed = parseMediaAlbumDetail(raw, fallbackId: widget.albumId);
      if (parsed.failed) {
        setState(() {
          _detailLoading = false;
          _detailError = parsed.error ?? '加载失败';
        });
        return;
      }
      setState(() {
        _detailLoading = false;
        _detailError = null;
        final fresh = parsed.data;
        if (fresh != null) {
          _detail = _mergeAlbum(fresh, _detail);
        }
      });
    } catch (error) {
      if (!mounted || gen != _detailGen) return;
      setState(() {
        _detailLoading = false;
        _detailError = error.toString();
      });
    }
  }

  static MediaAlbum _mergeAlbum(MediaAlbum fresh, MediaAlbum? fallback) {
    if (fallback == null) return fresh;
    return MediaAlbum(
      id: fresh.id.isNotEmpty ? fresh.id : fallback.id,
      title: fresh.title == '未命名专辑' ? fallback.title : fresh.title,
      author: fresh.author ?? fallback.author,
      coverUrl: fresh.coverUrl ?? fallback.coverUrl,
      intro: fresh.intro ?? fallback.intro,
      category: fresh.category ?? fallback.category,
      trackCount: fresh.trackCount ?? fallback.trackCount,
      playCount: fresh.playCount ?? fallback.playCount,
      updateTime: fresh.updateTime ?? fallback.updateTime,
      tags: fresh.tags.isNotEmpty ? fresh.tags : fallback.tags,
      isVip: fresh.isVip || fallback.isVip,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final album = _detail;
    final rawTitle = album?.title.trim() ?? '';
    final title = rawTitle.isNotEmpty ? rawTitle : '长音频专辑';
    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
      ),
      body: MediaPagedView<Song>(
        refreshIndicatorKey: const ValueKey('media_long_audio_refresh'),
        fetch: (page, pageSize) => widget.api.longAudioAlbumAudios(
          widget.albumId,
          page: page,
          pageSize: pageSize,
        ),
        parse: parseMediaSongResult,
        pageSize: widget.pageSize,
        emptyIcon: Icons.headphones_outlined,
        emptyTitle: '暂无音频章节',
        emptySubtitle: '这张长音频专辑暂时没有可播放的内容，下拉可刷新',
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        leading: _buildHeader(context),
        onRefresh: () => _loadDetail(silent: true),
        keyOf: (song) => song.hash.isNotEmpty
            ? 'h:${song.hash}'
            : (song.albumAudioId ?? song.id),
        itemBuilder: (context, song, index, items) => MediaSongRow(
          song: song,
          queue: items,
          player: widget.player,
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final album = _detail;
    if (album == null) {
      if (_detailError != null && !_detailLoading) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: MediaInlineRetry(
            message:
                '专辑信息加载失败，${friendlyServiceErrorMessage(_detailError!)}',
            onRetry: () => _loadDetail(),
          ),
        );
      }
      return const SizedBox.shrink();
    }
    final author = album.author?.trim() ?? '';
    final meta = mediaMetaLine([
      album.category,
      if (album.trackCount != null && album.trackCount! > 0)
        '${album.trackCount} 集',
      album.updateTime,
    ]);
    final intro = album.intro?.trim() ?? '';
    final tags = album.tags
        .map((tag) => tag.trim())
        .where((tag) => tag.isNotEmpty)
        .take(4)
        .toList(growable: false);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Artwork(
                url: album.coverUrl,
                size: 104,
                borderRadius: AppRadius.lg,
                icon: Icons.headphones_rounded,
                highRes: true,
              ),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      album.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        height: 1.25,
                      ),
                    ),
                    if (author.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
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
                    if (album.isVip || tags.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          if (album.isVip)
                            const MediaTagChip(label: 'VIP', highlighted: true),
                          for (final tag in tags) MediaTagChip(label: tag),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (intro.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              intro,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
          if (_detailLoading) ...[
            const SizedBox(height: AppSpacing.sm),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.xs),
              child: LinearProgressIndicator(
                minHeight: 2,
                color: colorScheme.primary,
                backgroundColor: colorScheme.surfaceContainerHighest,
              ),
            ),
          ],
          if (_detailError != null && !_detailLoading) ...[
            const SizedBox(height: AppSpacing.sm),
            MediaInlineRetry(
              message:
                  '专辑详情刷新失败，${friendlyServiceErrorMessage(_detailError!)}',
              onRetry: () => _loadDetail(),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
        ],
      ),
    );
  }
}
