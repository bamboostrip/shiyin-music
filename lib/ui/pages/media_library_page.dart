import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/media_extras.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../widgets/media_section_widgets.dart';
import '../widgets/media_video_launcher.dart';
import '../widgets/toast.dart';
import 'media_ip_pages.dart';
import 'media_long_audio_page.dart';
import 'media_navigation.dart';
import 'media_scene_pages.dart';
import 'media_theme_page.dart';

/// 媒体库 / 媒体目录主页面：视频 / 长音频 / IP / 场景 / 主题五大类。
///
/// 结构：
/// - AppBar + 可滚动 TabBar 五个一级分类；只有当前激活的 Tab 才发起请求
///   （首次激活时加载），避免打开页面就并发拉满所有接口；
/// - 每个分类下各子板块独立请求、独立状态（加载占位 / 紧凑失败重试 / 空数据
///   隐藏），任一板块失败不影响其它板块；当前 Tab 可下拉刷新；
/// - 全部板块为空时展示整块空态（仍可下拉刷新）；
/// - 歌曲点击经现有 `player.playSong(song, queue: ...)` 播放；视频在有 hash
///   （或仅有 id 经 `videoDetail` 换 hash）时调 `videoUrl` 后经系统外部浏览器
///   打开（项目无 video_player 依赖）；长音频专辑 / IP 专区 / 场景 / 主题歌单
///   进入对应详情页；
/// - [auth] 透传给下游歌单 / 专辑详情页；本页五个分类均为公开读接口，不依赖
///   登录态（测试替身缺少 isLoggedIn 等字段也不会崩溃）。
class MediaLibraryPage extends StatefulWidget {
  const MediaLibraryPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    this.openExternal,
    this.initialTab = 0,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 可注入的外部打开器（测试用）；缺省走 url_launcher 外部浏览器。
  final MediaUrlOpener? openExternal;

  /// 初始选中的分类下标（0 视频 / 1 长音频 / 2 IP / 3 场景 / 4 主题）。
  final int initialTab;

  static const List<String> tabLabels = ['视频', '长音频', 'IP', '场景', '主题'];

  @override
  State<MediaLibraryPage> createState() => _MediaLibraryPageState();
}

