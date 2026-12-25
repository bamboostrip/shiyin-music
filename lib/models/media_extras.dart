/// 媒体目录（视频 / 长音频 / IP / 场景 / 主题）Raw 接口的容错解析模型。
///
/// 对应接口在 `MusicApi` 中均为 Raw 透传：
/// - 传输层会把 `{status, data}` 里结构化的 data 解包成根（Map 原样、List
///   由 `_asRawMap` 重新包成 `{'data': raw}`），因此同一接口可能以「已解包
///   Map」「裸信封 Map」「`{'data': List}`」三种形态到达解析器；
/// - 失败时可能返回原始失败信封（含 `status` / `err_code` / `error` 等）而
///   不抛异常：先按与 `MusicApi._ensureWriteSuccess` 相同的口径区分「失败」
///   与「空数据」，失败时返回 `failed` 结果让 UI 展示失败重试；
/// - 上游字段命名（snake_case / camelCase）与容器层级（`data.info` /
///   `data.list` / 二维数组 / 卡片内嵌列表）不统一，统一做多候选 key 与
///   递归收集兜底；字段级解析失败返回空值 / 空列表，不向上抛异常。
library;

import 'model_parsing.dart';
import 'song.dart';

// ============================================================================
// 信封校验 / 通用解析结果
// ============================================================================

/// 错误码字段候选（与 `MusicApi._rawErrorCode` 一致，`err_code` 优先）。
const List<String> mediaErrorCodeKeys = [
  'err_code',
  'error_code',
  'errcode',
  'errorCode',
  'errCode',
];

const List<String> _errorMessageKeys = [
  'error',
  'err',
  'msg',
  'message',
  'errmsg',
  'error_message',
  'error_msg',
];

/// 透传读接口成功信封判定（与 `MusicApi._ensureWriteSuccess` 同口径）：
/// `status` 为 1/200 或缺省，且 `err_code` / `error_code` / `errcode` /
/// `errorCode` / `errCode` 错误码为 0 或缺省。
bool isMediaEnvelopeSuccess(Map<String, dynamic> json) {
  final rawStatus = json['status'];
  final hasStatus = rawStatus != null && rawStatus.toString().trim().isNotEmpty;
  if (hasStatus) {
    final status = asInt(rawStatus);
    if (status != 1 && status != 200) return false;
  }
  for (final key in mediaErrorCodeKeys) {
    final raw = json[key];
    if (raw == null || raw.toString().trim().isEmpty) continue;
    final code = asInt(raw);
    if (code == null || code != 0) return false;
  }
  return true;
}

/// 从失败信封提取可读错误文案；无可用文案时回退错误码 / 状态码。
String? mediaEnvelopeError(Map<String, dynamic> json) {
  for (final key in _errorMessageKeys) {
    final value = json[key];
    if (value == null || value is List || value is Map) continue;
    final text = asString(value);
    if (text != null) return text;
  }
  for (final key in mediaErrorCodeKeys) {
    final text = asString(json[key]);
    if (text != null && text != '0') return text;
  }
  if (isMediaEnvelopeSuccess(json)) return null;
  final status = asString(json['status']);
  return status == null ? null : '状态码 $status';
}

/// 解析结果：`failed` 仅在失败信封或解析异常时为 true；成功但无数据时
/// `data` 为空集合（或 null），供 UI 区分「失败重试」与「空态 / 隐藏」。
class MediaParseResult<T> {
  const MediaParseResult({this.data, this.failed = false, this.error});

  const MediaParseResult.failure(this.error)
      : data = null,
        failed = true;

  final T? data;
  final bool failed;
  final String? error;
}

// ============================================================================
// 通用取值 / 递归收集工具
// ============================================================================

Object? _firstValue(Map<String, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final value = map[key];
    if (value == null) continue;
    if (value is String && value.trim().isEmpty) continue;
    if (value is List && value.isEmpty) continue;
    if (value is Map && value.isEmpty) continue;
    return value;
  }
  return null;
}

String? _pickString(Map<String, dynamic> map, List<String> keys) =>
    asString(_firstValue(map, keys));

/// 有效 ID：空串 / 0 / 负数一律视为缺失。
String? _pickId(Map<String, dynamic> map, List<String> keys) {
  final value = _firstValue(map, keys);
  if (value == null || value is Map || value is List) return null;
  final text = asString(value);
  if (text == null) return null;
  final numeric = int.tryParse(text);
  if (numeric != null && numeric <= 0) return null;
  return text;
}

int? _pickInt(Map<String, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final parsed = asInt(map[key]);
    if (parsed != null) return parsed;
  }
  return null;
}

bool? _pickBool(Map<String, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final parsed = asBool(map[key]);
    if (parsed != null) return parsed;
  }
  return null;
}

double? _num(Object? value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString().trim());
}

Duration? _pickDurationMs(Map<String, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final ms = _num(map[key]);
    if (ms != null && ms > 0) return Duration(milliseconds: ms.round());
  }
  return null;
}

Duration? _pickDurationSec(Map<String, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final sec = _num(map[key]);
    if (sec != null && sec > 0) {
      return Duration(milliseconds: (sec * 1000).round());
    }
  }
  return null;
}

/// 时长容错：先精确毫秒 / 秒字段，再对裸 `duration` 做启发式
/// （≥3600 视为毫秒，否则视为秒）。
Duration? _pickLooseDuration(
  Map<String, dynamic> map, {
  required List<String> msKeys,
  required List<String> secKeys,
  List<String> looseKeys = const [],
}) {
  final ms = _pickDurationMs(map, msKeys);
  if (ms != null) return ms;
  final sec = _pickDurationSec(map, secKeys);
  if (sec != null) return sec;
  for (final key in looseKeys) {
    final value = _num(map[key]);
    if (value == null || value <= 0) continue;
    return value >= 3600
        ? Duration(milliseconds: value.round())
        : Duration(seconds: value.round());
  }
  return null;
}

String? _imageUrl(Object? value) {
  if (value == null) return null;
  if (value is String) return normalizeImageUrl(asString(value));
  if (value is List) {
    for (final item in value) {
      final url = _imageUrl(item);
      if (url != null) return url;
    }
    return null;
  }
  if (value is Map) {
    final map = asMap(value);
    return _imageUrl(
      _firstValue(map, const [
        'url',
        'imgurl',
        'img_url',
        'imgUrl',
        'cover',
        'pic',
        'image',
        'src',
      ]),
    );
  }
  return null;
}

String? _pickImage(Map<String, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final url = _imageUrl(map[key]);
    if (url != null) return url;
  }
  return null;
}

String? _personText(Object? value) {
  if (value == null) return null;
  if (value is String) return asString(value);
  if (value is List) {
    final parts = <String>[];
    for (final item in value) {
      final text = _personText(item);
      if (text != null && !parts.contains(text)) parts.add(text);
    }
    return parts.isEmpty ? null : parts.join(' / ');
  }
  if (value is Map) {
    final map = asMap(value);
    return _pickString(map, const [
      'name',
      'author_name',
      'authorName',
      'singername',
      'singer_name',
      'nickname',
      'title',
    ]);
  }
  return asString(value);
}

String? _pickPerson(
  Map<String, dynamic> map,
  List<String> keys, {
  List<String> listKeys = const [],
}) {
  final direct = _pickString(map, keys);
  if (direct != null) return direct;
  for (final key in listKeys) {
    final text = _personText(map[key]);
    if (text != null) return text;
  }
  return null;
}

Map<String, dynamic> _mergeNested(
  Map<String, dynamic> map,
  List<String> nestedKeys,
) {
  final merged = <String, dynamic>{};
  void addAll(Map<String, dynamic> source) {
    for (final entry in source.entries) {
      if (entry.value != null) merged[entry.key] = entry.value;
    }
  }

  for (final key in nestedKeys) {
    final box = map[key];
    if (box is Map) addAll(asMap(box));
  }
  addAll(map);
  return merged;
}

List<String> _tagList(Object? value) {
  final out = <String>[];
  void add(Object? node) {
    if (node == null) return;
    if (node is String) {
      final text = asString(node);
      if (text == null) return;
      for (final part in text.split(RegExp(r'[、,，/|]'))) {
        final piece = part.trim();
        if (piece.isNotEmpty && !out.contains(piece)) out.add(piece);
      }
      return;
    }
    if (node is List) {
      for (final item in node) {
        add(item);
      }
      return;
    }
    if (node is Map) {
      final map = asMap(node);
      final text = _pickString(map, const [
        'name',
        'tag_name',
        'tagName',
        'title',
        'label',
        'text',
      ]);
      if (text != null && !out.contains(text)) out.add(text);
      return;
    }
    final text = asString(node);
    if (text != null && !out.contains(text)) out.add(text);
  }

  add(value);
  return out;
}

List<T> _dedupeBy<T>(Iterable<T> items, String? Function(T item) keyOf) {
  final out = <T>[];
  final seen = <String>{};
  for (final item in items) {
    final key = keyOf(item);
    if (key != null && !seen.add(key)) continue;
    out.add(item);
  }
  return out;
}

String? _normKey(String key) =>
    key.toLowerCase().replaceAll('_', '').replaceAll('-', '');

