import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/playlist_extras.dart';
import '../../services/music_api.dart';
import '../widgets/app_feedback.dart';
import '../widgets/mini_player.dart';
import '../widgets/playlist_extras_cards.dart';
import '../widgets/toast.dart';
import 'sheet_detail_page.dart';

/// 歌曲曲谱清单：按 `opern_type` 筛选 + `GET /sheet/list` 分页展示该歌曲的曲谱。
class SongSheetListPage extends StatefulWidget {
  const SongSheetListPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.albumAudioId,
    required this.title,
    this.artist,
    this.coverUrl,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final String albumAudioId;
  final String title;
  final String? artist;
  final String? coverUrl;

  @override
  State<SongSheetListPage> createState() => _SongSheetListPageState();
}

class _SongSheetListPageState extends State<SongSheetListPage> {
  static const _pageSize = 30;

  final _scrollController = ScrollController();
  final List<SheetOpernItem> _items = [];
  SheetSong? _song;
  int? _total;
  int _opernType = 0;
  int _page = 1;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  bool _failed = false;
  bool _loadMoreFailed = false;
  String? _error;
  int _generation = 0;
  bool _openingDetail = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadFirst();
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

  Future<void> _loadFirst() async {
    final generation = ++_generation;
    final opernType = _opernType;
    setState(() {
      _isLoading = true;
      _isLoadingMore = false;
      _failed = false;
      _loadMoreFailed = false;
      _error = null;
      _hasMore = false;
      _items.clear();
      _page = 2;
    });
    try {
      final raw = await widget.api.sheetList(
        albumAudioId: widget.albumAudioId,
        opernType: opernType,
        page: 1,
        pageSize: _pageSize,
      );
      if (!mounted || generation != _generation) return;
      final failure = rawApiFailureMessage(raw);
      if (failure != null) throw Exception(failure);
      final result = parseSheetList(raw);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items.addAll(result.items);
        _song = result.song ?? _song;
        _total = result.total;
        _isLoading = false;
        _hasMore = result.items.isNotEmpty &&
            (result.total != null
                ? result.items.length < result.total!
                : result.items.length >= _pageSize);
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoading = false;
        _failed = true;
        _error = error.toString();
        _items.clear();
        _hasMore = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    final generation = _generation;
    final page = _page;
    final opernType = _opernType;
    setState(() {
      _isLoadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      final raw = await widget.api.sheetList(
        albumAudioId: widget.albumAudioId,
        opernType: opernType,
        page: page,
        pageSize: _pageSize,
      );
      if (!mounted || generation != _generation) return;
      final failure = rawApiFailureMessage(raw);
      if (failure != null) throw Exception(failure);
      final result = parseSheetList(raw);
      if (!mounted || generation != _generation) return;
      setState(() {
        final existing = _items.map((item) => item.dedupeKey).toSet();
        final fresh = result.items
            .where((item) => existing.add(item.dedupeKey))
            .toList();
        if (fresh.isEmpty) {
          _hasMore = false;
        } else {
          _items.addAll(fresh);
          _page = page + 1;
          final total = result.total ?? _total;
          _total = total;
          _hasMore = total != null
              ? _items.length < total
              : result.items.length >= _pageSize;
        }
        _isLoadingMore = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  void _selectOpernType(int value) {
    if (value == _opernType) return;
    setState(() => _opernType = value);
    _loadFirst();
  }

  void _playSong() {
    final song = _song;
    if (song == null || song.hash.isEmpty) return;
    final track = song.toSong();
    widget.player.playSong(track, queue: [track]);
  }

  Future<void> _openSheet(SheetOpernItem item) async {
    if (item.id.isEmpty) {
      Toast.show('该曲谱暂不可查看');
      return;
    }
    if (_openingDetail) return;
    _openingDetail = true;
    final fallbackCover = widget.coverUrl ?? _song?.coverUrl;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SheetDetailPage(
            api: widget.api,
            auth: widget.auth,
            player: widget.player,
            sheetId: item.id,
            source: item.source,
            fallbackTitle: item.versionInfo ?? item.opernName ?? widget.title,
            fallbackCoverUrl: item.coverUrl ?? fallbackCover,
          ),
        ),
      );
    } finally {
      _openingDetail = false;
    }
  }

  Widget _buildFooter(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final Widget child;
    if (_isLoadingMore) {
      child = const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2.2),
      );
    } else if (_loadMoreFailed) {
      child = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '加载更多失败',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          TextButton(
            key: const ValueKey('sheet-list-load-more-retry'),
            onPressed: _loadMore,
            child: const Text('重试'),
          ),
        ],
      );
    } else if (_hasMore) {
      child = TextButton.icon(
        key: const ValueKey('sheet-list-load-more'),
        onPressed: _loadMore,
        icon: const Icon(Icons.expand_more_rounded),
        label: const Text('加载更多'),
      );
    } else if (_items.isNotEmpty) {
      child = Text(
        '没有更多曲谱了',
        style: TextStyle(
          fontSize: 12,
          color: cs.onSurfaceVariant.withValues(alpha: .7),
        ),
      );
    } else {
      child = const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cover = widget.coverUrl ?? _song?.coverUrl;
    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(title: const Text('歌曲曲谱')),
      body: Stack(
        children: [
          RefreshIndicator(
            onRefresh: _loadFirst,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final horizontal = constraints.maxWidth > 900
                    ? (constraints.maxWidth - 900) / 2
                    : 16.0;
                return CustomScrollView(
                  controller: _scrollController,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 4),
                      sliver: SliverToBoxAdapter(
                        child: PlaylistExtrasHeaderCard(
                          title: widget.title,
                          subtitle: widget.artist,
                          coverUrl: cover,
                          coverSize: 64,
                          coverIcon: Icons.music_note_rounded,
                        ),
                      ),
                    ),
                    if (_song != null && _song!.hash.isNotEmpty)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          horizontal,
                          10,
                          horizontal,
                          0,
                        ),
                        sliver: SliverToBoxAdapter(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: FilledButton.tonalIcon(
                              key: const ValueKey('sheet-list-play-song'),
                              onPressed: _playSong,
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: const Text('播放歌曲'),
                            ),
                          ),
                        ),
                      ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          horizontal,
                          12,
                          horizontal,
                          4,
                        ),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final option in sheetOpernFilterOptions)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: PlaylistExtrasChoiceChip(
                                    key: ValueKey(
                                      'sheet-list-type-${option.value}',
                                    ),
                                    label: option.label,
                                    selected: _opernType == option.value,
                                    onSelected: (_) =>
                                        _selectOpernType(option.value),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (_isLoading && _items.isEmpty)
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
                          onRetry: _loadFirst,
                        ),
                      )
                    else if (_items.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: AppEmptyState(
                          icon: Icons.library_music_rounded,
                          title: '暂无该歌曲的曲谱',
                          subtitle: '切换其他曲谱类型看看，或稍后重试',
                          action: OutlinedButton.icon(
                            key: const ValueKey('sheet-list-empty-retry'),
                            onPressed: _loadFirst,
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('重试'),
                          ),
                        ),
                      )
                    else ...[
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          horizontal,
                          8,
                          horizontal,
                          4,
                        ),
                        sliver: SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (context, index) {
                              final item = _items[index];
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: PlaylistExtrasSheetCard(
                                  key: ValueKey(
                                    'sheet-list-item-${item.dedupeKey}',
                                  ),
                                  item: item,
                                  fallbackTitle: widget.title,
                                  fallbackCoverUrl: cover,
                                  onTap: () => _openSheet(item),
                                ),
                              );
                            },
                            childCount: _items.length,
                          ),
                        ),
                      ),
                      SliverToBoxAdapter(child: _buildFooter(context)),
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
