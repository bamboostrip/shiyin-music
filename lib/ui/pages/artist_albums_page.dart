import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../../services/music_api.dart';
import '../widgets/album_grid.dart';
import 'playlist_detail_page.dart';

/// 歌手全部专辑页（issue #188：歌手页只显示最早 20 张且无法展开）。
///
/// 独立网格页按页加载，避免把超长网格塞进歌手详情页的滚动流：
/// - 首屏直接复用歌手页已加载的专辑，无二次等待；
/// - 滚动到底按页拉取（接口 `/artist/albums` 原生支持 page/pagesize）；
/// - 分页结束由 [ArtistAlbumPage.hasMore]（total / extra.page_total）判定；
/// - 按 id 去重，翻页期间歌手上新不会产生重复卡片；
/// - 刷新自增代次作废在途分页请求，避免旧响应回写列表/推进页码。
class ArtistAlbumsPage extends StatefulWidget {
  const ArtistAlbumsPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.artistId,
    required this.artistName,
    this.initialAlbums = const [],
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final String artistId;
  final String artistName;

  /// 歌手页已加载的专辑，用于首屏秒开。
  final List<ArtistAlbum> initialAlbums;

  @override
  State<ArtistAlbumsPage> createState() => _ArtistAlbumsPageState();
}

class _ArtistAlbumsPageState extends State<ArtistAlbumsPage> {
  static const _pageSize = 30;

  final _scrollController = ScrollController();
  final _albums = <ArtistAlbum>[];
  final _seenIds = <String>{};

  var _nextPage = 1;
  var _hasMore = true;
  var _isLoading = false;
  VoidCallback? _retryLoad;
  var _generation = 0;

  /// 专辑卡片路由防重入时间戳（桌面双击会连触两次 onTap，与歌手页同口径）。
  DateTime? _lastAlbumNavAt;

  @override
  void initState() {
    super.initState();
    for (final album in widget.initialAlbums) {
      if (_seenIds.add(album.id)) _albums.add(album);
    }
    _scrollController.addListener(_onScroll);
    _loadNextPage();
  }

  @override
  void dispose() {
    _generation++;
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients || _retryLoad != null) return;
    final position = _scrollController.position;
    if (position.hasContentDimensions && position.extentAfter <= 600) {
      _loadNextPage();
    }
  }

  Future<void> _loadNextPage() async {
    if (_isLoading || !_hasMore) return;
    await _loadPage(_nextPage);
  }

  Future<void> _loadPage(int requestPage, {bool replace = false}) async {
    final generation = ++_generation;
    setState(() {
      _isLoading = true;
      _retryLoad = null;
    });
    try {
      final page = await widget.api.artistAlbumsPage(
        widget.artistId,
        page: requestPage,
        pageSize: _pageSize,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        if (replace) {
          _albums.clear();
          _seenIds.clear();
        }
        for (final album in page.albums) {
          if (_seenIds.add(album.id)) _albums.add(album);
        }
        _hasMore = page.hasMore;
        _nextPage = requestPage + 1;
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoading = false;
        _retryLoad = () => _loadPage(requestPage, replace: replace);
      });
    }
  }

  Future<void> _refresh() => _loadPage(1, replace: true);

  void _openAlbum(ArtistAlbum album) {
    // 路由防重入：桌面端双击会连续触发两次 onTap，600ms 内只 push 一次。
    final now = DateTime.now();
    final last = _lastAlbumNavAt;
    if (last != null &&
        now.difference(last) < const Duration(milliseconds: 600)) {
      return;
    }
    _lastAlbumNavAt = now;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlaylistDetailPage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          playlist: PlaylistSummary(
            id: album.id,
            title: album.name,
            subtitle: album.authorName ?? widget.artistName,
            coverUrl: album.coverUrl,
            // 标记专辑侧 ID，使专辑详情走 albumId/sourceListId 分支。
            sourceListId: album.id,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final horizontalPadding = size.width >= 560 ? 24.0 : 16.0;
    const crossSpacing = 14.0;
    final contentWidth = math.max(0.0, size.width - horizontalPadding * 2);
    final columns = resolveAlbumGridColumns(contentWidth);
    final cellWidth = math.max(
      1.0,
      (contentWidth - crossSpacing * (columns - 1)) / columns,
    );
    final textScale = MediaQuery.textScalerOf(context).scale(13.0) / 13.0;
    final itemExtent = albumGridCellExtent(cellWidth, textScale: textScale);
    final footer = _buildFooter(context);

    return Scaffold(
      appBar: AppBar(title: Text('${widget.artistName} 的专辑')),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: CustomScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (_albums.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  12,
                  horizontalPadding,
                  24,
                ),
                sliver: SliverGrid.builder(
                  itemCount: _albums.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: crossSpacing,
                    mainAxisSpacing: crossSpacing,
                    mainAxisExtent: itemExtent,
                  ),
                  itemBuilder: (context, index) {
                    final album = _albums[index];
                    return MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: AlbumGridCard(
                        album: album,
                        onTap: () => _openAlbum(album),
                      ),
                    );
                  },
                ),
              ),
            if (footer != null)
              if (_albums.isEmpty)
                SliverFillRemaining(hasScrollBody: false, child: footer)
              else
                SliverToBoxAdapter(child: footer),
          ],
        ),
      ),
    );
  }

  Widget? _buildFooter(BuildContext context) {
    final retry = _retryLoad;
    if (_isLoading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: SizedBox.square(
            dimension: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (retry != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('专辑加载失败'),
            TextButton(onPressed: retry, child: const Text('重试')),
          ],
        ),
      );
    }
    if (_hasMore) {
      return Center(
        child: TextButton(
          onPressed: _loadNextPage,
          child: const Text('加载更多专辑'),
        ),
      );
    }
    if (_albums.isNotEmpty) return null;
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.album_outlined, size: 48, color: color),
          const SizedBox(height: 12),
          Text('暂无专辑', style: TextStyle(color: color)),
        ],
      ),
    );
  }
}
