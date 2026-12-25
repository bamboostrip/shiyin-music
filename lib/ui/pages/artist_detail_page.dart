import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../core/api_client.dart';
import '../../models/artist_extras.dart';
import '../../models/music_models.dart';
import '../../models/song_extras.dart';
import '../../services/music_api.dart';
import '../widgets/app_feedback.dart';
import '../widgets/artist_extras_widgets.dart';
import '../widgets/artwork.dart';
import '../widgets/mini_player.dart';
import '../widgets/song_action_sheets.dart';
import '../widgets/album_grid.dart';
import '../widgets/app_song_row.dart';
import '../widgets/desktop_song_table_row.dart';
import '../widgets/expandable_intro.dart';
import '../adaptive_layout.dart';
import '../form_factor.dart';
import '../player/song_tap_handler.dart';
import 'artist_albums_page.dart';
import 'login_page.dart';
import 'mv_preview_page.dart';
import 'playlist_detail_page.dart';

class ArtistDetailPage extends StatefulWidget {
  const ArtistDetailPage({
    super.key,
    required this.api,
    required this.auth,
    required this.artist,
    required this.player,
    this.loginPageBuilder,
  });

  final MusicApi api;
  final AuthController auth;
  final ArtistRef artist;
  final PlayerController player;

  /// 自定义登录页构建（默认打开 [LoginPage]；测试可注入替身）。
  final WidgetBuilder? loginPageBuilder;

  @override
  State<ArtistDetailPage> createState() => _ArtistDetailPageState();
}

enum _ArtistTab { songs, albums, followNew, videos, honours }

class _ArtistDetailPageState extends State<ArtistDetailPage> {
  static const _pageSize = 30;

  /// 头部展开高度（移动端）。
  static const _headerExpandedHeightMobile = 286.0;

  /// 头部展开高度（PC 桌面端）。
  static const _headerExpandedHeightDesktop = 210.0;

  final _scrollController = ScrollController();
  final _songs = <Song>[];
  final _albums = <ArtistAlbum>[];

  /// 专辑数量分页（issue #188）：首屏只取 20 张，超出部分在「查看全部」
  /// 分页页按页加载，避免歌手页首屏被大量专辑拖慢。
  var _hasMoreAlbums = false;

  _ArtistTab _selectedTab = _ArtistTab.songs;
  bool _isProgressiveLoading = false;
  int _progressiveEpoch = 0;

  ArtistDetail? _detail;
  String? _resolvedArtistId;
  String? _focusedSongKey;
  var _nextPage = 1;
  var _hasMore = true;
  var _isInitialLoading = true;
  var _isLoadingMore = false;
  var _isHeaderCollapsed = false;
  String? _errorMessage;
  String? _loadMoreError;

  /// 当前登录账号是否已关注本歌手。
  bool _isFollowing = false;

  /// 关注/取消关注请求是否在途（按钮禁用并显示小进度圈）。
  bool _followBusy = false;

  /// 最近一次关注状态查询对应的「登录态|用户 id|歌手 id」键（含在途请求），
  /// 同一键不重复请求；登录/切号或解析到新的歌手 id 时会自然变化。
  /// 关注操作开始后会清空（置脏），让后续刷新重新查询当前身份。
  String? _followQueryIdentity;

  /// 关注状态查询代次：切号、重新查询或页面销毁后用于丢弃过期响应。
  int _followEpoch = 0;

  /// 最近一次观察到的登录态、用户 id 与身份代次，用于过滤无关的 auth notify。
  bool _lastAuthLoggedIn = false;
  String? _lastAuthUserId;
  int? _lastAuthIdentityRevision;

  /// 专辑卡片路由防重入时间戳（桌面双击会连触两次 onTap）。
  DateTime? _lastAlbumNavAt;

  /// 关注新歌 / 视频 / 荣誉分页大小。
  static const _extrasPageSize = 30;

  static const _followSortOptions = <ArtistChipOption>[
    ArtistChipOption(value: '1', label: '时间'),
    ArtistChipOption(value: '2', label: '亲密度'),
  ];

  static const _videoTagOptions = <ArtistChipOption>[
    ArtistChipOption(value: 'all', label: '全部'),
    ArtistChipOption(value: 'official', label: '官方'),
    ArtistChipOption(value: 'live', label: '现场'),
    ArtistChipOption(value: 'fan', label: '饭制'),
    ArtistChipOption(value: 'artist', label: '歌手发布'),
  ];

  // ----- 写真图集（GET /artist/extend） -----
  List<ArtistExtendImage> _photos = const [];
  int _photosEpoch = 0;

  // ----- 关注新歌（POST /artist/follow/newsongs） -----
  int _followSort = 1;
  List<ArtistFollowNewSongGroup> _followGroups = const [];
  int _followCursor = 0;
  bool _followHasMore = false;
  bool _followInitialLoading = false;
  bool _followLoadingMore = false;
  bool _followLoaded = false;
  String? _followError;
  String? _followLoadMoreError;
  int _newsongsEpoch = 0;

  // ----- 视频（GET /artist/videos） -----
  String _videoTag = 'all';
  List<ArtistVideo> _videos = const [];
  int _videoPage = 1;
  bool _videosHasMore = false;
  bool _videosInitialLoading = false;
  bool _videosLoadingMore = false;
  bool _videosLoaded = false;
  String? _videosError;
  String? _videosLoadMoreError;
  int _videosEpoch = 0;
  Timer? _videoTagDebounce;

