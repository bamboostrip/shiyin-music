import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/album_extras.dart';
import '../../models/music_models.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../form_factor.dart';
import '../player/song_tap_handler.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_section.dart';
import '../widgets/app_song_row.dart';
import '../widgets/artwork.dart';
import '../widgets/mini_player.dart';
import '../widgets/song_action_sheets.dart';

/// 专辑详情页：展示完整专辑信息（封面 / 歌手 / 发行时间 / 语言 / 公司 /
/// 简介 / 歌曲列表），支持收藏/取消收藏专辑，歌曲可点播。
///
/// 数据来源：
/// - 专辑信息走 albumInfo（/album），容错解析真实字段与多层 data 包裹；
/// - 曲目优先使用 albumInfo 响应内自带的 songs；未携带时走 albumSongsPageAll
///   （/album/songs）补全。曲目加载失败只降级歌曲区，不影响专辑信息展示；
/// - 与旧专辑页一致：保留无 hash 的下架/无版权曲目，按播放器「显示已下架
///   歌曲」设置置灰展示、不可播放（默认只展示可播放曲目）。
class AlbumDetailPage extends StatefulWidget {
  const AlbumDetailPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.albumId,
    this.initialTitle,
    this.initialCoverUrl,
    this.initialArtistName,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final String albumId;

  /// 入口已持有的专辑名/封面/歌手（加载期间占位，并用于补全缺失字段）。
  final String? initialTitle;
  final String? initialCoverUrl;
  final String? initialArtistName;

  @override
  State<AlbumDetailPage> createState() => _AlbumDetailPageState();
}

class _AlbumDetailPageState extends State<AlbumDetailPage> {
  /// 接口原始顺序的全部曲目（含无 hash 的下架/无版权曲目）。
  final _orderedSongs = <Song>[];
  AlbumDetailInfo? _info;
  var _isLoading = true;
  String? _error;
  var _isLoadingSongs = false;
  String? _songsError;
  var _unavailableCount = 0;
  var _showUnavailableSongs = false;
  var _isMutating = false;
  var _generation = 0;

  @override
  void initState() {
    super.initState();
    _showUnavailableSongs = _readShowUnavailableSongs();
    widget.auth.addListener(_onAuthChanged);
    widget.player.addListener(_onPlayerChanged);
    _loadAll();
  }

  @override
  void dispose() {
    widget.auth.removeListener(_onAuthChanged);
    widget.player.removeListener(_onPlayerChanged);
    _generation++;
    super.dispose();
  }

  void _onAuthChanged() {
    if (mounted) setState(() {});
  }

  /// 只关心「显示已下架歌曲」设置变化，其余播放通知（进度/播放态）由行内
  /// AnimatedBuilder 自行处理，避免整页高频重建。
  void _onPlayerChanged() {
    if (!mounted) return;
    final show = _readShowUnavailableSongs();
    if (show == _showUnavailableSongs) return;
    setState(() => _showUnavailableSongs = show);
  }

  bool _readShowUnavailableSongs() {
    try {
      return widget.player.showUnavailableSongs;
    } catch (_) {
      return false;
    }
  }

  bool get _isLoggedIn {
    try {
      return widget.auth.isLoggedIn;
    } catch (_) {
      return false;
    }
  }

  String? _readAuthError() {
    try {
      return widget.auth.errorMessage;
    } catch (_) {
      return null;
    }
  }

  String get _resolvedAlbumId {
    final id = _info?.id ?? '';
    return id.isNotEmpty ? id : widget.albumId;
  }

  PlaylistSummary? _findCollectedAlbum() {
    try {
      return widget.auth.findCollectedAlbum(_resolvedAlbumId);
    } catch (_) {
      return null;
    }
  }

  String get _displayName {
    final infoName = _info?.name ?? '';
    if (infoName.isNotEmpty) return infoName;
    final initial = widget.initialTitle?.trim() ?? '';
    return initial.isNotEmpty ? initial : '专辑详情';
  }

  String? get _displayCover {
    final infoCover = _info?.coverUrl;
    if (infoCover != null && infoCover.isNotEmpty) return infoCover;
    final initial = widget.initialCoverUrl?.trim() ?? '';
    return initial.isNotEmpty ? initial : null;
  }

