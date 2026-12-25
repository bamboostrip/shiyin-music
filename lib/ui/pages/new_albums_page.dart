import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/album_extras.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../widgets/album_grid.dart' show resolveAlbumGridColumns;
import '../widgets/app_feedback.dart';
import '../widgets/artwork.dart';
import 'album_detail_page.dart';

/// 新碟上架页（/album/shop）：响应式专辑网格，点击进入专辑详情。
class NewAlbumsPage extends StatefulWidget {
  const NewAlbumsPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  @override
  State<NewAlbumsPage> createState() => _NewAlbumsPageState();
}

class _NewAlbumsPageState extends State<NewAlbumsPage> {
  final _scrollController = ScrollController();
  var _items = <NewAlbumItem>[];
  var _isLoading = true;
  String? _error;
  var _generation = 0;

  /// 卡片路由防重入：桌面双击会连续触发两次 onTap。
  DateTime? _lastNavAt;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _generation++;
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final raw = await widget.api.albumShop();
      if (!mounted || generation != _generation) return;
      final parsed = parseAlbumShopResponse(raw);
      if (parsed.failed) {
        if (_items.isEmpty) {
          setState(() {
            _error = parsed.message ?? '加载新碟失败';
            _isLoading = false;
          });
        } else {
          setState(() => _isLoading = false);
          _showRefreshError(parsed.message ?? '加载新碟失败');
        }
        return;
      }
      setState(() {
        _items = List.of(parsed.items);
        _isLoading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      if (_items.isEmpty) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      } else {
        setState(() => _isLoading = false);
        _showRefreshError(e.toString());
      }
    }
  }

  void _showRefreshError(String error) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(friendlyServiceErrorMessage(error))),
      );
  }

  void _openAlbum(NewAlbumItem album) {
    if (!album.canOpen) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(
        const SnackBar(content: Text('该专辑暂不支持查看详情')),
      );
      return;
    }
    final now = DateTime.now();
    final last = _lastNavAt;
    if (last != null && now.difference(last) < const Duration(milliseconds: 600)) {
      return;
    }
    _lastNavAt = now;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AlbumDetailPage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          albumId: album.albumId,
          initialTitle: album.name,
          initialCoverUrl: album.coverUrl,
          initialArtistName: album.artistName,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('新碟上架'),
        actions: [
          IconButton(
            key: const ValueKey('new_albums_refresh'),
            tooltip: '刷新',
            onPressed: _isLoading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_error != null && _items.isEmpty) {
      return AppErrorView(
        title: '新碟加载失败',
        message: friendlyServiceErrorMessage(_error!),
        onRetry: _load,
      );
    }
    if (_items.isEmpty) {
      return AppEmptyState(
        icon: Icons.album_outlined,
        title: '暂无新碟',
        subtitle: '稍后再来看看吧',
        action: FilledButton.tonalIcon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('刷新'),
        ),
      );
    }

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
    // 封面 + 专辑名(2 行) + 歌手(1 行) + 价格(1 行)：固定高度随字号放大，
    // 避免大字体下网格单元格溢出。
    final itemExtent = cellWidth + 90 * textScale;

    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              12,
              horizontalPadding,
              24,
            ),
            sliver: SliverGrid.builder(
              itemCount: _items.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                crossAxisSpacing: crossSpacing,
                mainAxisSpacing: crossSpacing,
                mainAxisExtent: itemExtent,
              ),
              itemBuilder: (context, index) {
                final album = _items[index];
                return MouseRegion(
                  cursor: album.canOpen
                      ? SystemMouseCursors.click
                      : SystemMouseCursors.basic,
                  child: _NewAlbumCard(
                    key: ValueKey('new_album_card_$index'),
                    album: album,
                    onTap: () => _openAlbum(album),
                  ),
                );
              },
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 8),
          ),
        ],
      ),
    );
  }
}

class _NewAlbumCard extends StatelessWidget {
  const _NewAlbumCard({super.key, required this.album, required this.onTap});

  final NewAlbumItem album;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        AspectRatio(
          aspectRatio: 1,
          child: Artwork(
            url: album.coverUrl,
            size: double.infinity,
            borderRadius: AppRadius.md,
            icon: Icons.album_outlined,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          album.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 13,
            height: 1.35,
          ),
        ),
        if (album.artistName.isNotEmpty)
          Text(
            album.artistName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        if (album.priceText.isNotEmpty)
          Text(
            album.priceText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              fontWeight: FontWeight.w700,
              color: colorScheme.primary,
            ),
          ),
      ],
    );

    return InkWell(
      onTap: onTap,
      mouseCursor: SystemMouseCursors.click,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: column,
    );
  }
}