/// 递归收集响应里所有满足 [accept] 的对象。
///
/// 上游容器层级不统一（`data.info` / `data.list` / 卡片内嵌 `album_list` /
/// 二维数组等），这里从 `data` 载荷（缺失时根对象）出发深度优先遍历所有
/// Map/List 节点，凡满足 [accept] 的 Map 即视为一个条目；默认不再下钻已命中
/// 的条目，避免把条目内部的子对象（如 `album_info` / `audio_info`）误当条目。
List<Map<String, dynamic>> collectMediaItemMaps(
  Map<String, dynamic> json, {
  required bool Function(Map<String, dynamic> map) accept,
  bool descendIntoAccepted = false,
  int maxDepth = 8,
}) {
  final out = <Map<String, dynamic>>[];
  final visited = <Map<String, dynamic>>{};

  void walk(Object? node, int depth) {
    if (node == null || depth > maxDepth) return;
    if (node is List) {
      for (final item in node) {
        walk(item, depth + 1);
      }
      return;
    }
    if (node is! Map) return;
    final map = asMap(node);
    if (map.isEmpty || !visited.add(map)) return;
    if (accept(map)) {
      out.add(map);
      if (!descendIntoAccepted) return;
    }
    for (final value in map.values) {
      if (value is Map || value is List) walk(value, depth + 1);
    }
  }

  final data = json['data'];
  if (data is Map || data is List) {
    walk(data, 0);
    if (out.isEmpty) walk(json, 0);
  } else {
    walk(json, 0);
  }
  return out;
}

