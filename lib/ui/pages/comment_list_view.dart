/// 评论列表（CommentPage 与歌曲详情页「评论」tab 共用）。
///
/// 自带排序切换（默认 / 最热 / 最新）、分页加载/重试/空态，以及底部评论输入栏
/// （发主评论 / 回复 / 删除本人评论）；首屏成功后经 [onCountChanged] 回报总数，
/// 调用方可据此刷新 tab 标题（如 `评论655`）。
library;

import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../models/music_models.dart';
import '../../services/music_api.dart';

/// 评论列表排序方式。
enum _CommentSort {
  defaultOrder('默认'),
  topLiked('最热'),
  newest('最新');

  const _CommentSort(this.label);
  final String label;
}

class CommentListView extends StatefulWidget {
  const CommentListView({
    super.key,
    required this.api,
    required this.mixsongid,
    this.onCountChanged,
    this.currentUserId,
  });

  final MusicApi api;
  final String mixsongid;

  /// 评论总数变化回调（首屏/翻页成功且上游带 count 时触发）。
  final ValueChanged<int?>? onCountChanged;

  /// 当前登录用户 id（未登录/未知为 null）。
  ///
  /// 仅用于判断本人评论能否删除：`comment.userId == currentUserId` 时才显示
  /// 「删除」入口，避免误删他人评论。
  final int? currentUserId;

  @override
  State<CommentListView> createState() => _CommentListViewState();
}

