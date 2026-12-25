/// 歌曲详情 / 播放页增强模块的容错解析模型。
///
/// 对应接口在 Rust 侧均为 Raw 透传：容器层级（`data.info` / `data.list` /
/// 二维数组等）与字段命名（snake_case / camelCase、字符串/数字混用）并不
/// 完全统一，失败时也可能返回原始失败信封而不是抛异常。因此这里统一做
/// 多候选 key 兜底，任何解析失败 / 空数据都返回空结果，绝不抛异常。
library;

import 'model_parsing.dart';
import 'song.dart';

/// 透传读接口成功信封判定（与 `MusicApi._ensureWriteSuccess` 同口径）：
/// `status` 为 1/200 或缺省，且 `err_code` / `error_code` / `errcode` /
/// `errorCode` / `errCode` 错误码为 0 或缺省。
bool isExtrasEnvelopeSuccess(Map<String, dynamic> json) {
  final rawStatus = json['status'];
  final hasStatus = rawStatus != null && rawStatus.toString().trim().isNotEmpty;
  if (hasStatus) {
    final status = asInt(rawStatus);
    if (status != 1 && status != 200) return false;
  }
  for (final key in const [
    'err_code',
    'error_code',
    'errcode',
    'errorCode',
    'errCode',
  ]) {
    final raw = json[key];
    if (raw == null || raw.toString().trim().isEmpty) continue;
    final code = asInt(raw);
    if (code == null || code != 0) return false;
  }
  return true;
}

// ----- 通用容错工具 -----

String _normKey(String key) => key.toLowerCase().replaceAll('_', '');

int? _looseInt(Object? value) {
  if (value == null) return null;
  final direct = asInt(value);
  if (direct != null) return direct;
  final match = RegExp(r'-?\d+').firstMatch(value.toString());
  return match == null ? null : int.tryParse(match.group(0)!);
}

/// 有效 ID：空串 / 0 / 负数一律视为缺失。
String? _validId(Object? value) {
  final s = asString(value);
  if (s == null) return null;
  final n = int.tryParse(s);
  if (n != null && n <= 0) return null;
  return s;
}

String? _httpUrl(Object? value) {
  final s = asString(value);
  if (s == null) return null;
  if (s.startsWith('http://') || s.startsWith('https://')) return s;
  if (s.startsWith('//')) return 'https:$s';
  return null;
}

String _normalizeImage(String raw, {int size = 480}) {
  final normalized = normalizeImageUrl(raw, size: size) ?? raw;
  return normalized.startsWith('//') ? 'https:$normalized' : normalized;
}

Duration? _durationFromFlexible(Object? value) {
  if (value == null) return null;
  final n = value is num
      ? value.toDouble()
      : double.tryParse(value.toString().trim());
  if (n == null || n <= 0) return null;
  // 大于等于 1000 按毫秒，否则按秒（不同接口 duration 口径不一致）。
  return n >= 1000
      ? Duration(milliseconds: n.round())
      : Duration(milliseconds: (n * 1000).round());
}

/// 把列表 / 二维数组摊平成 `Map<String, dynamic>` 列表。
List<Map<String, dynamic>> _mapList(Object? value) {
  if (value is! List) return const [];
  final out = <Map<String, dynamic>>[];
  for (final item in value) {
    if (item is Map) {
      final map = asMap(item);
      if (map.isNotEmpty) out.add(map);
    }
  }
  if (out.isNotEmpty) return out;
  for (final item in value) {
    if (item is List) out.addAll(_mapList(item));
  }
  return out;
}

/// 深度受限地找第一个非空 Map 列表（兜底未知容器层级）。
List<Map<String, dynamic>> _deepMapList(Object? node, {int maxDepth = 3}) {
  if (node == null || maxDepth < 0) return const [];
  if (node is List) {
    final direct = _mapList(node);
    if (direct.isNotEmpty) return direct;
    for (final item in node) {
      if (item is List) {
        final nested = _deepMapList(item, maxDepth: maxDepth - 1);
        if (nested.isNotEmpty) return nested;
      }
    }
    return const [];
  }
  if (node is Map) {
    final map = asMap(node);
    for (final key in const [
      'info',
      'list',
      'lists',
      'items',
      'records',
      'data',
      'rank_list',
      'rankList',
      'song_list',
      'songList',
      'audio_list',
      'audioList',
      'audios',
      'songs',
      'mv_list',
      'mvList',
      'mvs',
      'ranks',
      'rankings',
      'ranking_list',
      'rankingList',
    ]) {
      if (!map.containsKey(key)) continue;
      final nested = _deepMapList(map[key], maxDepth: maxDepth - 1);
      if (nested.isNotEmpty) return nested;
    }
    for (final value in map.values) {
      if (value is List || value is Map) {
        final nested = _deepMapList(value, maxDepth: maxDepth - 1);
        if (nested.isNotEmpty) return nested;
      }
    }
  }
  return const [];
}

/// 在 `data` / 根容器里按偏好 key 取列表，找不到再退化为递归搜索。
List<Map<String, dynamic>> _preferredMapList(
  Map<String, dynamic> root,
  List<String> keys,
) {
  final containers = <Map<String, dynamic>>[];
  final data = root['data'];
  if (data is Map) {
    final dataMap = asMap(data);
    containers.add(dataMap);
    for (final nestedKey in const ['info', 'list', 'page', 'result', 'data']) {
      final nested = dataMap[nestedKey];
      if (nested is Map) containers.add(asMap(nested));
    }
  }
  containers.add(root);
  for (final container in containers) {
    for (final key in keys) {
      if (!container.containsKey(key)) continue;
      final found = _mapList(container[key]);
      if (found.isNotEmpty) return found;
    }
  }
  if (data != null) {
    final fromData = _deepMapList(data);
    if (fromData.isNotEmpty) return fromData;
  }
  for (final container in containers) {
    final found = _deepMapList(container);
    if (found.isNotEmpty) return found;
  }
  return const [];
}