/// 从响应提取分页总数（缺失返回 null）。
///
/// 刻意不读取 `count`（部分接口它是当页条数），只认明确的总数字段；
/// 缺失时由调用方按「本页条数是否达到 pageSize」推断是否还有下一页。
int? mediaResponseTotal(Map<String, dynamic> json) {
  const keys = [
    'total',
    'total_count',
    'totalCount',
    'total_num',
    'totalnum',
    'total_size',
    'totalSize',
    'record_count',
    'recordCount',
    'nums',
    'song_count',
    'songCount',
    'audio_count',
    'audioCount',
    'album_count',
  ];
  int? findIn(Object? node, int depth) {
    if (node == null || depth > 3) return null;
    if (node is! Map) return null;
    final map = asMap(node);
    for (final key in keys) {
      final value = asInt(map[key]);
      if (value != null && value >= 0) return value;
    }
    for (final key in const [
      'data',
      'paging',
      'page_info',
      'pageInfo',
      'info',
      'pageinfo',
    ]) {
      final nested = map[key];
      if (nested is Map) {
        final found = findIn(nested, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  final data = json['data'];
  final fromData = data is Map ? findIn(data, 0) : null;
  return fromData ?? findIn(json, 0);
}

const Set<String> _idMetaKeys = {
  'status',
  'err_code',
  'error_code',
  'errcode',
  'errorcode',
  'error',
  'err',
  'msg',
  'message',
  'errmsg',
  'error_message',
  'error_msg',
  'total',
  'count',
  'page',
  'pagesize',
  'page_size',
  'timestamp',
  'clienttime',
  'userid',
};

const List<String> _idContainerKeys = [
  'song_ids',
  'songIds',
  'songid_list',
  'songidlist',
  'songIdList',
  'song_id_list',
  'songlist',
  'song_list',
  'songList',
  'songs',
  'ids',
  'id_list',
  'idList',
  'list',
  'info',
  'data',
  'tracks',
  'track_list',
  'trackList',
];

/// 从响应中提取纯数字 ID 列表（主题歌单曲目 `/theme/playlist/track` 可能
/// 返回歌曲 id 数组或 id 字符串）。只收集正整数 id，忽略信封元数据。
List<String> extractMediaIds(Map<String, dynamic> json) {
  final out = <String>[];
  final seen = <String>{};

  void addScalar(Object? value) {
    if (value == null || value is Map || value is List) return;
    final text = asString(value);
    if (text == null) return;
    final numeric = int.tryParse(text);
    if (numeric == null || numeric <= 0) return;
    if (seen.add(text)) out.add(text);
  }

  void collect(Object? node, int depth, {bool skipMeta = false}) {
    if (node == null || depth > 7) return;
    if (node is List) {
      for (final item in node) {
        collect(item, depth + 1, skipMeta: skipMeta);
      }
      return;
    }
    if (node is Map) {
      final map = asMap(node);
      final id = _pickId(map, const [
        'songid',
        'song_id',
        'songId',
        'audio_id',
        'audioId',
        'mixsongid',
        'mix_song_id',
        'album_audio_id',
        'albumAudioId',
        'id',
        'fileid',
        'hash',
      ]);
      if (id != null && int.tryParse(id) != null) {
        if (seen.add(id)) out.add(id);
        return;
      }
      for (final entry in map.entries) {
        if (skipMeta && _idMetaKeys.contains(entry.key.toString())) continue;
        final value = entry.value;
        if (value is Map || value is List) {
          collect(value, depth + 1, skipMeta: skipMeta);
        }
      }
      return;
    }
    addScalar(node);
  }

  bool collectFromContainers(Object? node, int depth) {
    if (node == null || depth > 5) return false;
    if (node is List) {
      collect(node, 0);
      return out.isNotEmpty;
    }
    if (node is! Map) return false;
    final map = asMap(node);
    for (final key in _idContainerKeys) {
      final value = map[key];
      if (value == null) continue;
      if (value is List) {
        collect(value, 0);
        if (out.isNotEmpty) return true;
      } else if (value is Map) {
        final before = out.length;
        collect(value, 0);
        if (out.length > before) return true;
      } else if (value is String) {
        for (final part in value.split(',')) {
          addScalar(part.trim());
        }
        if (out.isNotEmpty) return true;
      }
    }
    for (final value in map.values) {
      if (value is Map) {
        if (collectFromContainers(value, depth + 1)) return true;
      }
    }
    return false;
  }

  final data = json['data'];
  final payload = (data is Map || data is List) ? data : json;

  if (collectFromContainers(payload, 0)) return out;
  if (payload != json && collectFromContainers(json, 0)) return out;

  // 兜底：跳过信封元数据，收集载荷里的标量 id。
  if (payload is List) {
    collect(payload, 0);
  } else if (payload is Map) {
    collect(payload, 0, skipMeta: true);
  }
  return out;
}

/// 把若干元信息片段以「 · 」拼接，自动跳过空值。
String mediaMetaLine(Iterable<String?> parts) {
  final out = <String>[];
  for (final part in parts) {
    final text = part?.trim();
    if (text != null && text.isNotEmpty && !out.contains(text)) out.add(text);
  }
  return out.join(' · ');
}

// ============================================================================
// 视频（/video/detail、/video/url、/scene/video/list）
// ============================================================================

class MediaVideo {
  const MediaVideo({
    required this.id,
    this.hash = '',
    required this.title,
    this.coverUrl,
    this.author,
    this.duration,
    this.playCount,
    this.tag,
  });

  final String id;
  final String hash;
  final String title;
  final String? coverUrl;
  final String? author;
  final Duration? duration;
  final int? playCount;
  final String? tag;

  /// 是否携带可用来源（有 hash 可直接换地址，仅有 id 可先查详情换 hash）。
  bool get hasSource => hash.isNotEmpty || id.isNotEmpty;
}

/// 视频条目的稳定标识（外部打开防抖 key 共用）。
String mediaVideoKey(MediaVideo video) => video.hash.isNotEmpty
    ? 'hash:${video.hash}'
    : 'id:${video.id}|${video.title}';

const List<String> _videoIdKeys = [
  'video_id',
  'videoid',
  'videoId',
  'vid',
  'mv_id',
  'mvId',
];

const List<String> _videoHashKeys = [
  'video_hash',
  'videoHash',
  'mv_hash',
  'mvHash',
  'file_hash',
  'fileHash',
  'filehash',
  'hash',
];

const List<String> _videoTitleKeys = [
  'video_name',
  'videoName',
  'video_title',
  'videoTitle',
  'title',
  'name',
  'filename',
  'file_name',
  'songname',
  'song_name',
  'audio_name',
  'caption',
  'subject',
];

const List<String> _videoCoverKeys = [
  'cover',
  'cover_url',
  'coverUrl',
  'img',
  'imgurl',
  'img_url',
  'imgUrl',
  'scover',
  'pic',
  'picture',
  'video_cover',
  'videoCover',
  'video_img',
  'videoImg',
  'sizable_cover',
  'thumbnail',
  'thumb',
  'photo',
  'poster',
];

const List<String> _videoAuthorKeys = [
  'author',
  'author_name',
  'authorName',
  'singer',
  'singername',
  'singer_name',
  'SingerName',
  'nickname',
  'nick_name',
  'username',
  'user_name',
  'uploader',
  'creator',
];

const List<String> _videoHashBoxKeys = [
  'h264',
  'h265',
  'mkv',
  'video',
  'files',
  'file_list',
  'fileList',
  'video_files',
  'videoFiles',
  'resolutions',
  'quality',
];

const List<String> _videoBoxHashKeys = [
  'fhd_hash',
  'fhdHash',
  'hd_hash',
  'hdHash',
  'qhd_hash',
  'qhdHash',
  'sd_hash',
  'sdHash',
  'ld_hash',
  'ldHash',
  'hash',
];

/// 是否携带「视频专属」标识（video_id / video_name / 分辨率盒等）；
/// 用于在混合响应（如 ipZoneHome）里与普通歌曲（仅 hash）区分。
bool _hasVideoIdentity(Map<String, dynamic> map) {
  if (_pickId(map, _videoIdKeys) != null) return true;
  if (_pickString(map, const [
        'video_hash',
        'videoHash',
        'mv_hash',
        'mvHash',
        'video_name',
        'videoName',
        'video_title',
        'videoTitle',
      ]) !=
      null) {
    return true;
  }
  for (final key in _videoHashBoxKeys) {
    final box = map[key];
    if (box is! Map) continue;
    final boxMap = asMap(box);
    if (_pickString(boxMap, _videoBoxHashKeys) != null) return true;
    if (_pickString(boxMap, const ['url', 'play_url', 'playUrl']) != null) {
      return true;
    }
  }
  return false;
}

bool _looksLikeVideo(Map<String, dynamic> map) {
  if (_hasVideoIdentity(map)) return true;
  // 视频列表接口（sceneVideoList / ip resources videos）的条目也常只带 hash。
  return _pickString(map, const [
        'hash',
        'file_hash',
        'fileHash',
        'filehash',
      ]) !=
      null;
}

MediaVideo? _videoFromMap(Map<String, dynamic> raw) {
  final merged = _mergeNested(raw, const [
    'base',
    'video_info',
    'videoInfo',
    'mv_info',
    'mvInfo',
  ]);
  var hash = _pickString(merged, _videoHashKeys) ?? '';
  if (hash.isEmpty) {
    for (final key in _videoHashBoxKeys) {
      final box = raw[key];
      if (box is! Map) continue;
      final boxMap = asMap(box);
      final found = _pickString(boxMap, _videoBoxHashKeys);
      if (found != null) {
        hash = found;
        break;
      }
    }
  }
  final id = _pickId(merged, _videoIdKeys) ?? '';
  final title = _pickString(merged, _videoTitleKeys) ?? '';
  if (id.isEmpty && hash.isEmpty && title.isEmpty) return null;
  return MediaVideo(
    id: id.isNotEmpty ? id : hash,
    hash: hash,
    title: title.isNotEmpty ? title : '未命名视频',
    coverUrl: _pickImage(merged, _videoCoverKeys),
    author: _pickPerson(merged, _videoAuthorKeys, listKeys: const ['authors', 'singers']),
    duration: _pickLooseDuration(
      merged,
      msKeys: const [
        'timelen',
        'timelength',
        'timeLength',
        'duration_ms',
        'durationMs',
        'video_duration',
        'videoDuration',
      ],
      secKeys: const ['time_length', 'duration_sec', 'durationSec', 'Duration'],
      looseKeys: const ['duration'],
    ),
    playCount: _pickInt(merged, const [
      'play_count',
      'playCount',
      'playnum',
      'play_num',
      'play_times',
      'playTimes',
      'view_count',
      'viewCount',
      'listen_count',
      'listenCount',
      'hot',
      'heat',
    ]),
    tag: _pickString(merged, const [
      'tag',
      'tag_name',
      'tagName',
      'tag_title',
      'category',
      'category_name',
      'type_name',
      'label',
    ]),
  );
}

String? _videoDedupeKey(MediaVideo video) {
  if (video.hash.isNotEmpty) return 'h:${video.hash}';
  if (video.id.isNotEmpty) return 'i:${video.id}';
  final title = video.title.trim();
  if (title.isEmpty || title == '未命名视频') return null;
  return 't:$title';
}

MediaParseResult<List<MediaVideo>> parseMediaVideos(Map<String, dynamic> json) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<List<MediaVideo>>.failure(
        mediaEnvelopeError(json),
      );
    }
    final items = <MediaVideo>[];
    for (final map in collectMediaItemMaps(json, accept: _looksLikeVideo)) {
      final video = _videoFromMap(map);
      if (video != null) items.add(video);
    }
    return MediaParseResult(data: _dedupeBy(items, _videoDedupeKey));
  } catch (_) {
    return const MediaParseResult<List<MediaVideo>>.failure('数据解析失败');
  }
}

// ============================================================================
// 歌曲（长音频章节 / IP 音频 / 场景音乐 / 主题歌曲）
// ============================================================================

const List<String> _songExplicitTitleKeys = [
  'songname',
  'SongName',
  'song_name',
  'audio_name',
  'audioName',
  'filename',
  'FileName',
  'file_name',
  'song_title',
  'songTitle',
  'OriSongName',
  'ori_song_name',
  'oriSongName',
];

const List<String> _songHashKeys = [
  'hash',
  'hash_320',
  'hash_flac',
  'hash_128',
  'hash_high',
  'hash_ape',
  'FileHash',
  'file_hash',
  'fileHash',
  'filehash',
  'audio_hash',
  'audioHash',
];

const List<String> _songAlbumAudioIdKeys = [
  'album_audio_id',
  'albumAudioId',
  'MixSongID',
  'mixsongid',
  'mix_song_id',
  'mixSongId',
  'mixsong_id',
  'EMixSongID',
];

const List<String> _songFallbackIdKeys = [
  'audio_id',
  'audioId',
  'fileid',
  'file_id',
  'songid',
  'song_id',
  'SongId',
  'SongID',
  'id',
];

const List<String> _songAcceptIdKeys = [
  'album_audio_id',
  'albumAudioId',
  'MixSongID',
  'mixsongid',
  'mix_song_id',
  'mixSongId',
  'mixsong_id',
  'EMixSongID',
  'audio_id',
  'audioId',
  'fileid',
  'file_id',
  'songid',
  'song_id',
  'SongId',
];

const List<String> _songArtistKeys = [
  'SingerName',
  'singername',
  'singer_name',
  'singerName',
  'author_name',
  'authorName',
  'author',
  'singer',
  'artist',
  'artist_name',
  'anchor_name',
  'nickname',
  'uploader',
];

const List<String> _songCoverKeys = [
  'sizable_cover',
  'sizableCover',
  'cover',
  'cover_url',
  'coverUrl',
  'img',
  'imgurl',
  'img_url',
  'imgUrl',
  'Image',
  'image',
  'pic',
  'album_cover',
  'albumCover',
  'album_img',
  'albumImg',
  'thumb',
  'thumbnail',
];

bool _looksLikeSong(Map<String, dynamic> map) {
  if (_firstValue(map, _songExplicitTitleKeys) != null) return true;
  if (_pickString(map, _songHashKeys) != null) return true;
  if (_pickId(map, _songAcceptIdKeys) != null) return true;
  for (final key in const ['base', 'audio_info', 'audioInfo']) {
    final box = map[key];
    if (box is! Map) continue;
    final boxMap = asMap(box);
    if (_firstValue(boxMap, _songExplicitTitleKeys) != null) return true;
    if (_pickString(boxMap, _songHashKeys) != null) return true;
    if (_pickId(boxMap, _songAcceptIdKeys) != null) return true;
  }
  return false;
}

Map<String, dynamic> _artistSourceOf(
  Map<String, dynamic> merged,
  Map<String, dynamic> albumInfo,
  Map<String, dynamic> audioInfo,
  Map<String, dynamic> base,
) {
  final source = <String, dynamic>{};
  for (final box in [albumInfo, audioInfo, base, merged]) {
    for (final key in const [
      'singerinfo',
      'authors',
      'singers',
      'Singers',
      'singers_list',
      'author_list',
      'singer_list',
    ]) {
      if (!source.containsKey(key) && box[key] != null) {
        source[key] = box[key];
      }
    }
    if (box['author'] is Map) source['author'] = box['author'];
    if (box['singer'] is Map) source['singers'] = box['singer'];
    if (box['author_id'] != null && box['author_name'] != null) {
      source['author_id'] = box['author_id'];
      source['author_name'] = box['author_name'];
    }
    if (box['singerid'] != null && box['singername'] != null) {
      source['singerid'] = box['singerid'];
      source['singername'] = box['singername'];
    }
    if (box['singer_id'] != null && box['singer_name'] != null) {
      source['singer_id'] = box['singer_id'];
      source['singer_name'] = box['singer_name'];
    }
  }
  return source;
}

/// 把上游任意形态的歌曲对象容错映射为 [Song]。
///
/// 兼容扁平字段（`songname/author_name/hash`）与嵌套字段
/// （`base/audio_info/album_info`）；既无音源标识又无明确歌名时返回 null。
Song? mediaSongFromJson(Map<String, dynamic> json) {
  final albumInfo = asMap(json['album_info'] ?? json['albumInfo']);
  final audioInfo = asMap(json['audio_info'] ?? json['audioInfo']);
  final base = asMap(json['base']);
  final merged = <String, dynamic>{};
  for (final source in [albumInfo, audioInfo, base, json]) {
    for (final entry in source.entries) {
      if (entry.value != null) merged[entry.key] = entry.value;
    }
  }

  var hash = _pickString(merged, _songHashKeys) ?? '';
  if (hash.isEmpty) {
    final trans = asMap(merged['trans_param'] ?? merged['transParam']);
    hash = _pickString(trans, const ['hash', 'file_hash', 'fileHash']) ?? '';
  }

  final albumAudioId =
      _pickId(merged, _songAlbumAudioIdKeys) ??
      _pickId(base, _songAlbumAudioIdKeys) ??
      _pickId(audioInfo, _songAlbumAudioIdKeys);
  final fallbackId =
      _pickId(merged, _songFallbackIdKeys) ??
      _pickId(base, _songFallbackIdKeys) ??
      _pickId(audioInfo, _songFallbackIdKeys);

  final oriName = _pickString(merged, const [
    'OriSongName',
    'ori_song_name',
    'oriSongName',
  ]);
  final suffix = _pickString(merged, const ['Suffix', 'suffix']);
  final explicitTitle = oriName != null
      ? (suffix != null ? '$oriName $suffix' : oriName)
      : _pickString(merged, _songExplicitTitleKeys);
  final fallbackTitle = _pickString(merged, const [
    'name',
    'title',
    'mix_name',
    'show_name',
  ]);

  if (hash.isEmpty &&
      albumAudioId == null &&
      fallbackId == null &&
      explicitTitle == null) {
    return null;
  }

  final rawTitle = explicitTitle ?? fallbackTitle ?? '未知歌曲';
  final fallbackArtist = _pickPerson(
    merged,
    _songArtistKeys,
    listKeys: const ['authors', 'singers', 'author_list', 'singers_list'],
  );
  final artists = parseArtists(
    _artistSourceOf(merged, albumInfo, audioInfo, base),
    fallbackName: fallbackArtist,
  );
  final joined = artists.map((artist) => artist.name).join(' / ');
  final resolvedArtist = joined.isNotEmpty
      ? joined
      : (fallbackArtist ?? '未知艺人');
  final cleanedTitle = cleanSongTitle(
    rawTitle,
    artist: resolvedArtist,
    artists: artists,
  );

  final trans = asMap(merged['trans_param'] ?? merged['transParam']);
  final cover =
      _pickImage(merged, _songCoverKeys) ??
      _imageUrl(trans['union_cover']) ??
      _imageUrl(trans['unionCover']);

  Duration? duration = _pickDurationMs(merged, const [
    'timelen',
    'timelength',
    'timeLength',
    'duration_ms',
    'durationMs',
    'timelen_ms',
  ]);
  duration ??= _pickDurationSec(merged, const [
    'Duration',
    'time_length',
    'duration_sec',
    'durationSec',
  ]);
  if (duration == null) {
    final loose = _num(merged['duration']);
    if (loose != null && loose > 0) {
      duration = audioInfo.isNotEmpty || loose >= 3600
          ? Duration(milliseconds: loose.round())
          : Duration(seconds: loose.round());
    }
  }

  return Song(
    id: albumAudioId ?? fallbackId ?? (hash.isNotEmpty ? hash : rawTitle),
    title: cleanedTitle,
    rawTitle: rawTitle,
    artist: resolvedArtist,
    hash: hash,
    albumId: _pickId(merged, const ['album_id', 'albumId', 'AlbumID', 'albumid']),
    albumAudioId: albumAudioId ?? fallbackId,
    albumName: _pickString(merged, const [
      'album_name',
      'albumName',
      'AlbumName',
      'album_title',
    ]),
    coverUrl: cover,
    artists: artists,
    duration: duration,
  );
}

String? _songDedupeKey(Song song) {
  if (song.hash.isNotEmpty) return 'h:${song.hash}';
  if ((song.albumAudioId ?? '').isNotEmpty) return 'a:${song.albumAudioId}';
  final title = song.title.trim();
  if (title.isEmpty || title == '未知歌曲') return null;
  return 't:$title|${song.artist}';
}

List<Song> _songsFromRaw(Map<String, dynamic> json) {
  final out = <Song>[];
  for (final map in collectMediaItemMaps(json, accept: _looksLikeSong)) {
    final song = mediaSongFromJson(map);
    if (song != null) out.add(song);
  }
  return _dedupeBy(out, _songDedupeKey);
}

/// 解析歌曲列表（失败信封 / 异常返回空列表）。
List<Song> parseMediaSongs(Map<String, dynamic> json) {
  try {
    if (!isMediaEnvelopeSuccess(json)) return const [];
    return _songsFromRaw(json);
  } catch (_) {
    return const [];
  }
}

/// 解析歌曲列表并区分失败信封（UI 分页列表用）。
MediaParseResult<List<Song>> parseMediaSongResult(Map<String, dynamic> json) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<List<Song>>.failure(mediaEnvelopeError(json));
    }
    return MediaParseResult(data: _songsFromRaw(json));
  } catch (_) {
    return const MediaParseResult<List<Song>>.failure('数据解析失败');
  }
}