  String get _displayArtist {
    final infoArtist = _info?.artistName ?? '';
    if (infoArtist.isNotEmpty) return infoArtist;
    return widget.initialArtistName?.trim() ?? '';
  }

  List<Song> get _playableSongs =>
      _orderedSongs.where((song) => song.hash.isNotEmpty).toList();

  List<Song> get _visibleSongs =>
      _showUnavailableSongs ? _orderedSongs : _playableSongs;

  void _showMessage(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String? _resolveSingerId() {
    final fromInfo = _info?.artistId;
    if (fromInfo != null && fromInfo.isNotEmpty) return fromInfo;
    for (final song in _orderedSongs) {
      if (song.artists.isEmpty) continue;
      final id = song.artists.first.id;
      if (id.isNotEmpty) return id;
    }
    return null;
  }

  /// 收藏 / 取消收藏专辑（复用 AuthController.collectAlbum /
  /// deleteOrUncollectPlaylist，与旧专辑详情页同一条上游路径）。
  Future<void> _toggleCollect() async {
    if (_isMutating) return;
    if (!_isLoggedIn) {
      _showMessage('请先登录后再收藏专辑');
      return;
    }
    final albumId = _resolvedAlbumId;
    if (albumId.isEmpty) {
      _showMessage('无法收藏：缺少专辑 id');
      return;
    }
    final existing = _findCollectedAlbum();
    setState(() => _isMutating = true);
    try {
      if (existing != null) {
        await widget.auth.deleteOrUncollectPlaylist(existing);
      } else {
        var singerId = _resolveSingerId();
        if (singerId == null) {
          // 与旧专辑页一致：缺歌手 id 时现拉一次专辑详情补全
          // （漏传歌手 id 会被上游 30252 拒绝）。
          try {
            singerId = (await widget.api.albumDetail(albumId))?.authorId;
          } catch (_) {
            // 拉不到就不带该字段，交给上游判定。
          }
        }
        if (!mounted) return;
        await widget.auth.collectAlbum(
          name: _displayName,
          albumId: albumId,
          singerId: singerId,
        );
      }
      if (!mounted) return;
      final authError = _readAuthError();
      if (authError != null && authError.isNotEmpty) {
        _showMessage('操作失败：$authError');
      } else {
        _showMessage(existing != null ? '已取消收藏专辑' : '已收藏专辑');
      }
    } catch (e) {
      if (mounted) _showMessage('操作失败：$e');
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  Future<void> _loadAll() async {
    final generation = ++_generation;
    setState(() {
      _isLoading = true;
      _error = null;
      _isLoadingSongs = false;
      _songsError = null;
      _orderedSongs.clear();
      _unavailableCount = 0;
    });
    try {
      final raw = await widget.api.albumInfo(widget.albumId);
      if (!mounted || generation != _generation) return;
      final parsed = parseAlbumInfoResponse(raw);
      if (parsed.failed) {
        setState(() {
          _error = parsed.message ?? '专辑加载失败';
          _isLoading = false;
        });
        return;
      }
      final info = parsed.info;
      if (info != null && info.songs.isNotEmpty) {
        // 专辑接口已自带曲目：无需再请求 /album/songs。
        setState(() {
          _info = info;
          _orderedSongs
            ..clear()
            ..addAll(info.songs);
          _unavailableCount = info.songs
              .where((song) => song.hash.isEmpty)
              .length;
          _isLoading = false;
          _isLoadingSongs = false;
          _songsError = null;
        });
        return;
      }
      setState(() {
        _info = info;
        _isLoading = false;
        _isLoadingSongs = true;
        _songsError = null;
      });
      await _loadSongs(forGeneration: generation);
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = e.toString();
        _isLoading = false;
        _isLoadingSongs = false;
      });
    }
  }

  /// 独立拉取专辑曲目；失败只影响歌曲区，可单独重试。
  Future<void> _loadSongs({int? forGeneration}) async {
    final generation = forGeneration ?? _generation;
    if (!mounted || generation != _generation) return;
    setState(() {
      _isLoadingSongs = true;
      _songsError = null;
    });
    try {
      final page = await widget.api.albumSongsPageAll(widget.albumId);
      if (!mounted || generation != _generation) return;
      final ordered = page.orderedSongs;
      final emptyHashCount = ordered.where((song) => song.hash.isEmpty).length;
      setState(() {
        _orderedSongs
          ..clear()
          ..addAll(ordered);
        _unavailableCount = page.unavailableCount > 0
            ? page.unavailableCount
            : emptyHashCount;
        _isLoadingSongs = false;
        _songsError = null;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoadingSongs = false;
        _songsError = e.toString();
      });
    }
  }

  String _songKey(Song song) =>
      song.hash.isNotEmpty ? song.hash : song.id;

  void _playSong(Song song) {
    if (song.hash.isEmpty) return;
    if (openPlayerIfSameSong(
      context,
      player: widget.player,
      auth: widget.auth,
      song: song,
    )) {
      return;
    }
    widget.player.playSong(song, queue: List.of(_playableSongs));
  }

  void _playAll() {
    final playable = _playableSongs;
    if (playable.isEmpty) return;
    widget.player.playSong(playable.first, queue: List.of(playable));
  }

  void _showSongMenu(Song song, {Offset? anchor}) {
    showSongActionSheet(
      context: context,
      song: song,
      anchor: anchor,
      actions: [
        SongSheetAction(
          icon: Icons.queue_music_rounded,
          title: '下一首播放',
          onTap: () => addSongToQueueWithFeedback(
            context: context,
            player: widget.player,
            song: song,
          ),
        ),
        SongSheetAction(
          icon: Icons.playlist_add_rounded,
          title: '添加到歌单',
          onTap: () => showAddToPlaylistSheet(
            context: context,
            auth: widget.auth,
            song: song,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      extendBody: true,
      appBar: AppBar(
        title: Text(_displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            key: const ValueKey('album_detail_refresh'),
            tooltip: '刷新',
            onPressed: _loadAll,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Stack(
        children: [
          _buildBody(context),
          Positioned(
            left: 0,
            right: 0,
            bottom: bottomInset + 10,
            child: MiniPlayerSlot(player: widget.player, auth: widget.auth),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_error != null) {
      return AppErrorView(
        title: '专辑加载失败',
        message: friendlyServiceErrorMessage(_error!),
        onRetry: _loadAll,
      );
    }
    if (_info == null && _orderedSongs.isEmpty) {
      if (_isLoadingSongs) {
        return const Center(child: CircularProgressIndicator(strokeWidth: 2));
      }
      if (_songsError != null) {
        return AppErrorView(
          title: '专辑加载失败',
          message: friendlyServiceErrorMessage(_songsError!),
          onRetry: _loadAll,
        );
      }
      return AppEmptyState(
        icon: Icons.album_outlined,
        title: '暂无专辑信息',
        subtitle: '没有找到这张专辑的内容',
        action: FilledButton.tonalIcon(
          onPressed: _loadAll,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('刷新'),
        ),
      );
    }

    final width = MediaQuery.sizeOf(context).width;
    final side = width > 1000
        ? (width - 920) / 2
        : (width >= 560 ? 24.0 : 16.0);
    final info = _info;
    final intro = info?.intro ?? '';
    final hasIntro = intro.isNotEmpty;
    final visible = _visibleSongs;
    final int? songCount = (info?.songCount != null && info!.songCount! > 0)
        ? info.songCount
        : (visible.isNotEmpty ? visible.length : null);
    final hasPlayable = _orderedSongs.any((song) => song.hash.isNotEmpty);

    return RefreshIndicator(
      onRefresh: _loadAll,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _buildHeader(context, side)),
          if (hasIntro)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(side, 8, side, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const AppSectionHeader(title: '专辑简介'),
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      intro,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        height: 1.6,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(side, 16, side, 4),
              child: AppSectionHeader(
                title: songCount == null ? '歌曲' : '歌曲 $songCount',
                action: hasPlayable
                    ? TextButton.icon(
                        key: const ValueKey('album_play_all'),
                        onPressed: _playAll,
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: const Text('播放全部'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                      )
                    : null,
              ),
            ),
          ),
          ..._buildSongSlivers(context, side),
          const SliverToBoxAdapter(child: SizedBox(height: 120)),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, double side) {
    final colorScheme = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final coverSize = width >= 600 ? 168.0 : 112.0;
    final info = _info;
    final artist = _displayArtist;
    final collected = _findCollectedAlbum() != null;
    final metaRows = <Widget>[];
    final publishDate = info?.publishDate;
    if (publishDate != null && publishDate.isNotEmpty) {
      metaRows.add(
        _metaLine(context, Icons.event_rounded, '发行时间', publishDate),
      );
    }
    final language = info?.language;
    if (language != null && language.isNotEmpty) {
      metaRows.add(_metaLine(context, Icons.translate_rounded, '语言', language));
    }
    final company = info?.company;
    if (company != null && company.isNotEmpty) {
      metaRows.add(
        _metaLine(context, Icons.business_rounded, '唱片公司', company),
      );
    }
    final visible = _visibleSongs;
    final int? songCount = (info?.songCount != null && info!.songCount! > 0)
        ? info.songCount
        : (visible.isNotEmpty ? visible.length : null);
    if (songCount != null) {
      metaRows.add(
        _metaLine(
          context,
          Icons.music_note_rounded,
          '歌曲数量',
          '$songCount 首',
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(side, 16, side, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Artwork(
            url: _displayCover,
            size: coverSize,
            borderRadius: AppRadius.lg,
            icon: Icons.album_outlined,
          ),
          const SizedBox(width: AppSpacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _displayName,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w900,
                    height: 1.25,
                  ),
                ),
                if (artist.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    artist,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (metaRows.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  ...metaRows,
                ],
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  key: const ValueKey('album_collect_button'),
                  onPressed: _isMutating ? null : _toggleCollect,
                  icon: _isMutating
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          collected
                              ? Icons.bookmark_remove_outlined
                              : Icons.bookmark_add_outlined,
                          size: 18,
                        ),
                  label: Text(collected ? '取消收藏专辑' : '收藏专辑'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    textStyle: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metaLine(
    BuildContext context,
    IconData icon,
    String label,
    String value,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final style = theme.textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 14, color: colorScheme.onSurfaceVariant),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: style?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              value,
              style: style?.copyWith(
                color: colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildSongSlivers(BuildContext context, double side) {
    final colorScheme = Theme.of(context).colorScheme;
    if (_isLoadingSongs) {
      return const [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Center(
              child: SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
        ),
      ];
    }
    if (_songsError != null) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(side, 8, side, 8),
            child: Column(
              children: [
                Text(
                  '歌曲加载失败',
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  friendlyServiceErrorMessage(_songsError!),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  key: const ValueKey('album_songs_retry'),
                  onPressed: _loadSongs,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
      ];
    }

    final slivers = <Widget>[];
    final visible = _visibleSongs;
    if (_unavailableCount > 0) {
      final hint = _showUnavailableSongs
          ? '$_unavailableCount 首歌曲已下架或暂无版权，已置灰显示'
          : '$_unavailableCount 首歌曲已下架或暂无版权，未在列表中显示';
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(side, 4, side, 6),
            child: Text(
              hint,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      );
    }
    if (visible.isEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 24, horizontal: side),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.music_off_rounded,
                    size: 36,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: .5),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '暂无歌曲',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      return slivers;
    }
    slivers.add(
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: side),
        sliver: SliverList.builder(
          itemCount: visible.length,
          itemBuilder: (context, index) {
            final song = visible[index];
            final unavailable = song.hash.isEmpty;
            return AppSongRow(
              key: ValueKey('album_song_${_songKey(song)}_$index'),
              song: song,
              player: widget.player,
              subtitle: song.artist,
              excludeSemantics: isDesktopFormFactor,
              unavailable: unavailable,
              onTap: unavailable
                  ? () => _showMessage('该歌曲已下架或暂无版权，可在搜索中寻找其他版本')
                  : () => _playSong(song),
              onLongPress: unavailable ? null : () => _showSongMenu(song),
              onSecondaryTapDown: unavailable
                  ? null
                  : (position) => _showSongMenu(song, anchor: position),
              trailing: unavailable
                  ? const []
                  : [
                      AppSongRowMenuButton(
                        onPressed: () => _showSongMenu(song),
                      ),
                    ],
            );
          },
        ),
      ),
    );
    return slivers;
  }
}
