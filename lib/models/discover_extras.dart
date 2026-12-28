import 'model_parsing.dart';
import 'song.dart';

/// 发现页各板块（悦库、每日风格推荐、AI 推荐、PC 电台、每日好友、历史推荐、
/// Top IP、青春卡片、新碟上架、刷刷）的容错解析模型。
///
/// 这些接口均为 Raw 透传：上游字段随版本变动较大，可能是扁平字段、`base` /
/// `audio_info` / `album_info` 嵌套、多层 `data` / `info` 包裹，或裸数组被
/// 传输层包成 `{'data': [...]}`。失败时也可能返回原始失败信封而非抛异常。
/// 解析前先按统一口径区分「失败信封」与「空数据」，解析过程不抛异常，脏数据
/// 与无法播放的条目按空结果降级。

const _errorCodeKeys = [
  'err_code',
  'error_code',
  'errcode',
  'errorCode',
  'errCode',
];

const _errorMessageKeys = [
  'error',
  'err',
  'msg',
  'message',
  'errmsg',
  'error_message',
  'error_msg',
];

const _songHashKeys = [
  'hash',
  'hash_320',
  'hash_flac',
  'hash_128',
  'hash_high',
  'hash320',
  'hash_320k',
  'hashFlac',
  'FileHash',
  'filehash',
  'file_hash',
  '320hash',
  '320_hash',
  'sqhash',
  'sq_hash',
];

const _songTitleKeys = [
  'songname',
  'song_name',
  'songName',
  'audio_name',
  'audioName',
  'ori_audio_name',
  'oriAudioName',
  'filename',
  'fileName',
  'name',
  'title',
];

const _songArtistKeys = [
  'author_name',
  'authorName',
  'singername',
  'singer_name',
  'singerName',
  'singer',
  'artist',
  'artist_name',
  'artistName',
  'author',
];

const _songIdKeys = [
  'album_audio_id',
  'albumAudioId',
  'audio_id',
  'audioId',
  'mixsongid',
  'mix_song_id',
  'mixSongId',
  'songid',
  'song_id',
  'songId',
  'fileid',
  'file_id',
];

const _cardImageKeys = [
  // 悦库 FM：电台图标（方图）与横幅。实测 /yueku/fm 的 fm_list 条目只带这些字段，
  // 没有通用的 cover/img；同时它的 song_info 不含任何封面字段，团体封面必须
  // 从电台条目自身取，否则整条 FM 轨道全部退化成渐变占位。
  'imgUrl480',
  'imgUrl100',
  'imgUrl80',
  'imgUrl24',
  'imgUrl32',
  'cover_pic',
  'coverPic',
  'image',
  'image_url',
  'imageUrl',
  'img',
  'imgurl',
  'img_url',
  'imgUrl',
  'cover',
  'cover_url',
  'coverUrl',
  'sizable_cover',
  'sizableCover',
  'pic',
  'pic_url',
  'picUrl',
  'picture',
  'banner_img',
  'bannerImg',
  'banner_image',
  'bannerImage',
  'bg_img',
  'bgImg',
  'background',
  'background_image',
  'backgroundImage',
  'background_url',
  'poster',
  'poster_url',
  'thumb',
  'thumbnail',
  'icon',
  'icon_url',
  'logo',
  'ad_img',
  'mobile_img',
  'web_img',
  'ip_img',
  'ipImg',
  'fm_img',
  'fmImg',
];

const _cardTitleKeys = [
  'title',
  'card_title',
  'cardTitle',
  'banner_title',
  'bannerTitle',
  'ad_name',
  'adName',
  'module_name',
  'moduleName',
  'tag_name',
  'tagName',
  'style_name',
  'styleName',
  'fm_name',
  'fmName',
  'history_title',
  'historyTitle',
  'history_name',
  'historyName',
  'card_name',
  'cardName',
  'playlist_name',
  'playlistName',
  'ip_name',
  'ipName',
  'rec_name',
  'recName',
  'group_name',
  'groupName',
  'section_name',
  'sectionName',
  'nickname',
  'nick_name',
  'user_name',
  'userName',
  'name',
  'label',
  'text',
  'date',
  'songname',
  'song_name',
  'audio_name',
  'filename',
];

const _cardSubtitleKeys = [
  'sub_title',
  'subTitle',
  'subtitle',
  'sub_title_text',
  'rec_desc',
  'recDesc',
  'desc',
  'description',
  'intro',
  'summary',
  'publish_time',
  'publishTime',
  'publish_date',
  'publishDate',
  'date_text',
  'tag',
  'hint',
];

const _directoryContainerKeys = [
  'extra',
  'ext',
  'ad_info',
  'adInfo',
  'card_info',
  'cardInfo',
  'banner',
  'banner_info',
  'bannerInfo',
  'song_info',
  'songInfo',
  'song',
  'audio_info',
  'audioInfo',
  'album_info',
  'albumInfo',
  'base',
  'trans_param',
  'transParam',
];

