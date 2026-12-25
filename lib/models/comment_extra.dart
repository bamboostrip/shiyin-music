library;

import 'comment.dart';
import 'model_parsing.dart';

/// 评论透传读接口（楼层 / 分类 / 热词 / 评论数）的容错解析。
///
/// 上游响应可能已被 Rust `api_response` 提升 `data`，也可能仍带 `data`
/// 包络；字段存在 string/number、snake_case/camelCase 混用；失败时返回原始
/// 失败信封（`status` / `err_code` / `error` 等）而不抛异常。
///
/// 这里统一区分「成功空数据」与「失败信封」，对字段做多候选兜底；解析异常
/// 一律返回 null / 空列表，不向上抛出。

/// 读取响应中的错误码（与 `MusicApi._rawErrorCode` 同口径，优先 `err_code`）；
/// null / 空白字符串视为缺省。
Object? rawCommentErrorCode(Map<String, dynamic> json) {
  for (final key in const [
    'err_code',
    'error_code',
    'errcode',
    'errorCode',
    'errCode',
  ]) {
    final value = json[key];
    if (value != null && value.toString().trim().isNotEmpty) return value;
  }
  return null;
}

/// 评论透传读接口是否为成功信封：
/// `status` 为 1/200 或缺省，且错误码为 0 或缺省。
bool isCommentEnvelopeSuccess(Map<String, dynamic> json) {
  final rawStatus = json['status'];
  final status = asInt(rawStatus);
  final hasStatus =
      rawStatus != null && rawStatus.toString().trim().isNotEmpty;
  final rawErrorCode = rawCommentErrorCode(json);
  final hasErrorCode = rawErrorCode != null;
  final errorCode = asInt(rawErrorCode);
  final okStatus = !hasStatus || status == 1 || status == 200;
  final okCode = !hasErrorCode || errorCode == 0;
  return okStatus && okCode;
}

String? _pickEnvelopeMessage(Map<String, dynamic> source) {
  for (final key in const [
    'error',
    'err',
    'msg',
    'message',
    'errmsg',
    'error_message',
    'error_msg',
  ]) {
    final text = asString(source[key]);
    if (text != null) return text;
  }
  return null;
}

/// 失败信封中的可读错误消息（`error`/`err`/`msg`/`message` 多候选）。
String? commentEnvelopeErrorMessage(Map<String, dynamic> json) {
  final direct = _pickEnvelopeMessage(json);
  if (direct != null) return direct;
  final data = json['data'];
  if (data is Map) return _pickEnvelopeMessage(asMap(data));
  return null;
}

/// 依次返回根对象与最多两层未提升的 `data` 包络，用于容错读取业务字段。
Iterable<Map<String, dynamic>> _payloadScopes(Map<String, dynamic> json) sync* {
  yield json;
  var current = json;
  for (var depth = 0; depth < 2; depth++) {
    final data = current['data'];
    if (data is! Map) break;
    final map = asMap(data);
    yield map;
    current = map;
  }
}

Object? _firstField(Map<String, dynamic> json, List<String> keys) {
  for (final scope in _payloadScopes(json)) {
    for (final key in keys) {
      final value = scope[key];
      if (value == null) continue;
      if (value is String && value.trim().isEmpty) continue;
      return value;
    }
  }
  return null;
}

int? _firstInt(Map<String, dynamic> json, List<String> keys) {
  for (final scope in _payloadScopes(json)) {
    for (final key in keys) {
      final parsed = asInt(scope[key]);
      if (parsed != null) return parsed;
    }
  }
  return null;
}

List<dynamic>? _firstList(Map<String, dynamic> json, List<String> keys) {
  for (final scope in _payloadScopes(json)) {
    for (final key in keys) {
      final value = scope[key];
      if (value is List) return value;
    }
  }
  return null;
}

List<MusicCommentItem> _parseCommentItems(List<dynamic>? raw) {
  if (raw == null || raw.isEmpty) return const [];
  final items = <MusicCommentItem>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    try {
      items.add(MusicCommentItem.fromJson(asMap(entry)));
    } catch (_) {
      // 单条结构异常不影响其余评论解析。
    }
  }
  return items;
}

List<CommentClassifyItem> _parseClassifyItems(List<dynamic>? raw) {
  if (raw == null || raw.isEmpty) return const [];
  final items = <CommentClassifyItem>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    try {
      items.add(CommentClassifyItem.fromJson(asMap(entry)));
    } catch (_) {
      // 忽略异常条目。
    }
  }
  return items;
}

