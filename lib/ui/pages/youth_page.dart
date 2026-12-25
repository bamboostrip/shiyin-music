import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/song.dart';
import '../../models/user_activity.dart' show formatRelativeTime;
import '../../models/youth_extras.dart';
import '../../services/music_api.dart';
import '../../services/server_clock.dart';
import '../design_tokens.dart';
import '../player/song_tap_handler.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_section.dart';
import '../widgets/app_song_row.dart';
import '../widgets/artwork.dart';
import '../widgets/toast.dart';
import '../widgets/youth_widgets.dart';
import 'login_page.dart';
import 'youth_channel_detail_page.dart';

// ---------------------------------------------------------------------------
// 防御式读取登录态（测试 Fake 可能未实现这些字段 / 方法）
// ---------------------------------------------------------------------------

bool _isLoggedIn(AuthController auth) {
  try {
    return auth.isLoggedIn;
  } catch (_) {
    return false;
  }
}

String? _currentUserId(AuthController auth) {
  try {
    return auth.currentUserId;
  } catch (_) {
    return null;
  }
}

int? _identityRevision(AuthController auth) {
  try {
    return auth.identityRevision;
  } catch (_) {
    return null;
  }
}

bool _addAuthListener(AuthController auth, VoidCallback listener) {
  try {
    auth.addListener(listener);
    return true;
  } catch (_) {
    return false;
  }
}

void _removeAuthListener(AuthController auth, VoidCallback listener) {
  try {
    auth.removeListener(listener);
  } catch (_) {
    // 忽略未实现监听移除的测试替身。
  }
}