const _groupTitleKeys = [
  'title',
  'card_title',
  'cardTitle',
  'module_name',
  'moduleName',
  'tag_name',
  'tagName',
  'style_name',
  'styleName',
  'fm_name',
  'fmName',
  'history_title',
  'historyTitle',
  'history_name',
  'historyName',
  'playlist_name',
  'playlistName',
  'card_name',
  'cardName',
  'rec_name',
  'recName',
  'group_name',
  'groupName',
  'section_name',
  'sectionName',
  'user_name',
  'userName',
  'nickname',
  'nick_name',
  'name',
  'date',
  'label',
  'text',
];

const _groupSubtitleKeys = [
  'sub_title',
  'subTitle',
  'subtitle',
  'rec_desc',
  'recDesc',
  'desc',
  'description',
  'intro',
  'summary',
  'tag',
  'publish_time',
  'publishTime',
  'update_time',
  'updateTime',
];

/// 判断发现类 Raw 响应是否为失败信封。
///
/// 成功条件：`status` 为 1/200 或缺省，且 `err_code` / `error_code` /
/// `errcode` / `errorCode` / `errCode` 为 0 或缺省；否则视为失败。
bool isDiscoverFailureEnvelope(Map<String, dynamic> json) {
  final rawStatus = json['status'];
  final hasStatus =
      rawStatus != null && rawStatus.toString().trim().isNotEmpty;
  final status = asInt(rawStatus);
  final okStatus = !hasStatus || status == 1 || status == 200;
  Object? rawErrorCode;
  for (final key in _errorCodeKeys) {
    final value = json[key];
    if (value != null && value.toString().trim().isNotEmpty) {
      rawErrorCode = value;
      break;
    }
  }
  final okCode = rawErrorCode == null || asInt(rawErrorCode) == 0;
  return !(okStatus && okCode);
}

/// 从失败信封提取可读错误信息（不回显敏感内容，仅供页面兜底展示）。
String? discoverErrorMessage(Map<String, dynamic> json) {
  for (final key in _errorMessageKeys) {
    final value = json[key];
    if (value == null || value is List || value is Map) continue;
    final text = asString(value);
    if (text != null) return text;
  }
  for (final key in _errorCodeKeys) {
    final text = asString(json[key]);
    if (text != null && text != '0') return text;
  }
  return asString(json['status']);
}

/// 发现类解析结果：`failed` 为 true 表示上游返回了失败信封；
/// 成功但无有效条目时 `data` 为空集合。
class DiscoverParseResult<T> {
  const DiscoverParseResult({this.data, this.failed = false, this.error});

  const DiscoverParseResult.failure(this.error)
      : data = null,
        failed = true;

  final T? data;
  final bool failed;
  final String? error;
}

/// 横幅 / 电台 / Top IP 等图片卡片条目（含可选的可播放歌曲）。
class DiscoverCardItem {
  const DiscoverCardItem({
    this.id = '',
    required this.title,
    this.subtitle,
    this.coverUrl,
    this.songs = const [],
  });

  final String id;
  final String title;
  final String? subtitle;
  final String? coverUrl;
  final List<Song> songs;

  bool get hasSongs => songs.isNotEmpty;
}

/// 歌曲分组（悦库模块、FM 电台、风格推荐、好友推荐、历史推荐、青春卡片等）。
class DiscoverSongGroup {
  const DiscoverSongGroup({
    this.id = '',
    required this.title,
    this.subtitle,
    this.coverUrl,
    this.songs = const [],
  });

  final String id;
  final String title;
  final String? subtitle;
  final String? coverUrl;
  final List<Song> songs;

  bool get hasSongs => songs.isNotEmpty;
}

/// 新碟上架条目。
class DiscoverAlbum {
  const DiscoverAlbum({
    this.id = '',
    required this.name,
    this.artist = '',
    this.coverUrl,
    this.publishDate,
    this.songs = const [],
  });

  final String id;
  final String name;
  final String artist;
  final String? coverUrl;
  final String? publishDate;
  final List<Song> songs;

  bool get hasSongs => songs.isNotEmpty;
}

// ---------------------------------------------------------------------------
// 信封 / 字段工具
// ---------------------------------------------------------------------------

class _ResolvedPayload {
  const _ResolvedPayload({this.payload, this.failed = false, this.error});

  final Object? payload;
  final bool failed;
  final String? error;
}

