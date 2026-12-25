import 'music_models.dart';

/// 原始搜索响应信封是否成功。
///
/// 成功条件对齐 `MusicApi._ensureWriteSuccess`：`status` 为 1/200 或缺失，
/// 且 `err_code`/`error_code`/`errcode`/`errorCode`/`errCode` 为 0 或缺失。
/// 非 Map（例如直接返回的数组）不视为失败信封。
bool searchEnvelopeSucceeded(Object? raw) {
  if (raw is! Map) return true;
  final json = asMap(raw);
  final rawStatus = json['status'];
  final hasStatus =
      rawStatus != null && rawStatus.toString().trim().isNotEmpty;
  final status = asInt(rawStatus);
  final okStatus = !hasStatus || status == 1 || status == 200;

  final rawCode = _rawEnvelopeErrorCode(json);
  final hasCode = rawCode != null;
  final okCode = !hasCode || asInt(rawCode) == 0;
  return okStatus && okCode;
}

/// 上游搜索透传接口返回失败信封时抛出，供 UI 区分「空结果」与「失败」。
class SearchEnvelopeException implements Exception {
  const SearchEnvelopeException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() =>
      'SearchEnvelopeException(statusCode: $statusCode): $message';
}

Object? _rawEnvelopeErrorCode(Map<String, dynamic> json) {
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

String? _envelopeErrorMessage(Map<String, dynamic> json) {
  for (final key in const [
    'error',
    'err',
    'msg',
    'message',
    'errmsg',
    'err_msg',
    'error_msg',
    'error_message',
  ]) {
    final value = json[key];
    if (value == null || value is List) continue;
    if (value is Map) {
      final nested = _envelopeErrorMessage(asMap(value));
      if (nested != null) return nested;
      continue;
    }
    final text = asString(value);
    if (text != null) return text;
  }
  return null;
}

void _ensureSearchSuccess(Object? raw) {
  if (searchEnvelopeSucceeded(raw)) return;
  final json = asMap(raw);
  final rawCode = _rawEnvelopeErrorCode(json);
  final message =
      _envelopeErrorMessage(json) ??
      asString(json['data']) ??
      '搜索接口返回失败';
  throw SearchEnvelopeException(message, statusCode: asInt(rawCode));
}

Map<String, Object?> _lowerMap(Map<String, dynamic> map) {
  final lower = <String, Object?>{};
  for (final entry in map.entries) {
    lower.putIfAbsent(entry.key.toLowerCase(), () => entry.value);
  }
  return lower;
}

// ---------------------------------------------------------------------------
// 默认搜索词（/search/default）
// ---------------------------------------------------------------------------

const _defaultWordKeys = [
  'show_word',
  'showWord',
  'showword',
  'word',
  'default_word',
  'defaultWord',
  'search_word',
  'searchWord',
  'keyword',
  'keywords',
  'hint_word',
  'hintWord',
  'hint',
  'word_name',
  'wordName',
  'hot_word',
  'hotWord',
  'show_name',
  'showName',
  'title',
  'name',
  'text',
  'content',
  'value',
];

const _defaultWordContainerKeys = [
  'data',
  'info',
  'result',
  'default',
  'default_search',
  'defaultSearch',
  'search_default',
  'searchDefault',
  'word_info',
  'wordInfo',
  'no_focus',
  'noFocus',
];

/// 解析 `searchDefault()` 返回的默认搜索词。
///
/// Raw 接口上游字段不固定（show_word / word / default_word / data 字符串等），
/// 逐层容错；失败信封、空响或解析不到时返回 null，由调用方静默回退占位文案。
String? parseSearchDefaultWord(Object? raw) {
  if (raw is String) return _cleanDefaultWord(raw);
  if (raw is! Map) return null;
  final json = asMap(raw);
  if (!searchEnvelopeSucceeded(json)) return null;

  final visited = Set<Object>.identity();

  String? lookup(Object? node, int depth) {
    if (depth > 4 || node == null) return null;
    if (node is String) return _cleanDefaultWord(node);
    if (node is List) {
      for (final item in node) {
        final found = lookup(item, depth + 1);
        if (found != null) return found;
      }
      return null;
    }
    if (node is! Map) return null;
    if (!visited.add(node)) return null;
    final map = asMap(node);
    final lower = _lowerMap(map);

    for (final key in _defaultWordKeys) {
      final value = map[key] ?? lower[key.toLowerCase()];
      if (value == null || value is Map || value is List) continue;
      if (value is String || value is num) {
        final cleaned = _cleanDefaultWord(value.toString());
        if (cleaned != null) return cleaned;
      }
    }
    for (final key in _defaultWordContainerKeys) {
      final value = map[key] ?? lower[key.toLowerCase()];
      if (value == null) continue;
      final found = lookup(value, depth + 1);
      if (found != null) return found;
    }
    // 兜底：容器键可能因上游改名缺失，继续下探一层嵌套结构。
    for (final value in map.values) {
      if (value is Map || value is List) {
        final found = lookup(value, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  return lookup(json, 0);
}

String? _cleanDefaultWord(Object? value) {
  final text = asString(value);
  if (text == null) return null;
  var cleaned = text;
  if (cleaned.length >= 2) {
    final first = cleaned[0];
    final last = cleaned[cleaned.length - 1];
    if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
      cleaned = cleaned.substring(1, cleaned.length - 1).trim();
    }
  }
  final newline = cleaned.indexOf(RegExp(r'[\r\n]'));
  if (newline >= 0) cleaned = cleaned.substring(0, newline).trim();
  return cleaned.isEmpty ? null : cleaned;
}

// ---------------------------------------------------------------------------
// 搜索建议分组（/search/suggest）
// ---------------------------------------------------------------------------

/// 搜索建议分组（主分组 label 为空字符串；其余如 专辑 / MV / 纠错 等）。
class SearchSuggestGroup {
  const SearchSuggestGroup({required this.label, required this.items});

  final String label;
  final List<String> items;

  bool get isEmpty => items.isEmpty;
}

/// 把扁平联想词包装成单个分组（旧 [MusicApi.searchSuggest] 的回退形态）。
List<SearchSuggestGroup> groupsFromFlatSuggestions(
  Iterable<String> suggestions, {
  String label = '',
}) {
  final items = <String>[];
  final seen = <String>{};
  for (final raw in suggestions) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || !seen.add(trimmed)) continue;
    items.add(trimmed);
  }
  if (items.isEmpty) return const [];
  return [SearchSuggestGroup(label: label, items: items)];
}

const _suggestHintKeys = [
  'HintInfo',
  'hintInfo',
  'hint_info',
  'hint',
  'word',
  'keyword',
  'name',
  'text',
  'title',
  'showName',
  'show_name',
];

const _suggestLabelKeys = [
  'LableName',
  'LabelName',
  'labelName',
  'label_name',
  'lableName',
  'label',
  'groupName',
  'group_name',
  'typeName',
  'type_name',
  'name',
  'title',
  'category',
];

const _suggestItemListKeys = [
  'RecordDatas',
  'recordDatas',
  'record_datas',
  'records',
  'items',
  'list',
  'lists',
  'info',
  'hints',
  'words',
  'values',
  'suggestions',
];

String? _suggestLabel(Map<String, dynamic> group) {
  for (final key in _suggestLabelKeys) {
    final text = asString(group[key]);
    if (text != null) return text;
  }
  return null;
}

List<String> _readSuggestItems(Object? source) {
  final items = <String>[];
  final seen = <String>{};
  void addOne(Object? value) {
    if (value is String) {
      final text = value.trim();
      if (text.isNotEmpty && seen.add(text)) items.add(text);
      return;
    }
    if (value is Map) {
      final map = asMap(value);
      for (final key in _suggestHintKeys) {
        final raw = map[key];
        if (raw == null || raw is Map || raw is List) continue;
        final text = asString(raw);
        if (text != null && seen.add(text)) {
          items.add(text);
          break;
        }
      }
    }
  }

  if (source is List) {
    source.forEach(addOne);
  } else if (source is Map) {
    final map = asMap(source);
    for (final key in _suggestItemListKeys) {
      final value = map[key];
      if (value is List) {
        value.forEach(addOne);
        break;
      }
    }
  } else if (source is String) {
    addOne(source);
  }
  return items;
}

/// 解析 `/search/suggest` 原始分组响应。
///
/// 真实形态（经 transport 把 data 提升为根）：
/// `[{"LableName":"","RecordDatas":[{"HintInfo":"周杰伦"}, ...]}, {"LableName":"专辑", ...}]`；
/// 同时兼容 `{data: [...]}`、`{data: {info: [...]}}` 与旧平铺
/// `{music: [{keyword: ...}]}` 等形态。解析失败/失败信封返回空列表。
List<SearchSuggestGroup> parseSearchSuggestGroups(Object? raw) {
  final groups = <SearchSuggestGroup>[];
  void addGroup(String label, List<String> items) {
    if (items.isEmpty) return;
    groups.add(SearchSuggestGroup(label: label, items: items));
  }

  if (raw is List) {
    for (final entry in raw) {
      if (entry is Map) {
        final map = asMap(entry);
        addGroup(_suggestLabel(map) ?? '', _readSuggestItems(map));
      } else if (entry is String) {
        addGroup('', _readSuggestItems([entry]));
      }
    }
    return groups;
  }
  if (raw is String) {
    addGroup('', _readSuggestItems(raw));
    return groups;
  }
  if (raw is! Map) return groups;
  final json = asMap(raw);
  if (!searchEnvelopeSucceeded(json)) return groups;

  final data = json['data'];
  if (data is List) {
    final parsed = parseSearchSuggestGroups(data);
    if (parsed.isNotEmpty) return parsed;
  } else if (data is Map) {
    final parsed = parseSearchSuggestGroups(data);
    if (parsed.isNotEmpty) return parsed;
  }

  // 旧平铺形态 {music: [...]} 或按类型分组的包装形态。
  const knownKeys = <String, String>{
    'music': '单曲',
    'songs': '单曲',
    'song': '单曲',
    'album': '专辑',
    'albums': '专辑',
    'mv': 'MV',
    'mvs': 'MV',
    'video': 'MV',
    'videos': 'MV',
    'correct': '纠错',
    'correction': '纠错',
    'corrects': '纠错',
    'author': '歌手',
    'authors': '歌手',
    'singer': '歌手',
    'singers': '歌手',
    'artists': '歌手',
    'special': '歌单',
    'playlists': '歌单',
    'playlist': '歌单',
  };
  for (final entry in knownKeys.entries) {
    final value = json[entry.key];
    if (value is List || value is Map) {
      addGroup(entry.value, _readSuggestItems(value));
    }
  }
  if (groups.isEmpty) {
    addGroup(_suggestLabel(json) ?? '', _readSuggestItems(json));
  }
  return groups;
}

/// 可选的「原始分组联想」扩展能力。
///
/// 当前 `MusicApi.searchSuggest` 只返回主分组扁平词（`List<String>`），分组
/// 标签（专辑 / MV / 纠错等）在服务层已丢弃且 `music_api*.dart` 只读。若
/// 调用方或测试替身能提供 `/search/suggest` 原始分组响应，实现该接口后
/// 搜索页会按分组展示；否则自动回退扁平联想（单分组）。
abstract interface class SearchSuggestRawSource {
  Future<Object?> searchSuggestRaw(String keywords);
}

// ---------------------------------------------------------------------------
// 综合搜索 / Raw 分类搜索
// ---------------------------------------------------------------------------

/// 综合搜索结果（单曲 + 歌手 + 专辑 + 歌单），供「综合」tab 展示与翻页合并。
class SearchAggregateResult {
  const SearchAggregateResult({
    this.songs = const [],
    this.artists = const [],
    this.albums = const [],
    this.playlists = const [],
    this.total,
    this.hasMore = false,
  });

  static const empty = SearchAggregateResult();

  final List<Song> songs;
  final List<SearchArtistResult> artists;
  final List<SearchAlbumResult> albums;
  final List<PlaylistSummary> playlists;
  final int? total;
  final bool hasMore;

  bool get isEmpty =>
      songs.isEmpty &&
      artists.isEmpty &&
      albums.isEmpty &&
      playlists.isEmpty;

  /// 合并下一页结果（按 hash / id / 名称去重）。
  SearchAggregateResult merge(SearchAggregateResult next) {
    final songKeys = songs
        .map((song) => song.hash.isNotEmpty ? song.hash : song.id)
        .toSet();
    final mergedSongs = <Song>[...songs];
    for (final song in next.songs) {
      final key = song.hash.isNotEmpty ? song.hash : song.id;
      if (songKeys.add(key)) mergedSongs.add(song);
    }

    String artistKey(SearchArtistResult artist) =>
        artist.id.isNotEmpty ? 'id:${artist.id}' : 'name:${artist.name}';
    final artistKeys = artists.map(artistKey).toSet();
    final mergedArtists = <SearchArtistResult>[...artists];
    for (final artist in next.artists) {
      if (artistKeys.add(artistKey(artist))) mergedArtists.add(artist);
    }

    final albumKeys = albums.map((album) => album.albumId).toSet();
    final mergedAlbums = <SearchAlbumResult>[...albums];
    for (final album in next.albums) {
      if (albumKeys.add(album.albumId)) mergedAlbums.add(album);
    }

    final playlistKeys = playlists.map((playlist) => playlist.id).toSet();
    final mergedPlaylists = <PlaylistSummary>[...playlists];
    for (final playlist in next.playlists) {
      if (playlistKeys.add(playlist.id)) mergedPlaylists.add(playlist);
    }

    return SearchAggregateResult(
      songs: mergedSongs,
      artists: mergedArtists,
      albums: mergedAlbums,
      playlists: mergedPlaylists,
      total: next.total ?? total,
      hasMore: next.hasMore,
    );
  }
}

enum _BucketKind { song, artist, album, playlist }

class _RawSearchBuckets {
  final List<Song> songs = [];
  final List<SearchArtistResult> artists = [];
  final List<SearchAlbumResult> albums = [];
  final List<PlaylistSummary> playlists = [];
  final Set<String> _seenSongs = {};
  final Set<String> _seenArtists = {};
  final Set<String> _seenAlbums = {};
  final Set<String> _seenPlaylists = {};

  int? total;
  int rawSongs = 0;
  int rawArtists = 0;
  int rawAlbums = 0;
  int rawPlaylists = 0;

  void captureTotal(Map<String, dynamic> map) {
    if (total != null && total! > 0) return;
    final lower = _lowerMap(map);
    for (final key in const [
      'total',
      'total_count',
      'totalcount',
      'total_num',
      'totalnum',
    ]) {
      final parsed = asInt(lower[key]);
      if (parsed != null && parsed > 0) {
        total = parsed;
        return;
      }
    }
  }

  void add(_BucketKind kind, Map<String, dynamic> raw) {
    switch (kind) {
      case _BucketKind.song:
        rawSongs++;
        final song = Song.fromSearch(_normalizeSongItem(raw));
        if (song.hash.isEmpty) return;
        if (_seenSongs.add(song.hash)) songs.add(song);
      case _BucketKind.artist:
        rawArtists++;
        final artist = SearchArtistResult.fromJson(
          _normalizeArtistItem(raw),
        );
        final meaningful =
            artist.id.isNotEmpty ||
            (artist.name.isNotEmpty && artist.name != '未知歌手');
        if (!meaningful) return;
        final key = artist.id.isNotEmpty
            ? 'id:${artist.id}'
            : 'name:${artist.name}';
        if (_seenArtists.add(key)) artists.add(artist);
      case _BucketKind.album:
        rawAlbums++;
        final album = SearchAlbumResult.fromJson(_normalizeAlbumItem(raw));
        if (album.albumId.isEmpty) return;
        if (_seenAlbums.add(album.albumId)) albums.add(album);
      case _BucketKind.playlist:
        rawPlaylists++;
        final playlist = PlaylistSummary.fromSearch(
          _normalizePlaylistItem(raw),
        );
        if (playlist.id.isEmpty) return;
        if (_seenPlaylists.add(playlist.id)) playlists.add(playlist);
    }
  }
}

Map<String, dynamic> _normalizeSongItem(Map<String, dynamic> raw) {
  final out = Map<String, dynamic>.of(raw);
  final lower = _lowerMap(raw);
  void alias(String target, List<String> keys) {
    final existing = out[target];
    if (existing != null && existing.toString().trim().isNotEmpty) return;
    for (final key in keys) {
      final value = lower[key];
      if (value != null && value.toString().trim().isNotEmpty) {
        out[target] = value;
        return;
      }
    }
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
    'hash_flac',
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
  ]);
  alias('FileName', const ['filename', 'file_name']);
  alias('Image', const [
    'image',
    'sizable_cover',
    'sizablecover',
    'img',
    'cover',
  ]);
  alias('AlbumID', const ['albumid', 'album_id']);
  alias('AlbumName', const ['albumname', 'album_name']);
  alias('SingerName', const [
    'singername',
    'singer_name',
    'author_name',
    'authorname',
  ]);
  if (out['Duration'] == null && out['timelen'] == null) {
    final ms = lower['timelength'] ?? lower['timelen'];
    if (ms != null && ms.toString().trim().isNotEmpty) out['timelen'] = ms;
  }
  return out;
}

Map<String, dynamic> _normalizeArtistItem(Map<String, dynamic> raw) {
  final out = Map<String, dynamic>.of(raw);
  final lower = _lowerMap(raw);
  void alias(String target, List<String> keys) {
    final existing = out[target];
    if (existing != null && existing.toString().trim().isNotEmpty) return;
    for (final key in keys) {
      final value = lower[key];
      if (value != null && value.toString().trim().isNotEmpty) {
        out[target] = value;
        return;
      }
    }
  }

  alias('singerid', const [
    'singerid',
    'singer_id',
    'author_id',
    'authorid',
    'id',
  ]);
  alias('singername', const [
    'singername',
    'singer_name',
    'author_name',
    'authorname',
    'name',
  ]);
  alias('sizable_avatar', const [
    'sizable_avatar',
    'sizableavatar',
    'avatar',
    'author_avatar',
    'authoravatar',
    'img',
    'pic',
  ]);
  alias('songcount', const [
    'songcount',
    'song_count',
    'music_count',
    'musiccount',
  ]);
  return out;
}

Map<String, dynamic> _normalizeAlbumItem(Map<String, dynamic> raw) {
  final out = Map<String, dynamic>.of(raw);
  final lower = _lowerMap(raw);
  void alias(String target, List<String> keys) {
    final existing = out[target];
    if (existing != null && existing.toString().trim().isNotEmpty) return;
    for (final key in keys) {
      final value = lower[key];
      if (value != null && value.toString().trim().isNotEmpty) {
        out[target] = value;
        return;
      }
    }
  }

  alias('albumid', const ['albumid', 'album_id', 'id']);
  alias('albumname', const ['albumname', 'album_name', 'name', 'title']);
  alias('singer', const [
    'singer',
    'singername',
    'singer_name',
    'author_name',
    'authorname',
    'artist',
  ]);
  alias('sizable_cover', const [
    'sizable_cover',
    'sizablecover',
    'cover',
    'img',
    'image',
  ]);
  alias('songcount', const ['songcount', 'song_count']);
  return out;
}

Map<String, dynamic> _normalizePlaylistItem(Map<String, dynamic> raw) {
  final out = Map<String, dynamic>.of(raw);
  final lower = _lowerMap(raw);
  void alias(String target, List<String> keys) {
    final existing = out[target];
    if (existing != null && existing.toString().trim().isNotEmpty) return;
    for (final key in keys) {
      final value = lower[key];
      if (value != null && value.toString().trim().isNotEmpty) {
        out[target] = value;
        return;
      }
    }
  }

  // 仅接受全局 ID（gid / global_collection_id）：specialid 无法打开详情页。
  alias('gid', const [
    'gid',
    'global_collection_id',
    'globalcollectionid',
    'global_id',
    'globalid',
  ]);
  alias('specialname', const [
    'specialname',
    'special_name',
    'name',
    'title',
  ]);
  alias('nickname', const [
    'nickname',
    'creator_name',
    'creatorname',
    'creator_nickname',
  ]);
  alias('img', const [
    'img',
    'image',
    'cover',
    'sizable_cover',
    'flexible_cover',
  ]);
  alias('song_count', const ['song_count', 'songcount', 'count']);
  alias('total_play_count', const [
    'total_play_count',
    'totalplaycount',
    'play_count',
    'playcount',
  ]);
  return out;
}

_BucketKind? _classifyBucket(Map<String, dynamic> item, String pathHint) {
  final lower = _lowerMap(item);
  bool has(List<String> keys) => keys.any((key) {
    final value = lower[key];
    return value != null && value.toString().trim().isNotEmpty;
  });

  const songHashKeys = ['filehash', 'file_hash', 'hash', 'hash_320', 'hash_flac'];
  const songTitleKeys = [
    'orisongname',
    'ori_song_name',
    'filename',
    'file_name',
    'songname',
    'song_name',
    'audioname',
    'audio_name',
  ];
  const songIdKeys = [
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
  ];
  const artistKeys = [
    'author_id',
    'authorid',
    'singerid',
    'singer_id',
    'author_name',
    'authorname',
    'singername',
    'singer_name',
    'sizable_avatar',
    'sizableavatar',
    'author_avatar',
    'authoravatar',
  ];
  const albumKeys = ['albumid', 'album_id', 'albumname', 'album_name'];
  const playlistKeys = [
    'specialname',
    'special_name',
    'gid',
    'global_collection_id',
    'globalcollectionid',
  ];
  const visualKeys = [
    'avatar',
    'pic',
    'img',
    'image',
    'cover',
    'sizable_avatar',
    'sizable_cover',
    'sizableavatar',
    'sizablecover',
  ];
  const nameKeys = ['name', 'nickname', 'title'];

  if (has(songHashKeys)) return _BucketKind.song;
  if (has(songTitleKeys) && has(songIdKeys)) return _BucketKind.song;

  final path = pathHint.toLowerCase();
  final artistPath =
      path.contains('author') || path.contains('singer') || path.contains('artist');
  final albumPath = path.contains('album');
  final playlistPath =
      path.contains('special') ||
      path.contains('playlist') ||
      path.contains('sheet') ||
      path.contains('gedan');

  // 专辑条目可能同时带 singername/singer 字段：先判专辑，避免被歌手键误吞。
  if (has(albumKeys) ||
      (albumPath && has(const ['name', 'title']) && (has(visualKeys) || has(const ['id'])))) {
    return _BucketKind.album;
  }
  if (has(artistKeys) ||
      (artistPath && has(nameKeys) && has(const ['avatar', 'pic', 'img', 'image']))) {
    return _BucketKind.artist;
  }
  if (has(playlistKeys) ||
      (playlistPath &&
          has(const ['name', 'title']) &&
          (has(visualKeys) || has(const ['id'])))) {
    return _BucketKind.playlist;
  }
  return null;
}

void _collectBuckets(
  Object? node,
  String pathHint,
  _RawSearchBuckets buckets,
  int depth,
) {
  if (depth > 5 || node == null) return;
  if (node is List) {
    for (final entry in node) {
      if (entry is! Map) continue;
      final map = asMap(entry);
      final kind = _classifyBucket(map, pathHint);
      if (kind != null) {
        buckets.add(kind, map);
      } else if (map.values.any((value) => value is List || value is Map)) {
        // 混合模块条目（自身不是结果项，内部还挂着子列表）：继续下钻。
        _collectBuckets(map, pathHint, buckets, depth + 1);
      }
    }
    return;
  }
  if (node is! Map) return;
  final map = asMap(node);
  buckets.captureTotal(map);
  for (final entry in map.entries) {
    final value = entry.value;
    if (value is! List && value is! Map) continue;
    final key = entry.key.toString().toLowerCase();
    _collectBuckets(
      value,
      pathHint.isEmpty ? key : '$pathHint.$key',
      buckets,
      depth + 1,
    );
  }
}

/// 解析综合/混合搜索（`searchComplex` / `searchMixed`）的 Raw 响应。
///
/// 成功信封下从各级嵌套中按字段特征收集单曲/歌手/专辑/歌单结果；失败信封
/// 抛 [SearchEnvelopeException]（UI 据此展示失败重试而非空态）；字段缺失或
/// 结构不符时对应列表为空，不抛异常。
///
/// [supportsPaging] 为 true 时按 total（优先）或当页条数推断 [hasMore]。
SearchAggregateResult parseSearchAggregate(
  Object? raw, {
  int page = 1,
  int pageSize = 30,
  bool supportsPaging = true,
}) {
  _ensureSearchSuccess(raw);
  final buckets = _RawSearchBuckets();
  _collectBuckets(raw, '', buckets, 0);

  var hasMore = false;
  if (supportsPaging) {
    final total = buckets.total;
    if (total != null && total > 0) {
      hasMore = page * pageSize < total;
    } else {
      hasMore =
          buckets.rawSongs >= pageSize ||
          buckets.rawArtists >= pageSize ||
          buckets.rawAlbums >= pageSize ||
          buckets.rawPlaylists >= pageSize;
    }
  }

  return SearchAggregateResult(
    songs: List<Song>.unmodifiable(buckets.songs),
    artists: List<SearchArtistResult>.unmodifiable(buckets.artists),
    albums: List<SearchAlbumResult>.unmodifiable(buckets.albums),
    playlists: List<PlaylistSummary>.unmodifiable(buckets.playlists),
    total: buckets.total,
    hasMore: hasMore,
  );
}

/// 解析 Raw 专辑搜索（`searchAlbum` → `/search/album`）结果。
List<SearchAlbumResult> parseSearchAlbumsRaw(Object? raw) {
  _ensureSearchSuccess(raw);
  final buckets = _RawSearchBuckets();
  _collectBuckets(raw, '', buckets, 0);
  return List<SearchAlbumResult>.unmodifiable(buckets.albums);
}

/// 解析 Raw 歌手/作者搜索（`searchAuthor` → `/search/author`）结果。
List<SearchArtistResult> parseSearchArtistsRaw(Object? raw) {
  _ensureSearchSuccess(raw);
  final buckets = _RawSearchBuckets();
  _collectBuckets(raw, '', buckets, 0);
  return List<SearchArtistResult>.unmodifiable(buckets.artists);
}

/// 解析 Raw 歌单搜索（`searchSpecial` → `/search/special`）结果。
List<PlaylistSummary> parseSearchPlaylistsRaw(Object? raw) {
  _ensureSearchSuccess(raw);
  final buckets = _RawSearchBuckets();
  _collectBuckets(raw, '', buckets, 0);
  return List<PlaylistSummary>.unmodifiable(buckets.playlists);
}
