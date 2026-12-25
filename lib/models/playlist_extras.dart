import 'model_parsing.dart';
import 'playlist.dart';
import 'song.dart';

/// 校验 Raw 透传读接口的失败信封：成功返回 null，失败返回错误信息。
///
/// 成功条件与 `music_api.dart` 写操作校验口径一致：
/// `status` 为 1/200 或缺省，且 `err_code`/`error_code`/`errcode`/
/// `errorCode`/`errCode` 为 0 或缺省。已被传输层解包、不含信封字段的
/// 响应同样视为成功。
String? rawApiFailureMessage(Map<String, dynamic> json) {
  final rawStatus = json['status'];
  final statusText = rawStatus?.toString().trim();
  final hasStatus = statusText != null && statusText.isNotEmpty;
  final status = asInt(rawStatus);

  Object? rawCode;
  for (final key in const [
    'err_code',
    'error_code',
    'errcode',
    'errorCode',
    'errCode',
  ]) {
    final value = json[key];
    if (value != null && value.toString().trim().isNotEmpty) {
      rawCode = value;
      break;
    }
  }
  final hasCode = rawCode != null;
  final code = asInt(rawCode);
  final okStatus = !hasStatus || status == 1 || status == 200;
  final okCode = !hasCode || code == 0;
  if (okStatus && okCode) return null;

  for (final key in const [
    'error',
    'errmsg',
    'error_msg',
    'error_message',
    'message',
    'msg',
    'err',
  ]) {
    final message = asString(json[key]);
    if (message != null) return message;
  }
  if (hasCode) {
    return '服务返回错误（错误码：${rawCode.toString().trim()}）';
  }
  if (hasStatus) {
    return '服务返回错误（状态码：$statusText）';
  }
  return '服务返回错误';
}

/// Raw 透传响应兼容：真实通道会把 `{status, data}` 的 `data` 解包成根
/// （数组变成裸数组后由 MusicApi 包成 `{'data': raw}`），测试替身也可能
/// 返回未解包信封；这里同时兼容 `data` 为 Map / List 以及已解包形态。
Map<String, dynamic> _unwrapRawPayload(Map<String, dynamic> json) {
  final data = json['data'];
  if (data is Map) return asMap(data);
  if (data is List) return {'list': data};
  return json;
}

Object? _pickRaw(Map<String, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final value = map[key];
    if (value == null) continue;
    if (value is String && value.trim().isEmpty) continue;
    return value;
  }
  return null;
}

String? _pickString(Map<String, dynamic> map, List<String> keys) =>
    asString(_pickRaw(map, keys));

int? _pickInt(Map<String, dynamic> map, List<String> keys) =>
    asInt(_pickRaw(map, keys));

double? _pickDouble(Map<String, dynamic> map, List<String> keys) {
  final raw = _pickRaw(map, keys);
  if (raw == null) return null;
  if (raw is num) return raw.toDouble();
  return double.tryParse(raw.toString().trim());
}

List<dynamic> _pickList(Map<String, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final value = map[key];
    if (value is List && value.isNotEmpty) return value;
  }
  for (final key in keys) {
    final value = map[key];
    if (value is List) return value;
  }
  return const [];
}

Map<String, dynamic> _pickMap(Map<String, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final value = map[key];
    if (value is Map) {
      final result = asMap(value);
      if (result.isNotEmpty) return result;
    }
  }
  return const {};
}

List<String> _parseTagNames(Object? raw) {
  final names = <String>[];
  for (final entry in asList(raw)) {
    final name = entry is Map
        ? _pickString(asMap(entry), const [
            'tag_name',
            'name',
            'title',
            'tagName',
          ])
        : asString(entry);
    if (name != null && !names.contains(name)) names.add(name);
  }
  return List.unmodifiable(names);
}

// ----- 歌单标签（GET /playlist/tags） -----

class PlaylistTagItem {
  const PlaylistTagItem({required this.id, required this.name});

  final String id;
  final String name;
}

class PlaylistTagGroup {
  const PlaylistTagGroup({
    required this.id,
    required this.name,
    required this.tags,
  });