int? _extractTotal(Map<String, dynamic> json) {
  int? read(Map<String, dynamic> map, {bool allowGeneric = false}) {
    final keys = <String>[
      'total',
      'total_count',
      'totalCount',
      'total_num',
      'totalNum',
      'total_size',
      'totalSize',
      if (allowGeneric) ...['count', 'num'],
    ];
    for (final key in keys) {
      final n = _looseInt(map[key]);
      if (n != null && n >= 0) return n;
    }
    return null;
  }

  final data = json['data'];
  final rootMaps = <Map<String, dynamic>>[
    json,
    if (data is Map) asMap(data),
    if (data is Map) asMap(asMap(data)['page']),
    if (data is Map) asMap(asMap(data)['pagination']),
  ];
  for (final map in rootMaps) {
    final n = read(map, allowGeneric: true);
    if (n != null) return n;
  }
  final nestedMaps = <Map<String, dynamic>>[];
  void add(Object? value) {
    if (value is Map) {
      final map = asMap(value);
      if (map.isNotEmpty) nestedMaps.add(map);
    }
  }

  if (data is Map) add(asMap(data)['info']);
  if (data is List && data.isNotEmpty) {
    final first = data.first;
    if (first is Map) add(first);
    if (first is List && first.isNotEmpty) add(first.first);
  }
  add(json['info']);
  for (final map in nestedMaps) {
    final n = read(map);
    if (n != null) return n;
  }
  final direct = _looseInt(data);
  if (direct != null && direct >= 0) return direct;
  return null;
}

/// 广度优先（最多 4 层）找第一个命中 key 的标量值。
Object? _findFirstValue(
  Map<String, dynamic> root,
  List<String> normalizedKeys,
) {
  var frontier = <Object?>[root];
  var depth = 0;
  while (frontier.isNotEmpty && depth <= 4) {
    final next = <Object?>[];
    for (final node in frontier) {
      if (node is Map) {
        final map = asMap(node);
        for (final entry in map.entries) {
          if (!normalizedKeys.contains(_normKey(entry.key))) continue;
          final value = entry.value;
          if (value == null) continue;
          if (value is String && value.trim().isEmpty) continue;
          if (value is Map || value is List) continue;
          return value;
        }
        for (final value in map.values) {
          if (value is Map || value is List) next.add(value);
        }
      } else if (node is List) {
        for (final value in node) {
          if (value is Map || value is List) next.add(value);
        }
      }
    }
    frontier = next;
    depth++;
  }
  return null;
}

// ============================================================================
// 1. 更多版本（/audio/related）
// ============================================================================

class SongVersion {
  const SongVersion({required this.song, this.tags = const []});

  final Song song;

  /// 版本标签（如「伴奏」「Live」等，来自 audio_tags / remark）。
  final List<String> tags;

  /// 有 hash 才可送入主播放链路。
  bool get playable => song.hash.trim().isNotEmpty;

  String get dedupKey {
    final h = song.hash.trim().toLowerCase();
    return '$h|${song.albumAudioId ?? ''}|${song.title}|${song.artist}';
  }
}

List<String> _parseVersionTags(Map<String, dynamic> json) {
  final tags = <String>[];
  void add(Object? value) {
    final s = asString(value);
    if (s == null || s.length > 24) return;
    if (!tags.contains(s)) tags.add(s);
  }

  for (final key in const [
    'audio_tags',
    'audioTags',
    'tags',
    'tag_list',
    'tagList',
    'version_tags',
  ]) {
    final raw = json[key];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          final m = asMap(item);
          add(
            m['tag_name'] ??
                m['tagName'] ??
                m['name'] ??
                m['title'] ??
                m['tag'] ??
                m['text'],
          );
        } else {
          add(item);
        }
      }
    }
  }
  add(json['remark']);
  add(json['version']);
  add(json['tag_name']);
  add(json['tagName']);
  return tags;
}

