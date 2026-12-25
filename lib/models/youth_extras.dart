import 'model_parsing.dart';
import 'song.dart';
import 'user_activity.dart'
    show
        envelopeErrorMessage,
        findObjectList,
        isSuccessEnvelope,
        parseFlexibleDateTime;

/// 青春（概念版）接口的容错解析模型。
///
/// 这些接口均为 Raw 透传：字段可能是 snake_case / camelCase、扁平或
/// base / audio_info / album_info 嵌套、多层 data / info 包裹，
/// 也可能因传输层解包呈现为 {'data': [...]} 或单对象。失败时读接口可能
/// 返回原始失败信封而非抛异常，解析前先按统一口径区分失败与空数据；
/// 所有解析函数都不抛异常，脏数据降级为空条目或空结果。

/// 读接口失败信封对应的异常（用于 UI 通过 friendlyServiceErrorMessage
/// 统一转换失败文案，避免把上游原始错误透出给用户）。
class YouthRequestException implements Exception {
  const YouthRequestException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 青春列表类读接口的统一解析结果。
class YouthListResult<T> {
  YouthListResult.success(List<T> items, {this.hasMore = false, this.total})
    : isSuccess = true,
      items = List<T>.unmodifiable(items),
      errorMessage = null;

  YouthListResult.failure(this.errorMessage)
    : isSuccess = false,
      items = const [],
      hasMore = false,
      total = null;

  final bool isSuccess;
  final List<T> items;
  final bool hasMore;
  final int? total;
  final String? errorMessage;
}

// ---------------------------------------------------------------------------
// 通用取值工具
// ---------------------------------------------------------------------------

bool _looksLikeJsonText(String text) {
  final t = text.trim();
  return t.length > 2 && t.startsWith('{') && t.endsWith('}');
}

String? _pickString(
  List<Map<String, dynamic>> layers,
  List<String> keys, {
  bool skipJson = false,
}) {
  for (final layer in layers) {
    for (final key in keys) {
      final value = layer[key];
      if (value == null || value is Map || value is List) continue;
      final text = asString(value);
      if (text == null) continue;
      if (skipJson && _looksLikeJsonText(text)) continue;
      return text;
    }
  }
  return null;
}

num? _numValue(Object? value) {
  if (value == null || value is Map || value is List || value is bool) {
    return null;
  }
  if (value is num) return value.isFinite ? value : null;
  return num.tryParse(value.toString().trim());
}

int? _intValue(Object? value) {
  if (value == null || value is Map || value is List) return null;
  if (value is int) return value;
  return _numValue(value)?.toInt();
}

bool? _boolValue(Object? value) {
  if (value == null || value is Map || value is List) return null;
  if (value is bool) return value;
  if (value is num) return value != 0;
  final text = value.toString().trim().toLowerCase();
  if (text.isEmpty) return null;
  if (text == '1' ||
      text == 'true' ||
      text == 'yes' ||
      text == 'y' ||
      text == 'on') {
    return true;
  }
  if (text == '0' ||
      text == 'false' ||
      text == 'no' ||
      text == 'n' ||
      text == 'off') {
    return false;
  }
  return null;
}

int? _pickInt(List<Map<String, dynamic>> layers, List<String> keys) {
  for (final layer in layers) {
    for (final key in keys) {
      final parsed = _intValue(layer[key]);
      if (parsed != null) return parsed;
    }
  }
  return null;
}

bool? _pickBool(List<Map<String, dynamic>> layers, List<String> keys) {
  for (final layer in layers) {
    for (final key in keys) {
      final parsed = _boolValue(layer[key]);
      if (parsed != null) return parsed;
    }
  }
  return null;
}

Object? _pickScalar(List<Map<String, dynamic>> layers, List<String> keys) {
  for (final layer in layers) {
    for (final key in keys) {
      final value = layer[key];
      if (value == null || value is Map || value is List) continue;
      if (asString(value) != null) return value;
    }
  }
  return null;
}

DateTime? _pickDateTime(
  List<Map<String, dynamic>> layers,
  List<String> keys,
) {
  final value = _pickScalar(layers, keys);
  if (value == null) return null;
  return _safeDateTime(value);
}

DateTime? _safeDateTime(Object? value) {
  try {
    return parseFlexibleDateTime(value);
  } catch (_) {
    return null;
  }
}

String _formatDateTime(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}:${two(time.minute)}';
}

List<Map<String, dynamic>> _layersOf(
  Map<String, dynamic> raw,
  List<String> nestedKeys,
) {
  final layers = <Map<String, dynamic>>[raw];
  for (final key in nestedKeys) {
    final value = raw[key];
    if (value is Map) {
      final map = asMap(value);
      if (map.isNotEmpty) layers.add(map);
    }
  }
  return layers;
}

/// 在响应中定位条目列表：先按显式列表字段在根 / data / info 中查找；
/// 未命中列表时再兜底单对象形态（详情接口的 data: {...}、data: {info: {...}}）。
List<Map<String, dynamic>> _findItems(
  Map<String, dynamic> raw, {
  required List<String> listKeys,
  required bool Function(Map<String, dynamic>) looksLikeItem,
}) {
  final listed = findObjectList(raw, keys: listKeys);
  if (listed.isNotEmpty) return listed;

  final singles = <Map<String, dynamic>>[];
  final visited = <Object>[];
  void consider(Object? node, int depth) {
    if (node == null || depth > 4 || singles.isNotEmpty) return;
    if (node is List) {
      for (final entry in node) {
        if (entry is Map) {
          final map = asMap(entry);
          if (map.isNotEmpty && looksLikeItem(map)) {
            singles.add(map);
            return;
          }
        }
      }
      return;
    }
    if (node is! Map) return;
    if (visited.any((item) => identical(item, node))) return;
    visited.add(node);
    final map = asMap(node);
    if (map.isEmpty) return;
    if (looksLikeItem(map)) {
      singles.add(map);
      return;
    }
    for (final key in const [
      'data',
      'result',
      'info',
      'response',
      'channel',
      'channel_info',
      'channelInfo',
      'collection',
      'collection_info',
      'collectionInfo',
      'song',
      'song_info',
      'songInfo',
      'dynamic',
      'dynamic_info',
      'dynamicInfo',
      'detail',
      'user',
      'user_info',
      'userInfo',
      'content',
      'list',
      'items',
    ]) {
      if (!map.containsKey(key)) continue;
      consider(map[key], depth + 1);
      if (singles.isNotEmpty) return;
    }
  }

  consider(raw, 0);
  return singles;
}

int? _totalFromCandidates(List<Map<String, dynamic>> candidates) {
  for (final map in candidates) {
    for (final key in const [
      'total',
      'total_count',
      'totalCount',
      'total_num',
      'totalNum',
      'total_size',
      'totalSize',
    ]) {
      final value = _intValue(map[key]);
      if (value != null && value >= 0) return value;
    }
  }
  return null;
}

