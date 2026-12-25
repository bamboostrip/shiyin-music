import 'model_parsing.dart';
import 'song.dart';

/// 专辑信息（/album）与新碟上架（/album/shop）的容错解析模型。
///
/// 两个接口均为 Raw 透传：字段可能字符串/数字混用、camelCase/snake_case 混用，
/// 且可能带有多层 data / album_info 包裹；失败时返回原始失败信封而非抛异常。
/// 解析前先按统一口径区分「失败」与「空数据」，解析过程不抛异常。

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

bool _isFailureEnvelope(Map<String, dynamic> json) {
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

String? _envelopeMessage(Map<String, dynamic> json) {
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
  final status = asString(json['status']);
  return status;
}

class _Envelope {
  const _Envelope({this.payload, this.error, this.failed = false});

  final dynamic payload;
  final String? error;
  final bool failed;
}

/// 逐层剥离 data 包裹并识别失败信封。
_Envelope _resolveEnvelope(dynamic raw, {bool listDataAsFirst = false}) {
  dynamic current = raw;
  for (var depth = 0; depth < 6; depth++) {
    if (current == null) return const _Envelope(payload: null);
    if (current is List) {
      if (!listDataAsFirst) return _Envelope(payload: current);
      if (current.isEmpty) return const _Envelope(payload: null);
      current = current.first;
      continue;
    }
    if (current is Map) {
      final map = asMap(current);
      if (_isFailureEnvelope(map)) {
        return _Envelope(failed: true, error: _envelopeMessage(map));
      }
      final data = map['data'];
      if (data is Map) {
        current = data;
        continue;
      }
      if (data is List) {
        if (listDataAsFirst) {
          if (data.isEmpty) return const _Envelope(payload: null);
          current = data.first;
          continue;
        }
        return _Envelope(payload: data);
      }
      return _Envelope(payload: map);
    }
    return _Envelope(payload: current);
  }
  return const _Envelope(payload: null);
}

Object? _firstNonEmpty(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final value = json[key];
    if (value == null) continue;
    if (value is String && value.trim().isEmpty) continue;
    if (value is List && value.isEmpty) continue;
    return value;
  }
  return null;
}

String? _cleanIntro(Object? value) {
  final raw = asString(value);
  if (raw == null) return null;
  final normalized = raw
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('\r\n', '\n')
      .trim();
  return normalized.isEmpty ? null : normalized;
}

String? _dateText(Object? value) {
  final raw = asString(value);
  if (raw == null) return null;
  if (RegExp(r'^\d{10}$').hasMatch(raw)) {
    final dt = DateTime.fromMillisecondsSinceEpoch(int.parse(raw) * 1000);
    return _formatYmd(dt);
  }
  if (RegExp(r'^\d{13}$').hasMatch(raw)) {
    final dt = DateTime.fromMillisecondsSinceEpoch(int.parse(raw));
    return _formatYmd(dt);
  }
  return raw;
}