/// 把 `/audio/related` 的单条版本容错映射为 [Song]。
SongVersion? parseSongVersion(Map<String, dynamic> json) {
  if (json.isEmpty) return null;

  final ori = asString(json['OriSongName']) ?? asString(json['ori_song_name']);
  final suffix = asString(json['Suffix']) ?? asString(json['suffix']);
  final oriTitle = ori == null || ori.isEmpty
      ? null
      : (suffix != null && suffix.isNotEmpty ? '$ori $suffix' : ori);
  final rawTitle =
      oriTitle ??
      asString(json['audio_name']) ??
      asString(json['audioName']) ??
      asString(json['songname']) ??
      asString(json['song_name']) ??
      asString(json['SongName']) ??
      asString(json['filename']) ??
      asString(json['FileName']) ??
      asString(json['name']);

  final albumAudioId =
      _validId(json['album_audio_id']) ??
      _validId(json['albumAudioId']) ??
      _validId(json['mixsongid']) ??
      _validId(json['mix_song_id']) ??
      _validId(json['mixSongId']) ??
      _validId(json['MixSongID']) ??
      _validId(json['audio_id']) ??
      _validId(json['audioId']) ??
      _validId(json['songid']) ??
      _validId(json['songId']) ??
      _validId(json['fileid']) ??
      _validId(json['id']);

  final hash =
      (asString(json['hash']) ??
              asString(json['Hash']) ??
              asString(json['FileHash']) ??
              asString(json['file_hash']) ??
              asString(json['hash_320']) ??
              asString(json['320hash']) ??
              asString(json['hash_flac']) ??
              asString(json['sqhash']) ??
              asString(json['sq_hash']) ??
              '')
          .trim();

  if (rawTitle == null && albumAudioId == null && hash.isEmpty) return null;

  final authorName =
      asString(json['author_name']) ??
      asString(json['authorName']) ??
      asString(json['singername']) ??
      asString(json['singer_name']) ??
      asString(json['SingerName']) ??
      asString(json['singerName']) ??
      asString(json['singer']);
  final artists = parseArtists(json, fallbackName: authorName);
  final joinedArtist = artists.map((artist) => artist.name).join(' / ');
  final artist = joinedArtist.isNotEmpty
      ? joinedArtist
      : (authorName ?? '未知艺人');
  final title = cleanSongTitle(
    rawTitle ?? '未知歌曲',
    artist: artist,
    artists: artists,
  );

  final albumMap = asMap(json['album_info'] ?? json['albumInfo']);
  final transParam = asMap(json['trans_param'] ?? json['transParam']);
  final coverRaw =
      _httpUrl(transParam['union_cover']) ??
      _httpUrl(transParam['unionCover']) ??
      _httpUrl(json['sizable_cover']) ??
      _httpUrl(json['sizableCover']) ??
      _httpUrl(json['cover']) ??
      _httpUrl(json['cover_url']) ??
      _httpUrl(json['img']) ??
      _httpUrl(json['image']) ??
      _httpUrl(json['thumb']) ??
      _httpUrl(albumMap['sizable_cover']);
  final albumId =
      _validId(json['album_id']) ??
      _validId(json['albumId']) ??
      _validId(albumMap['album_id']) ??
      _validId(albumMap['id']);
  final albumName =
      asString(json['album_name']) ??
      asString(json['albumName']) ??
      asString(json['albumname']) ??
      asString(albumMap['album_name']) ??
      asString(albumMap['name']);
  final duration =
      durationFromMilliseconds(json['timelength']) ??
      durationFromMilliseconds(json['timeLength']) ??
      durationFromMilliseconds(json['timelen']) ??
      _durationFromFlexible(json['duration']) ??
      durationFromSeconds(json['time_length']);

  final id = albumAudioId ?? hash;
  final song = Song(
    id: id.isEmpty ? (hash.isEmpty ? '' : hash) : id,
    title: title,
    rawTitle: rawTitle,
    artist: artist,
    hash: hash,
    albumId: albumId,
    albumAudioId: albumAudioId,
    albumName: albumName,
    coverUrl: coverRaw == null ? null : _normalizeImage(coverRaw),
    duration: duration,
    artists: artists,
  );
  return SongVersion(song: song, tags: _parseVersionTags(json));
}

/// 解析 `showDetail: true` 返回的总版本数；失败信封返回 null。
int? parseAudioRelatedTotal(Map<String, dynamic> json) {
  if (!isExtrasEnvelopeSuccess(json)) return null;
  return _extractTotal(json);
}

class AudioRelatedPage {
  const AudioRelatedPage({this.versions = const [], this.total});

  final List<SongVersion> versions;
  final int? total;

  bool get isEmpty => versions.isEmpty;
}

/// 解析 `showDetail: false` 返回的版本分页；失败信封返回 null。
AudioRelatedPage? parseAudioRelatedPage(Map<String, dynamic> json) {
  if (!isExtrasEnvelopeSuccess(json)) return null;
  var rawItems = _preferredMapList(json, const [
    'info',
    'list',
    'lists',
    'audio_list',
    'audioList',
    'audios',
    'songs',
    'items',
    'records',
    'song_list',
    'songList',
  ]);
  if (rawItems.isEmpty) {
    final data = json['data'];
    if (data is Map && _looksLikeVersionMap(asMap(data))) {
      rawItems = [asMap(data)];
    } else if (data is List && data.isNotEmpty && data.first is Map) {
      final first = asMap(data.first);
      if (_looksLikeVersionMap(first)) rawItems = [first];
    }
  }
  final versions = <SongVersion>[];
  final seen = <String>{};
  for (final raw in rawItems) {
    final version = parseSongVersion(raw);
    if (version == null) continue;
    if (seen.add(version.dedupKey)) versions.add(version);
  }
  return AudioRelatedPage(versions: versions, total: _extractTotal(json));
}

bool _looksLikeVersionMap(Map<String, dynamic> map) {
  for (final key in const [
    'audio_name',
    'audioName',
    'songname',
    'song_name',
    'hash',
    'FileHash',
    'album_audio_id',
    'albumAudioId',
    'mixsongid',
  ]) {
    if (map.containsKey(key)) return true;
  }
  return false;
}

// ============================================================================
// 2. MV（/kmr/audio/mv + /video/detail + /video/url）
// ============================================================================

class SongMvInfo {
  const SongMvInfo({
    this.videoId,
    this.name,
    this.singer,
    this.coverUrl,
    this.duration,
    this.hash,
    this.haveMp4,
    this.hot,
    this.playTimes,
    this.publishTime,
    this.remark,
  });

  final String? videoId;
  final String? name;
  final String? singer;
  final String? coverUrl;
  final Duration? duration;

  /// MV 列表自带 hash（若有）；取链前仍优先经 videoDetail 换更高清 hash。
  final String? hash;
  final int? haveMp4;
  final int? hot;
  final int? playTimes;
  final String? publishTime;
  final String? remark;

  bool get hasPlaybackTarget =>
      (videoId?.isNotEmpty ?? false) || (hash?.isNotEmpty ?? false);