  final String id;
  final String name;
  final List<PlaylistTagItem> tags;
}

class PlaylistTagCatalog {
  const PlaylistTagCatalog({this.groups = const []});

  final List<PlaylistTagGroup> groups;

  bool get isEmpty => allTags.isEmpty;

  List<PlaylistTagItem> get allTags => [
    for (final group in groups) ...group.tags,
  ];
}

/// 解析 `/playlist/tags`：真实响应 `data` 为分类数组，每项
/// `{tag_id, tag_name, son: [{tag_id, tag_name, parent_id}]}`；
/// 同时兼容 `children`/`tags` 子列表的平铺/嵌套变体。
PlaylistTagCatalog parsePlaylistTags(Map<String, dynamic> json) {
  final payload = _unwrapRawPayload(json);
  final rawList = _pickList(payload, const [
    'list',
    'tags',
    'info',
    'categories',
    'data',
    'son',
    'items',
  ]);
  final groups = <PlaylistTagGroup>[];
  final loose = <PlaylistTagItem>[];

  for (final raw in rawList) {
    final map = asMap(raw);
    if (map.isEmpty) continue;
    final groupName = _pickString(map, const [
      'tag_name',
      'name',
      'category_name',
      'title',
      'tagName',
    ]);
    final groupId =
        _pickString(map, const ['tag_id', 'category_id', 'id', 'tagId']) ?? '';
    final childList = _pickList(map, const [
      'son',
      'children',
      'tags',
      'list',
      'sub_tags',
      'subTags',
      'sons',
      'items',
    ]);
    final tags = <PlaylistTagItem>[];
    final seen = <String>{};
    for (final childRaw in childList) {
      final child = asMap(childRaw);
      if (child.isEmpty) continue;
      final name = _pickString(child, const [
        'tag_name',
        'name',
        'title',
        'tagName',
      ]);
      final id = _pickString(child, const ['tag_id', 'id', 'tagId']);
      if (name == null || id == null) continue;
      if (!seen.add('$id|$name')) continue;
      tags.add(PlaylistTagItem(id: id, name: name));
    }
    if (tags.isNotEmpty) {
      if (groupName != null || groupId.isNotEmpty) {
        groups.add(
          PlaylistTagGroup(
            id: groupId,
            name: groupName ?? '',
            tags: List.unmodifiable(tags),
          ),
        );
      } else {
        loose.addAll(tags);
      }
    } else if (groupName != null) {
      final id = _pickString(map, const ['tag_id', 'id', 'tagId']);
      if (id != null) loose.add(PlaylistTagItem(id: id, name: groupName));
    }
  }

  if (loose.isNotEmpty) {
    if (groups.isEmpty) {
      groups.add(
        PlaylistTagGroup(id: '', name: '', tags: List.unmodifiable(loose)),
      );
    } else {
      groups.add(
        PlaylistTagGroup(id: '_ungrouped', name: '更多', tags: List.unmodifiable(loose)),
      );
    }
  }
  return PlaylistTagCatalog(groups: List.unmodifiable(groups));
}

// ----- 音效歌单（GET /playlist/effect） -----

class EffectPlaylistEntry {
  const EffectPlaylistEntry({
    required this.playlist,
    this.tags = const [],
    this.intro,
  });

  final PlaylistSummary playlist;
  final List<String> tags;
  final String? intro;
}

class EffectPlaylistPage {
  const EffectPlaylistPage({
    required this.items,
    required this.hasMore,
    this.total,
  });

  final List<EffectPlaylistEntry> items;
  final bool hasMore;
  final int? total;
}