class _MediaLibraryPageState extends State<MediaLibraryPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  late int _tabIndex;

  @override
  void initState() {
    super.initState();
    _tabIndex = widget.initialTab.clamp(0, MediaLibraryPage.tabLabels.length - 1);
    _tabController = TabController(
      length: MediaLibraryPage.tabLabels.length,
      initialIndex: _tabIndex,
      vsync: this,
    );
    _tabController.addListener(_onTabChanged);
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (_tabController.index == _tabIndex) return;
    setState(() => _tabIndex = _tabController.index);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        title: const Text('媒体库'),
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          labelColor: colorScheme.primary,
          unselectedLabelColor: colorScheme.onSurfaceVariant,
          indicatorColor: colorScheme.primary,
          tabs: [
            for (final label in MediaLibraryPage.tabLabels) Tab(text: label),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _MediaVideoTab(
            api: widget.api,
            openExternal: widget.openExternal,
            active: _tabIndex == 0,
          ),
          _MediaLongAudioTab(
            api: widget.api,
            player: widget.player,
            active: _tabIndex == 1,
          ),
          _MediaIpTab(
            api: widget.api,
            auth: widget.auth,
            player: widget.player,
            openExternal: widget.openExternal,
            active: _tabIndex == 2,
          ),
          _MediaSceneTab(
            api: widget.api,
            auth: widget.auth,
            player: widget.player,
            openExternal: widget.openExternal,
            active: _tabIndex == 3,
          ),
          _MediaThemeTab(
            api: widget.api,
            player: widget.player,
            active: _tabIndex == 4,
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 视频
// ============================================================================

class _MediaVideoTab extends StatefulWidget {
  const _MediaVideoTab({
    required this.api,
    required this.openExternal,
    required this.active,
  });

  final MusicApi api;
  final MediaUrlOpener? openExternal;
  final bool active;

  @override
  State<_MediaVideoTab> createState() => _MediaVideoTabState();
}

class _MediaVideoTabState extends State<_MediaVideoTab>
    with MediaVideoOpenState<_MediaVideoTab> {
  MediaSectionLoad<List<MediaVideo>> _videos =
      const MediaSectionLoad<List<MediaVideo>>.loading();
  int _gen = 0;
  bool _activated = false;
  bool _refreshing = false;

  @override
  MusicApi get videoApi => widget.api;

  @override
  MediaUrlOpener? get videoUrlOpener => widget.openExternal;

  @override
  void initState() {
    super.initState();
    if (widget.active) {
      _activated = true;
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant _MediaVideoTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active && !_activated) {
      _activated = true;
      _load();
    }
  }

  @override
  void dispose() {
    _gen++;
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    final gen = ++_gen;
    if (!silent) {
      setState(
        () => _videos = const MediaSectionLoad<List<MediaVideo>>.loading(),
      );
    }
    final result = await loadMediaSection<List<MediaVideo>>(
      request: () => widget.api.sceneVideoList(page: 1, pageSize: 20),
      parse: parseMediaVideos,
      isEmpty: (videos) => videos.isEmpty,
    );
    if (!mounted || gen != _gen) return;
    setState(() => _videos = result);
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

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    if (_videos.status == MediaSectionStatus.empty) {
      return MediaRefreshableEmpty(
        key: const ValueKey('media_video_empty'),
        onRefresh: _refresh,
        icon: Icons.movie_outlined,
        title: '暂无视频内容',
        subtitle: '下拉刷新试试',
      );
    }
    return RefreshIndicator(
      key: const ValueKey('media_video_refresh'),
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(top: 4, bottom: AppSpacing.xl + bottomInset),
        children: [
          MediaSection(
            key: const ValueKey('media_video_section'),
            title: '精选视频',
            status: _videos.status,
            errorMessage: _videos.message,
            onRetry: () => _load(),
            child: MediaVideoRail(
              videos: _videos.data ?? const [],
              openingKey: openingVideoKey,
              onTap: openVideo,
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 长音频
// ============================================================================

class _MediaLongAudioTab extends StatefulWidget {
  const _MediaLongAudioTab({
    required this.api,
    required this.player,
    required this.active,
  });

  final MusicApi api;
  final PlayerController player;
  final bool active;

  @override
  State<_MediaLongAudioTab> createState() => _MediaLongAudioTabState();
}

class _MediaLongAudioTabState extends State<_MediaLongAudioTab> {
  MediaSectionLoad<List<MediaAlbum>> _daily =
      const MediaSectionLoad<List<MediaAlbum>>.loading();
  MediaSectionLoad<List<MediaAlbum>> _rank =
      const MediaSectionLoad<List<MediaAlbum>>.loading();
  MediaSectionLoad<List<MediaAlbum>> _vip =
      const MediaSectionLoad<List<MediaAlbum>>.loading();
  MediaSectionLoad<List<MediaAlbum>> _week =
      const MediaSectionLoad<List<MediaAlbum>>.loading();

  int _dailyGen = 0;
  int _rankGen = 0;
  int _vipGen = 0;
  int _weekGen = 0;
  bool _activated = false;
  bool _refreshing = false;
  bool _refreshQueued = false;

  @override
  void initState() {
    super.initState();
    if (widget.active) {
      _activated = true;
      _loadAll(silent: true);
    }
  }

  @override
  void didUpdateWidget(covariant _MediaLongAudioTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active && !_activated) {
      _activated = true;
      _loadAll(silent: true);
    }
  }

  @override
  void dispose() {
    _dailyGen++;
    _rankGen++;
    _vipGen++;
    _weekGen++;
    super.dispose();
  }

  Future<void> _loadDaily({bool silent = false}) async {
    final gen = ++_dailyGen;
    if (!silent) {
      setState(
        () => _daily = const MediaSectionLoad<List<MediaAlbum>>.loading(),
      );
    }
    final result = await loadMediaSection<List<MediaAlbum>>(
      request: () => widget.api.longAudioDailyRecommend(page: 1, pageSize: 12),
      parse: parseMediaAlbums,
      isEmpty: (albums) => albums.isEmpty,
    );
    if (!mounted || gen != _dailyGen) return;
    setState(() => _daily = result);
  }

  Future<void> _loadRank({bool silent = false}) async {
    final gen = ++_rankGen;
    if (!silent) {
      setState(
        () => _rank = const MediaSectionLoad<List<MediaAlbum>>.loading(),
      );
    }
    final result = await loadMediaSection<List<MediaAlbum>>(
      request: () => widget.api.longAudioRankRecommend(),
      parse: parseMediaAlbums,
      isEmpty: (albums) => albums.isEmpty,
    );
    if (!mounted || gen != _rankGen) return;
    setState(() => _rank = result);
  }

  Future<void> _loadVip({bool silent = false}) async {
    final gen = ++_vipGen;
    if (!silent) {
      setState(() => _vip = const MediaSectionLoad<List<MediaAlbum>>.loading());
    }
    final result = await loadMediaSection<List<MediaAlbum>>(
      request: () => widget.api.longAudioVipRecommend(),
      parse: parseMediaAlbums,
      isEmpty: (albums) => albums.isEmpty,
    );
    if (!mounted || gen != _vipGen) return;
    setState(() => _vip = result);
  }

  Future<void> _loadWeek({bool silent = false}) async {
    final gen = ++_weekGen;
    if (!silent) {
      setState(
        () => _week = const MediaSectionLoad<List<MediaAlbum>>.loading(),
      );
    }
    final result = await loadMediaSection<List<MediaAlbum>>(
      request: () => widget.api.longAudioWeekRecommend(),
      parse: parseMediaAlbums,
      isEmpty: (albums) => albums.isEmpty,
    );
    if (!mounted || gen != _weekGen) return;
    setState(() => _week = result);
  }

  Future<void> _loadAll({bool silent = false}) async {
    await Future.wait<void>([
      _loadDaily(silent: silent),
      _loadRank(silent: silent),
      _loadVip(silent: silent),
      _loadWeek(silent: silent),
    ]);
  }

  /// 下拉刷新：与首屏 [_loadAll] 不共享锁，首屏在途时仍能触发（各板块按
  /// 代际丢弃旧响应）；刷新在途时再次触发只排队一轮，避免重复并发。
  Future<void> _refreshAll() async {
    if (_refreshing) {
      _refreshQueued = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _refreshQueued = false;
        await Future.wait<void>([
          _loadDaily(silent: true),
          _loadRank(silent: true),
          _loadVip(silent: true),
          _loadWeek(silent: true),
        ]);
      } while (_refreshQueued && mounted);
    } finally {
      _refreshing = false;
    }
  }

  void _openAlbum(MediaAlbum album) {
    if (album.id.trim().isEmpty) {
      Toast.info('该专辑暂不支持打开');
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaLongAudioAlbumPage(
          api: widget.api,
          player: widget.player,
          albumId: album.id,
          initial: album,
        ),
      ),
    );
  }

  Widget _albumSection({
    required Key key,
    required String title,
    required MediaSectionLoad<List<MediaAlbum>> state,
    required VoidCallback onRetry,
  }) {
    return MediaSection(
      key: key,
      title: title,
      status: state.status,
      errorMessage: state.message,
      onRetry: onRetry,
      child: MediaCoverRail<MediaAlbum>(
        items: state.data ?? const [],
        itemWidth: 132,
        icon: Icons.headphones_rounded,
        titleOf: (album) => album.title,
        subtitleOf: (album) => album.subtitle,
        coverOf: (album) => album.coverUrl,
        badgeOf: (album) => album.isVip ? 'VIP' : null,
        onTapOf: (album) => () => _openAlbum(album),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final allEmpty = [_daily, _rank, _vip, _week].every(
      (section) => section.status == MediaSectionStatus.empty,
    );
    if (allEmpty) {
      return MediaRefreshableEmpty(
        key: const ValueKey('media_longaudio_empty'),
        onRefresh: _refreshAll,
        icon: Icons.headphones_outlined,
        title: '暂无长音频推荐',
        subtitle: '下拉刷新试试',
      );
    }
    return RefreshIndicator(
      key: const ValueKey('media_longaudio_refresh'),
      onRefresh: _refreshAll,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(top: 4, bottom: AppSpacing.xl + bottomInset),
        children: [
          _albumSection(
            key: const ValueKey('media_longaudio_daily'),
            title: '每日推荐',
            state: _daily,
            onRetry: () => _loadDaily(),
          ),
          _albumSection(
            key: const ValueKey('media_longaudio_rank'),
            title: '排行榜推荐',
            state: _rank,
            onRetry: () => _loadRank(),
          ),
          _albumSection(
            key: const ValueKey('media_longaudio_vip'),
            title: '会员精选',
            state: _vip,
            onRetry: () => _loadVip(),
          ),
          _albumSection(
            key: const ValueKey('media_longaudio_week'),
            title: '每周新碟',
            state: _week,
            onRetry: () => _loadWeek(),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// IP
// ============================================================================

class _MediaIpTab extends StatefulWidget {
  const _MediaIpTab({
    required this.api,
    required this.auth,
    required this.player,
    required this.openExternal,
    required this.active,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final MediaUrlOpener? openExternal;
  final bool active;

  @override
  State<_MediaIpTab> createState() => _MediaIpTabState();
}

class _MediaIpTabState extends State<_MediaIpTab> {
  MediaSectionLoad<List<MediaIp>> _zones =
      const MediaSectionLoad<List<MediaIp>>.loading();
  int _gen = 0;
  bool _activated = false;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    if (widget.active) {
      _activated = true;
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant _MediaIpTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active && !_activated) {
      _activated = true;
      _load();
    }
  }

  @override
  void dispose() {
    _gen++;
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    final gen = ++_gen;
    if (!silent) {
      setState(() => _zones = const MediaSectionLoad<List<MediaIp>>.loading());
    }
    final result = await loadMediaSection<List<MediaIp>>(
      request: () => widget.api.ipZone(),
      parse: parseMediaIps,
      isEmpty: (zones) => zones.isEmpty,
    );
    if (!mounted || gen != _gen) return;
    setState(() => _zones = result);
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

  void _openZone(MediaIp zone) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaIpZonePage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          zoneId: zone.id,
          initial: zone,
          openExternal: widget.openExternal,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    if (_zones.status == MediaSectionStatus.empty) {
      return MediaRefreshableEmpty(
        key: const ValueKey('media_ip_empty'),
        onRefresh: _refresh,
        icon: Icons.category_outlined,
        title: '暂无 IP 专区',
        subtitle: '下拉刷新试试',
      );
    }
    return RefreshIndicator(
      key: const ValueKey('media_ip_refresh'),
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(top: 4, bottom: AppSpacing.xl + bottomInset),
        children: [
          MediaSection(
            key: const ValueKey('media_ip_section'),
            title: '精选专区',
            status: _zones.status,
            errorMessage: _zones.message,
            onRetry: () => _load(),
            child: MediaCoverRail<MediaIp>(
              items: _zones.data ?? const [],
              itemWidth: 132,
              icon: Icons.interests_outlined,
              titleOf: (zone) => zone.title,
              subtitleOf: (zone) => zone.displaySubtitle,
              coverOf: (zone) => zone.coverUrl,
              onTapOf: (zone) => () => _openZone(zone),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 场景
// ============================================================================

class _MediaSceneTab extends StatefulWidget {
  const _MediaSceneTab({
    required this.api,
    required this.auth,
    required this.player,
    required this.openExternal,
    required this.active,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final MediaUrlOpener? openExternal;
  final bool active;

  @override
  State<_MediaSceneTab> createState() => _MediaSceneTabState();
}

class _MediaSceneTabState extends State<_MediaSceneTab>
    with MediaVideoOpenState<_MediaSceneTab> {
  MediaSectionLoad<List<MediaScene>> _scenes =
      const MediaSectionLoad<List<MediaScene>>.loading();
  MediaSectionLoad<List<MediaPlaylist>> _collections =
      const MediaSectionLoad<List<MediaPlaylist>>.loading();
  MediaSectionLoad<List<MediaVideo>> _videos =
      const MediaSectionLoad<List<MediaVideo>>.loading();
  int _scenesGen = 0;
  int _collectionsGen = 0;
  int _videosGen = 0;
  bool _activated = false;
  bool _refreshing = false;
  bool _refreshQueued = false;

  @override
  MusicApi get videoApi => widget.api;

  @override
  MediaUrlOpener? get videoUrlOpener => widget.openExternal;

  @override
  void initState() {
    super.initState();
    if (widget.active) {
      _activated = true;
      _loadAll(silent: true);
    }
  }

  @override
  void didUpdateWidget(covariant _MediaSceneTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active && !_activated) {
      _activated = true;
      _loadAll(silent: true);
    }
  }

  @override
  void dispose() {
    _scenesGen++;
    _collectionsGen++;
    _videosGen++;
    super.dispose();
  }

  Future<void> _loadScenes({bool silent = false}) async {
    final gen = ++_scenesGen;
    if (!silent) {
      setState(
        () => _scenes = const MediaSectionLoad<List<MediaScene>>.loading(),
      );
    }
    final result = await loadMediaSection<List<MediaScene>>(
      request: () => widget.api.sceneLists(),
      parse: parseMediaScenes,
      isEmpty: (scenes) => scenes.isEmpty,
    );
    if (!mounted || gen != _scenesGen) return;
    setState(() => _scenes = result);
  }

  Future<void> _loadCollections({bool silent = false}) async {
    final gen = ++_collectionsGen;
    if (!silent) {
      setState(
        () => _collections =
            const MediaSectionLoad<List<MediaPlaylist>>.loading(),
      );
    }
    final result = await loadMediaSection<List<MediaPlaylist>>(
      request: () => widget.api.sceneCollectionList(page: 1, pageSize: 12),
      parse: parseMediaPlaylists,
      isEmpty: (playlists) => playlists.isEmpty,
    );
    if (!mounted || gen != _collectionsGen) return;
    setState(() => _collections = result);
  }

  Future<void> _loadVideos({bool silent = false}) async {
    final gen = ++_videosGen;
    if (!silent) {
      setState(
        () => _videos = const MediaSectionLoad<List<MediaVideo>>.loading(),
      );
    }
    final result = await loadMediaSection<List<MediaVideo>>(
      request: () => widget.api.sceneVideoList(page: 1, pageSize: 12),
      parse: parseMediaVideos,
      isEmpty: (videos) => videos.isEmpty,
    );
    if (!mounted || gen != _videosGen) return;
    setState(() => _videos = result);
  }

  Future<void> _loadAll({bool silent = false}) async {
    await Future.wait<void>([
      _loadScenes(silent: silent),
      _loadCollections(silent: silent),
      _loadVideos(silent: silent),
    ]);
  }

  /// 下拉刷新：与首屏 [_loadAll] 不共享锁，首屏在途时仍能触发（各板块按
  /// 代际丢弃旧响应）；刷新在途时再次触发只排队一轮，避免重复并发。
  Future<void> _refreshAll() async {
    if (_refreshing) {
      _refreshQueued = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _refreshQueued = false;
        await Future.wait<void>([
          _loadScenes(silent: true),
          _loadCollections(silent: true),
          _loadVideos(silent: true),
        ]);
      } while (_refreshQueued && mounted);
    } finally {
      _refreshing = false;
    }
  }

  void _openScene(MediaScene scene) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaSceneDetailPage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          sceneId: scene.id,
          sceneName: scene.title,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final allEmpty = [_scenes, _collections, _videos].every(
      (section) => section.status == MediaSectionStatus.empty,
    );
    if (allEmpty) {
      return MediaRefreshableEmpty(
        key: const ValueKey('media_scene_empty'),
        onRefresh: _refreshAll,
        icon: Icons.explore_outlined,
        title: '暂无场景内容',
        subtitle: '下拉刷新试试',
      );
    }
    return RefreshIndicator(
      key: const ValueKey('media_scene_refresh'),
      onRefresh: _refreshAll,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(top: 4, bottom: AppSpacing.xl + bottomInset),
        children: [
          MediaSection(
            key: const ValueKey('media_scene_lists'),
            title: '场景分类',
            status: _scenes.status,
            errorMessage: _scenes.message,
            onRetry: () => _loadScenes(),
            child: MediaCoverRail<MediaScene>(
              items: _scenes.data ?? const [],
              itemWidth: 128,
              icon: Icons.explore_outlined,
              titleOf: (scene) => scene.title,
              subtitleOf: (scene) => scene.tag ?? scene.description,
              coverOf: (scene) => scene.coverUrl,
              onTapOf: (scene) => () => _openScene(scene),
            ),
          ),
          MediaSection(
            key: const ValueKey('media_scene_collections'),
            title: '场景合集',
            status: _collections.status,
            errorMessage: _collections.message,
            onRetry: () => _loadCollections(),
            child: MediaCoverRail<MediaPlaylist>(
              items: _collections.data ?? const [],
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
          MediaSection(
            key: const ValueKey('media_scene_videos'),
            title: '场景视频',
            status: _videos.status,
            errorMessage: _videos.message,
            onRetry: () => _loadVideos(),
            child: MediaVideoRail(
              videos: _videos.data ?? const [],
              openingKey: openingVideoKey,
              onTap: openVideo,
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 主题
// ============================================================================

class _MediaThemeTab extends StatefulWidget {
  const _MediaThemeTab({
    required this.api,
    required this.player,
    required this.active,
  });

  final MusicApi api;
  final PlayerController player;
  final bool active;

  @override
  State<_MediaThemeTab> createState() => _MediaThemeTabState();
}

class _MediaThemeTabState extends State<_MediaThemeTab> {
  MediaSectionLoad<List<MediaTheme>> _themes =
      const MediaSectionLoad<List<MediaTheme>>.loading();
  int _gen = 0;
  bool _activated = false;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    if (widget.active) {
      _activated = true;
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant _MediaThemeTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active && !_activated) {
      _activated = true;
      _load();
    }
  }

  @override
  void dispose() {
    _gen++;
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    final gen = ++_gen;
    if (!silent) {
      setState(
        () => _themes = const MediaSectionLoad<List<MediaTheme>>.loading(),
      );
    }
    final result = await loadMediaSection<List<MediaTheme>>(
      request: () => widget.api.themePlaylists(),
      parse: parseMediaThemes,
      isEmpty: (themes) => themes.isEmpty,
    );
    if (!mounted || gen != _gen) return;
    setState(() => _themes = result);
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

  void _openTheme(MediaTheme theme) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaThemeDetailPage(
          api: widget.api,
          player: widget.player,
          themeId: theme.id,
          initial: theme,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    if (_themes.status == MediaSectionStatus.empty) {
      return MediaRefreshableEmpty(
        key: const ValueKey('media_theme_empty'),
        onRefresh: _refresh,
        icon: Icons.palette_outlined,
        title: '暂无主题歌单',
        subtitle: '下拉刷新试试',
      );
    }
    return RefreshIndicator(
      key: const ValueKey('media_theme_list_refresh'),
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(top: 4, bottom: AppSpacing.xl + bottomInset),
        children: [
          MediaSection(
            key: const ValueKey('media_theme_section'),
            title: '主题歌单',
            status: _themes.status,
            errorMessage: _themes.message,
            onRetry: () => _load(),
            child: MediaCoverRail<MediaTheme>(
              items: _themes.data ?? const [],
              itemWidth: 132,
              icon: Icons.palette_outlined,
              showPlayBadge: true,
              titleOf: (theme) => theme.title,
              subtitleOf: (theme) => theme.subtitle,
              coverOf: (theme) => theme.coverUrl,
              onTapOf: (theme) => () => _openTheme(theme),
            ),
          ),
        ],
      ),
    );
  }
}