  String get displayName {
    final n = name?.trim();
    return n == null || n.isEmpty ? 'MV' : n;
  }
}

SongMvInfo? _parseMvItem(Map<String, dynamic> json) {
  final videoId =
      _validId(json['video_id']) ??
      _validId(json['videoId']) ??
      _validId(json['id']);
  final hash =
      asString(json['hash']) ??
      asString(json['mv_hash']) ??
      asString(json['mvHash']) ??
      asString(json['video_hash']) ??
      asString(json['videoHash']) ??
      asString(json['file_hash']) ??
      asString(json['fileHash']);
  if (videoId == null && (hash == null || hash.isEmpty)) return null;

  final name =
      asString(json['mv_name']) ??
      asString(json['mvName']) ??
      asString(json['video_name']) ??
      asString(json['name']) ??
      asString(json['title']);
  final singer =
      asString(json['singer']) ??
      asString(json['singer_name']) ??
      asString(json['singername']) ??
      asString(json['author_name']) ??
      asString(json['authorName']);
  final coverRaw =
      _httpUrl(json['hdpic']) ??
      _httpUrl(json['hd_pic']) ??
      _httpUrl(json['thumb']) ??
      _httpUrl(json['cover']) ??
      _httpUrl(json['img']);

  return SongMvInfo(
    videoId: videoId,
    name: name,
    singer: singer,
    coverUrl: coverRaw == null ? null : _normalizeImage(coverRaw),
    duration: _durationFromFlexible(json['duration']),
    hash: hash,
    haveMp4: _looseInt(json['have_mp4'] ?? json['haveMp4']),
    hot: _looseInt(json['hot']),
    playTimes: _looseInt(json['play_times'] ?? json['playTimes']),
    publishTime: asString(json['publish_time'] ?? json['publishTime']),
    remark: asString(json['remark']),
  );
}

/// 解析 `/kmr/audio/mv` 响应。
///
/// Rust 透传的 data 为二维数组（按 album_audio_id 分组），也兼容一层数组 / Map。
/// 失败信封、空数据或无可用 id 的条目一律返回空列表。
List<SongMvInfo> parseAudioMvList(Map<String, dynamic> json) {
  if (!isExtrasEnvelopeSuccess(json)) return const [];

  final out = <SongMvInfo>[];
  // 统一递归：列表元素既可能是 MV 本体，也可能是「对象分组」（如
  // {`album_audio_id`: ..., `mv_list`: [...]} 或未知 key 包裹）；后者
  // 解析不出 id 时继续向下收集子容器，避免分组数组漏解析。
  void addNode(Object? node, int depth) {
    if (node == null || depth > 4) return;
    if (node is List) {
      for (final item in node) {
        addNode(item, depth + 1);
      }
      return;
    }
    if (node is! Map) return;
    final map = asMap(node);
    final direct = _parseMvItem(map);
    if (direct != null) {
      out.add(direct);
      return;
    }
    var handledKnown = false;
    for (final key in const [
      'data',
      'info',
      'list',
      'lists',
      'mvs',
      'mv_list',
      'mvList',
      'mv_info',
      'mvInfo',
      'items',
      'records',
    ]) {
      if (!map.containsKey(key)) continue;
      handledKnown = true;
      addNode(map[key], depth + 1);
    }
    if (handledKnown) return;
    // 未知 key 包裹的分组对象：兜底扫描嵌套容器。
    for (final value in map.values) {
      if (value is Map || value is List) addNode(value, depth + 1);
    }
  }

  final data = json['data'];
  if (data != null) {
    addNode(data, 0);
  } else {
    addNode(json, 0);
  }
  if (out.isEmpty) {
    for (final key in const ['info', 'list', 'mvs', 'mv_list', 'mvList']) {
      if (json.containsKey(key)) addNode(json[key], 0);
    }
  }

  final seen = <String>{};
  final deduped = <SongMvInfo>[];
  for (final mv in out) {
    final key = '${mv.videoId ?? ''}|${mv.hash ?? ''}|${mv.name ?? ''}';
    if (seen.add(key)) deduped.add(mv);
  }
  return deduped;
}

/// 从 `/video/detail` 响应提取可用于 `/video/url` 的 hash。
String? parseVideoDetailHash(Map<String, dynamic> json) {
  if (!isExtrasEnvelopeSuccess(json)) return null;
  final items = <Map<String, dynamic>>[];
  void collect(Object? node, int depth) {
    if (node == null || depth > 4) return;
    if (node is List) {
      for (final item in node) {
        collect(item, depth + 1);
      }
      return;
    }
    if (node is Map) {
      final map = asMap(node);
      if (map.isNotEmpty) items.add(map);
      for (final key in const ['data', 'info', 'list', 'video', 'videos']) {
        if (map.containsKey(key)) collect(map[key], depth + 1);
      }
    }
  }

  collect(json['data'], 0);
  if (items.isEmpty) collect(json, 0);
  for (final item in items) {
    for (final key in const [
      'hash',
      'video_hash',
      'videoHash',
      'mv_hash',
      'mvHash',
      'file_hash',
      'fileHash',
    ]) {
      final h = asString(item[key]);
      if (h != null && h.isNotEmpty) return h;
    }
    for (final boxKey in const ['h264', 'h265', 'mkv', 'video', 'files']) {
      final box = asMap(item[boxKey]);
      if (box.isEmpty) continue;
      for (final qualityKey in const [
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
      ]) {
        final h = asString(box[qualityKey]);
        if (h != null && h.isNotEmpty) return h;
      }
    }
  }
  return null;
}

