import 'dart:convert';

import 'model_parsing.dart';
import 'song.dart';

/// 透传读接口的成功/失败信封判断。
///
/// 成功条件与 `MusicApi._ensureWriteSuccess` 口径一致：`status` 为 1/200 或
/// 缺省，且 `err_code`/`error_code`/`errcode`/`errorCode`/`errCode` 为 0
/// 或缺省。此外当响应既没有 status 也没有错误码、却带非空 `error` 文本时，
/// 也按失败信封处理，避免把上游错误误判成「空数据」。
bool isSuccessEnvelope(Map<String, dynamic> json) {
  if (json.isEmpty) return true;

  final rawStatus = json['status'];
  final hasStatus = rawStatus != null && rawStatus.toString().trim().isNotEmpty;
  final status = asInt(rawStatus);
  final okStatus = !hasStatus || status == 1 || status == 200;

  Object? rawErrorCode;
  for (final key in const [
    'err_code',
    'error_code',
    'errcode',
    'errorCode',
    'errCode',
  ]) {
    final value = json[key];
    if (value != null && value.toString().trim().isNotEmpty) {
      rawErrorCode = value;
      break;
    }
  }
  final hasErrorCode = rawErrorCode != null;
  final errorCode = asInt(rawErrorCode);
  final okCode = !hasErrorCode || errorCode == 0;

  if (!okStatus || !okCode) return false;

  if (!hasStatus && !hasErrorCode) {
    final error = asString(json['error']) ?? asString(json['errmsg']);
    if (error != null) {
      final normalized = error.toLowerCase();
      if (normalized != '0' &&
          normalized != 'ok' &&
          normalized != 'success' &&
          normalized != 'succ') {
        return false;
      }
    }
  }
  return true;
}

/// 读取失败信封中的提示文案；没有可读文本时回退到状态码/错误码。
String? envelopeErrorMessage(Map<String, dynamic> json) {
  for (final key in const [
    'error',
    'err',
    'msg',
    'message',
    'errmsg',
    'error_message',
    'error_msg',
    'err_msg',
  ]) {
    final text = asString(json[key]);
    if (text != null) return text;
  }
  for (final key in const [
    'err_code',
    'error_code',
    'errcode',
    'errorCode',
    'errCode',
    'status',
  ]) {
    final value = asString(json[key]);
    if (value != null) return '服务返回异常（$value）';
  }
  return null;
}

String? _firstString(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final text = asString(json[key]);
    if (text != null) return text;
  }
  return null;
}

Object? _firstValue(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final value = json[key];
    if (value == null || value is Map || value is List) continue;
    if (asString(value) != null) return value;
  }
  return null;
}

bool _looksLikeJsonObject(String text) {
  final trimmed = text.trim();
  return trimmed.length > 2 && trimmed.startsWith('{') && trimmed.endsWith('}');
}

const List<String> _nestedItemKeys = <String>[
  'song',
  'audio',
  'music',
  'song_info',
  'songInfo',
  'video',
  'video_info',
  'videoInfo',
  'album',
  'base',
  'info',
  'content',
  'data',
  'extra',
  'ext',
];

/// 把一条原始记录拆成「嵌套对象 → 内嵌 JSON → 原始字段」多层，逐层兜底取字段。
List<Map<String, dynamic>> _layersOf(Map<String, dynamic> raw) {
  final layers = <Map<String, dynamic>>[];
  void addEmbedded(Object? value) {
    if (value is Map) {
      final map = asMap(value);
      if (map.isNotEmpty) layers.add(map);
    } else if (value is String) {
      if (!_looksLikeJsonObject(value)) return;
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) {
          final map = asMap(decoded);
          if (map.isNotEmpty) layers.add(map);
        }
      } catch (_) {
        // 非 JSON 文本按普通消息内容处理。
      }
    }
  }

  for (final key in _nestedItemKeys) {
    addEmbedded(raw[key]);
  }
  layers.add(raw);
  return layers;
}

class _Layered {
  const _Layered(this.layers);

  final List<Map<String, dynamic>> layers;

  String? firstString(List<String> keys) {
    for (final layer in layers) {
      final text = _firstString(layer, keys);
      if (text != null) return text;
    }
    return null;
  }