  // ----- 荣誉（POST /artist/honour） -----
  List<ArtistHonourItem> _honours = const [];
  int _honourPage = 1;
  bool _honoursHasMore = false;
  bool _honoursInitialLoading = false;
  bool _honoursLoadingMore = false;
  bool _honoursLoaded = false;
  String? _honoursError;
  String? _honoursLoadMoreError;
  int _honoursEpoch = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _lastAuthLoggedIn = _authIsLoggedIn();
    _lastAuthUserId = _authUserId();
    _lastAuthIdentityRevision = _authIdentityRevision();
    widget.auth.addListener(_onAuthChanged);
    _refreshFollowState();
    _loadInitial();
  }

  @override
  void dispose() {
    _followEpoch++;
    _photosEpoch++;
    _videosEpoch++;
    _videoTagDebounce?.cancel();
    _videoTagDebounce = null;
    _honoursEpoch++;
    widget.auth.removeListener(_onAuthChanged);
    _progressiveEpoch++;
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _songs.clear();
    _detail = null;
    super.dispose();
  }

  Future<void> _loadInitial() async {
    _progressiveEpoch++;
    _clearExtras();
    setState(() {
      _detail = null;
      _songs.clear();
      _albums.clear();
      _hasMoreAlbums = false;
      _nextPage = 1;
      _hasMore = true;
      _isInitialLoading = true;
      _isLoadingMore = false;
      _isProgressiveLoading = false;
      _isHeaderCollapsed = false;
      _errorMessage = null;
      _loadMoreError = null;
    });

    try {
      var artistId = widget.artist.id;

      // If no ID (e.g. from search results), try to find it by name
      if (artistId.isEmpty && widget.artist.name.isNotEmpty) {
        final targetName = widget.artist.name.toLowerCase();

        // Try 1: search songs and match artist name
        final searchResults = await widget.api.searchSongs(
          widget.artist.name,
          pageSize: 10,
        );
        for (final song in searchResults) {
          for (final a in song.artists) {
            if (a.id.isNotEmpty && a.name.toLowerCase().contains(targetName)) {
              artistId = a.id;
              break;
            }
          }
          if (artistId.isNotEmpty) break;
        }
      }

      if (artistId.isEmpty) {
        if (!mounted) return;
        setState(() {
          _errorMessage = '未找到该歌手';
          _isInitialLoading = false;
        });
        return;
      }

      _resolvedArtistId = artistId;
      // 写真在解析出歌手 id 后异步加载，失败/为空时静默隐藏，不阻塞首屏。
      _loadPhotos(artistId);
      // 从搜索进入时构造参数可能没有 id，解析出真实歌手 id 后再补查关注状态
      // （initState 已用构造参数 id 查过时，同键会被去重，不会重复请求）。
      _refreshFollowState();

      final results = await Future.wait([
        widget.api.artistDetail(artistId),
        widget.api.artistAudios(
          artistId,
          page: 1,
          pageSize: _pageSize,
          sort: 'hot',
        ),
        _loadAlbumsSafe(artistId),
      ]);
      if (!mounted) return;

      final detail = results[0] as ArtistDetail;
      final songs = results[1] as List<Song>;
      final albumPage = results[2] as ArtistAlbumPage;
      setState(() {
        _detail = detail;
        _songs.addAll(songs);
        _albums.addAll(albumPage.albums);
        _hasMoreAlbums = albumPage.hasMore;
        _nextPage = 2;
        _hasMore = songs.length == _pageSize;
        _isInitialLoading = false;
      });
      if (_hasMore) {
        _startProgressiveLoading();
      }
      _ensureSelectedExtrasLoaded();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _errorMessage = error.toString();
        _isInitialLoading = false;
      });
    }
  }

  /// 当前要查询/关注的歌手 id：优先使用已解析出的 id，回退构造参数 id。
  String get _followArtistId => _resolvedArtistId ?? widget.artist.id;

  /// 防御式读取登录态：部分测试 Fake 未实现 [AuthController.isLoggedIn]，
  /// 经 noSuchMethod 访问会抛错，这里统一按未登录处理。
  bool _authIsLoggedIn() {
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

  /// 防御式读取身份代次：fake AuthController 未实现时按未知（null）处理，
  /// 不影响仅靠登录态/用户 id 的既有行为。
  int? _authIdentityRevision() {
    try {
      return widget.auth.identityRevision;
    } catch (_) {
      return null;
    }
  }

  /// 登录/切号/退出时重新刷新关注状态；只有身份真实变化才触发，
  /// 避免资料刷新等无关 notify 造成重复请求或循环。
  /// 身份代次变化（含 A→B→A 切号回滚）也视为身份变化，作废旧查询。
  void _onAuthChanged() {
    final loggedIn = _authIsLoggedIn();
    final userId = _authUserId();
    final revision = _authIdentityRevision();
    final revisionChanged = revision != _lastAuthIdentityRevision;
    if (!revisionChanged &&
        loggedIn == _lastAuthLoggedIn &&
        userId == _lastAuthUserId) {
      return;
    }
    _lastAuthLoggedIn = loggedIn;
    _lastAuthUserId = userId;
    _lastAuthIdentityRevision = revision;
    if (revisionChanged) {
      _followEpoch++;
      _followQueryIdentity = null;
    }
    // 身份已变：旧账号的关注状态不再可信，先复位再按新身份查询。
    if (mounted && _isFollowing) {
      setState(() => _isFollowing = false);
    }
    _refreshFollowState();
    _onAuthIdentityChanged(loggedIn);
  }

  /// 查询关注状态：仅登录后请求；同一「登录态 + 用户 + 歌手 id」只查一次
  /// （含在途请求），查询异常吞掉并按未关注处理。
  Future<void> _refreshFollowState() async {
    final loggedIn = _authIsLoggedIn();
    final userId = _authUserId();
    final revision = _authIdentityRevision();
    final artistId = _followArtistId;
    final identity =
        '${loggedIn ? 1 : 0}|${userId ?? ''}|${revision ?? ''}|$artistId';

    if (_followQueryIdentity == identity) return;

    // 未登录或歌手 id 尚未解析（如搜索进入、名字无法定位 id）时不发请求，
    // 清除可能残留的旧关注状态。
    if (!loggedIn || artistId.trim().isEmpty) {
      _followQueryIdentity = identity;
      _followEpoch++;
      if (mounted && _isFollowing) {
        setState(() => _isFollowing = false);
      }
      return;
    }

    _followQueryIdentity = identity;
    final epoch = ++_followEpoch;
    var followed = false;
    try {
      followed = await widget.api.isArtistFollowed(artistId);
    } catch (_) {
      // 查询失败保持未关注展示，不阻塞歌手页内容。
      followed = false;
    }
    if (!mounted || epoch != _followEpoch) return;
    if (followed != _isFollowing) {
      setState(() => _isFollowing = followed);
    }
  }

  void _showFollowSnackBar(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _toggleFollow() async {
    if (_followBusy) return;
    if (!_authIsLoggedIn()) {
      _showFollowSnackBar('请先登录后再关注歌手');
      return;
    }
    final artistId = _followArtistId;
    if (artistId.trim().isEmpty) {
      _showFollowSnackBar('操作失败，请稍后重试');
      return;
    }

    final wasFollowing = _isFollowing;
    final authUserId = _authUserId();
    // 用户已明确的关注操作优先于在途的关注状态查询：递增代次让旧查询
    // 结果失效，并清空身份键，避免后续登录态通知被过期键去重。
    _followEpoch++;
    _followQueryIdentity = null;
    setState(() => _followBusy = true);
    try {
      if (wasFollowing) {
        await widget.api.artistUnfollow(artistId);
      } else {
        await widget.api.artistFollow(artistId);
      }
      if (!mounted) return;
      if (_authUserId() != authUserId) {
        // 操作在途期间切换了账号：不要把旧账号的结果写到新身份上，
        // 交给 _refreshFollowState 按新身份重新查询。
        _refreshFollowState();
        return;
      }
      // 成功后本地状态即权威，再次递增代次防止在途旧查询回写。
      _followEpoch++;
      _followQueryIdentity = null;
      setState(() => _isFollowing = !wasFollowing);
      _showFollowSnackBar(wasFollowing ? '已取消关注' : '已关注');
    } on ApiException catch (error) {
      if (!mounted) return;
      _showFollowSnackBar(error.message);
    } catch (_) {
      if (!mounted) return;
      _showFollowSnackBar('操作失败，请稍后重试');
    } finally {
      if (mounted) {
        setState(() => _followBusy = false);
      } else {
        _followBusy = false;
      }
    }
  }

  Widget _buildFollowBar(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isFollowing = _isFollowing;
    final icon = _followBusy
        ? SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: colorScheme.primary,
            ),
          )
        : Icon(
            isFollowing
                ? Icons.person_remove_alt_1_rounded
                : Icons.person_add_alt_1_rounded,
            size: 18,
          );
    final label = Text(isFollowing ? '已关注' : '关注');
    final onPressed = _followBusy ? null : _toggleFollow;
    final sidePadding = isDesktopFormFactor ? 18.0 : 16.0;
    return SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(sidePadding, 12, sidePadding, 0),
        child: Row(
          children: [
            if (isFollowing)
              OutlinedButton.icon(
                onPressed: onPressed,
                icon: icon,
                label: label,
              )
            else
              FilledButton.tonalIcon(
                onPressed: onPressed,
                icon: icon,
                label: label,
              ),
          ],
        ),
      ),
    );
  }

  // ==========================================================================
  // 歌手页增强：写真 / 关注新歌 / 视频 / 荣誉
  // ==========================================================================

  String get _envelopeFailureMessage =>
      friendlyServiceErrorMessage(ApiException('请求失败'));

  void _clearFollowState() {
    _newsongsEpoch++;
    _followGroups = const [];
    _followCursor = 0;
    _followHasMore = false;
    _followInitialLoading = false;
    _followLoadingMore = false;
    _followLoaded = false;
    _followError = null;
    _followLoadMoreError = null;
  }

  void _clearExtras() {
    _photosEpoch++;
    _photos = const [];
    _clearFollowState();
    _videosEpoch++;
    _videoTagDebounce?.cancel();
    _videoTagDebounce = null;
    _videoTag = 'all';
    _videos = const [];
    _videoPage = 1;
    _videosHasMore = false;
    _videosInitialLoading = false;
    _videosLoadingMore = false;
    _videosLoaded = false;
    _videosError = null;
    _videosLoadMoreError = null;
    _honoursEpoch++;
    _honours = const [];
    _honourPage = 1;
    _honoursHasMore = false;
    _honoursInitialLoading = false;
    _honoursLoadingMore = false;
    _honoursLoaded = false;
    _honoursError = null;
    _honoursLoadMoreError = null;
  }

  /// 登录/切号/退出时：清空关注新歌（依赖账号），若当前正停留在该 tab 则按新
  /// 身份重新加载或展示登录引导；旧请求的代次已递增，迟到响应会被丢弃。
  void _onAuthIdentityChanged(bool loggedIn) {
    final hadState = _followGroups.isNotEmpty ||
        _followLoaded ||
        _followInitialLoading ||
        _followLoadingMore ||
        _followHasMore ||
        _followError != null ||
        _followLoadMoreError != null;
    _clearFollowState();
    if (!mounted) return;
    if (hadState && _selectedTab == _ArtistTab.followNew) {
      setState(() {});
    }
    if (loggedIn && _selectedTab == _ArtistTab.followNew) {
      _loadFollowNewsongs(reset: true);
    }
  }

  Future<void> _goLogin() async {
    final wasLoggedIn = _authIsLoggedIn();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) =>
            widget.loginPageBuilder?.call(context) ??
            LoginPage(auth: widget.auth, api: widget.api),
      ),
    );
    if (!mounted) return;
    // 登录成功时登录页会自动 pop：正常路径由 auth 监听（_onAuthChanged →
    // _onAuthIdentityChanged）触发关注新歌加载并同步身份基线；测试替身只改
    // 状态不 notify 时，这里补一次加载，避免重复请求。
    if (_authIsLoggedIn() && !wasLoggedIn && !_lastAuthLoggedIn) {
      _lastAuthLoggedIn = true;
      _lastAuthUserId = _authUserId();
      _lastAuthIdentityRevision = _authIdentityRevision();
      if (_selectedTab == _ArtistTab.followNew) {
        _loadFollowNewsongs(reset: true);
      }
    }
  }

  void _ensureSelectedExtrasLoaded() {
    switch (_selectedTab) {
      case _ArtistTab.followNew:
        _ensureFollowNewsongs();
      case _ArtistTab.videos:
        _ensureVideosLoaded();
      case _ArtistTab.honours:
        _ensureHonoursLoaded();
      case _ArtistTab.songs:
      case _ArtistTab.albums:
        break;
    }
  }

  void _onTabSelected(_ArtistTab tab) {
    if (_selectedTab == tab) return;
    setState(() => _selectedTab = tab);
    _ensureSelectedExtrasLoaded();
  }

  // ----- 写真 -----

  Future<void> _loadPhotos(String artistId) async {
    if (artistId.trim().isEmpty) return;
    final epoch = ++_photosEpoch;
    try {
      final raw = await widget.api.artistExtendImages(artistId);
      if (!mounted || epoch != _photosEpoch) return;
      final photos = parseArtistExtendImages(raw);
      if (photos.isEmpty) return;
      setState(() => _photos = photos);
    } catch (_) {
      // 写真加载失败或无数据：静默隐藏整块，不影响其他内容。
    }
  }

  // ----- 关注新歌 -----

  void _ensureFollowNewsongs() {
    if (!_authIsLoggedIn()) return;
    if (_followLoaded || _followInitialLoading || _followLoadingMore) return;
    if (_followError != null || _followLoadMoreError != null) return;
    _loadFollowNewsongs(reset: true);
  }

  void _onFollowSortSelected(String value) {
    final parsed = int.tryParse(value);
    final sort = parsed == 2 ? 2 : 1;
    if (sort == _followSort) return;
    setState(() => _followSort = sort);
    _loadFollowNewsongs(reset: true);
  }

  void _playFollowSong(Song song) {
    final queue = <Song>[];
    for (final group in _followGroups) {
      queue.addAll(group.songs);
    }
    widget.player.playSong(song, queue: queue.isEmpty ? [song] : queue);
  }

  Future<void> _loadFollowNewsongs({required bool reset}) async {
    if (!_authIsLoggedIn()) return;
    if (!reset &&
        (_followLoadingMore || _followInitialLoading || !_followHasMore)) {
      return;
    }
    final previousCursor = reset ? 0 : _followCursor;
    final sort = _followSort;
    final epoch = reset ? ++_newsongsEpoch : _newsongsEpoch;
    if (!mounted) return;
    if (reset) {
      setState(() {
        _followInitialLoading = true;
        _followLoadingMore = false;
        _followError = null;
        _followLoadMoreError = null;
        _followGroups = const [];
        _followCursor = 0;
        _followHasMore = false;
        _followLoaded = false;
      });
    } else {
      setState(() {
        _followLoadingMore = true;
        _followLoadMoreError = null;
      });
    }
    try {
      final raw = await widget.api.artistFollowNewsongs(
        lastAlbumId: previousCursor,
        pageSize: _extrasPageSize,
        optSort: sort,
      );
      if (!mounted || epoch != _newsongsEpoch) return;
      if (!_authIsLoggedIn() || _followSort != sort) return;
      final page = parseArtistFollowNewsongs(
        raw,
        requestedLastAlbumId: previousCursor,
        pageSize: _extrasPageSize,
      );
      if (page == null) {
        _setFollowFailure(reset, _envelopeFailureMessage);
        return;
      }
      setState(() {
        final merged = reset
            ? <ArtistFollowNewSongGroup>[]
            : List<ArtistFollowNewSongGroup>.of(_followGroups);
        final keys = merged.map((group) => group.dedupKey).toSet();
        for (final group in page.groups) {
          if (keys.add(group.dedupKey)) merged.add(group);
        }
        _followGroups = merged;
        _followCursor = page.lastAlbumId;
        _followHasMore = page.hasMore &&
            page.lastAlbumId > 0 &&
            page.lastAlbumId != previousCursor;
        _followInitialLoading = false;
        _followLoadingMore = false;
        _followError = null;
        _followLoadMoreError = null;
        _followLoaded = true;
      });
    } catch (error) {
      if (!mounted || epoch != _newsongsEpoch) return;
      _setFollowFailure(reset, friendlyServiceErrorMessage(error));
    }
  }

  void _setFollowFailure(bool reset, String message) {
    if (!mounted) return;
    setState(() {
      if (reset) {
        _followInitialLoading = false;
        _followError = message;
        _followLoaded = false;
      } else {
        _followLoadingMore = false;
        _followLoadMoreError = message;
      }
    });
  }

  // ----- 视频 -----

  void _ensureVideosLoaded() {
    if (_videosLoaded || _videosInitialLoading || _videosLoadingMore) return;
    if (_videosError != null || _videosLoadMoreError != null) return;
    if (_videoTagDebounce?.isActive ?? false) return;
    _loadVideos(reset: true);
  }

  void _onVideoTagSelected(String value) {
    if (value == _videoTag) return;
    _videoTagDebounce?.cancel();
    _videosEpoch++;
    setState(() {
      _videoTag = value;
      _videos = const [];
      _videosHasMore = false;
      _videosInitialLoading = false;
      _videosLoadingMore = false;
      _videosError = null;
      _videosLoadMoreError = null;
      _videosLoaded = false;
      _videoPage = 1;
    });
    _videoTagDebounce = Timer(const Duration(milliseconds: 220), () {
      _videoTagDebounce = null;
      if (!mounted || _videoTag != value) return;
      _loadVideos(reset: true);
    });
  }

  Future<void> _loadVideos({required bool reset}) async {
    final artistId = _resolvedArtistId ?? widget.artist.id;
    if (artistId.trim().isEmpty) return;
    if (!reset &&
        (_videosLoadingMore || _videosInitialLoading || !_videosHasMore)) {
      return;
    }
    final targetPage = reset ? 1 : _videoPage + 1;
    final tag = _videoTag;
    final epoch = reset ? ++_videosEpoch : _videosEpoch;
    if (!mounted) return;
    if (reset) {
      setState(() {
        _videosInitialLoading = true;
        _videosLoadingMore = false;
        _videosError = null;
        _videosLoadMoreError = null;
        _videos = const [];
        _videosHasMore = false;
        _videosLoaded = false;
        _videoPage = 1;
      });
    } else {
      setState(() {
        _videosLoadingMore = true;
        _videosLoadMoreError = null;
      });
    }
    try {
      final raw = await widget.api.artistVideos(
        artistId,
        page: targetPage,
        pageSize: _extrasPageSize,
        tag: tag,
      );
      if (!mounted || epoch != _videosEpoch || _videoTag != tag) return;
      final page = parseArtistVideos(
        raw,
        page: targetPage,
        pageSize: _extrasPageSize,
      );
      if (page == null) {
        _setVideosFailure(reset, _envelopeFailureMessage);
        return;
      }
      setState(() {
        final merged = reset ? <ArtistVideo>[] : List<ArtistVideo>.of(_videos);
        final keys = merged.map((video) => video.dedupKey).toSet();
        for (final video in page.videos) {
          if (keys.add(video.dedupKey)) merged.add(video);
        }
        _videos = merged;
        _videoPage = targetPage;
        _videosHasMore = page.hasMore;
        _videosInitialLoading = false;
        _videosLoadingMore = false;
        _videosError = null;
        _videosLoadMoreError = null;
        _videosLoaded = true;
      });
    } catch (error) {
      if (!mounted || epoch != _videosEpoch || _videoTag != tag) return;
      _setVideosFailure(reset, friendlyServiceErrorMessage(error));
    }
  }

  void _setVideosFailure(bool reset, String message) {
    if (!mounted) return;
    setState(() {
      if (reset) {
        _videosInitialLoading = false;
        _videosError = message;
        _videosLoaded = false;
      } else {
        _videosLoadingMore = false;
        _videosLoadMoreError = message;
      }
    });
  }

  /// 点击视频：复用 UI-03 的 MvPreviewPage（videoDetail 取 hash → videoUrl 取
  /// 地址 → url_launcher 外部浏览器打开；工程无 video_player 依赖）。
  void _openVideo(ArtistVideo video) {
    if (!video.canOpen) {
      _showFollowSnackBar('该视频暂无可播放地址');
      return;
    }
    final artistName = _detail?.name ?? widget.artist.name;
    final videoAuthor = video.authorName?.trim();
    final singer = (videoAuthor != null && videoAuthor.isNotEmpty)
        ? videoAuthor
        : artistName;
    final videoId = video.id;
    final videoHash = video.hash;
    final fallbackId = videoHash ?? video.title;
    final song = Song(
      id: videoId.isNotEmpty ? videoId : fallbackId,
      title: video.title,
      artist: singer,
      hash: videoHash ?? '',
      coverUrl: video.coverUrl,
      duration: video.duration,
    );
    final mv = SongMvInfo(
      videoId: videoId.isNotEmpty ? videoId : null,
      name: video.title,
      singer: singer,
      coverUrl: video.coverUrl,
      duration: video.duration,
      hash: videoHash,
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MvPreviewPage(api: widget.api, song: song, mv: mv),
      ),
    );
  }

  // ----- 荣誉 -----

  void _ensureHonoursLoaded() {
    if (_honoursLoaded || _honoursInitialLoading || _honoursLoadingMore) {
      return;
    }
    if (_honoursError != null || _honoursLoadMoreError != null) return;
    _loadHonours(reset: true);
  }

  Future<void> _loadHonours({required bool reset}) async {
    final artistId = _resolvedArtistId ?? widget.artist.id;
    if (artistId.trim().isEmpty) return;
    if (!reset &&
        (_honoursLoadingMore || _honoursInitialLoading || !_honoursHasMore)) {
      return;
    }
    final targetPage = reset ? 1 : _honourPage + 1;
    final epoch = reset ? ++_honoursEpoch : _honoursEpoch;
    if (!mounted) return;
    if (reset) {
      setState(() {
        _honoursInitialLoading = true;
        _honoursLoadingMore = false;
        _honoursError = null;
        _honoursLoadMoreError = null;
        _honours = const [];
        _honoursHasMore = false;
        _honoursLoaded = false;
        _honourPage = 1;
      });
    } else {
      setState(() {
        _honoursLoadingMore = true;
        _honoursLoadMoreError = null;
      });
    }
    try {
      final raw = await widget.api.artistHonour(
        artistId,
        page: targetPage,
        pageSize: _extrasPageSize,
      );
      if (!mounted || epoch != _honoursEpoch) return;
      final page = parseArtistHonours(
        raw,
        page: targetPage,
        pageSize: _extrasPageSize,
      );
      if (page == null) {
        _setHonoursFailure(reset, _envelopeFailureMessage);
        return;
      }
      setState(() {
        final merged =
            reset ? <ArtistHonourItem>[] : List<ArtistHonourItem>.of(_honours);
        final keys = merged.map(_honourDedupKey).toSet();
        for (final item in page.items) {
          if (keys.add(_honourDedupKey(item))) merged.add(item);
        }
        _honours = merged;
        _honourPage = targetPage;
        _honoursHasMore = page.hasMore;
        _honoursInitialLoading = false;
        _honoursLoadingMore = false;
        _honoursError = null;
        _honoursLoadMoreError = null;
        _honoursLoaded = true;
      });
    } catch (error) {
      if (!mounted || epoch != _honoursEpoch) return;
      _setHonoursFailure(reset, friendlyServiceErrorMessage(error));
    }
  }

  void _setHonoursFailure(bool reset, String message) {
    if (!mounted) return;
    setState(() {
      if (reset) {
        _honoursInitialLoading = false;
        _honoursError = message;
        _honoursLoaded = false;
      } else {
        _honoursLoadingMore = false;
        _honoursLoadMoreError = message;
      }
    });
  }

  String _honourDedupKey(ArtistHonourItem item) {
    final id = item.id;
    if (id.isNotEmpty) return 'id:$id';
    final title = item.title;
    final date = item.date ?? '';
    final subtitle = item.subtitle ?? '';
    return '$title|$date|$subtitle';
  }

  String _honourKey(ArtistHonourItem item, int index) {
    final id = item.id;
    if (id.isNotEmpty) return 'artist-honour-$id';
    final position = index.toString();
    return 'artist-honour-$position';
  }

  Future<void> _startProgressiveLoading() async {
    if (_isProgressiveLoading || !_hasMore) return;
    _isProgressiveLoading = true;
    final epoch = _progressiveEpoch;

    try {
      while (_hasMore && mounted && epoch == _progressiveEpoch) {
        await Future.delayed(const Duration(milliseconds: 250));
        if (!mounted || !_hasMore || epoch != _progressiveEpoch) break;

        final songs = await widget.api.artistAudios(
          _resolvedArtistId ?? widget.artist.id,
          page: _nextPage,
          pageSize: _pageSize,
          sort: 'hot',
        );
        if (!mounted || epoch != _progressiveEpoch) break;

        if (songs.isEmpty) {
          setState(() {
            _hasMore = false;
          });
          break;
        }

        setState(() {
          _songs.addAll(songs);
          _nextPage++;
          _hasMore = songs.length == _pageSize;
        });
      }
    } catch (_) {
      // 静默加载失败忽略，由用户触底手动重试
    } finally {
      if (epoch == _progressiveEpoch) {
        if (mounted) {
          setState(() {
            _isProgressiveLoading = false;
          });
        } else {
          _isProgressiveLoading = false;
        }
      }
    }
  }

  void _onScroll() {
    _maybeLoadMore();

    // 头部完全收起（滚动距离 >= 展开高度 - 工具栏高度）后，把顶栏从
    // 透明切为不透明底色 + 主题色图标：透明工具栏会让列表内容从返回键
    // 下方穿透，收起瞬间头部照片刚好完全离开视口，切换不会突兀。
    final expandedHeight = isDesktopFormFactor
        ? _headerExpandedHeightDesktop
        : _headerExpandedHeightMobile;
    final collapsed =
        _scrollController.hasClients &&
        _scrollController.offset >= expandedHeight - kToolbarHeight;
    if (collapsed != _isHeaderCollapsed) {
      setState(() => _isHeaderCollapsed = collapsed);
    }
  }

  void _maybeLoadMore() {
    // 初始骨架也可滚动：初始加载期间禁止加载更多，避免重复拉第 1 页。
    if (!_scrollController.hasClients || _isInitialLoading) return;
    final position = _scrollController.position;
    if (position.extentAfter >= 520) return;
    switch (_selectedTab) {
      case _ArtistTab.songs:
        if (!_hasMore || _isLoadingMore || _isProgressiveLoading) return;
        _loadMore();
      case _ArtistTab.followNew:
        if (!_authIsLoggedIn() ||
            !_followLoaded ||
            !_followHasMore ||
            _followInitialLoading ||
            _followLoadingMore ||
            _followLoadMoreError != null) {
          return;
        }
        _loadFollowNewsongs(reset: false);
      case _ArtistTab.videos:
        if (!_videosLoaded ||
            !_videosHasMore ||
            _videosInitialLoading ||
            _videosLoadingMore ||
            _videosLoadMoreError != null) {
          return;
        }
        _loadVideos(reset: false);
      case _ArtistTab.honours:
        if (!_honoursLoaded ||
            !_honoursHasMore ||
            _honoursInitialLoading ||
            _honoursLoadingMore ||
            _honoursLoadMoreError != null) {
          return;
        }
        _loadHonours(reset: false);
      case _ArtistTab.albums:
        break;
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore || _isProgressiveLoading) return;

    setState(() {
      _isLoadingMore = true;
      _loadMoreError = null;
    });

    try {
      final songs = await widget.api.artistAudios(
        _resolvedArtistId ?? widget.artist.id,
        page: _nextPage,
        pageSize: _pageSize,
        sort: 'hot',
      );
      if (!mounted) return;

      setState(() {
        _songs.addAll(songs);
        _nextPage++;
        _hasMore = songs.length == _pageSize;
        _isLoadingMore = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadMoreError = error.toString();
        _isLoadingMore = false;
      });
    }
  }

  /// 专辑列表失败时降级为空，不阻塞歌手详情与歌曲加载。
  Future<ArtistAlbumPage> _loadAlbumsSafe(String artistId) async {
    try {
      return await widget.api.artistAlbumsPage(artistId, page: 1, pageSize: 20);
    } catch (_) {
      return const ArtistAlbumPage();
    }
  }

  /// 进入全部专辑分页页（首屏复用已加载的 20 张，滚动加载其余）。
  void _openAllAlbums() {
    final artistId = _resolvedArtistId;
    if (artistId == null || artistId.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ArtistAlbumsPage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          artistId: artistId,
          artistName: _detail?.name ?? widget.artist.name,
          initialAlbums: List<ArtistAlbum>.of(_albums),
        ),
      ),
    );
  }

  void _openAlbum(ArtistAlbum album) {
    // 路由防重入：桌面端双击会连续触发两次 onTap，600ms 内只 push 一次，
    // 避免叠两层相同专辑页。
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
            subtitle: album.authorName ?? widget.artist.name,
            coverUrl: album.coverUrl,
            // 标记专辑侧 ID，使 isCollectedAlbum/albumId 走专辑分支（/album/songs）。
            sourceListId: album.id,
          ),
        ),
      ),
    );
  }

  String _songKey(Song song) =>
      song.hash.isNotEmpty ? song.hash : song.id;

  void _openArtist(Song song) {
    final artist = song.artists.firstWhere(
      (a) => a.name.isNotEmpty,
      orElse: () => ArtistRef(id: '', name: song.artist),
    );
    if (artist.name.isEmpty) return;
    if (artist.id.isNotEmpty &&
        (_resolvedArtistId == artist.id || widget.artist.id == artist.id)) {
      return;
    }
    if (artist.name == widget.artist.name || artist.name == _detail?.name) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ArtistDetailPage(
          api: widget.api,
          auth: widget.auth,
          artist: artist,
          player: widget.player,
        ),
      ),
    );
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
        if (widget.player.downloadController != null)
          SongSheetAction(
            icon: widget.player.downloadController!.isDownloaded(song)
                ? Icons.download_done_rounded
                : Icons.download_rounded,
            title: widget.player.downloadController!.isDownloaded(song)
                ? '已下载'
                : '下载',
            onTap: () => widget.player.downloadController!
                .download(song, widget.player.audioQuality),
          ),
      ],
    );
  }

  Widget _buildMobileAppBar(BuildContext context) {
    final theme = Theme.of(context);
    final artistName = _detail?.name ?? widget.artist.name;
    return SliverAppBar(
      pinned: true,
      expandedHeight: _headerExpandedHeightMobile,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      // 展开态透明叠在头部照片上（白色返回键）；收起后换不透明
      // 底色 + 主题色，避免歌曲列表从工具栏下方穿透。
      backgroundColor: _isHeaderCollapsed
          ? theme.scaffoldBackgroundColor
          : Colors.transparent,
      foregroundColor: _isHeaderCollapsed
          ? theme.colorScheme.onSurface
          : Colors.white,
      title: AnimatedOpacity(
        opacity: _isHeaderCollapsed ? 1 : 0,
        duration: const Duration(milliseconds: 150),
        child: Text(
          artistName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
      flexibleSpace: FlexibleSpaceBar(
        stretchModes: const [StretchMode.zoomBackground],
        background: _ArtistHeader(
          detail: _detail,
          fallback: widget.artist,
        ),
      ),
    );
  }

  Widget _buildDesktopAppBar(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final artistName = _detail?.name ?? widget.artist.name;
    return SliverAppBar(
      pinned: true,
      expandedHeight: _headerExpandedHeightDesktop,
      surfaceTintColor: Colors.transparent,
      backgroundColor: colorScheme.surface,
      elevation: 0,
      scrolledUnderElevation: 1,
      shadowColor: Colors.black.withValues(alpha: .08),
      foregroundColor: colorScheme.onSurface,
      title: AnimatedBuilder(
        animation: _scrollController,
        builder: (context, _) {
          var collapsed = false;
          if (_scrollController.hasClients) {
            final delta = _headerExpandedHeightDesktop - kToolbarHeight;
            collapsed = delta <= 0 || _scrollController.offset > delta - 40;
          }
          return AnimatedOpacity(
            opacity: collapsed ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            child: Text(
              artistName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
              ),
            ),
          );
        },
      ),
      flexibleSpace: FlexibleSpaceBar(
        background: _DesktopArtistHeroHeader(
          detail: _detail,
          fallback: widget.artist,
          songsCount: _songs.length,
          albumsCount: _albums.length,
          hasMore: _hasMore,
          onPlayAll: _songs.isEmpty
              ? null
              : () => widget.player.playSong(
                  _songs.first,
                  queue: List<Song>.of(_songs),
                ),
        ),
      ),
    );
  }

  // ----- 关注新歌 tab -----

  List<Widget> _buildFollowNewsongsSlivers(ThemeData theme) {
    final side = isDesktopFormFactor ? 18.0 : 16.0;
    if (!_authIsLoggedIn()) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: AppEmptyState(
            icon: Icons.notifications_active_outlined,
            title: '登录后查看关注新歌',
            subtitle: '登录酷狗账号后，可查看关注歌手的新歌与专辑',
            action: FilledButton.tonalIcon(
              key: const ValueKey('artist-follow-login'),
              onPressed: _goLogin,
              icon: const Icon(Icons.login_rounded),
              label: const Text('去登录'),
            ),
          ),
        ),
      ];
    }
    final header = SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(side, 12, side, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '关注新歌',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '刷新',
                  visualDensity: VisualDensity.compact,
                  onPressed: _followInitialLoading
                      ? null
                      : () => _loadFollowNewsongs(reset: true),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            const SizedBox(height: 4),
            ArtistChipBar(
              options: _followSortOptions,
              selectedValue: _followSort.toString(),
              onSelected: _onFollowSortSelected,
              keyPrefix: 'artist-follow-sort',
              padding: EdgeInsets.zero,
            ),
          ],
        ),
      ),
    );
    if (_followInitialLoading && _followGroups.isEmpty) {
      return [
        header,
        const SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    if (_followError != null && _followGroups.isEmpty) {
      return [
        header,
        SliverFillRemaining(
          hasScrollBody: false,
          child: AppErrorView(
            title: '关注新歌加载失败',
            message: _followError!,
            onRetry: () => _loadFollowNewsongs(reset: true),
          ),
        ),
      ];
    }
    if (_followLoaded && _followGroups.isEmpty) {
      return [
        header,
        const SliverFillRemaining(
          hasScrollBody: false,
          child: AppEmptyState(
            icon: Icons.notifications_none_rounded,
            title: '暂无关注新歌',
            subtitle: '关注更多歌手，或稍后再来看看',
          ),
        ),
      ];
    }
    if (!_followLoaded) {
      return [
        header,
        const SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    return [
      header,
      SliverPadding(
        padding: EdgeInsets.fromLTRB(side, 8, side, 0),
        sliver: SliverList.separated(
          itemCount: _followGroups.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final group = _followGroups[index];
            final albumId = group.albumId;
            final groupKey = albumId.isNotEmpty
                ? 'artist-follow-group-$albumId'
                : 'artist-follow-group-$index';
            return ArtistFollowNewsongCard(
              key: ValueKey(groupKey),
              group: group,
              player: widget.player,
              onPlay: _playFollowSong,
            );
          },
        ),
      ),
      SliverToBoxAdapter(
        child: ArtistExtrasLoadMoreFooter(
          hasMore: _followHasMore,
          loading: _followLoadingMore,
          errorMessage: _followLoadMoreError,
          onLoadMore: () => _loadFollowNewsongs(reset: false),
          onRetry: () => _loadFollowNewsongs(reset: false),
          moreLabel: '加载更多新歌',
          endLabel: '已加载全部新歌',
        ),
      ),
    ];
  }

  // ----- 视频 tab -----

  List<Widget> _buildVideosSlivers(ThemeData theme) {
    final side = isDesktopFormFactor ? 18.0 : 16.0;
    final header = SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 4),
        child: ArtistChipBar(
          options: _videoTagOptions,
          selectedValue: _videoTag,
          onSelected: _onVideoTagSelected,
          keyPrefix: 'artist-video-tag',
          padding: EdgeInsets.symmetric(horizontal: side),
        ),
      ),
    );
    if (_videosError != null && _videos.isEmpty) {
      return [
        header,
        SliverFillRemaining(
          hasScrollBody: false,
          child: AppErrorView(
            title: '视频加载失败',
            message: _videosError!,
            onRetry: () => _loadVideos(reset: true),
          ),
        ),
      ];
    }
    if (_videosLoaded && _videos.isEmpty) {
      return [
        header,
        const SliverFillRemaining(
          hasScrollBody: false,
          child: AppEmptyState(
            icon: Icons.videocam_off_outlined,
            title: '暂无相关视频',
            subtitle: '换个标签看看其他视频',
          ),
        ),
      ];
    }
    if (!_videosLoaded) {
      return [
        header,
        const SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    return [
      header,
      SliverLayoutBuilder(
        builder: (context, constraints) {
          final contentWidth = constraints.crossAxisExtent - side * 2;
          const spacing = 12.0;
          final columns = _videoColumns(contentWidth);
          final cellWidth = ((contentWidth - spacing * (columns - 1)) / columns)
              .clamp(0.0, double.infinity);
          final textScale =
              MediaQuery.textScalerOf(context).scale(13.0) / 13.0;
          final cellExtent = (cellWidth * 9 / 16) + 82.0 * textScale;
          return SliverPadding(
            padding: EdgeInsets.fromLTRB(side, 6, side, 0),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                crossAxisSpacing: spacing,
                mainAxisSpacing: spacing,
                mainAxisExtent: cellExtent,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final video = _videos[index];
                  final videoId = video.id;
                  final videoKey = videoId.isNotEmpty
                      ? 'artist-video-$videoId'
                      : 'artist-video-$index';
                  return ArtistVideoTile(
                    key: ValueKey(videoKey),
                    video: video,
                    onTap: () => _openVideo(video),
                  );
                },
                childCount: _videos.length,
              ),
            ),
          );
        },
      ),
      SliverToBoxAdapter(
        child: ArtistExtrasLoadMoreFooter(
          hasMore: _videosHasMore,
          loading: _videosLoadingMore,
          errorMessage: _videosLoadMoreError,
          onLoadMore: () => _loadVideos(reset: false),
          onRetry: () => _loadVideos(reset: false),
          moreLabel: '加载更多视频',
          endLabel: '已加载全部视频',
        ),
      ),
    ];
  }

  int _videoColumns(double contentWidth) {
    if (contentWidth <= 0) return 1;
    if (isDesktopFormFactor) {
      return (contentWidth / 280).floor().clamp(2, 6);
    }
    return contentWidth >= 640 ? 2 : 1;
  }

  // ----- 荣誉 tab -----

  List<Widget> _buildHonoursSlivers(ThemeData theme) {
    final side = isDesktopFormFactor ? 18.0 : 16.0;
    if (_honoursError != null && _honours.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: AppErrorView(
            title: '荣誉加载失败',
            message: _honoursError!,
            onRetry: () => _loadHonours(reset: true),
          ),
        ),
      ];
    }
    if (_honoursLoaded && _honours.isEmpty) {
      return const [
        SliverFillRemaining(
          hasScrollBody: false,
          child: AppEmptyState(
            icon: Icons.emoji_events_outlined,
            title: '暂无荣誉记录',
            subtitle: '这位歌手还没有留下荣誉足迹',
          ),
        ),
      ];
    }
    if (!_honoursLoaded) {
      return const [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(side, 12, side, 0),
        sliver: SliverList.separated(
          itemCount: _honours.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final honour = _honours[index];
            return ArtistHonourTile(
              key: ValueKey(_honourKey(honour, index)),
              honour: honour,
            );
          },
        ),
      ),
      SliverToBoxAdapter(
        child: ArtistExtrasLoadMoreFooter(
          hasMore: _honoursHasMore,
          loading: _honoursLoadingMore,
          errorMessage: _honoursLoadMoreError,
          onLoadMore: () => _loadHonours(reset: false),
          onRetry: () => _loadHonours(reset: false),
          moreLabel: '加载更多荣誉',
          endLabel: '已加载全部荣誉',
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    // MiniPlayer 悬浮唱片直径 58（见 mini_player.dart 的 podSize），距底部 16，
    // 合计预留空间防止遮挡最后一首歌。
    final miniPlayerSpace = bottomInset + 58 + 16;
    final theme = Theme.of(context);
    return Scaffold(
      body: AdaptiveContentPadding(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: CustomScrollView(
                controller: _scrollController,
                slivers: [
                  if (isDesktopFormFactor)
                    _buildDesktopAppBar(context)
                  else
                    _buildMobileAppBar(context),
                  if (_isInitialLoading)
                    const _ArtistDetailSkeleton()
                  else if (_errorMessage case final message?)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _ArtistDetailError(
                        message: message,
                        onRetry: _loadInitial,
                      ),
                    )
                  else ...[
                    // 关注按钮行：位于头部 AppBar 与简介之间，移动端/桌面端共用。
                    _buildFollowBar(context),
                    // 歌手简介：数据来自首屏同一个 /artist/detail（long_intro
                    // 优先、intro 兜底），放在头部大图与 tab 之间，默认收起。
                    if (_detail?.introText.isNotEmpty == true)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                          child: ExpandableIntro(
                            title: '歌手简介',
                            text: _detail!.introText,
                          ),
                        ),
                      ),
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: _ArtistTabHeaderDelegate(
                        selectedTab: _selectedTab,
                        songsCount: _songs.length,
                        albumsCount: _albums.length,
                        followNewCount:
                            _followLoaded && _followGroups.isNotEmpty
                                ? _followGroups.length
                                : null,
                        videosCount: _videosLoaded && _videos.isNotEmpty
                            ? _videos.length
                            : null,
                        honoursCount: _honoursLoaded && _honours.isNotEmpty
                            ? _honours.length
                            : null,
                        onTabSelected: _onTabSelected,
                      ),
                    ),
                    if (_selectedTab == _ArtistTab.songs) ...[
                      if (_photos.isNotEmpty)
                        SliverToBoxAdapter(
                          child: ArtistPhotoRail(
                            photos: _photos,
                            artistName: _detail?.name ?? widget.artist.name,
                          ),
                        ),
                      SliverToBoxAdapter(
                        child: _SongSectionHeader(
                          count: _songs.length,
                          onPlayAll: _songs.isEmpty
                              ? null
                              : () => widget.player.playSong(
                                  _songs.first,
                                  queue: List<Song>.of(_songs),
                                ),
                        ),
                      ),
                      if (_songs.isEmpty)
                        const SliverFillRemaining(
                          hasScrollBody: false,
                          child: _EmptyArtistSongs(),
                        )
                      else ...[
                        if (isDesktopFormFactor) ...[
                          SliverPersistentHeader(
                            pinned: true,
                            delegate: _ArtistTableStickyHeaderDelegate(
                              child: Container(
                                color: theme.colorScheme.surface,
                                padding: const EdgeInsets.symmetric(horizontal: 16),
                                child: const DesktopSongTableHeader(
                                  selecting: false,
                                  allSelected: false,
                                  onToggleSelectAll: null,
                                ),
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                            sliver: SliverFixedExtentList(
                              itemExtent: DesktopSongTableRow.rowHeight,
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final song = _songs[index];
                                  return DesktopSongTableRow(
                                    song: song,
                                    index: index + 1,
                                    player: widget.player,
                                    auth: widget.auth,
                                    canDelete: false,
                                    selecting: false,
                                    selected: false,
                                    isFocused: _focusedSongKey == _songKey(song),
                                    onTap: () {
                                      setState(() => _focusedSongKey = _songKey(song));
                                    },
                                    onDoubleTap: () {
                                      widget.player.playSong(
                                        song,
                                        queue: List<Song>.of(_songs),
                                      );
                                    },
                                    onPlay: () {
                                      widget.player.playSong(
                                        song,
                                        queue: List<Song>.of(_songs),
                                      );
                                    },
                                    onAddToPlaylist: () => showAddToPlaylistSheet(
                                      context: context,
                                      auth: widget.auth,
                                      song: song,
                                    ),
                                    onDelete: () {},
                                    onViewArtist: () => _openArtist(song),
                                    onMore: () => _showSongMenu(song),
                                    onSecondaryMore: (position) =>
                                        _showSongMenu(song, anchor: position),
                                  );
                                },
                                childCount: _songs.length,
                              ),
                            ),
                          ),
                        ] else ...[
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                            sliver: SliverList.separated(
                              itemCount: _songs.length,
                              separatorBuilder: (_, _) => const SizedBox(height: 2),
                              itemBuilder: (context, index) {
                                final song = _songs[index];
                                // 行视觉与歌单/搜索结果统一见 AppSongRow；
                                // 副标题带专辑名，更多菜单只留歌手页语境的两项。
                                return AppSongRow(
                                  song: song,
                                  player: widget.player,
                                  subtitle: [
                                    song.artist,
                                    if (song.albumName?.isNotEmpty == true)
                                      song.albumName!,
                                  ].join(' · '),
                                  onTap: () {
                                    if (openPlayerIfSameSong(
                                      context,
                                      player: widget.player,
                                      auth: widget.auth,
                                      song: song,
                                    )) {
                                      return;
                                    }
                                    widget.player.playSong(
                                      song,
                                      queue: List<Song>.of(_songs),
                                    );
                                  },
                                  trailing: [
                                    AppSongRowMenuButton(
                                      onPressed: () {
                                        showSongActionSheet(
                                          context: context,
                                          song: song,
                                          actions: [
                                            SongSheetAction(
                                              icon:
                                                  Icons.queue_music_rounded,
                                              title: '下一首播放',
                                              onTap: () =>
                                                  addSongToQueueWithFeedback(
                                                context: context,
                                                player: widget.player,
                                                song: song,
                                              ),
                                            ),
                                            SongSheetAction(
                                              icon: Icons
                                                  .playlist_add_rounded,
                                              title: '添加到歌单',
                                              onTap: () =>
                                                  showAddToPlaylistSheet(
                                                context: context,
                                                auth: widget.auth,
                                                song: song,
                                              ),
                                            ),
                                          ],
                                        );
                                      },
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                        ],
                        SliverToBoxAdapter(
                          child: _ArtistLoadMoreFooter(
                            hasMore: _hasMore,
                            isLoading: _isLoadingMore || _isProgressiveLoading,
                            errorMessage: _loadMoreError,
                            onRetry: _loadMore,
                          ),
                        ),
                      ],
                    ] else if (_selectedTab == _ArtistTab.albums) ...[
                      if (_albums.isEmpty)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '暂无专辑',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color:
                                          theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  // 首屏条目全被过滤（缺 album_id 的脏数据）但
                                  // 分页元数据表明还有更多时，仍保留入口。
                                  if (_hasMoreAlbums) ...[
                                    const SizedBox(height: 8),
                                    TextButton(
                                      onPressed: _openAllAlbums,
                                      child: const Text('查看全部'),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        )
                      else
                        AlbumSliverGridSection(
                          albums: _albums,
                          onTap: _openAlbum,
                          sectionSidePadding: isDesktopFormFactor ? 18 : 16,
                          onViewAll: _hasMoreAlbums ? _openAllAlbums : null,
                        ),
                    ] else if (_selectedTab == _ArtistTab.followNew) ...[
                      ..._buildFollowNewsongsSlivers(theme),
                    ] else if (_selectedTab == _ArtistTab.videos) ...[
                      ..._buildVideosSlivers(theme),
                    ] else if (_selectedTab == _ArtistTab.honours) ...[
                      ..._buildHonoursSlivers(theme),
                    ],
                    // 底部留白：移动端播放中时为 MiniPlayer 预留空间，
                    // 防止卡片遮挡导致用户点不到最底部的几首歌。
                    if (!isDesktopFormFactor)
                      SliverToBoxAdapter(
                        child: AnimatedBuilder(
                          animation: widget.player,
                          builder: (context, _) {
                            final hasSong = widget.player.currentSong != null;
                            return SizedBox(
                              height: hasSong ? miniPlayerSpace : 0,
                            );
                          },
                        ),
                      ),
                  ],
                ],
              ),
            ),
            // 桌面端内容区已有常驻 DesktopPlayerBar，MiniPlayerSlot 在桌面
            // 形态下不挂载，避免内容区底部叠两层播放条。
            Positioned(
              left: 0,
              right: 0,
              bottom: bottomInset + 16,
              child: MiniPlayerSlot(player: widget.player, auth: widget.auth),
            ),
          ],
        ),
      ),
    );
  }
}