/// 从 `/video/url` 响应提取第一个可用 http(s) 播放地址。
String? parseVideoUrl(Map<String, dynamic> json) {
  if (!isExtrasEnvelopeSuccess(json)) return null;
  String? findIn(Object? node, int depth) {
    if (node == null || depth > 5) return null;
    if (node is String) return _httpUrl(node);
    if (node is List) {
      for (final item in node) {
        final found = findIn(item, depth + 1);
        if (found != null) return found;
      }
      return null;
    }
    if (node is Map) {
      final map = asMap(node);
      for (final key in const [
        'url',
        'urls',
        'play_url',
        'playUrl',
        'play_urls',
        'playUrls',
        'backup_url',
        'backupUrl',
        'backup_urls',
        'backupUrls',
        'mp4_url',
        'mp4Url',
        'file_url',
        'fileUrl',
      ]) {
        if (!map.containsKey(key)) continue;
        final found = findIn(map[key], depth + 1);
        if (found != null) return found;
      }
      for (final value in map.values) {
        if (value is String) {
          final url = _httpUrl(value);
          if (url != null) return url;
        }
      }
      for (final value in map.values) {
        if (value is Map || value is List) {
          final found = findIn(value, depth + 1);
          if (found != null) return found;
        }
      }
    }
    return null;
  }

  final data = json['data'];
  if (data != null) {
    final fromData = findIn(data, 0);
    if (fromData != null) return fromData;
  }
  return findIn(json, 0);
}

// ============================================================================
// 3. 歌曲成绩单（/song/ranking + /song/ranking/filter）
// ============================================================================

class SongRankingItem {
  const SongRankingItem({
    this.rankId,
    this.rankName,
    this.rankNo,
    this.rankChange,
    this.period,
    this.date,
    this.score,
    this.extra,
  });

  final String? rankId;
  final String? rankName;
  final int? rankNo;
  final int? rankChange;
  final String? period;
  final String? date;
  final String? score;
  final String? extra;

  bool get isEmpty =>
      rankName == null &&
      rankNo == null &&
      period == null &&
      date == null &&
      score == null &&
      extra == null;

  String get dedupKey =>
      [rankId, rankName, rankNo, period, date, score, extra]
          .map((e) => e ?? '')
          .join('|');
}

class SongRankingPage {
  const SongRankingPage({this.items = const [], this.total});

  final List<SongRankingItem> items;
  final int? total;

  bool get isEmpty => items.isEmpty;
  bool get hasData => items.isNotEmpty || (total != null && total! > 0);
}

String? _formatDateValue(Object? value) {
  if (value == null) return null;
  final text = asString(value);
  if (text == null) return null;
  final numeric = int.tryParse(text);
  if (numeric != null && numeric > 1000000000) {
    final ms = numeric > 100000000000 ? numeric : numeric * 1000;
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)}';
  }
  return text;
}

SongRankingItem? _parseRankingItem(Map<String, dynamic> json) {
  if (json.isEmpty) return null;
  final rankName =
      asString(json['rank_name']) ??
      asString(json['rankName']) ??
      asString(json['billboard_name']) ??
      asString(json['billboardName']) ??
      asString(json['list_name']) ??
      asString(json['listName']) ??
      asString(json['rank_title']) ??
      asString(json['title']) ??
      asString(json['name']);
  final rankId =
      asString(json['rank_id']) ??
      asString(json['rankId']) ??
      asString(json['rank_cid']) ??
      asString(json['rankCid']) ??
      asString(json['billboard_id']) ??
      asString(json['id']);
  int? firstInt(List<String> keys) {
    for (final key in keys) {
      final n = _looseInt(json[key]);
      if (n != null) return n;
    }
    return null;
  }

  final rankNo = firstInt(const [
    'rank',
    'rank_no',
    'rankNo',
    'rank_num',
    'rankNum',
    'ranking',
    'max_rank',
    'maxRank',
    'highest_rank',
    'highestRank',
    'best_rank',
    'bestRank',
    'top_rank',
    'topRank',
    'position',
    'rank_pos',
    'sort',
  ]);
  final rankChange = firstInt(const [
    'rank_change',
    'rankChange',
    'rank_diff',
    'rankDiff',
    'change',
    'diff',
    'change_num',
    'changeNum',
    'rank_up',
    'rankUp',
  ]);
  final period =
      asString(json['rank_period']) ??
      asString(json['rankPeriod']) ??
      asString(json['period']) ??
      asString(json['issue']) ??
      asString(json['vol']) ??
      asString(json['stage']) ??
      asString(json['term']) ??
      asString(json['week']) ??
      asString(json['rank_time']) ??
      asString(json['rankTime']);
  final dateRaw =
      json['rank_date'] ??
      json['rankDate'] ??
      json['date'] ??
      json['time'] ??
      json['on_time'] ??
      json['onTime'] ??
      json['update_time'] ??
      json['updateTime'] ??
      json['stat_date'] ??
      json['statDate'] ??
      json['day'] ??
      json['publish_date'] ??
      json['publishDate'];
  final date = _formatDateValue(dateRaw);
  final scoreRaw =
      json['score'] ??
      json['rank_score'] ??
      json['rankScore'] ??
      json['hot'] ??
      json['hot_value'] ??
      json['hotValue'] ??
      json['exponent'] ??
      json['index'] ??
      json['value'] ??
      json['play_count'] ??
      json['playCount'];
  final score = scoreRaw == null ? null : asString(scoreRaw);
  final extra =
      asString(json['rank_desc']) ??
      asString(json['rankDesc']) ??
      asString(json['desc']) ??
      asString(json['remark']) ??
      asString(json['tag']);

  if (rankName == null &&
      rankNo == null &&
      period == null &&
      date == null &&
      score == null) {
    return null;
  }
  return SongRankingItem(
    rankId: rankId,
    rankName: rankName,
    rankNo: rankNo,
    rankChange: rankChange,
    period: period,
    date: date,
    score: score,
    extra: extra,
  );
}

