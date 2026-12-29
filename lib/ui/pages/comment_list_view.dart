/// 评论列表（CommentPage 与歌曲详情页「评论」tab 共用）。
///
/// 支持排序切换（默认 / 最热 / 最新）、分类/热词筛选、楼层回复展开与二级回复、
/// 分页加载/重试/空态，以及底部评论输入栏（发主评论 / 回复主评论 / 回复楼层 /
/// 删除本人评论）；首屏成功后经 [onCountChanged] 回报总数，调用方可据此刷新
/// tab 标题（如 `评论655`）。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api_client.dart';
import '../../models/comment_extra.dart';
import '../../models/music_models.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import '../widgets/app_feedback.dart';
import '../widgets/artwork.dart';

/// 评论列表排序方式。
enum _CommentSort {
  defaultOrder('默认'),
  topLiked('最热'),
  newest('最新');

  const _CommentSort(this.label);
  final String label;
}

/// 评论筛选方式：分类或热词（两者互斥；均为 null 表示默认列表）。
enum _CommentFilterKind { classify, hotword }

class _CommentFilter {
  const _CommentFilter.classify({required this.typeId, required this.label})
    : kind = _CommentFilterKind.classify,
      hotWord = null;

  const _CommentFilter.hotword({required this.hotWord})
    : kind = _CommentFilterKind.hotword,
      typeId = null,
      label = null;

  final _CommentFilterKind kind;
  final String? typeId;
  final String? label;
  final String? hotWord;

  bool sameAs(_CommentFilter? other) {
    if (other == null) return false;
    return kind == other.kind &&
        typeId == other.typeId &&
        hotWord == other.hotWord;
  }
}

/// 回复目标：主评论（pid='0'，不传引用字段）或楼层回复
/// （pid=目标回复 id，同时传 replyUserName/replyContent 让 Rust 追加引用）。
class _ReplyTarget {
  const _ReplyTarget.main(MusicCommentItem comment)
    : mainComment = comment,
      floorReply = null;

  const _ReplyTarget.floor({
    required this.mainComment,
    required MusicCommentItem reply,
  }) : floorReply = reply;

  final MusicCommentItem mainComment;
  final MusicCommentItem? floorReply;

  bool get isFloorReply => floorReply != null;

  MusicCommentItem get targetItem => floorReply ?? mainComment;

  /// 回复请求的 tid：主评论（楼层根）的 tid。
  String get rootTid => mainComment.tid ?? mainComment.id.toString();
}

/// 列表单页请求的统一结果（既有排序接口与分类/热词透传接口共用）。
class _CommentPageData {
  const _CommentPageData({
    required this.items,
    this.count,
    this.hasMore,
    this.classifyList,
    this.hotWordList,
    this.childrenid,
  });

  final List<MusicCommentItem> items;
  final int? count;

  /// 仅在透传接口解析出分页信息时非空；既有排序接口保持旧口径
  /// （按返回条数是否满页判断）。
  final bool? hasMore;
  final List<CommentClassifyItem>? classifyList;
  final List<CommentHotWord>? hotWordList;
  final String? childrenid;

  factory _CommentPageData.fromResponse(MusicCommentResponse response) {
    return _CommentPageData(
      items: response.list ?? const [],
      count: response.count,
      classifyList: response.classifyList,
      hotWordList: response.hotWordList,
      childrenid: response.childrenid,
    );
  }

  factory _CommentPageData.fromResult(CommentListResult result) {
    return _CommentPageData(
      items: result.items,
      count: result.count,
      hasMore: result.hasMore,
      classifyList: result.classifyList,
      hotWordList: result.hotWordList,
      childrenid: result.childrenid,
    );
  }
}

/// 单条主评论的楼层回复状态（内联展开）。
class _FloorState {
  _FloorState({required this.tid});

  final String tid;
  final List<MusicCommentItem> replies = [];
  int nextPage = 2;
  bool hasMore = true;
  bool isLoading = false;
  bool isLoadingMore = false;
  bool loadMoreError = false;
  String? errorMessage;
  int generation = 0;
}

String _displayName(MusicCommentItem comment) {
  final name = comment.userName?.trim();
  return (name == null || name.isEmpty) ? '匿名用户' : name;
}

/// 过滤无效图片地址并补全协议相对 URL；仅保留 http/https。
///
/// 实测部分酷狗图床（webimg.bssdl.kugou.com）的 https 握手失败，
/// 因此这里保留上游原始 http/https，不做强制升级。
List<CommentImage> _validCommentImages(List<CommentImage>? images) {
  if (images == null || images.isEmpty) return const [];
  final valid = <CommentImage>[];
  for (final image in images) {
    final raw = image.url?.trim();
    if (raw == null || raw.isEmpty) continue;
    final url = raw.startsWith('//') ? 'https:$raw' : raw;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      continue;
    }
    valid.add(CommentImage(url: url, width: image.width, height: image.height));
  }
  return valid;
}

double _commentImageAspect(CommentImage image) {
  final width = image.width ?? 0;
  final height = image.height ?? 0;
  if (width <= 0 || height <= 0) return 1;
  return (width / height).clamp(0.6, 1.8);
}