// ============================================================================
// 长音频专辑（/longaudio/...）
// ============================================================================

class MediaAlbum {
  const MediaAlbum({
    required this.id,
    required this.title,
    this.author,
    this.coverUrl,
    this.intro,
    this.category,
    this.trackCount,
    this.playCount,
    this.updateTime,
    this.tags = const [],
    this.isVip = false,
  });

  final String id;
  final String title;
  final String? author;
  final String? coverUrl;
  final String? intro;
  final String? category;
  final int? trackCount;
  final int? playCount;
  final String? updateTime;
  final List<String> tags;
  final bool isVip;

  /// 卡片副标题：作者 · 分类 · N 集。
  String get subtitle => mediaMetaLine([
    author,
    category,
    if (trackCount != null && trackCount! > 0) '$trackCount 集',
  ]);
}

const List<String> _albumIdKeys = [
  'album_id',
  'albumid',
  'albumId',
  'AlbumID',
];

const List<String> _albumTitleKeys = [
  'album_name',
  'albumName',
  'album_title',
  'albumTitle',
  'title',
  'name',
  'specialname',
];

const List<String> _albumAuthorKeys = [
  'author_name',
  'authorName',
  'anchor_name',
  'anchorName',
  'nickname',
  'singer_name',
  'singerName',
  'singer',
  'author',
  'announcer',
  'compere',
  'uploader',
  'creator',
];

const List<String> _albumCoverKeys = [
  'sizable_cover',
  'sizableCover',
  'cover',
  'cover_url',
  'coverUrl',
  'img',
  'imgurl',
  'img_url',
  'imgUrl',
  'pic',
  'album_cover',
  'albumCover',
  'album_img',
  'albumImg',
  'icon',
  'photo',
  'thumb',
  'thumbnail',
];

bool _looksLikeAlbum(Map<String, dynamic> map) {
  if (_pickId(map, _albumIdKeys) != null) return true;
  if (_pickString(map, const [
        'album_name',
        'albumName',
        'album_title',
        'albumTitle',
      ]) !=
      null) {
    return true;
  }
  for (final key in const ['base', 'album_info', 'albumInfo']) {
    final box = map[key];
    if (box is! Map) continue;
    final boxMap = asMap(box);
    if (_pickId(boxMap, _albumIdKeys) != null) return true;
    if (_pickString(boxMap, const [
          'album_name',
          'albumName',
          'album_title',
          'albumTitle',
        ]) !=
        null) {
      return true;
    }
  }
  return false;
}

MediaAlbum? _albumFromMap(Map<String, dynamic> raw, {String? fallbackId}) {
  final merged = _mergeNested(raw, const ['base', 'album_info', 'albumInfo']);
  final id = _pickId(merged, const [..._albumIdKeys, 'id']) ?? fallbackId ?? '';
  if (id.isEmpty) return null;
  final title = _pickString(merged, _albumTitleKeys) ?? '未命名专辑';
  final author = _pickPerson(
    merged,
    _albumAuthorKeys,
    listKeys: const ['authors', 'author_list', 'authorList', 'anchors', 'singers'],
  );
  final intro = _pickString(merged, const [
    'intro',
    'full_intro',
    'fullIntro',
    'mix_intro',
    'mixIntro',
    'description',
    'desc',
    'summary',
    'remark',
    'album_intro',
    'albumIntro',
    'content',
  ]);
  final category = _pickString(merged, const [
    'category',
    'category_name',
    'categoryName',
    'classify',
    'classify_name',
    'classifyName',
    'category_title',
    'type_name',
  ]);
  final tags = _tagList(
    _firstValue(merged, const [
      'album_tag',
      'albumTag',
      'tags',
      'tag_list',
      'tagList',
      'tag',
    ]),
  );
  final trackCount = _pickInt(merged, const [
    'audio_count',
    'audioCount',
    'song_count',
    'songCount',
    'music_count',
    'musicCount',
    'track_count',
    'trackCount',
    'episodes',
    'chapter_count',
    'chapterCount',
    'total_size',
    'total',
  ]);
  final playCount = _pickInt(merged, const [
    'play_count',
    'playCount',
    'playnum',
    'play_num',
    'play_times',
    'playTimes',
    'listen_count',
    'listenCount',
    'hot',
    'heat',
    'view_count',
    'viewCount',
  ]);
  final updateTime = _pickString(merged, const [
    'update_time',
    'updateTime',
    'updatetime',
    'publish_time',
    'publishTime',
    'create_time',
    'createTime',
    'release_date',
    'releaseDate',
    'last_update_time',
    'update_frequency',
    'updateFrequency',
    'update_status',
  ]);
  final isVip =
      _pickBool(merged, const [
        'is_vip',
        'isVip',
        'vip',
        'vip_only',
        'vipOnly',
        'only_vip',
        'onlyVip',
      ]) ??
      tags.any((tag) => tag.toUpperCase() == 'VIP');
  return MediaAlbum(
    id: id,
    title: title,
    author: author,
    coverUrl: _pickImage(merged, _albumCoverKeys),
    intro: intro,
    category: category,
    trackCount: trackCount,
    playCount: playCount,
    updateTime: updateTime,
    tags: tags,
    isVip: isVip,
  );
}

String? _albumDedupeKey(MediaAlbum album) =>
    album.id.isEmpty ? null : 'id:${album.id}';

MediaParseResult<List<MediaAlbum>> parseMediaAlbums(Map<String, dynamic> json) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<List<MediaAlbum>>.failure(
        mediaEnvelopeError(json),
      );
    }
    final items = <MediaAlbum>[];
    for (final map in collectMediaItemMaps(json, accept: _looksLikeAlbum)) {
      final album = _albumFromMap(map);
      if (album != null) items.add(album);
    }
    return MediaParseResult(data: _dedupeBy(items, _albumDedupeKey));
  } catch (_) {
    return const MediaParseResult<List<MediaAlbum>>.failure('数据解析失败');
  }
}

