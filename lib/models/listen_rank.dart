import 'model_parsing.dart';
import 'song.dart';

/// 概念版「听歌时光机 / 听歌排行」的一首歌。
///
/// 次数 [playCount] 来自 listenservice 的 `listen_count` —— 服务端按榜单周期
/// 独立统计（最近 7 天榜是本周次数、全部时间榜是累计次数），不是播放历史里
/// 的终身累计 `pc`。这正是本模型与云同步播放记录
/// （[CloudPlayHistoryItem.playCount]）的本质区别。
class ListenRankedSong {
  const ListenRankedSong({
    required this.song,
    this.playCount = 0,
    this.timestampSec = 0,
  });

  final Song song;

  /// 服务端该周期内的播放次数；上游未提供时为 0（UI 不显示次数）。
  final int playCount;

  /// 最近一次播放时间（秒，上游提供时）。
  final int timestampSec;
}

/// 一个榜单（listenservice `v3/get_list`）的解析结果。
///
/// 真实响应关键字段（`/youth/listen/rank` 透传；引擎可能把 data 提到根）：
/// - `data.lists[]`：歌曲数组，每项是歌曲信息（hash/name/singername/
///   mixsongid/listen_count 等），或把歌曲包在 `info` 子对象里；
/// - `listen_total`：累计听歌次数（周榜响应可能缺省，缺省回退 `total_history`）；
/// - `data_date`：数据统计起始日期；
/// - `total_week` / `total_history`：上游的周榜 / 累计榜计数字段，保留原始值。
/// - `cover`：逗号分隔的三张封面图（可能缺省）。
class ListenRanking {
  const ListenRanking({
    this.type = 0,
    this.songs = const [],
    this.totalWeek = 0,
    this.totalHistory = 0,
    this.listenTotal = 0,
    this.dataDate,
    this.covers = const [],
  });

  /// 0 = 最近 7 天，1 = 全部时间。
  final int type;
  final List<ListenRankedSong> songs;
  final int totalWeek;
  final int totalHistory;
  final int listenTotal;
  final String? dataDate;
  final List<String> covers;

  factory ListenRanking.fromJson(Object? raw, {int type = 0}) {
    final json = asMap(raw);
    final dataMap = asMap(json['data']);
    final root = dataMap.isNotEmpty
        ? dataMap
        : raw is List
        ? <String, dynamic>{'lists': raw}
        : json;

    final songs = <ListenRankedSong>[];
    for (final item in _findItemArray(root)) {
      final ranked = _parseSong(item);
      if (ranked != null) songs.add(ranked);
    }
    return ListenRanking(
      type: type,
      songs: songs,
      totalWeek: _positiveInt(root['total_week']),
      totalHistory: _positiveInt(root['total_history']),
      // 周榜响应不带 listen_total，但 total_history 仍是账号累计听歌次数
      // （实机 2026-12-28：type=0 无 listen_total、total_history=3059）。
      listenTotal: _positiveInt(root['listen_total']) > 0
          ? _positiveInt(root['listen_total'])
          : _positiveInt(root['total_history']),
      dataDate: _dataDate(root, json),
      covers: _parseCovers(root, json),
    );
  }

  /// 统计日期的展示文案：8 位 `YYYYMMDD` 转成 `YYYY-MM-DD`，其余原样返回。
  String? get dataDateLabel {
    final raw = dataDate;
    if (raw == null) return null;
    final match = RegExp(r'^(\d{4})(\d{2})(\d{2})$').firstMatch(raw);
    if (match != null) {
      return '${match.group(1)}-${match.group(2)}-${match.group(3)}';
    }
    return raw;
  }

  /// data_date 有效性：字符串需非空且非 "0"；数字 <= 0 视为缺失。
  static String? _dataDate(
    Map<String, dynamic> root,
    Map<String, dynamic> json,
  ) {
    for (final value in [root['data_date'], json['data_date']]) {
      if (value == null) continue;
      if (value is num) {
        if (value > 0) return value.toInt().toString();
        continue;
      }
      final s = value.toString().trim();
      if (s.isNotEmpty && s != '0' && s.toLowerCase() != 'null') return s;
    }
    return null;
  }