/// 青春（概念版）频道主页面：频道 / 动态 / 我的歌曲 / 会员 四个 Tab。
///
/// - 频道：youthChannelAll 分页列表，点卡片进入 [YouthChannelDetailPage]
///   （频道详情 / 歌曲播放 / 订阅切换 / 安利 / 相似频道）；
/// - 动态：需登录，youthDynamic + youthDynamicRecent，相对时间用
///   [ServerClock] 校准后的当前时间展示；
/// - 我的歌曲：需登录，youthUserSongs 按当前登录用户分页展示并可播放；
/// - 会员：youthUnionVip 展示联合会员状态；youthVip 为写操作（上报概念版
///   会员广告播放），未登录禁用、防重复点击、成功/失败提示并刷新状态。
///
/// 其他页面接入入口时直接 push 本页即可（本页不依赖任何既有页面改动）。
class YouthPage extends StatelessWidget {
  const YouthPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    this.loginPageBuilder,
    this.clock,
    this.pageSize = 20,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 自定义登录页构建（默认打开 [LoginPage]；测试可注入替身）。
  final WidgetBuilder? loginPageBuilder;
  final ServerClock? clock;
  final int pageSize;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('青春频道'),
          centerTitle: true,
          elevation: 0,
          scrolledUnderElevation: 0,
          backgroundColor: colorScheme.surface,
          surfaceTintColor: Colors.transparent,
        ),
        body: Column(
          children: [
            Material(
              color: colorScheme.surface,
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                tabs: const [
                  Tab(key: ValueKey('youth_tab_channels'), text: '频道'),
                  Tab(key: ValueKey('youth_tab_dynamics'), text: '动态'),
                  Tab(key: ValueKey('youth_tab_user_songs'), text: '我的歌曲'),
                  Tab(key: ValueKey('youth_tab_vip'), text: '会员'),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _YouthChannelsTab(
                    api: api,
                    auth: auth,
                    player: player,
                    loginPageBuilder: loginPageBuilder,
                    clock: clock,
                    pageSize: pageSize,
                  ),
                  _YouthDynamicsTab(
                    api: api,
                    auth: auth,
                    player: player,
                    loginPageBuilder: loginPageBuilder,
                    clock: clock,
                    pageSize: pageSize,
                  ),
                  _YouthUserSongsTab(
                    api: api,
                    auth: auth,
                    player: player,
                    loginPageBuilder: loginPageBuilder,
                    pageSize: pageSize,
                  ),
                  _YouthVipTab(
                    api: api,
                    auth: auth,
                    loginPageBuilder: loginPageBuilder,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 频道 Tab
// ---------------------------------------------------------------------------

class _YouthChannelsTab extends StatefulWidget {
  const _YouthChannelsTab({
    required this.api,
    required this.auth,
    required this.player,
    this.loginPageBuilder,
    this.clock,
    this.pageSize = 20,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final WidgetBuilder? loginPageBuilder;
  final ServerClock? clock;
  final int pageSize;

  @override
  State<_YouthChannelsTab> createState() => _YouthChannelsTabState();
}

class _YouthChannelsTabState extends State<_YouthChannelsTab> {
  final List<YouthChannel> _items = <YouthChannel>[];
  bool _initialLoading = false;
  Object? _initialError;
  int _page = 1;
  bool _hasMore = false;
  bool _loadingMore = false;
  Object? _loadMoreError;
  final Set<String> _busyIds = <String>{};
  int _requestSerial = 0;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;
  bool _authListenerAttached = false;

  @override
  void initState() {
    super.initState();
    _lastLoggedIn = _isLoggedIn(widget.auth);
    _lastUserId = _currentUserId(widget.auth);
    _lastRevision = _identityRevision(widget.auth);
    _authListenerAttached = _addAuthListener(widget.auth, _onAuthChanged);
    unawaited(_loadFirstPage());
  }

  @override
  void dispose() {
    if (_authListenerAttached) {
      _removeAuthListener(widget.auth, _onAuthChanged);
      _authListenerAttached = false;
    }
    super.dispose();
  }

  void _onAuthChanged() {
    final loggedIn = _isLoggedIn(widget.auth);
    final userId = _currentUserId(widget.auth);
    final revision = _identityRevision(widget.auth);
    if (loggedIn == _lastLoggedIn &&
        userId == _lastUserId &&
        revision == _lastRevision) {
      return;
    }
    _lastLoggedIn = loggedIn;
    _lastUserId = userId;
    _lastRevision = revision;
    // 身份变化：作废在途请求与旧账号订阅状态，重新加载当前账号的频道列表。
    _requestSerial++;
    if (mounted) {
      setState(() {
        _items.clear();
        _busyIds.clear();
        _page = 1;
        _hasMore = false;
        _initialError = null;
        _loadMoreError = null;
        _loadingMore = false;
      });
    }
    unawaited(_loadFirstPage());
  }

  Future<void> _goLogin() async {
    if (!mounted) return;
    final wasLoggedIn = _isLoggedIn(widget.auth);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) =>
            widget.loginPageBuilder?.call(context) ??
            LoginPage(auth: widget.auth, api: widget.api),
      ),
    );
    if (!mounted) return;
    if (_isLoggedIn(widget.auth) && !wasLoggedIn && !_lastLoggedIn) {
      _lastLoggedIn = true;
      _lastUserId = _currentUserId(widget.auth);
      _lastRevision = _identityRevision(widget.auth);
      unawaited(_loadFirstPage());
    }
  }

  Future<void> _refresh() => _loadFirstPage(fromRefresh: true);

  Future<void> _loadFirstPage({bool fromRefresh = false}) async {
    final serial = ++_requestSerial;
    final userId = _currentUserId(widget.auth);
    final revision = _identityRevision(widget.auth);
    if (mounted) {
      setState(() {
        _initialError = null;
        _loadMoreError = null;
        _loadingMore = false;
        if (!fromRefresh) {
          _initialLoading = true;
          _items.clear();
          _busyIds.clear();
          _page = 1;
          _hasMore = false;
        }
      });
    }
    try {
      final raw = await widget.api.youthChannelAll(
        page: 1,
        pageSize: widget.pageSize,
      );
      if (!mounted || serial != _requestSerial) return;
      if (userId != _currentUserId(widget.auth) ||
          revision != _identityRevision(widget.auth)) {
        return;
      }
      final result = parseYouthChannelsResponse(
        raw,
        pageSize: widget.pageSize,
        loadedBefore: 0,
      );
      if (!result.isSuccess) {
        final error = YouthRequestException(result.errorMessage ?? '加载失败');
        if (fromRefresh && _items.isNotEmpty) {
          setState(() => _initialLoading = false);
          Toast.error(friendlyServiceErrorMessage(error));
        } else {
          setState(() {
            _initialLoading = false;
            _items.clear();
            _hasMore = false;
            _page = 1;
            _initialError = error;
          });
        }
        return;
      }
      setState(() {
        _initialLoading = false;
        _initialError = null;
        _items
          ..clear()
          ..addAll(result.items);
        _page = 1;
        _hasMore = result.hasMore && result.items.isNotEmpty;
      });
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      if (fromRefresh && _items.isNotEmpty) {
        setState(() => _initialLoading = false);
        Toast.error(friendlyServiceErrorMessage(error));
      } else {
        setState(() {
          _initialLoading = false;
          _items.clear();
          _hasMore = false;
          _page = 1;
          _initialError = error;
        });
      }
    }
  }

  Future<void> _loadMore() async {
    if (_initialLoading || _loadingMore || !_hasMore) return;
    final serial = _requestSerial;
    final nextPage = _page + 1;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final raw = await widget.api.youthChannelAll(
        page: nextPage,
        pageSize: widget.pageSize,
      );
      if (!mounted || serial != _requestSerial) return;
      final result = parseYouthChannelsResponse(
        raw,
        pageSize: widget.pageSize,
        loadedBefore: _items.length,
      );
      if (!result.isSuccess) {
        setState(() {
          _loadingMore = false;
          _loadMoreError = YouthRequestException(result.errorMessage ?? '加载失败');
        });
        return;
      }
      final existing = _items.map((channel) => channel.effectiveId).toSet();
      final next = result.items
          .where((channel) => existing.add(channel.effectiveId))
          .toList();
      setState(() {
        _loadingMore = false;
        _loadMoreError = null;
        _items.addAll(next);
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

  Future<void> _toggleSub(YouthChannel channel) async {
    final id = channel.effectiveId;
    if (id.isEmpty || _busyIds.contains(id)) return;
    if (!_isLoggedIn(widget.auth)) {
      Toast.info('请先登录后订阅频道');
      await _goLogin();
      return;
    }
    final subscribe = channel.subscribed != true;
    final userId = _currentUserId(widget.auth);
    final revision = _identityRevision(widget.auth);
    setState(() => _busyIds.add(id));
    try {
      final raw = await widget.api.youthChannelSub(
        id,
        t: subscribe ? 1 : 0,
      );
      if (!mounted) return;
      if (userId != _currentUserId(widget.auth) ||
          revision != _identityRevision(widget.auth)) {
        setState(() => _busyIds.remove(id));
        return;
      }
      final next = parseYouthSubscribeState(raw, requested: subscribe);
      setState(() {
        _busyIds.remove(id);
        final index = _items.indexWhere((item) => item.effectiveId == id);
        if (index >= 0) {
          _items[index] = _items[index].copyWith(subscribed: next);
        }
      });
      Toast.success(next ? '已订阅频道' : '已取消订阅');
    } catch (error) {
      if (!mounted) return;
      // 失败不回滚乐观状态（本实现不做乐观更新）：保持原订阅状态并提示。
      setState(() => _busyIds.remove(id));
      Toast.error(friendlyServiceErrorMessage(error));
    }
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

  Widget _buildLoginHint(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Material(
        color: colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Padding(
          padding: const EdgeInsets.only(
            left: AppSpacing.md,
            right: AppSpacing.xs,
            top: AppSpacing.xs,
            bottom: AppSpacing.xs,
          ),
          child: Row(
            children: [
              Icon(
                Icons.lock_outline_rounded,
                size: 18,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '登录后可订阅频道并同步订阅状态',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton(
                key: const ValueKey('youth_channels_login_hint_button'),
                onPressed: () => unawaited(_goLogin()),
                child: const Text('去登录'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _isLoggedIn(widget.auth);
    if (_initialLoading) {
      return const Center(
        child: CircularProgressIndicator(
          key: ValueKey('youth_channels_loading'),
        ),
      );
    }
    final error = _initialError;
    if (error != null) {
      return AppErrorView(
        message: friendlyServiceErrorMessage(error),
        onRetry: () => unawaited(_loadFirstPage()),
      );
    }
    if (_items.isEmpty && !_hasMore) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: AppEmptyState(
                  icon: Icons.radio_outlined,
                  title: '暂时没有青春频道',
                  subtitle: loggedIn
                      ? '下拉刷新或稍后再试'
                      : '登录酷狗账号后可同步订阅的频道，或下拉刷新重试',
                  action: loggedIn
                      ? FilledButton.tonalIcon(
                          onPressed: () => unawaited(_refresh()),
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('刷新'),
                        )
                      : FilledButton.tonalIcon(
                          onPressed: () => unawaited(_goLogin()),
                          icon: const Icon(Icons.login_rounded),
                          label: const Text('去登录'),
                        ),
                ),
              ),
            );
          },
        ),
      );
    }
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        key: const ValueKey('youth_channels_list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.lg,
          AppSpacing.xl + bottomInset,
        ),
        itemCount: _items.length + (loggedIn ? 0 : 1) + 1,
        itemBuilder: (context, index) {
          var offset = 0;
          if (!loggedIn) {
            if (index == 0) return _buildLoginHint(context);
            offset = 1;
          }
          final itemIndex = index - offset;
          if (itemIndex >= _items.length) {
            return YouthLoadMoreFooter(
              key: const ValueKey('youth_channels_footer'),
              loading: _loadingMore,
              hasError: _loadMoreError != null,
              hasMore: _hasMore,
              onLoadMore: () => unawaited(_loadMore()),
              endText: '没有更多频道了',
            );
          }
          final channel = _items[itemIndex];
          final id = channel.effectiveId;
          return YouthChannelCard(
            key: ValueKey('youth_channel_card_$id'),
            channel: channel,
            busy: _busyIds.contains(id),
            onTap: () => _openChannel(channel),
            onSubscribeToggle: () => unawaited(_toggleSub(channel)),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 动态 Tab
// ---------------------------------------------------------------------------

class _YouthDynamicsTab extends StatefulWidget {
  const _YouthDynamicsTab({
    required this.api,
    required this.auth,
    required this.player,
    this.loginPageBuilder,
    this.clock,
    this.pageSize = 20,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final WidgetBuilder? loginPageBuilder;
  final ServerClock? clock;
  final int pageSize;

  @override
  State<_YouthDynamicsTab> createState() => _YouthDynamicsTabState();
}

class _YouthDynamicsTabState extends State<_YouthDynamicsTab> {
  late final ServerClock _clock;
  List<YouthDynamicItem> _dynamics = <YouthDynamicItem>[];
  List<YouthRecentItem> _recent = <YouthRecentItem>[];
  bool _dynamicsLoading = false;
  Object? _dynamicsError;
  bool _recentLoading = false;
  Object? _recentError;
  int _requestSerial = 0;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;
  bool _authListenerAttached = false;

  @override
  void initState() {
    super.initState();
    _clock = widget.clock ?? ServerClock.instance;
    _lastLoggedIn = _isLoggedIn(widget.auth);
    _lastUserId = _currentUserId(widget.auth);
    _lastRevision = _identityRevision(widget.auth);
    _authListenerAttached = _addAuthListener(widget.auth, _onAuthChanged);
    if (_lastLoggedIn) {
      unawaited(_reload());
    }
  }

  @override
  void dispose() {
    if (_authListenerAttached) {
      _removeAuthListener(widget.auth, _onAuthChanged);
      _authListenerAttached = false;
    }
    super.dispose();
  }

  void _onAuthChanged() {
    final loggedIn = _isLoggedIn(widget.auth);
    final userId = _currentUserId(widget.auth);
    final revision = _identityRevision(widget.auth);
    if (loggedIn == _lastLoggedIn &&
        userId == _lastUserId &&
        revision == _lastRevision) {
      return;
    }
    _lastLoggedIn = loggedIn;
    _lastUserId = userId;
    _lastRevision = revision;
    _requestSerial++;
    if (mounted) {
      setState(() {
        _dynamics = <YouthDynamicItem>[];
        _recent = <YouthRecentItem>[];
        _dynamicsLoading = false;
        _recentLoading = false;
        _dynamicsError = null;
        _recentError = null;
      });
    }
    if (loggedIn) {
      unawaited(_reload());
    }
  }

  Future<void> _goLogin() async {
    if (!mounted) return;
    final wasLoggedIn = _isLoggedIn(widget.auth);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) =>
            widget.loginPageBuilder?.call(context) ??
            LoginPage(auth: widget.auth, api: widget.api),
      ),
    );
    if (!mounted) return;
    if (_isLoggedIn(widget.auth) && !wasLoggedIn && !_lastLoggedIn) {
      _lastLoggedIn = true;
      _lastUserId = _currentUserId(widget.auth);
      _lastRevision = _identityRevision(widget.auth);
      unawaited(_reload());
    }
  }

  void _triggerClock() {
    unawaited(
      _clock.ensureSynced(api: widget.api).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  Future<void> _reload() async {
    if (!_isLoggedIn(widget.auth)) return;
    final serial = ++_requestSerial;
    setState(() {
      _dynamicsLoading = true;
      _dynamicsError = null;
      _recentLoading = true;
      _recentError = null;
    });
    _triggerClock();
    await Future.wait([_loadDynamics(serial), _loadRecent(serial)]);
  }

  Future<void> _loadDynamics(int serial) async {
    final userId = _currentUserId(widget.auth);
    final revision = _identityRevision(widget.auth);
    try {
      final raw = await widget.api.youthDynamic();
      if (!mounted || serial != _requestSerial) return;
      if (userId != _currentUserId(widget.auth) ||
          revision != _identityRevision(widget.auth)) {
        return;
      }
      final result = parseYouthDynamicResponse(raw);
      if (!result.isSuccess) {
        setState(() {
          _dynamicsLoading = false;
          _dynamics = <YouthDynamicItem>[];
          _dynamicsError = YouthRequestException(result.errorMessage ?? '加载失败');
        });
        return;
      }
      setState(() {
        _dynamicsLoading = false;
        _dynamicsError = null;
        _dynamics = result.items;
      });
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      setState(() {
        _dynamicsLoading = false;
        _dynamics = <YouthDynamicItem>[];
        _dynamicsError = error;
      });
    }
  }

  Future<void> _loadRecent(int serial) async {
    final userId = _currentUserId(widget.auth);
    final revision = _identityRevision(widget.auth);
    try {
      final raw = await widget.api.youthDynamicRecent();
      if (!mounted || serial != _requestSerial) return;
      if (userId != _currentUserId(widget.auth) ||
          revision != _identityRevision(widget.auth)) {
        return;
      }
      final result = parseYouthRecentResponse(raw);
      if (!result.isSuccess) {
        setState(() {
          _recentLoading = false;
          _recent = <YouthRecentItem>[];
          _recentError = YouthRequestException(result.errorMessage ?? '加载失败');
        });
        return;
      }
      setState(() {
        _recentLoading = false;
        _recentError = null;
        _recent = result.items;
      });
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      setState(() {
        _recentLoading = false;
        _recent = <YouthRecentItem>[];
        _recentError = error;
      });
    }
  }

  void _playDynamicSong(YouthSongItem item) {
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
    for (final dynamicItem in _dynamics) {
      for (final songItem in dynamicItem.songs) {
        if (!songItem.canPlay) continue;
        if (seen.add(songItem.key)) queue.add(songItem.song);
      }
    }
    if (!queue.any((s) => s.hash == item.song.hash && s.id == item.song.id)) {
      queue.add(item.song);
    }
    unawaited(widget.player.playSong(item.song, queue: queue));
  }

  void _openChannel(
    String channelId, {
    String? title,
    String? coverUrl,
    String? description,
  }) {
    if (channelId.isEmpty) return;
    final channel = YouthChannel(
      globalCollectionId: channelId,
      channelId: channelId,
      title: title ?? '',
      coverUrl: coverUrl,
      description: description,
    );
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

  Widget _buildDynamicsSection(BuildContext context, DateTime now) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    if (_dynamicsLoading) {
      return const YouthSectionPlaceholder(
        key: ValueKey('youth_dynamics_loading'),
        loading: true,
        message: '正在加载动态…',
      );
    }
    final error = _dynamicsError;
    if (error != null) {
      return YouthSectionPlaceholder(
        message: '动态加载失败，${friendlyServiceErrorMessage(error)}',
        onRetry: () => unawaited(_reload()),
        retryKey: const ValueKey('youth_dynamics_retry'),
      );
    }
    if (_dynamics.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Text(
          '暂无动态',
          key: const ValueKey('youth_dynamics_empty'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Column(
      children: [
        for (final item in _dynamics)
          _YouthDynamicCard(
            key: ValueKey(
              'youth_dynamic_${item.id.isNotEmpty ? item.id : item.displayTitle}',
            ),
            item: item,
            now: now,
            onPlaySong: _playDynamicSong,
            onOpenChannel:
                item.channelId != null && item.channelId!.isNotEmpty
                ? (id) => _openChannel(
                    id,
                    title: item.title ?? item.author,
                    coverUrl: item.coverUrl,
                  )
                : null,
          ),
      ],
    );
  }

  Widget _buildRecentSection(BuildContext context, DateTime now) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    if (_recentLoading) {
      return const YouthSectionPlaceholder(
        key: ValueKey('youth_recent_loading'),
        loading: true,
        message: '正在加载最近访问…',
      );
    }
    final error = _recentError;
    if (error != null) {
      return YouthSectionPlaceholder(
        message: '最近访问加载失败，${friendlyServiceErrorMessage(error)}',
        onRetry: () => unawaited(_reload()),
        retryKey: const ValueKey('youth_recent_retry'),
      );
    }
    if (_recent.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Text(
          '暂无最近访问',
          key: const ValueKey('youth_recent_empty'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Column(
      children: [
        for (final item in _recent)
          _YouthRecentTile(
            key: ValueKey('youth_recent_${item.key}'),
            item: item,
            now: now,
            onTap: item.isChannel &&
                    item.channelId != null &&
                    item.channelId!.isNotEmpty
                ? () => _openChannel(
                    item.channelId!,
                    title: item.title,
                    coverUrl: item.coverUrl,
                    description: item.subtitle,
                  )
                : null,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_isLoggedIn(widget.auth)) {
      return YouthLoginGuide(
        icon: Icons.dynamic_feed_outlined,
        title: '登录后查看青春动态',
        subtitle: '登录酷狗账号后，可查看你的概念版动态与最近访问',
        onLogin: () => unawaited(_goLogin()),
      );
    }
    final settled =
        !_dynamicsLoading &&
        !_recentLoading &&
        _dynamicsError == null &&
        _recentError == null;
    if (settled && _dynamics.isEmpty && _recent.isEmpty) {
      return RefreshIndicator(
        onRefresh: _reload,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: AppEmptyState(
                  icon: Icons.dynamic_feed_outlined,
                  title: '暂无青春动态',
                  subtitle: '稍后再来看看，或下拉刷新',
                  action: FilledButton.tonalIcon(
                    onPressed: () => unawaited(_reload()),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('刷新'),
                  ),
                ),
              ),
            );
          },
        ),
      );
    }
    final now = _clock.now();
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView(
        key: const ValueKey('youth_dynamics_list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.xl + bottomInset,
        ),
        children: [
          const AppSectionHeader(title: '最近动态'),
          const SizedBox(height: AppSpacing.sm),
          _buildDynamicsSection(context, now),
          const SizedBox(height: AppSpacing.lg),
          const AppSectionHeader(title: '最近访问'),
          const SizedBox(height: AppSpacing.sm),
          _buildRecentSection(context, now),
        ],
      ),
    );
  }
}

class _YouthDynamicCard extends StatelessWidget {
  const _YouthDynamicCard({
    super.key,
    required this.item,
    required this.now,
    required this.onPlaySong,
    this.onOpenChannel,
  });

  final YouthDynamicItem item;
  final DateTime now;
  final ValueChanged<YouthSongItem> onPlaySong;
  final ValueChanged<String>? onOpenChannel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final timeLabel = formatRelativeTime(item.time, now: now);
    final author = item.author?.trim();
    final body = item.bodyText;
    final channelId = item.channelId;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Material(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.auto_awesome_rounded,
                    size: 16,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      author != null && author.isNotEmpty ? author : '青春动态',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (timeLabel.isNotEmpty) ...[
                    const SizedBox(width: AppSpacing.sm),
                    Text(
                      timeLabel,
                      maxLines: 1,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                item.displayTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: colorScheme.onSurface,
                ),
              ),
              if (body != null) ...[
                const SizedBox(height: 4),
                Text(
                  body,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (item.coverUrl != null) ...[
                const SizedBox(height: AppSpacing.sm),
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Artwork(
                      url: item.coverUrl,
                      size: double.infinity,
                      borderRadius: AppRadius.md,
                      icon: Icons.image_outlined,
                    ),
                  ),
                ),
              ],
              if (item.songs.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                for (final songItem in item.songs.take(3))
                  InkWell(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    onTap: () => onPlaySong(songItem),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 6,
                        horizontal: 2,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.play_circle_outline_rounded,
                            size: 22,
                            color: colorScheme.primary,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  songItem.song.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: colorScheme.onSurface,
                                  ),
                                ),
                                Text(
                                  songItem.song.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
              if (onOpenChannel != null &&
                  channelId != null &&
                  channelId.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => onOpenChannel!(channelId),
                    icon: const Icon(Icons.radio_rounded, size: 18),
                    label: const Text('查看频道'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _YouthRecentTile extends StatelessWidget {
  const _YouthRecentTile({
    super.key,
    required this.item,
    required this.now,
    this.onTap,
  });

  final YouthRecentItem item;
  final DateTime now;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final timeLabel = formatRelativeTime(item.time, now: now);
    final subtitle = item.subtitle?.trim();
    final meta = <String>[
      if (subtitle != null && subtitle.isNotEmpty) subtitle,
      if (timeLabel.isNotEmpty) timeLabel,
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Material(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(AppRadius.md),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: 10,
            ),
            child: Row(
              children: [
                Icon(
                  item.isChannel
                      ? Icons.radio_rounded
                      : Icons.person_outline_rounded,
                  size: 20,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      if (meta.isNotEmpty)
                        Text(
                          meta.join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (onTap != null) ...[
                  const SizedBox(width: AppSpacing.xs),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 我的歌曲 Tab
// ---------------------------------------------------------------------------

class _YouthUserSongsTab extends StatefulWidget {
  const _YouthUserSongsTab({
    required this.api,
    required this.auth,
    required this.player,
    this.loginPageBuilder,
    this.pageSize = 20,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final WidgetBuilder? loginPageBuilder;
  final int pageSize;

  @override
  State<_YouthUserSongsTab> createState() => _YouthUserSongsTabState();
}

class _YouthUserSongsTabState extends State<_YouthUserSongsTab> {
  final List<YouthSongItem> _items = <YouthSongItem>[];
  bool _initialLoading = false;
  Object? _initialError;
  int _page = 1;
  bool _hasMore = false;
  bool _loadingMore = false;
  Object? _loadMoreError;
  int _requestSerial = 0;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;
  bool _authListenerAttached = false;

  @override
  void initState() {
    super.initState();
    _lastLoggedIn = _isLoggedIn(widget.auth);
    _lastUserId = _currentUserId(widget.auth);
    _lastRevision = _identityRevision(widget.auth);
    _authListenerAttached = _addAuthListener(widget.auth, _onAuthChanged);
    if (_lastLoggedIn) {
      unawaited(_loadFirstPage());
    }
  }

  @override
  void dispose() {
    if (_authListenerAttached) {
      _removeAuthListener(widget.auth, _onAuthChanged);
      _authListenerAttached = false;
    }
    super.dispose();
  }

  void _onAuthChanged() {
    final loggedIn = _isLoggedIn(widget.auth);
    final userId = _currentUserId(widget.auth);
    final revision = _identityRevision(widget.auth);
    if (loggedIn == _lastLoggedIn &&
        userId == _lastUserId &&
        revision == _lastRevision) {
      return;
    }
    _lastLoggedIn = loggedIn;
    _lastUserId = userId;
    _lastRevision = revision;
    _requestSerial++;
    if (mounted) {
      setState(() {
        _items.clear();
        _page = 1;
        _hasMore = false;
        _initialLoading = false;
        _initialError = null;
        _loadingMore = false;
        _loadMoreError = null;
      });
    }
    if (loggedIn) {
      unawaited(_loadFirstPage());
    }
  }

  Future<void> _goLogin() async {
    if (!mounted) return;
    final wasLoggedIn = _isLoggedIn(widget.auth);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) =>
            widget.loginPageBuilder?.call(context) ??
            LoginPage(auth: widget.auth, api: widget.api),
      ),
    );
    if (!mounted) return;
    if (_isLoggedIn(widget.auth) && !wasLoggedIn && !_lastLoggedIn) {
      _lastLoggedIn = true;
      _lastUserId = _currentUserId(widget.auth);
      _lastRevision = _identityRevision(widget.auth);
      unawaited(_loadFirstPage());
    }
  }

  Future<void> _refresh() => _loadFirstPage(fromRefresh: true);

  Future<void> _loadFirstPage({bool fromRefresh = false}) async {
    if (!_isLoggedIn(widget.auth)) return;
    final serial = ++_requestSerial;
    final userId = _currentUserId(widget.auth);
    final revision = _identityRevision(widget.auth);
    setState(() {
      _initialError = null;
      _loadMoreError = null;
      _loadingMore = false;
      if (!fromRefresh) {
        _initialLoading = true;
        _items.clear();
        _page = 1;
        _hasMore = false;
      }
    });
    try {
      final raw = await widget.api.youthUserSongs(
        userId: userId,
        page: 1,
        pageSize: widget.pageSize,
        listType: 0,
      );
      if (!mounted || serial != _requestSerial) return;
      if (userId != _currentUserId(widget.auth) ||
          revision != _identityRevision(widget.auth)) {
        return;
      }
      final result = parseYouthSongsResponse(
        raw,
        pageSize: widget.pageSize,
        loadedBefore: 0,
      );
      if (!result.isSuccess) {
        final error = YouthRequestException(result.errorMessage ?? '加载失败');
        if (fromRefresh && _items.isNotEmpty) {
          setState(() => _initialLoading = false);
          Toast.error(friendlyServiceErrorMessage(error));
        } else {
          setState(() {
            _initialLoading = false;
            _items.clear();
            _hasMore = false;
            _page = 1;
            _initialError = error;
          });
        }
        return;
      }
      setState(() {
        _initialLoading = false;
        _initialError = null;
        _items
          ..clear()
          ..addAll(result.items);
        _page = 1;
        _hasMore = result.hasMore && result.items.isNotEmpty;
      });
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      if (fromRefresh && _items.isNotEmpty) {
        setState(() => _initialLoading = false);
        Toast.error(friendlyServiceErrorMessage(error));
      } else {
        setState(() {
          _initialLoading = false;
          _items.clear();
          _hasMore = false;
          _page = 1;
          _initialError = error;
        });
      }
    }
  }

  Future<void> _loadMore() async {
    if (_initialLoading || _loadingMore || !_hasMore) return;
    final serial = _requestSerial;
    final nextPage = _page + 1;
    final userId = _currentUserId(widget.auth);
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final raw = await widget.api.youthUserSongs(
        userId: userId,
        page: nextPage,
        pageSize: widget.pageSize,
        listType: 0,
      );
      if (!mounted || serial != _requestSerial) return;
      final result = parseYouthSongsResponse(
        raw,
        pageSize: widget.pageSize,
        loadedBefore: _items.length,
      );
      if (!result.isSuccess) {
        setState(() {
          _loadingMore = false;
          _loadMoreError = YouthRequestException(result.errorMessage ?? '加载失败');
        });
        return;
      }
      final existing = _items.map((item) => item.key).toSet();
      final next = result.items
          .where((item) => existing.add(item.key))
          .toList();
      setState(() {
        _loadingMore = false;
        _loadMoreError = null;
        _items.addAll(next);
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
    for (final other in _items) {
      if (!other.canPlay) continue;
      if (seen.add(other.key)) queue.add(other.song);
    }
    if (!queue.any((s) => s.hash == item.song.hash && s.id == item.song.id)) {
      queue.add(item.song);
    }
    unawaited(widget.player.playSong(item.song, queue: queue));
  }

  @override
  Widget build(BuildContext context) {
    if (!_isLoggedIn(widget.auth)) {
      return YouthLoginGuide(
        icon: Icons.library_music_outlined,
        title: '登录后查看我的青春歌曲',
        subtitle: '登录酷狗账号后，可查看你在概念版公开的音乐',
        onLogin: () => unawaited(_goLogin()),
      );
    }
    if (_initialLoading) {
      return const Center(
        child: CircularProgressIndicator(
          key: ValueKey('youth_user_songs_loading'),
        ),
      );
    }
    final error = _initialError;
    if (error != null) {
      return AppErrorView(
        message: friendlyServiceErrorMessage(error),
        onRetry: () => unawaited(_loadFirstPage()),
      );
    }
    if (_items.isEmpty && !_hasMore) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: AppEmptyState(
                  icon: Icons.queue_music_outlined,
                  title: '还没有青春歌曲',
                  subtitle: '你在概念版公开的音乐会显示在这里',
                  action: FilledButton.tonalIcon(
                    onPressed: () => unawaited(_refresh()),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('刷新'),
                  ),
                ),
              ),
            );
          },
        ),
      );
    }
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        key: const ValueKey('youth_user_songs_list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppSpacing.sm,
          AppSpacing.sm,
          AppSpacing.xl + bottomInset,
        ),
        itemCount: _items.length + 1,
        itemBuilder: (context, index) {
          if (index >= _items.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              child: YouthLoadMoreFooter(
                key: const ValueKey('youth_user_songs_footer'),
                loading: _loadingMore,
                hasError: _loadMoreError != null,
                hasMore: _hasMore,
                onLoadMore: () => unawaited(_loadMore()),
                endText: '没有更多歌曲了',
              ),
            );
          }
          final item = _items[index];
          return AppSongRow(
            key: ValueKey('youth_user_song_${item.key}'),
            song: item.song,
            player: widget.player,
            onTap: () => _playSong(item),
            subtitle: item.song.artist,
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 会员 Tab
// ---------------------------------------------------------------------------

class _YouthVipTab extends StatefulWidget {
  const _YouthVipTab({
    required this.api,
    required this.auth,
    this.loginPageBuilder,
  });

  final MusicApi api;
  final AuthController auth;
  final WidgetBuilder? loginPageBuilder;

  @override
  State<_YouthVipTab> createState() => _YouthVipTabState();
}

class _YouthVipTabState extends State<_YouthVipTab> {
  YouthUnionVipStatus? _status;
  bool _loading = false;
  Object? _error;
  bool _vipBusy = false;
  int _requestSerial = 0;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;
  bool _authListenerAttached = false;

  @override
  void initState() {
    super.initState();
    _lastLoggedIn = _isLoggedIn(widget.auth);
    _lastUserId = _currentUserId(widget.auth);
    _lastRevision = _identityRevision(widget.auth);
    _authListenerAttached = _addAuthListener(widget.auth, _onAuthChanged);
    unawaited(_loadStatus());
  }

  @override
  void dispose() {
    if (_authListenerAttached) {
      _removeAuthListener(widget.auth, _onAuthChanged);
      _authListenerAttached = false;
    }
    super.dispose();
  }

  void _onAuthChanged() {
    final loggedIn = _isLoggedIn(widget.auth);
    final userId = _currentUserId(widget.auth);
    final revision = _identityRevision(widget.auth);
    if (loggedIn == _lastLoggedIn &&
        userId == _lastUserId &&
        revision == _lastRevision) {
      return;
    }
    _lastLoggedIn = loggedIn;
    _lastUserId = userId;
    _lastRevision = revision;
    _requestSerial++;
    if (!mounted) return;
    setState(() {
      _status = null;
      _error = null;
      _vipBusy = false;
      _loading = true;
    });
    unawaited(_loadStatus());
  }

  Future<void> _goLogin() async {
    if (!mounted) return;
    final wasLoggedIn = _isLoggedIn(widget.auth);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) =>
            widget.loginPageBuilder?.call(context) ??
            LoginPage(auth: widget.auth, api: widget.api),
      ),
    );
    if (!mounted) return;
    if (_isLoggedIn(widget.auth) && !wasLoggedIn && !_lastLoggedIn) {
      _lastLoggedIn = true;
      _lastUserId = _currentUserId(widget.auth);
      _lastRevision = _identityRevision(widget.auth);
      unawaited(_loadStatus());
    }
  }

  Future<void> _loadStatus() async {
    final serial = ++_requestSerial;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final raw = await widget.api.youthUnionVip();
      if (!mounted || serial != _requestSerial) return;
      final parsed = parseYouthUnionVipResponse(raw);
      if (!parsed.isSuccess) {
        setState(() {
          _loading = false;
          _status = null;
          _error = YouthRequestException(parsed.errorMessage ?? '加载失败');
        });
        return;
      }
      setState(() {
        _loading = false;
        _status = parsed;
        _error = null;
      });
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      setState(() {
        _loading = false;
        _status = null;
        _error = error;
      });
    }
  }

  /// youthVip（POST /youth/vip）是对概念版「会员广告播放上报」的写操作：
  /// 未登录禁用、防重复点击、成功/失败提示并刷新联合会员状态。
  Future<void> _reportVip() async {
    if (_vipBusy) return;
    if (!_isLoggedIn(widget.auth)) {
      Toast.info('请先登录后上报会员广告播放');
      return;
    }
    final userId = _currentUserId(widget.auth);
    final revision = _identityRevision(widget.auth);
    setState(() => _vipBusy = true);
    try {
      await widget.api.youthVip();
      if (!mounted) return;
      if (userId != _currentUserId(widget.auth) ||
          revision != _identityRevision(widget.auth)) {
        setState(() => _vipBusy = false);
        return;
      }
      setState(() => _vipBusy = false);
      Toast.success('已上报会员广告播放');
      unawaited(_loadStatus());
    } catch (error) {
      if (!mounted) return;
      setState(() => _vipBusy = false);
      Toast.error(friendlyServiceErrorMessage(error));
    }
  }

  Widget _buildStatusCard(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: CircularProgressIndicator(
            key: ValueKey('youth_vip_loading'),
          ),
        ),
      );
    }
    final error = _error;
    if (error != null) {
      return YouthSectionPlaceholder(
        message: '联合会员状态加载失败，${friendlyServiceErrorMessage(error)}',
        onRetry: () => unawaited(_loadStatus()),
        retryKey: const ValueKey('youth_vip_retry'),
      );
    }
    final status = _status;
    if (status == null || status.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Column(
          children: [
            Icon(
              Icons.workspace_premium_outlined,
              size: 48,
              color: colorScheme.onSurfaceVariant.withValues(alpha: .6),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '暂无联合会员信息',
              key: const ValueKey('youth_vip_empty'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '稍后再来看看，或下拉刷新',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    final title = status.title?.trim();
    final isVip = status.isVip;
    final headline = isVip == true
        ? '联合会员生效中'
        : (isVip == false
              ? '暂未开通联合会员'
              : (title != null && title.isNotEmpty ? title : '联合会员'));
    final expire = status.expireText?.trim();
    return Material(
      key: const ValueKey('youth_vip_status_card'),
      color: colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  Icons.workspace_premium_rounded,
                  size: 24,
                  color: isVip == true
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    headline,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: isVip == true
                          ? colorScheme.primary
                          : colorScheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
            if (title != null && title.isNotEmpty && title != headline) ...[
              const SizedBox(height: 6),
              Text(
                '会员类型：$title',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (expire != null && expire.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                '到期时间：$expire',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (status.entries.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              for (final entry in status.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          entry.label,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Flexible(
                        child: Text(
                          entry.value,
                          textAlign: TextAlign.end,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildReportCard(BuildContext context, bool loggedIn) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final reportButton = FilledButton.tonalIcon(
      key: const ValueKey('youth_vip_report_button'),
      onPressed: (!loggedIn || _vipBusy) ? null : () => unawaited(_reportVip()),
      icon: _vipBusy
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.workspace_premium_outlined),
      label: Text(
        _vipBusy ? '上报中…' : '上报广告播放',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
    return Material(
      key: const ValueKey('youth_vip_report_card'),
      color: colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '会员广告播放上报',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '向酷狗概念版上报一次会员广告播放记录（约 30 秒），需登录后操作；上报成功后会自动刷新上方会员状态。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            if (!loggedIn) ...[
              Text(
                '登录后可上报会员广告播放',
                key: const ValueKey('youth_vip_login_hint'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  reportButton,
                  TextButton(
                    key: const ValueKey('youth_vip_go_login'),
                    onPressed: () => unawaited(_goLogin()),
                    child: const Text('去登录'),
                  ),
                ],
              ),
            ] else
              SizedBox(width: double.infinity, child: reportButton),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _isLoggedIn(widget.auth);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return RefreshIndicator(
      onRefresh: _loadStatus,
      child: ListView(
        key: const ValueKey('youth_vip_scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.xl + bottomInset,
        ),
        children: [
          const AppSectionHeader(title: '联合会员'),
          const SizedBox(height: AppSpacing.sm),
          _buildStatusCard(context),
          const SizedBox(height: AppSpacing.xl),
          const AppSectionHeader(title: '会员权益'),
          const SizedBox(height: AppSpacing.sm),
          _buildReportCard(context, loggedIn),
        ],
      ),
    );
  }
}
