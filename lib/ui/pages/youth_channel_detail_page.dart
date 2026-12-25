import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/song.dart';
import '../../models/youth_extras.dart';
import '../../services/music_api.dart';
import '../../services/server_clock.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import '../player/song_tap_handler.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_section.dart';
import '../widgets/app_song_row.dart';
import '../widgets/artwork.dart';
import '../widgets/toast.dart';
import '../widgets/youth_widgets.dart';
import 'login_page.dart';

/// 青春频道详情页：频道头（封面/简介/订阅）+ 频道安利 + 频道歌曲分页播放
/// + 相似频道。
///
/// - 详情通过 youthChannelDetail 兜底刷新频道信息与当前账号的订阅状态；
/// - 订阅/取消订阅走 youthChannelSub（t=1/0），成功后本地刷新状态，失败
///   提示并保持原状态；未登录点击提示并引导登录；
/// - 歌曲点击走 [PlayerController.playSong] 并入队播放；已登录且歌曲带
///   mixsongid 时后台 fire-and-forget 调用 youthListenSong 上报（失败静默，
///   不影响播放）；
/// - 歌曲行支持打开 youthChannelSongDetail 详情弹层；
/// - 登录 / 切号（含 identityRevision 变化）后重载并丢弃旧响应。
class YouthChannelDetailPage extends StatefulWidget {
  const YouthChannelDetailPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.channel,
    this.loginPageBuilder,
    this.clock,
    this.pageSize = 20,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final YouthChannel channel;

  /// 自定义登录页构建（默认打开 [LoginPage]；测试可注入替身）。
  final WidgetBuilder? loginPageBuilder;
  final ServerClock? clock;
  final int pageSize;

  @override
  State<YouthChannelDetailPage> createState() => _YouthChannelDetailPageState();
}

class _YouthChannelDetailPageState extends State<YouthChannelDetailPage> {
  late YouthChannel _channel;

  final List<YouthSongItem> _songs = <YouthSongItem>[];
  bool _songsLoading = false;
  Object? _songsError;
  int _page = 1;
  bool _hasMore = false;
  bool _loadingMore = false;
  Object? _loadMoreError;
  bool _busySub = false;

  /// 歌曲/详情请求代次：刷新、登录态变化后递增，旧响应直接丢弃。
  int _requestSerial = 0;

  final List<YouthChannel> _similar = <YouthChannel>[];
  bool _similarLoading = false;
  Object? _similarError;
  int _similarSerial = 0;

  YouthAmwayResult? _amway;
  bool _amwayLoading = false;
  Object? _amwayError;
  int _amwaySerial = 0;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;
  bool _authListenerAttached = false;

  @override
  void initState() {
    super.initState();
    _channel = widget.channel;
    _lastLoggedIn = _authIsLoggedIn();
    _lastUserId = _authUserId();
    _lastRevision = _authIdentityRevision();
    _attachAuthListener();
    _songsLoading = true;
    _similarLoading = true;
    _amwayLoading = true;
    unawaited(_loadInitial());
    unawaited(_loadSimilar());
    unawaited(_loadAmway());
  }

  @override
  void dispose() {
    if (_authListenerAttached) {
      try {
        widget.auth.removeListener(_onAuthChanged);
      } catch (_) {
        // 测试替身未实现 removeListener 时忽略。
      }
      _authListenerAttached = false;
    }
    super.dispose();
  }

  void _attachAuthListener() {
    try {
      widget.auth.addListener(_onAuthChanged);
      _authListenerAttached = true;
    } catch (_) {
      _authListenerAttached = false;
    }
  }

  /// 防御式读取登录态：部分测试 Fake 未实现这些字段。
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

  int? _authIdentityRevision() {
    try {
      return widget.auth.identityRevision;
    } catch (_) {
      return null;
    }
  }

  bool _identityChanged(String? userId, int? revision) {
    return userId != _authUserId() || revision != _authIdentityRevision();
  }

