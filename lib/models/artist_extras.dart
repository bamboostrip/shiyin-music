/// 歌手页增强（关注新歌 / 写真 / 视频 / 荣誉 / 歌手列表）的容错解析模型。
///
/// 对应接口在 MusicApi 中均为 Raw 透传：
/// - 传输层会把 {status, data} 里结构化的 data 解包成根（Map 原样、List
///   由 _asRawMap 重新包成 {'data': raw}），因此同一接口可能以「已解包
///   Map」「裸信封 Map」「{'data': List}」三种形态到达解析器；
/// - 失败时可能返回原始失败信封（含 status / err_code / error 等）而不
///   抛异常，这里返回 null 让 UI 区分「空数据」与「失败」；
/// - 字段命名 snake_case / camelCase / 字符串与数字混用，统一做多候选 key
///   兜底；字段级解析失败返回空值，不向上抛异常。
library;

import 'music_models.dart';

// ============================================================================
// 通用工具
// ============================================================================

/// 透传读接口成功信封判定（与 MusicApi._ensureWriteSuccess 同口径）：
/// status 为 1/200 或缺省，且 err_code / error_code / errcode /
/// errorCode / errCode 错误码为 0 或缺省。
bool isArtistExtrasEnvelopeSuccess(Map<String, dynamic> json) {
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

String _normKey(String key) =>
    key.toLowerCase().replaceAll('_', '').replaceAll('-', '');

/// 把 map 的 key 归一化为「小写且去掉下划线/连字符」，同一归一化 key 只保留
/// 首个出现的值（与原字段顺序一致）。
Map<String, dynamic> _normalizeKeys(Map<dynamic, dynamic> map) {
  final out = <String, dynamic>{};
  for (final entry in map.entries) {
    out.putIfAbsent(_normKey(entry.key.toString()), () => entry.value);
  }
  return out;
}

/// 取首个非空标量值（跳过 List/Map）。
Object? _pickValue(Map<String, dynamic> norm, List<String> keys) {
  for (final key in keys) {
    final value = norm[_normKey(key)];
    if (value == null || value is Map || value is List) continue;
    if (value.toString().trim().isEmpty) continue;
    return value;
  }
  return null;
}

String? _pick(Map<String, dynamic> norm, List<String> keys) =>
    asString(_pickValue(norm, keys));

/// 解析布尔/0-1 开关；缺失返回 null。
bool? _pickBool(Map<String, dynamic> norm, List<String> keys) {
  for (final key in keys) {
    final value = norm[_normKey(key)];
    if (value == null || value is Map || value is List) continue;
    if (value is bool) return value;
    if (value is num) return value != 0;
    final text = value.toString().trim().toLowerCase();
    if (text.isEmpty) continue;
    if (text == 'true' || text == 'yes') return true;
    if (text == 'false' || text == 'no') return false;
    final numeric = int.tryParse(text);
    if (numeric != null) return numeric != 0;
  }
  return null;
}

/// 取 data 载荷：若存在结构化 data 则用它，否则用根对象本身（已解包形态）。
Object? _payloadOf(Map<String, dynamic> json) {
  final data = json['data'];
  if (data is List || data is Map) return data;
  return json;
}

/// 从载荷里按候选 key 找列表；也支持列表被包在一层 Map 里。
List<dynamic> _extractList(dynamic payload, List<String> listKeys) {
  if (payload is List) return payload;
  if (payload is! Map) return const [];
  final norm = _normalizeKeys(asMap(payload));
  for (final key in listKeys) {
    final value = norm[_normKey(key)];
    if (value is List) return value;
    if (value is Map) {
      final nestedNorm = _normalizeKeys(asMap(value));
      for (final nestedKey in const [
        'info',
        'list',
        'data',
        'items',
        'result',
      ]) {
        final nested = nestedNorm[_normKey(nestedKey)];
        if (nested is List) return nested;
      }
    }
  }
  return const [];
}

/// 候选 key 都没命中时，兜底找第一个「元素含 Map」的列表。
List<dynamic> _firstListOfMaps(
  dynamic payload, {
  Set<String> excludeKeys = const {},
}) {
  if (payload is List) return payload;
  if (payload is! Map) return const [];
  final map = asMap(payload);
  for (final entry in map.entries) {
    if (excludeKeys.contains(_normKey(entry.key))) continue;
    final value = entry.value;
    if (value is List &&
        value.isNotEmpty &&
        value.any((element) => element is Map)) {
      return value;
    }
  }
  for (final entry in map.entries) {
    if (excludeKeys.contains(_normKey(entry.key))) continue;
    final value = entry.value;
    if (value is Map) {
      final nested = _firstListOfMaps(value, excludeKeys: excludeKeys);
      if (nested.isNotEmpty) return nested;
    }
  }
  return const [];
}

/// 图片地址容错：支持 {size} 占位符、协议相对地址；只接受 http(s) 地址。
String? _imageUrlFrom(Object? value) {
  if (value is Map) {
    final norm = _normalizeKeys(asMap(value));
    return _imageUrlFrom(
      _pickValue(norm, const [
        'sizable_image',
        'sizableimage',
        'image_url',
        'imageurl',
        'img_url',
        'imgurl',
        'url',
        'file',
        'src',
        'cover',
      ]),
    );
  }
  if (value is! String && value is! num) return null;
  final text = asString(value);
  if (text == null) return null;
  var url = normalizeImageUrl(text) ?? text;
  if (url.startsWith('//')) url = 'https:$url';
  final lower = url.toLowerCase();
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
    return null;
  }
  return url;
}