/// 解析 has_more / total 等分页元数据；缺失时按「本页数量是否达到
/// pageSize」保守推断（上游分页接口默认 pageSize 与请求一致）。
(bool, int?) _resolveHasMore(
  Map<String, dynamic> raw, {
  required int itemCount,
  required int loadedBefore,
  required int pageSize,
}) {
  final candidates = <Map<String, dynamic>>[raw];
  final data = raw['data'];
  if (data is Map) {
    final dataMap = asMap(data);
    candidates.add(dataMap);
    for (final key in const [
      'page_info',
      'pageInfo',
      'pagination',
      'paging',
      'page',
      'meta',
      'extra',
    ]) {
      final nested = dataMap[key];
      if (nested is Map) candidates.add(asMap(nested));
    }
  }
  for (final key in const [
    'page_info',
    'pageInfo',
    'pagination',
    'paging',
    'meta',
  ]) {
    final nested = raw[key];
    if (nested is Map) candidates.add(asMap(nested));
  }

  final total = _totalFromCandidates(candidates);
  for (final map in candidates) {
    for (final key in const ['has_more', 'hasMore', 'hasmore', 'more']) {
      final value = _boolValue(map[key]);
      if (value != null) return (value && itemCount > 0, total);
    }
    for (final key in const [
      'is_end',
      'isEnd',
      'isend',
      'is_last',
      'isLast',
      'no_more',
      'noMore',
    ]) {
      final value = _boolValue(map[key]);
      if (value != null) return (!value && itemCount > 0, total);
    }
  }
  if (total != null) {
    return (itemCount > 0 && loadedBefore + itemCount < total, total);
  }
  return (itemCount > 0 && pageSize > 0 && itemCount >= pageSize, total);
}

YouthListResult<T> _parseList<T>(
  Map<String, dynamic> raw, {
  required List<String> listKeys,
  required bool Function(Map<String, dynamic>) looksLikeItem,
  required T? Function(Object?) parseItem,
  int pageSize = 20,
  int loadedBefore = 0,
}) {
  try {
    if (!isSuccessEnvelope(raw)) {
      return YouthListResult<T>.failure(envelopeErrorMessage(raw));
    }
    final maps = _findItems(
      raw,
      listKeys: listKeys,
      looksLikeItem: looksLikeItem,
    );
    final items = <T>[];
    for (final map in maps) {
      final parsed = parseItem(map);
      if (parsed != null) items.add(parsed);
    }
    final (hasMore, total) = _resolveHasMore(
      raw,
      itemCount: items.length,
      loadedBefore: loadedBefore,
      pageSize: pageSize,
    );
    return YouthListResult<T>.success(items, hasMore: hasMore, total: total);
  } catch (_) {
    return YouthListResult<T>.failure('数据解析失败');
  }
}

// ---------------------------------------------------------------------------
// 频道
// ---------------------------------------------------------------------------

const _channelGlobalIdKeys = [
  'global_collection_id',
  'globalCollectionId',
  'global_collectionid',
  'globalcollectionid',
  'collection_id',
  'collectionId',
  'collectionid',
  'gid',
];
const _channelIdOnlyKeys = [
  'channel_id',
  'channelId',
  'channelid',
  'friendly_channel_id',
  'friendlyChannelId',
];
const _channelFallbackIdKeys = ['id'];
const _channelTitleKeys = [
  'name',
  'title',
  'channel_name',
  'channelName',
  'collection_name',
  'collectionName',
  'global_collection_name',
  'globalCollectionName',
  'subject',
  'topic_name',
  'topicName',
];
const _channelDescKeys = [
  'description',
  'desc',
  'intro',
  'summary',
  'channel_desc',
  'channelDesc',
  'collection_desc',
  'collectionDesc',
  'content',
  'recommend_reason',
  'recommendReason',
  'reason',
  'sub_title',
  'subtitle',
  'remark',
];
const _channelCoverKeys = [
  'cover',
  'cover_url',
  'coverUrl',
  'sizable_cover',
  'sizableCover',
  'pic',
  'img',
  'image',
  'imgurl',
  'icon',
  'logo',
  'head_img',
  'headImg',
  'headimg',
  'banner_img',
  'bannerImg',
  'banner',
  'avatar',
];
const _channelSubscribedKeys = [
  'is_sub',
  'isSub',
  'subscribed',
  'is_subscribed',
  'isSubscribed',
  'is_subscribe',
  'isSubscribe',
  'sub_status',
  'subStatus',
  'subscribe_status',
  'subscribeStatus',
  'has_sub',
  'hasSub',
  'is_collect',
  'isCollect',
  'is_collection',
  'isCollection',
  'follow_status',
  'followStatus',
  'is_follow',
  'isFollow',
  'collect_status',
  'collectStatus',
];
const _channelCreatorKeys = [
  'nickname',
  'user_name',
  'userName',
  'username',
  'author_name',
  'authorName',
  'creator',
  'creator_name',
  'creatorName',
  'user_nickname',
  'userNickname',
  'uname',
];
const _channelSongCountKeys = [
  'song_count',
  'songCount',
  'music_count',
  'musicCount',
  'song_num',
  'songNum',
  'music_num',
  'musicNum',
  'audios_count',
  'audiosCount',
  'song_total',
  'songTotal',
  'total_song',
  'totalSong',
  'count',
  'total',
];
const _channelListKeys = [
  'channels',
  'channel_list',
  'channelList',
  'channel_info',
  'channelInfo',
  'channel_infos',
  'channelInfos',
  'collection_list',
  'collectionList',
  'collections',
  'collection_info',
  'collectionInfo',
  'list',
  'list_info',
  'listInfo',
  'info',
  'items',
  'records',
  'rows',
  'result_list',
  'resultList',
];
const _channelNestedKeys = [
  'channel_info',
  'channelInfo',
  'collection_info',
  'collectionInfo',
  'channel',
  'collection',
  'base',
  'info',
  'stat',
  'stats',
];

/// 青春频道（概念版频道）。
class YouthChannel {
  const YouthChannel({
    this.globalCollectionId = '',
    this.channelId = '',
    this.title = '',
    this.description,
    this.coverUrl,
    this.subscribed,
    this.creator,
    this.songCount,
    this.raw = const <String, dynamic>{},
  });

  final String globalCollectionId;
  final String channelId;
  final String title;
  final String? description;
  final String? coverUrl;

  /// 订阅状态；null 表示上游未下发、页面按「未订阅」展示。
  final bool? subscribed;
  final String? creator;
  final int? songCount;
  final Map<String, dynamic> raw;

  /// 频道歌曲 / 详情 / 订阅使用的集合 id。
  String get effectiveId =>
      globalCollectionId.isNotEmpty ? globalCollectionId : channelId;

  /// 相似频道接口使用的 id。
  String get similarId => channelId.isNotEmpty ? channelId : globalCollectionId;

  bool get canOpen => effectiveId.isNotEmpty;

  String get displayTitle {
    final trimmed = title.trim();
    return trimmed.isEmpty ? '未命名频道' : trimmed;
  }