List<Map<String, dynamic>> _nestedRankingItems(Map<String, dynamic> json) {
  for (final key in const [
    'history',
    'records',
    'list',
    'items',
    'rank_list',
    'rankList',
    'rank_records',
    'rankRecords',
  ]) {
    final raw = json[key];
    if (raw is List) {
      final found = _mapList(raw);
      if (found.isNotEmpty) return found;
    }
  }
  return const [];
}

/// 解析成绩单概览 / 分页明细；失败信封返回 null。
SongRankingPage? parseSongRankingPage(Map<String, dynamic> json) {
  if (!isExtrasEnvelopeSuccess(json)) return null;
  var rawItems = _preferredMapList(json, const [
    'info',
    'list',
    'lists',
    'rank_list',
    'rankList',
    'ranks',
    'rankings',
    'ranking',
    'items',
    'records',
    'song_rank_list',
    'songRankList',
    'rank_infos',
    'rankInfos',
  ]);
  if (rawItems.isEmpty) {
    final data = json['data'];
    if (data is Map) {
      final dataMap = asMap(data);
      final single = _parseRankingItem(dataMap);
      if (single != null) {
        rawItems = [dataMap];
      } else {
        final mapValues = dataMap.values
            .whereType<Map>()
            .map(asMap)
            .where((m) => m.isNotEmpty)
            .toList();
        if (mapValues.isNotEmpty) rawItems = mapValues;
      }
    }
  }

  final items = <SongRankingItem>[];
  final seen = <String>{};
  void addItem(SongRankingItem? item) {
    if (item == null || item.isEmpty) return;
    if (seen.add(item.dedupKey)) items.add(item);
  }

  for (final raw in rawItems) {
    final item = _parseRankingItem(raw);
    final nested = _nestedRankingItems(raw);
    // 聚合壳（只有榜单名 / 无具体名次与日期，内部带 history 明细）→ 展开明细
    // 并继承榜单名与 ID；若条目自身已有名次则按单条记录保留。
    final isAggregateShell =
        nested.isNotEmpty &&
        (item == null ||
            (item.rankNo == null && item.date == null && item.score == null));
    if (isAggregateShell) {
      final parentName =
          item?.rankName ??
          asString(raw['rank_name']) ??
          asString(raw['rankName']) ??
          asString(raw['name']) ??
          asString(raw['title']);
      final parentId =
          item?.rankId ??
          asString(raw['rank_id']) ??
          asString(raw['rankId']) ??
          asString(raw['id']);
      for (final n in nested) {
        final merged = Map<String, dynamic>.of(n);
        merged['rank_name'] ??= parentName;
        merged['rank_id'] ??= parentId;
        addItem(_parseRankingItem(merged));
      }
      continue;
    }
    if (item != null) addItem(item);
  }
  return SongRankingPage(items: items, total: _extractTotal(json));
}

// ============================================================================
// 4. 特权 / 音质（/privilege/lite）
// ============================================================================

int _privilegeQualityRank(String quality) {
  switch (quality.toLowerCase().trim()) {
    case 'viper_tape':
      return 90;
    case 'viper_clear':
      return 85;
    case 'viper_atmos':
      return 80;
    case 'dsd':
      return 75;
    case 'multichannel':
      return 70;
    case 'high':
      return 60;
    case 'flac':
      return 50;
    case 'ape':
      return 45;
    case 'wav':
      return 44;
    case '320':
      return 30;
    case 'ogg':
      return 25;
    case '128':
      return 20;
    default:
      return 10;
  }
}

String privilegeQualityLabel(String quality) {
  switch (quality.toLowerCase().trim()) {
    case '128':
      return '标准';
    case '320':
      return '高品';
    case 'flac':
      return '无损';
    case 'high':
      return 'Hi-Res';
    case 'viper_atmos':
      return '蝰蛇全景声';
    case 'viper_clear':
      return '蝰蛇超清';
    case 'viper_tape':
      return '蝰蛇母带';
    case 'dsd':
      return 'DSD';
    case 'multichannel':
      return '多轨';
    case 'ape':
      return 'APE';
    case 'wav':
      return 'WAV';
    case 'ogg':
      return 'OGG';
    default:
      return quality.trim().isEmpty ? '未知音质' : quality.trim().toUpperCase();
  }
}

class SongPrivilegeQuality {
  const SongPrivilegeQuality({
    required this.quality,
    this.privilege,
    this.status,
    this.payType,
  });

  final String quality;
  final int? privilege;
  final int? status;
  final int? payType;

  /// 酷狗权限标识通常 8=免费，10=VIP/付费。
  bool get isFree => privilege == 8;
  bool get needsVip => privilege != null && privilege != 8;

  String get label => privilegeQualityLabel(quality);
  int get rank => _privilegeQualityRank(quality);
}

class SongPrivilege {
  const SongPrivilege({
    this.privilege,
    this.quality,
    this.status,
    this.payType,
    this.price,
    this.qualities = const [],
  });

  final int? privilege;
  final String? quality;
  final int? status;
  final int? payType;
  final int? price;
  final List<SongPrivilegeQuality> qualities;

  bool get hasData =>
      privilege != null ||
      (quality?.isNotEmpty ?? false) ||
      qualities.isNotEmpty;

  bool get isFree => privilege == 8;
  bool get needsVip => privilege != null && privilege != 8;

  String? get tierLabel {
    final value = privilege;
    if (value == null) return null;
    if (value == 8) return '免费';
    if (value == 10) return 'VIP';
    return value > 8 ? 'VIP' : '付费';
  }