/// 缩略图等比解码框：保证短边不小于 [shortSide]（长边封顶 1024 控制内存）。
///
/// 方形缩略图用 BoxFit.cover 展示时，若只按正方形上限 fit，横图/竖图的短边
/// 会被压得很小（例如 16:9 横图短边只剩约一半），放大回填格子后发糊。
({int width, int height}) _commentImageDecodeBox(
  CommentImage image,
  int shortSide,
) {
  final width = image.width ?? 0;
  final height = image.height ?? 0;
  if (width <= 0 || height <= 0) {
    return (width: shortSide, height: shortSide);
  }
  final aspect = (width / height).clamp(0.2, 5.0);
  final longRatio = aspect >= 1 ? aspect : 1 / aspect;
  final longSide = (shortSide * longRatio)
      .round()
      .clamp(shortSide, 1024)
      .toInt();
  return aspect >= 1
      ? (width: longSide, height: shortSide)
      : (width: shortSide, height: longSide);
}

typedef _OpenCommentImages =
    void Function(List<CommentImage> images, int initialIndex);

class CommentListView extends StatefulWidget {
  const CommentListView({
    super.key,
    required this.api,
    required this.mixsongid,
    this.onCountChanged,
    this.currentUserId,
    this.hash,
    this.specialId,
  });

  final MusicApi api;
  final String mixsongid;

  /// 评论总数变化回调（首屏/翻页成功且上游带 count 时触发；手动刷新评论数
  /// 成功时也会触发）。
  final ValueChanged<int?>? onCountChanged;

  /// 当前登录用户 id（未登录/未知为 null）。
  ///
  /// 仅用于判断本人评论能否删除：`comment.userId == currentUserId` 时才显示
  /// 「删除」入口，避免误删他人评论。
  final int? currentUserId;

  /// 手动刷新评论数时传给 `commentCount` 的歌曲 hash（可选）。
  final String? hash;

  /// 手动刷新评论数时传给 `commentCount` 的评论池 special_id（可选）；
  /// 未提供时优先使用列表响应中的 `childrenid`，否则回退到首屏同源接口 count。
  final String? specialId;

  @override
  State<CommentListView> createState() => _CommentListViewState();
}