  static int _positiveInt(Object? value) {
    final n = value is num ? value.toInt() : int.tryParse('${value ?? ''}');
    return n != null && n > 0 ? n : 0;
  }

  static List<String> _parseCovers(
    Map<String, dynamic> root,
    Map<String, dynamic> json,
  ) {
    for (final value in [root['cover'], json['cover']]) {
      if (value is List) {
        final list = value
            .map((e) => asString(e))
            .whereType<String>()
            .toList(growable: false);
        if (list.isNotEmpty) return list;
      }
      final text = asString(value);
      if (text != null && text.contains('http')) {
        final list = text
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
        if (list.isNotEmpty) return list;
      }
    }
    return const [];
  }

  static List<Map<String, dynamic>> _findItemArray(
    Map<String, dynamic> root,
  ) {
    for (final key in const ['lists', 'list', 'songs', 'items', 'info']) {
      final value = root[key];
      if (value is List) {
        return value.whereType<Map>().map(asMap).toList();
      }
    }
    if (root['data'] is List) {
      return asList(root['data']).whereType<Map>().map(asMap).toList();
    }
    // lists 可能是 {bucket: [...]} 的对象形状：展平所有数组值。
    final listsMap = asMap(root['lists']);
    final flattened = <Map<String, dynamic>>[];
    for (final value in listsMap.values) {
      if (value is List) {
        flattened.addAll(value.whereType<Map>().map(asMap));
      }
    }
    return flattened;
  }

  static bool _looksLikeSong(Map<String, dynamic> map) {
    for (final key in const [
      'hash',
      'FileHash',
      'hash_320',
      'hash_flac',
      'name',
      'songname',
      'song_name',
      'SongName',
      'filename',
      'FileName',
      'audio_name',
    ]) {
      if (asString(map[key]) != null) return true;
    }
    return false;
  }

  static ListenRankedSong? _parseSong(Map<String, dynamic> item) {
    Map<String, dynamic>? base;
    // 歌曲信息可能在 info / song / base 子对象里（条目层只放 mxid、
    // listen_count 等）：优先取嵌套对象，避免把 wrapper 当成歌曲。
    for (final key in const ['info', 'song', 'base']) {
      final nested = asMap(item[key]);
      if (nested.isNotEmpty && _looksLikeSong(nested)) {
        base = nested;
        break;
      }
    }
    base ??= _looksLikeSong(item) ? item : null;
    if (base == null) {
      // 没有可识别的歌曲字段：跳过该条，不影响整榜。
      return null;
    }
    // 条目层（如根 mxid）与歌曲层合并，歌曲层优先。
    final map = <String, dynamic>{...item, ...base};
    _normalizeSongFields(map);
    try {
      final song = Song.fromSearch(map);
      // 榜单条目常见 hash 缺失但有 mixsongid；此时用 id 兜底身份。
      // 上游把缺省 id 写成 0/空时不能当有效歌曲（否则出现「未知歌曲」）。
      final numericId = int.tryParse(song.id);
      final hasUsableId =
          song.id.isNotEmpty && (numericId == null || numericId > 0);
      if (song.hash.isEmpty && !hasUsableId) return null;
      return ListenRankedSong(
        song: song,
        playCount: _playCount(base, item),
        timestampSec: _timestampSec(base, item),
      );
    } catch (_) {
      // 单条解析失败跳过，不影响整榜。
      return null;
    }
  }