  /// [clearSubscribed] 为 true 时把订阅态清空为未知（切号/登录态变化后
  /// 必须丢弃旧账号的订阅状态，待详情重新返回后再采用新值）。
  YouthChannel copyWith({bool? subscribed, bool clearSubscribed = false}) {
    return YouthChannel(
      globalCollectionId: globalCollectionId,
      channelId: channelId,
      title: title,
      description: description,
      coverUrl: coverUrl,
      subscribed: clearSubscribed ? null : (subscribed ?? this.subscribed),
      creator: creator,
      songCount: songCount,
      raw: raw,
    );
  }

  /// 用详情接口返回的数据补全当前频道（缺失字段保留入口带入值）。
  YouthChannel mergeDetail(YouthChannel fresh) {
    final freshDesc = fresh.description?.trim();
    final freshCreator = fresh.creator?.trim();
    return YouthChannel(
      globalCollectionId: fresh.globalCollectionId.isNotEmpty
          ? fresh.globalCollectionId
          : globalCollectionId,
      channelId: fresh.channelId.isNotEmpty ? fresh.channelId : channelId,
      title: fresh.title.trim().isNotEmpty ? fresh.title : title,
      description: freshDesc != null && freshDesc.isNotEmpty
          ? fresh.description
          : description,
      coverUrl: fresh.coverUrl ?? coverUrl,
      subscribed: fresh.subscribed ?? subscribed,
      creator: freshCreator != null && freshCreator.isNotEmpty
          ? fresh.creator
          : creator,
      songCount: fresh.songCount ?? songCount,
      raw: fresh.raw.isNotEmpty ? fresh.raw : raw,
    );
  }
}

bool _looksLikeChannel(Map<String, dynamic> map) {
  return _pickString([map], _channelGlobalIdKeys) != null ||
      _pickString([map], _channelIdOnlyKeys) != null ||
      _pickString([map], _channelFallbackIdKeys) != null ||
      _pickString([map], const [
        'channel_name',
        'channelName',
        'collection_name',
        'collectionName',
        'global_collection_name',
        'globalCollectionName',
      ]) != null;
}

/// 解析单个频道条目；无任何 id 的脏条目返回 null。
YouthChannel? parseYouthChannelItem(Object? value) {
  try {
    if (value is! Map) return null;
    final raw = asMap(value);
    if (raw.isEmpty) return null;
    final layers = _layersOf(raw, _channelNestedKeys);
    final globalId = _pickString(layers, _channelGlobalIdKeys) ?? '';
    final channelId = _pickString(layers, _channelIdOnlyKeys) ?? '';
    final fallbackId = _pickString(layers, _channelFallbackIdKeys) ?? '';
    if (globalId.isEmpty && channelId.isEmpty && fallbackId.isEmpty) {
      return null;
    }
    return YouthChannel(
      globalCollectionId: globalId.isNotEmpty ? globalId : fallbackId,
      channelId: channelId,
      title: _pickString(layers, _channelTitleKeys, skipJson: true) ?? '',
      description: _pickString(layers, _channelDescKeys, skipJson: true),
      coverUrl: normalizeImageUrl(_pickString(layers, _channelCoverKeys)),
      subscribed: _pickBool(layers, _channelSubscribedKeys),
      creator: _pickString(layers, _channelCreatorKeys, skipJson: true),
      songCount: _pickInt(layers, _channelSongCountKeys),
      raw: raw,
    );
  } catch (_) {
    return null;
  }
}

/// 解析频道列表 / 详情 / 相似频道响应。
YouthListResult<YouthChannel> parseYouthChannelsResponse(
  Map<String, dynamic> raw, {
  int pageSize = 20,
  int loadedBefore = 0,
}) {
  return _parseList<YouthChannel>(
    raw,
    listKeys: _channelListKeys,
    looksLikeItem: _looksLikeChannel,
    parseItem: parseYouthChannelItem,
    pageSize: pageSize,
    loadedBefore: loadedBefore,
  );
}

// ---------------------------------------------------------------------------
// 歌曲
// ---------------------------------------------------------------------------

const _songHashKeys = [
  'hash',
  'hash_320',
  'hash_flac',
  'hash_128',
  'hash_high',
  'hash320',
  'hash_128k',
  'hash_std',
  'hashstd',
  'filehash',
  'FileHash',
  'file_hash',
  '320hash',
  '320_hash',
  'sqhash',
  'sq_hash',
  'audio_hash',
  'audioHash',
];
const _songTitleKeys = [
  'songname',
  'song_name',
  'songName',
  'SongName',
  'filename',
  'fileName',
  'FileName',
  'audio_name',
  'audioName',
  'OriSongName',
  'oriSongName',
  'name',
  'title',
];
const _songArtistKeys = [
  'singername',
  'singer_name',
  'singerName',
  'SingerName',
  'author_name',
  'authorName',
  'author',
  'singer',
  'artist',
  'artist_name',
  'artistName',
];
const _songCoverKeys = [
  'sizable_cover',
  'sizableCover',
  'album_sizable_cover',
  'albumSizableCover',
  'cover',
  'cover_url',
  'coverUrl',
  'img',
  'imgurl',
  'img_url',
  'imgUrl',
  'pic',
  'pic_url',
  'picUrl',
  'image',
  'union_cover',
  'unionCover',
  'trans_cover',
  'transCover',
];
const _songAlbumIdKeys = ['album_id', 'albumId', 'albumid', 'AlbumID'];
const _songAlbumNameKeys = [
  'album_name',
  'albumName',
  'albumname',
  'AlbumName',
];
const _songAudioIdKeys = [
  'album_audio_id',
  'albumAudioId',
  'audio_id',
  'audioId',
  'mixsongid',
  'mix_song_id',
  'mixSongId',
  'MixSongID',
  'songid',
  'song_id',
  'songId',
  'fileid',
  'file_id',
  'fileId',
  'FileId',
  'FileID',
];
const _songFileIdKeys = [
  'fileid',
  'file_id',
  'fileId',
  'FileId',
  'FileID',
];
const _songMixIdKeys = [
  'mixsongid',
  'mix_song_id',
  'mixSongId',
  'MixSongID',
  'mxid',
  'mix_id',
];
const _songListKeys = [
  'songs',
  'song_list',
  'songList',
  'song_info',
  'songInfo',
  'song_infos',
  'songInfos',
  'music_list',
  'musicList',
  'music',
  'audios',
  'audio_list',
  'audioList',
  'list_info',
  'listInfo',
  'song_list_info',
  'songListInfo',
  'list',
  'info',
  'items',
  'records',
  'rows',
];
const _songNestedKeys = [
  'audio_info',
  'audioInfo',
  'base',
  'album_info',
  'albumInfo',
  'song_info',
  'songInfo',
  'song',
  'audio',
  'info',
  'trans_param',
  'transParam',
];
const _songStrongTitleKeys = [
  'songname',
  'song_name',
  'songName',
  'SongName',
  'filename',
  'fileName',
  'FileName',
  'audio_name',
  'audioName',
  'OriSongName',
];

