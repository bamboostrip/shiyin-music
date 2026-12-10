/// 评论列表（CommentPage 与歌曲详情页「评论」tab 共用）。
///
/// 自带分页加载/重试/空态；首屏成功后经 [onCountChanged] 回报总数，
/// 调用方可据此刷新 tab 标题（如 `评论655`）。
/// 底部带评论输入条（issue #47）：登录态由 Rust/上游判定，失败原因经
/// `[comment]` 日志落盘。
library;

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../core/api_client.dart';
import '../../models/music_models.dart';
import '../../services/app_log_service.dart';
import '../../services/music_api.dart';
import '../widgets/toast.dart';

class CommentListView extends StatefulWidget {
  const CommentListView({
    super.key,
    required this.api,
    required this.mixsongid,
    this.onCountChanged,
    this.auth,
    this.songName,
  });

  final MusicApi api;
  final String mixsongid;

  /// 评论总数变化回调（首屏/翻页成功且上游带 count 时触发）。
  final ValueChanged<int?>? onCountChanged;

  /// 登录态（可为空：入口未持有 AuthController 时交给上游 401 兜底）。
  final AuthController? auth;

  /// 歌曲名：发送评论时作为 `name` 上报，缺省由 Rust 侧从评论列表反查。
  final String? songName;

  @override
  State<CommentListView> createState() => _CommentListViewState();
}