  int? firstInt(List<String> keys) {
    for (final layer in layers) {
      final value = _firstValue(layer, keys);
      if (value != null) {
        final parsed = asInt(value);
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  Object? firstValue(List<String> keys) {
    for (final layer in layers) {
      final value = _firstValue(layer, keys);
      if (value != null) return value;
    }
    return null;
  }

  /// 人类可读文本：跳过形如 JSON 的内嵌内容串。
  String? firstHumanText(List<String> keys) {
    for (final layer in layers) {
      for (final key in keys) {
        final text = asString(layer[key]);
        if (text == null || _looksLikeJsonObject(text)) continue;
        return text;
      }
    }
    return null;
  }
}

double? _asDouble(Object? value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString().trim());
}

DateTime? _dateTimeFromEpoch(num value) {
  if (!value.isFinite || value <= 0) return null;
  var whole = value.toInt();
  // 16 位微秒 → 毫秒；>= 1e11 视为毫秒，否则按秒处理。
  if (whole >= 100000000000000) whole = whole ~/ 1000;
  final ms = whole >= 100000000000 ? whole : whole * 1000;
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

/// 容错解析时间戳：支持秒/毫秒/微秒数字与字符串、ISO/日期时间字符串。
DateTime? parseFlexibleDateTime(Object? raw) {
  if (raw == null) return null;
  if (raw is DateTime) return raw;
  if (raw is num) return _dateTimeFromEpoch(raw);
  final text = raw.toString().trim();
  if (text.isEmpty) return null;
  final numeric = num.tryParse(text);
  if (numeric != null) return _dateTimeFromEpoch(numeric);
  return DateTime.tryParse(text);
}

Duration? _parseDuration(_Layered layered) {
  final msValue = layered.firstValue(const [
    'timelength',
    'timeLength',
    'duration_ms',
    'durationMs',
    'durationMilliseconds',
  ]);
  final ms = asInt(msValue);
  if (ms != null && ms > 0) return Duration(milliseconds: ms);

  final altMs = asInt(layered.firstValue(const ['timelen']));
  if (altMs != null && altMs > 0) return Duration(milliseconds: altMs);

  final seconds = _asDouble(
    layered.firstValue(const [
      'time_length',
      'timeLength',
      'duration',
      'duration_s',
      'durationSeconds',
    ]),
  );
  if (seconds != null && seconds > 0) {
    return Duration(milliseconds: (seconds * 1000).round());
  }
  return null;
}

List<Map<String, dynamic>> _mapsFromList(Iterable<Object?> list) {
  final out = <Map<String, dynamic>>[];
  for (final entry in list) {
    if (entry is Map) {
      final map = asMap(entry);
      if (map.isNotEmpty) out.add(map);
    }
  }
  return out;
}

/// 在根对象 / `data` / 嵌套 `data` 中按候选 key 找第一个对象列表。
List<Map<String, dynamic>> findObjectList(
  Map<String, dynamic> root, {
  required List<String> keys,
}) {
  final queue = <Object?>[root];
  final visited = <Object>[];
  while (queue.isNotEmpty) {
    final node = queue.removeAt(0);
    if (node == null) continue;
    if (node is Map) {
      if (visited.any((item) => identical(item, node))) continue;
      visited.add(node);
    } else if (node is List) {
      if (visited.any((item) => identical(item, node))) continue;
      visited.add(node);
    } else {
      continue;
    }

    if (node is List) {
      final maps = _mapsFromList(node);
      if (maps.isNotEmpty) return maps;
      continue;
    }

    final map = asMap(node);
    for (final key in keys) {
      if (!map.containsKey(key)) continue;
      final value = map[key];
      if (value is List) {
        // 命中显式列表字段即视为结果（空列表代表确实没有数据）。
        return _mapsFromList(value);
      }
      if (value is Map) {
        // 仅把「纯数字键」的映射当作对象列表（如 {"0": {...}, "1": {...}}）；
        // 普通对象（如 data 元数据）继续向下钻取，避免把元数据误当条目。
        final nested = asMap(value);
        final numericKeys =
            nested.isNotEmpty &&
            nested.keys.every((entry) => int.tryParse(entry) != null);
        if (numericKeys) return _mapsFromList(nested.values.toList());
      }
    }
    for (final key in const ['data', 'result', 'response', 'info']) {
      final child = map[key];
      if (child is Map || child is List) queue.add(child);
    }
  }
  return const <Map<String, dynamic>>[];
}

/// 关注歌手的新歌消息/动态条目。
class FollowMessageItem {
  const FollowMessageItem({
    this.id,
    this.title,
    this.text,
    this.songName,
    this.artistName,
    this.coverUrl,
    this.hash = '',
    this.songId,
    this.mixSongId,
    this.albumAudioId,
    this.albumId,
    this.albumName,
    this.duration,
    this.time,
  });

  final String? id;

  /// 消息标题（非歌曲名部分，如「直播预告」）。
  final String? title;

  /// 消息正文（非歌曲名部分）。
  final String? text;
  final String? songName;
  final String? artistName;
  final String? coverUrl;
  final String hash;
  final String? songId;
  final String? mixSongId;
  final String? albumAudioId;
  final String? albumId;
  final String? albumName;
  final Duration? duration;
  final DateTime? time;

  String get displayTitle {
    final name = songName;
    if (name != null && name.isNotEmpty) return name;
    final heading = title;
    if (heading != null && heading.isNotEmpty) return heading;
    final body = text;
    if (body != null && body.isNotEmpty) return body;
    return '新歌消息';
  }

  /// 已有歌曲名时，消息正文作为补充摘要展示。
  String? get summary {
    final body = text;
    if (body == null || body.isEmpty) return null;
    if (body == displayTitle) return null;
    return body;
  }

  bool get canPlay {
    if (hash.isEmpty) return false;
    final name = songName ?? title ?? text;
    return name != null && name.isNotEmpty;
  }

  /// 可映射为可播放歌曲时返回 [Song]；缺少 hash 或标题时返回 null。
  Song? toSong() {
    if (!canPlay) return null;
    final songTitle = songName ?? title ?? text!;
    final artist = (artistName != null && artistName!.isNotEmpty)
        ? artistName!
        : '未知歌手';
    return Song(
      id: mixSongId ?? albumAudioId ?? songId ?? hash,
      title: songTitle,
      rawTitle: songTitle,
      artist: artist,
      hash: hash,
      albumId: albumId,
      albumAudioId: albumAudioId ?? mixSongId ?? songId,
      albumName: albumName,
      coverUrl: coverUrl,
      duration: duration,
    );
  }

  static FollowMessageItem fromJson(Map<String, dynamic> raw) {
    final layered = _Layered(_layersOf(raw));
    final hash =
        layered.firstString(const [
          'hash',
          'FileHash',
          'filehash',
          'file_hash',
          'hash_320',
          'hash_flac',
        ]) ??
        '';
    final songName = layered.firstHumanText(const [
      'songname',
      'song_name',
      'SongName',
      'audio_name',
      'music_name',
      'OriSongName',
      'ori_song_name',
      'filename',
      'file_name',
      'name',
    ]);
    final title = layered.firstHumanText(const [
      'title',
      'msg_title',
      'msgTitle',
      'subject',
      'heading',
    ]);
    final text = layered.firstHumanText(const [
      'msg',
      'content',
      'text',
      'message',
      'msg_content',
      'summary',
      'desc',
      'description',
    ]);
    final artistName = layered.firstHumanText(const [
      'author_name',
      'authorName',
      'singername',
      'singer_name',
      'SingerName',
      'artist_name',
      'artistName',
      'author',
      'singer',
    ]);
    final cover = layered.firstString(const [
      'cover',
      'cover_url',
      'coverUrl',
      'sizable_cover',
      'sizableCover',
      'album_sizable_cover',
      'album_cover',
      'albumCover',
      'pic',
      'img',
      'image',
      'Image',
      'avatar',
      'photo',
      'thumb',
      'thumbnail',
    ]);
    final time = parseFlexibleDateTime(
      layered.firstValue(const [
        'time',
        'send_time',
        'sendtime',
        'msg_time',
        'msgtime',
        'add_time',
        'addtime',
        'create_time',
        'createtime',
        'timestamp',
        'date',
      ]),
    );

    return FollowMessageItem(
      id: layered.firstString(const [
        'id',
        'msgid',
        'msg_id',
        'message_id',
        'messageid',
      ]),
      title: title,
      text: text,
      songName: songName,
      artistName: artistName,
      coverUrl: normalizeImageUrl(cover),
      hash: hash,
      songId: layered.firstString(const [
        'songid',
        'song_id',
        'SongID',
        'fileid',
        'file_id',
      ]),
      mixSongId: layered.firstString(const [
        'mixsongid',
        'mix_song_id',
        'MixSongID',
      ]),
      albumAudioId: layered.firstString(const [
        'album_audio_id',
        'albumAudioId',
        'audio_id',
        'audioid',
        'audioId',
      ]),
      albumId: layered.firstString(const ['album_id', 'albumId', 'AlbumID']),
      albumName: layered.firstString(const [
        'album_name',
        'albumName',
        'AlbumName',
      ]),
      duration: _parseDuration(layered),
      time: time,
    );
  }
}

class FollowMessageResult {
  const FollowMessageResult({
    required this.isSuccess,
    this.items = const <FollowMessageItem>[],
    this.errorMessage,
  });

  final bool isSuccess;
  final List<FollowMessageItem> items;
  final String? errorMessage;
}

/// 解析 `/user/follow/message` 原始响应；失败信封与空列表严格区分。
FollowMessageResult parseFollowMessageResponse(Map<String, dynamic> json) {
  if (!isSuccessEnvelope(json)) {
    return FollowMessageResult(
      isSuccess: false,
      errorMessage: envelopeErrorMessage(json),
    );
  }
  final rawItems = findObjectList(
    json,
    keys: const [
      'messages',
      'msgs',
      'message_list',
      'messageList',
      'list',
      'info',
      'items',
      'records',
      'rows',
      'songs',
      'audios',
      'data',
    ],
  );
  final items = rawItems
      .map(FollowMessageItem.fromJson)
      .toList(growable: false);
  return FollowMessageResult(isSuccess: true, items: items);
}

/// 收藏/喜欢的视频条目。
class UserVideoItem {
  const UserVideoItem({
    this.id,
    this.hash = '',
    required this.title,
    this.author,
    this.coverUrl,
    this.duration,
    this.time,
    this.playCount,
  });

  final String? id;
  final String hash;
  final String title;
  final String? author;
  final String? coverUrl;
  final Duration? duration;

  /// 收藏/点赞时间（接口返回时可用，用于结合校时展示相对时间）。
  final DateTime? time;
  final int? playCount;

  bool get canOpen => hash.trim().isNotEmpty;

  static UserVideoItem fromJson(Map<String, dynamic> raw) {
    final layered = _Layered(_layersOf(raw));
    final hash =
        layered.firstString(const [
          'hash',
          'video_hash',
          'videoHash',
          'file_hash',
          'fileHash',
          'filehash',
          'FileHash',
          'hash_320',
        ]) ??
        '';
    final title =
        layered.firstHumanText(const [
          'title',
          'video_name',
          'videoName',
          'video_title',
          'videoTitle',
          'name',
          'filename',
          'file_name',
          'desc',
          'description',
        ]) ??
        '';
    final author = layered.firstHumanText(const [
      'author_name',
      'authorName',
      'nickname',
      'nickName',
      'username',
      'user_name',
      'userName',
      'singer_name',
      'singername',
      'author',
      'uploader',
      'creator',
      'publish_user_name',
      'publishUserName',
    ]);
    final cover = layered.firstString(const [
      'cover',
      'cover_url',
      'coverUrl',
      'sizable_cover',
      'sizableCover',
      'img',
      'image',
      'pic',
      'video_cover',
      'videoCover',
      'thumbnail',
      'thumb',
      'poster',
      'photo',
    ]);
    final time = parseFlexibleDateTime(
      layered.firstValue(const [
        'collect_time',
        'collectTime',
        'collecttime',
        'add_time',
        'addtime',
        'create_time',
        'createtime',
        'publish_time',
        'publishTime',
        'time',
        'timestamp',
      ]),
    );

    return UserVideoItem(
      id: layered.firstString(const [
        'id',
        'video_id',
        'videoId',
        'fileid',
        'file_id',
        'mixvideo_id',
        'mixVideoId',
        'mix_video_id',
      ]),
      hash: hash,
      title: title.isNotEmpty ? title : '未命名视频',
      author: author,
      coverUrl: normalizeImageUrl(cover),
      duration: _parseDuration(layered),
      time: time,
      playCount: layered.firstInt(const [
        'play_count',
        'playCount',
        'play_num',
        'playnum',
        'view_count',
        'viewCount',
      ]),
    );
  }
}

class VideoListResult {
  const VideoListResult({
    required this.isSuccess,
    this.items = const <UserVideoItem>[],
    this.hasMore = false,
    this.total,
    this.errorMessage,
  });

  final bool isSuccess;
  final List<UserVideoItem> items;
  final bool hasMore;
  final int? total;
  final String? errorMessage;
}

Iterable<Map<String, dynamic>> _metaMaps(Map<String, dynamic> root) sync* {
  yield root;
  final data = root['data'];
  if (data is Map) {
    final map = asMap(data);
    yield map;
    final nested = map['data'];
    if (nested is Map) yield asMap(nested);
  }
}

bool? _explicitHasMore(Map<String, dynamic> root) {
  bool? read(Map<String, dynamic> map) {
    for (final key in const [
      'has_more',
      'hasMore',
      'has_next',
      'hasNext',
      'hasnext',
      'hasmore',
      'more',
    ]) {
      final value = map[key];
      if (value == null || value.toString().trim().isEmpty) continue;
      final parsed = asBool(value);
      if (parsed != null) return parsed;
    }
    for (final key in const ['is_end', 'isEnd', 'isend', 'finished']) {
      final value = map[key];
      if (value == null || value.toString().trim().isEmpty) continue;
      final parsed = asBool(value);
      if (parsed != null) return !parsed;
    }
    return null;
  }

  final data = root['data'];
  if (data is Map) {
    final map = asMap(data);
    final direct = read(map);
    if (direct != null) return direct;
    final nested = map['data'];
    if (nested is Map) {
      final nestedResult = read(asMap(nested));
      if (nestedResult != null) return nestedResult;
    }
  }
  return read(root);
}

int? _extractTotal(Map<String, dynamic> root) {
  for (final map in _metaMaps(root)) {
    for (final key in const [
      'total',
      'total_count',
      'totalCount',
      'total_num',
      'totalNum',
      'totle',
    ]) {
      final value = asInt(map[key]);
      if (value != null && value >= 0) return value;
    }
  }
  return null;
}

const List<String> _videoListKeys = <String>[
  'info',
  'list',
  'items',
  'videos',
  'video_list',
  'videoList',
  'records',
  'rows',
  'data',
];

/// 解析收藏视频分页响应（`/user/video/collect`）。
VideoListResult parseVideoCollectResponse(
  Map<String, dynamic> json, {
  required int page,
  required int pageSize,
}) {
  if (!isSuccessEnvelope(json)) {
    return VideoListResult(
      isSuccess: false,
      errorMessage: envelopeErrorMessage(json),
    );
  }
  final items = findObjectList(
    json,
    keys: _videoListKeys,
  ).map(UserVideoItem.fromJson).toList(growable: false);
  final total = _extractTotal(json);
  final explicit = _explicitHasMore(json);
  final safePage = page < 1 ? 1 : page;
  final safeSize = pageSize < 1 ? 1 : pageSize;
  final hasMore =
      explicit ??
      (total != null ? safePage * safeSize < total : items.length >= safeSize);
  return VideoListResult(
    isSuccess: true,
    items: items,
    hasMore: hasMore,
    total: total,
  );
}

/// 解析喜欢视频响应（`/user/video/love`）：接口只接受 pageSize，单页返回。
VideoListResult parseVideoLoveResponse(
  Map<String, dynamic> json, {
  int pageSize = 30,
}) {
  if (!isSuccessEnvelope(json)) {
    return VideoListResult(
      isSuccess: false,
      errorMessage: envelopeErrorMessage(json),
    );
  }
  final items = findObjectList(
    json,
    keys: _videoListKeys,
  ).map(UserVideoItem.fromJson).toList(growable: false);
  final total = _extractTotal(json);
  final explicit = _explicitHasMore(json);
  final hasMore = explicit ?? (total != null ? items.length < total : false);
  return VideoListResult(
    isSuccess: true,
    items: items,
    hasMore: hasMore,
    total: total,
  );
}

const List<String> _videoUrlKeys = <String>[
  'url',
  'play_url',
  'playUrl',
  'playurl',
  'video_url',
  'videoUrl',
  'src',
  'backup_url',
  'backupUrl',
  'file_url',
  'fileUrl',
  'mp4_url',
  'mp4Url',
  'path',
];

String? _normalizeHttpUrl(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return null;
  if (text.startsWith('//')) text = 'https:$text';
  final uri = Uri.tryParse(text);
  if (uri == null) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  if (uri.host.isEmpty) return null;
  return text;
}

String? _urlFromNode(Object? node, {required int depth}) {
  if (node == null || depth > 6) return null;
  if (node is String) return _normalizeHttpUrl(node);
  if (node is Map) {
    final map = asMap(node);
    for (final key in _videoUrlKeys) {
      final value = map[key];
      if (value == null) continue;
      final url = _urlFromNode(value, depth: depth + 1);
      if (url != null) return url;
    }
    for (final key in const ['data', 'result', 'info', 'urls', 'list']) {
      final value = map[key];
      if (value == null) continue;
      final url = _urlFromNode(value, depth: depth + 1);
      if (url != null) return url;
    }
    return null;
  }
  if (node is List) {
    for (final entry in node) {
      final url = _urlFromNode(entry, depth: depth + 1);
      if (url != null) return url;
    }
  }
  return null;
}

/// 解析 `/video/url` 响应中的可打开地址；失败信封或缺失地址返回 null。
String? parseVideoUrlResponse(Map<String, dynamic> json) {
  if (!isSuccessEnvelope(json)) return null;
  return _urlFromNode(json, depth: 0);
}

int? _countFromNode(Object? node, {required int depth}) {
  if (node == null || depth > 2) return null;
  if (node is num) {
    final value = node.toInt();
    return value >= 0 ? value : null;
  }
  if (node is String) {
    final value = int.tryParse(node.trim());
    return (value != null && value >= 0) ? value : null;
  }
  if (node is Map) {
    final map = asMap(node);
    for (final key in const [
      'favorite_count',
      'favoriteCount',
      'collect_count',
      'collectCount',
      'total',
      'total_count',
      'totalCount',
      'total_num',
      'totalNum',
      'count',
      'num',
      'value',
      'sum',
    ]) {
      final value = asInt(map[key]);
      if (value != null && value >= 0) return value;
    }
    var sum = 0;
    var found = false;
    for (final value in map.values) {
      final n = asInt(value);
      if (n != null && n >= 0) {
        sum += n;
        found = true;
      }
    }
    if (found) return sum;
    for (final value in map.values) {
      final nested = _countFromNode(value, depth: depth + 1);
      if (nested != null) return nested;
    }
    return null;
  }
  if (node is List) {
    // 空列表不代表数量为 0（可能是接口未返回/不适用），返回 null 避免误显示。
    if (node.isEmpty) return null;
    var sum = 0;
    var found = false;
    for (final entry in node) {
      final n = _countFromNode(entry, depth: depth + 1);
      if (n != null) {
        sum += n;
        found = true;
      }
    }
    return found ? sum : null;
  }
  return null;
}

/// 解析 `/favorite/count` 响应中的数量；失败信封或无法解析返回 null。
///
/// 说明：该接口的 `mixsongids` 必填非空，语义是「按歌曲 id 取收藏数」，
/// 不能无参当作当前用户的收藏总数；`data: []` 返回 null（而非 0）。
/// 当前 UI 的「收藏」总数使用 `auth.likedCount`，本解析仅保留按歌曲计数能力。
int? parseFavoriteCountResponse(Map<String, dynamic> json) {
  if (!isSuccessEnvelope(json)) return null;
  final fromData = _countFromNode(json['data'], depth: 0);
  if (fromData != null) return fromData;
  for (final key in const [
    'favorite_count',
    'favoriteCount',
    'collect_count',
    'collectCount',
    'total',
    'total_count',
    'totalCount',
    'total_num',
    'totalNum',
    'count',
  ]) {
    final value = asInt(json[key]);
    if (value != null && value >= 0) return value;
  }
  return null;
}

/// 基于（已校时的）当前时间展示相对时间；超过 7 天回落日期。
String formatRelativeTime(DateTime? time, {required DateTime now}) {
  if (time == null) return '';
  final diff = now.difference(time);
  if (diff.isNegative) {
    if (diff.inSeconds > -60) return '刚刚';
    return _formatDate(time, now);
  }
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 2) return '昨天';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  return _formatDate(time, now);
}

String _formatDate(DateTime time, DateTime now) {
  final month = time.month.toString().padLeft(2, '0');
  final day = time.day.toString().padLeft(2, '0');
  if (time.year == now.year) return '$month-$day';
  return '${time.year}-$month-$day';
}