/// 青春频道 / 用户歌曲条目：带播放用 Song 与详情用 fileid / mixSongId。
class YouthSongItem {
  const YouthSongItem({
    required this.song,
    this.fileid,
    this.mixSongId,
    this.raw = const <String, dynamic>{},
  });

  final Song song;
  final String? fileid;
  final int? mixSongId;
  final Map<String, dynamic> raw;

  bool get canPlay => song.hash.isNotEmpty;

  String get key => song.hash.isNotEmpty
      ? 'h:${song.hash}'
      : 'i:${song.id}';
}

bool _looksLikeSong(Map<String, dynamic> map) {
  return _pickString([map], _songHashKeys) != null ||
      _pickString([map], _songStrongTitleKeys) != null ||
      _pickString([map], _songMixIdKeys) != null;
}

Duration? _parseYouthDuration(List<Map<String, dynamic>> layers) {
  for (final layer in layers) {
    for (final key in const [
      'timelen',
      'timeLen',
      'timelength',
      'timeLength',
      'duration_ms',
      'durationMs',
    ]) {
      final ms = _intValue(layer[key]);
      if (ms != null && ms > 0) return Duration(milliseconds: ms);
    }
  }
  for (final layer in layers) {
    for (final key in const ['time_length', 'duration_s', 'durationSeconds']) {
      final seconds = _numValue(layer[key]);
      if (seconds != null && seconds > 0) {
        return Duration(milliseconds: (seconds * 1000).round());
      }
    }
  }
  for (final layer in layers) {
    final value = _numValue(layer['duration']);
    if (value == null || value <= 0) continue;
    // 上游 duration 在嵌套 audio_info 里是毫秒，在扁平条目里多为秒。
    return Duration(
      milliseconds: value >= 10000 ? value.round() : (value * 1000).round(),
    );
  }
  return null;
}

Song? _parseYouthSong(Map<String, dynamic> raw) {
  final layers = _layersOf(raw, _songNestedKeys);
  final hash = _pickString(layers, _songHashKeys) ?? '';
  if (hash.isEmpty) return null;

  final merged = <String, dynamic>{};
  for (final layer in layers.reversed) {
    merged.addAll(layer);
  }
  final artistFallback = _pickString(layers, _songArtistKeys);
  final artists = parseArtists(merged, fallbackName: artistFallback);
  final artistNames = artists
      .map((artist) => artist.name.trim())
      .where((name) => name.isNotEmpty)
      .join(' / ');
  final artistText = artistNames.isNotEmpty
      ? artistNames
      : (artistFallback ?? '未知艺人');
  final rawTitle =
      _pickString(layers, _songTitleKeys, skipJson: true) ?? '未知歌曲';
  final title = cleanSongTitle(rawTitle, artist: artistText, artists: artists);
  // 播放地址优先使用 album_audio_id / audio_id；缺失时才回退 mixsongid/fileid。
  final albumAudioId =
      _pickString(layers, const [
        'album_audio_id',
        'albumAudioId',
        'audio_id',
        'audioId',
      ]) ??
      _pickString(layers, _songAudioIdKeys);
  final fileid = _pickString(layers, _songFileIdKeys);
  final coverRaw = _pickString(layers, _songCoverKeys);
  return Song(
    id: albumAudioId ?? fileid ?? hash,
    title: title,
    rawTitle: rawTitle,
    artist: artistText,
    hash: hash,
    albumId: _pickString(layers, _songAlbumIdKeys),
    albumAudioId: albumAudioId,
    albumName: _pickString(layers, _songAlbumNameKeys, skipJson: true),
    coverUrl: normalizeImageUrl(coverRaw),
    duration: _parseYouthDuration(layers),
    artists: artists,
  );
}

/// 解析单首歌曲；缺少 hash 的条目不可播放，返回 null。
YouthSongItem? parseYouthSongItem(Object? value) {
  try {
    if (value is! Map) return null;
    final raw = asMap(value);
    if (raw.isEmpty) return null;
    final song = _parseYouthSong(raw);
    if (song == null) return null;
    final layers = _layersOf(raw, _songNestedKeys);
    final fileid = _pickString(layers, _songFileIdKeys);
    final mixId = _pickInt(layers, _songMixIdKeys);
    return YouthSongItem(
      song: song,
      fileid: fileid,
      mixSongId: mixId != null && mixId > 0 ? mixId : null,
      raw: raw,
    );
  } catch (_) {
    return null;
  }
}

/// 解析频道歌曲 / 用户歌曲响应。
YouthListResult<YouthSongItem> parseYouthSongsResponse(
  Map<String, dynamic> raw, {
  int pageSize = 20,
  int loadedBefore = 0,
}) {
  return _parseList<YouthSongItem>(
    raw,
    listKeys: _songListKeys,
    looksLikeItem: _looksLikeSong,
    parseItem: parseYouthSongItem,
    pageSize: pageSize,
    loadedBefore: loadedBefore,
  );
}

// ---------------------------------------------------------------------------
// 歌曲详情
// ---------------------------------------------------------------------------

const _songDetailDescKeys = [
  'description',
  'desc',
  'story',
  'content',
  'text',
  'intro',
  'summary',
  'song_story',
  'songStory',
  'remark',
  'post_content',
  'postContent',
  'dynamic_content',
  'dynamicContent',
];

/// 青春频道歌曲详情（/youth/channel/song/detail）。
class YouthSongDetail {
  const YouthSongDetail({
    this.isSuccess = true,
    this.errorMessage,
    this.item,
    this.description,
  });

  final bool isSuccess;
  final String? errorMessage;
  final YouthSongItem? item;
  final String? description;

  bool get isEmpty =>
      item == null &&
      (description == null || description!.trim().isEmpty);
}

/// 解析歌曲详情响应；失败信封与空数据区分。
YouthSongDetail parseYouthSongDetailResponse(Map<String, dynamic> raw) {
  try {
    if (!isSuccessEnvelope(raw)) {
      return YouthSongDetail(
        isSuccess: false,
        errorMessage: envelopeErrorMessage(raw),
      );
    }
    final data = raw['data'];
    Map<String, dynamic> body;
    if (data is Map) {
      final dataMap = asMap(data);
      if (dataMap.isNotEmpty && _looksLikeSong(dataMap)) {
        body = dataMap;
      } else if (dataMap.isNotEmpty) {
        final listed = _findItems(
          raw,
          listKeys: _songListKeys,
          looksLikeItem: _looksLikeSong,
        );
        if (listed.isNotEmpty) {
          body = listed.first;
        } else {
          final nested = asMap(dataMap['song'] ?? dataMap['detail']);
          body = nested.isNotEmpty ? nested : dataMap;
        }
      } else {
        body = raw;
      }
    } else if (data is List && data.isNotEmpty && data.first is Map) {
      body = asMap(data.first);
    } else {
      final listed = _findItems(
        raw,
        listKeys: _songListKeys,
        looksLikeItem: _looksLikeSong,
      );
      body = listed.isNotEmpty ? listed.first : raw;
    }
    final item = parseYouthSongItem(body);
    final layers = _layersOf(body, const [
      'song_info',
      'songInfo',
      'song',
      'audio_info',
      'audioInfo',
      'base',
      'post',
      'dynamic',
      'info',
    ]);
    final bodyDescription = _pickString(
      layers,
      _songDetailDescKeys,
      skipJson: true,
    );
    final rootDescription =
        bodyDescription ??
        _pickString(
          [if (raw['data'] is Map) asMap(raw['data']), raw],
          _songDetailDescKeys,
          skipJson: true,
        );
    return YouthSongDetail(
      isSuccess: true,
      item: item,
      description: rootDescription,
    );
  } catch (_) {
    return const YouthSongDetail(isSuccess: false, errorMessage: '数据解析失败');
  }
}