/// 日期/时间容错：4 位数字视为年份；10/13 位时间戳格式化为 yyyy-MM-dd；
/// 其余文本原样返回。
String? _formatDateValue(Object? value) {
  if (value == null || value is Map || value is List) return null;
  final text = asString(value);
  if (text == null) return null;
  final numeric = int.tryParse(text);
  if (numeric != null && numeric > 0 && text.length >= 9) {
    final ms = text.length >= 12 ? numeric : numeric * 1000;
    DateTime? dt;
    try {
      dt = DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {
      dt = null;
    }
    if (dt != null) {
      final month = dt.month.toString().padLeft(2, '0');
      final day = dt.day.toString().padLeft(2, '0');
      final year = dt.year.toString();
      return '$year-$month-$day';
    }
  }
  return text;
}

/// 把歌曲条目归一化为 Song.fromSearch 可识别的字段（与搜索 Raw 解析同构）。
Map<String, dynamic> _normalizeSongMap(Map<String, dynamic> raw) {
  final out = Map<String, dynamic>.of(raw);
  final norm = _normalizeKeys(raw);
  void alias(String target, List<String> keys) {
    final existing = out[target];
    if (existing != null && existing.toString().trim().isNotEmpty) return;
    final value = _pickValue(norm, keys);
    if (value != null) out[target] = value;
  }

  alias('MixSongID', const [
    'mixsongid',
    'mix_song_id',
    'emixsongid',
    'emix_song_id',
    'songid',
    'audio_id',
    'audioid',
    'album_audio_id',
    'albumaudioid',
    'fileid',
    'file_id',
  ]);
  alias('FileHash', const [
    'filehash',
    'file_hash',
    'hash',
    'hash_320',
    'hash320',
    'hash_flac',
    'hashflac',
  ]);
  alias('OriSongName', const ['orisongname', 'ori_song_name']);
  alias('Suffix', const ['suffix']);
  alias('SongName', const [
    'songname',
    'song_name',
    'audioname',
    'audio_name',
    'filename',
    'file_name',
    'name',
    'title',
  ]);
  alias('FileName', const ['filename', 'file_name']);
  alias('Image', const [
    'image',
    'sizable_cover',
    'sizablecover',
    'img',
    'cover',
    'cover_url',
    'pic',
  ]);
  alias('AlbumID', const ['albumid', 'album_id']);
  alias('AlbumName', const ['albumname', 'album_name']);
  alias('SingerName', const [
    'singername',
    'singer_name',
    'author_name',
    'authorname',
    'singer',
  ]);
  if (out['Duration'] == null && out['timelen'] == null) {
    final ms = _pickValue(norm, const [
      'timelength',
      'timelen',
      'duration_ms',
      'durationms',
    ]);
    if (ms != null) {
      out['timelen'] = ms;
    } else {
      final seconds = _pickValue(norm, const ['duration', 'time_length']);
      if (seconds != null) out['Duration'] = seconds;
    }
  }
  return out;
}

/// 解析歌曲条目为 Song；无 hash 时返回 null（不可播放但可展示歌名）。
Song? _songFromRawMap(Map<String, dynamic> raw) {
  try {
    final song = Song.fromSearch(_normalizeSongMap(raw));
    if (song.hash.isEmpty) return null;
    return song;
  } catch (_) {
    return null;
  }
}

String? _songDisplayName(Map<String, dynamic> raw) {
  final norm = _normalizeKeys(raw);
  return _pick(norm, const [
    'orisongname',
    'ori_song_name',
    'songname',
    'song_name',
    'audioname',
    'audio_name',
    'filename',
    'file_name',
    'name',
    'title',
  ]);
}

// ============================================================================
// 1. 关注新歌（/artist/follow/newsongs）
// ============================================================================

/// 关注新歌的一个专辑分组（或平铺歌曲条目）。
class ArtistFollowNewSongGroup {
  const ArtistFollowNewSongGroup({
    this.albumId = '',
    this.albumName = '',
    this.authorName = '',
    this.authorId,
    this.coverUrl,
    this.publishTime,
    this.songs = const [],
    this.songNames = const [],
    this.songCount = 0,
  });

  final String albumId;
  final String albumName;
  final String authorName;
  final String? authorId;
  final String? coverUrl;
  final String? publishTime;

  /// 可播放的歌曲（已映射为 Song，按 hash 去重）。
  final List<Song> songs;

  /// 全部新歌名（含无法映射为可播放歌曲的条目，用于只读展示）。
  final List<String> songNames;
  final int songCount;

  String get displayTitle {
    if (albumName.trim().isNotEmpty) return albumName.trim();
    if (songs.isNotEmpty) return songs.first.title;
    if (songNames.isNotEmpty) return songNames.first;
    if (authorName.trim().isNotEmpty) return authorName.trim();
    return '新歌';
  }

  String get dedupKey {
    if (albumId.isNotEmpty) return 'album:$albumId';
    final firstKey = songs.isNotEmpty
        ? songs.first.hash
        : (songNames.isNotEmpty ? songNames.first : '');
    return 'name:$albumName|$firstKey';
  }
}

/// 关注新歌分页结果（游标为 last_album_id）。
class ArtistFollowNewSongsPage {
  const ArtistFollowNewSongsPage({
    this.groups = const [],
    this.lastAlbumId = 0,
    this.hasMore = false,
    this.rawCount = 0,
  });

  final List<ArtistFollowNewSongGroup> groups;
  final int lastAlbumId;
  final bool hasMore;
  final int rawCount;
}

/// 解析关注新歌；失败信封返回 null（空数据返回空分组页）。
ArtistFollowNewSongsPage? parseArtistFollowNewsongs(
  Map<String, dynamic> json, {
  int requestedLastAlbumId = 0,
  int pageSize = 30,
}) {
  if (!isArtistExtrasEnvelopeSuccess(json)) return null;
  final payload = _payloadOf(json);
  const listKeys = [
    'info',
    'list',
    'albums',
    'album_list',
    'albumlist',
    'new_songs',
    'newsongs',
    'new_song',
    'song_list',
    'songlist',
    'songs',
    'data',
    'items',
    'result',
  ];
  var items = _extractList(payload, listKeys);
  if (items.isEmpty) {
    items = _firstListOfMaps(
      payload,
      excludeKeys: const {
        'type',
        'types',
        'sextype',
        'sextypes',
        'musician',
        'musicians',
      },
    );
  }
  final groups = <ArtistFollowNewSongGroup>[];
  var lastItemAlbumId = 0;
  for (final raw in items) {
    if (raw is! Map) continue;
    final group = _parseFollowGroup(asMap(raw));
    if (group == null) continue;
    final existingIndex = group.albumId.isNotEmpty
        ? groups.indexWhere((existing) => existing.albumId == group.albumId)
        : -1;
    if (existingIndex >= 0) {
      groups[existingIndex] = _mergeFollowGroup(groups[existingIndex], group);
    } else {
      groups.add(group);
    }
    final parsedId = int.tryParse(group.albumId);
    if (parsedId != null && parsedId > 0) lastItemAlbumId = parsedId;
  }

  final normPayload = _normalizeKeys(asMap(payload));
  final normRoot = _normalizeKeys(json);
  final cursorKeys = const [
    'last_album_id',
    'last_albumid',
    'lastalbumid',
    'last_album',
    'cursor',
    'next_cursor',
    'nextcursor',
  ];
  final cursorText =
      _pick(normPayload, cursorKeys) ?? _pick(normRoot, cursorKeys);
  final parsedCursor = asInt(cursorText) ?? 0;
  final nextCursor = parsedCursor > 0 ? parsedCursor : lastItemAlbumId;

  final moreKeys = const [
    'has_next',
    'hasnext',
    'has_more',
    'hasmore',
    'more',
    'is_more',
    'ismore',
  ];
  final explicitMore =
      _pickBool(normPayload, moreKeys) ?? _pickBool(normRoot, moreKeys);
  final total = asInt(
    _pick(normPayload, const ['total', 'total_count', 'totalcount']) ??
        _pick(normRoot, const ['total', 'total_count', 'totalcount']),
  );

  var hasMore = false;
  if (nextCursor > 0 &&
      nextCursor != requestedLastAlbumId &&
      items.isNotEmpty) {
    if (explicitMore != null) {
      hasMore = explicitMore;
    } else if (pageSize > 0 && items.length >= pageSize) {
      hasMore = true;
    } else if (total != null && total > 0) {
      hasMore = groups.length < total;
    }
  }

  return ArtistFollowNewSongsPage(
    groups: List<ArtistFollowNewSongGroup>.unmodifiable(groups),
    lastAlbumId: nextCursor,
    hasMore: hasMore,
    rawCount: items.length,
  );
}

ArtistFollowNewSongGroup? _parseFollowGroup(Map<String, dynamic> raw) {
  var map = raw;
  final nestedAlbum =
      raw['album'] ??
      raw['album_info'] ??
      raw['albumInfo'] ??
      raw['album_data'];
  if (nestedAlbum is Map) {
    map = {...asMap(nestedAlbum), ...raw};
  }
  final norm = _normalizeKeys(map);

  const nestedKeys = [
    'songs',
    'song_list',
    'songlist',
    'song_info',
    'songinfo',
    'song_infos',
    'audios',
    'audio_list',
    'audiolist',
    'new_songs',
    'newsongs',
    'new_song',
    'newsong',
    'music_list',
    'musiclist',
    'list',
    'info',
    'items',
  ];
  var nested = const <dynamic>[];
  for (final key in nestedKeys) {
    final value = norm[_normKey(key)];
    if (value is List && value.isNotEmpty) {
      nested = value;
      break;
    }
  }

  final albumId = _pick(norm, const ['album_id', 'albumid']) ?? '';
  final albumName =
      _pick(norm, const ['album_name', 'albumname', 'album_title']) ?? '';
  var authorName =
      _pick(norm, const [
        'author_name',
        'authorname',
        'singer_name',
        'singername',
        'artist_name',
        'artistname',
        'singer',
      ]) ??
      '';
  final authorId = _pick(norm, const [
    'author_id',
    'authorid',
    'singer_id',
    'singerid',
    'singer_id_new',
    'artist_id',
  ]);
  var coverUrl = _imageUrlFrom(
    _pickValue(norm, const [
      'sizable_cover',
      'sizablecover',
      'cover',
      'cover_url',
      'coverurl',
      'img',
      'image',
      'pic',
      'sizable_image',
    ]),
  );
  final publishTime = _formatDateValue(
    _pickValue(norm, const [
      'publish_time',
      'publishtime',
      'publish_date',
      'publishdate',
      'release_time',
      'releasetime',
      'release_date',
      'releasedate',
    ]),
  );
  final declaredCount =
      asInt(
        _pick(norm, const [
          'song_count',
          'songcount',
          'song_num',
          'songnum',
          'new_song_count',
          'newsongcount',
        ]),
      ) ??
      0;

  final songs = <Song>[];
  final seenHashes = <String>{};
  final songNames = <String>[];
  void addSongItem(dynamic item) {
    if (item is String) {
      final title = asString(item);
      if (title != null && !songNames.contains(title)) songNames.add(title);
      return;
    }
    if (item is! Map) return;
    final itemMap = asMap(item);
    final title = _songDisplayName(itemMap);
    if (title != null && !songNames.contains(title)) songNames.add(title);
    final song = _songFromRawMap(itemMap);
    if (song != null && seenHashes.add(song.hash)) songs.add(song);
  }

  if (nested.isNotEmpty) {
    for (final item in nested) {
      addSongItem(item);
    }
  } else {
    final looksLikeSong =
        norm.containsKey(_normKey('hash')) ||
        norm.containsKey(_normKey('filehash')) ||
        norm.containsKey(_normKey('songname')) ||
        norm.containsKey(_normKey('song_name')) ||
        norm.containsKey(_normKey('orisongname'));
    if (looksLikeSong) addSongItem(raw);
  }

  var resolvedAlbumId = albumId;
  var resolvedAlbumName = albumName;
  var resolvedAuthor = authorName;
  var resolvedCover = coverUrl;
  if (songs.isNotEmpty) {
    final first = songs.first;
    if (resolvedAlbumName.isEmpty && first.albumName?.isNotEmpty == true) {
      resolvedAlbumName = first.albumName!;
    }
    if (resolvedAlbumId.isEmpty && first.albumId?.isNotEmpty == true) {
      resolvedAlbumId = first.albumId!;
    }
    if (resolvedAuthor.isEmpty &&
        first.artist.isNotEmpty &&
        first.artist != '未知艺人') {
      resolvedAuthor = first.artist;
    }
    resolvedCover ??= first.coverUrl;
  }
  authorName = resolvedAuthor;
  coverUrl = resolvedCover;

  if (resolvedAlbumId.isEmpty &&
      resolvedAlbumName.isEmpty &&
      authorName.isEmpty &&
      songs.isEmpty &&
      songNames.isEmpty) {
    return null;
  }

  return ArtistFollowNewSongGroup(
    albumId: resolvedAlbumId,
    albumName: resolvedAlbumName,
    authorName: authorName,
    authorId: authorId,
    coverUrl: coverUrl,
    publishTime: publishTime,
    songs: List<Song>.unmodifiable(songs),
    songNames: List<String>.unmodifiable(songNames),
    songCount: declaredCount > 0
        ? declaredCount
        : (songNames.isNotEmpty ? songNames.length : songs.length),
  );
}

ArtistFollowNewSongGroup _mergeFollowGroup(
  ArtistFollowNewSongGroup a,
  ArtistFollowNewSongGroup b,
) {
  final songs = List<Song>.of(a.songs);
  final hashes = songs.map((song) => song.hash).toSet();
  for (final song in b.songs) {
    if (hashes.add(song.hash)) songs.add(song);
  }
  final names = List<String>.of(a.songNames);
  for (final name in b.songNames) {
    if (!names.contains(name)) names.add(name);
  }
  return ArtistFollowNewSongGroup(
    albumId: a.albumId.isNotEmpty ? a.albumId : b.albumId,
    albumName: a.albumName.isNotEmpty ? a.albumName : b.albumName,
    authorName: a.authorName.isNotEmpty ? a.authorName : b.authorName,
    authorId: a.authorId ?? b.authorId,
    coverUrl: a.coverUrl ?? b.coverUrl,
    publishTime: a.publishTime ?? b.publishTime,
    songs: List<Song>.unmodifiable(songs),
    songNames: List<String>.unmodifiable(names),
    songCount: a.songCount >= b.songCount ? a.songCount : b.songCount,
  );
}

// ============================================================================
// 2. 写真图集（/artist/extend）
// ============================================================================

/// 歌手写真的单张图片。
class ArtistExtendImage {
  const ArtistExtendImage({
    required this.url,
    this.id,
    this.title,
    this.publishTime,
    this.hash,
    this.type,
  });

  final String url;
  final String? id;
  final String? title;
  final String? publishTime;
  final String? hash;
  final int? type;

  String get caption {
    final parts = <String>[
      if (title?.trim().isNotEmpty == true) title!.trim(),
      if (publishTime?.trim().isNotEmpty == true) publishTime!.trim(),
    ];
    return parts.join(' · ');
  }
}

/// 解析歌手写真列表；失败信封/无数据均返回空列表（页面隐藏整块）。
///
/// 真实结构示例（/kmr/v1/author/extend?fields_pack=allimages）：
/// data: [{ base: {...}, imgs: [{ id, file, hash, publish_time, type }] }]；
/// 传输层解包数组后由 _asRawMap 包成 {'data': [...]}，这里统一递归收集。
List<ArtistExtendImage> parseArtistExtendImages(Map<String, dynamic> json) {
  if (!isArtistExtrasEnvelopeSuccess(json)) return const [];
  final out = <ArtistExtendImage>[];
  final seen = <String>{};

  const urlKeys = [
    'file',
    'sizable_image',
    'sizableimage',
    'image_url',
    'imageurl',
    'img_url',
    'imgurl',
    'pic_url',
    'picurl',
    'author_image',
    'authorimage',
    'origin_url',
    'originurl',
    'source_url',
    'sourceurl',
    'raw_url',
    'rawurl',
    'big_image',
    'bigimage',
    'portrait',
    'photo',
    'image',
    'img',
    'pic',
    'cover',
    'sizable_cover',
    'sizablecover',
    'url',
  ];
  const childListKeys = [
    'imgs',
    'images',
    'image_list',
    'imagelist',
    'allimages',
    'list',
    'items',
    'data',
    'pics',
    'photos',
  ];

  void visit(dynamic node, int depth) {
    if (node == null || depth > 8) return;
    if (node is List) {
      for (final item in node) {
        visit(item, depth + 1);
      }
      return;
    }
    if (node is! Map) return;
    final map = asMap(node);
    final norm = _normalizeKeys(map);
    String? url;
    for (final key in urlKeys) {
      final candidate = _imageUrlFrom(norm[_normKey(key)]);
      if (candidate != null) {
        url = candidate;
        break;
      }
    }
    if (url != null) {
      if (seen.add(url)) {
        out.add(
          ArtistExtendImage(
            url: url,
            id: _pick(norm, const [
              'id',
              'image_id',
              'imageid',
              'img_id',
              'imgid',
            ]),
            title: _pick(norm, const [
              'title',
              'name',
              'image_name',
              'imagename',
              'caption',
              'description',
              'desc',
              'remark',
              'intro',
            ]),
            publishTime: _formatDateValue(
              _pickValue(norm, const [
                'publish_time',
                'publishtime',
                'publish_date',
                'publishdate',
                'create_time',
                'createtime',
                'time',
                'date',
              ]),
            ),
            hash: _pick(norm, const ['hash', 'file_hash', 'image_hash']),
            type: asInt(
              _pickValue(norm, const [
                'type',
                'img_type',
                'imgtype',
                'image_type',
                'imagetype',
                'authorimg_type',
              ]),
            ),
          ),
        );
      }
    }
    // 容器节点（如 {base, imgs}）继续下钻；已是图片节点的仅在显式图片列表键上继续。
    for (final entry in map.entries) {
      final key = _normKey(entry.key);
      final isChildList = childListKeys.any((k) => _normKey(k) == key);
      if (url != null && !isChildList) continue;
      final value = entry.value;
      if (value is Map || value is List) visit(value, depth + 1);
    }
  }

  final data = json['data'];
  visit(data is List || data is Map ? data : json, 0);
  return List<ArtistExtendImage>.unmodifiable(out);
}

// ============================================================================
// 3. 歌手视频（/artist/videos）
// ============================================================================

/// 歌手视频条目。
class ArtistVideo {
  const ArtistVideo({
    required this.id,
    required this.title,
    this.hash,
    this.coverUrl,
    this.duration,
    this.authorName,
    this.publishTime,
    this.playCount,
    this.tag,
    this.description,
  });

  final String id;
  final String title;
  final String? hash;
  final String? coverUrl;
  final Duration? duration;
  final String? authorName;
  final String? publishTime;
  final int? playCount;
  final String? tag;
  final String? description;

  String get dedupKey {
    if (id.isNotEmpty) return 'id:$id';
    final hashPart = hash ?? '';
    return 'hash:$hashPart|$title';
  }

  bool get canOpen => id.isNotEmpty || (hash?.isNotEmpty ?? false);
}

/// 歌手视频分页结果。
class ArtistVideosPage {
  const ArtistVideosPage({
    this.videos = const [],
    required this.hasMore,
    required this.page,
    this.total,
    this.rawCount = 0,
  });

  final List<ArtistVideo> videos;
  final bool hasMore;
  final int page;
  final int? total;
  final int rawCount;
}

/// 解析歌手视频；失败信封返回 null。
ArtistVideosPage? parseArtistVideos(
  Map<String, dynamic> json, {
  int page = 1,
  int pageSize = 30,
}) {
  if (!isArtistExtrasEnvelopeSuccess(json)) return null;
  final payload = _payloadOf(json);
  const listKeys = [
    'info',
    'list',
    'videos',
    'video_list',
    'videolist',
    'mv_list',
    'mvlist',
    'mv',
    'data',
    'items',
    'result',
  ];
  var items = _extractList(payload, listKeys);
  if (items.isEmpty) {
    items = _firstListOfMaps(payload);
  }
  final videos = <ArtistVideo>[];
  final seen = <String>{};
  for (final raw in items) {
    if (raw is! Map) continue;
    final video = _parseArtistVideo(asMap(raw));
    if (video == null) continue;
    if (seen.add(video.dedupKey)) videos.add(video);
  }

  final normPayload = _normalizeKeys(asMap(payload));
  final normRoot = _normalizeKeys(json);
  const moreKeys = [
    'has_next',
    'hasnext',
    'has_more',
    'hasmore',
    'is_more',
    'ismore',
    'more',
  ];
  final explicitMore =
      _pickBool(normPayload, moreKeys) ?? _pickBool(normRoot, moreKeys);
  final total = asInt(
    _pick(normPayload, const ['total', 'total_count', 'totalcount', 'count']) ??
        _pick(normRoot, const ['total', 'total_count', 'totalcount']),
  );
  final pageTotal = asInt(
    _pick(normPayload, const [
          'page_total',
          'pagetotal',
          'total_page',
          'totalpage',
          'pages',
        ]) ??
        _pick(normRoot, const ['page_total', 'pagetotal', 'total_page']),
  );

  bool hasMore;
  if (explicitMore != null) {
    hasMore = explicitMore;
  } else if (pageTotal != null && pageTotal > 0) {
    hasMore = page < pageTotal;
  } else if (total != null) {
    hasMore = pageSize > 0 && page * pageSize < total;
  } else {
    hasMore = pageSize > 0 && items.length >= pageSize;
  }
  if (items.isEmpty) hasMore = false;

  return ArtistVideosPage(
    videos: List<ArtistVideo>.unmodifiable(videos),
    hasMore: hasMore,
    page: page,
    total: total,
    rawCount: items.length,
  );
}

ArtistVideo? _parseArtistVideo(Map<String, dynamic> raw) {
  var map = raw;
  final nested = raw['video'] ?? raw['video_info'] ?? raw['videoInfo'];
  if (nested is Map) {
    map = {...asMap(nested), ...raw};
  }
  final norm = _normalizeKeys(map);
  final id =
      _pick(norm, const [
        'video_id',
        'videoid',
        'vid',
        'video_code',
        'videocode',
        'file_id',
        'fileid',
        'id',
      ]) ??
      '';
  var hash = _pick(norm, const [
    'video_hash',
    'videohash',
    'hash',
    'file_hash',
    'filehash',
    'h264_hash',
    'h264hash',
    'hd_hash',
    'hdhash',
    'fhd_hash',
    'fhdhash',
    'sd_hash',
    'sdhash',
    'ld_hash',
    'ldhash',
  ]);
  if (hash == null) {
    for (final boxKey in const [
      'h264',
      'h265',
      'mkv',
      'video',
      'files',
      'video_files',
      'videofiles',
    ]) {
      final box = norm[_normKey(boxKey)];
      if (box is Map) {
        final boxNorm = _normalizeKeys(asMap(box));
        hash = _pick(boxNorm, const [
          'fhd_hash',
          'qhd_hash',
          'hd_hash',
          'sd_hash',
          'ld_hash',
          'hash',
          'video_hash',
        ]);
        if (hash != null) break;
      }
    }
  }
  if (id.isEmpty && (hash == null || hash.isEmpty)) return null;

  final title =
      _pick(norm, const [
        'video_name',
        'videoname',
        'name',
        'title',
        'file_name',
        'filename',
        'song_name',
        'songname',
        'ori_song_name',
        'orisongname',
        'description',
        'desc',
      ]) ??
      '';
  final description = _pick(norm, const [
    'description',
    'desc',
    'intro',
    'remark',
    'summary',
  ]);
  final coverUrl = _imageUrlFrom(
    _pickValue(norm, const [
      'sizable_cover',
      'sizablecover',
      'cover',
      'cover_url',
      'coverurl',
      'img',
      'image',
      'pic',
      'thumbnail',
      'thumb',
      'bk_pic',
      'bkpic',
      'pic_url',
      'picurl',
      'sizable_image',
      'author_avatar',
    ]),
  );
  return ArtistVideo(
    id: id,
    title: title.isNotEmpty ? title : '未命名视频',
    hash: hash,
    coverUrl: coverUrl,
    duration: _parseVideoDuration(norm),
    authorName: _pick(norm, const [
      'author_name',
      'authorname',
      'singer_name',
      'singername',
      'nickname',
      'nick_name',
      'username',
      'uploader',
      'uploader_name',
    ]),
    publishTime: _formatDateValue(
      _pickValue(norm, const [
        'publish_time',
        'publishtime',
        'publish_date',
        'publishdate',
        'create_time',
        'createtime',
        'add_time',
        'addtime',
        'upload_time',
        'uploadtime',
      ]),
    ),
    playCount: asInt(
      _pick(norm, const [
        'play_count',
        'playcount',
        'play_times',
        'playtimes',
        'play_num',
        'playnum',
        'hot',
        'hits',
        'count',
      ]),
    ),
    tag: _pick(norm, const [
      'tag_name',
      'tagname',
      'tag',
      'video_type_name',
      'videotypename',
      'type_name',
      'typename',
    ]),
    description: description == title ? null : description,
  );
}

Duration? _parseVideoDuration(Map<String, dynamic> norm) {
  for (final key in const [
    'timelength',
    'time_length',
    'timelen',
    'duration_ms',
    'durationms',
    'length_ms',
    'lengthms',
  ]) {
    final ms = asInt(_pickValue(norm, [key]));
    if (ms != null && ms > 0) return Duration(milliseconds: ms);
  }
  final raw =
      norm[_normKey('duration')] ??
      norm[_normKey('video_duration')] ??
      norm[_normKey('videoduration')] ??
      norm[_normKey('length')] ??
      norm[_normKey('time')];
  if (raw == null || raw is Map || raw is List) return null;
  if (raw is num) {
    return raw > 0 ? Duration(seconds: raw.round()) : null;
  }
  final text = raw.toString().trim();
  if (text.isEmpty) return null;
  final numeric = int.tryParse(text);
  if (numeric != null) {
    return numeric > 0 ? Duration(seconds: numeric) : null;
  }
  final parts = text.split(':');
  if (parts.length == 2 || parts.length == 3) {
    final numbers = parts.map(int.tryParse).toList();
    if (numbers.every((n) => n != null && n >= 0)) {
      if (numbers.length == 2) {
        return Duration(minutes: numbers[0]!, seconds: numbers[1]!);
      }
      return Duration(
        hours: numbers[0]!,
        minutes: numbers[1]!,
        seconds: numbers[2]!,
      );
    }
  }
  return null;
}

// ============================================================================
// 4. 荣誉列表（/artist/honour）
// ============================================================================

/// 歌手荣誉条目。
class ArtistHonourItem {
  const ArtistHonourItem({
    required this.title,
    this.id = '',
    this.subtitle,
    this.description,
    this.date,
    this.iconUrl,
  });

  final String id;
  final String title;
  final String? subtitle;
  final String? description;
  final String? date;
  final String? iconUrl;
}

/// 荣誉分页结果。
class ArtistHonoursPage {
  const ArtistHonoursPage({
    this.items = const [],
    required this.hasMore,
    required this.page,
    this.total,
    this.rawCount = 0,
  });

  final List<ArtistHonourItem> items;
  final bool hasMore;
  final int page;
  final int? total;
  final int rawCount;
}

/// 解析荣誉列表；失败信封返回 null。
ArtistHonoursPage? parseArtistHonours(
  Map<String, dynamic> json, {
  int page = 1,
  int pageSize = 30,
}) {
  if (!isArtistExtrasEnvelopeSuccess(json)) return null;
  final payload = _payloadOf(json);
  final items = <ArtistHonourItem>[];
  final seen = <String>{};
  var rawCount = 0;

  void addItem(ArtistHonourItem item) {
    rawCount++;
    if (item.title.trim().isEmpty) return;
    final itemId = item.id;
    final itemTitle = item.title;
    final itemDate = item.date ?? '';
    final itemSubtitle = item.subtitle ?? '';
    final key = itemId.isNotEmpty
        ? 'id:$itemId'
        : '$itemTitle|$itemDate|$itemSubtitle';
    if (seen.add(key)) items.add(item);
  }

  void visit(dynamic node, int depth) {
    if (node == null || depth > 6) return;
    if (node is String) {
      final text = asString(node);
      if (text != null) addItem(ArtistHonourItem(title: text));
      return;
    }
    if (node is List) {
      for (final item in node) {
        visit(item, depth + 1);
      }
      return;
    }
    if (node is! Map) return;
    final raw = asMap(node);
    final norm = _normalizeKeys(raw);
    var visitedContainer = false;
    for (final key in const [
      'info',
      'list',
      'data',
      'honours',
      'honors',
      'honour_list',
      'honourlist',
      'honor_list',
      'honorlist',
      'items',
      'records',
      'result',
    ]) {
      final value = norm[_normKey(key)];
      if (value is List) {
        if (value.isEmpty) continue;
        visit(value, depth + 1);
        visitedContainer = true;
      } else if (value is Map && value.isNotEmpty) {
        visit(value, depth + 1);
        visitedContainer = true;
      }
    }
    if (visitedContainer) return;
    final item = _parseHonourItem(norm);
    if (item != null) addItem(item);
  }

  visit(payload, 0);

  final normPayload = _normalizeKeys(asMap(payload));
  final normRoot = _normalizeKeys(json);
  const moreKeys = [
    'has_next',
    'hasnext',
    'has_more',
    'hasmore',
    'is_more',
    'ismore',
    'more',
  ];
  final explicitMore =
      _pickBool(normPayload, moreKeys) ?? _pickBool(normRoot, moreKeys);
  final total = asInt(
    _pick(normPayload, const ['total', 'total_count', 'totalcount', 'count']) ??
        _pick(normRoot, const ['total', 'total_count', 'totalcount']),
  );
  final pageTotal = asInt(
    _pick(normPayload, const [
          'page_total',
          'pagetotal',
          'total_page',
          'totalpage',
          'pages',
        ]) ??
        _pick(normRoot, const ['page_total', 'pagetotal', 'total_page']),
  );

  bool hasMore;
  if (explicitMore != null) {
    hasMore = explicitMore;
  } else if (pageTotal != null && pageTotal > 0) {
    hasMore = page < pageTotal;
  } else if (total != null) {
    hasMore = pageSize > 0 && page * pageSize < total;
  } else {
    hasMore = pageSize > 0 && rawCount >= pageSize;
  }
  if (rawCount == 0) hasMore = false;

  return ArtistHonoursPage(
    items: List<ArtistHonourItem>.unmodifiable(items),
    hasMore: hasMore,
    page: page,
    total: total,
    rawCount: rawCount,
  );
}

ArtistHonourItem? _parseHonourItem(Map<String, dynamic> norm) {
  final title = _pick(norm, const [
    'honour_name',
    'honourname',
    'honor_name',
    'honorname',
    'award_name',
    'awardname',
    'prize_name',
    'prizename',
    'title',
    'name',
    'honour',
    'honor',
    'award',
    'prize',
  ]);
  final subtitle = _pick(norm, const [
    'honour_desc',
    'honourdesc',
    'honor_desc',
    'honordesc',
    'award_desc',
    'awarddesc',
    'subtitle',
    'sub_title',
    'organizer',
    'organization',
    'org',
    'institution',
    'category',
    'type_name',
    'typename',
    'award_org',
    'awardorg',
    'issue',
    'company',
  ]);
  final description = _pick(norm, const [
    'description',
    'desc',
    'detail',
    'intro',
    'remark',
    'summary',
    'content',
    'honour_intro',
    'honourintro',
  ]);
  final date = _formatDateValue(
    _pickValue(norm, const [
      'date',
      'year',
      'time',
      'honour_time',
      'honourtime',
      'honor_time',
      'honortime',
      'award_time',
      'awardtime',
      'publish_time',
      'publishtime',
      'create_time',
      'createtime',
      'get_time',
      'gettime',
      'issue_time',
      'issuetime',
    ]),
  );
  final iconUrl = _imageUrlFrom(
    _pickValue(norm, const [
      'honour_icon',
      'honouricon',
      'honor_icon',
      'honoricon',
      'award_icon',
      'awardicon',
      'icon',
      'img',
      'image',
      'image_url',
      'imageurl',
      'pic',
      'pic_url',
      'picurl',
      'cover',
      'sizable_cover',
      'logo',
      'honour_pic',
      'award_pic',
      'badge',
    ]),
  );
  final id =
      _pick(norm, const [
        'id',
        'honour_id',
        'honourid',
        'honor_id',
        'honorid',
        'award_id',
        'awardid',
      ]) ??
      '';
  final resolvedTitle =
      title ?? description ?? subtitle ?? (date != null ? '荣誉记录' : null);
  if (resolvedTitle == null || resolvedTitle.trim().isEmpty) return null;
  return ArtistHonourItem(
    id: id,
    title: resolvedTitle,
    subtitle: subtitle == resolvedTitle ? null : subtitle,
    description: description == subtitle || description == resolvedTitle
        ? null
        : description,
    date: date,
    iconUrl: iconUrl,
  );
}

// ============================================================================
// 5. 歌手列表 / 分类（/artist/lists、/singer/list）
// ============================================================================

/// 筛选项（分类 / 性别）。
class ArtistListFilterOption {
  const ArtistListFilterOption({required this.value, required this.label});

  final int value;
  final String label;

  @override
  bool operator ==(Object other) =>
      other is ArtistListFilterOption &&
      other.value == value &&
      other.label == label;

  @override
  int get hashCode => Object.hash(value, label);
}

/// 服务端未返回筛选项时的兜底分类（热门 / 语种分类）。
const List<ArtistListFilterOption> kArtistTypeFilterOptions = [
  ArtistListFilterOption(value: 0, label: '全部'),
  ArtistListFilterOption(value: 1, label: '热门'),
  ArtistListFilterOption(value: 2, label: '华语'),
  ArtistListFilterOption(value: 3, label: '欧美'),
  ArtistListFilterOption(value: 4, label: '日韩'),
  ArtistListFilterOption(value: 5, label: '其他'),
];

/// 服务端未返回筛选项时的兜底性别分类。
const List<ArtistListFilterOption> kArtistSexFilterOptions = [
  ArtistListFilterOption(value: 0, label: '全部'),
  ArtistListFilterOption(value: 1, label: '男'),
  ArtistListFilterOption(value: 2, label: '女'),
  ArtistListFilterOption(value: 3, label: '组合'),
];

/// 歌手列表条目。
class ArtistListEntry {
  const ArtistListEntry({
    required this.id,
    required this.name,
    this.avatarUrl,
    this.songCount,
    this.albumCount,
    this.fansCount,
    this.description,
    this.sex,
    this.type,
    this.area,
  });

  final String id;
  final String name;
  final String? avatarUrl;
  final int? songCount;
  final int? albumCount;
  final int? fansCount;
  final String? description;
  final int? sex;
  final int? type;
  final String? area;

  String get dedupKey => id.isNotEmpty ? 'id:$id' : 'name:$name';
}

/// 歌手列表解析结果。
class ArtistListResult {
  const ArtistListResult({
    this.artists = const [],
    this.total,
    this.hasMore = false,
    this.rawCount = 0,
    this.typeOptions = const [],
    this.sexOptions = const [],
    this.musicianOptions = const [],
  });

  final List<ArtistListEntry> artists;
  final int? total;
  final bool hasMore;
  final int rawCount;
  final List<ArtistListFilterOption> typeOptions;
  final List<ArtistListFilterOption> sexOptions;
  final List<ArtistListFilterOption> musicianOptions;
}

/// 解析歌手列表；失败信封返回 null（空列表返回空结果）。
ArtistListResult? parseArtistLists(
  Map<String, dynamic> json, {
  int requestedHotSize = 30,
}) {
  if (!isArtistExtrasEnvelopeSuccess(json)) return null;
  final payload = _payloadOf(json);
  const listKeys = [
    'info',
    'list',
    'singers',
    'singer_list',
    'singerlist',
    'artists',
    'artist_list',
    'artistlist',
    'data',
    'items',
    'result',
  ];
  var items = _extractList(payload, listKeys);
  if (items.isEmpty) {
    items = _firstListOfMaps(
      payload,
      excludeKeys: const {
        'type',
        'types',
        'type_list',
        'typelist',
        'sextype',
        'sextypes',
        'sex_type',
        'musician',
        'musicians',
      },
    );
  }
  final artists = <ArtistListEntry>[];
  final seen = <String>{};
  for (final raw in items) {
    if (raw is! Map) continue;
    final entry = _parseArtistListEntry(asMap(raw));
    if (entry == null) continue;
    if (seen.add(entry.dedupKey)) artists.add(entry);
  }

  final normPayload = _normalizeKeys(asMap(payload));
  final normRoot = _normalizeKeys(json);
  List<ArtistListFilterOption> optionsFrom(List<String> keys) {
    for (final source in [normPayload, normRoot]) {
      for (final key in keys) {
        final parsed = _parseFilterOptions(source[_normKey(key)]);
        if (parsed.isNotEmpty) return parsed;
      }
    }
    return const [];
  }

  final typeOptions = optionsFrom(const [
    'type',
    'types',
    'type_list',
    'typelist',
    'category',
    'categories',
  ]);
  final sexOptions = optionsFrom(const [
    'sextype',
    'sextypes',
    'sex_type',
    'sextypes_list',
    'sex',
    'sex_list',
  ]);
  final musicianOptions = optionsFrom(const [
    'musician',
    'musicians',
    'musician_list',
    'musicianlist',
  ]);

  final total = asInt(
    _pick(normPayload, const ['total', 'total_count', 'totalcount', 'count']) ??
        _pick(normRoot, const ['total', 'total_count', 'totalcount']),
  );
  final moreKeys = const ['has_next', 'hasnext', 'has_more', 'hasmore', 'more'];
  final explicitMore =
      _pickBool(normPayload, moreKeys) ?? _pickBool(normRoot, moreKeys);
  final rawCount = items.length;
  bool hasMore;
  if (explicitMore != null) {
    hasMore = explicitMore;
  } else if (total != null) {
    hasMore = artists.length < total;
  } else {
    hasMore = requestedHotSize > 0 && rawCount >= requestedHotSize;
  }
  if (rawCount == 0) hasMore = false;

  return ArtistListResult(
    artists: List<ArtistListEntry>.unmodifiable(artists),
    total: total,
    hasMore: hasMore,
    rawCount: rawCount,
    typeOptions: typeOptions,
    sexOptions: sexOptions,
    musicianOptions: musicianOptions,
  );
}

ArtistListEntry? _parseArtistListEntry(Map<String, dynamic> raw) {
  var map = raw;
  final nested =
      raw['author'] ??
      raw['singer'] ??
      raw['base'] ??
      raw['base_info'] ??
      raw['baseInfo'];
  if (nested is Map) map = {...asMap(nested), ...raw};
  final norm = _normalizeKeys(map);
  final id =
      _pick(norm, const [
        'singerid',
        'singer_id',
        'author_id',
        'authorid',
        'artist_id',
        'artistid',
        'id',
      ]) ??
      '';
  final name =
      _pick(norm, const [
        'singername',
        'singer_name',
        'author_name',
        'authorname',
        'artist_name',
        'artistname',
        'name',
        'title',
      ]) ??
      '';
  if (id.isEmpty && name.isEmpty) return null;
  return ArtistListEntry(
    id: id,
    name: name.isEmpty ? '未知歌手' : name,
    avatarUrl: _imageUrlFrom(
      _pickValue(norm, const [
        'sizable_avatar',
        'sizableavatar',
        'avatar',
        'author_avatar',
        'authoravatar',
        'imgurl',
        'img_url',
        'pic',
        'pic_url',
        'picurl',
        'cover',
        'sizable_cover',
        'sizablecover',
        'headimg',
        'head_img',
      ]),
    ),
    songCount: asInt(
      _pick(norm, const [
        'song_count',
        'songcount',
        'song_num',
        'songnum',
        'music_count',
        'musiccount',
        'music_num',
        'musicnum',
        'audionum',
        'audio_num',
      ]),
    ),
    albumCount: asInt(
      _pick(norm, const ['album_count', 'albumcount', 'album_num', 'albumnum']),
    ),
    fansCount: asInt(
      _pick(norm, const [
        'fans',
        'fans_count',
        'fanscount',
        'fans_num',
        'fansnum',
      ]),
    ),
    description: _pick(norm, const [
      'intro',
      'description',
      'desc',
      'remark',
      'profile',
    ]),
    sex: asInt(_pickValue(norm, const ['sex', 'sex_type', 'sextype'])),
    type: asInt(_pickValue(norm, const ['type', 'type_id', 'typeid'])),
    area: _pick(norm, const ['area', 'country', 'region', 'language']),
  );
}

List<ArtistListFilterOption> _parseFilterOptions(Object? raw) {
  final out = <ArtistListFilterOption>[];
  final seen = <int>{};
  void add(Object? value, int? fallbackId) {
    if (value is! Map) return;
    final norm = _normalizeKeys(asMap(value));
    final id =
        asInt(
          _pickValue(norm, const [
            'id',
            'value',
            'type',
            'key',
            'type_id',
            'typeid',
          ]),
        ) ??
        fallbackId;
    final label = _pick(norm, const [
      'name',
      'label',
      'title',
      'type_name',
      'typename',
      'text',
      'value_name',
    ]);
    if (id == null || label == null || label.isEmpty) return;
    if (seen.add(id)) out.add(ArtistListFilterOption(value: id, label: label));
  }

  if (raw is List) {
    for (var i = 0; i < raw.length; i++) {
      add(raw[i], i);
    }
  } else if (raw is Map) {
    final nested = _extractList(raw, const ['list', 'info', 'items', 'data']);
    for (var i = 0; i < nested.length; i++) {
      add(nested[i], i);
    }
  }
  return out;
}