  /// 所有可用音质标签，按档位从高到低去重。
  List<String> get qualityLabels {
    final entries = <(int, String)>[];
    for (final q in qualities) {
      entries.add((q.rank, q.label));
    }
    final mainQuality = quality?.trim();
    if (qualities.isEmpty && mainQuality != null && mainQuality.isNotEmpty) {
      entries.add((
        _privilegeQualityRank(mainQuality),
        privilegeQualityLabel(mainQuality),
      ));
    }
    entries.sort((a, b) => b.$1.compareTo(a.$1));
    final out = <String>[];
    for (final entry in entries) {
      if (!out.contains(entry.$2)) out.add(entry.$2);
    }
    return out;
  }

  /// 详情页头部展示的精简徽标：会员/免费标识 + 最高 2 个音质。
  List<String> get badges {
    final out = <String>[];
    final tier = tierLabel;
    if (tier != null) out.add(tier);
    for (final label in qualityLabels.take(2)) {
      if (!out.contains(label)) out.add(label);
    }
    return out;
  }
}

SongPrivilegeQuality? _parsePrivilegeQuality(Map<String, dynamic> json) {
  final quality =
      asString(json['quality']) ??
      asString(json['quality_type']) ??
      asString(json['qualityType']);
  final privilege = _looseInt(json['privilege']);
  if (quality == null && privilege == null) return null;
  return SongPrivilegeQuality(
    quality: quality ?? '',
    privilege: privilege,
    status: _looseInt(json['status']),
    payType: _looseInt(json['pay_type'] ?? json['payType']),
  );
}

bool _looksLikePrivilege(Map<String, dynamic> map) =>
    map.containsKey('privilege') ||
    map.containsKey('relate_goods') ||
    map.containsKey('relateGoods') ||
    map.containsKey('quality') ||
    map.containsKey('hash');

int? _bestPrivilegeFromQualities(List<SongPrivilegeQuality> qualities) {
  for (final q in qualities) {
    if (q.privilege != null) return q.privilege;
  }
  return null;
}

/// 解析 `/privilege/lite` 响应（data 可能为数组或 info 包裹）；失败返回 null。
SongPrivilege? parsePrivilegeLite(
  Map<String, dynamic> json, {
  String? hash,
}) {
  if (!isExtrasEnvelopeSuccess(json)) return null;

  final items = <Map<String, dynamic>>[];
  void addItem(Object? value) {
    if (value is Map) {
      final map = asMap(value);
      if (map.isNotEmpty) items.add(map);
    }
  }

  void addList(Object? value) {
    if (value is List) {
      for (final item in value) {
        addItem(item);
      }
    } else if (value is Map) {
      addItem(value);
    }
  }

  final data = json['data'];
  if (data is List) {
    addList(data);
  } else if (data is Map) {
    final dataMap = asMap(data);
    for (final key in const ['info', 'list', 'privilege', 'privileges', 'data']) {
      if (dataMap.containsKey(key)) addList(dataMap[key]);
    }
    if (items.isEmpty && _looksLikePrivilege(dataMap)) addItem(dataMap);
  }
  if (items.isEmpty) {
    for (final key in const ['info', 'list', 'privilege', 'privileges']) {
      if (json.containsKey(key)) addList(json[key]);
    }
  }
  if (items.isEmpty && _looksLikePrivilege(json)) items.add(json);
  if (items.isEmpty) return null;

  var primary = items.first;
  final wantedHash = hash?.trim().toLowerCase();
  if (wantedHash != null && wantedHash.isNotEmpty) {
    for (final item in items) {
      final h = asString(item['hash'])?.trim().toLowerCase();
      if (h == wantedHash) {
        primary = item;
        break;
      }
    }
  }

  final qualities = <SongPrivilegeQuality>[];
  final seenQuality = <String>{};
  void addQuality(Object? raw) {
    if (raw is! Map) return;
    final q = _parsePrivilegeQuality(asMap(raw));
    if (q == null) return;
    final key = q.quality.toLowerCase();
    if (seenQuality.add(key)) qualities.add(q);
  }

  // relate_goods 递归包含同结构的其他音质商品，最多遍历 40 项防御环。
  final pending = <Map<String, dynamic>>[primary];
  var guard = 0;
  while (pending.isNotEmpty && guard++ < 40) {
    final item = pending.removeAt(0);
    addQuality(item);
    for (final key in const [
      'relate_goods',
      'relateGoods',
      'goods',
      'qualities',
    ]) {
      final list = item[key];
      if (list is List) {
        for (final raw in list) {
          if (raw is! Map) continue;
          final good = asMap(raw);
          addQuality(good);
          pending.add(good);
        }
      }
    }
  }
  qualities.sort((a, b) => b.rank.compareTo(a.rank));

  final mainQuality = asString(primary['quality']);
  final privilege = _looseInt(
    primary['privilege'] ?? primary['privilege_type'] ?? primary['privilegeType'],
  );
  final result = SongPrivilege(
    privilege: privilege ?? _bestPrivilegeFromQualities(qualities),
    quality: mainQuality,
    status: _looseInt(primary['status']),
    payType: _looseInt(primary['pay_type'] ?? primary['payType']),
    price: _looseInt(primary['price']),
    qualities: qualities,
  );
  return result.hasData ? result : null;
}

// ============================================================================
// 5. K 歌 / 伴奏（/audio/accompany/matching + /audio/ktv/total）
// ============================================================================

class SongAccompanyInfo {
  const SongAccompanyInfo({
    this.songId,
    this.songHash,
    this.singerName,
    this.fileName,
    this.matched = false,
  });

