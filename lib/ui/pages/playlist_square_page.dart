import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/playlist.dart';
import '../../models/playlist_extras.dart';
import '../../services/music_api.dart';
import '../widgets/app_feedback.dart';
import '../widgets/mini_player.dart';
import '../widgets/playlist_extras_cards.dart';
import '../widgets/toast.dart';
import 'playlist_detail_page.dart';
import 'sheet_collection_page.dart';
import 'sheet_detail_page.dart';

double _horizontalInset(double width) => width > 900 ? (width - 900) / 2 : 16;

/// 歌单广场 · 曲谱中心：歌单标签筛选、曲谱合集、热门曲谱、音效歌单。
class PlaylistSquarePage extends StatefulWidget {
  const PlaylistSquarePage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  @override
  State<PlaylistSquarePage> createState() => _PlaylistSquarePageState();
}

class _PlaylistSquarePageState extends State<PlaylistSquarePage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(
        title: const Text('歌单广场 · 曲谱'),
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: const [
            Tab(text: '歌单广场'),
            Tab(text: '曲谱合集'),
            Tab(text: '热门曲谱'),
            Tab(text: '音效歌单'),
          ],
        ),
      ),
      body: Stack(
        children: [
          TabBarView(
            controller: _tabController,
            children: [
              _PlaylistTagTab(
                api: widget.api,
                auth: widget.auth,
                player: widget.player,
              ),
              _SheetCollectionTab(
                api: widget.api,
                auth: widget.auth,
                player: widget.player,
              ),
              _SheetHotTab(
                api: widget.api,
                auth: widget.auth,
                player: widget.player,
              ),
              _EffectPlaylistsTab(
                api: widget.api,
                auth: widget.auth,
                player: widget.player,
              ),
            ],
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

// ============================================================================
// Tab 1：歌单标签筛选
// ============================================================================

/// 歌单标签筛选：
/// - 标签来自 `GET /playlist/tags`（分组 + `son` 叶子标签）；
/// - 选中叶子标签后调用 `recommendedPlaylists(categoryId: tagId)` 真实筛选
///   （上游 `/v2/special_recommend` 的 `categoryid` 即标签 id，已实测可用）；
/// - 「全部」走 `categoryId: 0` 默认推荐。
class _PlaylistTagTab extends StatefulWidget {
  const _PlaylistTagTab({
    required this.api,
    required this.auth,
    required this.player,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  @override
  State<_PlaylistTagTab> createState() => _PlaylistTagTabState();
}

class _PlaylistTagTabState extends State<_PlaylistTagTab>
    with AutomaticKeepAliveClientMixin<_PlaylistTagTab> {
  final _scrollController = ScrollController();
  final List<PlaylistSummary> _playlists = [];

  // 标签状态
  List<PlaylistTagGroup> _groups = const [];
  int _groupIndex = 0;
  PlaylistTagItem? _selectedTag;
  bool _tagsLoading = true;
  bool _tagsFailed = false;
  int _tagsGeneration = 0;

  // 列表状态
  int _page = 1;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  bool _loadFailed = false;
  String? _loadError;
  int _generation = 0;
  bool _openingDetail = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadTags();
    _reloadPlaylists();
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

  Future<void> _loadTags() async {
    final generation = ++_tagsGeneration;
    setState(() {
      _tagsLoading = true;
      _tagsFailed = false;
    });
    try {
      final raw = await widget.api.playlistTags();
      if (!mounted || generation != _tagsGeneration) return;
      final failure = rawApiFailureMessage(raw);
      if (failure != null) throw Exception(failure);
      final catalog = parsePlaylistTags(raw);
      if (!mounted || generation != _tagsGeneration) return;
      setState(() {
        _groups = catalog.groups;
        if (_groupIndex >= _groups.length) _groupIndex = 0;
        _tagsLoading = false;
      });
    } catch (error) {
      if (!mounted || generation != _tagsGeneration) return;
      setState(() {
        _tagsLoading = false;
        _tagsFailed = true;
      });
    }
  }

  int get _categoryId => int.tryParse(_selectedTag?.id ?? '') ?? 0;

  Future<void> _reloadPlaylists() async {
    final generation = ++_generation;
    final categoryId = _categoryId;
    setState(() {
      _isLoading = true;
      _isLoadingMore = false;
      _loadFailed = false;
      _loadError = null;
      _hasMore = true;
      _playlists.clear();
    });
    try {
      final list = await widget.api.recommendedPlaylists(
        categoryId: categoryId,
        page: 1,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _playlists
          ..clear()
          ..addAll(list);
        _page = 2;
        _hasMore = list.isNotEmpty;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoading = false;
        _loadFailed = true;
        _loadError = error.toString();
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    final generation = _generation;
    final page = _page;
    final categoryId = _categoryId;
    setState(() => _isLoadingMore = true);
    try {
      final list = await widget.api.recommendedPlaylists(
        categoryId: categoryId,
        page: page,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        if (list.isEmpty) {
          _hasMore = false;
        } else {
          final existingIds = _playlists.map((p) => p.id).toSet();
          final fresh = list
              .where((p) => !existingIds.contains(p.id))
              .toList();
          if (fresh.isEmpty) {
            _hasMore = false;
          } else {
            _playlists.addAll(fresh);
            _page++;
          }
        }
        _isLoadingMore = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() => _isLoadingMore = false);
    }
  }

  void _selectTag(PlaylistTagItem? tag) {
    if (_selectedTag?.id == tag?.id) return;
    setState(() => _selectedTag = tag);
    _reloadPlaylists();
  }

  void _selectGroup(int index) {
    if (index == _groupIndex || index < 0 || index >= _groups.length) return;
    final group = _groups[index];
    final hadTag = _selectedTag != null;
    final keepSelected =
        hadTag && group.tags.any((tag) => tag.id == _selectedTag!.id);
    setState(() {
      _groupIndex = index;
      if (!keepSelected) _selectedTag = null;
    });
    if (hadTag && !keepSelected) _reloadPlaylists();
  }

  Future<void> _openPlaylist(PlaylistSummary playlist) async {
    if (_openingDetail) return;
    _openingDetail = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PlaylistDetailPage(
            api: widget.api,
            auth: widget.auth,
            player: widget.player,
            playlist: playlist,
          ),
        ),
      );
    } finally {
      _openingDetail = false;
    }
  }

  Widget _buildTagStrip(BuildContext context, double horizontal) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final children = <Widget>[];
    if (_tagsLoading && _groups.isEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Text(
                '正在加载歌单标签…',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    } else if (_tagsFailed && _groups.isEmpty) {
      children.add(
        Row(
          children: [
            Icon(
              Icons.label_off_outlined,
              size: 18,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '歌单标签加载失败',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
            TextButton(
              key: const ValueKey('playlist-tags-retry'),
              onPressed: _loadTags,
              child: const Text('重试'),
            ),
          ],
        ),
      );
    } else if (_groups.isEmpty) {
      children.add(
        Row(
          children: [
            Expanded(
              child: Text(
                '暂无歌单标签',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
            TextButton(
              key: const ValueKey('playlist-tags-empty-retry'),
              onPressed: _loadTags,
              child: const Text('刷新标签'),
            ),
          ],
        ),
      );
    } else {
      final safeIndex = _groupIndex.clamp(0, _groups.length - 1);
      final showGroups = _groups.length > 1 || _groups.first.name.isNotEmpty;
      if (showGroups) {
        children.add(
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < _groups.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: PlaylistExtrasChoiceChip(
                      key: ValueKey('tag-group-$i'),
                      label: _groups[i].name.isEmpty ? '标签' : _groups[i].name,
                      selected: i == safeIndex,
                      onSelected: (_) => _selectGroup(i),
                    ),
                  ),
              ],
            ),
          ),
        );
        children.add(const SizedBox(height: 8));
      }
      final tags = _groups[safeIndex].tags;
      children.add(
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: PlaylistExtrasChoiceChip(
                  key: const ValueKey('playlist-tag-all'),
                  label: '全部',
                  selected: _selectedTag == null,
                  onSelected: (_) => _selectTag(null),
                ),
              ),
              for (final tag in tags)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: PlaylistExtrasChoiceChip(
                    key: ValueKey('playlist-tag-${tag.id}'),
                    label: tag.name,
                    selected: _selectedTag?.id == tag.id,
                    onSelected: (_) => _selectTag(tag),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget _buildListFooter(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: _isLoadingMore
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              )
            : _hasMore
                ? TextButton.icon(
                    key: const ValueKey('playlist-tag-load-more'),
                    onPressed: _loadMore,
                    icon: const Icon(Icons.expand_more_rounded),
                    label: const Text('加载更多'),
                  )
                : Text(
                    '没有更多歌单了',
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurfaceVariant.withValues(alpha: .7),
                    ),
                  ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // 按真实字号倍率估算卡片高度（不再截断到 1.6）：卡片文本未限幅，
    // 字号 ≥2.2 时截断估算会把固定高度撑破，按真实倍率计算即可自适应。
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    return RefreshIndicator(
      onRefresh: _reloadPlaylists,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final horizontal = _horizontalInset(constraints.maxWidth);
          final contentWidth = constraints.maxWidth - horizontal * 2;
          final crossAxisCount = contentWidth >= 840
              ? 4
              : contentWidth >= 560
                  ? 3
                  : 2;
          const spacing = 14.0;
          final itemWidth =
              (contentWidth - spacing * (crossAxisCount - 1)) /
              crossAxisCount;
          final itemExtent =
              itemWidth + 10 + 22 * textScale + 4 + 18 * textScale + 10;
          return CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: _buildTagStrip(context, horizontal),
              ),
              if (_isLoading && _playlists.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_playlists.isEmpty && _loadFailed)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: AppErrorView(
                    message: friendlyServiceErrorMessage(
                      _loadError ?? '加载失败',
                    ),
                    onRetry: _reloadPlaylists,
                  ),
                )
              else if (_playlists.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: AppEmptyState(
                    icon: Icons.library_music_rounded,
                    title: _selectedTag == null
                        ? '暂时没有推荐歌单'
                        : '「${_selectedTag!.name}」下暂时没有歌单',
                    subtitle: '换个标签试试，或点击重试',
                    action: OutlinedButton.icon(
                      key: const ValueKey('playlist-tag-empty-retry'),
                      onPressed: _reloadPlaylists,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('重试'),
                    ),
                  ),
                )
              else ...[
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 4),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossAxisCount,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: spacing,
                      mainAxisExtent: itemExtent,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final playlist = _playlists[index];
                        return PlaylistExtrasPlaylistGridCard(
                          key: ValueKey('square-playlist-${playlist.id}'),
                          playlist: playlist,
                          onTap: () => _openPlaylist(playlist),
                        );
                      },
                      childCount: _playlists.length,
                    ),
                  ),
                ),
                SliverToBoxAdapter(child: _buildListFooter(context)),
              ],
              const SliverToBoxAdapter(child: SizedBox(height: 96)),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// Tab 2：曲谱合集
// ============================================================================

class _SheetCollectionTab extends StatefulWidget {
  const _SheetCollectionTab({
    required this.api,
    required this.auth,
    required this.player,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  @override
  State<_SheetCollectionTab> createState() => _SheetCollectionTabState();
}

class _SheetCollectionTabState extends State<_SheetCollectionTab>
    with AutomaticKeepAliveClientMixin<_SheetCollectionTab> {
  List<SheetCollectionItem> _items = const [];
  bool _isLoading = true;
  bool _loadFailed = false;
  String? _loadError;
  int _generation = 0;
  bool _openingDetail = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _isLoading = true;
      _loadFailed = false;
      _loadError = null;
    });
    try {
      final raw = await widget.api.sheetCollection(position: 2);
      if (!mounted || generation != _generation) return;
      final failure = rawApiFailureMessage(raw);
      if (failure != null) throw Exception(failure);
      final items = parseSheetCollections(raw);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = items;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoading = false;
        _loadFailed = true;
        _loadError = error.toString();
        _items = const [];
      });
    }
  }

  Future<void> _openCollection(SheetCollectionItem item) async {
    if (_openingDetail) return;
    _openingDetail = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SheetCollectionDetailPage(
            api: widget.api,
            auth: widget.auth,
            player: widget.player,
            collection: item,
          ),
        ),
      );
    } finally {
      _openingDetail = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final horizontal = _horizontalInset(constraints.maxWidth);
          return CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(horizontal, 14, horizontal, 8),
                sliver: SliverToBoxAdapter(
                  child: PlaylistExtrasSectionIntro(
                    title: '曲谱合集',
                    subtitle: '按乐器与曲风整理的曲谱合集，点开即可查看合集内曲谱与歌曲',
                    action: IconButton(
                      tooltip: '刷新曲谱合集',
                      visualDensity: VisualDensity.compact,
                      onPressed: _isLoading ? null : _load,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ),
                ),
              ),
              if (_isLoading && _items.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_loadFailed)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: AppErrorView(
                    message: friendlyServiceErrorMessage(
                      _loadError ?? '加载失败',
                    ),
                    onRetry: _load,
                  ),
                )
              else if (_items.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: AppEmptyState(
                    icon: Icons.auto_stories_rounded,
                    title: '暂时没有曲谱合集',
                    subtitle: '稍后再来看看，或点击重试',
                    action: OutlinedButton.icon(
                      key: const ValueKey('sheet-collection-empty-retry'),
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('重试'),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(horizontal, 4, horizontal, 8),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final item = _items[index];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: PlaylistExtrasCollectionCard(
                            key: ValueKey(
                              'sheet-collection-${item.id}',
                            ),
                            collection: item,
                            onTap: () => _openCollection(item),
                          ),
                        );
                      },
                      childCount: _items.length,
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 96)),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// Tab 3：热门曲谱
// ============================================================================

