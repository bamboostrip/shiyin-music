import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../controllers/auth_controller.dart';
import '../../models/model_parsing.dart';
import '../../models/user_activity.dart';
import '../../services/music_api.dart';
import '../../services/server_clock.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import '../widgets/app_feedback.dart';
import '../widgets/artwork.dart';
import '../widgets/toast.dart';
import 'login_page.dart';

/// 外部链接打开函数；测试可注入替身避免平台通道。
typedef ExternalUrlOpener = Future<bool> Function(Uri uri);

/// 视频收藏 / 喜欢页面。
///
/// - Tab 1「收藏的视频」：`userVideoCollect(page, pageSize)` 分页 + 加载更多；
/// - Tab 2「喜欢的视频」：`userVideoLove(pageSize)` 单页（接口不接受 page，
///   按真实返回展示并提示仅展示最近 N 条）；
/// - 点击带 hash 的视频：`videoUrl(hash)` 取地址后经系统外部打开
///   （项目无 video_player 依赖，不内置播放）；
/// - 未登录引导、失败信封区分、失败重试、重复点击防抖、登录/切号重载。
/// - 收藏时间使用 [ServerClock] 校准后的相对时间展示。
class VideoCollectionPage extends StatefulWidget {
  const VideoCollectionPage({
    super.key,
    required this.api,
    required this.auth,
    this.clock,
    this.pageSize = 30,
    this.loginPageBuilder,
    this.openUrl,
  });

  final MusicApi api;
  final AuthController auth;
  final ServerClock? clock;
  final int pageSize;
  final WidgetBuilder? loginPageBuilder;

  /// 外部打开实现；默认 `launchUrl(externalApplication)`。
  final ExternalUrlOpener? openUrl;

  @override
  State<VideoCollectionPage> createState() => _VideoCollectionPageState();
}

class _VideoFeed {
  final List<UserVideoItem> items = <UserVideoItem>[];
  bool loading = false;
  bool loadedOnce = false;
  String? error;
  bool loadingMore = false;
  String? loadMoreError;
  int nextPage = 1;
  bool hasMore = false;
  int? total;
  int serial = 0;

  void reset() {
    items.clear();
    loading = false;
    loadedOnce = false;
    error = null;
    loadingMore = false;
    loadMoreError = null;
    nextPage = 1;
    hasMore = false;
    total = null;
    serial++;
  }
}

class _VideoCollectionPageState extends State<VideoCollectionPage> {
  static const int _collectTab = 0;
  static const int _loveTab = 1;

  late final ServerClock _clock;
  final _VideoFeed _collectFeed = _VideoFeed();
  final _VideoFeed _loveFeed = _VideoFeed();

  int _tabIndex = _collectTab;
  String? _openingKey;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;

  @override
  void initState() {
    super.initState();
    _clock = widget.clock ?? ServerClock.instance;
    _lastLoggedIn = _authIsLoggedIn();
    _lastUserId = _authUserId();
    _lastRevision = _authIdentityRevision();
    widget.auth.addListener(_onAuthChanged);
    if (_lastLoggedIn) {
      unawaited(_ensureCurrentTabLoaded());
    }
  }

  @override
  void dispose() {
    widget.auth.removeListener(_onAuthChanged);
    super.dispose();
  }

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