/// 解析 `/playlist/effect`：真实响应 `data` 为
/// `{has_next, total, info: [{global_collection_id, name, pic, count,
/// heat, list_create_username, musiclib_tags, intro, ...}]}`。
EffectPlaylistPage parseEffectPlaylistPage(
  Map<String, dynamic> json, {
  int pageSize = 30,
}) {
  final payload = _unwrapRawPayload(json);
  final rawList = _pickList(payload, const [
    'info',
    'list',
    'lists',
    'playlists',
    'items',
    'data',
  ]);
  final items = <EffectPlaylistEntry>[];
  final seenIds = <String>{};
  for (final raw in rawList) {
    final map = asMap(raw);
    if (map.isEmpty) continue;
    final gid = _pickString(map, const [
      'global_collection_id',
      'list_create_gid',
      'gid',
      'collection_id',
    ]);
    final listId = _pickString(map, const [
      'list_create_listid',
      'listid',
      'id',
    ]);
    final id = gid ?? listId;
    if (id == null || !seenIds.add(id)) continue;
    final title =
        _pickString(map, const [
          'name',
          'specialname',
          'title',
          'collection_name',
        ]) ??
        '音效歌单';
    final creator = _pickString(map, const [
      'list_create_username',
      'nickname',
      'creator_name',
      'user_name',
    ]);
    final intro = _pickString(map, const ['intro', 'info', 'description']);
    final summary = PlaylistSummary(
      id: id,
      title: title,
      subtitle: intro ?? creator,
      coverUrl: normalizeImageUrl(
        _pickString(map, const [
          'pic',
          'img',
          'cover',
          'icon',
          'imgurl',
          'flexible_cover',
        ]),
      ),
      songCount: _pickInt(map, const ['count', 'song_count', 'songCount']),
      playCount: _pickInt(map, const [
        'heat',
        'play_count',
        'playCount',
        'total_play_count',
      ]),
      creatorName: creator,
      creatorUserId: _pickString(map, const [
        'list_create_userid',
        'userid',
        'create_userid',
      ]),
      sourceGlobalId: gid ?? id,
      sourceListId: listId,
      type: _pickInt(map, const ['type']),
      source: _pickInt(map, const ['source']),
      listId: listId,
    );
    items.add(
      EffectPlaylistEntry(
        playlist: summary,
        intro: intro,
        tags: _parseTagNames(
          _pickRaw(map, const ['musiclib_tags', 'tags', 'tag_list', 'tagList']),
        ),
      ),
    );
  }
  final rawHasNext = _pickRaw(payload, const [
    'has_next',
    'hasNext',
    'has_more',
    'hasMore',
  ]);
  final hasMore =
      (rawHasNext == null ? null : asBool(rawHasNext)) ??
      (items.isNotEmpty && items.length >= pageSize);
  return EffectPlaylistPage(
    items: List.unmodifiable(items),
    hasMore: hasMore,
    total: _pickInt(payload, const ['total', 'count']),
  );
}

// ----- 曲谱模型（/sheet/*） -----

class SheetSong {
  const SheetSong({
    required this.name,
    required this.artist,
    required this.hash,
    this.albumAudioId,
    this.audioId,
    this.albumId,
    this.coverUrl,
    this.duration,
    this.isPublish,
    this.viewNum,
  });

  final String name;
  final String artist;
  final String hash;
  final String? albumAudioId;
  final String? audioId;
  final String? albumId;
  final String? coverUrl;
  final Duration? duration;
  final int? isPublish;
  final int? viewNum;

  String get dedupeKey =>
      hash.isNotEmpty ? hash : (albumAudioId ?? audioId ?? name);

  Song toSong() {
    return Song(
      id: albumAudioId ?? audioId ?? (hash.isNotEmpty ? hash : name),
      title: name,
      artist: artist,
      hash: hash,
      albumId: albumId,
      albumAudioId: albumAudioId,
      coverUrl: coverUrl,
      duration: duration,
    );
  }