_ResolvedPayload _resolvePayload(Map<String, dynamic> raw) {
  dynamic current = raw;
  for (var depth = 0; depth < 8; depth++) {
    if (current is Map) {
      final map = asMap(current);
      if (isDiscoverFailureEnvelope(map)) {
        return _ResolvedPayload(
          failed: true,
          error: discoverErrorMessage(map),
        );
      }
      final data = map['data'];
      if (data is Map) {
        if (data.isEmpty) return const _ResolvedPayload();
        current = data;
        continue;
      }
      if (data is List) {
        return _ResolvedPayload(payload: data);
      }
      final result = map['result'];
      if (result is Map) {
        if (result.isEmpty) return const _ResolvedPayload();
        current = result;
        continue;
      }
      if (result is List) {
        return _ResolvedPayload(payload: result);
      }
      return _ResolvedPayload(payload: map);
    }
    if (current is List) {
      return _ResolvedPayload(payload: current);
    }
    return _ResolvedPayload(payload: current);
  }
  return const _ResolvedPayload();
}

List<Map<String, dynamic>> _fieldSources(Map<String, dynamic> map) {
  final sources = <Map<String, dynamic>>[map];
  for (final key in _directoryContainerKeys) {
    final value = map[key];
    if (value is Map) {
      final nested = asMap(value);
      if (nested.isNotEmpty) sources.add(nested);
    }
  }
  return sources;
}

String? _firstString(List<Map<String, dynamic>> sources, List<String> keys) {
  for (final key in keys) {
    for (final source in sources) {
      final value = asString(source[key]);
      if (value != null) return value;
    }
  }
  return null;
}

