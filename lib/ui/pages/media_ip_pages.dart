import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/media_extras.dart';
import '../../models/song.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../widgets/app_feedback.dart';
import '../widgets/artwork.dart';
import '../widgets/media_paged_view.dart';
import '../widgets/media_section_widgets.dart';
import '../widgets/media_video_launcher.dart';
import 'media_navigation.dart';

/// IP 专区页（`/ip/zone` → `/ip/zone/home`）。
///
/// 专区首页响应为混合内容：专区信息 + 专区内 IP 列表 / 歌单 / 专辑 / 歌曲 /
/// 视频，各列表按解析结果独立展示（为空即隐藏）；点击 IP 进入
/// [MediaIpDetailPage]，点击歌单 / 专辑复用现有详情页，视频走外部打开。
class MediaIpZonePage extends StatefulWidget {
  const MediaIpZonePage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.zoneId,
    this.initial,
    this.openExternal,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final String zoneId;
  final MediaIp? initial;
  final MediaUrlOpener? openExternal;

  @override
  State<MediaIpZonePage> createState() => _MediaIpZonePageState();
}

class _MediaIpZonePageState extends State<MediaIpZonePage>
    with MediaVideoOpenState<MediaIpZonePage> {
  MediaSectionLoad<MediaIpZoneHome> _home =
      const MediaSectionLoad<MediaIpZoneHome>.loading();
  int _gen = 0;
  bool _refreshing = false;

  @override
  MusicApi get videoApi => widget.api;

  @override
  MediaUrlOpener? get videoUrlOpener => widget.openExternal;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _gen++;
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    final gen = ++_gen;
    if (!silent) {
      setState(() => _home = const MediaSectionLoad<MediaIpZoneHome>.loading());
    }
    final result = await loadMediaSection<MediaIpZoneHome>(
      request: () => widget.api.ipZoneHome(widget.zoneId),
      parse: parseMediaIpZoneHome,
      isEmpty: (home) => home.zone == null && !home.hasContent,
    );
    if (!mounted || gen != _gen) return;
    setState(() => _home = result);
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      await _load(silent: true);
    } finally {
      _refreshing = false;
    }
  }

  void _openIp(MediaIp ip) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaIpDetailPage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          ipId: ip.id,
          initial: ip,
          openExternal: widget.openExternal,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final home = _home.data;
    final zone = home?.zone ?? widget.initial;
    final rawTitle = zone?.title.trim() ?? '';
    final title = rawTitle.isNotEmpty ? rawTitle : 'IP 专区';
    final header = _buildHeader(context, zone);
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    final Widget body;
    switch (_home.status) {
      case MediaSectionStatus.loading:
        body = ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            ?header,
            const SizedBox(
              height: 220,
              child: Center(child: CircularProgressIndicator()),
            ),
          ],
        );
      case MediaSectionStatus.failed:
        body = ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            ?header,
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 36),
              child: AppErrorView(
                message: friendlyServiceErrorMessage(_home.message ?? ''),
                onRetry: _load,
              ),
            ),
          ],
        );
      case MediaSectionStatus.empty:
      case MediaSectionStatus.ready:
        final data = home;
        if (data == null || !data.hasContent) {
          body = ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              ?header,
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: AppEmptyState(
                  icon: Icons.interests_outlined,
                  title: '专区暂无内容',
                  subtitle: '下拉刷新试试',
                ),
              ),
            ],
          );
        } else {
          body = ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(top: 4, bottom: 24 + bottomInset),
            children: [
              ?header,
              if (data.ips.isNotEmpty)
                MediaSection(
                  key: const ValueKey('media_ip_zone_ips'),
                  title: 'IP 列表',
                  status: MediaSectionStatus.ready,
                  child: MediaCoverRail<MediaIp>(
                    items: data.ips,
                    itemWidth: 132,
                    icon: Icons.interests_outlined,
                    titleOf: (ip) => ip.title,
                    subtitleOf: (ip) => ip.displaySubtitle,
                    coverOf: (ip) => ip.coverUrl,
                    onTapOf: (ip) => () => _openIp(ip),
                  ),
                ),
              if (data.playlists.isNotEmpty)
                MediaSection(
                  key: const ValueKey('media_ip_zone_playlists'),
                  title: '精选歌单',
                  status: MediaSectionStatus.ready,
                  child: MediaCoverRail<MediaPlaylist>(
                    items: data.playlists,
                    itemWidth: 132,
                    icon: Icons.queue_music_rounded,
                    showPlayBadge: true,
                    titleOf: (playlist) => playlist.title,
                    subtitleOf: (playlist) => playlist.subtitle,
                    coverOf: (playlist) => playlist.coverUrl,
                    onTapOf: (playlist) => () => openMediaPlaylist(
                      context,
                      api: widget.api,
                      auth: widget.auth,
                      player: widget.player,
                      playlist: playlist,
                    ),
                  ),
                ),
              if (data.albums.isNotEmpty)
                MediaSection(
                  key: const ValueKey('media_ip_zone_albums'),
                  title: '精选专辑',
                  status: MediaSectionStatus.ready,
                  child: MediaCoverRail<MediaAlbum>(
                    items: data.albums,
                    itemWidth: 132,
                    icon: Icons.album_outlined,
                    titleOf: (album) => album.title,
                    subtitleOf: (album) => album.subtitle,
                    coverOf: (album) => album.coverUrl,
                    badgeOf: (album) => album.isVip ? 'VIP' : null,
                    onTapOf: (album) => () => openMediaAlbum(
                      context,
                      api: widget.api,
                      auth: widget.auth,
                      player: widget.player,
                      album: album,
                    ),
                  ),
                ),
              if (data.songs.isNotEmpty)
                MediaSection(
                  key: const ValueKey('media_ip_zone_songs'),
                  title: '精选歌曲',
                  status: MediaSectionStatus.ready,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Column(
                      children: [
                        for (final song in data.songs.take(20))
                          MediaSongRow(
                            song: song,
                            queue: data.songs,
                            player: widget.player,
                          ),
                      ],
                    ),
                  ),
                ),
              if (data.videos.isNotEmpty)
                MediaSection(
                  key: const ValueKey('media_ip_zone_videos'),
                  title: '精选视频',
                  status: MediaSectionStatus.ready,
                  child: MediaVideoRail(
                    videos: data.videos,
                    openingKey: openingVideoKey,
                    onTap: openVideo,
                  ),
                ),
            ],
          );
        }
    }

    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
      ),
      body: RefreshIndicator(
        key: const ValueKey('media_ip_zone_refresh'),
        onRefresh: _refresh,
        child: body,
      ),
    );
  }

  Widget? _buildHeader(BuildContext context, MediaIp? zone) {
    if (zone == null) return null;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final meta = mediaMetaLine([
      zone.tag,
      zone.subtitle,
      if (zone.count != null && zone.count! > 0) '${zone.count}',
    ]);
    final intro = zone.intro?.trim() ?? '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Artwork(
                url: zone.coverUrl,
                size: 76,
                borderRadius: AppRadius.lg,
                icon: Icons.interests_outlined,
                highRes: true,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zone.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        height: 1.25,
                      ),
                    ),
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
                  ],
                ),
              ),
            ],
          ),
          if (intro.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              intro,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.45,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// IP 详情页（`/ip/detail` + `/ip` 资源 + `/ip/playlist`）。
///
/// - 头部：`ipDetail(id)` 独立加载，失败保留入口 [initial] 并给出重试；
/// - 四个资源 Tab（各自独立分页 / 重试 / 空态，仅激活时加载）：
///   单曲（`type: audios`，可播放）、专辑（`type: albums`，进现有专辑详情）、
///   视频（`type: videos`，外部打开）、歌单（`ipPlaylist`，进现有歌单详情）。
class MediaIpDetailPage extends StatefulWidget {
  const MediaIpDetailPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.ipId,
    this.initial,
    this.openExternal,
    this.pageSize = 30,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final String ipId;
  final MediaIp? initial;
  final MediaUrlOpener? openExternal;
  final int pageSize;

  @override
  State<MediaIpDetailPage> createState() => _MediaIpDetailPageState();
}

class _MediaIpDetailPageState extends State<MediaIpDetailPage>
    with SingleTickerProviderStateMixin, MediaVideoOpenState<MediaIpDetailPage> {
  static const List<String> _tabLabels = ['单曲', '专辑', '视频', '歌单'];

  late final TabController _tabController;
  int _tabIndex = 0;
  MediaIp? _detail;
  bool _detailLoading = false;
  String? _detailError;
  int _detailGen = 0;

  @override
  MusicApi get videoApi => widget.api;

  @override
  MediaUrlOpener? get videoUrlOpener => widget.openExternal;

  @override
  void initState() {
    super.initState();
    _detail = widget.initial;
    _tabController = TabController(length: _tabLabels.length, vsync: this);
    _tabController.addListener(_onTabChanged);
    _loadDetail();
  }

  @override
  void dispose() {
    _detailGen++;
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (_tabController.index == _tabIndex) return;
    setState(() => _tabIndex = _tabController.index);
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
      final raw = await widget.api.ipDetail(widget.ipId);
      if (!mounted || gen != _detailGen) return;
      final parsed = parseMediaIpDetail(raw, fallbackId: widget.ipId);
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
        if (fresh != null) _detail = _mergeIp(fresh, _detail);
      });
    } catch (error) {
      if (!mounted || gen != _detailGen) return;
      setState(() {
        _detailLoading = false;
        _detailError = error.toString();
      });
    }
  }

  static MediaIp _mergeIp(MediaIp fresh, MediaIp? fallback) {
    if (fallback == null) return fresh;
    return MediaIp(
      id: fresh.id.isNotEmpty ? fresh.id : fallback.id,
      title: fresh.title == '未命名 IP' ? fallback.title : fresh.title,
      coverUrl: fresh.coverUrl ?? fallback.coverUrl,
      intro: fresh.intro ?? fallback.intro,
      tag: fresh.tag ?? fallback.tag,
      subtitle: fresh.subtitle ?? fallback.subtitle,
      count: fresh.count ?? fallback.count,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final ip = _detail;
    final rawTitle = ip?.title.trim() ?? '';
    final title = rawTitle.isNotEmpty ? rawTitle : 'IP 详情';
    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        bottom: TabBar(
          controller: _tabController,
          labelColor: colorScheme.primary,
          unselectedLabelColor: colorScheme.onSurfaceVariant,
          indicatorColor: colorScheme.primary,
          tabs: [for (final label in _tabLabels) Tab(text: label)],
        ),
      ),
      body: Column(
        children: [
          _buildHeader(context),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildAudiosTab(),
                _buildAlbumsTab(),
                _buildVideosTab(),
                _buildPlaylistsTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAudiosTab() {
    return MediaPagedView<Song>(
      key: const ValueKey('media_ip_audios'),
      active: _tabIndex == 0,
      refreshIndicatorKey: const ValueKey('media_ip_audios_refresh'),
      fetch: (page, pageSize) => widget.api.ipResources(
        widget.ipId,
        type: 'audios',
        page: page,
        pageSize: pageSize,
      ),
      parse: parseMediaSongResult,
      pageSize: widget.pageSize,
      emptyIcon: Icons.queue_music_rounded,
      emptyTitle: '暂无歌曲',
      emptySubtitle: '这个 IP 下暂时没有可播放的歌曲',
      keyOf: (song) => song.hash.isNotEmpty
          ? 'h:${song.hash}'
          : (song.albumAudioId ?? song.id),
      itemBuilder: (context, song, index, items) => MediaSongRow(
        song: song,
        queue: items,
        player: widget.player,
      ),
    );
  }

  Widget _buildAlbumsTab() {
    return MediaPagedView<MediaAlbum>(
      key: const ValueKey('media_ip_albums'),
      active: _tabIndex == 1,
      refreshIndicatorKey: const ValueKey('media_ip_albums_refresh'),
      fetch: (page, pageSize) => widget.api.ipResources(
        widget.ipId,
        type: 'albums',
        page: page,
        pageSize: pageSize,
      ),
      parse: parseMediaAlbums,
      pageSize: widget.pageSize,
      emptyIcon: Icons.album_outlined,
      emptyTitle: '暂无专辑',
      emptySubtitle: '这个 IP 下暂时没有专辑',
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      separator: const SizedBox(height: AppSpacing.sm),
      keyOf: (album) => album.id,
      itemBuilder: (context, album, index, items) => MediaListCard(
        title: album.title,
        subtitle: album.subtitle,
        coverUrl: album.coverUrl,
        icon: Icons.album_outlined,
        onTap: () => openMediaAlbum(
          context,
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          album: album,
        ),
      ),
    );
  }

  Widget _buildVideosTab() {
    return MediaPagedView<MediaVideo>(
      key: const ValueKey('media_ip_videos'),
      active: _tabIndex == 2,
      refreshIndicatorKey: const ValueKey('media_ip_videos_refresh'),
      fetch: (page, pageSize) => widget.api.ipResources(
        widget.ipId,
        type: 'videos',
        page: page,
        pageSize: pageSize,
      ),
      parse: parseMediaVideos,
      pageSize: widget.pageSize,
      emptyIcon: Icons.movie_outlined,
      emptyTitle: '暂无视频',
      emptySubtitle: '这个 IP 下暂时没有相关视频',
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      separator: const SizedBox(height: AppSpacing.sm),
      keyOf: mediaVideoKey,
      itemBuilder: (context, video, index, items) => MediaVideoTile(
        video: video,
        opening: openingVideoKey == mediaVideoKey(video),
        onTap: openingVideoKey != null ? null : () => openVideo(video),
      ),
    );
  }

  Widget _buildPlaylistsTab() {
    return MediaPagedView<MediaPlaylist>(
      key: const ValueKey('media_ip_playlists'),
      active: _tabIndex == 3,
      refreshIndicatorKey: const ValueKey('media_ip_playlists_refresh'),
      fetch: (page, pageSize) =>
          widget.api.ipPlaylist(widget.ipId, page: page, pageSize: pageSize),
      parse: parseMediaPlaylists,
      pageSize: widget.pageSize,
      emptyIcon: Icons.queue_music_outlined,
      emptyTitle: '暂无歌单',
      emptySubtitle: '这个 IP 下暂时没有相关歌单',
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      separator: const SizedBox(height: AppSpacing.sm),
      keyOf: (playlist) => playlist.id,
      itemBuilder: (context, playlist, index, items) => MediaListCard(
        title: playlist.title,
        subtitle: playlist.subtitle.isNotEmpty ? playlist.subtitle : playlist.intro,
        coverUrl: playlist.coverUrl,
        icon: Icons.queue_music_rounded,
        onTap: () => openMediaPlaylist(
          context,
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          playlist: playlist,
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final ip = _detail;
    if (ip == null) {
      if (_detailLoading) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '正在加载 IP 信息…',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      }
      if (_detailError != null) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: MediaInlineRetry(
            message: 'IP 信息加载失败，${friendlyServiceErrorMessage(_detailError!)}',
            onRetry: _loadDetail,
          ),
        );
      }
      return const SizedBox.shrink();
    }
    final meta = mediaMetaLine([
      ip.tag,
      ip.subtitle,
      if (ip.count != null && ip.count! > 0) '${ip.count}',
    ]);
    final intro = ip.intro?.trim() ?? '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Artwork(
                url: ip.coverUrl,
                size: 56,
                borderRadius: AppRadius.md,
                icon: Icons.interests_outlined,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ip.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (intro.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        intro,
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
              if (_detailLoading)
                Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.sm),
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colorScheme.primary,
                    ),
                  ),
                ),
            ],
          ),
          if (_detailError != null && !_detailLoading) ...[
            const SizedBox(height: AppSpacing.sm),
            MediaInlineRetry(
              message: 'IP 详情刷新失败，${friendlyServiceErrorMessage(_detailError!)}',
              onRetry: _loadDetail,
            ),
          ],
        ],
      ),
    );
  }
}