class _SheetHotTab extends StatefulWidget {
  const _SheetHotTab({
    required this.api,
    required this.auth,
    required this.player,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  @override
  State<_SheetHotTab> createState() => _SheetHotTabState();
}

class _SheetHotTabState extends State<_SheetHotTab>
    with AutomaticKeepAliveClientMixin<_SheetHotTab> {
  List<SheetOpernItem> _items = const [];
  bool _isLoading = true;
  bool _loadFailed = false;
  String? _loadError;
  int _generation = 0;
  bool _openingDetail = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _isLoading = true;
      _loadFailed = false;
      _loadError = null;
    });
    try {
      final raw = await widget.api.sheetHot(opernType: 1);
      if (!mounted || generation != _generation) return;
      final failure = rawApiFailureMessage(raw);
      if (failure != null) throw Exception(failure);
      final items = parseSheetHot(raw);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = items;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoading = false;
        _loadFailed = true;
        _loadError = error.toString();
        _items = const [];
      });
    }
  }

  Future<void> _openSheet(SheetOpernItem item) async {
    if (item.id.isEmpty) {
      Toast.show('该曲谱暂不可查看');
      return;
    }
    if (_openingDetail) return;
    _openingDetail = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SheetDetailPage(
            api: widget.api,
            auth: widget.auth,
            player: widget.player,
            sheetId: item.id,
            source: item.source,
            fallbackTitle: item.opernName ?? item.songName,
            fallbackCoverUrl: item.coverUrl,
          ),
        ),
      );
    } finally {
      _openingDetail = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final horizontal = _horizontalInset(constraints.maxWidth);
          return CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(horizontal, 14, horizontal, 8),
                sliver: SliverToBoxAdapter(
                  child: PlaylistExtrasSectionIntro(
                    title: '热门曲谱',
                    subtitle: '大家都在弹的热门曲谱，点开查看曲谱详情与预览',
                    action: IconButton(
                      tooltip: '刷新热门曲谱',
                      visualDensity: VisualDensity.compact,
                      onPressed: _isLoading ? null : _load,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ),
                ),
              ),
              if (_isLoading && _items.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_loadFailed)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: AppErrorView(
                    message: friendlyServiceErrorMessage(
                      _loadError ?? '加载失败',
                    ),
                    onRetry: _load,
                  ),
                )
              else if (_items.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: AppEmptyState(
                    icon: Icons.library_music_rounded,
                    title: '暂时没有热门曲谱',
                    subtitle: '稍后再来看看，或点击重试',
                    action: OutlinedButton.icon(
                      key: const ValueKey('sheet-hot-empty-retry'),
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('重试'),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(horizontal, 4, horizontal, 8),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final item = _items[index];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: PlaylistExtrasSheetCard(
                            key: ValueKey(
                              'sheet-hot-${item.dedupeKey}',
                            ),
                            item: item,
                            onTap: () => _openSheet(item),
                          ),
                        );
                      },
                      childCount: _items.length,
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 96)),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
// Tab 4：音效歌单
// ============================================================================