  /// 兼容合集详情 `song_list`（`song_name`/`author`/`pic`）、
  /// 曲谱清单 `song`（`songname`/`author_name`/`album_cover`）与详情内嵌
  /// `song` 三种条目。
  static SheetSong? fromMap(
    Map<String, dynamic> json, {
    String? fallbackTitle,
    String? fallbackArtist,
    String? fallbackCover,
    String? fallbackAlbumAudioId,
    String? fallbackAudioId,
  }) {
    if (json.isEmpty) return null;
    final name = _pickString(json, const [
      'song_name',
      'songname',
      'SongName',
      'name',
      'title',
      'filename',
    ]) ?? asString(fallbackTitle);
    final hash =
        _pickString(json, const ['hash', 'Hash', 'FileHash']) ?? '';
    final albumAudioId =
        _pickString(json, const [
          'album_audio_id',
          'albumAudioId',
          'mixsongid',
          'MixSongID',
        ]) ??
        asString(fallbackAlbumAudioId);
    if (name == null && hash.isEmpty && albumAudioId == null) return null;
    final artist =
        _pickString(json, const [
          'author',
          'author_name',
          'singername',
          'singer_name',
          'singer',
          'SingerName',
        ]) ??
        asString(fallbackArtist) ??
        '未知艺人';
    final coverRaw = _pickString(json, const [
      'pic',
      'album_cover',
      'cover',
      'img',
      'cover_url',
      'sizable_cover',
      'Image',
    ]);
    final duration =
        durationFromMilliseconds(
          _pickRaw(json, const ['audio_length', 'timelen']),
        ) ??
        durationFromSeconds(_pickRaw(json, const ['duration']));
    return SheetSong(
      name: name ?? '未知歌曲',
      artist: artist,
      hash: hash,
      albumAudioId: albumAudioId,
      audioId:
          _pickString(json, const [
            'audio_id',
            'audioId',
            'ori_audio_id',
          ]) ??
          asString(fallbackAudioId),
      albumId: _pickString(json, const ['album_id', 'albumId', 'AlbumID']),
      coverUrl:
          normalizeImageUrl(coverRaw) ?? normalizeImageUrl(asString(fallbackCover)),
      duration: duration,
      isPublish: _pickInt(json, const ['is_publish', 'isPublish']),
      viewNum: _pickInt(json, const ['view_num', 'viewNum']),
    );
  }
}

class SheetOpernItem {
  const SheetOpernItem({
    required this.id,
    this.opernName,
    this.songName,
    this.author,
    this.coverUrl,
    this.opernType,
    this.source,
    this.versionInfo,
    this.opernTune,
    this.viewNum,
    this.avgScore,
    this.pics = const [],
    this.previewUrl,
    this.publisherName,
    this.publisherAvatar,
    this.albumAudioId,
    this.audioId,
    this.hash,
  });

  final String id;
  final String? opernName;
  final String? songName;
  final String? author;
  final String? coverUrl;
  final int? opernType;
  final String? source;
  final String? versionInfo;
  final String? opernTune;
  final int? viewNum;
  final double? avgScore;
  final List<String> pics;
  final String? previewUrl;
  final String? publisherName;
  final String? publisherAvatar;
  final String? albumAudioId;
  final String? audioId;
  final String? hash;

  String get dedupeKey => id.isNotEmpty
      ? '$id|${source ?? ''}|${versionInfo ?? ''}'
      : '${opernName ?? ''}|${songName ?? ''}|${versionInfo ?? ''}|${source ?? ''}';

  /// 列表主标题：热门条目用 `opern_name`，歌曲曲谱条目用 `version_info`。
  String get displayTitle =>
      opernName ?? versionInfo ?? songName ?? '曲谱';