  /// 把常见别名补成 [Song.fromSearch] 认识的字段，尽量不丢封面 / 歌名。
  static void _normalizeSongFields(Map<String, dynamic> map) {
    // 真实排行条目（listenservice v3/get_list）：
    //   name = "歌手 - 歌名"，singername = "歌手"，id = 歌手 id。
    // [Song.fromSearch] 内部的 parseArtists 会把「有 id + name 的条目」当成
    // 歌手映射——直接用会把整条 name 当歌手名（副标题变成「歌手 - 歌名」）。
    // 先拆出歌名写入 songname；有独立 singername 时去掉条目级 id/name。
    final rawName = asString(map['name']);
    final explicitTitle =
        asString(map['songname']) ??
        asString(map['SongName']) ??
        asString(map['FileName']) ??
        asString(map['audio_name']);
    final singerFallback =
        asString(map['SingerName']) ??
        asString(map['author_name']) ??
        asString(map['singername']) ??
        asString(map['singer_name']);
    if (explicitTitle == null && rawName != null) {
      var title = rawName;
      final dash = rawName.indexOf(' - ');
      if (dash > 0 && singerFallback != null) {
        final prefix = rawName.substring(0, dash).trim();
        final suffix = rawName.substring(dash + 3).trim();
        if (suffix.isNotEmpty && _artistMatches(prefix, singerFallback)) {
          title = suffix;
        }
      }
      map['songname'] = title;
    }
    if (singerFallback != null) {
      // 歌名已有独立字段：移除会被 parseArtists 当作歌手映射的 id/name，
      // 让歌手只按 singername 等字段解析。
      map.remove('id');
      map.remove('name');
    }

    final hasTitle =
        asString(map['songname']) != null ||
        asString(map['SongName']) != null ||
        asString(map['FileName']) != null ||
        asString(map['name']) != null ||
        asString(map['audio_name']) != null;
    if (!hasTitle) {
      final filename = asString(map['filename']) ?? asString(map['file_name']);
      if (filename != null) map['FileName'] = filename;
    }

    final hasCover =
        asString(map['Image']) != null ||
        asString(map['sizable_cover']) != null ||
        asString(map['img']) != null;
    if (!hasCover) {
      final cover =
          asString(map['image']) ??
          asString(map['image_320']) ??
          asString(map['image_128']) ??
          asString(map['image_high']) ??
          asString(map['album_sizable_cover']) ??
          asString(map['album_cover']) ??
          asString(map['cover']);
      if (cover != null) map['Image'] = cover;
    }

    if (asString(map['timelen']) == null && map['timelength'] != null) {
      map['timelen'] = map['timelength'];
    }
    // 排行条目的 duration 是毫秒（如 192626）；Song.fromSearch 的 duration
    // 按秒解析、timelen 才按毫秒。长于 10 秒的值转成 timelen 并移除 duration。
    if (asString(map['timelen']) == null &&
        asString(map['Duration']) == null) {
      final rawDuration = map['duration'];
      final durationMs = rawDuration is num
          ? rawDuration.toInt()
          : int.tryParse('${rawDuration ?? ''}');
      if (durationMs != null && durationMs >= 10000) {
        map['timelen'] = durationMs;
        map.remove('duration');
      }
    }
    if (asString(map['mixsongid']) == null &&
        asString(map['MixSongID']) == null) {
      final mixSongId =
          asString(map['mxid']) ??
          asString(map['album_audio_id']) ??
          asString(map['albumAudioId']);
      if (mixSongId != null) map['mixsongid'] = mixSongId;
    }
    if (asString(map['hash']) == null && asString(map['FileHash']) == null) {
      final hash =
          asString(map['hash_128']) ??
          asString(map['hash_320']) ??
          asString(map['hash_flac']);
      if (hash != null) map['hash'] = hash;
    }
  }

  /// "歌手、歌手" 与 "歌手 / 歌手" 之类的写法是否指同一组歌手。
  static bool _artistMatches(String prefix, String singers) {
    String norm(String s) => s
        .toLowerCase()
        .split(RegExp(r'[/、\\,，&+;；]|\s+'))
        .where((e) => e.isNotEmpty)
        .join(' ');
    return norm(prefix) == norm(singers);
  }

  static int _playCount(Map<String, dynamic> song, Map<String, dynamic> item) {
    for (final key in const [
      'listen_count',
      'play_count',
      'playcount',
      'count',
      'pc',
      'score',
    ]) {
      final n = _positiveInt(song[key]);
      if (n > 0) return n;
      final m = _positiveInt(item[key]);
      if (m > 0) return m;
    }
    return 0;
  }

  static int _timestampSec(
    Map<String, dynamic> song,
    Map<String, dynamic> item,
  ) {
    for (final key in const [
      'timestamp',
      'time',
      'ot',
      'play_time',
      'last_time',
      'last_play_time',
    ]) {
      for (final scope in [song, item]) {
        final value = scope[key];
        final n = value is num
            ? value.toInt()
            : int.tryParse('${value ?? ''}');
        if (n != null && n > 0) {
          return n > 9999999999 ? n ~/ 1000 : n;
        }
      }
    }
    return 0;
  }
}