class _ArtistHeader extends StatelessWidget {
  const _ArtistHeader({required this.detail, required this.fallback});

  final ArtistDetail? detail;
  final ArtistRef fallback;

  @override
  Widget build(BuildContext context) {
    final avatar = detail?.avatarUrl ?? fallback.avatarUrl;

    // 作为 SliverAppBar 的 flexibleSpace 背景，尺寸由展开高度决定，
    // 底部直角平铺，与下方 Tab 栏无缝衔接，无圆角裁切。
    return Stack(
      fit: StackFit.expand,
      children: [
        if (avatar == null)
          const _ArtistPosterFallback()
        else
          RetryableNetworkImage(
            url: avatar,
            fit: BoxFit.cover,
            alignment: Alignment.topCenter,
            cacheWidth: 800,
            cacheHeight: 800,
            errorBuilder: (context, error, stackTrace) =>
                const _ArtistPosterFallback(),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: .20),
                Colors.black.withValues(alpha: .06),
                Colors.black.withValues(alpha: .58),
              ],
              stops: const [0, .48, 1],
            ),
          ),
        ),
        Positioned(
          left: 22,
          right: 22,
          bottom: 26,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                detail?.name ?? fallback.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  height: 1.08,
                ),
              ),
              const SizedBox(height: 10),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: .18),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: .22),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Text(
                    detail?.birthday?.isNotEmpty == true
                        ? '生日 ${detail!.birthday}'
                        : '歌手 ID ${detail?.id ?? fallback.id}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Colors.white.withValues(alpha: .88),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ArtistPosterFallback extends StatelessWidget {
  const _ArtistPosterFallback();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colorScheme.primary.withValues(alpha: .90),
            const Color(0xFF70D6FF),
            colorScheme.secondary.withValues(alpha: .80),
          ],
        ),
      ),
      child: Icon(
        Icons.person_rounded,
        size: 88,
        color: Colors.white.withValues(alpha: .86),
      ),
    );
  }
}

