import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../../models/discover_extras.dart';
import '../../models/song.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../form_factor.dart';
import '../player/song_tap_handler.dart';
import '../widgets/app_feedback.dart';
import '../widgets/discover_section_widgets.dart';
import '../widgets/mini_player.dart';
import 'media_library_page.dart';
import 'new_albums_page.dart';
import 'playlist_square_page.dart';
import 'youth_page.dart';

/// 「发现」页：集中承载原首页之外的发现类新板块（悦库 / 每日风格推荐 /
/// AI 推荐 / PC 电台 / 每日好友推荐 / 历史推荐 / Top IP / 青春卡片 /
/// 新碟上架 / 刷刷）。
///
/// 设计要点：
/// - 每个接口独立请求、独立状态（加载占位 / 紧凑失败重试 / 空数据隐藏 /
///   登录提示 / 轻量引导），任一接口失败或为空都不影响其它板块；
/// - 整页下拉刷新或点 AppBar 刷新按钮重新加载全部板块；
/// - 账号相关板块（每日好友推荐、历史推荐）未登录时展示登录提示且不发请求；
/// - AI 推荐从当前播放 / 播放队列收集 `albumAudioId`，无可用 id 时展示引导。
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _GroupContent {
  const _GroupContent({this.groups = const [], this.cards = const []});

  final List<DiscoverSongGroup> groups;
  final List<DiscoverCardItem> cards;

  bool get isEmpty => groups.isEmpty && cards.isEmpty;

  List<Song> get flatSongs {
    final songs = <Song>[];
    final seen = <String>{};
    for (final group in groups) {
      for (final song in group.songs) {
        final key = song.hash.isNotEmpty ? song.hash : song.id;
        if (seen.add(key)) songs.add(song);
      }
    }
    return songs;
  }
}

class _SectionLoad<T> {
  const _SectionLoad.loading()
      : status = DiscoverSectionStatus.loading,
        data = null,
        message = null,
        hint = null;
  const _SectionLoad.ready(T value)
      : status = DiscoverSectionStatus.ready,
        data = value,
        message = null,
        hint = null;
  const _SectionLoad.failed(String error)
      : status = DiscoverSectionStatus.failed,
        data = null,
        message = error,
        hint = null;
  const _SectionLoad.empty()
      : status = DiscoverSectionStatus.empty,
        data = null,
        message = null,
        hint = null;
  const _SectionLoad.loginRequired(String text)
      : status = DiscoverSectionStatus.loginRequired,
        data = null,
        message = null,
        hint = text;
  const _SectionLoad.guide(String text)
      : status = DiscoverSectionStatus.guide,
        data = null,
        message = null,
        hint = text;
  const _SectionLoad.unavailable(String text)
      : status = DiscoverSectionStatus.unavailable,
        data = null,
        message = null,
        hint = text;

  final DiscoverSectionStatus status;
  final T? data;
  final String? message;
  final String? hint;
}

bool _isHiddenSection(_SectionLoad<Object?> section) =>
    section.status == DiscoverSectionStatus.empty;

/// 概念版登录态访问旧版「好友推荐」接口会固定得到上游 401；这不是用户网络
/// 故障，页面应降级为明确的不可用提示，而不是误导性地要求检查网络。
bool _isUpstreamUnauthorized(Object error) {
  final text = error.toString();
  return text.contains('HTTP 状态异常: 401') ||
      text.contains('HTTP Status') && text.contains('401');
}

