import 'package:flutter/material.dart';

import '../../models/media_extras.dart';
import '../design_tokens.dart';
import 'app_feedback.dart';
import 'toast.dart';

/// 分页请求：页码从 1 开始。
typedef MediaPageFetcher = Future<Map<String, dynamic>> Function(
  int page,
  int pageSize,
);

/// 分页解析：失败信封返回 failed，其余返回当页条目。
typedef MediaPageParser<T> = MediaParseResult<List<T>> Function(
  Map<String, dynamic> raw,
);

typedef MediaPagedItemBuilder<T> = Widget Function(
  BuildContext context,
  T item,
  int index,
  List<T> items,
);

/// 通用分页视图：首屏加载 / 失败重试 / 空态 / 下拉刷新 / 上拉或按钮加载更多 /
/// 代数丢弃旧响应 / 去重 / 防重复请求。
///
/// - [active] 为 false 时不发请求（TabBarView 中仅当前 Tab 激活，避免一次拉满）；
/// - [singlePage] 为 true 时不翻页（用于无分页参数的接口，如场景模块列表）；
/// - [leading] 渲染在滚动区顶部（详情页头部），下拉刷新同时触发 [onRefresh]。
class MediaPagedView<T> extends StatefulWidget {
  const MediaPagedView({
    super.key,
    required this.fetch,
    required this.parse,
    required this.itemBuilder,
    required this.emptyTitle,
    this.emptySubtitle,
    this.emptyIcon = Icons.inbox_outlined,
    this.pageSize = 30,
    this.active = true,
    this.singlePage = false,
    this.leading,
    this.onRefresh,
    this.padding = const EdgeInsets.fromLTRB(12, 4, 12, 24),
    this.separator = const SizedBox(height: 2),
    this.keyOf,
    this.refreshIndicatorKey,
    this.bottomInset = 0,
  });

  final MediaPageFetcher fetch;
  final MediaPageParser<T> parse;
  final MediaPagedItemBuilder<T> itemBuilder;
  final String emptyTitle;
  final String? emptySubtitle;
  final IconData emptyIcon;
  final int pageSize;
  final bool active;
  final bool singlePage;
  final Widget? leading;

  /// 下拉刷新时并行触发的额外加载（如详情页头部信息）。
  final Future<void> Function()? onRefresh;
  final EdgeInsetsGeometry padding;
  final Widget separator;

  /// 跨页去重键；返回 null 表示不参与去重（保留）。
  final Object? Function(T item)? keyOf;
  final Key? refreshIndicatorKey;
  final double bottomInset;

  @override
  State<MediaPagedView<T>> createState() => MediaPagedViewState<T>();
}