// ---------------------------------------------------------------------------
// 动态 / 最近访问
// ---------------------------------------------------------------------------

const _dynamicListKeys = [
  'dynamics',
  'dynamic_list',
  'dynamicList',
  'dynamic_info',
  'dynamicInfo',
  'feeds',
  'feed_list',
  'feedList',
  'feed_info',
  'feedInfo',
  'moments',
  'posts',
  'list',
  'list_info',
  'listInfo',
  'info',
  'items',
  'records',
  'rows',
];
const _dynamicTextKeys = [
  'content',
  'text',
  'dynamic_content',
  'dynamicContent',
  'feed_content',
  'feedContent',
  'post_content',
  'postContent',
  'body',
  'message',
  'msg',
  'summary',
  'description',
  'desc',
];
const _dynamicTitleKeys = [
  'title',
  'dynamic_title',
  'dynamicTitle',
  'feed_title',
  'feedTitle',
  'subject',
  'topic',
  'topic_name',
  'topicName',
];
const _dynamicActionKeys = [
  'action_name',
  'actionName',
  'action_text',
  'actionText',
  'action',
  'type_name',
  'typeName',
  'type_text',
  'typeText',
  'type',
];
const _dynamicAuthorKeys = [
  'nickname',
  'user_name',
  'userName',
  'username',
  'nick_name',
  'nickName',
  'author_name',
  'authorName',
  'author',
  'name',
];
const _dynamicTimeKeys = [
  'time',
  'create_time',
  'createTime',
  'ctime',
  'timestamp',
  'add_time',
  'addTime',
  'publish_time',
  'publishTime',
  'created_at',
  'createdAt',
  'date',
  'datetime',
];
const _dynamicIdKeys = [
  'id',
  'dynamic_id',
  'dynamicId',
  'feed_id',
  'feedId',
  'post_id',
  'postId',
  'tid',
];
const _dynamicCoverKeys = [
  'cover',
  'cover_url',
  'coverUrl',
  'pic',
  'pic_url',
  'picUrl',
  'img',
  'imgurl',
  'image',
  'image_url',
  'imageUrl',
  'thumb',
  'thumbnail',
];
const _dynamicChannelIdKeys = [
  'global_collection_id',
  'globalCollectionId',
  'channel_id',
  'channelId',
  'collection_id',
  'collectionId',
];
const _dynamicUserIdKeys = [
  'userid',
  'user_id',
  'userId',
  'kugouid',
  'kugou_id',
  'uid',
];
const _dynamicImageListKeys = [
  'images',
  'image_list',
  'imageList',
  'pics',
  'pic_list',
  'picList',
  'photos',
  'imgs',
];
const _dynamicNestedKeys = [
  'dynamic',
  'dynamic_info',
  'dynamicInfo',
  'feed',
  'feed_info',
  'feedInfo',
  'post',
  'user',
  'user_info',
  'userInfo',
  'author',
  'author_info',
  'authorInfo',
  'channel',
  'channel_info',
  'channelInfo',
  'collection',
  'info',
];

String? _firstImageUrl(Map<String, dynamic> raw) {
  for (final key in _dynamicImageListKeys) {
    final value = raw[key];
    if (value is String) {
      final text = asString(value);
      if (text != null) return normalizeImageUrl(text);
    }
    if (value is List) {
      for (final entry in value) {
        if (entry is String) {
          final text = asString(entry);
          if (text != null) return normalizeImageUrl(text);
        }
        if (entry is Map) {
          final map = asMap(entry);
          final url = _pickString([map], const [
            'url',
            'img',
            'image',
            'pic',
            'cover',
            'src',
            'imgurl',
          ]);
          if (url != null) return normalizeImageUrl(url);
        }
      }
    }
  }
  return null;
}

List<YouthSongItem> _embeddedSongs(Map<String, dynamic> raw) {
  final out = <YouthSongItem>[];
  void collect(Object? node, int depth) {
    if (node == null || depth > 4) return;
    if (node is List) {
      for (final entry in node) {
        if (entry is Map) {
          final map = asMap(entry);
          final parsed = parseYouthSongItem(map);
          if (parsed != null) {
            out.add(parsed);
          } else {
            collect(map, depth + 1);
          }
        }
      }
      return;
    }
    if (node is Map) {
      final map = asMap(node);
      if (map.isEmpty) return;
      final single = parseYouthSongItem(map);
      if (single != null) {
        out.add(single);
        return;
      }
      for (final key in const [
        'songs',
        'song_list',
        'songList',
        'song_info',
        'songInfo',
        'song_infos',
        'songInfos',
        'music',
        'audios',
        'audio_list',
        'audioList',
        'music_list',
        'musicList',
        'listen_songs',
        'listenSongs',
        'song',
        'data',
        'info',
        'content',
      ]) {
        if (map.containsKey(key)) collect(map[key], depth + 1);
      }
    }
  }

  for (final key in const [
    'songs',
    'song_list',
    'songList',
    'song_info',
    'songInfo',
    'song_infos',
    'songInfos',
    'music',
    'audios',
    'audio_list',
    'audioList',
    'music_list',
    'musicList',
    'listen_songs',
    'listenSongs',
    'song',
  ]) {
    if (raw.containsKey(key)) collect(raw[key], 1);
  }
  final seen = <String>{};
  return out.where((item) => seen.add(item.key)).toList();
}

/// 青春动态条目。
class YouthDynamicItem {
  const YouthDynamicItem({
    this.id = '',
    this.title,
    this.content,
    this.action,
    this.author,
    this.coverUrl,
    this.time,
    this.channelId,
    this.userId,
    this.type,
    this.songs = const [],
    this.raw = const <String, dynamic>{},
  });

  final String id;
  final String? title;
  final String? content;
  final String? action;
  final String? author;
  final String? coverUrl;
  final DateTime? time;
  final String? channelId;
  final String? userId;
  final String? type;
  final List<YouthSongItem> songs;
  final Map<String, dynamic> raw;

  String get displayTitle {
    final t = title?.trim();
    if (t != null && t.isNotEmpty) return t;
    final a = action?.trim();
    if (a != null && a.isNotEmpty) return a;
    if (songs.isNotEmpty) return '分享了歌曲';
    return '青春动态';
  }