class _SongSectionHeader extends StatelessWidget {
  const _SongSectionHeader({required this.count, required this.onPlayAll});

  final int count;
  final VoidCallback? onPlayAll;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isDesktopFormFactor ? 18 : 18,
        isDesktopFormFactor ? 8 : 4,
        isDesktopFormFactor ? 18 : 18,
        isDesktopFormFactor ? 8 : 12,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              count == 0 ? '歌曲' : '热门歌曲 $count',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(
                fontWeight: isDesktopFormFactor
                    ? FontWeight.w700
                    : FontWeight.w900,
              ),
            ),
          ),
          if (!isDesktopFormFactor)
            TextButton.icon(
              onPressed: onPlayAll,
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('播放'),
              style: TextButton.styleFrom(
                foregroundColor: colorScheme.primary,
                visualDensity: VisualDensity.compact,
              ),
            ),
        ],
      ),
    );
  }
}

class _ArtistDetailSkeleton extends StatelessWidget {
  const _ArtistDetailSkeleton();

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 30),
      sliver: SliverList.list(
        children: [
          const _SkeletonBox(width: 110, height: 22, radius: 8),
          const SizedBox(height: 18),
          for (var index = 0; index < 8; index++) ...[
            const _SkeletonSongRow(),
            const SizedBox(height: 16),
          ],
        ],
      ),
    );
  }
}