class _DiscoverPageState extends State<DiscoverPage> {
  _SectionLoad<List<DiscoverCardItem>> _banner =
      const _SectionLoad<List<DiscoverCardItem>>.loading();
  _SectionLoad<_GroupContent> _yueku =
      const _SectionLoad<_GroupContent>.loading();
  _SectionLoad<_GroupContent> _yuekuFm =
      const _SectionLoad<_GroupContent>.loading();
  _SectionLoad<_GroupContent> _style =
      const _SectionLoad<_GroupContent>.loading();
  _SectionLoad<_GroupContent> _ai =
      const _SectionLoad<_GroupContent>.loading();
  _SectionLoad<List<DiscoverCardItem>> _pcDiantai =
      const _SectionLoad<List<DiscoverCardItem>>.loading();
  _SectionLoad<_GroupContent> _friend =
      const _SectionLoad<_GroupContent>.loading();
  _SectionLoad<_GroupContent> _history =
      const _SectionLoad<_GroupContent>.loading();
  _SectionLoad<List<DiscoverCardItem>> _topIp =
      const _SectionLoad<List<DiscoverCardItem>>.loading();
  _SectionLoad<_GroupContent> _youth =
      const _SectionLoad<_GroupContent>.loading();
  _SectionLoad<List<DiscoverAlbum>> _albums =
      const _SectionLoad<List<DiscoverAlbum>>.loading();
  _SectionLoad<_GroupContent> _brush =
      const _SectionLoad<_GroupContent>.loading();