  static SheetOpernItem? fromMap(
    Map<String, dynamic> json, {
    String? fallbackSongName,
    String? fallbackAuthor,
    String? fallbackCover,
    String? fallbackAlbumAudioId,
    String? fallbackAudioId,
  }) {
    if (json.isEmpty) return null;
    final third = _pickMap(json, const ['third']);
    final gUser = _pickMap(json, const ['g_user', 'gUser']);
    final gStats = _pickMap(json, const ['g_stats', 'gStats']);
    final id = _pickString(json, const ['opern_id', 'id', 'opernId']) ?? '';
    final opernName = _pickString(json, const [
      'opern_name',
      'name',
      'title',
      'opernName',
    ]);
    final songName =
        _pickString(json, const [
          'song_name',
          'songname',
          'songName',
          'filename',
        ]) ??
        asString(fallbackSongName) ??
        opernName;
    final author =
        _pickString(json, const [
          'opern_author',
          'author_name',
          'author',
          'singer_name',
          'singername',
        ]) ??
        asString(fallbackAuthor);
    final coverRaw = _pickString(json, const [
      'opern_cover',
      'cover',
      'pic',
      'img',
      'cover_url',
      'album_cover',
    ]);
    final pics = <String>[];
    for (final raw in _pickList(json, const [
      'pics',
      'preview_pics',
      'images',
    ])) {
      final url = normalizeImageUrl(asString(raw));
      if (url != null && !pics.contains(url)) pics.add(url);
    }
    final versionInfo = _pickString(json, const [
      'version_info',
      'versionInfo',
    ]);
    if (id.isEmpty &&
        opernName == null &&
        versionInfo == null &&
        songName == null) {
      return null;
    }
    return SheetOpernItem(
      id: id,
      opernName: opernName,
      songName: songName,
      author: author,
      coverUrl:
          normalizeImageUrl(coverRaw) ??
          normalizeImageUrl(asString(fallbackCover)),
      opernType: _pickInt(json, const ['opern_type', 'opernType', 'type']),
      source: _pickString(json, const ['source']),
      versionInfo: versionInfo,
      opernTune: _pickString(json, const ['opern_tune', 'opernTune']),
      viewNum:
          _pickInt(json, const ['view_num', 'viewNum']) ??
          asInt(gStats['display_count']),
      avgScore: _pickDouble(json, const ['avg_score', 'avgScore', 'score']),
      pics: List.unmodifiable(pics),
      previewUrl:
          asString(third['preview_url']) ??
          _pickString(json, const ['preview_url', 'previewUrl']),
      publisherName:
          asString(gUser['nickname']) ??
          _pickString(json, const ['publisher_name', 'nickname']),
      publisherAvatar:
          normalizeImageUrl(asString(gUser['avatar'])) ??
          normalizeImageUrl(_pickString(json, const ['avatar'])),
      albumAudioId:
          _pickString(json, const ['album_audio_id', 'albumAudioId']) ??
          asString(fallbackAlbumAudioId),
      audioId:
          _pickString(json, const ['audio_id', 'audioId']) ??
          asString(fallbackAudioId),
      hash: _pickString(json, const ['hash']),
    );
  }
}

class SheetCollectionItem {
  const SheetCollectionItem({
    required this.id,
    required this.title,
    this.coverUrl,
    this.tags = const [],
    this.viewNum,
    this.collectionType,
    this.info,
    this.songPreview = const [],
    this.total,
  });

  final String id;
  final String title;
  final String? coverUrl;
  final List<String> tags;
  final int? viewNum;
  final int? collectionType;
  final String? info;
  final List<SheetSong> songPreview;
  final int? total;
}

List<dynamic> _collectionRootLists(Map<String, dynamic> payload) {
  final result = <dynamic>[];
  void addFrom(Object? value) {
    if (value is List) {
      result.addAll(value);
      return;
    }
    final map = asMap(value);
    if (map.isEmpty) return;
    for (final key in const [
      'list',
      'info',
      'collections',
      'collection_list',
      'items',
    ]) {
      final nested = map[key];
      if (nested is List) result.addAll(nested);
    }
  }

  addFrom(payload['good_selection']);
  for (final key in const [
    'list',
    'info',
    'collections',
    'collection_list',
    'items',
    'module_list',
  ]) {
    final value = payload[key];
    if (value is List || value is Map) addFrom(value);
  }
  if (result.isEmpty) {
    // 兜底：不同 position 可能返回其它模块键，扫描一层 Map 值的 list。
    for (final value in payload.values) {
      if (value is Map) addFrom(value);
    }
  }
  return result;
}