  final int? songId;
  final String? songHash;
  final String? singerName;
  final String? fileName;
  final bool matched;

  bool get hasData =>
      matched ||
      (songId != null && songId! > 0) ||
      (songHash?.isNotEmpty ?? false) ||
      (singerName?.isNotEmpty ?? false) ||
      (fileName?.isNotEmpty ?? false);
}

/// 解析伴奏匹配响应（用于展示匹配状态 + 给 K 歌总数接口补参数）。
SongAccompanyInfo? parseAccompanyMatching(Map<String, dynamic> json) {
  if (!isExtrasEnvelopeSuccess(json)) return null;

  final data = json['data'];
  Map<String, dynamic> scope = json;
  var hasPayload = false;
  if (data is Map) {
    final dataMap = asMap(data);
    if (dataMap.isNotEmpty) {
      scope = dataMap;
      hasPayload = true;
    }
  } else if (data is List) {
    final list = _mapList(data);
    if (list.isNotEmpty) {
      scope = list.first;
      hasPayload = true;
    }
  } else if (data is String && data.trim().isNotEmpty) {
    hasPayload = true;
  } else if (data == null) {
    // 真实通道会先解包 {status, data}：解开后根对象就是 data 本体。
    // 去掉信封字段后仍有任意非空内容即视为命中匹配信息（字段名可能未知）。
    const envelopeKeys = {
      'status',
      'error_code',
      'err_code',
      'errcode',
      'errorCode',
      'errCode',
      'errmsg',
      'err_msg',
      'message',
      'error',
      'msg',
    };
    hasPayload = json.entries.any(
      (entry) => !envelopeKeys.contains(entry.key) && entry.value != null,
    );
  }

  final songId = _looseInt(
    _findFirstValue(scope, const ['songid']) ??
        _findFirstValue(json, const ['songid']),
  );
  final songHash = asString(
    _findFirstValue(scope, const ['songhash']) ??
        _findFirstValue(json, const ['songhash']),
  );
  final singerName = asString(
    _findFirstValue(scope, const ['singername']) ??
        _findFirstValue(json, const ['singername']),
  );
  final fileName = asString(
    _findFirstValue(scope, const ['filename']) ??
        _findFirstValue(json, const ['filename']),
  );
  final hasAnyField =
      (songId != null && songId > 0) ||
      songHash != null ||
      singerName != null ||
      fileName != null;
  if (!hasPayload && !hasAnyField) return null;
  return SongAccompanyInfo(
    songId: songId,
    songHash: songHash,
    singerName: singerName,
    fileName: fileName,
    matched: true,
  );
}

/// 解析 K 歌总数；失败信封或无法解析返回 null。
int? parseAudioKtvTotal(Map<String, dynamic> json) {
  if (!isExtrasEnvelopeSuccess(json)) return null;
  final data = json['data'];
  if (data is num || data is String) {
    final direct = _looseInt(data);
    if (direct != null && direct >= 0) return direct;
  }
  for (final key in const [
    'total',
    'totalnum',
    'ktvtotal',
    'opusnum',
    'opusnumtotal',
    'ktvcount',
    'ktvnum',
    'totalcount',
    'count',
    'num',
  ]) {
    final n = _looseInt(_findFirstValue(json, [key]));
    if (n != null && n >= 0) return n;
  }
  return null;
}

// ============================================================================
// 6. 歌曲 / 歌手图片（/images + /images/audio）
// ============================================================================

class SongImageItem {
  const SongImageItem({required this.url, this.caption});

  final String url;
  final String? caption;
}

void _collectImageItems(
  Object? node,
  List<SongImageItem> out,
  Set<String> seen, {
  String? caption,
  int depth = 0,
  int limit = 16,
}) {
  if (node == null || depth > 6 || out.length >= limit) return;
  if (node is List) {
    for (final item in node) {
      _collectImageItems(
        item,
        out,
        seen,
        caption: caption,
        depth: depth + 1,
        limit: limit,
      );
      if (out.length >= limit) return;
    }
    return;
  }
  if (node is! Map) return;
  final map = asMap(node);
  final ownCaption =
      asString(map['author_name']) ??
      asString(map['authorName']) ??
      asString(map['singer_name']) ??
      asString(map['singerName']) ??
      asString(map['album_name']) ??
      asString(map['albumName']) ??
      asString(map['name']) ??
      caption;

  String? direct;
  for (final key in const [
    'sizable_portrait',
    'sizablePortrait',
    'sizable_cover',
    'sizableCover',
    'portrait',
    'cover',
    'img',
    'image',
    'pic',
    'hdpic',
    'hd_pic',
    'thumb',
  ]) {
    final raw = _httpUrl(map[key]);
    if (raw != null) {
      direct = _normalizeImage(raw);
      break;
    }
  }
  if (direct != null && seen.add(direct)) {
    out.add(SongImageItem(url: direct, caption: ownCaption));
  }
  for (final value in map.values) {
    if (value is Map || value is List) {
      _collectImageItems(
        value,
        out,
        seen,
        caption: ownCaption,
        depth: depth + 1,
        limit: limit,
      );
      if (out.length >= limit) return;
    }
  }
}

/// 解析 `/images` 或 `/images/audio` 响应中的图片地址；失败/空返回空列表。
List<SongImageItem> parseSongImageList(
  Map<String, dynamic> json, {
  int limit = 16,
}) {
  if (!isExtrasEnvelopeSuccess(json)) return const [];
  final out = <SongImageItem>[];
  final seen = <String>{};
  final scope = json.containsKey('data') ? json['data'] : json;
  _collectImageItems(scope, out, seen, limit: limit);
  return out;
}