String _formatYmd(DateTime dt) {
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

const _albumSourceKeys = [
  'album_id',
  'albumId',
  'albumid',
  'album_name',
  'albumName',
  'albumname',
  'intro',
  'publish_date',
  'sizable_cover',
  'author_name',
  'language',
  'company',
  'songs',
  'song_list',
];

Map<String, dynamic> _pickAlbumSource(Map<String, dynamic> json) {
  for (final key in const [
    'album_info',
    'albumInfo',
    'album',
    'base',
    'info',
  ]) {
    final nested = json[key];
    if (nested is Map) {
      final map = asMap(nested);
      if (map.isNotEmpty && map.keys.any(_albumSourceKeys.contains)) {
        return {...json, ...map};
      }
    } else if (nested is List && nested.isNotEmpty && nested.first is Map) {
      final map = asMap(nested.first);
      if (map.isNotEmpty && map.keys.any(_albumSourceKeys.contains)) {
        return {...json, ...map};
      }
    }
  }
  return json;
}

bool _looksLikeSong(Map<String, dynamic> map) {
  for (final key in const [
    'hash',
    'audio_info',
    'audioInfo',
    'audio_name',
    'audioName',
    'songname',
    'songName',
    'filename',
    'base',
    'FileHash',
    'songid',
    'album_audio_id',
    'mixsongid',
  ]) {
    if (map.containsKey(key)) return true;
  }
  return false;
}

List<Song> _parseSongs(Map<String, dynamic> source) {
  List<dynamic> items = const [];
  for (final key in const [
    'songs',
    'song_list',
    'songList',
    'songlist',
    'songinfos',
    'audio_list',
    'audioList',
    'audios',
    'tracks',
    'music_list',
    'musicList',
  ]) {
    final value = source[key];
    if (value is List && value.isNotEmpty) {
      items = value;
      break;
    }
  }
  if (items.isEmpty) {
    final info = source['info'];
    if (info is List &&
        info.isNotEmpty &&
        info.any((item) => item is Map && _looksLikeSong(asMap(item)))) {
      items = info;
    }
  }
  final songs = <Song>[];
  final seen = <String>{};
  for (final rawItem in items) {
    if (rawItem is! Map) continue;
    final map = asMap(rawItem);
    if (!_looksLikeSong(map)) continue;
    try {
      // /album_audio/lite 风格曲目把 album_audio_id/album_id 放在 base 里，
      // 提到顶层后 Song.fromRank 才能正确填充 id / albumAudioId（播放取链用）。
      final base = asMap(map['base']);
      final normalized = base.isEmpty
          ? map
          : <String, dynamic>{
              ...map,
              if (!map.containsKey('album_audio_id') &&
                  base['album_audio_id'] != null)
                'album_audio_id': base['album_audio_id'],
              if (!map.containsKey('audio_id') && base['audio_id'] != null)
                'audio_id': base['audio_id'],
              if (!map.containsKey('album_id') && base['album_id'] != null)
                'album_id': base['album_id'],
            };
      final song = Song.fromRank(normalized);
      // 保留无 hash 的下架/无版权曲目（原顺序），由页面按设置置灰展示；
      // 可播放曲目仍按 hash 去重。
      if (song.hash.isNotEmpty && !seen.add(song.hash)) continue;
      songs.add(song);
    } catch (_) {
      // 单条脏数据跳过，不影响其它曲目。
    }
  }
  return songs;
}

/// 完整专辑信息（/album 返回，兼容嵌套 data / album_info）。
class AlbumDetailInfo {
  const AlbumDetailInfo({
    this.id = '',
    this.name = '',
    this.coverUrl,
    this.artistName = '',
    this.artistId,
    this.publishDate,
    this.language,
    this.company,
    this.intro,
    this.songCount,
    this.heat,
    this.songs = const [],
  });

  final String id;
  final String name;
  final String? coverUrl;
  final String artistName;
  final String? artistId;
  final String? publishDate;
  final String? language;
  final String? company;
  final String? intro;
  final int? songCount;
  final int? heat;
  final List<Song> songs;

  bool get hasInfo =>
      name.isNotEmpty ||
      coverUrl != null ||
      artistName.isNotEmpty ||
      publishDate != null ||
      language != null ||
      company != null ||
      intro != null ||
      artistId != null ||
      songCount != null ||
      songs.isNotEmpty;

  /// 用入口携带的基础信息补全缺失项（不覆盖接口已返回的字段）。
  AlbumDetailInfo mergeFallback({
    String? id,
    String? name,
    String? coverUrl,
    String? artistName,
  }) {
    String pick(String current, String? fallback) =>
        current.isNotEmpty ? current : (fallback?.trim() ?? '');
    return AlbumDetailInfo(
      id: pick(this.id, id),
      name: pick(this.name, name),
      coverUrl: (this.coverUrl != null && this.coverUrl!.isNotEmpty)
          ? this.coverUrl
          : coverUrl,
      artistName: pick(this.artistName, artistName),
      artistId: artistId,
      publishDate: publishDate,
      language: language,
      company: company,
      intro: intro,
      songCount: songCount,
      heat: heat,
      songs: songs,
    );
  }

  factory AlbumDetailInfo.fromJson(Map<String, dynamic> json) {
    final source = _pickAlbumSource(json);
    final authors = asList(source['authors'])
        .whereType<Map>()
        .map(asMap)
        .toList();
    final authorNames = <String>[];
    for (final author in authors) {
      final authorName = asString(
        _firstNonEmpty(author, const ['author_name', 'authorName', 'name']),
      );
      if (authorName != null && authorName.isNotEmpty) {
        authorNames.add(authorName);
      }
    }
    final rawArtist = asString(
      _firstNonEmpty(source, const [
        'author_name',
        'authorName',
        'singer_name',
        'singerName',
        'singername',
        'singer',
        'SingerName',
        'artist_name',
        'artistName',
        'author',
      ]),
    );
    final artistName = (rawArtist != null && rawArtist.isNotEmpty)
        ? rawArtist
        : authorNames.join(' / ');
    final rawArtistId = asString(
      _firstNonEmpty(source, const [
        'author_id',
        'authorId',
        'authorid',
        'singerid',
        'singer_id',
        'artist_id',
        'artistId',
      ]),
    );
    final artistId = (rawArtistId != null && rawArtistId.isNotEmpty)
        ? rawArtistId
        : (authors.isNotEmpty
              ? asString(
                  _firstNonEmpty(authors.first, const [
                    'author_id',
                    'authorId',
                    'id',
                  ]),
                )
              : null);
    return AlbumDetailInfo(
      id:
          asString(
            _firstNonEmpty(source, const [
              'album_id',
              'albumId',
              'albumid',
              'AlbumID',
              'id',
            ]),
          ) ??
          '',
      name:
          asString(
            _firstNonEmpty(source, const [
              'album_name',
              'albumName',
              'albumname',
              'AlbumName',
              'name',
              'title',
            ]),
          ) ??
          '',
      coverUrl: normalizeImageUrl(
        asString(
          _firstNonEmpty(source, const [
            'sizable_cover',
            'sizableCover',
            'cover_url',
            'coverUrl',
            'imgurl',
            'img_url',
            'imgUrl',
            'album_sizable_cover',
            'img',
            'pic',
            'cover',
          ]),
        ),
      ),
      artistName: artistName,
      artistId: (artistId != null && artistId.isNotEmpty) ? artistId : null,
      publishDate: _dateText(
        _firstNonEmpty(source, const [
          'publish_date',
          'publishDate',
          'publish_time',
          'publishTime',
          'publishtime',
          'release_date',
          'releaseDate',
          'pubdate',
          'issue_date',
        ]),
      ),
      language: asString(
        _firstNonEmpty(source, const [
          'language',
          'lang',
          'language_name',
          'languageName',
        ]),
      ),
      company: asString(
        _firstNonEmpty(source, const [
          'company',
          'company_name',
          'companyName',
          'publish_company',
          'publishCompany',
          'record_company',
          'recordCompany',
          'label',
          'publisher',
          'copyright',
        ]),
      ),
      intro: _cleanIntro(
        _firstNonEmpty(source, const [
          'intro',
          'introduction',
          'description',
          'desc',
          'summary',
          'album_intro',
          'albumIntro',
          'album_desc',
        ]),
      ),
      songCount: asInt(
        _firstNonEmpty(source, const [
          'song_count',
          'songCount',
          'songcount',
          'song_num',
          'songNum',
          'audio_count',
          'audioCount',
          'count',
          'total',
        ]),
      ),
      heat: asInt(
        _firstNonEmpty(source, const [
          'heat',
          'play_times',
          'playTimes',
          'play_count',
          'playCount',
        ]),
      ),
      songs: _parseSongs(source),
    );
  }
}

/// 专辑信息解析结果：区分失败信封与成功空数据。
class AlbumInfoParseResult {
  const AlbumInfoParseResult({this.info, this.failed = false, this.message});

  final AlbumDetailInfo? info;
  final bool failed;
  final String? message;
}

/// 解析 /album 返回；成功但无有效字段时 info 为 null。
AlbumInfoParseResult parseAlbumInfoResponse(dynamic raw) {
  final resolved = _resolveEnvelope(raw, listDataAsFirst: true);
  if (resolved.failed) {
    return AlbumInfoParseResult(
      failed: true,
      message: resolved.error ?? '专辑加载失败',
    );
  }
  final payload = resolved.payload;
  if (payload is! Map) return const AlbumInfoParseResult();
  final map = asMap(payload);
  if (map.isEmpty) return const AlbumInfoParseResult();
  final info = AlbumDetailInfo.fromJson(map);
  return AlbumInfoParseResult(info: info.hasInfo ? info : null);
}

/// 新碟上架（/album/shop）中的一张专辑。
class NewAlbumItem {
  const NewAlbumItem({
    this.albumId = '',
    this.name = '',
    this.artistName = '',
    this.coverUrl,
    this.price,
    this.priceText = '',
    this.buyNum,
    this.topicId,
    this.publishDate,
    this.intro,
  });

  /// 专辑 ID：优先 album_id，其次 media_id（上游唱片店项以 media_id 标识专辑）。
  final String albumId;
  final String name;
  final String artistName;
  final String? coverUrl;

  /// 价格（分，兼容数字或字符串）。
  final int? price;
  final String priceText;
  final int? buyNum;
  final int? topicId;
  final String? publishDate;
  final String? intro;

  bool get canOpen => albumId.isNotEmpty;

  bool get hasContent =>
      albumId.isNotEmpty ||
      name.isNotEmpty ||
      artistName.isNotEmpty ||
      coverUrl != null;

  factory NewAlbumItem.fromJson(Map<String, dynamic> json) {
    final source = _pickShopSource(json);
    final albumId =
        asString(
          _firstNonEmpty(source, const [
            'album_id',
            'albumId',
            'albumid',
            'albumID',
            'media_id',
            'mediaId',
            'mediaid',
            'mediaID',
            'id',
          ]),
        ) ??
        '';
    final name =
        asString(
          _firstNonEmpty(source, const [
            'album_name',
            'albumName',
            'albumname',
            'name',
            'title',
          ]),
        ) ??
        '';
    final artist =
        asString(
          _firstNonEmpty(source, const [
            'singer_name',
            'singerName',
            'singername',
            'author_name',
            'authorName',
            'artist_name',
            'artistName',
            'singer',
          ]),
        ) ??
        '';
    final coverUrl = normalizeImageUrl(
      asString(
        _firstNonEmpty(source, const [
          'pic',
          'cover',
          'sizable_cover',
          'sizableCover',
          'cover_url',
          'coverUrl',
          'imgurl',
          'img_url',
          'imgUrl',
          'album_pic',
          'img',
        ]),
      ),
    );
    final priceValue = _parsePrice(source);
    final buyNum = asInt(
      _firstNonEmpty(source, const [
        'buy_num',
        'buyNum',
        'buy_count',
        'buyCount',
        'sale_count',
        'saleCount',
        'sales',
      ]),
    );
    final topicId = asInt(
      _firstNonEmpty(source, const ['topic_id', 'topicId', 'topicid']),
    );
    final publishDate = _dateText(
      _firstNonEmpty(source, const [
        'publish_date',
        'publishDate',
        'pub_date',
        'release_date',
        'releaseDate',
      ]),
    );
    final intro = _cleanIntro(
      _firstNonEmpty(source, const ['intro', 'description', 'desc', 'summary']),
    );
    final hasContent =
        albumId.isNotEmpty ||
        name.isNotEmpty ||
        artist.isNotEmpty ||
        coverUrl != null;
    return NewAlbumItem(
      albumId: albumId,
      name: name.isNotEmpty ? name : (hasContent ? '未知专辑' : ''),
      artistName: artist.isNotEmpty ? artist : (hasContent ? '未知歌手' : ''),
      coverUrl: coverUrl,
      price: priceValue.cents,
      priceText: priceValue.text,
      buyNum: buyNum,
      topicId: topicId,
      publishDate: publishDate,
      intro: intro,
    );
  }
}

Map<String, dynamic> _pickShopSource(Map<String, dynamic> json) {
  for (final key in const ['album_info', 'albumInfo', 'base']) {
    final nested = json[key];
    if (nested is Map) {
      final map = asMap(nested);
      if (map.isNotEmpty) return {...json, ...map};
    }
  }
  return json;
}

class _PriceValue {
  const _PriceValue(this.cents, this.text);

  final int? cents;
  final String text;
}

/// 价格统一转「分」并生成展示文案（上游唱片店 price 以分为单位）。
_PriceValue _parsePrice(Map<String, dynamic> json) {
  final raw = _firstNonEmpty(json, const [
    'price',
    'album_price',
    'albumPrice',
    'sale_price',
    'salePrice',
    'cost',
  ]);
  if (raw == null) return const _PriceValue(null, '');
  if (raw is num) {
    final cents = raw.round();
    return _PriceValue(cents, formatAlbumPrice(cents));
  }
  final text = raw.toString().trim();
  if (text.isEmpty) return const _PriceValue(null, '');
  final looksLikeYuan = RegExp(r'[¥￥元.]').hasMatch(text);
  if (!looksLikeYuan) {
    final cents = int.tryParse(text);
    if (cents != null) return _PriceValue(cents, formatAlbumPrice(cents));
  }
  final numeric = text.replaceAll(RegExp(r'[^0-9.-]'), '');
  final yuan = double.tryParse(numeric);
  if (yuan == null) return _PriceValue(null, text);
  final cents = (yuan * 100).round();
  return _PriceValue(cents, formatAlbumPrice(cents));
}

/// 分 -> 展示文案：整元不带小数，其余保留两位（如 ¥12 / ¥12.50）。
String formatAlbumPrice(int? cents) {
  if (cents == null) return '';
  final yuan = cents / 100;
  if (yuan == yuan.roundToDouble()) return '¥${yuan.round()}';
  return '¥${yuan.toStringAsFixed(2)}';
}

bool _looksLikeShopItem(Map<String, dynamic> map) {
  if (map.isEmpty) return false;
  final source = _pickShopSource(map);
  final hasAlbumName = [
    'album_name',
    'albumName',
    'albumname',
  ].any((key) => asString(source[key]) != null);
  final hasAlbumId = [
    'album_id',
    'albumId',
    'albumid',
    'media_id',
    'mediaId',
    'mediaid',
  ].any((key) => asString(source[key]) != null);
  final hasArtistOrCover = [
    'singer_name',
    'singerName',
    'author_name',
    'authorName',
    'pic',
    'cover',
    'sizable_cover',
    'imgurl',
    'cover_url',
  ].any((key) => asString(source[key]) != null);
  return hasAlbumName && (hasAlbumId || hasArtistOrCover);
}

/// 新碟列表解析结果：区分失败信封与成功空列表。
class AlbumShopParseResult {
  const AlbumShopParseResult({
    this.items = const [],
    this.failed = false,
    this.message,
  });

  final List<NewAlbumItem> items;
  final bool failed;
  final String? message;
}

/// 解析 /album/shop 返回。
///
/// 真实响应可能直接给 album_list，也可能是 classify/分类分组里嵌套
/// album_list；这里递归收集所有具备专辑字段的对象并去重。
AlbumShopParseResult parseAlbumShopResponse(dynamic raw) {
  if (raw == null) return const AlbumShopParseResult();
  if (raw is List) {
    return AlbumShopParseResult(items: _buildShopItemsFromMaps(_collectShopMaps(raw)));
  }
  final resolved = _resolveEnvelope(raw);
  if (resolved.failed) {
    return AlbumShopParseResult(
      failed: true,
      message: resolved.error ?? '加载新碟失败',
    );
  }
  final payload = resolved.payload;
  if (payload == null) return const AlbumShopParseResult();
  final maps = _collectShopMaps(payload);
  return AlbumShopParseResult(items: _buildShopItemsFromMaps(maps));
}

List<Map<String, dynamic>> _collectShopMaps(dynamic payload) {
  final maps = <Map<String, dynamic>>[];

  void visit(dynamic node, int depth) {
    if (node == null || depth > 6) return;
    if (node is List) {
      for (final child in node) {
        if (child is Map) {
          final map = asMap(child);
          if (_looksLikeShopItem(map)) {
            maps.add(map);
            continue;
          }
        }
        visit(child, depth + 1);
      }
      return;
    }
    if (node is Map) {
      final map = asMap(node);
      if (_looksLikeShopItem(map)) {
        maps.add(map);
        return;
      }
      for (final value in map.values) {
        if (value is Map || value is List) visit(value, depth + 1);
      }
    }
  }

  visit(payload, 0);
  return maps;
}

List<NewAlbumItem> _buildShopItemsFromMaps(List<Map<String, dynamic>> maps) {
  final items = <NewAlbumItem>[];
  final seen = <String>{};
  for (final map in maps) {
    final item = NewAlbumItem.fromJson(map);
    if (!item.hasContent) continue;
    final key = item.albumId.isNotEmpty
        ? 'id:${item.albumId}'
        : 'k:${item.name}|${item.artistName}|${item.coverUrl ?? ''}';
    if (seen.add(key)) items.add(item);
  }
  return items;
}