class _CommentListViewState extends State<CommentListView>
    with AutomaticKeepAliveClientMixin {
  static const _pageSize = 30;
  static const _floorPageSize = 30;
  static const _maxCommentLength = 200;

  // 切 tab 不丢分页与滚动位置：TabBarView 切出缓存即 dispose，
  // 无 keep-alive 的话切回就重建、重请求第 1 页。
  @override
  bool get wantKeepAlive => true;

  final _scrollController = ScrollController();
  final _inputController = TextEditingController();
  final _inputFocusNode = FocusNode();
  final _comments = <MusicCommentItem>[];

  // 楼层回复状态：key 为主评论 rootTid。筛选项/排序切换会清空，发送成功后
  // 保留已展开楼层并刷新第一页。
  final _expandedFloorTids = <String>{};
  final _floors = <String, _FloorState>{};

  var _sort = _CommentSort.defaultOrder;
  _CommentFilter? _filter;
  var _classifyList = <CommentClassifyItem>[];
  var _hotWordList = <CommentHotWord>[];
  String? _specialId;

  var _isLoading = true;
  var _isLoadingMore = false;
  var _hasMore = true;
  var _nextPage = 1;
  var _loadMoreError = false;
  String? _errorMessage;
  // 加载代际：初始加载（重试/切排序/切筛选/发评论后刷新）会清空列表并复位
  // _nextPage，此时若有在途 loadMore/旧筛选响应落地会造成重复/乱序，必须按代际丢弃。
  int _loadGeneration = 0;

  /// 当前回复目标；非 null 时输入栏切换为「回复 @用户名」。
  _ReplyTarget? _replyTarget;

  /// 当前实例打开的全屏图片预览路由，防止快速连点叠加多层。
  Route<void>? _imageViewerRoute;
  var _isSending = false;
  var _isRefreshingCount = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_maybeLoadMore);
    _loadInitial();
  }

  @override
  void dispose() {
    // 作废所有在途楼层请求，避免 dispose 后 setState。
    for (final state in _floors.values) {
      state.generation++;
    }
    _floors.clear();
    _expandedFloorTids.clear();
    _scrollController
      ..removeListener(_maybeLoadMore)
      ..dispose();
    _inputController.dispose();
    _inputFocusNode.dispose();
    _comments.clear();
    super.dispose();
  }

  String _rootTid(MusicCommentItem comment) =>
      comment.tid ?? comment.id.toString();

  /// 按当前排序与筛选请求指定页。
  Future<_CommentPageData> _fetchPage(int page) async {
    final filter = _filter;
    if (filter != null) {
      final Map<String, dynamic> raw;
      if (filter.kind == _CommentFilterKind.classify) {
        raw = await widget.api.musicCommentClassify(
          widget.mixsongid,
          typeId: filter.typeId,
          page: page,
          pageSize: _pageSize,
          sort: _sort == _CommentSort.newest ? 2 : 1,
        );
      } else {
        raw = await widget.api.musicCommentHotword(
          widget.mixsongid,
          hotWord: filter.hotWord,
          page: page,
          pageSize: _pageSize,
        );
      }
      // 透传读接口失败时返回原始失败信封而不抛异常：区分「失败」与「空数据」。
      final result = CommentListResult.tryParse(
        raw,
        page: page,
        pageSize: _pageSize,
      );
      if (result == null) {
        throw ApiException(commentEnvelopeErrorMessage(raw) ?? '评论服务暂不可用');
      }
      return _CommentPageData.fromResult(result);
    }

    switch (_sort) {
      case _CommentSort.defaultOrder:
        return _CommentPageData.fromResponse(
          await widget.api.musicComments(
            widget.mixsongid,
            page: page,
            pageSize: _pageSize,
          ),
        );
      case _CommentSort.topLiked:
        return _CommentPageData.fromResponse(
          await widget.api.musicTopLikedComments(
            widget.mixsongid,
            childrenId: _effectiveSpecialId,
            page: page,
            pageSize: _pageSize,
          ),
        );
      case _CommentSort.newest:
        return _CommentPageData.fromResponse(
          await widget.api.musicNewestComments(
            widget.mixsongid,
            childrenId: _effectiveSpecialId,
            page: page,
            pageSize: _pageSize,
          ),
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
      final list = data.items;
      // 筛选结果的 count 可能只是筛选子集，不能覆盖评论总数标题。
      if (_filter == null) {
        widget.onCountChanged?.call(data.count);
      }
      setState(() {
        _comments.addAll(list);
        _nextPage = 2;
        _hasMore = data.hasMore ?? (list.length == _pageSize);
        _isLoading = false;
        _mergeChipsLocked(data);
        _rememberSpecialIdLocked(data.childrenid);
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _errorMessage = friendlyServiceErrorMessage(error);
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
      // 初始加载/重试/切排序/切筛选已重建列表：旧页响应作废（_isLoadingMore 已被复位）。
      if (!mounted || generation != _loadGeneration) return;
      final list = data.items;
      if (_filter == null) {
        widget.onCountChanged?.call(data.count);
      }
      setState(() {
        _comments.addAll(list);
        _nextPage++;
        _hasMore = data.hasMore ?? (list.length == _pageSize);
        _isLoadingMore = false;
        _mergeChipsLocked(data);
        _rememberSpecialIdLocked(data.childrenid);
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

  void _mergeChipsLocked(_CommentPageData data) {
    _mergeChipsListsLocked(
      classifyList: data.classifyList,
      hotWordList: data.hotWordList,
    );
  }

  void _mergeChipsListsLocked({
    List<CommentClassifyItem>? classifyList,
    List<CommentHotWord>? hotWordList,
  }) {
    // 仅在响应确实携带非空 chips 时更新：最热/最新、分页等响应可能不带
    // 分类/热词，不能把首屏或楼层响应拿到的 chips 清空。
    if (classifyList != null && classifyList.isNotEmpty) {
      _classifyList = List.of(classifyList);
    }
    if (hotWordList != null && hotWordList.isNotEmpty) {
      _hotWordList = List.of(hotWordList);
    }
  }

  void _rememberSpecialIdLocked(String? id) {
    final trimmed = id?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      _specialId = trimmed;
    }
  }

  /// 合并调用方传入与响应缓存的评论池 id：取第一个 trim 后非空的值。
  String? get _effectiveSpecialId {
    for (final candidate in [widget.specialId, _specialId]) {
      final trimmed = candidate?.trim();
      if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    }
    return null;
  }

  /// 排序/筛选切换会收起楼层，此时正在回复的楼层回复目标已失效，必须清理，
  /// 避免发送时仍带旧楼层的 tid/pid。
  void _clearFloorReplyTarget() {
    if (_replyTarget?.isFloorReply == true) {
      _replyTarget = null;
    }
  }

  void _changeSort(_CommentSort sort) {
    if (sort == _sort) return;
    // 热词接口不支持排序参数：筛选期间禁用排序，避免显示改变但顺序不变。
    if (_filter?.kind == _CommentFilterKind.hotword) return;
    _sort = sort;
    // 清空楼层展开态与列表，重置分页/错误并重建首屏；旧代际响应由
    // _loadGeneration / _FloorState.generation 丢弃。
    _clearFloorReplyTarget();
    _clearFloors();
    _loadInitial();
  }

  void _applyFilter(_CommentFilter? next) {
    final current = _filter;
    if (current == null && next == null) return;
    if (next != null && next.sameAs(current)) return;
    _filter = next;
    _clearFloorReplyTarget();
    _clearFloors();
    _loadInitial();
  }

  void _clearFilter() => _applyFilter(null);

  void _toggleClassifyFilter(String typeId, String label) {
    final current = _filter;
    if (current != null &&
        current.kind == _CommentFilterKind.classify &&
        current.typeId == typeId) {
      _clearFilter();
      return;
    }
    _applyFilter(_CommentFilter.classify(typeId: typeId, label: label));
  }

  void _toggleHotWordFilter(String word) {
    final current = _filter;
    if (current != null &&
        current.kind == _CommentFilterKind.hotword &&
        current.hotWord == word) {
      _clearFilter();
      return;
    }
    _applyFilter(_CommentFilter.hotword(hotWord: word));
  }

  void _clearFloors() {
    for (final state in _floors.values) {
      state.generation++;
    }
    _floors.clear();
    _expandedFloorTids.clear();
  }

  void _collapseFloor(String tid) {
    final wasExpanded = _expandedFloorTids.remove(tid);
    final state = _floors.remove(tid);
    if (state != null) state.generation++;
    if (!mounted || (!wasExpanded && state == null)) return;
    setState(() {});
  }

  void _toggleFloor(MusicCommentItem comment) {
    final tid = _rootTid(comment);
    if (_expandedFloorTids.contains(tid)) {
      _collapseFloor(tid);
      return;
    }
    setState(() {
      _expandedFloorTids.add(tid);
      _floors[tid] = _FloorState(tid: tid);
    });
    _loadFloorPage(comment, reset: true);
  }

  Future<void> _loadFloorPage(
    MusicCommentItem comment, {
    required bool reset,
  }) async {
    final tid = _rootTid(comment);
    final state = _floors[tid];
    if (state == null) return;
    if (reset) {
      state.generation++;
      state
        ..isLoading = true
        ..isLoadingMore = false
        ..errorMessage = null
        ..loadMoreError = false
        ..nextPage = 2
        ..hasMore = true
        ..replies.clear();
    } else {
      if (state.isLoading || state.isLoadingMore || !state.hasMore) return;
      state
        ..isLoadingMore = true
        ..loadMoreError = false;
    }
    final generation = state.generation;
    final page = reset ? 1 : state.nextPage;
    if (mounted) setState(() {});

    try {
      final raw = await widget.api.commentFloor(
        tid,
        specialId: _effectiveSpecialId,
        mixsongid: widget.mixsongid,
        resourceType: 'song',
        page: page,
        pageSize: _floorPageSize,
        showClassify: 1,
        showHotwordList: 1,
      );
      // 收起/清空/重新加载后旧响应作废。
      if (!mounted ||
          !_expandedFloorTids.contains(tid) ||
          !identical(_floors[tid], state) ||
          generation != state.generation) {
        return;
      }
      final result = CommentListResult.tryParse(
        raw,
        page: page,
        pageSize: _floorPageSize,
      );
      if (result == null) {
        throw ApiException(commentEnvelopeErrorMessage(raw) ?? '楼层回复加载失败');
      }
      setState(() {
        if (reset) state.replies.clear();
        state.replies.addAll(result.items);
        state
          ..nextPage = page + 1
          ..hasMore = result.hasMore
          ..isLoading = false
          ..isLoadingMore = false
          ..errorMessage = null
          ..loadMoreError = false;
        _mergeChipsListsLocked(
          classifyList: result.classifyList,
          hotWordList: result.hotWordList,
        );
      });
    } catch (error) {
      if (!mounted ||
          !_expandedFloorTids.contains(tid) ||
          !identical(_floors[tid], state) ||
          generation != state.generation) {
        return;
      }
      setState(() {
        if (reset) {
          state
            ..isLoading = false
            ..errorMessage = friendlyServiceErrorMessage(error);
        } else {
          state
            ..isLoadingMore = false
            ..loadMoreError = true;
        }
      });
    }
  }

  void _startReply(MusicCommentItem comment) {
    setState(() => _replyTarget = _ReplyTarget.main(comment));
    _inputFocusNode.requestFocus();
  }

  void _startFloorReply(MusicCommentItem parent, MusicCommentItem reply) {
    setState(() {
      _replyTarget = _ReplyTarget.floor(mainComment: parent, reply: reply);
    });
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
      } else if (target.isFloorReply) {
        // 二级回复：pid=目标回复 id，并带引用信息让 Rust 追加 `//@用户:原回复`。
        final reply = target.floorReply!;
        await widget.api.replyMusicComment(
          mixsongid: widget.mixsongid,
          tid: target.rootTid,
          content: text,
          pid: reply.id.toString(),
          replyUserName: reply.userName,
          replyContent: reply.content,
        );
      } else {
        // UI 回复主评论（pid='0'）：不传 replyUserName/replyContent，
        // 避免 Rust 侧 build_reply_request 往回复正文追加 `//@用户:原评论`。
        await widget.api.replyMusicComment(
          mixsongid: widget.mixsongid,
          tid: target.mainComment.tid ?? target.mainComment.id.toString(),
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
      _afterSendSuccess(target);
    } catch (error) {
      if (!mounted) return;
      // 失败保留已输入文本与回复目标，方便用户重试。
      setState(() => _isSending = false);
      _showSnackBar(_writeErrorMessage(error, target == null ? '发送' : '回复'));
    }
  }

  /// 发送成功后刷新主列表（更新 replyNum / 总数），已展开的楼层保持展开并
  /// 重载第一页（包含刚发布的回复）。
  void _afterSendSuccess(_ReplyTarget? target) {
    if (target == null) {
      _loadInitial();
      return;
    }
    final rootTid = target.rootTid;
    final parent = target.mainComment;
    _loadInitial();
    if (_expandedFloorTids.contains(rootTid)) {
      _loadFloorPage(parent, reset: true);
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
      if (_replyTarget?.mainComment.id == comment.id) {
        setState(() => _replyTarget = null);
      }
      _collapseFloor(_rootTid(comment));
      _showSnackBar('已删除');
      _loadInitial();
    } catch (error) {
      if (!mounted) return;
      _showSnackBar(_writeErrorMessage(error, '删除'));
    }
  }

  /// 手动刷新评论数：优先走 `commentCount({hash, specialId})`，未配置时
  /// 回退到首屏同源接口 `musicComments(page:1, pageSize:1)` 的 count。
  Future<void> _refreshCommentCount() async {
    if (_isRefreshingCount) return;
    setState(() => _isRefreshingCount = true);
    try {
      int? count;
      final hash = widget.hash?.trim();
      final specialId = _effectiveSpecialId;
      final hasHash = hash != null && hash.isNotEmpty;
      final hasSpecialId = specialId != null;
      if (hasHash || hasSpecialId) {
        final raw = await widget.api.commentCount(
          hash: hasHash ? hash : null,
          specialId: hasSpecialId ? specialId : null,
        );
        if (!mounted) return;
        final parsed = CommentCountResult.tryParse(raw);
        if (parsed == null) {
          throw ApiException(commentEnvelopeErrorMessage(raw) ?? '评论数刷新失败');
        }
        count = parsed.count;
      }
      if (count == null) {
        final response = await widget.api.musicComments(
          widget.mixsongid,
          page: 1,
          pageSize: 1,
        );
        if (!mounted) return;
        count = response.count;
      }
      if (!mounted) return;
      setState(() => _isRefreshingCount = false);
      final refreshed = count;
      if (refreshed == null) {
        _showSnackBar('未能获取评论数，请稍后重试');
        return;
      }
      widget.onCountChanged?.call(refreshed);
      _showSnackBar('评论数已更新');
    } catch (error) {
      if (!mounted) return;
      setState(() => _isRefreshingCount = false);
      _showSnackBar('评论数刷新失败：${friendlyServiceErrorMessage(error)}');
    }
  }

  String _writeErrorMessage(Object error, String action) {
    if (error is ApiException) {
      final message = error.message.trim();
      if (message.isNotEmpty) return message;
    }
    return '$action失败：${friendlyServiceErrorMessage(error)}';
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _openImageViewer(List<CommentImage> images, int initialIndex) {
    if (!mounted || images.isEmpty || (_imageViewerRoute?.isActive ?? false)) {
      return;
    }
    final route = MaterialPageRoute<void>(
      builder: (_) =>
          _CommentImageViewer(images: images, initialIndex: initialIndex),
      fullscreenDialog: true,
    );
    _imageViewerRoute = route;
    try {
      Navigator.of(context).push<void>(route).whenComplete(() {
        if (identical(_imageViewerRoute, route)) _imageViewerRoute = null;
      });
    } catch (_) {
      if (identical(_imageViewerRoute, route)) _imageViewerRoute = null;
      rethrow;
    }
  }

  bool _canDelete(MusicCommentItem comment) {
    final currentUserId = widget.currentUserId;
    return currentUserId != null && comment.userId == currentUserId;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final replyTarget = _replyTarget;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Column(
      children: [
        _buildHeader(context),
        Expanded(child: _buildBody(context)),
        if (replyTarget != null) _buildReplyBanner(context, replyTarget),
        _buildComposer(context, replyTarget, bottomInset),
      ],
    );
  }

  Widget _buildHeader(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final showChips =
        _classifyList.isNotEmpty || _hotWordList.isNotEmpty || _filter != null;
    final hotwordFilterActive = _filter?.kind == _CommentFilterKind.hotword;
    final Widget sortControl = SegmentedButton<_CommentSort>(
      showSelectedIcon: false,
      segments: [
        for (final sort in _CommentSort.values)
          ButtonSegment<_CommentSort>(value: sort, label: Text(sort.label)),
      ],
      selected: {_sort},
      // 热词接口无 sort 参数：热词筛选期间禁用排序，避免误导。
      onSelectionChanged: hotwordFilterActive
          ? null
          : (selection) {
              if (selection.isEmpty) return;
              _changeSort(selection.first);
            },
      style: const ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
    final Widget sortArea = hotwordFilterActive
        ? Tooltip(message: '热词筛选暂不支持切换排序', child: sortControl)
        : sortControl;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: .5),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Center(
                  // 窄屏/车机宽度不足时横向滚动，避免 SegmentedButton 溢出。
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: sortArea,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              IconButton(
                tooltip: '刷新评论数',
                onPressed: _isRefreshingCount ? null : _refreshCommentCount,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                icon: _isRefreshingCount
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        Icons.refresh_rounded,
                        size: 20,
                        color: colorScheme.onSurfaceVariant,
                      ),
              ),
            ],
          ),
          if (showChips) ...[
            const SizedBox(height: 6),
            _buildFilterChips(context),
          ],
        ],
      ),
    );
  }

  Widget _buildFilterChips(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final filter = _filter;
    final selectedTypeId = filter?.kind == _CommentFilterKind.classify
        ? filter?.typeId
        : null;
    final selectedHotWord = filter?.kind == _CommentFilterKind.hotword
        ? filter?.hotWord
        : null;

    Widget buildChip({
      required String label,
      required bool selected,
      required VoidCallback onTap,
      Key? key,
    }) {
      return FilterChip(
        key: key,
        label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        selected: selected,
        onSelected: (_) => onTap(),
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        labelStyle: theme.textTheme.bodySmall?.copyWith(
          color: selected
              ? colorScheme.onSecondaryContainer
              : colorScheme.onSurfaceVariant,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
        selectedColor: colorScheme.secondaryContainer,
        backgroundColor: colorScheme.surfaceContainerHighest,
        side: BorderSide(
          color: selected
              ? colorScheme.secondary.withValues(alpha: .7)
              : colorScheme.outlineVariant,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 6),
      );
    }

    final chips = <Widget>[
      buildChip(
        key: const ValueKey('comment-filter-all'),
        label: '全部',
        selected: filter == null,
        onTap: filter == null ? () {} : _clearFilter,
      ),
    ];
    for (var i = 0; i < _classifyList.length; i++) {
      final item = _classifyList[i];
      final label = item.label?.trim();
      if (label == null || label.isEmpty || label == '全部') continue;
      final typeId = (item.typeId ?? item.id?.toString() ?? label).trim();
      if (typeId.isEmpty) continue;
      chips.add(
        buildChip(
          key: ValueKey('comment-filter-classify-$i-$typeId'),
          label: label,
          selected: selectedTypeId == typeId,
          onTap: () => _toggleClassifyFilter(typeId, label),
        ),
      );
    }
    final hasClassifyChips = chips.length > 1;
    final hotWordChips = <Widget>[];
    for (var i = 0; i < _hotWordList.length; i++) {
      final content = _hotWordList[i].content?.trim();
      if (content == null || content.isEmpty) continue;
      hotWordChips.add(
        buildChip(
          key: ValueKey('comment-filter-hotword-$i-$content'),
          label: '#$content',
          selected: selectedHotWord == content,
          onTap: () => _toggleHotWordFilter(content),
        ),
      );
    }
    if (hasClassifyChips && hotWordChips.isNotEmpty) {
      chips.add(
        Container(
          width: 1,
          height: 16,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          color: colorScheme.outlineVariant,
        ),
      );
    }
    chips.addAll(hotWordChips);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < chips.length; i++) ...[
            if (i > 0) const SizedBox(width: AppSpacing.xs + 2),
            chips[i],
          ],
        ],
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
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('评论加载失败', style: Theme.of(context).textTheme.bodyLarge),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  _errorMessage!,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                FilledButton.icon(
                  onPressed: _loadInitial,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_comments.isEmpty) {
      final filtering = _filter != null;
      return AppEmptyState(
        icon: Icons.comment_outlined,
        title: filtering ? '暂无相关评论' : '还没有人评论，快来抢沙发吧！',
        action: filtering
            ? OutlinedButton.icon(
                onPressed: _clearFilter,
                icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                label: const Text('查看全部评论'),
              )
            : null,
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
        final tid = _rootTid(comment);
        final floorExpanded = _expandedFloorTids.contains(tid);
        final floorState = _floors[tid];
        final replyCount = comment.replyNum ?? 0;
        final showFloorEntry = replyCount > 0 || floorExpanded;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _CommentRow(
              comment: comment,
              onReply: () => _startReply(comment),
              onOpenImage: _openImageViewer,
              onDelete: _canDelete(comment)
                  ? () => _confirmDelete(comment)
                  : null,
              floorExpanded: floorExpanded,
              onToggleFloor: showFloorEntry
                  ? () => _toggleFloor(comment)
                  : null,
            ),
            if (floorExpanded && floorState != null)
              _CommentFloorSection(
                key: ValueKey('comment-floor-$tid'),
                state: floorState,
                onRetry: () => _loadFloorPage(comment, reset: true),
                onLoadMore: () => _loadFloorPage(comment, reset: false),
                onCollapse: () => _collapseFloor(tid),
                onReply: (reply) => _startFloorReply(comment, reply),
                onOpenImage: _openImageViewer,
              ),
          ],
        );
      },
    );
  }

  Widget _buildReplyBanner(BuildContext context, _ReplyTarget target) {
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
                '回复 @${_displayName(target.targetItem)}',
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
    _ReplyTarget? replyTarget,
    double bottomInset,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hint = replyTarget == null
        ? '说点什么…'
        : '回复 @${_displayName(replyTarget.targetItem)}…';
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
    required this.onOpenImage,
    this.onDelete,
    this.onToggleFloor,
    this.floorExpanded = false,
  });

  final MusicCommentItem comment;
  final VoidCallback onReply;
  final _OpenCommentImages onOpenImage;

  /// 仅本人评论传入；非 null 时展示「删除」按钮。
  final VoidCallback? onDelete;

  /// 楼层展开/收起入口（`replyNum > 0` 或已展开时传入）。
  final VoidCallback? onToggleFloor;
  final bool floorExpanded;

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
    final floorStyle = TextButton.styleFrom(
      foregroundColor: colorScheme.primary,
      visualDensity: VisualDensity.compact,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      minimumSize: const Size(0, 28),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      textStyle: theme.textTheme.bodySmall?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    );
    final replyCount = comment.replyNum ?? 0;
    final showFloorToggle =
        onToggleFloor != null && (replyCount > 0 || floorExpanded);
    final pic = comment.userPic;
    final images = _validCommentImages(comment.images);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 18,
            backgroundImage: pic != null
                ? ResizeImage(NetworkImage(pic), width: 72, height: 72)
                : null,
            child: pic == null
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
                  _displayName(comment),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(comment.content ?? '', style: theme.textTheme.bodyMedium),
                if (images.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _CommentImageStrip(images: images, onOpenImage: onOpenImage),
                  const SizedBox(height: 8),
                ] else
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
                if (showFloorToggle)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: onToggleFloor,
                      style: floorStyle,
                      icon: Icon(
                        floorExpanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 16,
                      ),
                      label: Text(
                        floorExpanded ? '收起回复' : '$replyCount 条回复',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 主评论下内联展开的楼层回复区：加载态 / 失败重试 / 空态 / 分页 / 收起。
class _CommentFloorSection extends StatelessWidget {
  const _CommentFloorSection({
    super.key,
    required this.state,
    required this.onRetry,
    required this.onLoadMore,
    required this.onCollapse,
    required this.onReply,
    required this.onOpenImage,
  });

  final _FloorState state;
  final VoidCallback onRetry;
  final VoidCallback onLoadMore;
  final VoidCallback onCollapse;
  final ValueChanged<MusicCommentItem> onReply;
  final _OpenCommentImages onOpenImage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 64, right: 16, bottom: 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: colorScheme.outlineVariant.withValues(alpha: .5),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 6),
          child: _buildContent(context, theme, colorScheme),
        ),
      ),
    );
  }

  static ButtonStyle _compactLinkStyle(
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    return TextButton.styleFrom(
      foregroundColor: colorScheme.primary,
      visualDensity: VisualDensity.compact,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      minimumSize: const Size(0, 30),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      textStyle: theme.textTheme.bodySmall?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    if (state.isLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    if (state.errorMessage != null && state.replies.isEmpty) {
      return Column(
        children: [
          const SizedBox(height: 4),
          Text(
            '楼层回复加载失败',
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            state.errorMessage!,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          TextButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('重试'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: const Size(0, 32),
            ),
          ),
        ],
      );
    }

    if (state.replies.isEmpty) {
      return Column(
        children: [
          const AppEmptyState(
            icon: Icons.chat_bubble_outline_rounded,
            title: '暂无回复',
            padding: EdgeInsets.symmetric(vertical: 12, horizontal: 12),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: onCollapse,
              style: _compactLinkStyle(theme, colorScheme),
              child: const Text('收起'),
            ),
          ),
        ],
      );
    }

    final compactStyle = _compactLinkStyle(theme, colorScheme);
    final children = <Widget>[];
    for (var i = 0; i < state.replies.length; i++) {
      if (i > 0) {
        children.add(
          Divider(
            height: 1,
            color: colorScheme.outlineVariant.withValues(alpha: .4),
          ),
        );
      }
      final reply = state.replies[i];
      children.add(
        _FloorReplyTile(
          key: ValueKey('comment-floor-reply-${reply.id}'),
          reply: reply,
          onReply: () => onReply(reply),
          onOpenImage: onOpenImage,
        ),
      );
    }

    final Widget footerPrimary;
    if (state.isLoadingMore) {
      footerPrimary = const Padding(
        padding: EdgeInsets.symmetric(vertical: 6, horizontal: 8),
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    } else if (state.hasMore) {
      footerPrimary = state.loadMoreError
          ? TextButton.icon(
              onPressed: onLoadMore,
              style: compactStyle,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('加载失败，点击重试'),
            )
          : TextButton(
              onPressed: onLoadMore,
              style: compactStyle,
              child: const Text('加载更多回复'),
            );
    } else {
      footerPrimary = Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Text(
          '没有更多回复了',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    children.add(
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: [
            footerPrimary,
            TextButton(
              onPressed: onCollapse,
              style: compactStyle,
              child: const Text('收起'),
            ),
          ],
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// 楼层里的单条回复（头像/字号更小，与主评论层级区分）。
class _FloorReplyTile extends StatelessWidget {
  const _FloorReplyTile({
    super.key,
    required this.reply,
    required this.onReply,
    required this.onOpenImage,
  });

  final MusicCommentItem reply;
  final VoidCallback onReply;
  final _OpenCommentImages onOpenImage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final pic = reply.userPic;
    final addtime = reply.addtime?.trim();
    final images = _validCommentImages(reply.images);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 12,
            backgroundImage: pic != null
                ? ResizeImage(NetworkImage(pic), width: 48, height: 48)
                : null,
            child: pic == null
                ? Icon(
                    Icons.person_rounded,
                    size: 14,
                    color: colorScheme.onSurfaceVariant,
                  )
                : null,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _displayName(reply),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    TextButton(
                      key: ValueKey('comment-floor-reply-action-${reply.id}'),
                      onPressed: onReply,
                      style: TextButton.styleFrom(
                        foregroundColor: colorScheme.onSurfaceVariant,
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        minimumSize: const Size(0, 26),
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        textStyle: theme.textTheme.bodySmall,
                      ),
                      child: const Text('回复'),
                    ),
                  ],
                ),
                Text(reply.content ?? '', style: theme.textTheme.bodyMedium),
                if (images.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  _CommentImageStrip(
                    images: images,
                    thumbSize: 72,
                    onOpenImage: onOpenImage,
                  ),
                ],
                if (addtime != null && addtime.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      addtime,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 评论配图缩略图条：单图按限幅比例展示，多图按可用宽度自动换行。
///
/// 解码尺寸经 [decodeSizeFor] 量化，且跳过共享封面磁盘缓存，避免评论原图
/// 挤占封面池；点击任意缩略图进入全屏翻页预览。
class _CommentImageStrip extends StatelessWidget {
  const _CommentImageStrip({
    required this.images,
    required this.onOpenImage,
    this.thumbSize = 88,
  });

  /// 单页最多铺开的格子数（含「+N」格），其余在预览中翻页查看。
  static const int maxVisible = 9;
  static const double singleMaxWidth = 132;

  /// 已由 [_validCommentImages] 过滤过的有效图片列表。
  final List<CommentImage> images;
  final _OpenCommentImages onOpenImage;
  final double thumbSize;

  @override
  Widget build(BuildContext context) {
    if (images.isEmpty) return const SizedBox.shrink();
    final showPlusTile = images.length > maxVisible;
    final thumbnailCount = showPlusTile ? maxVisible - 1 : images.length;
    final plusCount = images.length - thumbnailCount;
    final single = images.length == 1;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        if (maxWidth <= 0) return const SizedBox.shrink();
        final width = single
            ? math.min(singleMaxWidth, math.min(thumbSize * 1.5, maxWidth))
            : math.min(thumbSize, maxWidth);
        final height = single
            ? (width / _commentImageAspect(images.first)).clamp(96.0, 176.0)
            : width;

        return Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (var i = 0; i < thumbnailCount; i++)
              _CommentImageThumb(
                image: images[i],
                semanticLabel: '查看评论图片 ${i + 1}/${images.length}',
                width: width,
                height: height,
                onTap: () => onOpenImage(images, i),
              ),
            if (showPlusTile)
              _CommentMoreTile(
                count: plusCount,
                width: width,
                height: height,
                onTap: () => onOpenImage(images, thumbnailCount),
              ),
          ],
        );
      },
    );
  }
}

class _CommentImageThumb extends StatelessWidget {
  const _CommentImageThumb({
    required this.image,
    required this.semanticLabel,
    required this.width,
    required this.height,
    required this.onTap,
  });

  final CommentImage image;
  final String semanticLabel;
  final double width;
  final double height;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final decodeBox = _commentImageDecodeBox(
      image,
      decodeSizeFor(width > height ? width : height),
    );
    return Semantics(
      button: true,
      container: true,
      label: semanticLabel,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: SizedBox(
            width: width,
            height: height,
            child: ColoredBox(
              color: colorScheme.surfaceContainerHighest,
              child: RetryableNetworkImage(
                url: image.url!.trim(),
                fit: BoxFit.cover,
                cacheWidth: decodeBox.width,
                cacheHeight: decodeBox.height,
                cachePolicy: ResizeImagePolicy.fit,
                useDiskCache: false,
                errorBuilder: (_, error, _) {
                  debugPrint('[comment-image] 缩略图加载失败 ${image.url}: $error');
                  return Icon(
                    Icons.broken_image_outlined,
                    size: 20,
                    color: colorScheme.onSurfaceVariant,
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 多图超出上限时的独立「+N」格：不预下载被折叠的图片，
/// 点击直接从第 [count] 张之前的首张隐藏图进入预览。
class _CommentMoreTile extends StatelessWidget {
  const _CommentMoreTile({
    required this.count,
    required this.width,
    required this.height,
    required this.onTap,
  });

  final int count;
  final double width;
  final double height;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Semantics(
      button: true,
      container: true,
      label: '另有 $count 张评论图片，点击查看更多',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: SizedBox(
            width: width,
            height: height,
            child: ColoredBox(
              color: colorScheme.surfaceContainerHighest,
              child: ExcludeSemantics(
                child: Center(
                  child: Text(
                    '+$count',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 评论配图全屏预览：左右翻页 + Esc/关闭按钮退出。
class _CommentImageViewer extends StatefulWidget {
  const _CommentImageViewer({required this.images, required this.initialIndex});

  final List<CommentImage> images;
  final int initialIndex;

  @override
  State<_CommentImageViewer> createState() => _CommentImageViewerState();
}

class _CommentImageViewerState extends State<_CommentImageViewer> {
  late final PageController _pageController = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;
  int? _decode;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _decode ??= _resolveDecode(MediaQuery.of(context));
  }

  /// 全屏预览按屏幕物理像素解码（上限 2048 控制内存），且只在进入时算一次：
  /// 桌面拖拽改窗/系统栏变化若每帧改变解码尺寸，会不断换 provider 重新下载
  /// 图片（评论图不走磁盘缓存）。
  int _resolveDecode(MediaQueryData media) {
    final physicalLongestSide =
        math.max(media.size.width, media.size.height) * media.devicePixelRatio;
    return physicalLongestSide.round().clamp(600, 2048).toInt();
  }

  void _goToPage(int target) {
    if (target < 0 || target >= widget.images.length) return;
    setState(() => _index = target);
    if (!_pageController.hasClients) return;
    _pageController.animateToPage(
      target,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final decode = _decode ?? _resolveDecode(MediaQuery.of(context));
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _goToPage(_index - 1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _goToPage(_index + 1),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            systemOverlayStyle: SystemUiOverlayStyle.light,
            iconTheme: const IconThemeData(color: Colors.white),
            title: Text(
              '${_index + 1}/${widget.images.length}',
              style: const TextStyle(color: Colors.white),
            ),
          ),
          body: PageView.builder(
            controller: _pageController,
            itemCount: widget.images.length,
            onPageChanged: (index) => setState(() => _index = index),
            itemBuilder: (context, index) {
              return SizedBox.expand(
                child: Center(
                  child: RetryableNetworkImage(
                    url: widget.images[index].url!.trim(),
                    fit: BoxFit.contain,
                    cacheWidth: decode,
                    cacheHeight: decode,
                    cachePolicy: ResizeImagePolicy.fit,
                    useDiskCache: false,
                    errorBuilder: (_, error, _) {
                      debugPrint(
                        '[comment-image] 预览加载失败 ${widget.images[index].url}: $error',
                      );
                      return const Icon(
                        Icons.broken_image_outlined,
                        color: Colors.white70,
                        size: 48,
                      );
                    },
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