String? _firstInSources(
  List<Map<String, dynamic>> sources,
  List<String> keys,
) {
  for (final source in sources) {
    for (final key in keys) {
      final value = asString(source[key]);
      if (value != null) return value;
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// 歌曲解析
// ---------------------------------------------------------------------------

bool _looksLikeSong(Map<String, dynamic> map) {
  final base = asMap(map['base']);
  final audio = asMap(map['audio_info'] ?? map['audioInfo']);
  final audioMap = asMap(map['audio']);
  final sources = <Map<String, dynamic>>[map, audio, base, audioMap];
  for (final source in sources) {
    for (final key in _songHashKeys) {
      if (asString(source[key]) != null) return true;
    }
  }
  // 无 hash 时：必须具备明确的歌曲字段（songname/audio_name/filename）以及
  // 歌手或歌曲 id，避免把带 title/name 的专辑/卡片误判为歌曲。
  final explicitTitle = _firstInSources(
    sources,
    const [
      'songname',
      'song_name',
      'songName',
      'audio_name',
      'audioName',
      'ori_audio_name',
      'oriAudioName',
      'filename',
      'fileName',
    ],
  );
  if (explicitTitle == null) return false;
  final hasArtist = _firstInSources(sources, _songArtistKeys) != null;
  final hasId = _firstInSources(sources, _songIdKeys) != null;
  return hasArtist || hasId;
}

List<Song> _dedupeSongs(Iterable<Song> songs) {
  final result = <Song>[];
  final seen = <String>{};
  for (final song in songs) {
    final key = song.hash.isNotEmpty ? song.hash : song.id;
    if (key.isEmpty) continue;
    if (seen.add(key)) result.add(song);
  }
  return result;
}

Song? _parseDiscoverSong(Map<String, dynamic> json) {
  try {
    // 「刷刷」把音频信息放在 song_extra.audio_info / song_extra.base_info 下，
    // 顶层（或 song 合并后的顶层）没有 audio_info；不回退到这里会因拿不到 hash
    // 而整条丢弃。
    final songExtra = asMap(json['song_extra'] ?? json['songExtra']);
    final rawBase = asMap(json['base']);
    final extraBase = asMap(
      songExtra['base_info'] ?? songExtra['baseInfo'],
    );
    final base = rawBase.isNotEmpty ? rawBase : extraBase;
    final rawAudio = asMap(json['audio_info'] ?? json['audioInfo']);
    final extraAudio = asMap(
      songExtra['audio_info'] ?? songExtra['audioInfo'],
    );
    final audio = rawAudio.isNotEmpty ? rawAudio : extraAudio;
    final album = asMap(json['album_info'] ?? json['albumInfo']);
    final trans = asMap(json['trans_param'] ?? json['transParam']);
    final extra = asMap(json['extra'] ?? json['ext']);
    final sources = <Map<String, dynamic>>[json, audio, base, album, trans, extra];

    final title = _firstInSources(sources, _songTitleKeys);
    if (title == null) return null;
    final hash = _firstInSources(sources, _songHashKeys) ?? '';
    if (hash.isEmpty) return null;
    final artist = _firstInSources(sources, _songArtistKeys);
    final albumAudioId = _firstInSources(sources, _songIdKeys);
    final albumId = _firstInSources(sources, const ['album_id', 'albumId']);
    final albumName =
        _firstInSources(sources, const ['album_name', 'albumName']);
    final cover = _firstInSources(sources, const [
      'sizable_cover',
      'sizableCover',
      'album_sizable_cover',
      'albumSizableCover',
      'album_cover',
      'albumCover',
      'cover_pic',
      'coverPic',
      'cover',
      'cover_url',
      'coverUrl',
      'imgurl',
      'imgUrl',
      'img',
      'image',
      'pic',
      'union_cover',
      'unionCover',
      'poster',
    ]);

    final timeLengthMs = durationFromTopCardSeconds(
      json['time_length'] ?? audio['time_length'] ?? base['time_length'],
    )?.inMilliseconds;
    final timelenMs = durationFromMilliseconds(
      json['timelen'] ??
          audio['timelen'] ??
          json['timelength'] ??
          audio['timelength'] ??
          album['timelen'] ??
          album['timelength'],
    )?.inMilliseconds;
    final resolvedDurationMs = timeLengthMs ?? timelenMs;

    final normalized = <String, dynamic>{
      ...album,
      ...base,
      ...audio,
      ...json,
      'songname': title,
      'author_name': ?artist,
      'hash': hash,
      'album_audio_id': ?albumAudioId,
      'album_id': ?albumId,
      'album_name': ?albumName,
      'sizable_cover': ?cover,
      'time_length': null,
      'timelen': ?resolvedDurationMs,
    };
    // 保留嵌套在 base/audio 里的歌手数组结构，供 parseArtists 使用。
    for (final key in const ['singers', 'singerinfo', 'authors', 'author', 'Singers']) {
      if (!normalized.containsKey(key)) {
        for (final source in [base, audio, album]) {
          if (source[key] != null) {
            normalized[key] = source[key];
            break;
          }
        }
      }
    }
    final song = Song.fromRank(normalized);
    if (song.hash.isEmpty) return null;
    return song;
  } catch (_) {
    return null;
  }
}

List<Song> _extractSongsFromCard(Map<String, dynamic> card) {
  final songs = <Song>[];

  void collect(Object? value, int depth) {
    if (value == null || depth > 2) return;
    if (value is Map) {
      final map = asMap(value);
      if (_looksLikeSong(map)) {
        final song = _parseDiscoverSong(map);
        if (song != null) songs.add(song);
        return;
      }
      for (final key in const [
        'song',
        'song_info',
        'songInfo',
        'songs',
        'song_list',
        'songList',
        'songlist',
        'songinfos',
        'audio',
        'audio_info',
        'audioInfo',
        'audio_list',
        'audioList',
        'audios',
        'tracks',
        'music_list',
        'musicList',
        'list',
        'items',
        'data',
        'info',
      ]) {
        collect(map[key], depth + 1);
      }
      return;
    }
    if (value is List) {
      for (final item in value) {
        collect(item, depth + 1);
      }
    }
  }

  for (final key in const [
    'song',
    'song_info',
    'songInfo',
    'songs',
    'song_list',
    'songList',
    'songlist',
    'songinfos',
    'audio',
    'audio_info',
    'audioInfo',
    'audio_list',
    'audioList',
    'audios',
    'tracks',
    'music_list',
    'musicList',
    'rec_song',
    'mixsong',
    'data',
    'info',
    'items',
    'list',
  ]) {
    collect(card[key], 0);
  }
  final extra = asMap(card['extra'] ?? card['ext']);
  if (extra.isNotEmpty) {
    for (final key in const [
      'song',
      'song_info',
      'songInfo',
      'songs',
      'song_list',
      'songList',
      'audio',
      'audio_info',
      'audioInfo',
      'audio_list',
      'audioList',
    ]) {
      collect(extra[key], 0);
    }
  }
  return _dedupeSongs(songs);
}

// ---------------------------------------------------------------------------
// 通用图片卡片（yueku/banner、pc/diantai、top/ip 等）
// ---------------------------------------------------------------------------

bool _looksLikeCard(Map<String, dynamic> map) {
  if (_looksLikeSong(map)) return false;
  final sources = _fieldSources(map);
  final image = _firstString(sources, _cardImageKeys);
  final title = _firstString(sources, _cardTitleKeys);
  return image != null || title != null;
}

bool _listHasCards(List<dynamic> list) {
  for (final item in list) {
    if (item is Map && _looksLikeCard(asMap(item))) return true;
  }
  return false;
}

List<dynamic>? _findCardList(Object? node, int depth) {
  if (node == null || depth > 6) return null;
  if (node is List) {
    if (node.isEmpty) return null;
    final maps = <Map<String, dynamic>>[];
    for (final item in node) {
      if (item is Map) maps.add(asMap(item));
    }
    if (maps.isEmpty) return null;
    final songCount = maps.where(_looksLikeSong).length;
    final cardCount = maps.where(_looksLikeCard).length;
    if (cardCount > 0 && cardCount >= songCount) return node;
    for (final map in maps) {
      final found = _findCardList(map, depth + 1);
      if (found != null) return found;
    }
    return null;
  }
  if (node is Map) {
    final map = asMap(node);
    if (map.isEmpty) return null;
    if (_looksLikeCard(map)) {
      for (final key in const [
        'list',
        'items',
        'banners',
        'banner_list',
        'bannerList',
        'card_list',
        'cardList',
        'cards',
        'data',
        'info',
      ]) {
        final value = map[key];
        if (value is List && _listHasCards(value)) return value;
      }
      return [map];
    }
    for (final key in const [
      'banners',
      'banner',
      'banner_list',
      'bannerList',
      'card_list',
      'cardList',
      'cards',
      'pc_diantai',
      'pcDiantai',
      'diantai',
      'listen_banner',
      'listenBanner',
      'ad_list',
      'adList',
      'list',
      'info',
      'items',
      'modules',
      'module_list',
      'data',
      'result',
      'extra',
    ]) {
      final found = _findCardList(map[key], depth + 1);
      if (found != null) return found;
    }
    for (final entry in map.entries) {
      final found = _findCardList(entry.value, depth + 1);
      if (found != null) return found;
    }
  }
  return null;
}

DiscoverCardItem? _parseCard(Map<String, dynamic> map) {
  try {
    final sources = _fieldSources(map);
    var title = _firstString(sources, _cardTitleKeys);
    var subtitle = _firstString(sources, _cardSubtitleKeys);
    if (title == null && subtitle != null) {
      title = subtitle;
      subtitle = null;
    }
    var coverUrl = normalizeImageUrl(_firstString(sources, _cardImageKeys));
    if (coverUrl == null) {
      // PC 电台卡片把封面图地址放在 `code` 字段（同对象里的 `url` 是点击跳转
      // 网页，不是图片）。`code` 在别的接口里常是数字状态码，故只在本处兜底
      // 且要求确实是 http(s) 地址，不放进全局图片字段表。
      final code = _firstString(sources, const ['code']);
      if (code != null &&
          (code.startsWith('http://') || code.startsWith('https://'))) {
        coverUrl = normalizeImageUrl(code);
      }
    }
    final songs = _extractSongsFromCard(map);
    final id = _firstString(sources, const [
          'id',
          'ad_id',
          'adId',
          'banner_id',
          'bannerId',
          'card_id',
          'cardId',
          'ip_id',
          'ipId',
          'module_id',
          'moduleId',
          'resource_id',
          'resourceId',
          'topic_id',
          'topicId',
          'fm_id',
          'fmId',
        ]) ??
        '';
    if (title == null && subtitle == null && coverUrl == null && songs.isEmpty) {
      return null;
    }
    return DiscoverCardItem(
      id: id,
      title: title ?? '',
      subtitle: subtitle,
      coverUrl: coverUrl,
      songs: songs,
    );
  } catch (_) {
    return null;
  }
}

/// 解析横幅 / 电台 / Top IP 类卡片列表。
DiscoverParseResult<List<DiscoverCardItem>> parseDiscoverCards(
  Map<String, dynamic> raw,
) {
  try {
    final resolved = _resolvePayload(raw);
    if (resolved.failed) return DiscoverParseResult.failure(resolved.error);
    final payload = resolved.payload;
    if (payload == null) return const DiscoverParseResult(data: []);
    final list = _findCardList(payload, 0);
    if (list == null || list.isEmpty) {
      return const DiscoverParseResult(data: []);
    }
    final cards = <DiscoverCardItem>[];
    final seen = <String>{};
    for (var index = 0; index < list.length; index++) {
      final item = list[index];
      if (item is! Map) continue;
      final map = asMap(item);
      if (_looksLikeSong(map) || !_looksLikeCard(map)) continue;
      final card = _parseCard(map);
      if (card == null) continue;
      final key = '${card.id}|${card.title}|${card.coverUrl}|${card.songs.length}';
      if (seen.add(key)) cards.add(card);
    }
    return DiscoverParseResult(data: cards);
  } catch (_) {
    return const DiscoverParseResult(data: []);
  }
}

// ---------------------------------------------------------------------------
// 歌曲分组解析（yueku / yuekuFm / 每日风格 / AI 推荐 / 好友 / 历史 / 青春卡片 / 刷刷）
// ---------------------------------------------------------------------------

class _CollectedGroup {
  _CollectedGroup({
    this.title,
    this.subtitle,
    this.coverUrl,
    required this.songs,
  });

  final String? title;
  final String? subtitle;
  final String? coverUrl;
  final List<Song> songs;
}

/// 历史推荐接口把内部记录键放在 `history_name`（`RT_<uid>_<yyyymmdd>`），
/// 直接展示对用户不可读。新响应带 `history_title`；旧响应只有 `history_name`
/// 时，用键尾或同条 `date` 还原为「YYYY.MM.DD 推荐歌单」。
String? _normalizeHistoryGroupTitle(
  String? rawTitle,
  List<Map<String, dynamic>> sources,
) {
  final title = rawTitle?.trim();
  if (title == null || title.isEmpty) return null;
  if (!title.startsWith('RT_')) return title;

  final compact =
      RegExp(r'_(\d{8})$').firstMatch(title)?.group(1) ??
      _firstString(sources, const ['date']);
  if (compact == null || compact.length != 8) return null;
  final year = int.tryParse(compact.substring(0, 4));
  final month = int.tryParse(compact.substring(4, 6));
  final day = int.tryParse(compact.substring(6, 8));
  if (year == null || month == null || day == null) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  return '${year.toString().padLeft(4, '0')}.'
      '${month.toString().padLeft(2, '0')}.'
      '${day.toString().padLeft(2, '0')} 推荐歌单';
}

List<_CollectedGroup> _collectGroups(
  Object? node,
  int depth, {
  String? inheritedTitle,
  String? inheritedSubtitle,
  String? inheritedCover,
}) {
  if (node == null || depth > 6) return const [];
  if (node is List) {
    final directSongs = <Song>[];
    for (final item in node) {
      if (item is! Map) continue;
      final map = asMap(item);
      if (!_looksLikeSong(map)) continue;
      final song = _parseDiscoverSong(map);
      if (song != null) directSongs.add(song);
    }
    final songs = _dedupeSongs(directSongs);
    if (songs.isNotEmpty) {
      return [
        _CollectedGroup(
          title: inheritedTitle,
          subtitle: inheritedSubtitle,
          coverUrl: inheritedCover,
          songs: songs,
        ),
      ];
    }
    final groups = <_CollectedGroup>[];
    for (final item in node) {
      if (item is Map) {
        groups.addAll(
          _collectGroups(
            asMap(item),
            depth + 1,
            inheritedTitle: inheritedTitle,
            inheritedSubtitle: inheritedSubtitle,
            inheritedCover: inheritedCover,
          ),
        );
      } else if (item is List) {
        groups.addAll(
          _collectGroups(
            item,
            depth + 1,
            inheritedTitle: inheritedTitle,
            inheritedSubtitle: inheritedSubtitle,
            inheritedCover: inheritedCover,
          ),
        );
      }
    }
    return groups;
  }
  if (node is Map) {
    final map = asMap(node);
    if (map.isEmpty || _looksLikeSong(map)) return const [];
    final sources = _fieldSources(map);
    final localTitle = _normalizeHistoryGroupTitle(
      _firstString(sources, _groupTitleKeys),
      sources,
    );
    final localSubtitle = _firstString(sources, _groupSubtitleKeys);
    final localCover =
        normalizeImageUrl(_firstString(sources, _cardImageKeys));
    final title = localTitle ?? inheritedTitle;
    final subtitle = localSubtitle ?? inheritedSubtitle;
    final cover = localCover ?? inheritedCover;

    // 直接歌曲列表：任意字段下挂的「歌曲-like 元素列表」。
    final directSongs = <Song>[];
    for (final entry in map.entries) {
      final value = entry.value;
      if (value is! List) continue;
      for (final item in value) {
        if (item is! Map) continue;
        final m = asMap(item);
        if (!_looksLikeSong(m)) continue;
        final song = _parseDiscoverSong(m);
        if (song != null) directSongs.add(song);
      }
    }
    // 单曲字段（song / song_info / audio_info 等）。
    for (final key in const [
      'song',
      'song_info',
      'songInfo',
      'audio',
      'audio_info',
      'audioInfo',
      'mixsong',
      'rec_song',
    ]) {
      final value = map[key];
      if (value is! Map) continue;
      final m = asMap(value);
      if (!_looksLikeSong(m)) continue;
      final merged = <String, dynamic>{...map, ...m};
      final song = _parseDiscoverSong(merged);
      if (song != null) directSongs.add(song);
    }
    final songs = _dedupeSongs(directSongs);
    if (songs.isNotEmpty) {
      return [
        _CollectedGroup(
          title: title,
          subtitle: subtitle,
          coverUrl: cover,
          songs: songs,
        ),
      ];
    }

    // 没有直接歌曲：递归常见容器字段，再兜底遍历其它字段。
    const prioritizedKeys = [
      'data',
      'result',
      'info',
      'list',
      'items',
      'modules',
      'module_list',
      'moduleList',
      'groups',
      'group_list',
      'groupList',
      'style_list',
      'styleList',
      'fm_list',
      'fmList',
      'history_list',
      'historyList',
      'friend_list',
      'friendList',
      'card_list',
      'cardList',
      'song_list',
      'songList',
      'songs',
      'sections',
      'blocks',
      'content',
      'contents',
      'recommend_list',
      'recommendList',
    ];
    final groups = <_CollectedGroup>[];
    final visited = <String>{};
    void visit(String key) {
      if (!visited.add(key)) return;
      final value = map[key];
      if (value is! Map && value is! List) return;
      groups.addAll(
        _collectGroups(
          value,
          depth + 1,
          inheritedTitle: title,
          inheritedSubtitle: subtitle,
          inheritedCover: cover,
        ),
      );
    }

    for (final key in prioritizedKeys) {
      visit(key);
    }
    for (final key in map.keys) {
      visit(key);
    }
    return groups;
  }
  return const [];
}

List<Song> _findFirstSongs(Object? node, int depth) {
  if (node == null || depth > 6) return const [];
  if (node is List) {
    final songs = <Song>[];
    for (final item in node) {
      if (item is! Map) continue;
      final map = asMap(item);
      if (!_looksLikeSong(map)) continue;
      final song = _parseDiscoverSong(map);
      if (song != null) songs.add(song);
    }
    final deduped = _dedupeSongs(songs);
    if (deduped.isNotEmpty) return deduped;
    for (final item in node) {
      final found = _findFirstSongs(item, depth + 1);
      if (found.isNotEmpty) return found;
    }
    return const [];
  }
  if (node is Map) {
    final map = asMap(node);
    if (_looksLikeSong(map)) {
      final song = _parseDiscoverSong(map);
      return song == null ? const [] : [song];
    }
    for (final value in map.values) {
      final found = _findFirstSongs(value, depth + 1);
      if (found.isNotEmpty) return found;
    }
  }
  return const [];
}

/// 解析歌曲分组列表（兼容扁平歌曲数组、模块分组、多层 data/info 包裹）。
DiscoverParseResult<List<DiscoverSongGroup>> parseDiscoverSongGroups(
  Map<String, dynamic> raw, {
  String fallbackTitle = '推荐歌曲',
}) {
  try {
    final resolved = _resolvePayload(raw);
    if (resolved.failed) return DiscoverParseResult.failure(resolved.error);
    final payload = resolved.payload;
    if (payload == null) return const DiscoverParseResult(data: []);
    List<_CollectedGroup> collected;
    if (payload is Map && _looksLikeSong(asMap(payload))) {
      final song = _parseDiscoverSong(asMap(payload));
      collected = song == null
          ? const []
          : [
              _CollectedGroup(title: fallbackTitle, songs: [song]),
            ];
    } else {
      collected = _collectGroups(
        payload,
        0,
        inheritedTitle: fallbackTitle,
      );
      if (collected.isEmpty) {
        final songs = _findFirstSongs(payload, 0);
        if (songs.isNotEmpty) {
          collected = [
            _CollectedGroup(title: fallbackTitle, songs: songs),
          ];
        }
      }
    }
    final groups = <DiscoverSongGroup>[];
    for (final group in collected) {
      if (group.songs.isEmpty) continue;
      final title = (group.title ?? '').trim();
      groups.add(
        DiscoverSongGroup(
          title: title.isEmpty ? fallbackTitle : title,
          subtitle: group.subtitle,
          coverUrl: group.coverUrl ?? group.songs.first.coverUrl,
          songs: group.songs,
        ),
      );
    }
    return DiscoverParseResult(data: groups);
  } catch (_) {
    return const DiscoverParseResult(data: []);
  }
}

// ---------------------------------------------------------------------------
// 新碟上架（top/album）
// ---------------------------------------------------------------------------

bool _looksLikeAlbum(Map<String, dynamic> map) {
  if (_looksLikeSong(map)) return false;
  final sources = _fieldSources(map);
  final hasAlbumName = _firstString(
        sources,
        const ['album_name', 'albumname', 'albumName'],
      ) !=
      null;
  final hasAlbumId = _firstString(
        sources,
        const ['album_id', 'albumid', 'albumId'],
      ) !=
      null;
  final hasGenericName = _firstString(sources, const ['name', 'title']) != null;
  final hasArtist = _firstString(sources, const [
        'singer_name',
        'singername',
        'singerName',
        'author_name',
        'authorName',
        'artist_name',
        'artistName',
        'artist',
        'singer',
        'author',
      ]) !=
      null;
  final hasCover = _firstString(sources, _cardImageKeys) != null;
  if (hasAlbumName) return true;
  if (hasAlbumId && (hasGenericName || hasCover || hasArtist)) return true;
  return hasGenericName && (hasArtist || hasCover);
}

List<dynamic>? _findAlbumList(Object? node, int depth) {
  if (node == null || depth > 6) return null;
  if (node is List) {
    if (node.isEmpty) return null;
    final maps = <Map<String, dynamic>>[];
    for (final item in node) {
      if (item is Map) maps.add(asMap(item));
    }
    if (maps.isEmpty) return null;
    if (maps.any(_looksLikeAlbum)) return node;
    for (final map in maps) {
      final found = _findAlbumList(map, depth + 1);
      if (found != null) return found;
    }
    return null;
  }
  if (node is Map) {
    final map = asMap(node);
    for (final key in const [
      'album_list',
      'albumList',
      'albums',
      'new_albums',
      'newAlbums',
      'list',
      'info',
      'items',
      'records',
      'data',
      'result',
      'album_info',
      'albumInfo',
    ]) {
      final found = _findAlbumList(map[key], depth + 1);
      if (found != null) return found;
    }
    for (final entry in map.entries) {
      final found = _findAlbumList(entry.value, depth + 1);
      if (found != null) return found;
    }
  }
  return null;
}

String? _formatPublishDate(List<Map<String, dynamic>> sources) {
  for (final key in const [
    'publish_time',
    'publishTime',
    'publish_date',
    'publishDate',
    'pub_time',
    'pubTime',
    'release_date',
    'releaseDate',
    'release_time',
    'releaseTime',
  ]) {
    for (final source in sources) {
      final value = source[key];
      if (value == null) continue;
      final parsedInt =
          value is int ? value : int.tryParse(value.toString().trim());
      if (parsedInt != null && parsedInt > 0) {
        final ms = parsedInt > 100000000000 ? parsedInt : parsedInt * 1000;
        final dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true)
            .add(const Duration(hours: 8));
        return '${dt.year.toString().padLeft(4, '0')}-'
            '${dt.month.toString().padLeft(2, '0')}-'
            '${dt.day.toString().padLeft(2, '0')}';
      }
      final text = asString(value);
      if (text == null) continue;
      if (RegExp(r'^\d{4}[-/.]\d{1,2}[-/.]\d{1,2}').hasMatch(text)) {
        final parts =
            text.substring(0, 10).replaceAll('/', '-').replaceAll('.', '-').split('-');
        if (parts.length == 3) {
          return '${parts[0]}-${parts[1].padLeft(2, '0')}-${parts[2].padLeft(2, '0')}';
        }
      }
      return text;
    }
  }
  return null;
}

DiscoverAlbum? _parseAlbum(Map<String, dynamic> map) {
  try {
    final sources = _fieldSources(map);
    final name = _firstString(sources, const [
      'album_name',
      'albumname',
      'albumName',
      'name',
      'title',
    ]);
    final coverUrl = normalizeImageUrl(_firstString(sources, _cardImageKeys));
    if (name == null && coverUrl == null) return null;
    var artist = _firstString(sources, const [
      'singer_name',
      'singername',
      'singerName',
      'author_name',
      'authorName',
      'artist_name',
      'artistName',
      'singer',
      'artist',
      'author',
    ]);
    if (artist == null) {
      for (final source in sources) {
        final singers = source['singers'] ?? source['authors'] ?? source['singerinfo'];
        if (singers is! List) continue;
        final names = <String>[];
        for (final item in singers) {
          if (item is! Map) continue;
          final m = asMap(item);
          final text = asString(
            m['name'] ??
                m['singer_name'] ??
                m['singername'] ??
                m['author_name'] ??
                m['authorName'],
          );
          if (text != null) names.add(text);
        }
        if (names.isNotEmpty) {
          artist = names.join(' / ');
          break;
        }
      }
    }
    final id = _firstString(sources, const ['album_id', 'albumid', 'albumId', 'id']) ?? '';
    final publishDate = _formatPublishDate(sources);
    final songs = _extractSongsFromCard(map);
    return DiscoverAlbum(
      id: id,
      name: name ?? '',
      artist: artist ?? '',
      coverUrl: coverUrl,
      publishDate: publishDate,
      songs: songs,
    );
  } catch (_) {
    return null;
  }
}

/// 解析新碟上架列表。
DiscoverParseResult<List<DiscoverAlbum>> parseDiscoverAlbums(
  Map<String, dynamic> raw,
) {
  try {
    final resolved = _resolvePayload(raw);
    if (resolved.failed) return DiscoverParseResult.failure(resolved.error);
    final payload = resolved.payload;
    if (payload == null) return const DiscoverParseResult(data: []);
    List<dynamic> list;
    if (payload is Map && _looksLikeAlbum(asMap(payload))) {
      list = [payload];
    } else {
      list = _findAlbumList(payload, 0) ?? const [];
    }
    final albums = <DiscoverAlbum>[];
    final seen = <String>{};
    for (final item in list) {
      if (item is! Map) continue;
      final map = asMap(item);
      if (!_looksLikeAlbum(map)) continue;
      final album = _parseAlbum(map);
      if (album == null) continue;
      final key = album.id.isNotEmpty
          ? album.id
          : '${album.name}|${album.coverUrl}';
      if (seen.add(key)) albums.add(album);
    }
    return DiscoverParseResult(data: albums);
  } catch (_) {
    return const DiscoverParseResult(data: []);
  }
}