/// 解析 `/sheet/collection`：真实响应 `data.good_selection.list`（已解包后
/// 为 `good_selection.list`），每项含 `collection_id`、`title`、`icon`、
/// `tag_list`、`view_num`、`song_list`、`info` 等。
List<SheetCollectionItem> parseSheetCollections(Map<String, dynamic> json) {
  final payload = _unwrapRawPayload(json);
  final rawList = _collectionRootLists(payload);
  final items = <SheetCollectionItem>[];
  final seen = <String>{};
  for (final raw in rawList) {
    final map = asMap(raw);
    if (map.isEmpty) continue;
    final id = _pickString(map, const [
      'collection_id',
      'collectionId',
      'global_collection_id',
      'id',
    ]);
    if (id == null || !seen.add(id)) continue;
    final title =
        _pickString(map, const [
          'title',
          'name',
          'collection_name',
          'specialname',
        ]) ??
        '曲谱合集';
    final preview = <SheetSong>[];
    for (final songRaw in _pickList(map, const [
      'song_list',
      'songs',
      'audio_list',
    ])) {
      final song = SheetSong.fromMap(asMap(songRaw));
      if (song != null) preview.add(song);
    }
    items.add(
      SheetCollectionItem(
        id: id,
        title: title,
        coverUrl: normalizeImageUrl(
          _pickString(map, const [
            'icon',
            'img_url',
            'cover',
            'img',
            'pic',
            'imgurl',
          ]),
        ),
        tags: _parseTagNames(
          _pickRaw(map, const ['tag_list', 'tags', 'tagList']),
        ),
        viewNum: _pickInt(map, const ['view_num', 'viewNum']),
        collectionType: _pickInt(map, const [
          'collection_type',
          'collectionType',
        ]),
        info: _pickString(map, const ['info', 'intro', 'description']),
        songPreview: List.unmodifiable(preview),
        total: _pickInt(map, const ['total', 'song_count', 'count']) ??
            (preview.isEmpty ? null : preview.length),
      ),
    );
  }
  return List.unmodifiable(items);
}

class SheetCollectionDetail {
  const SheetCollectionDetail({
    this.name,
    this.coverUrl,
    this.author,
    this.authorAvatar,
    this.tags = const [],
    this.info,
    this.total,
    this.viewNum,
    this.opernType,
    this.collectionType,
    this.songs = const [],
    this.operns = const [],
  });

  final String? name;
  final String? coverUrl;
  final String? author;
  final String? authorAvatar;
  final List<String> tags;
  final String? info;
  final int? total;
  final int? viewNum;
  final int? opernType;
  final int? collectionType;
  final List<SheetSong> songs;
  final List<SheetOpernItem> operns;

  bool get isEmpty =>
      name == null &&
      songs.isEmpty &&
      operns.isEmpty &&
      coverUrl == null &&
      info == null;
}

/// 解析 `/sheet/collection/detail`：`data` 含 `name`、`img_url`、`author`、
/// `tag_list`、`total`、`song_list`（歌曲）与 `opern_list`（曲谱条目）。
SheetCollectionDetail parseSheetCollectionDetail(Map<String, dynamic> json) {
  final payload = _unwrapRawPayload(json);
  final songs = <SheetSong>[];
  final seenSongs = <String>{};
  for (final raw in _pickList(payload, const [
    'song_list',
    'songs',
    'audio_list',
  ])) {
    final song = SheetSong.fromMap(asMap(raw));
    if (song == null || !seenSongs.add(song.dedupeKey)) continue;
    songs.add(song);
  }
  final operns = <SheetOpernItem>[];
  final seenOperns = <String>{};
  for (final raw in _pickList(payload, const [
    'opern_list',
    'operns',
    'sheet_list',
    'sheets',
    'opernList',
  ])) {
    final opern = SheetOpernItem.fromMap(asMap(raw));
    if (opern == null || !seenOperns.add(opern.dedupeKey)) continue;
    operns.add(opern);
  }
  return SheetCollectionDetail(
    name: _pickString(payload, const ['name', 'title', 'collection_name']),
    coverUrl: normalizeImageUrl(
      _pickString(payload, const ['img_url', 'cover', 'icon', 'pic', 'img']),
    ),
    author: _pickString(payload, const ['author', 'author_name', 'nickname']),
    authorAvatar: normalizeImageUrl(
      _pickString(payload, const ['author_avatar', 'avatar']),
    ),
    tags: _parseTagNames(
      _pickRaw(payload, const ['tag_list', 'tags', 'tagList']),
    ),
    info: _pickString(payload, const ['info', 'intro', 'description']),
    total: _pickInt(payload, const ['total', 'song_count', 'count']),
    viewNum: _pickInt(payload, const ['view_num', 'viewNum']),
    opernType: _pickInt(payload, const ['opern_type', 'opernType']),
    collectionType: _pickInt(payload, const [
      'collection_type',
      'collectionType',
    ]),
    songs: List.unmodifiable(songs),
    operns: List.unmodifiable(operns),
  );
}