/// 解析长音频专辑详情（`/longaudio/album/detail`），取首个专辑对象。
MediaParseResult<MediaAlbum?> parseMediaAlbumDetail(
  Map<String, dynamic> json, {
  String? fallbackId,
}) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<MediaAlbum?>.failure(mediaEnvelopeError(json));
    }
    final maps = collectMediaItemMaps(json, accept: _looksLikeAlbum);
    for (final map in maps) {
      final album = _albumFromMap(map, fallbackId: fallbackId);
      if (album != null) return MediaParseResult(data: album);
    }
    // data 本身直接是专辑字段（无 album_id 时用入口 id 兜底）
    final data = json['data'];
    if (data is Map) {
      final album = _albumFromMap(asMap(data), fallbackId: fallbackId);
      if (album != null) return MediaParseResult(data: album);
    }
    return const MediaParseResult(data: null);
  } catch (_) {
    return const MediaParseResult<MediaAlbum?>.failure('数据解析失败');
  }
}

// ============================================================================
// 歌单（IP 歌单 / 场景合集）
// ============================================================================

class MediaPlaylist {
  const MediaPlaylist({
    required this.id,
    this.globalId,
    this.listId,
    required this.title,
    this.author,
    this.coverUrl,
    this.songCount,
    this.playCount,
    this.intro,
    this.tag,
  });

  /// 主 ID（优先 specialid / playlist_id，回退 globalId / listId / 通用 id）。
  final String id;

  /// `global_collection_id` / `gid`（打开歌单详情页首选 ID）。
  final String? globalId;

  /// 原始 `listid`（歌单详情页内部翻页 / 编辑用）。
  final String? listId;
  final String title;
  final String? author;
  final String? coverUrl;
  final int? songCount;
  final int? playCount;
  final String? intro;
  final String? tag;

  String get subtitle => mediaMetaLine([
    author,
    if (songCount != null && songCount! > 0) '$songCount 首',
  ]);
}

const List<String> _playlistExplicitIdKeys = [
  'specialid',
  'special_id',
  'specialId',
  'playlist_id',
  'playlistId',
  'collection_id',
  'collectionId',
];

const List<String> _playlistGlobalIdKeys = [
  'global_collection_id',
  'globalCollectionId',
  'gid',
  'global_id',
  'globalId',
];

const List<String> _playlistListIdKeys = ['listid', 'list_id', 'listId'];

const List<String> _playlistExplicitTitleKeys = [
  'specialname',
  'special_name',
  'specialName',
  'playlist_name',
  'playlistName',
  'collection_name',
  'collectionName',
];

const List<String> _playlistTitleKeys = [
  ..._playlistExplicitTitleKeys,
  'title',
  'name',
  'theme_name',
  'themeName',
];

const List<String> _playlistCoverKeys = [
  'imgurl',
  'img_url',
  'imgUrl',
  'img',
  'cover',
  'cover_url',
  'coverUrl',
  'sizable_cover',
  'pic',
  'icon',
  'image',
  'photo',
  'collection_cover',
  'special_cover',
];

const List<String> _playlistAuthorKeys = [
  'nickname',
  'creator_name',
  'creatorName',
  'creator',
  'username',
  'user_name',
  'author',
  'author_name',
  'list_create_username',
  'uploader',
];

const List<String> _playlistCountKeys = [
  'song_count',
  'songCount',
  'songcount',
  'music_count',
  'musicCount',
  'count',
  'total',
  'track_count',
  'nums',
];

bool _looksLikePlaylist(Map<String, dynamic> map) {
  if (_pickId(map, const [
        ..._playlistExplicitIdKeys,
        ..._playlistGlobalIdKeys,
        ..._playlistListIdKeys,
      ]) !=
      null) {
    return true;
  }
  if (_pickString(map, _playlistExplicitTitleKeys) != null) return true;
  final hasId = _pickId(map, const ['id']) != null;
  final hasName = _pickString(map, const [
        'name',
        'title',
        'collection_name',
        'collectionName',
      ]) !=
      null;
  if (!hasId || !hasName) return false;
  return _pickInt(map, const [
            'song_count',
            'songCount',
            'songcount',
            'music_count',
            'count',
            'total',
          ]) !=
          null ||
      _pickString(map, const [
            'nickname',
            'creator',
            'creator_name',
            'author',
            'user_name',
            'list_create_username',
          ]) !=
          null;
}

MediaPlaylist? _playlistFromMap(Map<String, dynamic> raw) {
  final merged = _mergeNested(raw, const [
    'base',
    'playlist_info',
    'playlistInfo',
    'collection_info',
    'collectionInfo',
  ]);
  final globalId = _pickId(merged, _playlistGlobalIdKeys);
  final listId = _pickId(merged, _playlistListIdKeys);
  final explicitId = _pickId(merged, _playlistExplicitIdKeys);
  final genericId = _pickId(merged, const ['id']);
  final id = explicitId ?? globalId ?? listId ?? genericId ?? '';
  if (id.isEmpty) return null;
  final title = _pickString(merged, _playlistTitleKeys) ?? '未命名歌单';
  return MediaPlaylist(
    id: id,
    globalId: globalId,
    listId: listId,
    title: title,
    author: _pickPerson(merged, _playlistAuthorKeys),
    coverUrl: _pickImage(merged, _playlistCoverKeys),
    songCount: _pickInt(merged, _playlistCountKeys),
    playCount: _pickInt(merged, const [
      'play_count',
      'playCount',
      'playnum',
      'play_times',
      'playTimes',
      'hot',
      'heat',
      'listen_count',
      'view_count',
    ]),
    intro: _pickString(merged, const [
      'intro',
      'description',
      'desc',
      'summary',
      'special_intro',
      'remark',
    ]),
    tag: _pickString(merged, const [
      'tag',
      'tag_name',
      'tagName',
      'theme_tag',
      'label',
      'category',
      'tag_title',
    ]),
  );
}

MediaParseResult<List<MediaPlaylist>> parseMediaPlaylists(
  Map<String, dynamic> json,
) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<List<MediaPlaylist>>.failure(
        mediaEnvelopeError(json),
      );
    }
    final items = <MediaPlaylist>[];
    for (final map in collectMediaItemMaps(
      json,
      accept: _looksLikePlaylist,
      descendIntoAccepted: true,
    )) {
      final playlist = _playlistFromMap(map);
      if (playlist != null) items.add(playlist);
    }
    return MediaParseResult(
      data: _dedupeBy(items, (p) => 'id:${p.id}'),
    );
  } catch (_) {
    return const MediaParseResult<List<MediaPlaylist>>.failure('数据解析失败');
  }
}

// ============================================================================
// IP（/ip、/ip/detail、/ip/playlist、/ip/zone、/ip/zone/home）
// ============================================================================

class MediaIp {
  const MediaIp({
    required this.id,
    required this.title,
    this.coverUrl,
    this.intro,
    this.tag,
    this.subtitle,
    this.count,
  });

  final String id;
  final String title;
  final String? coverUrl;
  final String? intro;
  final String? tag;
  final String? subtitle;
  final int? count;

  String get displaySubtitle =>
      mediaMetaLine([subtitle, tag, if (count != null && count! > 0) '$count']);
}

const List<String> _ipIdKeys = [
  'ip_id',
  'ipid',
  'ipId',
  'zone_id',
  'zoneid',
  'zoneId',
];

const List<String> _ipTitleKeys = [
  'ip_name',
  'ipName',
  'zone_name',
  'zoneName',
  'name',
  'title',
  'label',
  'ip_title',
  'zone_title',
];

const List<String> _ipCoverKeys = [
  'cover',
  'cover_url',
  'coverUrl',
  'img',
  'imgurl',
  'img_url',
  'imgUrl',
  'icon',
  'pic',
  'image',
  'photo',
  'banner',
  'banner_url',
  'bannerUrl',
  'background',
  'ip_cover',
  'ipCover',
  'zone_icon',
  'zoneIcon',
  'ip_icon',
  'ipIcon',
  'zone_cover',
  'zoneCover',
  'sizable_cover',
];

bool _looksLikeIp(Map<String, dynamic> map) {
  if (_pickId(map, _ipIdKeys) != null) return true;
  if (_pickString(map, const ['ip_name', 'ipName', 'zone_name', 'zoneName']) !=
      null) {
    return true;
  }
  final hasId = _pickId(map, const ['id']) != null;
  final hasName = _pickString(map, const ['name', 'title', 'label']) != null;
  if (!hasId || !hasName) return false;
  return _pickImage(map, const [
        'icon',
        'img',
        'imgurl',
        'img_url',
        'cover',
        'cover_url',
        'pic',
        'image',
        'photo',
        'banner',
        'background',
        'ip_cover',
        'zone_cover',
      ]) !=
      null ||
      _pickString(map, const [
            'desc',
            'description',
            'intro',
            'subtitle',
            'sub_title',
            'tag',
          ]) !=
          null;
}