class _CommentListViewState extends State<CommentListView>
    with AutomaticKeepAliveClientMixin {
  static const _pageSize = 30;

  // 切 tab 不丢分页与滚动位置：TabBarView 切出缓存即 dispose，
  // 无 keep-alive 的话切回就重建、重请求第 1 页。
  @override
  bool get wantKeepAlive => true;

  final _scrollController = ScrollController();
  final _composerController = TextEditingController();
  final _comments = <MusicCommentItem>[];

  /// 评论资源 id：发送评论时作为 `childrenid`，随首屏/翻页响应更新。
  String? _childrenid;
  var _isSending = false;
  var _isLoading = true;
  var _isLoadingMore = false;
  var _hasMore = true;
  var _nextPage = 1;
  var _loadMoreError = false;
  String? _errorMessage;
  // 加载代际：初始加载（重试）会清空列表并复位 _nextPage，此时若有
  // 在途 loadMore，其旧页响应落地会造成重复/乱序，必须按代际丢弃。
  int _loadGeneration = 0;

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
    _composerController.dispose();
    _comments.clear();
    super.dispose();
  }

  Future<void> _loadInitial() async {
    final generation = ++_loadGeneration;
    setState(() {
      _isLoading = true;
      // 复位在途 loadMore 标记：其响应将被代际守卫丢弃，不复位会卡住后续翻页。
      _isLoadingMore = false;
      _errorMessage = null;
      _nextPage = 1;
      _hasMore = true;
      _comments.clear();
    });

    try {
      final data = await widget.api.musicComments(
        widget.mixsongid,
        page: 1,
        pageSize: _pageSize,
      );
      if (!mounted || generation != _loadGeneration) return;
      final list = data.list ?? const [];
      widget.onCountChanged?.call(data.count);
      setState(() {
        _childrenid = data.childrenid ?? _childrenid;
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

  void _maybeLoadMore() {
    if (!_scrollController.hasClients || !_hasMore || _isLoadingMore) return;
    if (_scrollController.position.extentAfter < 320) {
      _loadMore();
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore) return;
    final generation = _loadGeneration;
    setState(() {
      _isLoadingMore = true;
      _loadMoreError = false;
    });

    try {
      final data = await widget.api.musicComments(
        widget.mixsongid,
        page: _nextPage,
        pageSize: _pageSize,
      );
      // 初始加载/重试已重建列表：旧页响应作废（_isLoadingMore 已被复位）。
      if (!mounted || generation != _loadGeneration) return;
      final list = data.list ?? const [];
      widget.onCountChanged?.call(data.count);
      setState(() {
        _childrenid = data.childrenid ?? _childrenid;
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

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(
      children: [
        Expanded(child: _buildList(context)),
        if (!_isLoading && _errorMessage == null) _buildComposer(context),
      ],
    );
  }

  Widget _buildList(BuildContext context) {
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

    return ListView.builder(
      controller: _scrollController,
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
        return _CommentRow(comment: _comments[index]);
      },
    );
  }

  /// 评论输入条（issue #47）。登录态交给上游判定：发送失败时 Toast 会
  /// 带上上游文案，不做本地预判（启动瞬间本地登录态可能还没恢复）。
  Widget _buildComposer(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          border: Border(
            top: BorderSide(
              color: theme.colorScheme.outlineVariant.withValues(alpha: .35),
            ),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: _composerController,
                enabled: !_isSending,
                minLines: 1,
                maxLines: 4,
                maxLength: 200,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _sendComment(),
                style: theme.textTheme.bodyMedium,
                decoration: InputDecoration(
                  hintText: '说点什么…',
                  counterText: '',
                  isDense: true,
                  filled: true,
                  fillColor: theme.colorScheme.surfaceContainerHighest
                      .withValues(alpha: .55),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              onPressed: _isSending ? null : _sendComment,
              tooltip: '发送评论',
              icon: _isSending
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _sendComment() async {
    if (_isSending) return;
    final text = _composerController.text.trim();
    if (text.isEmpty) {
      Toast.info('先写点什么吧');
      return;
    }
    final auth = widget.auth;
    // 不在本地用 AuthController 拦「未登录」：启动瞬间 UI 的登录态可能还没
    // 恢复（Rust 侧更晚），会把能发的评论误拦成「登录后才能发表评论」。
    // 统一交给 Rust/上游判定，遇到未登录错误再重试一次（见 _sendCommentRequest）。
    setState(() => _isSending = true);
    try {
      await _sendCommentRequest(text);
      if (!mounted) return;
      _composerController.clear();
      Toast.success('评论已发送');
      await _refreshAfterSend();
    } catch (error) {
      if (!mounted) return;
      // 失败原因落盘：方便区分「Rust 会话未就绪」与「上游拒绝」。
      AppLogService.instance.log(
        '[comment] 发送失败: $error authLoggedIn=${auth?.isLoggedIn} '
        'childrenid=$_childrenid',
      );
      Toast.error(error is ApiException ? error.message : '评论发送失败');
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<void> _sendCommentRequest(String text) async {
    Future<void> send() => widget.api.sendMusicComment(
      mixsongid: widget.mixsongid,
      content: text,
      childrenid: _childrenid,
      songName: widget.songName,
    );

    try {
      await send();
    } catch (error) {
      // App 刚启动时 Rust 侧会话可能还没写入（登录态已从 prefs 恢复）：
      // 遇到「未登录」等一拍重试一次，避免用户刚打开就发失败。
      if (!_looksLikeAuthError(error)) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await send();
    }
  }

  bool _looksLikeAuthError(Object error) {
    final message = error is ApiException ? error.message : '$error';
    return message.contains('登录') || message.contains('Unauthorized');
  }

  /// 发送成功后只刷新第 1 页：不整页转圈，也不打断用户当前浏览位置。
  Future<void> _refreshAfterSend() async {
    try {
      final data = await widget.api.musicComments(
        widget.mixsongid,
        page: 1,
        pageSize: _pageSize,
      );
      if (!mounted) return;
      final list = data.list ?? const [];
      widget.onCountChanged?.call(data.count);
      setState(() {
        _childrenid = data.childrenid ?? _childrenid;
        _comments
          ..clear()
          ..addAll(list);
        _nextPage = 2;
        _hasMore = list.length == _pageSize;
        _loadMoreError = false;
        _errorMessage = null;
      });
    } catch (_) {
      // 发送已成功，刷新失败时保留旧列表，不二次打扰。
    }
  }
}

class _CommentRow extends StatelessWidget {
  const _CommentRow({required this.comment});

  final MusicCommentItem comment;

  @override
  Widget build(BuildContext context) {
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
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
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
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  comment.content ?? '',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      Icons.thumb_up_outlined,
                      size: 14,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${comment.like?.count ?? 0}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Text(
                      comment.addtime ?? '',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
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