  void _onAuthChanged() {
    final loggedIn = _authIsLoggedIn();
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
    // 身份变化：作废旧请求，重置为入口带入的频道信息，并清空订阅态为未知，
    // 避免旧账号订阅态残留；详情重新返回后才采用新账号的订阅状态。
    _requestSerial++;
    if (!mounted) return;
    setState(() {
      _channel = widget.channel.copyWith(clearSubscribed: true);
      _busySub = false;
      _songsLoading = true;
      _songsError = null;
      _songs.clear();
      _page = 1;
      _hasMore = false;
      _loadingMore = false;
      _loadMoreError = null;
    });
    unawaited(_loadInitial());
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
    // 登录态变化通常已由 auth 监听触发重载；仅当替身只改状态未 notify 时补一次。
    if (_authIsLoggedIn() && !wasLoggedIn && !_lastLoggedIn) {
      _lastLoggedIn = true;
      _lastUserId = _authUserId();
      _lastRevision = _authIdentityRevision();
      unawaited(_loadInitial());
    }
  }

  Future<void> _refresh() async {
    unawaited(_loadAmway());
    unawaited(_loadSimilar());
    await _loadInitial(fromRefresh: true);
  }

  Future<void> _loadInitial({bool fromRefresh = false}) async {
    final serial = ++_requestSerial;
    if (mounted) {
      setState(() {
        _songsError = null;
        _loadMoreError = null;
        _loadingMore = false;
        if (!fromRefresh) {
          _songsLoading = true;
          _songs.clear();
          _page = 1;
          _hasMore = false;
        }
      });
    }
    unawaited(_loadDetail(serial));
    await _loadSongsFirstPage(serial, fromRefresh: fromRefresh);
  }

  /// 刷新频道详情与订阅状态；失败静默保留入口带入的信息。
  Future<void> _loadDetail(int serial) async {
    final gid = _channel.effectiveId;
    if (gid.isEmpty) return;
    try {
      final raw = await widget.api.youthChannelDetail(gid);
      if (!mounted || serial != _requestSerial) return;
      final result = parseYouthChannelsResponse(raw, pageSize: 1);
      if (!result.isSuccess || result.items.isEmpty) return;
      setState(() {
        _channel = _channel.mergeDetail(result.items.first);
      });
    } catch (_) {
      // 详情仅用于补全信息与刷新订阅状态，失败不影响歌曲列表。
    }
  }

  Future<void> _loadSongsFirstPage(
    int serial, {
    bool fromRefresh = false,
  }) async {
    final gid = _channel.effectiveId;
    if (gid.isEmpty) {
      if (!mounted || serial != _requestSerial) return;
      setState(() {
        _songsLoading = false;
        _songsError = null;
        _songs.clear();
        _hasMore = false;
      });
      return;
    }
    try {
      final raw = await widget.api.youthChannelSongs(
        gid,
        page: 1,
        pageSize: widget.pageSize,
      );
      if (!mounted || serial != _requestSerial) return;
      final result = parseYouthSongsResponse(
        raw,
        pageSize: widget.pageSize,
        loadedBefore: 0,
      );
      if (!result.isSuccess) {
        _handleSongsFirstPageFailure(
          YouthRequestException(result.errorMessage ?? '加载失败'),
          fromRefresh: fromRefresh,
        );
        return;
      }
      setState(() {
        _songsLoading = false;
        _songsError = null;
        _songs
          ..clear()
          ..addAll(result.items);
        _page = 1;
        _hasMore = result.hasMore && result.items.isNotEmpty;
      });
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      _handleSongsFirstPageFailure(error, fromRefresh: fromRefresh);
    }
  }

  void _handleSongsFirstPageFailure(
    Object error, {
    required bool fromRefresh,
  }) {
    if (!mounted) return;
    if (fromRefresh && _songs.isNotEmpty) {
      setState(() => _songsLoading = false);
      Toast.error(friendlyServiceErrorMessage(error));
      return;
    }
    setState(() {
      _songsLoading = false;
      _songs.clear();
      _songsError = error;
      _hasMore = false;
      _page = 1;
    });
  }