MediaIp? _ipFromMap(Map<String, dynamic> raw) {
  final merged = _mergeNested(raw, const [
    'base',
    'ip_info',
    'ipInfo',
    'zone_info',
    'zoneInfo',
  ]);
  final id = _pickId(merged, const [..._ipIdKeys, 'id']);
  if (id == null) return null;
  return MediaIp(
    id: id,
    title: _pickString(merged, _ipTitleKeys) ?? '未命名 IP',
    coverUrl: _pickImage(merged, _ipCoverKeys),
    intro: _pickString(merged, const [
      'intro',
      'description',
      'desc',
      'summary',
      'ip_intro',
      'ipIntro',
      'zone_intro',
      'zoneIntro',
      'remark',
      'content',
    ]),
    tag: _pickString(merged, const [
      'tag',
      'tag_name',
      'tagName',
      'type_name',
      'category',
      'category_name',
      'label',
    ]),
    subtitle: _pickString(merged, const ['subtitle', 'sub_title', 'subTitle']),
    count: _pickInt(merged, const [
      'count',
      'total',
      'song_count',
      'audio_count',
      'play_count',
      'hot',
    ]),
  );
}

MediaParseResult<List<MediaIp>> parseMediaIps(Map<String, dynamic> json) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<List<MediaIp>>.failure(mediaEnvelopeError(json));
    }
    final items = <MediaIp>[];
    for (final map in collectMediaItemMaps(
      json,
      accept: _looksLikeIp,
      descendIntoAccepted: true,
    )) {
      final ip = _ipFromMap(map);
      if (ip != null) items.add(ip);
    }
    return MediaParseResult(data: _dedupeBy(items, (ip) => 'id:${ip.id}'));
  } catch (_) {
    return const MediaParseResult<List<MediaIp>>.failure('数据解析失败');
  }
}

/// 解析 IP 详情（`/ip/detail`），取首个 IP 对象；无 id 时用 [fallbackId] 兜底。
MediaParseResult<MediaIp?> parseMediaIpDetail(
  Map<String, dynamic> json, {
  String? fallbackId,
}) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<MediaIp?>.failure(mediaEnvelopeError(json));
    }
    final maps = collectMediaItemMaps(
      json,
      accept: _looksLikeIp,
      descendIntoAccepted: true,
    );
    for (final map in maps) {
      final ip = _ipFromMap(map);
      if (ip != null) return MediaParseResult(data: ip);
    }
    final data = json['data'];
    if (data is Map && fallbackId != null && fallbackId.isNotEmpty) {
      final map = asMap(data);
      final title = _pickString(map, _ipTitleKeys);
      if (title != null) {
        return MediaParseResult(
          data: MediaIp(
            id: fallbackId,
            title: title,
            coverUrl: _pickImage(map, _ipCoverKeys),
            intro: _pickString(map, const [
              'intro',
              'description',
              'desc',
              'summary',
            ]),
          ),
        );
      }
    }
    return const MediaParseResult(data: null);
  } catch (_) {
    return const MediaParseResult<MediaIp?>.failure('数据解析失败');
  }
}

/// IP 专区首页（`/ip/zone/home`）混合内容：专区信息 + 专区内 IP / 歌单 /
/// 专辑 / 歌曲 / 视频，各列表独立解析、为空即隐藏。
class MediaIpZoneHome {
  const MediaIpZoneHome({
    this.zone,
    this.ips = const [],
    this.playlists = const [],
    this.albums = const [],
    this.videos = const [],
    this.songs = const [],
  });

  final MediaIp? zone;
  final List<MediaIp> ips;
  final List<MediaPlaylist> playlists;
  final List<MediaAlbum> albums;
  final List<MediaVideo> videos;
  final List<Song> songs;

  bool get hasContent =>
      ips.isNotEmpty ||
      playlists.isNotEmpty ||
      albums.isNotEmpty ||
      videos.isNotEmpty ||
      songs.isNotEmpty;
}

MediaParseResult<MediaIpZoneHome> parseMediaIpZoneHome(
  Map<String, dynamic> json,
) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<MediaIpZoneHome>.failure(
        mediaEnvelopeError(json),
      );
    }
    MediaIp? zone;
    final childIps = <MediaIp>[];
    for (final map in collectMediaItemMaps(
      json,
      accept: _looksLikeIp,
      descendIntoAccepted: true,
    )) {
      final ip = _ipFromMap(map);
      if (ip == null) continue;
      final looksZone =
          _pickId(map, const ['zone_id', 'zoneid', 'zoneId']) != null ||
          _pickString(map, const ['zone_name', 'zoneName']) != null;
      if (looksZone && zone == null) {
        zone = ip;
      } else {
        childIps.add(ip);
      }
    }
    final ips = _dedupeBy(
      childIps.where((ip) => zone == null || ip.id != zone.id),
      (ip) => 'id:${ip.id}',
    );

    final playlists = <MediaPlaylist>[];
    for (final map in collectMediaItemMaps(
      json,
      accept: (map) {
        if (!_looksLikePlaylist(map)) return false;
        // 排除被当作 IP 的条目（id + name + icon 的通用形态）
        final hasExplicit = _pickId(map, const [
              ..._playlistExplicitIdKeys,
              ..._playlistGlobalIdKeys,
              ..._playlistListIdKeys,
            ]) !=
            null ||
            _pickString(map, _playlistExplicitTitleKeys) != null;
        return hasExplicit || !_looksLikeIp(map);
      },
      descendIntoAccepted: true,
    )) {
      final playlist = _playlistFromMap(map);
      if (playlist != null) playlists.add(playlist);
    }

    final albums = <MediaAlbum>[];
    for (final map in collectMediaItemMaps(json, accept: _looksLikeAlbum)) {
      final album = _albumFromMap(map);
      if (album != null) albums.add(album);
    }

    final videos = <MediaVideo>[];
    for (final map in collectMediaItemMaps(
      json,
      // 混合响应里只带 hash 的歌曲不当作视频；带视频专属标识的才归视频。
      accept: (map) => _looksLikeVideo(map) && (_hasVideoIdentity(map) || !_looksLikeSong(map)),
    )) {
      final video = _videoFromMap(map);
      if (video != null) videos.add(video);
    }

    final songs = <Song>[];
    for (final map in collectMediaItemMaps(
      json,
      // 排除带视频专属标识的条目，避免「视频 + hash」被误映射成未知歌曲。
      accept: (map) => _looksLikeSong(map) && !_hasVideoIdentity(map),
      descendIntoAccepted: false,
    )) {
      final song = mediaSongFromJson(map);
      if (song != null) songs.add(song);
    }

    return MediaParseResult(
      data: MediaIpZoneHome(
        zone: zone,
        ips: ips,
        playlists: _dedupeBy(playlists, (p) => 'id:${p.id}'),
        albums: _dedupeBy(albums, _albumDedupeKey),
        videos: _dedupeBy(videos, _videoDedupeKey),
        songs: _dedupeBy(songs, _songDedupeKey),
      ),
    );
  } catch (_) {
    return const MediaParseResult<MediaIpZoneHome>.failure('数据解析失败');
  }
}

// ============================================================================
// 场景（/scene/...）
// ============================================================================

class MediaScene {
  const MediaScene({
    required this.id,
    required this.title,
    this.coverUrl,
    this.description,
    this.tag,
  });

  final String id;
  final String title;
  final String? coverUrl;
  final String? description;
  final String? tag;
}

const List<String> _sceneIdKeys = ['scene_id', 'sceneid', 'sceneId'];
const List<String> _sceneTitleKeys = [
  'scene_name',
  'sceneName',
  'scene_title',
  'sceneTitle',
  'name',
  'title',
];
const List<String> _sceneCoverKeys = [
  'scene_icon',
  'sceneIcon',
  'scene_pic',
  'scenePic',
  'icon',
  'img',
  'imgurl',
  'img_url',
  'imgUrl',
  'cover',
  'cover_url',
  'coverUrl',
  'pic',
  'image',
  'photo',
  'background',
  'banner',
];

bool _looksLikeScene(Map<String, dynamic> map) {
  if (_pickId(map, _sceneIdKeys) != null) return true;
  if (_pickString(map, const ['scene_name', 'sceneName']) != null) return true;
  final hasId = _pickId(map, const ['id']) != null;
  final hasName = _pickString(map, const ['name', 'title', 'scene_title']) != null;
  if (!hasId || !hasName) return false;
  return _pickImage(map, const [
        'icon',
        'scene_icon',
        'sceneIcon',
        'img',
        'imgurl',
        'img_url',
        'cover',
        'cover_url',
        'pic',
        'image',
        'photo',
        'background',
      ]) !=
      null;
}

MediaScene? _sceneFromMap(Map<String, dynamic> raw) {
  final merged = _mergeNested(raw, const ['base', 'scene_info', 'sceneInfo']);
  final id = _pickId(merged, const [..._sceneIdKeys, 'id']);
  if (id == null) return null;
  return MediaScene(
    id: id,
    title: _pickString(merged, _sceneTitleKeys) ?? '未命名场景',
    coverUrl: _pickImage(merged, _sceneCoverKeys),
    description: _pickString(merged, const [
      'description',
      'desc',
      'intro',
      'summary',
      'remark',
      'scene_desc',
      'sceneDesc',
    ]),
    tag: _pickString(merged, const [
      'tag',
      'tag_name',
      'tagName',
      'category',
      'category_name',
      'label',
      'type_name',
    ]),
  );
}

MediaParseResult<List<MediaScene>> parseMediaScenes(
  Map<String, dynamic> json,
) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<List<MediaScene>>.failure(
        mediaEnvelopeError(json),
      );
    }
    final items = <MediaScene>[];
    for (final map in collectMediaItemMaps(json, accept: _looksLikeScene)) {
      final scene = _sceneFromMap(map);
      if (scene != null) items.add(scene);
    }
    return MediaParseResult(data: _dedupeBy(items, (s) => 'id:${s.id}'));
  } catch (_) {
    return const MediaParseResult<List<MediaScene>>.failure('数据解析失败');
  }
}

