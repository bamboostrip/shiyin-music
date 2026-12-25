import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/playlist_extras.dart';
import '../../models/song.dart';
import '../../services/music_api.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_song_row.dart';
import '../widgets/mini_player.dart';
import '../widgets/playlist_extras_cards.dart';
import '../widgets/toast.dart';
import 'sheet_detail_page.dart';
import 'sheet_list_page.dart';

/// 曲谱合集详情：分页展示合集内曲谱（`opern_list`）与歌曲（`song_list`）。
class SheetCollectionDetailPage extends StatefulWidget {
  const SheetCollectionDetailPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.collection,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final SheetCollectionItem collection;

  @override
  State<SheetCollectionDetailPage> createState() =>
      _SheetCollectionDetailPageState();
}

class _SheetCollectionDetailPageState
    extends State<SheetCollectionDetailPage> {
  final _scrollController = ScrollController();
  final List<SheetOpernItem> _operns = [];
  final List<SheetSong> _songs = [];
  final Set<String> _opernKeys = {};
  final Set<String> _songKeys = {};

  SheetCollectionDetail? _detail;
  int? _total;
  int _page = 1;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _loadMoreFailed = false;
  bool _hasMore = false;
  bool _failed = false;
  String? _error;
  int _generation = 0;
  bool _openingSheet = false;
  bool _openingSongList = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadInitial();
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 300) {
      _loadMore();
    }
  }

  List<Song> get _playableSongs => [
    for (final song in _songs)
      if (song.hash.isNotEmpty) song.toSong(),
  ];

  Future<void> _loadInitial() async {
    final generation = ++_generation;
    setState(() {
      _isLoading = true;
      _isLoadingMore = false;
      _loadMoreFailed = false;
      _failed = false;
      _error = null;
      _hasMore = false;
    });
    try {
      final raw = await widget.api.sheetCollectionDetail(
        widget.collection.id,
        page: 1,
      );
      if (!mounted || generation != _generation) return;
      final failure = rawApiFailureMessage(raw);
      if (failure != null) throw Exception(failure);
      final detail = parseSheetCollectionDetail(raw);
      if (!mounted || generation != _generation) return;
      setState(() {
        _detail = detail;
        _operns.clear();
        _songs.clear();
        _opernKeys.clear();
        _songKeys.clear();
        for (final opern in detail.operns) {
          if (_opernKeys.add(opern.dedupeKey)) _operns.add(opern);
        }
        for (final song in detail.songs) {
          if (_songKeys.add(song.dedupeKey)) _songs.add(song);
        }
        _total = detail.total;
        _page = 2;
        final loaded = _operns.length + _songs.length;
        final rawCount = detail.operns.length + detail.songs.length;
        if (detail.isEmpty || rawCount == 0) {
          _hasMore = false;
        } else if (_total != null) {
          _hasMore = _total! > loaded;
        } else {
          // 没有 total 时按「空页/无新增」判停，避免误截断多页合集。
          _hasMore = true;
        }
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoading = false;
        _failed = true;
        _error = error.toString();
        _detail = null;
        _operns.clear();
        _songs.clear();
        _opernKeys.clear();
        _songKeys.clear();
        _hasMore = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    final generation = _generation;
    final page = _page;
    setState(() {
      _isLoadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      final raw = await widget.api.sheetCollectionDetail(
        widget.collection.id,
        page: page,
      );
      if (!mounted || generation != _generation) return;
      final failure = rawApiFailureMessage(raw);
      if (failure != null) throw Exception(failure);
      final detail = parseSheetCollectionDetail(raw);
      if (!mounted || generation != _generation) return;
      setState(() {
        var added = 0;
        for (final opern in detail.operns) {
          if (_opernKeys.add(opern.dedupeKey)) {
            _operns.add(opern);
            added++;
          }
        }
        for (final song in detail.songs) {
          if (_songKeys.add(song.dedupeKey)) {
            _songs.add(song);
            added++;
          }
        }
        final rawCount = detail.operns.length + detail.songs.length;
        if (rawCount == 0 || added == 0) {
          _hasMore = false;
        } else {
          _page = page + 1;
          final total = detail.total ?? _total;
          _total = total;
          if (total != null) {
            _hasMore = total > _operns.length + _songs.length;
          } else {
            _hasMore = true;
          }
        }
        _isLoadingMore = false;
        _loadMoreFailed = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  void _playSong(SheetSong song) {
    if (song.hash.isEmpty) {
      Toast.show('该歌曲暂无版权或已下架');
      return;
    }
    final queue = _playableSongs;
    if (queue.isEmpty) return;
    widget.player.playSong(song.toSong(), queue: queue);
  }

  void _playAll() {
    final queue = _playableSongs;
    if (queue.isEmpty) return;
    widget.player.playSong(queue.first, queue: queue);
  }

  Future<void> _openSheet(SheetOpernItem opern) async {
    if (opern.id.isEmpty) {
      Toast.show('该曲谱暂不可查看');
      return;
    }
    if (_openingSheet) return;
    _openingSheet = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SheetDetailPage(
            api: widget.api,
            auth: widget.auth,
            player: widget.player,
            sheetId: opern.id,
            source: opern.source,
            fallbackTitle: opern.opernName ?? opern.songName ?? opern.versionInfo,
            fallbackCoverUrl: opern.coverUrl ?? _detail?.coverUrl,
          ),
        ),
      );
    } finally {
      _openingSheet = false;
    }
  }

  Future<void> _openSongSheets(SheetSong song) async {
    final albumAudioId = song.albumAudioId;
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
            title: song.name,
            artist: song.artist,
            coverUrl: song.coverUrl ?? _detail?.coverUrl,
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
    final title = detail?.name ?? widget.collection.title;
    final coverUrl = detail?.coverUrl ?? widget.collection.coverUrl;
    final sourceTags =
        (detail != null && detail.tags.isNotEmpty)
            ? detail.tags
            : widget.collection.tags;
    final tags = <String>[
      if (detail?.opernType != null)
        sheetOpernTypeLabel(detail!.opernType),
      ...sourceTags,
    ];
    final uniqueTags = <String>[];
    for (final tag in tags) {
      if (tag.isNotEmpty && !uniqueTags.contains(tag)) uniqueTags.add(tag);
    }
    final author = detail?.author;
    final meta = <String>[
      if (_songs.isNotEmpty)
        '${_songs.length} 首歌曲'
      else if (detail?.total != null && detail!.total! > 0)
        '${detail.total} 首',
      if (_operns.isNotEmpty) '${_operns.length} 个曲谱',
      if (detail?.viewNum != null && detail!.viewNum! > 0)
        '${playlistExtrasFormatCount(detail.viewNum)} 次浏览',
    ];
    final info = (detail?.info != null && detail!.info!.trim().isNotEmpty)
        ? detail.info
        : widget.collection.info;

    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(title: const Text('曲谱合集')),
      body: Stack(
        children: [
          RefreshIndicator(
            onRefresh: _loadInitial,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final horizontal = constraints.maxWidth > 900
                    ? (constraints.maxWidth - 900) / 2
                    : 16.0;
                final songRowInset = horizontal > 4 ? horizontal - 4 : 0.0;
                return CustomScrollView(
                  controller: _scrollController,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    if (detail != null && !_failed)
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
                            subtitle: author,
                            coverUrl: coverUrl,
                            coverIcon: Icons.auto_stories_rounded,
                            tags: uniqueTags,
                            info: info,
                            meta: meta,
                          ),
                        ),
                      ),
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
                          onRetry: _loadInitial,
                        ),
                      )
                    else if (detail == null ||
                        (detail.operns.isEmpty &&
                            detail.songs.isEmpty &&
                            _isLoading))
                      const SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.symmetric(vertical: 56),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      )
                    else if (_operns.isEmpty && _songs.isEmpty)
                      SliverToBoxAdapter(
                        child: AppEmptyState(
                          icon: Icons.library_music_rounded,
                          title: '这个合集暂时没有曲谱或歌曲',
                          subtitle: '稍后再来看看，或点击重试',
                          action: OutlinedButton.icon(
                            key: const ValueKey(
                              'sheet-collection-detail-empty-retry',
                            ),
                            onPressed: _loadInitial,
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('重试'),
                          ),
                        ),
                      )
                    else ...[
                      if (_operns.isNotEmpty) ...[
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            horizontal,
                            14,
                            horizontal,
                            8,
                          ),
                          sliver: SliverToBoxAdapter(
                            child: PlaylistExtrasSectionIntro(
                              title: '合集曲谱',
                              subtitle: '共 ${_operns.length} 个曲谱，点开查看曲谱详情',
                            ),
                          ),
                        ),
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            horizontal,
                            0,
                            horizontal,
                            4,
                          ),
                          sliver: SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (context, index) {
                                final opern = _operns[index];
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: PlaylistExtrasSheetCard(
                                    key: ValueKey(
                                      'collection-opern-${opern.dedupeKey}',
                                    ),
                                    item: opern,
                                    fallbackCoverUrl: coverUrl,
                                    onTap: () => _openSheet(opern),
                                  ),
                                );
                              },
                              childCount: _operns.length,
                            ),
                          ),
                        ),
                      ],
                      if (_songs.isNotEmpty) ...[
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            horizontal,
                            14,
                            horizontal,
                            4,
                          ),
                          sliver: SliverToBoxAdapter(
                            child: PlaylistExtrasSectionIntro(
                              title: '合集歌曲',
                              subtitle: _songs.any((song) => song.hash.isEmpty)
                                  ? '点击播放歌曲，右侧按钮可查看该歌曲的曲谱'
                                  : '点击歌曲即可播放，右侧按钮可查看该歌曲的曲谱',
                              action: _playableSongs.isEmpty
                                  ? null
                                  : TextButton.icon(
                                      key: const ValueKey(
                                        'collection-play-all',
                                      ),
                                      onPressed: _playAll,
                                      icon: const Icon(
                                        Icons.play_arrow_rounded,
                                      ),
                                      label: const Text('播放全部'),
                                    ),
                            ),
                          ),
                        ),
                        SliverPadding(
                          padding: EdgeInsets.symmetric(
                            horizontal: songRowInset,
                          ),
                          sliver: SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (context, index) {
                                final song = _songs[index];
                                return AppSongRow(
                                  key: ValueKey(
                                    'collection-song-${song.dedupeKey}',
                                  ),
                                  song: song.toSong(),
                                  player: widget.player,
                                  unavailable: song.hash.isEmpty,
                                  onTap: () => _playSong(song),
                                  trailing: [
                                    IconButton(
                                      tooltip: '查看曲谱',
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(
                                        Icons.queue_music_rounded,
                                      ),
                                      onPressed: () => _openSongSheets(song),
                                    ),
                                  ],
                                );
                              },
                              childCount: _songs.length,
                            ),
                          ),
                        ),
                      ],
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: Center(
                            child: _isLoadingMore
                                ? const SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.2,
                                    ),
                                  )
                                : _loadMoreFailed
                                    ? Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            '加载更多失败',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                          TextButton(
                                            key: const ValueKey(
                                              'collection-load-more-retry',
                                            ),
                                            onPressed: _loadMore,
                                            child: const Text('重试'),
                                          ),
                                        ],
                                      )
                                : _hasMore
                                    ? TextButton.icon(
                                        key: const ValueKey(
                                          'collection-load-more',
                                        ),
                                        onPressed: _loadMore,
                                        icon: const Icon(
                                          Icons.expand_more_rounded,
                                        ),
                                        label: const Text('加载更多'),
                                      )
                                    : Text(
                                        '已经到底了',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: cs.onSurfaceVariant
                                              .withValues(alpha: .7),
                                        ),
                                      ),
                          ),
                        ),
                      ),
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