  int _bannerGen = 0;
  int _yuekuGen = 0;
  int _yuekuFmGen = 0;
  int _styleGen = 0;
  int _aiGen = 0;
  int _pcDiantaiGen = 0;
  int _friendGen = 0;
  int _historyGen = 0;
  int _topIpGen = 0;
  int _youthGen = 0;
  int _albumsGen = 0;
  int _brushGen = 0;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;
  bool _authListenerAttached = false;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _lastLoggedIn = _isLoggedIn();
    _lastUserId = _authUserId();
    _lastRevision = _authIdentityRevision();
    _attachAuthListener();
    unawaited(_refreshAll(markLoading: false));
  }

  @override
  void dispose() {
    if (_authListenerAttached) {
      try {
        widget.auth.removeListener(_handleAuthChanged);
      } catch (_) {
        // 测试替身可能未实现 addListener/removeListener，忽略即可。
      }
    }
    super.dispose();
  }

  bool _isLoggedIn() {
    try {
      return widget.auth.isLoggedIn;
    } catch (_) {
      return false;
    }
  }

  String? _authUserId() {
    try {
      return widget.auth.currentUserId;
    } catch (_) {
      return null;
    }
  }

  int? _authIdentityRevision() {
    try {
      return widget.auth.identityRevision;
    } catch (_) {
      return null;
    }
  }

  void _attachAuthListener() {
    try {
      widget.auth.addListener(_handleAuthChanged);
      _authListenerAttached = true;
    } catch (_) {
      _authListenerAttached = false;
    }
  }

  void _handleAuthChanged() {
    // 与首页 / 云历史同口径：只有身份三元组（登录态、账号 id、身份修订号）
    // 任一变化才重载；同一账号的其它通知（点赞、资料刷新等）不重复请求。
    final loggedIn = _isLoggedIn();
    final userId = _authUserId();
    final revision = _authIdentityRevision();
    if (loggedIn == _lastLoggedIn &&
        userId == _lastUserId &&
        revision == _lastRevision) {
      return;
    }
    _lastLoggedIn = loggedIn;
    _lastUserId = userId;
    _lastRevision = revision;
    if (!mounted) return;
    unawaited(_reloadAccountSections());
  }

  /// 身份变化（切号 / 切号回滚 / 登录态变化）：同步递增代数并清空旧账号
  /// 数据与错误（未登录置登录提示），旧账号在途响应因代数不匹配被丢弃。
  Future<void> _reloadAccountSections() async {
    final loggedIn = _isLoggedIn();
    _friendGen++;
    _historyGen++;
    setState(() {
      if (loggedIn) {
        _friend = const _SectionLoad<_GroupContent>.loading();
        _history = const _SectionLoad<_GroupContent>.loading();
      } else {
        _friend = const _SectionLoad<_GroupContent>.loginRequired(
          '登录后查看每日好友推荐',
        );
        _history = const _SectionLoad<_GroupContent>.loginRequired(
          '登录后查看历史推荐',
        );
      }
    });
    if (!loggedIn) return;
    await Future.wait<void>([_loadFriend(), _loadHistory()]);
  }

  String _collectAlbumAudioIds() {
    final ids = <String>[];
    void add(Song? song) {
      final raw = song?.albumAudioId?.trim();
      if (raw == null || raw.isEmpty) return;
      if (!ids.contains(raw)) ids.add(raw);
    }

    try {
      add(widget.player.currentSong);
    } catch (_) {}
    try {
      for (final song in widget.player.queue) {
        add(song);
        if (ids.length >= 8) break;
      }
    } catch (_) {}
    return ids.take(8).join(',');
  }

  Future<void> _refreshAll({bool markLoading = true}) async {
    // 刷新在途守卫：下拉/按钮连点不并发重复发 12 路请求。
    if (_refreshing) return;
    _refreshing = true;
    if (markLoading && mounted) {
      setState(() {});
    }
    try {
      await Future.wait<void>([
        _loadBanner(markLoading: markLoading),
        _loadYueku(markLoading: markLoading),
        _loadYuekuFm(markLoading: markLoading),
        _loadStyle(markLoading: markLoading),
        _loadAi(markLoading: markLoading),
        _loadPcDiantai(markLoading: markLoading),
        _loadFriend(markLoading: markLoading),
        _loadHistory(markLoading: markLoading),
        _loadTopIp(markLoading: markLoading),
        _loadYouth(markLoading: markLoading),
        _loadAlbums(markLoading: markLoading),
        _loadBrush(markLoading: markLoading),
      ]);
    } finally {
      _refreshing = false;
      if (mounted) {
        setState(() {});
      }
    }
  }

  Future<void> _runSection<T>({
    required int gen,
    required int Function() currentGen,
    required void Function(_SectionLoad<T>) apply,
    required Future<Map<String, dynamic>> Function() request,
    required DiscoverParseResult<T> Function(Map<String, dynamic>) parse,
    required bool Function(T data) isEmpty,
    _SectionLoad<T>? Function(Object error)? mapError,
  }) async {
    try {
      final raw = await request();
      if (!mounted || gen != currentGen()) return;
      final parsed = parse(raw);
      if (parsed.failed) {
        final parsedError = parsed.error ?? '加载失败';
        final mapped = mapError?.call(parsedError);
        setState(() {
          apply(mapped ?? _SectionLoad<T>.failed(parsedError));
        });
        return;
      }
      final data = parsed.data;
      if (data == null || isEmpty(data)) {
        setState(() {
          apply(_SectionLoad<T>.empty());
        });
        return;
      }
      setState(() {
        apply(_SectionLoad<T>.ready(data));
      });
    } catch (error) {
      if (!mounted || gen != currentGen()) return;
      final mapped = mapError?.call(error);
      setState(() {
        apply(mapped ?? _SectionLoad<T>.failed(error.toString()));
      });
    }
  }

  DiscoverParseResult<_GroupContent> _parseGroupContent(
    Map<String, dynamic> raw, {
    required String fallbackTitle,
  }) {
    final groupsResult = parseDiscoverSongGroups(
      raw,
      fallbackTitle: fallbackTitle,
    );
    if (groupsResult.failed) {
      return DiscoverParseResult<_GroupContent>.failure(groupsResult.error);
    }
    final groups = groupsResult.data ?? const <DiscoverSongGroup>[];
    if (groups.isNotEmpty) {
      return DiscoverParseResult<_GroupContent>(
        data: _GroupContent(groups: groups),
      );
    }
    final cardsResult = parseDiscoverCards(raw);
    if (!cardsResult.failed) {
      final cards = cardsResult.data ?? const <DiscoverCardItem>[];
      if (cards.isNotEmpty) {
        return DiscoverParseResult<_GroupContent>(
          data: _GroupContent(cards: cards),
        );
      }
    }
    return const DiscoverParseResult<_GroupContent>(data: _GroupContent());
  }

  // -------------------------------------------------------------------------
  // 独立板块加载
  // -------------------------------------------------------------------------

  Future<void> _loadBanner({bool markLoading = true}) async {
    final gen = ++_bannerGen;
    if (markLoading && mounted) {
      setState(() {
        _banner = const _SectionLoad<List<DiscoverCardItem>>.loading();
      });
    }
    await _runSection<List<DiscoverCardItem>>(
      gen: gen,
      currentGen: () => _bannerGen,
      apply: (value) => _banner = value,
      request: () => widget.api.yuekuBanner(),
      parse: parseDiscoverCards,
      isEmpty: (list) => list.isEmpty,
    );
  }

  Future<void> _loadYueku({bool markLoading = true}) async {
    final gen = ++_yuekuGen;
    if (markLoading && mounted) {
      setState(() {
        _yueku = const _SectionLoad<_GroupContent>.loading();
      });
    }
    await _runSection<_GroupContent>(
      gen: gen,
      currentGen: () => _yuekuGen,
      apply: (value) => _yueku = value,
      request: () => widget.api.yueku(),
      parse: (raw) => _parseGroupContent(raw, fallbackTitle: '悦库推荐'),
      isEmpty: (content) => content.isEmpty,
    );
  }

  Future<void> _loadYuekuFm({bool markLoading = true}) async {
    final gen = ++_yuekuFmGen;
    if (markLoading && mounted) {
      setState(() {
        _yuekuFm = const _SectionLoad<_GroupContent>.loading();
      });
    }
    await _runSection<_GroupContent>(
      gen: gen,
      currentGen: () => _yuekuFmGen,
      apply: (value) => _yuekuFm = value,
      request: () => widget.api.yuekuFm(),
      parse: (raw) => _parseGroupContent(raw, fallbackTitle: '悦库 FM'),
      isEmpty: (content) => content.isEmpty,
    );
  }

  Future<void> _loadStyle({bool markLoading = true}) async {
    final gen = ++_styleGen;
    if (markLoading && mounted) {
      setState(() {
        _style = const _SectionLoad<_GroupContent>.loading();
      });
    }
    await _runSection<_GroupContent>(
      gen: gen,
      currentGen: () => _styleGen,
      apply: (value) => _style = value,
      request: () => widget.api.everydayStyleRecommend(),
      parse: (raw) => _parseGroupContent(raw, fallbackTitle: '每日风格推荐'),
      isEmpty: (content) => content.isEmpty,
    );
  }

  Future<void> _loadAi({bool markLoading = true}) async {
    final gen = ++_aiGen;
    final ids = _collectAlbumAudioIds();
    if (ids.isEmpty) {
      if (mounted) {
        setState(() {
          _ai = const _SectionLoad<_GroupContent>.guide(
            '播放几首歌后，为你生成 AI 推荐',
          );
        });
      }
      return;
    }
    if (markLoading && mounted) {
      setState(() {
        _ai = const _SectionLoad<_GroupContent>.loading();
      });
    }
    await _runSection<_GroupContent>(
      gen: gen,
      currentGen: () => _aiGen,
      apply: (value) => _ai = value,
      request: () => widget.api.aiRecommend(albumAudioIds: ids),
      parse: (raw) => _parseGroupContent(raw, fallbackTitle: 'AI 推荐'),
      isEmpty: (content) => content.isEmpty,
    );
  }

  Future<void> _loadPcDiantai({bool markLoading = true}) async {
    final gen = ++_pcDiantaiGen;
    if (markLoading && mounted) {
      setState(() {
        _pcDiantai = const _SectionLoad<List<DiscoverCardItem>>.loading();
      });
    }
    await _runSection<List<DiscoverCardItem>>(
      gen: gen,
      currentGen: () => _pcDiantaiGen,
      apply: (value) => _pcDiantai = value,
      request: () => widget.api.pcDiantai(),
      parse: parseDiscoverCards,
      isEmpty: (list) => list.isEmpty,
    );
  }

  Future<void> _loadFriend({bool markLoading = true}) async {
    final gen = ++_friendGen;
    if (!_isLoggedIn()) {
      if (mounted) {
        setState(() {
          _friend = const _SectionLoad<_GroupContent>.loginRequired(
            '登录后查看每日好友推荐',
          );
        });
      }
      return;
    }
    if (markLoading && mounted) {
      setState(() {
        _friend = const _SectionLoad<_GroupContent>.loading();
      });
    }
    await _runSection<_GroupContent>(
      gen: gen,
      currentGen: () => _friendGen,
      apply: (value) => _friend = value,
      request: () => widget.api.everydayFriend(),
      parse: (raw) => _parseGroupContent(raw, fallbackTitle: '每日好友推荐'),
      isEmpty: (content) => content.isEmpty,
      mapError: (error) => _isUpstreamUnauthorized(error)
          ? const _SectionLoad<_GroupContent>.unavailable('好友推荐暂不可用')
          : null,
    );
  }

  Future<void> _loadHistory({bool markLoading = true}) async {
    final gen = ++_historyGen;
    if (!_isLoggedIn()) {
      if (mounted) {
        setState(() {
          _history = const _SectionLoad<_GroupContent>.loginRequired(
            '登录后查看历史推荐',
          );
        });
      }
      return;
    }
    if (markLoading && mounted) {
      setState(() {
        _history = const _SectionLoad<_GroupContent>.loading();
      });
    }
    await _runSection<_GroupContent>(
      gen: gen,
      currentGen: () => _historyGen,
      apply: (value) => _history = value,
      request: () => widget.api.everydayHistory(),
      parse: (raw) => _parseGroupContent(raw, fallbackTitle: '历史推荐'),
      isEmpty: (content) => content.isEmpty,
    );
  }

  Future<void> _loadTopIp({bool markLoading = true}) async {
    final gen = ++_topIpGen;
    if (markLoading && mounted) {
      setState(() {
        _topIp = const _SectionLoad<List<DiscoverCardItem>>.loading();
      });
    }
    await _runSection<List<DiscoverCardItem>>(
      gen: gen,
      currentGen: () => _topIpGen,
      apply: (value) => _topIp = value,
      request: () => widget.api.topIp(),
      parse: parseDiscoverCards,
      isEmpty: (list) => list.isEmpty,
    );
  }

  Future<void> _loadYouth({bool markLoading = true}) async {
    final gen = ++_youthGen;
    if (markLoading && mounted) {
      setState(() {
        _youth = const _SectionLoad<_GroupContent>.loading();
      });
    }
    await _runSection<_GroupContent>(
      gen: gen,
      currentGen: () => _youthGen,
      apply: (value) => _youth = value,
      request: () => widget.api.topCardYouth(),
      parse: (raw) => _parseGroupContent(raw, fallbackTitle: '青春卡片'),
      isEmpty: (content) => content.isEmpty,
    );
  }

  Future<void> _loadAlbums({bool markLoading = true}) async {
    final gen = ++_albumsGen;
    if (markLoading && mounted) {
      setState(() {
        _albums = const _SectionLoad<List<DiscoverAlbum>>.loading();
      });
    }
    await _runSection<List<DiscoverAlbum>>(
      gen: gen,
      currentGen: () => _albumsGen,
      apply: (value) => _albums = value,
      request: () => widget.api.topAlbums(),
      parse: parseDiscoverAlbums,
      isEmpty: (list) => list.isEmpty,
    );
  }

  Future<void> _loadBrush({bool markLoading = true}) async {
    final gen = ++_brushGen;
    if (markLoading && mounted) {
      setState(() {
        _brush = const _SectionLoad<_GroupContent>.loading();
      });
    }
    await _runSection<_GroupContent>(
      gen: gen,
      currentGen: () => _brushGen,
      apply: (value) => _brush = value,
      request: () => widget.api.brush(),
      parse: (raw) => _parseGroupContent(raw, fallbackTitle: '刷刷'),
      isEmpty: (content) => content.isEmpty,
    );
  }

  // -------------------------------------------------------------------------
  // 播放入口
  // -------------------------------------------------------------------------

  void _playSong(Song song, List<Song> queue) {
    if (queue.isEmpty) return;
    try {
      if (openPlayerIfSameSong(
        context,
        player: widget.player,
        auth: widget.auth,
        song: song,
      )) {
        return;
      }
    } catch (_) {
      // 测试替身或异常情况下回退到直接播放。
    }
    widget.player.playSong(song, queue: List<Song>.of(queue));
  }

  void _onCardTap(DiscoverCardItem card) {
    if (card.songs.isEmpty) return;
    _playSong(card.songs.first, card.songs);
  }

  void _onGroupTap(DiscoverSongGroup group) {
    if (group.songs.isEmpty) return;
    _playSong(group.songs.first, group.songs);
  }

  // -------------------------------------------------------------------------
  // 功能入口：媒体库 / 青春 / 歌单广场 · 曲谱 / 全部新碟
  // -------------------------------------------------------------------------

  bool _openingFeature = false;

  Future<void> _openFeature(Widget Function() builder) async {
    if (_openingFeature) return;
    _openingFeature = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => builder()),
      );
    } finally {
      _openingFeature = false;
    }
  }

  void _openMediaLibrary() => unawaited(
    _openFeature(
      () => MediaLibraryPage(
        api: widget.api,
        auth: widget.auth,
        player: widget.player,
      ),
    ),
  );

  void _openYouth() => unawaited(
    _openFeature(
      () => YouthPage(
        api: widget.api,
        auth: widget.auth,
        player: widget.player,
      ),
    ),
  );

  void _openPlaylistSquare() => unawaited(
    _openFeature(
      () => PlaylistSquarePage(
        api: widget.api,
        auth: widget.auth,
        player: widget.player,
      ),
    ),
  );

  void _openNewAlbums() => unawaited(
    _openFeature(
      () => NewAlbumsPage(
        api: widget.api,
        auth: widget.auth,
        player: widget.player,
      ),
    ),
  );

  Widget _buildFeatureEntries(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    Widget tile({
      required Key key,
      required IconData icon,
      required String label,
      required String caption,
      required VoidCallback onTap,
    }) {
      return Expanded(
        child: Material(
          color: colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: key,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, color: colorScheme.primary, size: 22),
                  const SizedBox(height: 8),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    caption,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
      child: Row(
        children: [
          tile(
            key: const Key('discover_entry_media_library'),
            icon: Icons.video_library_outlined,
            label: '媒体库',
            caption: '视频 · 长音频 · IP',
            onTap: _openMediaLibrary,
          ),
          const SizedBox(width: AppSpacing.sm),
          tile(
            key: const Key('discover_entry_youth'),
            icon: Icons.auto_awesome_outlined,
            label: '青春',
            caption: '频道 · 动态',
            onTap: _openYouth,
          ),
          const SizedBox(width: AppSpacing.sm),
          tile(
            key: const Key('discover_entry_playlist_square'),
            icon: Icons.library_music_outlined,
            label: '歌单广场',
            caption: '曲谱 · 音效',
            onTap: _openPlaylistSquare,
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // UI 构建
  // -------------------------------------------------------------------------

  Widget _buildCardRail(List<DiscoverCardItem> cards) {
    return DiscoverCoverRail<DiscoverCardItem>(
      items: cards,
      itemWidth: 140,
      titleOf: (card) => card.title.isEmpty ? '精选推荐' : card.title,
      subtitleOf: (card) =>
          card.subtitle ?? (card.hasSongs ? card.songs.first.artist : ''),
      coverOf: (card) => card.coverUrl,
      onTapOf: (card) => card.hasSongs ? () => _onCardTap(card) : null,
    );
  }

  Widget _buildGroupContent(_GroupContent content, {bool flattenSongs = false}) {
    if (content.cards.isNotEmpty) return _buildCardRail(content.cards);
    final groups = content.groups;
    if (groups.isEmpty) return const SizedBox.shrink();

    Widget songRail(List<Song> songs) {
      return DiscoverCoverRail<Song>(
        items: songs,
        itemWidth: 112,
        titleOf: (song) => song.title,
        subtitleOf: (song) => song.artist,
        coverOf: (song) => song.coverUrl,
        onTapOf: (song) => () => _playSong(song, songs),
      );
    }

    if (flattenSongs) {
      return songRail(content.flatSongs);
    }
    if (groups.length == 1) {
      return songRail(groups.first.songs);
    }
    return DiscoverCoverRail<DiscoverSongGroup>(
      items: groups,
      itemWidth: 128,
      titleOf: (group) => group.title,
      subtitleOf: (group) =>
          group.subtitle ?? '${group.songs.length} 首 · ${group.songs.first.artist}',
      coverOf: (group) => group.coverUrl ?? group.songs.first.coverUrl,
      onTapOf: (group) => group.hasSongs ? () => _onGroupTap(group) : null,
    );
  }

  Widget _buildBannerSection() {
    final state = _banner;
    final cards = state.data;
    return DiscoverSection(
      key: const Key('discover_section_banner'),
      title: '悦库精选',
      status: state.status,
      errorMessage: state.message,
      onRetry: () => _loadBanner(),
      child: cards == null
          ? null
          : DiscoverBannerCarousel(
              cards: cards,
              onTapOf: (card) =>
                  card.hasSongs ? () => _onCardTap(card) : null,
            ),
    );
  }

  Widget _buildGroupSection({
    required Key key,
    required String title,
    required _SectionLoad<_GroupContent> state,
    required VoidCallback onRetry,
    bool flattenSongs = false,
  }) {
    final content = state.data;
    return DiscoverSection(
      key: key,
      title: title,
      status: state.status,
      errorMessage: state.message,
      hintText: state.hint,
      onRetry: onRetry,
      child: content == null
          ? null
          : _buildGroupContent(content, flattenSongs: flattenSongs),
    );
  }

  Widget _buildCardsSection({
    required Key key,
    required String title,
    required _SectionLoad<List<DiscoverCardItem>> state,
    required VoidCallback onRetry,
  }) {
    final cards = state.data;
    return DiscoverSection(
      key: key,
      title: title,
      status: state.status,
      errorMessage: state.message,
      onRetry: onRetry,
      child: cards == null ? null : _buildCardRail(cards),
    );
  }

  Widget _buildAlbumsSection() {
    final state = _albums;
    final albums = state.data;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return DiscoverSection(
      key: const Key('discover_section_albums'),
      title: '新碟上架',
      status: state.status,
      errorMessage: state.message,
      onRetry: () => _loadAlbums(),
      action: state.status == DiscoverSectionStatus.ready
          ? InkWell(
              key: const Key('discover_albums_more'),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              onTap: _openNewAlbums,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 4,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '全部',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: colorScheme.primary,
                    ),
                  ],
                ),
              ),
            )
          : null,
      child: albums == null
          ? null
          : DiscoverCoverRail<DiscoverAlbum>(
              items: albums,
              itemWidth: 128,
              titleOf: (album) => album.name.isEmpty ? '新碟推荐' : album.name,
              subtitleOf: (album) {
                final parts = <String>[
                  if (album.artist.isNotEmpty) album.artist,
                  if (album.publishDate != null &&
                      album.publishDate!.isNotEmpty)
                    album.publishDate!,
                ];
                return parts.isEmpty ? '新碟上架' : parts.join(' · ');
              },
              coverOf: (album) => album.coverUrl,
              onTapOf: (album) => album.hasSongs
                  ? () => _playSong(album.songs.first, album.songs)
                  : null,
            ),
    );
  }

  Widget _buildBottomSpacer() {
    return AnimatedBuilder(
      animation: widget.player,
      builder: (context, _) {
        final isDesktop = isDesktopFormFactor;
        final size = MediaQuery.sizeOf(context);
        final isCarMode = !isDesktop &&
            size.width > size.height &&
            ThemeController.instance.carModeEnabled;
        final visible =
            !isDesktop && !isCarMode && widget.player.currentSong != null;
        return SizedBox(height: visible ? 88 : 28);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final sections = <Widget>[
      _buildBannerSection(),
      _buildGroupSection(
        key: const Key('discover_section_yueku'),
        title: '悦库',
        state: _yueku,
        onRetry: () => _loadYueku(),
      ),
      _buildGroupSection(
        key: const Key('discover_section_yueku_fm'),
        title: '悦库 FM',
        state: _yuekuFm,
        onRetry: () => _loadYuekuFm(),
      ),
      _buildGroupSection(
        key: const Key('discover_section_style'),
        title: '每日风格推荐',
        state: _style,
        onRetry: () => _loadStyle(),
      ),
      _buildGroupSection(
        key: const Key('discover_section_ai'),
        title: 'AI 推荐',
        state: _ai,
        onRetry: () => _loadAi(),
        flattenSongs: true,
      ),
      _buildCardsSection(
        key: const Key('discover_section_pc_diantai'),
        title: 'PC 电台',
        state: _pcDiantai,
        onRetry: () => _loadPcDiantai(),
      ),
      _buildGroupSection(
        key: const Key('discover_section_friend'),
        title: '每日好友推荐',
        state: _friend,
        onRetry: () => _loadFriend(),
      ),
      _buildGroupSection(
        key: const Key('discover_section_history'),
        title: '历史推荐',
        state: _history,
        onRetry: () => _loadHistory(),
      ),
      _buildCardsSection(
        key: const Key('discover_section_top_ip'),
        title: 'Top IP',
        state: _topIp,
        onRetry: () => _loadTopIp(),
      ),
      _buildGroupSection(
        key: const Key('discover_section_youth'),
        title: '青春卡片',
        state: _youth,
        onRetry: () => _loadYouth(),
      ),
      _buildAlbumsSection(),
      _buildGroupSection(
        key: const Key('discover_section_brush'),
        title: '刷刷',
        state: _brush,
        onRetry: () => _loadBrush(),
        flattenSongs: true,
      ),
    ];
    final allEmpty =
        _isHiddenSection(_banner) &&
        _isHiddenSection(_yueku) &&
        _isHiddenSection(_yuekuFm) &&
        _isHiddenSection(_style) &&
        _isHiddenSection(_ai) &&
        _isHiddenSection(_pcDiantai) &&
        _isHiddenSection(_friend) &&
        _isHiddenSection(_history) &&
        _isHiddenSection(_topIp) &&
        _isHiddenSection(_youth) &&
        _isHiddenSection(_albums) &&
        _isHiddenSection(_brush);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('发现'),
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        actions: [
          IconButton(
            key: const Key('discover_refresh_button'),
            tooltip: '刷新',
            onPressed: _refreshing ? null : () => unawaited(_refreshAll()),
            icon: _refreshing
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colorScheme.primary,
                    ),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: RefreshIndicator(
              color: colorScheme.primary,
              backgroundColor: colorScheme.surfaceContainerHigh,
              onRefresh: () => _refreshAll(),
              child: CustomScrollView(
                key: const Key('discover_scroll_view'),
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(child: _buildFeatureEntries(context)),
                  if (allEmpty)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: AppEmptyState(
                        icon: Icons.explore_off_rounded,
                        title: '暂时没有发现内容',
                        subtitle: '下拉刷新或稍后再试',
                      ),
                    )
                  else ...[
                    ...sections.map(
                      (section) => SliverToBoxAdapter(child: section),
                    ),
                    SliverToBoxAdapter(child: _buildBottomSpacer()),
                  ],
                ],
              ),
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