class MediaSceneModule {
  const MediaSceneModule({
    required this.id,
    required this.title,
    this.coverUrl,
    this.description,
    this.tag,
    this.count,
  });

  final String id;
  final String title;
  final String? coverUrl;
  final String? description;
  final String? tag;
  final int? count;

  String get subtitle => mediaMetaLine([
    description,
    tag,
    if (count != null && count! > 0) '$count 首',
  ]);
}

const List<String> _moduleIdKeys = ['module_id', 'moduleid', 'moduleId'];
const List<String> _moduleTitleKeys = [
  'module_name',
  'moduleName',
  'module_title',
  'moduleTitle',
  'name',
  'title',
];
const List<String> _moduleCoverKeys = [
  'module_icon',
  'moduleIcon',
  'module_pic',
  'modulePic',
  'module_cover',
  'moduleCover',
  'icon',
  'img',
  'imgurl',
  'img_url',
  'cover',
  'cover_url',
  'pic',
  'image',
];

bool _looksLikeSceneModule(Map<String, dynamic> map) {
  final hasModuleKeys =
      _pickId(map, _moduleIdKeys) != null ||
      _pickString(map, const ['module_name', 'moduleName']) != null;
  if (hasModuleKeys) return true;
  // 场景本体（scene_id/scene_name）不是模块
  if (_pickId(map, _sceneIdKeys) != null ||
      _pickString(map, const ['scene_name', 'sceneName']) != null) {
    return false;
  }
  final hasId = _pickId(map, const ['id']) != null;
  final hasName = _pickString(map, const ['name', 'title']) != null;
  if (!hasId || !hasName) return false;
  return _pickImage(map, const [
        'module_icon',
        'moduleIcon',
        'module_pic',
        'modulePic',
        'icon',
        'img',
        'imgurl',
        'cover',
        'pic',
        'image',
      ]) !=
      null ||
      _pickString(map, const [
            'module_desc',
            'moduleDesc',
            'description',
            'desc',
            'tag',
          ]) !=
          null ||
      map['tags'] is List ||
      map['tag_list'] is List;
}

MediaSceneModule? _sceneModuleFromMap(Map<String, dynamic> raw) {
  final merged = _mergeNested(raw, const ['base', 'module_info', 'moduleInfo']);
  final id = _pickId(merged, const [..._moduleIdKeys, 'id']);
  if (id == null) return null;
  return MediaSceneModule(
    id: id,
    title: _pickString(merged, _moduleTitleKeys) ?? '未命名模块',
    coverUrl: _pickImage(merged, _moduleCoverKeys),
    description: _pickString(merged, const [
      'description',
      'desc',
      'module_desc',
      'moduleDesc',
      'intro',
      'summary',
    ]),
    tag: _pickString(merged, const [
      'tag',
      'tag_name',
      'tagName',
      'module_tag',
      'moduleTag',
      'label',
      'subtitle',
    ]),
    count: _pickInt(merged, const [
      'count',
      'total',
      'audio_count',
      'audioCount',
      'song_count',
      'songCount',
    ]),
  );
}

MediaParseResult<List<MediaSceneModule>> parseMediaSceneModules(
  Map<String, dynamic> json,
) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<List<MediaSceneModule>>.failure(
        mediaEnvelopeError(json),
      );
    }
    final items = <MediaSceneModule>[];
    for (final map in collectMediaItemMaps(
      json,
      accept: _looksLikeSceneModule,
    )) {
      final module = _sceneModuleFromMap(map);
      if (module != null) items.add(module);
    }
    return MediaParseResult(data: _dedupeBy(items, (m) => 'id:${m.id}'));
  } catch (_) {
    return const MediaParseResult<List<MediaSceneModule>>.failure('数据解析失败');
  }
}

class MediaSceneTag {
  const MediaSceneTag({required this.id, required this.name});

  final String id;
  final String name;
}

const Set<String> _tagContainerKeys = {
  'tags',
  'taglist',
  'taginfo',
  'moduletags',
  'taglistinfo',
  'classify',
  'classifylist',
  'categories',
  'categorylist',
  'tagslist',
  'moduletaglist',
  'taglistdata',
};

void _collectTagValues(Object? node, List<MediaSceneTag> out, Set<String> seen) {
  void addTag(String? id, String? name) {
    final label = (name ?? '').trim();
    final tagId = (id ?? '').trim();
    if (label.isEmpty && tagId.isEmpty) return;
    final key = tagId.isNotEmpty ? 'i:$tagId' : 'n:$label';
    if (!seen.add(key)) return;
    out.add(MediaSceneTag(id: tagId.isNotEmpty ? tagId : label, name: label.isNotEmpty ? label : tagId));
  }

  if (node == null) return;
  if (node is String) {
    final text = asString(node);
    if (text != null) {
      for (final part in text.split(RegExp(r'[、,，/|]'))) {
        addTag(null, part.trim());
      }
    }
    return;
  }
  if (node is List) {
    for (final item in node) {
      _collectTagValues(item, out, seen);
    }
    return;
  }
  if (node is Map) {
    final map = asMap(node);
    final id = _pickId(map, const ['tag_id', 'tagid', 'tagId', 'id', 'value', 'key']);
    final name = _pickString(map, const [
      'tag_name',
      'tagName',
      'tagname',
      'name',
      'title',
      'label',
      'text',
      'value',
    ]);
    if (id != null || name != null) {
      if (id != null && name != null) {
        addTag(id, name);
        return;
      }
      if (name != null && map.containsKey('name')) {
        addTag(null, name);
        return;
      }
    }
    for (final value in map.values) {
      if (value is Map || value is List) _collectTagValues(value, out, seen);
    }
  }
}

/// 解析场景模块标签（`/scene/module/info` 的 Tag 信息）。
///
/// 按响应原始顺序深度优先遍历：
/// - 明确的标签容器（`tags` / `tag_list` / `tag_info` / `classify` 等）
///   内收集 `{id, name}` / `{tag_id, tag_name}` / 字符串标签；
/// - 容器外带 `tag_id` / `tag_name` 的条目直接作为标签；
/// - 其它节点只继续下钻，不把模块 / 场景自身误当标签。
List<MediaSceneTag> parseMediaSceneTags(Map<String, dynamic> json) {
  try {
    if (!isMediaEnvelopeSuccess(json)) return const [];
    final out = <MediaSceneTag>[];
    final seen = <String>{};

    void walk(Object? node, int depth) {
      if (node == null || depth > 6) return;
      if (node is List) {
        for (final item in node) {
          walk(item, depth + 1);
        }
        return;
      }
      if (node is! Map) return;
      final map = asMap(node);
      final explicitId = _pickId(map, const ['tag_id', 'tagid', 'tagId']);
      final explicitName = _pickString(map, const [
        'tag_name',
        'tagName',
        'tagname',
      ]);
      if (explicitId != null || explicitName != null) {
        final id = explicitId ?? explicitName!;
        final name = explicitName ?? explicitId!;
        if (seen.add('i:$id')) {
          out.add(MediaSceneTag(id: id, name: name));
        }
        return;
      }
      for (final entry in map.entries) {
        final key = _normKey(entry.key.toString());
        if (_tagContainerKeys.contains(key)) {
          _collectTagValues(entry.value, out, seen);
        } else if (entry.value is Map || entry.value is List) {
          walk(entry.value, depth + 1);
        }
      }
    }

    final data = json['data'];
    walk(data is Map || data is List ? data : json, 0);
    return out;
  } catch (_) {
    return const [];
  }
}

class MediaSceneModuleInfo {
  const MediaSceneModuleInfo({this.module, this.tags = const []});

  final MediaSceneModule? module;
  final List<MediaSceneTag> tags;

  bool get isEmpty => module == null && tags.isEmpty;
}

MediaParseResult<MediaSceneModuleInfo> parseMediaSceneModuleInfo(
  Map<String, dynamic> json,
) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<MediaSceneModuleInfo>.failure(
        mediaEnvelopeError(json),
      );
    }
    final moduleResult = parseMediaSceneModules(json);
    final modules = moduleResult.data ?? const <MediaSceneModule>[];
    final tags = parseMediaSceneTags(json);
    return MediaParseResult(
      data: MediaSceneModuleInfo(
        module: modules.isEmpty ? null : modules.first,
        tags: tags,
      ),
    );
  } catch (_) {
    return const MediaParseResult<MediaSceneModuleInfo>.failure('数据解析失败');
  }
}

/// 场景讨论区（`/scene/lists/v2`）条目。
class MediaSceneFeedItem {
  const MediaSceneFeedItem({
    required this.id,
    this.title,
    required this.content,
    this.author,
    this.avatarUrl,
    this.time,
    this.likeCount,
    this.commentCount,
    this.tag,
    this.coverUrl,
  });

  final String id;
  final String? title;
  final String content;
  final String? author;
  final String? avatarUrl;
  final String? time;
  final int? likeCount;
  final int? commentCount;
  final String? tag;
  final String? coverUrl;
}

bool _looksLikeFeed(Map<String, dynamic> map) {
  if (_pickString(map, const [
        'content',
        'text',
        'feed_content',
        'feedContent',
        'post_content',
        'postContent',
        'discussion_content',
        'discussionContent',
      ]) !=
      null) {
    return true;
  }
  final hasId = _pickId(map, const [
        'post_id',
        'postId',
        'feed_id',
        'feedId',
        'dynamic_id',
        'dynamicId',
        'discussion_id',
        'discussionId',
        'tid',
        'id',
      ]) !=
      null;
  if (!hasId) return false;
  final hasTitle =
      _pickString(map, const ['title', 'topic', 'subject', 'topic_name']) !=
      null;
  final hasAuthor =
      _pickString(map, const [
        'user_name',
        'userName',
        'nickname',
        'username',
        'author',
        'author_name',
        'avatar',
        'user_avatar',
        'headimg',
        'user_head',
      ]) !=
      null;
  return hasTitle && hasAuthor;
}