class _EffectPlaylistsTab extends StatefulWidget {
  const _EffectPlaylistsTab({
    required this.api,
    required this.auth,
    required this.player,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  @override
  State<_EffectPlaylistsTab> createState() => _EffectPlaylistsTabState();
}

class _EffectPlaylistsTabState extends State<_EffectPlaylistsTab>
    with AutomaticKeepAliveClientMixin<_EffectPlaylistsTab> {
  static const _pageSize = 30;

  final _scrollController = ScrollController();
  final List<EffectPlaylistEntry> _items = [];
  int _page = 1;
  int? _total;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  bool _loadFailed = false;
  String? _loadError;
  bool _loadMoreFailed = false;
  int _generation = 0;
  bool _openingDetail = false;

  @override
  bool get wantKeepAlive => true;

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
    setState(() {
      _isLoading = true;
      _isLoadingMore = false;
      _loadFailed = false;
      _loadError = null;
      _loadMoreFailed = false;
      _hasMore = false;
      _page = 1;
      _items.clear();
    });
    try {
      final raw = await widget.api.playlistEffect(page: 1, pageSize: _pageSize);
      if (!mounted || generation != _generation) return;
      final failure = rawApiFailureMessage(raw);
      if (failure != null) throw Exception(failure);
      final result = parseEffectPlaylistPage(raw, pageSize: _pageSize);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items.addAll(result.items);
        _total = result.total;
        _page = 2;
        _hasMore = result.items.isNotEmpty && result.hasMore;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoading = false;
        _loadFailed = true;
        _loadError = error.toString();
        _items.clear();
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
      final raw = await widget.api.playlistEffect(
        page: page,
        pageSize: _pageSize,
      );
      if (!mounted || generation != _generation) return;
      final failure = rawApiFailureMessage(raw);
      if (failure != null) throw Exception(failure);
      final result = parseEffectPlaylistPage(raw, pageSize: _pageSize);
      if (!mounted || generation != _generation) return;
      setState(() {
        final existingIds = _items.map((e) => e.playlist.id).toSet();
        final fresh = result.items
            .where((e) => existingIds.add(e.playlist.id))
            .toList();
        if (fresh.isEmpty) {
          _hasMore = false;
        } else {
          _items.addAll(fresh);
          _page = page + 1;
          _hasMore = result.hasMore;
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

  Future<void> _openPlaylist(PlaylistSummary playlist) async {
    if (_openingDetail) return;
    _openingDetail = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PlaylistDetailPage(
            api: widget.api,
            auth: widget.auth,
            player: widget.player,
            playlist: playlist,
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
            key: const ValueKey('effect-load-more-retry'),
            onPressed: _loadMore,
            child: const Text('重试'),
          ),
        ],
      );
    } else if (_hasMore) {
      child = TextButton.icon(
        key: const ValueKey('effect-load-more'),
        onPressed: _loadMore,
        icon: const Icon(Icons.expand_more_rounded),
        label: const Text('加载更多'),
      );
    } else if (_items.isNotEmpty) {
      child = Text(
        '没有更多音效歌单了',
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
    super.build(context);
    final subtitle = (_total != null && _total! > 0)
        ? '共 $_total 个音效歌单 · 按音效场景精选编排'
        : '按音效场景精选编排的歌单';
    return RefreshIndicator(
      onRefresh: _loadFirst,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final horizontal = _horizontalInset(constraints.maxWidth);
          return CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(horizontal, 14, horizontal, 8),
                sliver: SliverToBoxAdapter(
                  child: PlaylistExtrasSectionIntro(
                    title: '音效歌单',
                    subtitle: subtitle,
                    action: IconButton(
                      tooltip: '刷新音效歌单',
                      visualDensity: VisualDensity.compact,
                      onPressed: _isLoading ? null : _loadFirst,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ),
                ),
              ),
              if (_isLoading && _items.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_loadFailed)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: AppErrorView(
                    message: friendlyServiceErrorMessage(
                      _loadError ?? '加载失败',
                    ),
                    onRetry: _loadFirst,
                  ),
                )
              else if (_items.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: AppEmptyState(
                    icon: Icons.graphic_eq_rounded,
                    title: '暂时没有音效歌单',
                    subtitle: '稍后再来看看，或点击重试',
                    action: OutlinedButton.icon(
                      key: const ValueKey('effect-empty-retry'),
                      onPressed: _loadFirst,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('重试'),
                    ),
                  ),
                )
              else ...[
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(horizontal, 4, horizontal, 4),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final entry = _items[index];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: PlaylistExtrasEffectCard(
                            key: ValueKey(
                              'effect-playlist-${entry.playlist.id}',
                            ),
                            entry: entry,
                            onTap: () => _openPlaylist(entry.playlist),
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
    );
  }
}