/// 解析 `/sheet/hot`：真实响应解包后为 `{list: [{opern_id, opern_name,
/// opern_author, opern_cover, opern_type, source, view_num, album_audio_id,
/// song_name, ...}]}`。
List<SheetOpernItem> parseSheetHot(Map<String, dynamic> json) {
  final payload = _unwrapRawPayload(json);
  final rawList = _pickList(payload, const [
    'list',
    'info',
    'operns',
    'sheet_list',
    'items',
    'data',
  ]);
  final items = <SheetOpernItem>[];
  final seen = <String>{};
  for (final raw in rawList) {
    final item = SheetOpernItem.fromMap(asMap(raw));
    if (item == null || !seen.add(item.dedupeKey)) continue;
    items.add(item);
  }
  return List.unmodifiable(items);
}

class SheetListResult {
  const SheetListResult({this.song, this.total, this.items = const []});

  final SheetSong? song;
  final int? total;
  final List<SheetOpernItem> items;

  bool get isEmpty => items.isEmpty;
}

/// 解析 `/sheet/list`：真实响应解包后为 `{song: {...}, total, list: [...]}`。
SheetListResult parseSheetList(Map<String, dynamic> json) {
  final payload = _unwrapRawPayload(json);
  final songMap = _pickMap(payload, const ['song']);
  final song = songMap.isEmpty ? null : SheetSong.fromMap(songMap);
  final rawList = _pickList(payload, const [
    'list',
    'info',
    'operns',
    'sheet_list',
    'items',
    'data',
  ]);
  final items = <SheetOpernItem>[];
  final seen = <String>{};
  for (final raw in rawList) {
    final item = SheetOpernItem.fromMap(
      asMap(raw),
      fallbackSongName: song?.name,
      fallbackAuthor: song?.artist,
      fallbackCover: song?.coverUrl,
      fallbackAlbumAudioId: song?.albumAudioId,
      fallbackAudioId: song?.audioId,
    );
    if (item == null || !seen.add(item.dedupeKey)) continue;
    items.add(item);
  }
  return SheetListResult(
    song: song,
    total: _pickInt(payload, const ['total', 'count']),
    items: List.unmodifiable(items),
  );
}

class SheetDetail {
  const SheetDetail({
    this.id,
    this.name,
    this.author,
    this.opernType,
    this.tune,
    this.versionInfo,
    this.source,
    this.coverUrl,
    this.pics = const [],
    this.previewUrl,
    this.song,
    this.publisherName,
    this.publisherAvatar,
    this.viewNum,
    this.avgScore,
    this.releasedAt,
    this.aiOpernCount = 0,
  });

  final String? id;
  final String? name;
  final String? author;
  final int? opernType;
  final String? tune;
  final String? versionInfo;
  final String? source;
  final String? coverUrl;
  final List<String> pics;
  final String? previewUrl;
  final SheetSong? song;
  final String? publisherName;
  final String? publisherAvatar;
  final int? viewNum;
  final double? avgScore;
  final String? releasedAt;
  final int aiOpernCount;

  bool get isEmpty =>
      id == null &&
      name == null &&
      author == null &&
      versionInfo == null &&
      song == null &&
      pics.isEmpty &&
      coverUrl == null;