List<CommentHotWord> _parseHotWords(List<dynamic>? raw) {
  if (raw == null || raw.isEmpty) return const [];
  final items = <CommentHotWord>[];
  for (final entry in raw) {
    if (entry is! Map) {
      // 热词也兼容纯字符串数组（如 ["晴天", "副歌"]）。
      final text = asString(entry);
      if (text != null) items.add(CommentHotWord(content: text));
      continue;
    }
    try {
      items.add(CommentHotWord.fromJson(asMap(entry)));
    } catch (_) {
      // 忽略异常条目。
    }
  }
  return items;
}

/// 楼层 / 分类 / 热词等评论列表类接口的统一解析结果。
class CommentListResult {
  const CommentListResult({
    this.items = const [],
    this.count,
    this.currentPage,
    this.maxPage,
    this.hasMore = false,
    this.classifyList = const [],
    this.hotWordList = const [],
    this.childrenid,
  });

  final List<MusicCommentItem> items;
  final int? count;
  final int? currentPage;
  final int? maxPage;
  final bool hasMore;
  final List<CommentClassifyItem> classifyList;
  final List<CommentHotWord> hotWordList;
  final String? childrenid;

  /// 失败信封或解析异常返回 null；成功空数据返回 `items` 为空的结果。
  static CommentListResult? tryParse(
    Map<String, dynamic> raw, {
    int page = 1,
    int pageSize = 30,
  }) {
    if (raw.isEmpty || !isCommentEnvelopeSuccess(raw)) return null;
    try {
      return CommentListResult.fromJson(raw, page: page, pageSize: pageSize);
    } catch (_) {
      return null;
    }
  }

  factory CommentListResult.fromJson(
    Map<String, dynamic> json, {
    int page = 1,
    int pageSize = 30,
  }) {
    final items = _parseCommentItems(
      _firstList(json, const [
        'list',
        'comments',
        'comment_list',
        'reply_list',
        'replies',
        'hot_reply_list',
        'hotreplylist',
        'items',
        'rows',
        'data',
      ]),
    );
    final count = _firstInt(json, const [
      'count',
      'total',
      'total_count',
      'totalCount',
      'comment_count',
      'commentCount',
    ]);
    final currentPage = _firstInt(json, const [
      'current_page',
      'currentPage',
      'page',
    ]);
    final maxPage = _firstInt(json, const [
      'maxPage',
      'max_page',
      'maxpage',
      'total_page',
      'totalPage',
      'page_count',
      'pageCount',
    ]);
    final explicitHasMore = asBool(
      _firstField(json, const ['has_more', 'hasMore', 'hasmore']),
    );
    final bool hasMore;
    if (explicitHasMore != null) {
      hasMore = explicitHasMore;
    } else if (maxPage != null && maxPage > 0) {
      hasMore = (currentPage ?? page) < maxPage;
    } else {
      hasMore = items.length >= pageSize;
    }
    return CommentListResult(
      items: items,
      count: count,
      currentPage: currentPage,
      maxPage: maxPage,
      hasMore: hasMore,
      classifyList: _parseClassifyItems(
        _firstList(json, const ['classify_list', 'classifyList']),
      ),
      hotWordList: _parseHotWords(
        _firstList(json, const [
          'hot_word_list',
          'hotWordList',
          'hotword_list',
          'hot_words',
          'hotWords',
        ]),
      ),
      childrenid: asString(
        _firstField(json, const [
          'childrenid',
          'special_id',
          'specialid',
          'specialId',
        ]),
      ),
    );
  }
}

/// 评论数量接口（`GET /comment/count`）的解析结果。
class CommentCountResult {
  const CommentCountResult({this.count});

  final int? count;

  /// 失败信封或解析异常返回 null；成功信封但缺 count 字段时 `count` 为 null。
  static CommentCountResult? tryParse(Map<String, dynamic> raw) {
    if (raw.isEmpty || !isCommentEnvelopeSuccess(raw)) return null;
    try {
      return CommentCountResult(count: parseCount(raw));
    } catch (_) {
      return null;
    }
  }

  /// 从成功信封中提取评论总数（多候选字段容错）。
  static int? parseCount(Map<String, dynamic> raw) {
    return _firstInt(raw, const [
      'count',
      'comment_count',
      'commentCount',
      'comments',
      'total',
      'total_count',
      'totalCount',
      'num',
      'comment_num',
      'commentNum',
    ]);
  }
}