  /// 正文（与标题重复时不重复展示）。
  String? get bodyText {
    final c = content?.trim();
    if (c == null || c.isEmpty) return null;
    final t = title?.trim();
    if (t != null && t == c) return null;
    return c;
  }
}

bool _looksLikeDynamicItem(Map<String, dynamic> map) {
  return _pickString([map], _dynamicTextKeys, skipJson: true) != null ||
      _pickString([map], _dynamicTitleKeys, skipJson: true) != null ||
      _pickString([map], _dynamicIdKeys) != null ||
      _pickScalar([map], _dynamicTimeKeys) != null;
}

/// 解析单条动态；无任何可展示内容时返回 null。
YouthDynamicItem? parseYouthDynamicItem(Object? value) {
  try {
    if (value is! Map) return null;
    final raw = asMap(value);
    if (raw.isEmpty) return null;
    final layers = _layersOf(raw, _dynamicNestedKeys);
    final songs = _embeddedSongs(raw);
    final title = _pickString(layers, _dynamicTitleKeys, skipJson: true);
    final content = _pickString(layers, _dynamicTextKeys, skipJson: true);
    final action = _pickString(layers, _dynamicActionKeys, skipJson: true);
    final author =
        _pickString(
          layers.where((layer) => !identical(layer, raw)).toList(),
          _dynamicAuthorKeys,
          skipJson: true,
        ) ??
        _pickString([raw], const [
          'nickname',
          'user_name',
          'userName',
          'username',
          'author_name',
          'authorName',
        ], skipJson: true);
    final coverUrl =
        normalizeImageUrl(_pickString(layers, _dynamicCoverKeys)) ??
        _firstImageUrl(raw);
    final time = _pickDateTime(layers, _dynamicTimeKeys);
    final id = _pickString(layers, _dynamicIdKeys) ?? '';
    if (title == null &&
        content == null &&
        coverUrl == null &&
        action == null &&
        time == null &&
        songs.isEmpty) {
      return null;
    }
    return YouthDynamicItem(
      id: id,
      title: title,
      content: content,
      action: action,
      author: author,
      coverUrl: coverUrl,
      time: time,
      channelId: _pickString(layers, _dynamicChannelIdKeys),
      userId: _pickString(layers, _dynamicUserIdKeys),
      type: _pickString(layers, const [
        'type',
        'dynamic_type',
        'dynamicType',
        'feed_type',
        'feedType',
        'biz_type',
        'bizType',
      ]),
      songs: songs,
      raw: raw,
    );
  } catch (_) {
    return null;
  }
}

/// 解析动态列表（/youth/dynamic）。接口无分页参数，hasMore 恒为 false。
YouthListResult<YouthDynamicItem> parseYouthDynamicResponse(
  Map<String, dynamic> raw, {
  int loadedBefore = 0,
}) {
  return _parseList<YouthDynamicItem>(
    raw,
    listKeys: _dynamicListKeys,
    looksLikeItem: _looksLikeDynamicItem,
    parseItem: parseYouthDynamicItem,
    pageSize: 0,
    loadedBefore: loadedBefore,
  );
}

const _recentListKeys = [
  'channels',
  'channel_list',
  'channelList',
  'channel_info',
  'channelInfo',
  'users',
  'user_list',
  'userList',
  'user_info',
  'userInfo',
  'recent_list',
  'recentList',
  'list',
  'list_info',
  'listInfo',
  'info',
  'items',
  'records',
  'rows',
];
const _recentChannelListKeys = [
  'channels',
  'channel_list',
  'channelList',
  'channel_info',
  'channelInfo',
  'visit_channels',
  'visitChannels',
];
const _recentUserListKeys = [
  'users',
  'user_list',
  'userList',
  'user_info',
  'userInfo',
  'visit_users',
  'visitUsers',
];
const _recentCoverKeys = [
  'cover',
  'cover_url',
  'coverUrl',
  'avatar',
  'avatar_url',
  'avatarUrl',
  'sizable_avatar',
  'sizableAvatar',
  'head_img',
  'headImg',
  'headimg',
  'user_pic',
  'userPic',
  'pic',
  'img',
  'icon',
  'logo',
];
const _recentTimeKeys = [
  'time',
  'visit_time',
  'visitTime',
  'recent_time',
  'recentTime',
  'last_time',
  'lastTime',
  'update_time',
  'updateTime',
  'timestamp',
  'create_time',
  'createTime',
];

/// 最近访问的频道 / 用户条目。
class YouthRecentItem {
  const YouthRecentItem({
    required this.title,
    this.subtitle,
    this.coverUrl,
    this.channelId,
    this.userId,
    this.isChannel = false,
    this.time,
    this.raw = const <String, dynamic>{},
  });

  final String title;
  final String? subtitle;
  final String? coverUrl;
  final String? channelId;
  final String? userId;
  final bool isChannel;
  final DateTime? time;
  final Map<String, dynamic> raw;

  String get displayTitle {
    final trimmed = title.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return isChannel ? '青春频道' : '酷狗用户';
  }

  String get key => isChannel
      ? 'c:${channelId ?? title}'
      : 'u:${userId ?? title}';
}

bool _looksLikeRecentItem(Map<String, dynamic> map) {
  return _pickString([map], _dynamicChannelIdKeys) != null ||
      _pickString([map], _dynamicUserIdKeys) != null ||
      _pickString([map], const [
        'nickname',
        'user_name',
        'userName',
        'username',
        'name',
        'title',
        'channel_name',
        'channelName',
      ]) != null;
}