MediaSceneFeedItem? _sceneFeedFromMap(Map<String, dynamic> raw) {
  final merged = _mergeNested(raw, const [
    'base',
    'user_info',
    'userInfo',
    'author_info',
    'authorInfo',
  ]);
  final title = _pickString(merged, const [
    'title',
    'topic',
    'topic_name',
    'subject',
  ]);
  final content = _pickString(merged, const [
    'content',
    'text',
    'feed_content',
    'feedContent',
    'post_content',
    'postContent',
    'discussion_content',
    'discussionContent',
    'body',
    'msg',
    'message',
    'comment',
    'summary',
    'description',
  ]);
  if (content == null && title == null) return null;
  final id =
      _pickId(merged, const [
        'post_id',
        'postId',
        'feed_id',
        'feedId',
        'dynamic_id',
        'dynamicId',
        'discussion_id',
        'discussionId',
        'tid',
        'comment_id',
        'id',
      ]) ??
      '';
  return MediaSceneFeedItem(
    id: id,
    title: title,
    content: content ?? title!,
    author: _pickString(merged, const [
      'user_name',
      'userName',
      'nickname',
      'username',
      'author',
      'author_name',
      'authorName',
      'creator',
      'creator_name',
    ]),
    avatarUrl: _pickImage(merged, const [
      'avatar',
      'avatar_url',
      'avatarUrl',
      'user_avatar',
      'userAvatar',
      'headimg',
      'head_img',
      'headimgurl',
      'portrait',
      'user_icon',
      'icon',
    ]),
    time: _pickString(merged, const [
      'create_time',
      'createTime',
      'add_time',
      'addTime',
      'publish_time',
      'publishTime',
      'time',
      'timestamp',
      'created_at',
      'createdAt',
      'date',
    ]),
    likeCount: _pickInt(merged, const [
      'like_count',
      'likeCount',
      'likes',
      'like_num',
      'likeNum',
      'praise_count',
      'praiseCount',
      'praise_num',
      'zan_num',
      'hot',
    ]),
    commentCount: _pickInt(merged, const [
      'comment_count',
      'commentCount',
      'comments_num',
      'comment_num',
      'commentNum',
      'reply_count',
      'replyCount',
    ]),
    tag: _pickString(merged, const [
      'tag',
      'tag_name',
      'tagName',
      'topic_name',
      'topicName',
      'label',
    ]),
    coverUrl: _pickImage(merged, const [
      'cover',
      'cover_url',
      'img',
      'imgurl',
      'pic',
      'images',
      'image',
      'photo',
      'thumbnail',
    ]),
  );
}

MediaParseResult<List<MediaSceneFeedItem>> parseMediaSceneFeed(
  Map<String, dynamic> json,
) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<List<MediaSceneFeedItem>>.failure(
        mediaEnvelopeError(json),
      );
    }
    final items = <MediaSceneFeedItem>[];
    for (final map in collectMediaItemMaps(json, accept: _looksLikeFeed)) {
      final item = _sceneFeedFromMap(map);
      if (item != null) items.add(item);
    }
    return MediaParseResult(
      data: _dedupeBy(
        items,
        (item) => item.id.isNotEmpty
            ? 'id:${item.id}'
            : 'c:${item.content.hashCode}:${item.author ?? ''}',
      ),
    );
  } catch (_) {
    return const MediaParseResult<List<MediaSceneFeedItem>>.failure('数据解析失败');
  }
}

// ============================================================================
// 主题（/theme/...）
// ============================================================================

class MediaTheme {
  const MediaTheme({
    required this.id,
    required this.title,
    this.coverUrl,
    this.description,
    this.songCount,
    this.tag,
  });

  final String id;
  final String title;
  final String? coverUrl;
  final String? description;
  final int? songCount;
  final String? tag;

  String get subtitle => mediaMetaLine([
    tag,
    if (songCount != null && songCount! > 0) '$songCount 首',
  ]);
}

const List<String> _themeIdKeys = [
  'theme_id',
  'themeid',
  'themeId',
  'theme_category_id',
  'themeCategoryId',
];

const List<String> _themeTitleKeys = [
  'theme_name',
  'themeName',
  'theme_category_name',
  'themeCategoryName',
  'theme_title',
  'themeTitle',
  'name',
  'title',
];

const List<String> _themeCoverKeys = [
  'theme_pic',
  'themePic',
  'theme_cover',
  'themeCover',
  'cover',
  'cover_url',
  'coverUrl',
  'img',
  'imgurl',
  'img_url',
  'imgUrl',
  'pic',
  'icon',
  'image',
  'sizable_cover',
  'sizableCover',
];

bool _looksLikeTheme(Map<String, dynamic> map) {
  if (_pickId(map, _themeIdKeys) != null) return true;
  if (_pickString(map, const [
        'theme_name',
        'themeName',
        'theme_category_name',
        'themeCategoryName',
      ]) !=
      null) {
    return true;
  }
  final hasId = _pickId(map, const ['id']) != null;
  final hasName = _pickString(map, const ['name', 'title']) != null;
  if (!hasId || !hasName) return false;
  // 排除歌曲条目（主题详情响应里会内嵌歌曲列表）
  if (_looksLikeSong(map)) return false;
  return _pickImage(map, const [
        'theme_pic',
        'themePic',
        'theme_cover',
        'themeCover',
        'cover',
        'img',
        'imgurl',
        'img_url',
        'pic',
        'icon',
        'image',
      ]) !=
      null ||
      _pickString(map, const [
            'description',
            'desc',
            'intro',
            'theme_desc',
            'themeDesc',
          ]) !=
          null ||
      _pickInt(map, const ['song_count', 'songCount', 'music_count', 'count']) !=
          null;
}

MediaTheme? _themeFromMap(Map<String, dynamic> raw, {String? fallbackId}) {
  final merged = _mergeNested(raw, const ['base', 'theme_info', 'themeInfo']);
  final id = _pickId(merged, const [..._themeIdKeys, 'id']) ?? fallbackId ?? '';
  if (id.isEmpty) return null;
  final title = _pickString(merged, _themeTitleKeys) ?? '未命名主题';
  return MediaTheme(
    id: id,
    title: title,
    coverUrl: _pickImage(merged, _themeCoverKeys),
    description: _pickString(merged, const [
      'description',
      'desc',
      'intro',
      'summary',
      'theme_desc',
      'themeDesc',
      'remark',
    ]),
    songCount: _pickInt(merged, const [
      'song_count',
      'songCount',
      'music_count',
      'musicCount',
      'count',
      'total',
      'nums',
    ]),
    tag: _pickString(merged, const [
      'tag',
      'tag_name',
      'tagName',
      'label',
      'category',
    ]),
  );
}

MediaParseResult<List<MediaTheme>> parseMediaThemes(
  Map<String, dynamic> json,
) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<List<MediaTheme>>.failure(
        mediaEnvelopeError(json),
      );
    }
    final items = <MediaTheme>[];
    for (final map in collectMediaItemMaps(json, accept: _looksLikeTheme)) {
      final theme = _themeFromMap(map);
      if (theme != null) items.add(theme);
    }
    return MediaParseResult(data: _dedupeBy(items, (t) => 'id:${t.id}'));
  } catch (_) {
    return const MediaParseResult<List<MediaTheme>>.failure('数据解析失败');
  }
}

class MediaThemeDetail {
  const MediaThemeDetail({
    this.theme,
    this.songs = const [],
    this.songIds = const [],
  });

  final MediaTheme? theme;
  final List<Song> songs;
  final List<String> songIds;

  bool get isEmpty => theme == null && songs.isEmpty && songIds.isEmpty;
}

/// 解析主题音乐详情（`/theme/music/detail`）：主题元信息 + 歌曲 / 歌曲 id。
MediaParseResult<MediaThemeDetail> parseThemeMusicDetail(
  Map<String, dynamic> json, {
  String? fallbackId,
}) {
  try {
    if (!isMediaEnvelopeSuccess(json)) {
      return MediaParseResult<MediaThemeDetail>.failure(
        mediaEnvelopeError(json),
      );
    }
    MediaTheme? theme;
    final maps = collectMediaItemMaps(json, accept: _looksLikeTheme);
    for (final map in maps) {
      final parsed = _themeFromMap(map, fallbackId: fallbackId);
      if (parsed != null && (parsed.title != '未命名主题' || parsed.coverUrl != null)) {
        theme = parsed;
        break;
      }
      theme ??= parsed;
    }
    if (theme == null) {
      final data = json['data'];
      if (data is Map) {
        final map = asMap(data);
        if (_pickString(map, _themeTitleKeys) != null) {
          theme = _themeFromMap(map, fallbackId: fallbackId);
        }
      }
    }
    final songs = _songsFromRaw(json);
    final songIds = songs.isEmpty ? extractMediaIds(json) : const <String>[];
    return MediaParseResult(
      data: MediaThemeDetail(theme: theme, songs: songs, songIds: songIds),
    );
  } catch (_) {
    return const MediaParseResult<MediaThemeDetail>.failure('数据解析失败');
  }
}