class _CommentListViewState extends State<CommentListView>
    with AutomaticKeepAliveClientMixin {
  static const _pageSize = 30;
  static const _maxCommentLength = 200;

  // 切 tab 不丢分页与滚动位置：TabBarView 切出缓存即 dispose，
  // 无 keep-alive 的话切回就重建、重请求第 1 页。
  @override
  bool get wantKeepAlive => true;

  final _scrollController = ScrollController();
  final _inputController = TextEditingController();
  final _inputFocusNode = FocusNode();
  final _comments = <MusicCommentItem>[];

  var _sort = _CommentSort.defaultOrder;
  var _isLoading = true;
  var _isLoadingMore = false;
  var _hasMore = true;
  var _nextPage = 1;
  var _loadMoreError = false;
  String? _errorMessage;
  // 加载代际：初始加载（重试/切排序/发评论后刷新）会清空列表并复位
  // _nextPage，此时若有在途 loadMore，其旧页响应落地会造成重复/乱序，必须按代际丢弃。
  int _loadGeneration = 0;

  /// 当前回复目标；非 null 时输入栏切换为「回复 @用户名」。
  MusicCommentItem? _replyTarget;
  var _isSending = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_maybeLoadMore);
    _loadInitial();
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_maybeLoadMore)
      ..dispose();
    _inputController.dispose();
    _inputFocusNode.dispose();
    _comments.clear();
    super.dispose();
  }

  /// 按当前排序请求指定页。
  Future<MusicCommentResponse> _fetchPage(int page) {
    switch (_sort) {
      case _CommentSort.defaultOrder:
        return widget.api.musicComments(
          widget.mixsongid,
          page: page,
          pageSize: _pageSize,
        );
      case _CommentSort.topLiked:
        return widget.api.musicTopLikedComments(
          widget.mixsongid,
          page: page,
          pageSize: _pageSize,
        );
      case _CommentSort.newest:
        return widget.api.musicNewestComments(
          widget.mixsongid,
          page: page,
          pageSize: _pageSize,
        );
    }
  }

  Future<void> _loadInitial() async {
    final generation = ++_loadGeneration;
    setState(() {
      _isLoading = true;
      // 复位在途 loadMore 标记：其响应将被代际守卫丢弃，不复位会卡住后续翻页。
      _isLoadingMore = false;
      _loadMoreError = false;
      _errorMessage = null;
      _nextPage = 1;
      _hasMore = true;
      _comments.clear();
    });

    try {
      final data = await _fetchPage(1);
      if (!mounted || generation != _loadGeneration) return;
      final list = data.list ?? const [];
      widget.onCountChanged?.call(data.count);
      setState(() {
        _comments.addAll(list);
        _nextPage = 2;
        _hasMore = list.length == _pageSize;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _errorMessage = error.toString();
        _isLoading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    final generation = _loadGeneration;
    setState(() {
      _isLoadingMore = true;
      _loadMoreError = false;
    });

    try {
      final data = await _fetchPage(_nextPage);
      // 初始加载/重试/切排序已重建列表：旧页响应作废（_isLoadingMore 已被复位）。
      if (!mounted || generation != _loadGeneration) return;
      final list = data.list ?? const [];
      widget.onCountChanged?.call(data.count);
      setState(() {
        _comments.addAll(list);
        _nextPage++;
        _hasMore = list.length == _pageSize;
        _isLoadingMore = false;
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _isLoadingMore = false;
        _loadMoreError = true;
      });
    }
  }

  void _maybeLoadMore() {
    if (_isLoading ||
        !_scrollController.hasClients ||
        !_hasMore ||
        _isLoadingMore) {
      return;
    }
    if (_scrollController.position.extentAfter < 320) {
      _loadMore();
    }
  }

  void _changeSort(_CommentSort sort) {
    if (sort == _sort) return;
    _sort = sort;
    // 清空列表、重置分页/错误并重建首屏；旧代际的在途响应由 _loadGeneration 丢弃。
    _loadInitial();
  }

  void _startReply(MusicCommentItem comment) {
    setState(() => _replyTarget = comment);
    _inputFocusNode.requestFocus();
  }

  void _cancelReply() {
    setState(() => _replyTarget = null);
  }

  Future<void> _submitComment() async {
    if (_isSending) return;
    final text = _inputController.text.trim();
    if (text.isEmpty) return;
    final target = _replyTarget;
    setState(() => _isSending = true);

    try {
      if (target == null) {
        await widget.api.sendMusicComment(
          mixsongid: widget.mixsongid,
          content: text,
        );
      } else {
        // UI 仅支持回复主评论（pid='0'）：不传 replyUserName/replyContent，
        // 避免 Rust 侧 build_reply_request 往回复正文追加 `//@用户:原评论`。
        await widget.api.replyMusicComment(
          mixsongid: widget.mixsongid,
          tid: target.tid ?? target.id.toString(),
          content: text,
          pid: '0',
        );
      }
      if (!mounted) return;
      _inputController.clear();
      _inputFocusNode.unfocus();
      setState(() {
        _replyTarget = null;
        _isSending = false;
      });
      _showSnackBar(target == null ? '评论已发布' : '回复已发布');
      // 刷新首屏，保持当前排序。
      _loadInitial();
    } catch (error) {
      if (!mounted) return;
      // 失败保留已输入文本与回复目标，方便用户重试。
      setState(() => _isSending = false);
      _showSnackBar(error is ApiException ? error.message : '发送失败，请稍后重试');
    }
  }

  Future<void> _confirmDelete(MusicCommentItem comment) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除这条评论？'),
        content: const Text('删除后将无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      // 主评论删除：不传 tid。
      await widget.api.deleteMusicComment(
        mixsongid: widget.mixsongid,
        commentId: comment.id.toString(),
      );
      if (!mounted) return;
      if (_replyTarget?.id == comment.id) {
        setState(() => _replyTarget = null);
      }
      _showSnackBar('已删除');
      _loadInitial();
    } catch (error) {
      if (!mounted) return;
      _showSnackBar(error is ApiException ? error.message : '删除失败，请稍后重试');
    }
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  bool _canDelete(MusicCommentItem comment) {
    final currentUserId = widget.currentUserId;
    return currentUserId != null && comment.userId == currentUserId;
  }

  static String _displayName(MusicCommentItem comment) {
    final name = comment.userName?.trim();
    return (name == null || name.isEmpty) ? '匿名用户' : name;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final replyTarget = _replyTarget;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Column(
      children: [
        _buildSortBar(context),
        Expanded(child: _buildBody(context)),
        if (replyTarget != null) _buildReplyBanner(context, replyTarget),
        _buildComposer(context, replyTarget, bottomInset),
      ],
    );
  }

  Widget _buildSortBar(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: .5),
          ),
        ),
      ),
      alignment: Alignment.center,
      // 窄屏/车机宽度不足时横向滚动，避免 SegmentedButton 溢出。
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SegmentedButton<_CommentSort>(
          showSelectedIcon: false,
          segments: [
            for (final sort in _CommentSort.values)
              ButtonSegment<_CommentSort>(value: sort, label: Text(sort.label)),
          ],
          selected: {_sort},
          onSelectionChanged: (selection) {
            if (selection.isEmpty) return;
            _changeSort(selection.first);
          },
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_errorMessage != null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('评论加载失败', style: Theme.of(context).textTheme.bodyLarge),
              const SizedBox(height: 8),
              Text(
                _errorMessage!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _loadInitial,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    if (_comments.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.comment_outlined,
              size: 56,
              color: Theme.of(
                context,
              ).colorScheme.onSurfaceVariant.withValues(alpha: .42),
            ),
            const SizedBox(height: 16),
            Text(
              '还没有人评论，快来抢沙发吧！',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    // 底部系统安全区由输入栏承接，列表不再需要为系统导航栏让位。
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.only(bottom: 8),
      itemCount: _comments.length + (_hasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == _comments.length) {
          // 加载更多失败时展示点击重试，避免页脚永远转圈（样式对齐云盘页 _LoadMoreFooter）
          if (_loadMoreError) {
            return Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: TextButton.icon(
                  onPressed: _loadMore,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('加载失败，点击重试'),
                ),
              ),
            );
          }
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        final comment = _comments[index];
        return _CommentRow(
          comment: comment,
          onReply: () => _startReply(comment),
          onDelete: _canDelete(comment) ? () => _confirmDelete(comment) : null,
        );
      },
    );
  }

  Widget _buildReplyBanner(BuildContext context, MusicCommentItem target) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Material(
      color: colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 2, 4, 2),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '回复 @${_displayName(target)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            TextButton(
              onPressed: _cancelReply,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildComposer(
    BuildContext context,
    MusicCommentItem? replyTarget,
    double bottomInset,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hint = replyTarget == null
        ? '说点什么…'
        : '回复 @${_displayName(replyTarget)}…';
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          top: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: .5),
          ),
        ),
      ),
      // 底部安全区：全面屏/手势条场景输入栏不被系统栏遮挡。
      padding: EdgeInsets.fromLTRB(12, 8, 4, 8 + bottomInset),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: _inputController,
              focusNode: _inputFocusNode,
              maxLength: _maxCommentLength,
              minLines: 1,
              maxLines: 3,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _submitComment(),
              decoration: InputDecoration(
                hintText: hint,
                counterText: '',
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: _buildSendButton(),
          ),
        ],
      ),
    );
  }

  Widget _buildSendButton() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _inputController,
      builder: (context, value, _) {
        final canSend = !_isSending && value.text.trim().isNotEmpty;
        return IconButton(
          tooltip: '发送',
          onPressed: canSend ? _submitComment : null,
          icon: _isSending
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.send_rounded),
        );
      },
    );
  }
}