/// 解析最近访问条目；[forceChannel] 为 null 时按字段推断频道/用户。
YouthRecentItem? parseYouthRecentItem(
  Map<String, dynamic> raw, {
  bool? forceChannel,
}) {
  try {
    if (raw.isEmpty) return null;
    final layers = _layersOf(raw, const [
      'channel_info',
      'channelInfo',
      'collection_info',
      'collectionInfo',
      'user_info',
      'userInfo',
      'channel',
      'collection',
      'user',
      'base',
      'info',
    ]);
    final channelId = _pickString(layers, _dynamicChannelIdKeys);
    final userId = _pickString(layers, _dynamicUserIdKeys);
    final typeText = (_pickString(layers, const [
              'type',
              'biz_type',
              'bizType',
              'kind',
              'category',
              'item_type',
              'itemType',
            ]) ??
            '')
        .toLowerCase();
    final hasChannelId = channelId != null && channelId.isNotEmpty;
    final hasUserId = userId != null && userId.isNotEmpty;
    final bool isChannel;
    if (forceChannel != null) {
      isChannel = forceChannel;
    } else if (typeText.contains('channel') ||
        typeText.contains('collection')) {
      isChannel = true;
    } else if (typeText == 'user' ||
        typeText == 'friend' ||
        typeText == 'author') {
      isChannel = false;
    } else if (hasChannelId && !hasUserId) {
      isChannel = true;
    } else if (hasUserId && !hasChannelId) {
      isChannel = false;
    } else {
      isChannel = hasChannelId || !hasUserId;
    }
    final titleKeys = isChannel
        ? const [..._channelTitleKeys, 'nickname', 'name', 'title']
        : const [
            'nickname',
            'user_name',
            'userName',
            'username',
            'nick_name',
            'nickName',
            'name',
            'title',
          ];
    final title =
        _pickString(layers, titleKeys, skipJson: true) ??
        (isChannel ? channelId : userId) ??
        '';
    final resolvedChannelId = isChannel
        ? (channelId ?? _pickString([raw], const ['id']))
        : channelId;
    final resolvedUserId = isChannel
        ? userId
        : (userId ?? _pickString([raw], const ['id']));
    if (title.isEmpty &&
        (resolvedChannelId == null || resolvedChannelId.isEmpty) &&
        (resolvedUserId == null || resolvedUserId.isEmpty)) {
      return null;
    }
    final desc = _pickString(
      layers,
      const [
        'description',
        'desc',
        'signature',
        'intro',
        'sub_title',
        'subtitle',
        'recommend_reason',
        'reason',
      ],
      skipJson: true,
    );
    final songCount = _pickInt(layers, _channelSongCountKeys);
    final subtitle = desc ??
        (songCount != null && songCount > 0 ? '$songCount 首歌曲' : null);
    return YouthRecentItem(
      title: title,
      subtitle: subtitle,
      coverUrl: normalizeImageUrl(_pickString(layers, _recentCoverKeys)),
      channelId: resolvedChannelId,
      userId: resolvedUserId,
      isChannel: isChannel,
      time: _pickDateTime(layers, _recentTimeKeys),
      raw: raw,
    );
  } catch (_) {
    return null;
  }
}

List<YouthRecentItem> _collectRecentItems(Map<String, dynamic> raw) {
  final out = <YouthRecentItem>[];
  final seen = <String>{};
  void addParsed(YouthRecentItem? item) {
    if (item == null) return;
    if (seen.add(item.key)) out.add(item);
  }

  void addList(Object? node, {required bool channels}) {
    if (node is! List) return;
    for (final entry in node) {
      if (entry is Map) {
        addParsed(parseYouthRecentItem(asMap(entry), forceChannel: channels));
      }
    }
  }

  final containerMaps = <Map<String, dynamic>>[raw];
  final data = raw['data'];
  if (data is Map) containerMaps.add(asMap(data));
  if (data is List) {
    for (final entry in data) {
      if (entry is Map) containerMaps.add(asMap(entry));
    }
  }
  for (final key in const ['info', 'info_list', 'infoList', 'result']) {
    final value = raw[key];
    if (value is Map) containerMaps.add(asMap(value));
    if (value is List) {
      for (final entry in value) {
        if (entry is Map) containerMaps.add(asMap(entry));
      }
    }
  }

  var foundNamedList = false;
  for (final map in containerMaps) {
    for (final key in _recentChannelListKeys) {
      if (map[key] is List) {
        addList(map[key], channels: true);
        foundNamedList = true;
      }
    }
    for (final key in _recentUserListKeys) {
      if (map[key] is List) {
        addList(map[key], channels: false);
        foundNamedList = true;
      }
    }
  }
  if (!foundNamedList) {
    final maps = _findItems(
      raw,
      listKeys: _recentListKeys,
      looksLikeItem: _looksLikeRecentItem,
    );
    for (final map in maps) {
      addParsed(parseYouthRecentItem(map));
    }
  }
  return out;
}

/// 解析最近访问（/youth/dynamic/recent）：可能是分开的频道/用户列表，
/// 也可能是混合列表；无分页参数，hasMore 恒为 false。
YouthListResult<YouthRecentItem> parseYouthRecentResponse(
  Map<String, dynamic> raw,
) {
  try {
    if (!isSuccessEnvelope(raw)) {
      return YouthListResult<YouthRecentItem>.failure(
        envelopeErrorMessage(raw),
      );
    }
    final items = _collectRecentItems(raw);
    return YouthListResult<YouthRecentItem>.success(items);
  } catch (_) {
    return YouthListResult<YouthRecentItem>.failure('数据解析失败');
  }
}

// ---------------------------------------------------------------------------
// 频道安利
// ---------------------------------------------------------------------------

const _amwayTextKeys = [
  'amway_text',
  'amwayText',
  'content',
  'text',
  'amway_desc',
  'amwayDesc',
  'recommend_reason',
  'recommendReason',
  'reason',
  'description',
  'desc',
  'summary',
  'intro',
  'remark',
];

/// 频道安利信息（/youth/channel/amway）：可能是推荐频道列表或一段文案。
class YouthAmwayResult {
  const YouthAmwayResult({
    required this.isSuccess,
    this.channels = const [],
    this.text,
    this.errorMessage,
  });

  final bool isSuccess;
  final List<YouthChannel> channels;
  final String? text;
  final String? errorMessage;

  bool get isEmpty =>
      channels.isEmpty && (text == null || text!.trim().isEmpty);
}

/// 解析频道安利响应。
YouthAmwayResult parseYouthAmwayResponse(Map<String, dynamic> raw) {
  try {
    if (!isSuccessEnvelope(raw)) {
      return YouthAmwayResult(
        isSuccess: false,
        errorMessage: envelopeErrorMessage(raw),
      );
    }
    final channels = _findItems(
      raw,
      listKeys: _channelListKeys,
      looksLikeItem: _looksLikeChannel,
    ).map(parseYouthChannelItem).whereType<YouthChannel>().toList();
    String? text;
    final layerMaps = <Map<String, dynamic>>[
      if (raw['data'] is Map) asMap(raw['data']),
      raw,
    ];
    for (final map in layerMaps) {
      for (final key in _amwayTextKeys) {
        final value = asString(map[key]);
        if (value != null && !_looksLikeJsonText(value)) {
          text = value;
          break;
        }
      }
      if (text != null) break;
    }
    if (text == null && channels.isEmpty) {
      for (final map in layerMaps) {
        final value = _pickString([map], const ['title', 'name'], skipJson: true);
        if (value != null) {
          text = value;
          break;
        }
      }
    }
    return YouthAmwayResult(isSuccess: true, channels: channels, text: text);
  } catch (_) {
    return const YouthAmwayResult(isSuccess: false, errorMessage: '数据解析失败');
  }
}

// ---------------------------------------------------------------------------
// 订阅状态
// ---------------------------------------------------------------------------