  _VideoFeed get _currentFeed =>
      _tabIndex == _loveTab ? _loveFeed : _collectFeed;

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
    _collectFeed.reset();
    _loveFeed.reset();
    _openingKey = null;
    if (mounted) setState(() {});
    if (loggedIn) {
      unawaited(_ensureCurrentTabLoaded());
    }
  }

  void _triggerClock() {
    unawaited(
      _clock.ensureSynced(api: widget.api).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  Future<Map<String, dynamic>> _requestCollectFirst() =>
      widget.api.userVideoCollect(page: 1, pageSize: widget.pageSize);

  Future<Map<String, dynamic>> _requestCollectPage(int page) =>
      widget.api.userVideoCollect(page: page, pageSize: widget.pageSize);

  Future<Map<String, dynamic>> _requestLove() =>
      widget.api.userVideoLove(pageSize: widget.pageSize);

  VideoListResult _parseCollect(Map<String, dynamic> raw, int page) =>
      parseVideoCollectResponse(raw, page: page, pageSize: widget.pageSize);

  VideoListResult _parseLove(Map<String, dynamic> raw) =>
      parseVideoLoveResponse(raw, pageSize: widget.pageSize);

  Future<void> _ensureCurrentTabLoaded() async {
    if (!_authIsLoggedIn()) return;
    if (_tabIndex == _collectTab) {
      final feed = _collectFeed;
      if (feed.loadedOnce || feed.loading || feed.error != null) return;
      await _loadFirst(
        feed,
        request: _requestCollectFirst,
        parse: (raw) => _parseCollect(raw, 1),
      );
    } else {
      final feed = _loveFeed;
      if (feed.loadedOnce || feed.loading || feed.error != null) return;
      await _loadFirst(feed, request: _requestLove, parse: _parseLove);
    }
  }

  Future<void> _onTabSelected(int index) async {
    if (index == _tabIndex) return;
    setState(() => _tabIndex = index);
    await _ensureCurrentTabLoaded();
  }

  Future<void> _refreshCurrent() async {
    if (!_authIsLoggedIn()) return;
    if (_tabIndex == _collectTab) {
      await _loadFirst(
        _collectFeed,
        request: _requestCollectFirst,
        parse: (raw) => _parseCollect(raw, 1),
        fromRefresh: true,
      );
    } else {
      await _loadFirst(
        _loveFeed,
        request: _requestLove,
        parse: _parseLove,
        fromRefresh: true,
      );
    }
  }

  Future<void> _retryCurrentFirst() async {
    if (!_authIsLoggedIn()) return;
    if (_tabIndex == _collectTab) {
      await _loadFirst(
        _collectFeed,
        request: _requestCollectFirst,
        parse: (raw) => _parseCollect(raw, 1),
      );
    } else {
      await _loadFirst(_loveFeed, request: _requestLove, parse: _parseLove);
    }
  }

  Future<void> _loadFirst(
    _VideoFeed feed, {
    required Future<Map<String, dynamic>> Function() request,
    required VideoListResult Function(Map<String, dynamic>) parse,
    bool fromRefresh = false,
  }) async {
    if (!_authIsLoggedIn()) return;
    final serial = ++feed.serial;
    setState(() {
      feed.loadingMore = false;
      feed.loadMoreError = null;
      feed.error = null;
      if (!fromRefresh) {
        feed.loading = true;
        feed.loadedOnce = false;
        feed.items.clear();
        feed.hasMore = false;
        feed.nextPage = 1;
        feed.total = null;
      }
    });
    _triggerClock();
    try {
      final raw = await request();
      if (!mounted || serial != feed.serial) return;
      final result = parse(raw);
      if (!result.isSuccess) {
        final message = result.errorMessage?.trim();
        _handleFirstFailure(
          feed,
          fromRefresh: fromRefresh,
          message: (message != null && message.isNotEmpty)
              ? message
              : '加载失败，请稍后重试',
        );
        return;
      }
      setState(() {
        feed.loading = false;
        feed.loadedOnce = true;
        feed.error = null;
        feed.items
          ..clear()
          ..addAll(result.items);
        feed.nextPage = 2;
        feed.hasMore = result.hasMore;
        feed.total = result.total;
      });
    } catch (error) {
      if (!mounted || serial != feed.serial) return;
      _handleFirstFailure(
        feed,
        fromRefresh: fromRefresh,
        message: friendlyServiceErrorMessage(error),
      );
    }
  }

  void _handleFirstFailure(
    _VideoFeed feed, {
    required bool fromRefresh,
    required String message,
  }) {
    if (fromRefresh && feed.items.isNotEmpty) {
      setState(() {
        feed.loading = false;
        feed.loadedOnce = true;
        feed.error = null;
      });
      Toast.error(message);
      return;
    }
    setState(() {
      feed.loading = false;
      feed.loadedOnce = false;
      feed.error = message;
      feed.items.clear();
      feed.hasMore = false;
      feed.nextPage = 1;
    });
  }

  Future<void> _loadCollectMore() async {
    final feed = _collectFeed;
    if (!_authIsLoggedIn() || _tabIndex != _collectTab) return;
    if (feed.loading ||
        feed.loadingMore ||
        !feed.hasMore ||
        feed.error != null) {
      return;
    }
    final page = feed.nextPage;
    final serial = feed.serial;
    setState(() {
      feed.loadingMore = true;
      feed.loadMoreError = null;
    });
    try {
      final raw = await _requestCollectPage(page);
      if (!mounted || serial != feed.serial) return;
      final result = _parseCollect(raw, page);
      if (!result.isSuccess) {
        final message = result.errorMessage?.trim();
        setState(() {
          feed.loadingMore = false;
          feed.loadMoreError = (message != null && message.isNotEmpty)
              ? message
              : '加载失败，请稍后重试';
        });
        return;
      }
      final existing = feed.items.map(_videoKey).toSet();
      final next = result.items
          .where((item) => !existing.contains(_videoKey(item)))
          .toList(growable: false);
      setState(() {
        feed.loadingMore = false;
        feed.loadMoreError = null;
        feed.items.addAll(next);
        feed.nextPage = page + 1;
        feed.hasMore = result.hasMore && result.items.isNotEmpty;
        feed.total = result.total ?? feed.total;
      });
    } catch (error) {
      if (!mounted || serial != feed.serial) return;
      setState(() {
        feed.loadingMore = false;
        feed.loadMoreError = friendlyServiceErrorMessage(error);
      });
    }
  }

  static String _videoKey(UserVideoItem item) {
    final id = item.id?.trim();
    if (id != null && id.isNotEmpty) return 'id:$id';
    final hash = item.hash.trim();
    if (hash.isNotEmpty) return 'hash:$hash';
    return 't:${item.title}:${item.time?.millisecondsSinceEpoch ?? ''}';
  }

  Future<void> _openVideo(UserVideoItem item) async {
    if (_openingKey != null) return;
    final key = _videoKey(item);
    final hash = item.hash.trim();
    if (hash.isEmpty) {
      Toast.info('该视频暂不支持播放');
      return;
    }
    setState(() => _openingKey = key);
    try {
      final raw = await widget.api.videoUrl(hash);
      if (!mounted) return;
      final url = parseVideoUrlResponse(raw);
      if (url == null) {
        Toast.error('视频地址获取失败，请稍后重试');
        return;
      }
      final uri = Uri.tryParse(url);
      if (uri == null) {
        Toast.error('视频地址无效');
        return;
      }
      final opener = widget.openUrl ?? _defaultOpenUrl;
      final opened = await opener(uri);
      if (!mounted) return;
      if (!opened) {
        Toast.error('无法打开视频链接');
      }
    } catch (error) {
      if (!mounted) return;
      Toast.error(friendlyServiceErrorMessage(error));
    } finally {
      if (mounted) {
        setState(() => _openingKey = null);
      } else {
        _openingKey = null;
      }
    }
  }

  static Future<bool> _defaultOpenUrl(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  Future<void> _goLogin() async {
    final wasLoggedIn = _authIsLoggedIn();
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) =>
            widget.loginPageBuilder?.call(context) ??
            LoginPage(auth: widget.auth, api: widget.api),
      ),
    );
    if (!mounted) return;
    if (_authIsLoggedIn() && !wasLoggedIn && !_lastLoggedIn) {
      _lastLoggedIn = true;
      _lastUserId = _authUserId();
      _lastRevision = _authIdentityRevision();
      unawaited(_ensureCurrentTabLoaded());
    }
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _authIsLoggedIn();
    final colorScheme = Theme.of(context).colorScheme;
    final feed = _currentFeed;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('视频收藏'),
          backgroundColor: colorScheme.surface,
          actions: [
            if (loggedIn)
              IconButton(
                tooltip: '刷新',
                onPressed: feed.loading
                    ? null
                    : () => unawaited(_refreshCurrent()),
                icon: const Icon(Icons.refresh_rounded),
              ),
          ],
          bottom: TabBar(
            onTap: (index) => unawaited(_onTabSelected(index)),
            labelColor: colorScheme.primary,
            unselectedLabelColor: colorScheme.onSurfaceVariant,
            indicatorColor: colorScheme.primary,
            tabs: const [
              Tab(text: '收藏的视频'),
              Tab(text: '喜欢的视频'),
            ],
          ),
        ),
        body: AdaptiveContentPadding(
          child: loggedIn
              ? _buildLoggedInBody(context, colorScheme)
              : _buildLoginGuide(context),
        ),
      ),
    );
  }

  Widget _buildLoginGuide(BuildContext context) {
    return AppEmptyState(
      icon: Icons.video_collection_outlined,
      title: '登录后查看视频收藏',
      subtitle: '登录酷狗账号后，可查看你收藏和喜欢的视频',
      action: FilledButton.tonalIcon(
        onPressed: _goLogin,
        icon: const Icon(Icons.login_rounded),
        label: const Text('去登录'),
      ),
    );
  }

  Widget _buildLoggedInBody(BuildContext context, ColorScheme colorScheme) {
    final feed = _currentFeed;
    if (feed.loading && feed.items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = feed.error;
    if (error != null && feed.items.isEmpty) {
      return AppErrorView(
        message: error,
        onRetry: () => unawaited(_retryCurrentFirst()),
      );
    }
    if (feed.items.isEmpty && feed.loadedOnce) {
      return RefreshIndicator(
        onRefresh: _refreshCurrent,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: AppEmptyState(
                  icon: _tabIndex == _collectTab
                      ? Icons.video_collection_outlined
                      : Icons.favorite_border_rounded,
                  title: _tabIndex == _collectTab ? '还没有收藏的视频' : '还没有喜欢的视频',
                  subtitle: _tabIndex == _collectTab
                      ? '在酷狗收藏的视频会显示在这里'
                      : '点亮喜欢的视频会显示在这里',
                  action: FilledButton.tonalIcon(
                    onPressed: () => unawaited(_refreshCurrent()),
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
    if (!feed.loadedOnce && feed.items.isEmpty) {
      // 尚未触发加载（例如登录刚完成）：展示加载指示。
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: _refreshCurrent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 840;
          final textScale = MediaQuery.textScalerOf(context).scale(1.0);
          final rowHeight = math.max(112.0, 66.0 * textScale + 46.0);
          return CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.lg,
                  AppSpacing.xs,
                ),
                sliver: wide
                    ? SliverGrid(
                        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 460,
                          mainAxisExtent: rowHeight,
                          crossAxisSpacing: AppSpacing.md,
                          mainAxisSpacing: AppSpacing.md,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, index) =>
                              _buildCard(context, feed.items[index]),
                          childCount: feed.items.length,
                        ),
                      )
                    : SliverList.separated(
                        itemCount: feed.items.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: AppSpacing.sm),
                        itemBuilder: (context, index) =>
                            _buildCard(context, feed.items[index]),
                      ),
              ),
              SliverToBoxAdapter(child: _buildFooter(context, feed)),
              SliverToBoxAdapter(
                child: SizedBox(
                  height:
                      AppSpacing.xl * 2 + MediaQuery.paddingOf(context).bottom,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildCard(BuildContext context, UserVideoItem item) {
    final key = _videoKey(item);
    final opening = _openingKey == key;
    return _VideoCard(
      item: item,
      now: _clock.now(),
      opening: opening,
      onTap: _openingKey != null ? null : () => unawaited(_openVideo(item)),
    );
  }

  Widget _buildFooter(BuildContext context, _VideoFeed feed) {
    final colorScheme = Theme.of(context).colorScheme;
    if (feed.loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (feed.loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '加载更多失败',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: () => unawaited(_loadCollectMore()),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_tabIndex == _collectTab && feed.hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: OutlinedButton(
            onPressed: () => unawaited(_loadCollectMore()),
            child: const Text('加载更多'),
          ),
        ),
      );
    }
    if (feed.items.isEmpty) return const SizedBox.shrink();
    final label = _tabIndex == _loveTab && feed.hasMore
        ? '仅展示最近 ${feed.items.length} 条视频'
        : '没有更多视频了';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Center(
        child: Text(
          label,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _VideoCard extends StatelessWidget {
  const _VideoCard({
    required this.item,
    required this.now,
    required this.opening,
    required this.onTap,
  });

  final UserVideoItem item;
  final DateTime now;
  final bool opening;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final author = item.author?.trim();
    final timeLabel = formatRelativeTime(item.time, now: now);
    final metaStyle = theme.textTheme.bodySmall?.copyWith(
      color: colorScheme.onSurfaceVariant,
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
    );
    final meta = <Widget>[
      if (item.duration != null)
        Text(formatDuration(item.duration), style: metaStyle),
      if (timeLabel.isNotEmpty) Text('$timeLabel收藏', style: metaStyle),
    ];
    return Material(
      color: colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              SizedBox(
                width: 72,
                height: 72,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Artwork(
                      url: item.coverUrl,
                      size: 72,
                      borderRadius: AppRadius.md,
                      icon: Icons.movie_creation_outlined,
                    ),
                    Positioned(
                      right: 4,
                      bottom: 4,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: colorScheme.surface.withValues(alpha: .82),
                          shape: BoxShape.circle,
                        ),
                        child: opening
                            ? SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: colorScheme.primary,
                                ),
                              )
                            : Icon(
                                item.canOpen
                                    ? Icons.play_arrow_rounded
                                    : Icons.link_off_rounded,
                                size: 16,
                                color: item.canOpen
                                    ? colorScheme.primary
                                    : colorScheme.onSurfaceVariant,
                              ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: colorScheme.onSurface,
                      ),
                    ),
                    if (author != null && author.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: AppSpacing.sm,
                        runSpacing: 2,
                        children: meta,
                      ),
                    ],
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