class _CommentRow extends StatelessWidget {
  const _CommentRow({
    required this.comment,
    required this.onReply,
    this.onDelete,
  });

  final MusicCommentItem comment;
  final VoidCallback onReply;

  /// 仅本人评论传入；非 null 时展示「删除」按钮。
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final actionStyle = TextButton.styleFrom(
      foregroundColor: colorScheme.onSurfaceVariant,
      visualDensity: VisualDensity.compact,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      minimumSize: const Size(0, 28),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      textStyle: theme.textTheme.bodySmall,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 18,
            backgroundImage: comment.userPic != null
                ? ResizeImage(
                    NetworkImage(comment.userPic!),
                    width: 72,
                    height: 72,
                  )
                : null,
            child: comment.userPic == null
                ? Icon(
                    Icons.person_rounded,
                    size: 18,
                    color: colorScheme.onSurfaceVariant,
                  )
                : null,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  comment.userName ?? '匿名用户',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(comment.content ?? '', style: theme.textTheme.bodyMedium),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Icon(
                      Icons.thumb_up_outlined,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${comment.like?.count ?? 0}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        comment.addtime ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: onReply,
                      style: actionStyle,
                      child: const Text('回复'),
                    ),
                    if (onDelete != null)
                      TextButton(
                        onPressed: onDelete,
                        style: actionStyle,
                        child: const Text('删除'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