/// 从订阅写接口返回中提取最新订阅状态：返回数据带明确状态时以返回为准，
/// 否则以本次请求目标状态为准（t=1 订阅 / t=0 取消订阅）。
bool parseYouthSubscribeState(
  Map<String, dynamic> raw, {
  required bool requested,
}) {
  try {
    const explicitKeys = [
      'is_sub',
      'isSub',
      'subscribed',
      'is_subscribed',
      'isSubscribed',
      'is_subscribe',
      'isSubscribe',
      'sub_status',
      'subStatus',
      'subscribe_status',
      'subscribeStatus',
      'has_sub',
      'hasSub',
    ];
    const dataStatusKeys = [
      ...explicitKeys,
      'status',
      'state',
      'result',
      'sub',
    ];
    final data = raw['data'];
    final dataMaps = <Map<String, dynamic>>[];
    if (data is Map) {
      dataMaps.add(asMap(data));
    } else if (data is List) {
      for (final entry in data) {
        if (entry is Map) dataMaps.add(asMap(entry));
      }
    }
    final fromData = _pickBool(dataMaps, dataStatusKeys);
    if (fromData != null) return fromData;
    final fromDataScalar = _boolValue(data);
    if (fromDataScalar != null) return fromDataScalar;
    final fromRoot = _pickBool([raw], explicitKeys);
    if (fromRoot != null) return fromRoot;
    return requested;
  } catch (_) {
    return requested;
  }
}

// ---------------------------------------------------------------------------
// 联合会员
// ---------------------------------------------------------------------------

/// 会员信息中的一条键值展示项。
class YouthKeyValue {
  const YouthKeyValue(this.label, this.value);

  final String label;
  final String value;
}

const _vipBoolKeys = [
  'is_vip',
  'isVip',
  'is_svip',
  'isSvip',
  'is_union_vip',
  'isUnionVip',
  'vip_status',
  'vipStatus',
  'svip_status',
  'svipStatus',
  'union_vip_status',
  'unionVipStatus',
  'vip',
  'svip',
  'union_vip',
  'unionVip',
  'opened',
  'is_open',
  'isOpen',
  'active',
  'is_active',
  'isActive',
];
const _vipTitleKeys = [
  'vip_name',
  'vipName',
  'product_name',
  'productName',
  'level_name',
  'levelName',
  'vip_type_name',
  'vipTypeName',
  'vip_type',
  'vipType',
  'title',
  'name',
  'desc',
  'description',
];
const _vipExpireKeys = [
  'vip_end_time',
  'vipEndTime',
  'expire_time',
  'expireTime',
  'expired_time',
  'expiredTime',
  'end_time',
  'endTime',
  'expire_date',
  'expireDate',
  'due_time',
  'dueTime',
  'expire_at',
  'expireAt',
];
const _vipEnvelopeNoiseKeys = {
  'status',
  'err_code',
  'error_code',
  'errcode',
  'errorCode',
  'errCode',
  'error',
  'err',
  'msg',
  'message',
  'errmsg',
  'error_message',
  'error_msg',
};
final _vipConsumedKeys = <String>{
  ..._vipBoolKeys,
  ..._vipExpireKeys,
  ..._vipTitleKeys,
};
const _vipLabelMap = <String, String>{
  'remaining_days': '剩余天数',
  'remainingDays': '剩余天数',
  'remain_days': '剩余天数',
  'remainDays': '剩余天数',
  'days': '天数',
  'price': '价格',
  'product_type': '产品类型',
  'productType': '产品类型',
  'busi_type': '业务类型',
  'busiType': '业务类型',
  'pay_type': '支付类型',
  'payType': '支付类型',
  'channel': '渠道',
  'give_vip': '是否赠送',
  'giveVip': '是否赠送',
  'receive': '是否领取',
  'received': '是否领取',
  'vip_type': '会员类型',
  'vipType': '会员类型',
  'start_time': '开始时间',
  'startTime': '开始时间',
  'open_time': '开通时间',
  'openTime': '开通时间',
  'auto_renew': '自动续费',
  'autoRenew': '自动续费',
  'user_id': '用户 ID',
  'userId': '用户 ID',
  'userid': '用户 ID',
};

String _vipEntryLabel(String key) => _vipLabelMap[key] ?? key;

String _vipEntryValue(String key, Object? value) {
  if (value is bool) return value ? '是' : '否';
  final lowerKey = key.toLowerCase();
  if (lowerKey.contains('time') || lowerKey.contains('date')) {
    final parsed = _safeDateTime(value);
    if (parsed != null) return _formatDateTime(parsed);
  }
  return value.toString().trim();
}

List<YouthKeyValue> _collectVipEntries(Map<String, dynamic> inner) {
  final entries = <YouthKeyValue>[];
  for (final entry in inner.entries) {
    final key = entry.key;
    final value = entry.value;
    if (_vipEnvelopeNoiseKeys.contains(key)) continue;
    if (_vipConsumedKeys.contains(key)) continue;
    if (value == null || value is Map || value is List) continue;
    final text = _vipEntryValue(key, value);
    if (text.isEmpty) continue;
    entries.add(YouthKeyValue(_vipEntryLabel(key), text));
  }
  return entries;
}

/// 联合会员状态（GET /youth/union/vip）。
class YouthUnionVipStatus {
  const YouthUnionVipStatus({
    this.isSuccess = true,
    this.errorMessage,
    this.isVip,
    this.title,
    this.expireText,
    this.entries = const [],
  });

  final bool isSuccess;
  final String? errorMessage;
  final bool? isVip;
  final String? title;
  final String? expireText;
  final List<YouthKeyValue> entries;

  bool get isEmpty =>
      isVip == null &&
      (title == null || title!.trim().isEmpty) &&
      (expireText == null || expireText!.trim().isEmpty) &&
      entries.isEmpty;
}

/// 解析联合会员响应；字段未知时以键值列表容错展示。
YouthUnionVipStatus parseYouthUnionVipResponse(Map<String, dynamic> raw) {
  try {
    if (!isSuccessEnvelope(raw)) {
      return YouthUnionVipStatus(
        isSuccess: false,
        errorMessage: envelopeErrorMessage(raw),
      );
    }
    final data = raw['data'];
    final hasEnvelopeKeys =
        raw.containsKey('status') ||
        raw.containsKey('err_code') ||
        raw.containsKey('error_code') ||
        raw.containsKey('errcode') ||
        raw.containsKey('errorCode') ||
        raw.containsKey('errCode');
    final inner = hasEnvelopeKeys && data is Map ? asMap(data) : raw;
    final layers = _layersOf(inner, const [
      'union_vip',
      'unionVip',
      'vip_info',
      'vipInfo',
      'user',
      'user_info',
      'userInfo',
      'svip',
      'data',
      'info',
    ]);
    final isVip = _pickBool(layers, _vipBoolKeys);
    final title = _pickString(layers, _vipTitleKeys, skipJson: true);
    final expireRaw = _pickScalar(layers, _vipExpireKeys);
    final expireDate = expireRaw == null ? null : _safeDateTime(expireRaw);
    final expireText = expireDate != null
        ? _formatDateTime(expireDate)
        : asString(expireRaw);
    final entries = _collectVipEntries(inner);
    return YouthUnionVipStatus(
      isSuccess: true,
      isVip: isVip,
      title: title,
      expireText: expireText,
      entries: entries,
    );
  } catch (_) {
    return const YouthUnionVipStatus(isSuccess: false, errorMessage: '数据解析失败');
  }
}