class _SkeletonSongRow extends StatelessWidget {
  const _SkeletonSongRow();

  @override
  Widget build(BuildContext context) {
    return const Row(
      children: [
        _SkeletonBox(width: 50, height: 50, radius: 9),
        SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SkeletonBox(width: double.infinity, height: 16, radius: 6),
              SizedBox(height: 8),
              _SkeletonBox(width: 150, height: 14, radius: 6),
            ],
          ),
        ),
        SizedBox(width: 12),
        _SkeletonBox(width: 42, height: 14, radius: 6),
      ],
    );
  }
}

class _SkeletonBox extends StatelessWidget {
  const _SkeletonBox({
    required this.width,
    required this.height,
    required this.radius,
  });

  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: .72),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: SizedBox(width: width, height: height),
    );
  }
}

class _EmptyArtistSongs extends StatelessWidget {
  const _EmptyArtistSongs();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Text(
        '暂无歌曲',
        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
          color: colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _ArtistLoadMoreFooter extends StatelessWidget {
  const _ArtistLoadMoreFooter({
    required this.hasMore,
    required this.isLoading,
    required this.errorMessage,
    required this.onRetry,
  });

  final bool hasMore;
  final bool isLoading;
  final String? errorMessage;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    if (errorMessage != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 30),
        child: Center(
          child: TextButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('加载失败，点击重试'),
          ),
        ),
      );
    }

    if (isLoading) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(18, 14, 18, 30),
        child: Center(
          child: SizedBox.square(
            dimension: 22,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 30),
      child: Center(
        child: Text(
          hasMore ? '继续下滑加载更多' : '已加载全部',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _ArtistDetailError extends StatelessWidget {
  const _ArtistDetailError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.error_outline_rounded, size: 42),
          const SizedBox(height: 12),
          Text('歌手页面加载失败', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

/// PC 桌面端横排紧凑 Hero 头部。
class _DesktopArtistHeroHeader extends StatelessWidget {
  const _DesktopArtistHeroHeader({
    required this.detail,
    required this.fallback,
    required this.songsCount,
    required this.albumsCount,
    required this.onPlayAll,
    this.hasMore = false,
  });

  final ArtistDetail? detail;
  final ArtistRef fallback;
  final int songsCount;
  final int albumsCount;
  final VoidCallback? onPlayAll;
  final bool hasMore;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colorScheme = Theme.of(context).colorScheme;
    final avatar = detail?.avatarUrl ?? fallback.avatarUrl;
    final artistName = detail?.name ?? fallback.name;

    final statText = hasMore
        ? '已加载 $songsCount 首热门单曲${albumsCount > 0 ? ' · $albumsCount 张专辑' : ''}'
        : '共 $songsCount 首热门单曲${albumsCount > 0 ? ' · $albumsCount 张专辑' : ''}';

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDark
              ? const [Color(0xFF1B2E49), Color(0xFF0D121E), Color(0xFF06070A)]
              : const [Color(0xFFD3E8FF), Color(0xFFEDF4FF), Color(0xFFFFFFFF)],
          stops: isDark ? const [0, 0.55, 1] : const [0, 0.62, 1],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, kToolbarHeight, 28, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(60),
                  boxShadow: [
                    BoxShadow(
                      color:
                          Colors.black.withValues(alpha: isDark ? .35 : .16),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Artwork(
                  url: avatar,
                  size: 120,
                  borderRadius: 60,
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      artistName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        color: colorScheme.onSurface,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.primary.withValues(
                          alpha: isDark ? .20 : .10,
                        ),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        statText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: onPlayAll,
                      icon: const Icon(Icons.play_arrow_rounded, size: 20),
                      label: Text(
                        '播放热门单曲',
                        style: TextStyle(
                          fontWeight: isDesktopFormFactor
                              ? FontWeight.w700
                              : FontWeight.w800,
                          fontSize: 13.5,
                        ),
                      ),
                      style: FilledButton.styleFrom(
                        enabledMouseCursor: isDesktopFormFactor
                            ? SystemMouseCursors.click
                            : null,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 9,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        elevation: 0,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// PC 桌面端表格吸顶代理。
class _ArtistTableStickyHeaderDelegate extends SliverPersistentHeaderDelegate {
  _ArtistTableStickyHeaderDelegate({required this.child});

  final Widget child;

  @override
  double get minExtent => 36.0;

  @override
  double get maxExtent => 36.0;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) =>
      child;

  @override
  bool shouldRebuild(covariant _ArtistTableStickyHeaderDelegate oldDelegate) =>
      child != oldDelegate.child;
}

/// 歌手页 Tab 吸顶代理（移动端横向可滚动，桌面宽屏一屏展开）。
class _ArtistTabHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _ArtistTabHeaderDelegate({
    required this.selectedTab,
    required this.songsCount,
    required this.albumsCount,
    required this.onTabSelected,
    this.followNewCount,
    this.videosCount,
    this.honoursCount,
  });

  final _ArtistTab selectedTab;
  final int songsCount;
  final int albumsCount;
  final int? followNewCount;
  final int? videosCount;
  final int? honoursCount;
  final ValueChanged<_ArtistTab> onTabSelected;

  @override
  double get minExtent => 48.0;

  @override
  double get maxExtent => 48.0;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      height: 48.0,
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          bottom: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: isDark ? .20 : .40),
            width: 1,
          ),
        ),
      ),
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            _ArtistTabItem(
              label: '精选单曲',
              count: songsCount,
              isSelected: selectedTab == _ArtistTab.songs,
              onTap: () => onTabSelected(_ArtistTab.songs),
            ),
            const SizedBox(width: 8),
            _ArtistTabItem(
              label: '所有专辑',
              count: albumsCount,
              isSelected: selectedTab == _ArtistTab.albums,
              onTap: () => onTabSelected(_ArtistTab.albums),
            ),
            const SizedBox(width: 8),
            _ArtistTabItem(
              label: '关注新歌',
              count: followNewCount,
              isSelected: selectedTab == _ArtistTab.followNew,
              onTap: () => onTabSelected(_ArtistTab.followNew),
            ),
            const SizedBox(width: 8),
            _ArtistTabItem(
              label: '视频',
              count: videosCount,
              isSelected: selectedTab == _ArtistTab.videos,
              onTap: () => onTabSelected(_ArtistTab.videos),
            ),
            const SizedBox(width: 8),
            _ArtistTabItem(
              label: '荣誉',
              count: honoursCount,
              isSelected: selectedTab == _ArtistTab.honours,
              onTap: () => onTabSelected(_ArtistTab.honours),
            ),
          ],
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _ArtistTabHeaderDelegate oldDelegate) {
    return oldDelegate.selectedTab != selectedTab ||
        oldDelegate.songsCount != songsCount ||
        oldDelegate.albumsCount != albumsCount ||
        oldDelegate.followNewCount != followNewCount ||
        oldDelegate.videosCount != videosCount ||
        oldDelegate.honoursCount != honoursCount;
  }
}

class _ArtistTabItem extends StatefulWidget {
  const _ArtistTabItem({
    required this.label,
    required this.count,
    required this.isSelected,
    required this.onTap,
  });

  final String label;
  final int? count;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  State<_ArtistTabItem> createState() => _ArtistTabItemState();
}

class _ArtistTabItemState extends State<_ArtistTabItem> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    Color textColor;
    FontWeight fontWeight;
    if (widget.isSelected) {
      textColor = colorScheme.primary;
      fontWeight = FontWeight.w800;
    } else if (_isHovered) {
      textColor = colorScheme.onSurface;
      fontWeight = FontWeight.w600;
    } else {
      textColor = colorScheme.onSurfaceVariant;
      fontWeight = FontWeight.w600;
    }

    final badgeBgColor = widget.isSelected
        ? colorScheme.primary.withValues(alpha: isDark ? .24 : .12)
        : (_isHovered
            ? colorScheme.onSurfaceVariant.withValues(alpha: isDark ? .18 : .08)
            : colorScheme.onSurfaceVariant.withValues(alpha: isDark ? .12 : .06));

    final badgeTextColor = widget.isSelected
        ? colorScheme.primary
        : colorScheme.onSurfaceVariant;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(10),
        hoverColor: colorScheme.primary.withValues(alpha: .06),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: widget.isSelected
                ? colorScheme.primary.withValues(alpha: isDark ? .16 : .08)
                : (_isHovered
                    ? colorScheme.onSurface.withValues(alpha: .04)
                    : Colors.transparent),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.label,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: textColor,
                  fontWeight: fontWeight,
                  fontSize: 14,
                ),
              ),
              if (widget.count != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: badgeBgColor,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${widget.count}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: badgeTextColor,
                      fontWeight: FontWeight.w700,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