  bool get hasPlayableSong => song != null && song!.hash.isNotEmpty;
}

/// 解析 `/sheet/detail`：真实响应 `data` 含 `id`、`opern_name`、
/// `opern_author`、`opern_type`、`opern_tune`、`version_info`、`source`、
/// `pics`、`ai_opern`、`g_user`、内嵌 `song` 等。
SheetDetail parseSheetDetail(Map<String, dynamic> json) {
  final payload = _unwrapRawPayload(json);
  final songMap = _pickMap(payload, const ['song']);
  final hasInlineSong = _pickRaw(payload, const [
        'song_name',
        'songname',
        'hash',
        'SongName',
      ]) !=
      null;
  final song = songMap.isNotEmpty
      ? SheetSong.fromMap(songMap)
      : (hasInlineSong ? SheetSong.fromMap(payload) : null);
  final pics = <String>[];
  for (final raw in _pickList(payload, const [
    'pics',
    'preview_pics',
    'images',
  ])) {
    final url = normalizeImageUrl(asString(raw));
    if (url != null && !pics.contains(url)) pics.add(url);
  }
  final gUser = _pickMap(payload, const ['g_user', 'gUser']);
  final gStats = _pickMap(payload, const ['g_stats', 'gStats']);
  final third = _pickMap(payload, const ['third']);
  final cover =
      normalizeImageUrl(
        _pickString(payload, const [
          'opern_cover',
          'cover',
          'pic',
          'img',
          'album_cover',
        ]),
      ) ??
      song?.coverUrl ??
      (pics.isNotEmpty ? pics.first : null);
  return SheetDetail(
    id: _pickString(payload, const ['id', 'opern_id']),
    name: _pickString(payload, const ['opern_name', 'name', 'title']),
    author: _pickString(payload, const [
      'opern_author',
      'author',
      'author_name',
    ]),
    opernType: _pickInt(payload, const ['opern_type', 'opernType']),
    tune: _pickString(payload, const ['opern_tune', 'tune', 'opernTune']),
    versionInfo: _pickString(payload, const ['version_info', 'versionInfo']),
    source: _pickString(payload, const ['source']),
    coverUrl: cover,
    pics: List.unmodifiable(pics),
    previewUrl:
        asString(third['preview_url']) ??
        _pickString(payload, const ['preview_url', 'previewUrl']),
    song: song,
    publisherName:
        asString(gUser['nickname']) ??
        _pickString(payload, const ['publisher_name', 'nickname']),
    publisherAvatar:
        normalizeImageUrl(asString(gUser['avatar'])) ??
        normalizeImageUrl(_pickString(payload, const ['avatar'])),
    viewNum:
        _pickInt(payload, const ['view_num', 'viewNum']) ??
        asInt(gStats['display_count']),
    avgScore: _pickDouble(payload, const ['avg_score', 'avgScore', 'score']),
    releasedAt: _pickString(payload, const ['released_at', 'created_at']),
    aiOpernCount: asList(payload['ai_opern']).length,
  );
}

/// 曲谱类型标签（`opern_type`：0 全部，1 钢琴，2 吉他，3 鼓谱，4 尤克里里，
/// 98 简谱，99 其他，100 智能钢琴简谱）。
String sheetOpernTypeLabel(int? type) {
  switch (type) {
    case 1:
      return '钢琴谱';
    case 2:
      return '吉他谱';
    case 3:
      return '鼓谱';
    case 4:
      return '尤克里里谱';
    case 98:
      return '简谱';
    case 99:
      return '其他曲谱';
    case 100:
      return '钢琴简谱';
    default:
      return '曲谱';
  }
}

/// 歌曲曲谱清单页的类型筛选选项（value 对应 `opern_type`）。
const List<({int value, String label})> sheetOpernFilterOptions = [
  (value: 0, label: '全部'),
  (value: 1, label: '钢琴'),
  (value: 2, label: '吉他'),
  (value: 3, label: '鼓谱'),
  (value: 4, label: '尤克里里'),
  (value: 98, label: '简谱'),
  (value: 99, label: '其他'),
];