class MediaPagedViewState<T> extends State<MediaPagedView<T>> {
  final List<T> _items = <T>[];
  bool _loading = false;
  bool _loadedOnce = false;
  String? _error;
  bool _loadingMore = false;
  String? _loadMoreError;
  bool _hasMore = false;
  int _nextPage = 1;
  int? _total;
  int _generation = 0;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    if (widget.active) _loadFirst();
  }

  @override
  void didUpdateWidget(covariant MediaPagedView<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active && !_loadedOnce && !_loading) {
      _loadFirst();
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  /// 重新加载首屏（重试 / 外部刷新）。[keepContent] 为 true 时保留旧内容直到
  /// 新结果返回（下拉刷新）；正在加载时直接忽略，避免并发重复请求。
  Future<void> reload({bool keepContent = false}) async {
    if (_loading) return;
    await _loadFirst(keepContent: keepContent);
  }

  Future<void> _loadFirst({bool keepContent = false}) async {
    final gen = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _loadingMore = false;
      _loadMoreError = null;
      if (!keepContent) {
        _items.clear();
        _loadedOnce = false;
        _hasMore = false;
        _nextPage = 1;
        _total = null;
      }
    });
    try {
      final raw = await widget.fetch(1, widget.pageSize);
      if (!mounted || gen != _generation) return;
      final parsed = widget.parse(raw);
      if (parsed.failed) {
        _applyFailure(parsed.error ?? '加载失败', keepContent: keepContent);
        return;
      }
      final items = parsed.data ?? const [];
      final total = mediaResponseTotal(raw);
      final hasMore = !widget.singlePage &&
          items.isNotEmpty &&
          (total != null ? items.length < total : items.length >= widget.pageSize);
      setState(() {
        _loading = false;
        _loadedOnce = true;
        _error = null;
        _items
          ..clear()
          ..addAll(items);
        _nextPage = 2;
        _total = total;
        _hasMore = hasMore;
      });
    } catch (error) {
      if (!mounted || gen != _generation) return;
      _applyFailure(error.toString(), keepContent: keepContent);
    }
  }

  void _applyFailure(String message, {required bool keepContent}) {
    if (!mounted) return;
    if (keepContent && _items.isNotEmpty) {
      setState(() {
        _loading = false;
        _loadedOnce = true;
        _error = null;
      });
      Toast.error(friendlyServiceErrorMessage(message));
      return;
    }
    setState(() {
      _loading = false;
      _loadedOnce = false;
      _error = message;
      _items.clear();
      _hasMore = false;
      _nextPage = 1;
      _total = null;
    });
  }

  /// 加载下一页；加载中 / 无更多 / 首屏失败时忽略（防抖）。
  Future<void> loadMore() async {
    if (widget.singlePage || _loading || _loadingMore || !_hasMore) return;
    final gen = _generation;
    final page = _nextPage;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final raw = await widget.fetch(page, widget.pageSize);
      if (!mounted || gen != _generation) return;
      final parsed = widget.parse(raw);
      if (parsed.failed) {
        setState(() {
          _loadingMore = false;
          _loadMoreError = parsed.error ?? '加载失败';
        });
        return;
      }
      final incoming = parsed.data ?? const [];
      final keyOf = widget.keyOf;
      final existing = <Object?>{};
      if (keyOf != null) {
        for (final item in _items) {
          existing.add(keyOf(item));
        }
      }
      final next = <T>[];
      for (final item in incoming) {
        if (keyOf != null) {
          final key = keyOf(item);
          if (key != null && !existing.add(key)) continue;
        }
        next.add(item);
      }
      final total = mediaResponseTotal(raw) ?? _total;
      final mergedCount = _items.length + next.length;
      final hasMore = incoming.isNotEmpty &&
          (total != null
              ? mergedCount < total
              : incoming.length >= widget.pageSize);
      setState(() {
        _loadingMore = false;
        _loadMoreError = null;
        _items.addAll(next);
        _nextPage = page + 1;
        _total = total;
        _hasMore = hasMore;
      });
    } catch (error) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _loadingMore = false;
        _loadMoreError = error.toString();
      });
    }
  }

  Future<void> _handleRefresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final tasks = <Future<void>>[
        reload(keepContent: true),
        if (widget.onRefresh != null) widget.onRefresh!(),
      ];
      await Future.wait<void>(tasks);
    } finally {
      _refreshing = false;
    }
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (!widget.active || widget.singlePage) return false;
    if (notification is! ScrollUpdateNotification &&
        notification is! OverscrollNotification) {
      return false;
    }
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical) return false;
    if (metrics.pixels <= 0) return false;
    if (metrics.extentAfter > 240) return false;
    if (_hasMore && !_loadingMore && !_loading && _loadMoreError == null) {
      loadMore();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      key: widget.refreshIndicatorKey,
      onRefresh: _handleRefresh,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: <Widget>[
            if (widget.leading != null)
              SliverToBoxAdapter(child: widget.leading!),
            ..._buildContentSlivers(context),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildContentSlivers(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom + widget.bottomInset;
    if (_loading && _items.isEmpty) {
      return const <Widget>[
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: CircularProgressIndicator(),
            ),
          ),
        ),
      ];
    }
    final error = _error;
    if (error != null && _items.isEmpty) {
      return <Widget>[
        SliverFillRemaining(
          hasScrollBody: false,
          child: AppErrorView(
            message: friendlyServiceErrorMessage(error),
            onRetry: () => reload(),
          ),
        ),
      ];
    }
    if (_loadedOnce && _items.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: AppEmptyState(
            icon: widget.emptyIcon,
            title: widget.emptyTitle,
            subtitle: widget.emptySubtitle,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
          ),
        ),
        SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xl + bottomInset)),
      ];
    }
    if (!_loadedOnce && _items.isEmpty) {
      // 尚未激活加载：保持安静占位（leading 已展示时不再撑高）。
      return <Widget>[
        SliverToBoxAdapter(
          child: SizedBox(height: widget.leading == null ? 160 : 24),
        ),
      ];
    }
    return <Widget>[
      SliverPadding(
        padding: widget.padding,
        sliver: SliverList.separated(
          itemCount: _items.length,
          separatorBuilder: (_, _) => widget.separator,
          itemBuilder: (context, index) => widget.itemBuilder(
            context,
            _items[index],
            index,
            _items,
          ),
        ),
      ),
      SliverToBoxAdapter(child: _buildFooter(context)),
      SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xl + bottomInset)),
    ];
  }

  Widget _buildFooter(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    if (widget.singlePage) return const SizedBox.shrink();
    if (_loadingMore) {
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
    if (_loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '加载更多失败',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: () {
                setState(() => _loadMoreError = null);
                loadMore();
              },
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: OutlinedButton(
            onPressed: loadMore,
            child: const Text('加载更多'),
          ),
        ),
      );
    }
    if (_items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Center(
        child: Text(
          '没有更多了',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
