import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/playlist_extras.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../widgets/app_feedback.dart';
import '../widgets/artwork.dart';
import '../widgets/mini_player.dart';
import '../widgets/playlist_extras_cards.dart';
import '../widgets/toast.dart';
import 'sheet_list_page.dart';

/// 曲谱详情：`GET /sheet/detail`，展示曲谱元信息、预览图，并支持播放关联歌曲
/// 与跳转该歌曲的全部曲谱清单。
class SheetDetailPage extends StatefulWidget {
  const SheetDetailPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.sheetId,
    this.source,
    this.fallbackTitle,
    this.fallbackCoverUrl,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final String sheetId;
  final String? source;
  final String? fallbackTitle;
  final String? fallbackCoverUrl;

  @override
  State<SheetDetailPage> createState() => _SheetDetailPageState();
}

class _SheetDetailPageState extends State<SheetDetailPage> {
  SheetDetail? _detail;
  bool _isLoading = false;
  bool _failed = false;
  String? _error;
  int _generation = 0;
  bool _openingSongList = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _isLoading = true;
      _failed = false;
      _error = null;
    });
    try {
      final raw = await widget.api.sheetDetail(
        widget.sheetId,
        source: widget.source,
      );
      if (!mounted || generation != _generation) return;
      final failure = rawApiFailureMessage(raw);
      if (failure != null) throw Exception(failure);
      final detail = parseSheetDetail(raw);
      if (!mounted || generation != _generation) return;
      setState(() {
        _detail = detail;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoading = false;
        _failed = true;
        _error = error.toString();
      });
    }
  }

  void _playSong() {
    final song = _detail?.song;
    if (song == null || song.hash.isEmpty) {
      Toast.show('该歌曲暂无音源');
      return;
    }
    final track = song.toSong();
    widget.player.playSong(track, queue: [track]);
  }

  Future<void> _openSongSheets() async {
    final detail = _detail;
    final song = detail?.song;
    final albumAudioId = song?.albumAudioId;
    if (albumAudioId == null || albumAudioId.isEmpty) {
      Toast.show('该歌曲暂无曲谱信息');
      return;
    }
    if (_openingSongList) return;
    _openingSongList = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SongSheetListPage(
            api: widget.api,
            auth: widget.auth,
            player: widget.player,
            albumAudioId: albumAudioId,
            title: song?.name ?? detail?.name ?? widget.fallbackTitle ?? '歌曲',
            artist: song?.artist ?? detail?.author,
            coverUrl: song?.coverUrl ??
                detail?.coverUrl ??
                widget.fallbackCoverUrl,
          ),
        ),
      );
    } finally {
      _openingSongList = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final detail = _detail;
    final title =
        detail?.name ?? widget.fallbackTitle ?? detail?.song?.name ?? '曲谱';
    final coverUrl = detail?.coverUrl ?? widget.fallbackCoverUrl;
    final song = detail?.song;
    final subtitleParts = <String>[];
    if (song != null && song.name.isNotEmpty && song.name != title) {
      subtitleParts.add(song.name);
    }
    final author = detail?.author;
    if (author != null && author.isNotEmpty && author != title) {
      subtitleParts.add(author);
    }
    final publisher = detail?.publisherName;
    if (publisher != null &&
        publisher.isNotEmpty &&
        publisher != author &&
        publisher != title) {
      subtitleParts.add('发布者：$publisher');
    }
    final rawTags = <String>[
      if (detail != null) sheetOpernTypeLabel(detail.opernType),
      if (detail?.tune != null && detail!.tune!.isNotEmpty)
        '选调 ${detail.tune}',
      if (detail?.versionInfo != null &&
          detail!.versionInfo!.isNotEmpty &&
          detail.versionInfo != title)
        detail.versionInfo!,
      if ((detail?.aiOpernCount ?? 0) > 0) 'AI 曲谱',
      if (detail?.previewUrl != null &&
          detail!.previewUrl!.isNotEmpty &&
          (detail.pics.isEmpty))
        '支持在线预览',
    ];
    final tags = <String>[];
    for (final tag in rawTags) {
      if (tag.isNotEmpty && !tags.contains(tag)) tags.add(tag);
    }
    final meta = <String>[
      if (detail?.viewNum != null && detail!.viewNum! > 0)
        '${playlistExtrasFormatCount(detail.viewNum)} 次浏览',
      if (detail?.avgScore != null && detail!.avgScore! > 0)
        '${detail.avgScore!.toStringAsFixed(1)} 分',
      if (detail?.releasedAt != null && detail!.releasedAt!.isNotEmpty)
        detail.releasedAt!,
    ];

    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(title: const Text('曲谱详情')),
      body: Stack(
        children: [
          RefreshIndicator(
            onRefresh: _load,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final horizontal = constraints.maxWidth > 900
                    ? (constraints.maxWidth - 900) / 2
                    : 16.0;
                return CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    if (_isLoading && detail == null)
                      const SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (_failed)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: AppErrorView(
                          message: friendlyServiceErrorMessage(
                            _error ?? '加载失败',
                          ),
                          onRetry: _load,
                        ),
                      )
                    else if (detail == null || detail.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: AppEmptyState(
                          icon: Icons.library_music_rounded,
                          title: '暂无曲谱信息',
                          subtitle: '曲谱可能已下架或暂不可查看，稍后再试',
                          action: OutlinedButton.icon(
                            key: const ValueKey('sheet-detail-empty-retry'),
                            onPressed: _load,
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('重试'),
                          ),
                        ),
                      )
                    else ...[
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          horizontal,
                          12,
                          horizontal,
                          4,
                        ),
                        sliver: SliverToBoxAdapter(
                          child: PlaylistExtrasHeaderCard(
                            title: title,
                            subtitle: subtitleParts.isEmpty
                                ? null
                                : subtitleParts.join(' · '),
                            coverUrl: coverUrl,
                            coverIcon: Icons.library_music_rounded,
                            tags: tags,
                            meta: meta,
                            coverSize: 104,
                          ),
                        ),
                      ),
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          horizontal,
                          12,
                          horizontal,
                          4,
                        ),
                        sliver: SliverToBoxAdapter(
                          child: Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            children: [
                              if (song != null)
                                FilledButton.icon(
                                  key: const ValueKey('sheet-detail-play'),
                                  onPressed: detail.hasPlayableSong
                                      ? _playSong
                                      : null,
                                  icon: const Icon(Icons.play_arrow_rounded),
                                  label: Text(
                                    detail.hasPlayableSong ? '播放歌曲' : '暂无音源',
                                  ),
                                ),
                              if (song?.albumAudioId != null &&
                                  song!.albumAudioId!.isNotEmpty)
                                OutlinedButton.icon(
                                  key: const ValueKey(
                                    'sheet-detail-song-sheets',
                                  ),
                                  onPressed: _openSongSheets,
                                  icon: const Icon(Icons.queue_music_rounded),
                                  label: const Text('查看该歌曲全部曲谱'),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (detail.pics.isNotEmpty) ...[
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            horizontal,
                            16,
                            horizontal,
                            0,
                          ),
                          sliver: SliverToBoxAdapter(
                            child: PlaylistExtrasSectionIntro(
                              title: '曲谱预览',
                              subtitle: '共 ${detail.pics.length} 张预览图',
                            ),
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              horizontal,
                              10,
                              horizontal,
                              4,
                            ),
                            child: SizedBox(
                              height: 190,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: detail.pics.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(width: 10),
                                itemBuilder: (context, index) {
                                  final url = detail.pics[index];
                                  return AspectRatio(
                                    aspectRatio: 3 / 4,
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.md,
                                      ),
                                      child: Artwork(
                                        url: url,
                                        size: double.infinity,
                                        borderRadius: AppRadius.md,
                                        icon: Icons.image_outlined,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ] else if (detail.previewUrl != null &&
                          detail.previewUrl!.isNotEmpty) ...[
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            horizontal,
                            16,
                            horizontal,
                            0,
                          ),
                          sliver: SliverToBoxAdapter(
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(
                                  AppRadius.lg,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.open_in_new_rounded,
                                    size: 20,
                                    color: cs.primary,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '该曲谱提供在线预览，完整内容请前往酷狗音乐查看',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            color: cs.onSurfaceVariant,
                                            height: 1.4,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                    const SliverToBoxAdapter(child: SizedBox(height: 96)),
                  ],
                );
              },
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: MediaQuery.paddingOf(context).bottom + 10,
            child: MiniPlayerSlot(player: widget.player, auth: widget.auth),
          ),
        ],
      ),
    );
  }
}