  Future<void> _loadMoreSongs() async {
    if (_songsLoading || _loadingMore || !_hasMore) return;
    final gid = _channel.effectiveId;
    if (gid.isEmpty) return;
    final serial = _requestSerial;
    final nextPage = _page + 1;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final raw = await widget.api.youthChannelSongs(
        gid,
        page: nextPage,
        pageSize: widget.pageSize,
      );
      if (!mounted || serial != _requestSerial) return;
      final result = parseYouthSongsResponse(
        raw,
        pageSize: widget.pageSize,
        loadedBefore: _songs.length,
      );
      if (!result.isSuccess) {
        setState(() {
          _loadingMore = false;
          _loadMoreError = YouthRequestException(result.errorMessage ?? '加载失败');
        });
        return;
      }
      final existingKeys = _songs.map((item) => item.key).toSet();
      final next = result.items
          .where((item) => existingKeys.add(item.key))
          .toList();
      setState(() {
        _loadingMore = false;
        _loadMoreError = null;
        _songs.addAll(next);
        _page = nextPage;
        _hasMore = result.hasMore && next.isNotEmpty;
      });
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      setState(() {
        _loadingMore = false;
        _loadMoreError = error;
      });
    }
  }

  Future<void> _toggleSub() async {
    if (_busySub) return;
    final gid = _channel.effectiveId;
    if (gid.isEmpty) return;
    if (!_authIsLoggedIn()) {
      Toast.info('请先登录后订阅频道');
      await _goLogin();
      return;
    }
    final subscribe = _channel.subscribed != true;
    final userId = _authUserId();
    final revision = _authIdentityRevision();
    setState(() => _busySub = true);
    try {
      final raw = await widget.api.youthChannelSub(
        gid,
        t: subscribe ? 1 : 0,
      );
      if (!mounted) return;
      if (_identityChanged(userId, revision)) {
        setState(() => _busySub = false);
        return;
      }
      final next = parseYouthSubscribeState(raw, requested: subscribe);
      setState(() {
        _busySub = false;
        _channel = _channel.copyWith(subscribed: next);
      });
      Toast.success(next ? '已订阅频道' : '已取消订阅');
    } catch (error) {
      if (!mounted) return;
      if (_identityChanged(userId, revision)) {
        setState(() => _busySub = false);
        return;
      }
      setState(() => _busySub = false);
      Toast.error(friendlyServiceErrorMessage(error));
    }
  }

  void _playSong(YouthSongItem item) {
    if (!item.canPlay) return;
    if (openPlayerIfSameSong(
      context,
      player: widget.player,
      auth: widget.auth,
      song: item.song,
    )) {
      return;
    }
    final queue = <Song>[];
    final seen = <String>{};
    for (final other in _songs) {
      if (!other.canPlay) continue;
      if (seen.add(other.key)) queue.add(other.song);
    }
    if (!queue.any((s) => s.hash == item.song.hash && s.id == item.song.id)) {
      queue.add(item.song);
    }
    unawaited(widget.player.playSong(item.song, queue: queue));
    _reportListen(item);
  }

  /// 播放频道歌曲后上报收听（fire-and-forget）：仅登录态、需有效 mixsongid；
  /// 失败仅记录日志，绝不影响播放。
  void _reportListen(YouthSongItem item) {
    if (!_authIsLoggedIn()) return;
    final mixSongId = item.mixSongId;
    if (mixSongId == null || mixSongId <= 0) return;
    unawaited(_sendListenReport(mixSongId));
  }

  Future<void> _sendListenReport(int mixSongId) async {
    try {
      await widget.api.youthListenSong(mixSongId: mixSongId);
    } catch (error) {
      debugPrint('youth listen report failed: $error');
    }
  }

  Future<void> _openSongDetail(YouthSongItem item) async {
    final fileid = item.fileid;
    final gid = _channel.effectiveId;
    if (fileid == null || fileid.isEmpty || gid.isEmpty) return;
    await YouthSongDetailSheet.show(
      context,
      api: widget.api,
      globalCollectionId: gid,
      fileid: fileid,
      fallbackTitle: item.song.title,
    );
  }

  void _openChannel(YouthChannel channel) {
    if (!channel.canOpen) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => YouthChannelDetailPage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          channel: channel,
          loginPageBuilder: widget.loginPageBuilder,
          clock: widget.clock,
          pageSize: widget.pageSize,
        ),
      ),
    );
  }

  Future<void> _loadSimilar() async {
    final channelId = _channel.similarId;
    if (channelId.isEmpty) {
      if (mounted) setState(() => _similarLoading = false);
      return;
    }
    final serial = ++_similarSerial;
    setState(() {
      _similarLoading = true;
      _similarError = null;
    });
    try {
      final raw = await widget.api.youthChannelSimilar(channelId);
      if (!mounted || serial != _similarSerial) return;
      final result = parseYouthChannelsResponse(raw, pageSize: 10);
      if (!result.isSuccess) {
        setState(() {
          _similarLoading = false;
          _similar.clear();
          _similarError = YouthRequestException(result.errorMessage ?? '加载失败');
        });
        return;
      }
      final ownId = _channel.effectiveId;
      setState(() {
        _similarLoading = false;
        _similarError = null;
        _similar
          ..clear()
          ..addAll(result.items.where((item) => item.effectiveId != ownId));
      });
    } catch (error) {
      if (!mounted || serial != _similarSerial) return;
      setState(() {
        _similarLoading = false;
        _similar.clear();
        _similarError = error;
      });
    }
  }

  Future<void> _loadAmway() async {
    final gid = _channel.effectiveId;
    if (gid.isEmpty) {
      if (mounted) setState(() => _amwayLoading = false);
      return;
    }
    final serial = ++_amwaySerial;
    setState(() {
      _amwayLoading = true;
      _amwayError = null;
    });
    try {
      final raw = await widget.api.youthChannelAmway(gid);
      if (!mounted || serial != _amwaySerial) return;
      final result = parseYouthAmwayResponse(raw);
      if (!result.isSuccess) {
        setState(() {
          _amwayLoading = false;
          _amway = null;
          _amwayError = YouthRequestException(result.errorMessage ?? '加载失败');
        });
        return;
      }
      setState(() {
        _amwayLoading = false;
        _amwayError = null;
        _amway = result;
      });
    } catch (error) {
      if (!mounted || serial != _amwaySerial) return;
      setState(() {
        _amwayLoading = false;
        _amway = null;
        _amwayError = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _channel.displayTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            key: const ValueKey('youth_detail_refresh'),
            tooltip: '刷新',
            onPressed: _songsLoading ? null : () => unawaited(_refresh()),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: AdaptiveContentPadding(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            key: const ValueKey('youth_channel_detail_scroll'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(bottom: AppSpacing.xl + bottomInset),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.lg,
                  0,
                ),
                child: _buildHeader(context),
              ),
              _buildAmwaySection(context),
              const Padding(
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.xs,
                ),
                child: AppSectionHeader(title: '频道歌曲'),
              ),
              ..._buildSongsSection(context),
              _buildSimilarSection(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final desc = _channel.description?.trim();
    final creator = _channel.creator?.trim();
    final songCount = _channel.songCount;
    final meta = <String>[
      if (creator != null && creator.isNotEmpty) creator,
      if (songCount != null && songCount > 0) '$songCount 首歌曲',
    ];
    final subscribed = _channel.subscribed == true;
    final helperText = !_authIsLoggedIn()
        ? '登录后可订阅频道并同步订阅状态'
        : (subscribed ? '已订阅该频道，新内容会出现在你的青春频道中' : '订阅频道，随时收听频道里的音乐故事');
    return Material(
      key: const ValueKey('youth_channel_header'),
      color: colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Artwork(
                  url: _channel.coverUrl,
                  size: 72,
                  borderRadius: AppRadius.md,
                  icon: Icons.radio_rounded,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _channel.displayTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (meta.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          meta.join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (desc != null && desc.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.md),
              Text(
                desc,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Expanded(
                  child: Text(
                    helperText,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                YouthSubscribeButton(
                  key: const ValueKey('youth_subscribe_detail'),
                  subscribed: subscribed,
                  busy: _busySub,
                  compact: false,
                  onPressed: () => unawaited(_toggleSub()),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAmwaySection(BuildContext context) {
    final result = _amway;
    final hide =
        !_amwayLoading &&
        _amwayError == null &&
        (result == null || result.isEmpty);
    if (hide) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final children = <Widget>[
      const Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.lg,
          AppSpacing.lg,
          AppSpacing.xs,
        ),
        child: AppSectionHeader(title: '频道安利'),
      ),
    ];
    if (_amwayLoading) {
      children.add(
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: YouthSectionPlaceholder(
            key: ValueKey('youth_amway_loading'),
            loading: true,
            message: '正在加载频道安利…',
          ),
        ),
      );
    } else if (_amwayError != null) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: YouthSectionPlaceholder(
            message: '安利内容加载失败，${friendlyServiceErrorMessage(_amwayError!)}',
            onRetry: () => unawaited(_loadAmway()),
            retryKey: const ValueKey('youth_amway_retry'),
          ),
        ),
      );
    } else if (result != null) {
      final text = result.text?.trim();
      if (text != null && text.isNotEmpty) {
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              0,
              AppSpacing.lg,
              AppSpacing.sm,
            ),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Text(
                text,
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        );
      }
      if (result.channels.isNotEmpty) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Column(
              children: [
                for (final channel in result.channels)
                  YouthChannelCard(
                    channel: channel,
                    onTap: channel.canOpen ? () => _openChannel(channel) : null,
                  ),
              ],
            ),
          ),
        );
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  List<Widget> _buildSongsSection(BuildContext context) {
    if (_songsLoading) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 32),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    final error = _songsError;
    if (error != null) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: AppErrorView(
            key: const ValueKey('youth_songs_error'),
            title: '歌曲加载失败',
            message: friendlyServiceErrorMessage(error),
            onRetry: () => unawaited(_loadInitial()),
          ),
        ),
      ];
    }
    if (_songs.isEmpty) {
      return const [
        AppEmptyState(
          key: ValueKey('youth_songs_empty'),
          icon: Icons.music_off_outlined,
          title: '频道里还没有歌曲',
          subtitle: '稍后再来看看，或刷新重试',
          padding: EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        ),
      ];
    }
    final colorScheme = Theme.of(context).colorScheme;
    return [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        child: Column(
          children: [
            for (final item in _songs)
              AppSongRow(
                key: ValueKey('youth_song_${item.key}'),
                song: item.song,
                player: widget.player,
                onTap: () => _playSong(item),
                subtitle: item.song.artist,
                trailing: [
                  if (item.fileid != null && item.fileid!.isNotEmpty)
                    IconButton(
                      key: ValueKey('youth_song_detail_${item.key}'),
                      tooltip: '歌曲详情',
                      visualDensity: VisualDensity.compact,
                      iconSize: 19,
                      color: colorScheme.onSurfaceVariant.withValues(
                        alpha: .65,
                      ),
                      onPressed: () => unawaited(_openSongDetail(item)),
                      icon: const Icon(Icons.info_outline_rounded),
                    ),
                ],
              ),
          ],
        ),
      ),
      YouthLoadMoreFooter(
        key: const ValueKey('youth_songs_footer'),
        loading: _loadingMore,
        hasError: _loadMoreError != null,
        hasMore: _hasMore,
        onLoadMore: () => unawaited(_loadMoreSongs()),
        endText: '没有更多歌曲了',
      ),
    ];
  }

  Widget _buildSimilarSection(BuildContext context) {
    final show =
        _similarLoading || _similarError != null || _similar.isNotEmpty;
    if (!show) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.xs,
          ),
          child: AppSectionHeader(title: '相似频道'),
        ),
        if (_similarLoading)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: YouthSectionPlaceholder(
              key: ValueKey('youth_similar_loading'),
              loading: true,
              message: '正在加载相似频道…',
            ),
          )
        else if (_similarError != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: YouthSectionPlaceholder(
              message: '相似频道加载失败，${friendlyServiceErrorMessage(_similarError!)}',
              onRetry: () => unawaited(_loadSimilar()),
              retryKey: const ValueKey('youth_similar_retry'),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Column(
              children: [
                for (final channel in _similar)
                  YouthChannelCard(
                    channel: channel,
                    onTap: channel.canOpen ? () => _openChannel(channel) : null,
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
