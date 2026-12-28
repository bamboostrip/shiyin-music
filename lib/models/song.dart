import 'model_parsing.dart';

enum AudioQuality {
  standard('128', '标准音质', '128K'),
  high('320', '高品音质', '320K'),
  lossless('flac', '无损音质', 'FLAC');

  const AudioQuality(this.apiValue, this.label, this.badge);

  final String apiValue;
  final String label;
  final String badge;

  static AudioQuality fromApiValue(String? value) {
    for (final quality in AudioQuality.values) {
      if (quality.apiValue == value) {
        return quality;
      }
    }
    return AudioQuality.standard;
  }
}

/// 歌曲来源平台。
enum SongSource {
  /// 酷狗音乐（默认）
  kugou,

  /// 本地音乐
  local,

  /// 已下线的外部平台歌曲（历史版本缓存里的网易云歌曲）。
  ///
  /// 只用于反序列化旧缓存：外链播放已移除，这类歌曲没有可用音源，
  /// 播放器按确定性无音源一次即跳，UI 按「非酷狗」处理（不给红心等）。
  removed,
}

class Song {
  const Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.hash,
    this.rawTitle,
    this.albumId,
    this.albumAudioId,
    this.albumName,
    this.coverUrl,
    this.duration,
    this.artists = const [],
    this.isCloudDrive = false,
    this.source = SongSource.kugou,
    this.localContentUri,
  });

  final String id;
  final String title;
  final String? rawTitle;
  final String artist;
  final String hash;
  final String? albumId;
  final String? albumAudioId;
  final String? albumName;
  final String? coverUrl;
  final Duration? duration;
  final List<ArtistRef> artists;

  /// 纯净歌名（已去除冗余歌手名前缀）。
  String get cleanTitle => title;

  /// 标记是否为云盘歌曲。云盘歌曲的播放地址需通过 `/user/cloud/url` 获取。
  final bool isCloudDrive;

  /// 歌曲来源平台。
  final SongSource source;

  /// 本地歌在媒体库里的 `content://` 地址（仅 Android 会填）。
  ///
  /// 分区存储下裸路径不一定可读：Android 10 直接拒绝按路径读其它应用的
  /// 媒体文件（11 才恢复），这类机器上只有 MediaStore 的 content URI 能读。
  /// 播放/封面据此做兜底，见 `PlayerController._resolveLocalSourceUrl`。
  final String? localContentUri;

  factory Song.fromSearch(Map<String, dynamic> json) {
    final songId =
        asString(json['MixSongID']) ??
        asString(json['mixsongid']) ??
        asString(json['songid']) ??
        asString(json['audio_id']) ??
        asString(json['fileid']);

    final hash =
        asString(json['FileHash']) ??
        asString(json['hash']) ??
        asString(json['hash_320']) ??
        asString(json['hash_flac']) ??
        '';
    final imageUrl =
        asString(json['Image']) ??
        asString(json['sizable_cover']) ??
        asString(json['img']);
    final artists = parseArtists(
      json,
      fallbackName:
          asString(json['SingerName']) ??
          asString(json['author_name']) ??
          asString(json['singername']) ??
          asString(json['singer_name']),
    );
    final artistName = artists.map((artist) => artist.name).join(' / ');
    final resolvedArtist = artistName.isNotEmpty
        ? artistName
        : asString(json['SingerName']) ??
              asString(json['author_name']) ??
              asString(json['singername']) ??
              asString(json['singer_name']) ??
              '未知艺人';

    // 首选酷狗原始歌名：OriSongName 本身不带歌手前缀，Suffix 为「(Live)」
    // 等版本后缀；后缀为空时直接用歌名，避免多余空格。此路径已是纯净歌名，
    // 不再走前缀剥离。字段缺失（非标内容/历史接口）时回退到备选字段链，
    // 再经 cleanSongTitle 剥离「歌手 - 」前缀兜底。
    final oriSongName = asString(json['OriSongName']);
    final suffix = asString(json['Suffix']) ?? '';
    final oriTitle = oriSongName == null || oriSongName.isEmpty
        ? null
        : (suffix.isNotEmpty ? '$oriSongName $suffix' : oriSongName);

    final fallbackRaw =
        asString(json['songname']) ??
        asString(json['SongName']) ??
        asString(json['FileName']) ??
        asString(json['name']) ??
        asString(json['audio_name']) ??
        '未知歌曲';

    final rawTitle = oriTitle ?? fallbackRaw;
    final cleanedTitle =
        oriTitle ??
        cleanSongTitle(
          fallbackRaw,
          artist: resolvedArtist,
          artists: artists,
        );

    return Song(
      id: songId ?? hash,
      title: cleanedTitle,
      rawTitle: rawTitle,
      artist: resolvedArtist,
      hash: hash,
      albumId: asString(json['AlbumID']) ?? asString(json['album_id']),
      albumAudioId: songId,
      albumName: asString(json['AlbumName']) ?? asString(json['album_name']),
      coverUrl: normalizeImageUrl(imageUrl),
      artists: artists,
      duration:
          durationFromSeconds(json['Duration']) ??
          durationFromMilliseconds(json['timelen']) ??
          durationFromSeconds(json['time_length']) ??
          durationFromSeconds(json['duration']),
    );
  }

  factory Song.fromTopSong(Map<String, dynamic> json) {
    final hash =
        asString(json['hash']) ??
        asString(json['hash_320']) ??
        asString(json['hash_flac']) ??
        '';
    final audioId =
        asString(json['audio_id']) ?? asString(json['album_audio_id']);
    final author = asString(json['author_name']) ?? '未知艺人';
    final artists = parseArtists(json, fallbackName: author);
    final rawTitle =
        asString(json['songname']) ?? asString(json['filename']) ?? '未知歌曲';
    final cleanedTitle = cleanSongTitle(
      rawTitle,
      artist: author,
      artists: artists,
    );

    return Song(
      id: audioId ?? hash,
      title: cleanedTitle,
      rawTitle: rawTitle,
      artist: author,
      hash: hash,
      albumId: asString(json['album_id']),
      albumAudioId: asString(json['album_audio_id']),
      albumName: asString(json['album_name']),
      coverUrl: normalizeImageUrl(asString(json['album_sizable_cover'])),
      duration: durationFromMilliseconds(json['timelength']),
      artists: artists,
    );
  }

  /// 首页「推荐歌曲」（/top/card）下发的单曲。
  ///
  /// 字段形态对齐上游 3.2.0（f230444）：songname / author_name / hash /
  /// time_length（带小数的秒，62ae541 修复）/ album_id / songid / mixsongid /
  /// sizable_cover。本 fork 无 releaseDate 字段，故不解析。
  factory Song.fromTopCard(Map<String, dynamic> json) {
    final songId = asString(json['songid']);
    final mixSongId = asString(json['mixsongid']);
    final authorName = asString(json['author_name']);
    final artists = parseArtists(json, fallbackName: authorName);
    final artistName = artists.map((artist) => artist.name).join(' / ');
    final resolvedArtist = artistName.isNotEmpty
        ? artistName
        : authorName ?? '未知艺人';
    final rawTitle = asString(json['songname']) ?? '未知歌曲';
    final hash = asString(json['hash']) ?? '';
    return Song(
      id: mixSongId ?? songId ?? hash,
      title: cleanSongTitle(rawTitle, artist: resolvedArtist, artists: artists),
      rawTitle: rawTitle,
      artist: resolvedArtist,
      hash: hash,
      albumId: asString(json['album_id']),
      // 播放地址（/song/url 的 album_audio_id 参数）优先用专辑音频 id，
      // 缺失时才回退 mixsongid/songid（上游 3.3.0 #156）。
      albumAudioId: asString(json['album_audio_id']) ?? mixSongId ?? songId,
      albumName: asString(json['album_name']),
      coverUrl: normalizeImageUrl(asString(json['sizable_cover'])),
      artists: artists,
      // /top/card 的 time_length 是带小数的秒数（如 259.16），优先按毫秒
      // 解析；字段缺失/异形时依次回退整数秒与 timelen 毫秒（上游 3.3.0）。
      duration:
          durationFromTopCardSeconds(json['time_length']) ??
          durationFromSeconds(json['time_length']) ??
          durationFromMilliseconds(json['timelen']),
    );
  }

  factory Song.fromDaily(Map<String, dynamic> json) {
    final songId = asString(json['songid']) ?? asString(json['audio_id']);
    final artists = parseArtists(
      json,
      fallbackName: asString(json['author_name']),
    );
    final artistName = artists.map((artist) => artist.name).join(' / ');
    final resolvedArtist = artistName.isNotEmpty
        ? artistName
        : asString(json['author_name']) ?? '未知艺人';
    final rawTitle =
        asString(json['songname']) ?? asString(json['audio_name']) ?? '未知歌曲';
    final cleanedTitle = cleanSongTitle(
      rawTitle,
      artist: resolvedArtist,
      artists: artists,
    );

    return Song(
      id: asString(json['mixsongid']) ?? songId ?? asString(json['hash']) ?? '',
      title: cleanedTitle,
      rawTitle: rawTitle,
      artist: resolvedArtist,
      hash:
          asString(json['hash']) ??
          asString(json['hash_320']) ??
          asString(json['hash_flac']) ??
          '',
      albumId: asString(json['album_id']),
      // 与 fromTopCard 对齐：album_audio_id 优先，缺失回退 mixsongid/songid
      // （上游 3.3.0 #156）。
      albumAudioId:
          asString(json['album_audio_id']) ??
          asString(json['mixsongid']) ??
          songId,
      albumName: asString(json['album_name']),
      coverUrl: normalizeImageUrl(asString(json['sizable_cover'])),
      artists: artists,
      duration:
          durationFromTopCardSeconds(json['time_length']) ??
          durationFromSeconds(json['time_length']) ??
          durationFromMilliseconds(json['timelen']) ??
          durationFromMilliseconds(json['timelength']),
    );
  }

  /// 酷狗官方「猜你喜欢」/私人 FM 下发的单曲。
  ///
  /// 字段形态来自上游 .NET 后端的 PersonalFmSong（见 api.json）：songname /
  /// author_name / hash / time_length(秒) / album_id / songid / mixsongid /
  /// singerinfo / trans_param。该链路播放时只依赖 hash（见
  /// [MusicApi.songUrl] 的 hashOnly），专辑/音频 id 仅作展示与缓存键兜底。
  factory Song.fromPersonalFm(Map<String, dynamic> json) {
    final songId = asString(json['songid']);
    final mixSongId = asString(json['mixsongid']);
    final hash = asString(json['hash']) ?? '';
    final authorName = asString(json['author_name']);
    final artists = parseArtists(json, fallbackName: authorName);
    final artistName = artists.map((artist) => artist.name).join(' / ');
    final resolvedArtist = artistName.isNotEmpty
        ? artistName
        : authorName ?? '未知艺人';
    final rawTitle =
        asString(json['songname']) ??
        asString(json['audio_name']) ??
        asString(json['name']) ??
        '未知歌曲';
    final cleanedTitle = cleanSongTitle(
      rawTitle,
      artist: resolvedArtist,
      artists: artists,
    );
    final transParam = asMap(json['trans_param']);
    return Song(
      id: songId ?? mixSongId ?? hash,
      title: cleanedTitle,
      rawTitle: rawTitle,
      artist: resolvedArtist,
      hash: hash,
      albumId: asString(json['album_id']),
      albumAudioId: mixSongId ?? songId,
      albumName: asString(json['album_name']),
      coverUrl: normalizeImageUrl(
        asString(transParam['union_cover']) ??
            asString(json['sizable_cover']) ??
            asString(json['cover']),
      ),
      artists: artists,
      duration: durationFromSeconds(json['time_length']),
    );
  }

  factory Song.fromPlaylist(Map<String, dynamic> json) {
    final artists = parseArtists(json);
    final artist = artists.map((artist) => artist.name).join(' / ');
    final resolvedArtist = artist.isNotEmpty ? artist : '未知艺人';
    final albumInfo = json['albuminfo'];
    final albumMap = albumInfo is Map<String, dynamic> ? albumInfo : null;
    final hash =
        asString(json['hash']) ??
        asString(json['hash_320']) ??
        asString(json['hash_flac']) ??
        asString(json['FileHash']) ??
        '';

    final rawTitle =
        asString(json['name']) ?? asString(json['audio_name']) ?? '未知歌曲';
    final cleanedTitle = cleanSongTitle(
      rawTitle,
      artist: resolvedArtist,
      artists: artists,
    );

    return Song(
      id: asString(json['fileid']) ?? asString(json['mixsongid']) ?? hash,
      title: cleanedTitle,
      rawTitle: rawTitle,
      artist: resolvedArtist,
      hash: hash,
      albumId:
          asString(json['album_id']) ??
          asString(albumMap?['album_id']) ??
          asString(albumMap?['id']),
      albumAudioId:
          asString(json['mixsongid']) ??
          asString(json['album_audio_id']) ??
          asString(json['audio_id']),
      albumName:
          asString(albumMap?['name']) ??
          asString(albumMap?['album_name']) ??
          asString(json['album_name']),
      coverUrl: normalizeImageUrl(
        asString(json['cover']) ??
            asString(albumMap?['sizable_cover']) ??
            asString(albumMap?['cover']),
      ),
      artists: artists,
      duration: durationFromMilliseconds(json['timelen']),
    );
  }

  factory Song.fromArtistAudio(Map<String, dynamic> json, {String? artistId}) {
    var artists = parseArtists(
      json,
      fallbackName: asString(json['author_name']),
    );
    final authorName = asString(json['author_name']);
    if (artistId != null &&
        artistId.isNotEmpty &&
        authorName != null &&
        artists.every((artist) => artist.id.isEmpty)) {
      artists = [ArtistRef(id: artistId, name: authorName)];
    }
    final artistName = artists.map((artist) => artist.name).join(' / ');
    final resolvedArtist = artistName.isNotEmpty
        ? artistName
        : authorName ?? '未知艺人';
    final rawTitle =
        asString(json['audio_name']) ?? asString(json['name']) ?? '未知歌曲';
    final cleanedTitle = cleanSongTitle(
      rawTitle,
      artist: resolvedArtist,
      artists: artists,
    );
    final transParam = asMap(json['trans_param']);

    return Song(
      id:
          asString(json['album_audio_id']) ??
          asString(json['audio_id']) ??
          asString(json['hash']) ??
          '',
      title: cleanedTitle,
      rawTitle: rawTitle,
      artist: resolvedArtist,
      hash: asString(json['hash']) ?? '',
      albumId: asString(json['album_id']),
      albumAudioId: asString(json['album_audio_id']),
      albumName: asString(json['album_name']),
      coverUrl: normalizeImageUrl(
        asString(transParam['union_cover']) ??
            asString(json['sizable_cover']) ??
            asString(json['cover']),
      ),
      artists: artists,
      duration:
          durationFromMilliseconds(json['timelength']) ??
          durationFromMilliseconds(json['timelen']),
    );
  }

  factory Song.fromFm(Map<String, dynamic> json) {
    final displayName =
        asString(json['audio_name']) ??
        asString(json['songname']) ??
        asString(json['name']);
    final splitName = _splitSongDisplayName(displayName);
    final artists = parseArtists(
      json,
      fallbackName:
          asString(json['author_name']) ??
          asString(json['SingerName']) ??
          splitName.artist,
    );
    final artistName = artists.map((artist) => artist.name).join(' / ');
    final resolvedArtist = artistName.isNotEmpty
        ? artistName
        : splitName.artist ?? '未知艺人';
    final rawTitle = splitName.title ?? displayName ?? '未知歌曲';
    final cleanedTitle = cleanSongTitle(
      rawTitle,
      artist: resolvedArtist,
      artists: artists,
    );
    final transParam = asMap(json['trans_param']);

    return Song(
      id:
          asString(json['album_audio_id']) ??
          asString(json['audio_id']) ??
          asString(json['sid']) ??
          asString(json['hash']) ??
          '',
      title: cleanedTitle,
      rawTitle: rawTitle,
      artist: resolvedArtist,
      hash:
          asString(json['hash']) ??
          asString(json['FileHash']) ??
          asString(json['320hash']) ??
          asString(json['hash_320']) ??
          asString(json['hash_flac']) ??
          '',
      albumId: asString(json['album_id']),
      albumAudioId:
          asString(json['album_audio_id']) ??
          asString(json['audio_id']) ??
          asString(json['sid']),
      albumName: asString(json['album_name']),
      coverUrl: normalizeImageUrl(
        asString(transParam['union_cover']) ??
            asString(json['sizable_cover']) ??
            asString(json['cover']) ??
            asString(json['imgurl']),
      ),
      artists: artists,
      duration:
          durationFromMilliseconds(json['time']) ??
          durationFromMilliseconds(json['320time']) ??
          durationFromMilliseconds(json['timelen']) ??
          durationFromMilliseconds(json['timelength']),
    );
  }

  factory Song.fromAlbum(Map<String, dynamic> json) {
    final base = asMap(json['base']);
    final audioInfo = asMap(json['audio_info']);
    final albumInfo = asMap(json['album_info']);
    final authorsRaw = asList(
      json['authors'],
    ).whereType<Map<String, dynamic>>();
    final artists = authorsRaw
        .map(
          (item) => ArtistRef(
            id: asString(item['author_id']) ?? '',
            name: asString(item['author_name']) ?? '',
          ),
        )
        .where((artist) => artist.name.isNotEmpty)
        .toList();
    final artistName = artists.map((artist) => artist.name).join(' / ');
    final resolvedArtist = artistName.isNotEmpty
        ? artistName
        : asString(base['author_name']) ?? '未知艺人';
    final rawTitle = asString(base['audio_name']) ?? '未知歌曲';
    final cleanedTitle = cleanSongTitle(
      rawTitle,
      artist: resolvedArtist,
      artists: artists,
    );

    return Song(
      id:
          asString(audioInfo['hash']) ??
          asString(base['album_id']) ??
          asString(json['id']) ??
          '',
      title: cleanedTitle,
      rawTitle: rawTitle,
      artist: resolvedArtist,
      hash: asString(audioInfo['hash']) ?? '',
      albumId: asString(base['album_id']),
      // /album/songs 的 base.album_audio_id 才是数字音频 ID；旧实现用
      // audio_info.hash 冒充，会让 /song/url 的 CDN 令牌（mx）错误。
      // 缺失时保持 null，由 songUrl 决定是否下发（上游 165eb46）。
      albumAudioId:
          asString(base['album_audio_id']) ?? asString(json['album_audio_id']),
      albumName: asString(albumInfo['album_name']),
      coverUrl: normalizeImageUrl(asString(albumInfo['cover'])),
      artists: artists,
      duration: durationFromMilliseconds(audioInfo['duration']),
    );
  }

  factory Song.fromRank(Map<String, dynamic> json) {
    // 兼容两种格式：
    // 1. 扁平格式：hash/filename/singername 在顶层
    // 2. 嵌套格式：base/audio_info/album_info（与 fromAlbum 相同）
    final base = asMap(json['base']);
    final audioInfo = asMap(json['audio_info']);
    final albumInfo = asMap(json['album_info']);

    final artists = parseArtists(
      json,
      fallbackName:
          asString(json['singername']) ??
          asString(json['author_name']) ??
          asString(json['singer_name']) ??
          asString(base['author_name']),
    );
    final artistName = artists.map((a) => a.name).join(' / ');
    final resolvedArtist = artistName.isNotEmpty
        ? artistName
        : asString(json['singername']) ??
              asString(json['author_name']) ??
              asString(base['author_name']) ??
              '未知艺人';
    final rawTitle =
        asString(json['songname']) ??
        asString(json['filename']) ??
        asString(json['audio_name']) ??
        asString(json['name']) ??
        asString(base['audio_name']) ??
        '未知歌曲';
    final cleanedTitle = cleanSongTitle(
      rawTitle,
      artist: resolvedArtist,
      artists: artists,
    );

    final hash =
        asString(json['hash']) ??
        asString(json['hash_320']) ??
        asString(json['hash_flac']) ??
        asString(json['hash_128']) ??
        asString(audioInfo['hash']) ??
        asString(audioInfo['hash_320']) ??
        asString(audioInfo['hash_flac']) ??
        asString(audioInfo['hash_128']) ??
        asString(audioInfo['hash_high']) ??
        '';

    return Song(
      id:
          asString(json['album_audio_id']) ??
          asString(json['audio_id']) ??
          asString(audioInfo['hash_128']) ??
          asString(audioInfo['hash']) ??
          asString(json['hash']) ??
          '',
      title: cleanedTitle,
      rawTitle: rawTitle,
      artist: resolvedArtist,
      hash: hash,
      albumId: asString(json['album_id']) ?? asString(base['album_id']),
      albumAudioId:
          asString(json['album_audio_id']) ??
          asString(audioInfo['hash_128']) ??
          asString(audioInfo['hash']) ??
          asString(json['hash']),
      albumName:
          asString(json['album_name']) ?? asString(albumInfo['album_name']),
      coverUrl: normalizeImageUrl(
        asString(json['sizable_cover']) ??
            asString(json['img']) ??
            asString(json['cover']) ??
            asString(albumInfo['sizable_cover']) ??
            asString(albumInfo['cover']),
      ),
      artists: artists,
      duration:
          durationFromSeconds(json['time_length']) ??
          durationFromMilliseconds(json['timelen']) ??
          durationFromMilliseconds(json['timelength']) ??
          durationFromMilliseconds(audioInfo['duration']) ??
          durationFromMilliseconds(audioInfo['duration_128']) ??
          durationFromMilliseconds(audioInfo['duration_320']) ??
          durationFromMilliseconds(audioInfo['duration_flac']) ??
          durationFromMilliseconds(audioInfo['duration_high']),
    );
  }

  Map<String, dynamic> toCache() => {
    'id': id,
    'title': title,
    if (rawTitle != null) 'rawTitle': rawTitle,
    'artist': artist,
    'hash': hash,
    'albumId': albumId,
    'albumAudioId': albumAudioId,
    'albumName': albumName,
    'coverUrl': coverUrl,
    'durationMs': duration?.inMilliseconds,
    'artists': artists
        .map((a) => {'id': a.id, 'name': a.name, 'avatarUrl': a.avatarUrl})
        .toList(),
    if (isCloudDrive) 'isCloudDrive': true,
    if (source != SongSource.kugou) 'source': source.name,
    if (localContentUri != null) 'localContentUri': localContentUri,
  };

  factory Song.fromCache(Map<String, dynamic> json) {
    final title = asString(json['title']) ?? '未知歌曲';
    final rawTitle = asString(json['rawTitle']);
    final artist = asString(json['artist']) ?? '未知艺人';
    final artists = asList(json['artists'])
        .whereType<Map<String, dynamic>>()
        .map(
          (a) => ArtistRef(
            id: asString(a['id']) ?? '',
            name: asString(a['name']) ?? '',
            avatarUrl: asString(a['avatarUrl']),
          ),
        )
        .where((artist) => artist.name.isNotEmpty)
        .toList();
    // [toCache] 写入的 title 已是清洗结果，这里直接使用：
    // cleanSongTitle 非幂等，对「X - Y - Z」型标题二次清洗会继续切割丢前缀。
    // rawTitle 缺失就保持缺失，不回填清洗后标题（否则原始名永久丢失）。
    return Song(
      id: asString(json['id']) ?? '',
      title: title,
      rawTitle: rawTitle,
      artist: artist,
      hash: asString(json['hash']) ?? '',
      albumId: asString(json['albumId']),
      albumAudioId: asString(json['albumAudioId']),
      albumName: asString(json['albumName']),
      // 幂等补一次 normalize：隐式依赖「写入侧已 normalize」太脆，旧版本
      // 缓存或异常路径混入 {size} 占位符时会变成死链。
      coverUrl: normalizeImageUrl(asString(json['coverUrl'])),
      duration: durationFromMilliseconds(json['durationMs']),
      artists: artists,
      isCloudDrive: json['isCloudDrive'] == true,
      // 网易云歌曲与其外链播放已移除。历史缓存里 source='netease' 的歌曲
      // 若回退成酷狗，会用 ne_ 前缀的假 hash 打酷狗 API，并被 UI 当成可收藏
      // 的酷狗歌曲。统一标记为 removed：UI 按非酷狗处理，播放按无音源跳过。
      //
      // 云盘优先：早期版本可能存在 isCloudDrive=true 且 source='netease' 的
      // 混杂条目，它们走 cloudSongUrl 可播，不能被无条件判成 removed 后
      // 永远无法自愈（_resolvePlayUrl 的 removed 检查在云盘分支之前）。
      source: json['isCloudDrive'] == true
          ? SongSource.kugou
          : json['source'] == 'netease'
          ? SongSource.removed
          : json['source'] is String
          ? SongSource.values.firstWhere(
              (s) => s.name == json['source'],
              orElse: () => SongSource.kugou,
            )
          : SongSource.kugou,
      localContentUri: asString(json['localContentUri']),
    );
  }
}

class _SongDisplayName {
  const _SongDisplayName({this.artist, this.title});

  final String? artist;
  final String? title;
}

_SongDisplayName _splitSongDisplayName(String? value) {
  if (value == null) {
    return const _SongDisplayName();
  }

  final separator = RegExp(r'\s[-–—]\s');
  final match = separator.firstMatch(value);
  if (match == null) {
    return _SongDisplayName(title: value);
  }

  final artist = value.substring(0, match.start).trim();
  final title = value.substring(match.end).trim();
  return _SongDisplayName(
    artist: artist.isEmpty ? null : artist,
    title: title.isEmpty ? value : title,
  );
}

/// 清洗歌曲名称，剥离多余的「歌手名 - 」前缀，保留纯正歌名。
///
/// 当 [rawTitle] 包含 `歌手名 - 歌名` 格式，且前半部与 [artist] / [artists] 匹配时，
/// 自动剔除前半部与分隔符。若前半部与歌手无关（例如《Part 1 - The Beginning》），
/// 则安全保留原名不误切。
String cleanSongTitle(
  String? rawTitle, {
  String? artist,
  List<ArtistRef>? artists,
}) {
  if (rawTitle == null) {
    return '未知歌曲';
  }
  final trimmed = rawTitle.trim();
  if (trimmed.isEmpty) {
    return '未知歌曲';
  }

  final separator = RegExp(r'\s+[-–—]\s+');
  final match = separator.firstMatch(trimmed);
  if (match == null) {
    return trimmed;
  }

  final prefix = trimmed.substring(0, match.start).trim();
  final suffix = trimmed.substring(match.end).trim();
  if (suffix.isEmpty || prefix.isEmpty) {
    return trimmed;
  }

  final cleanArtist = artist?.trim();
  final isUnknownArtist =
      cleanArtist == null ||
      cleanArtist.isEmpty ||
      cleanArtist == '未知艺人' ||
      cleanArtist == '群星';

  if (isUnknownArtist) {
    return suffix;
  }

  final prefixNorm = prefix.toLowerCase();
  final artistNorm = cleanArtist.toLowerCase();

  // 1. 完全相同
  if (prefixNorm == artistNorm) {
    return suffix;
  }

  // 2. 归一化多歌手分隔符（支持 /、\、顿号、逗号、& 等）
  String normArtists(String s) => s
      .toLowerCase()
      .split(RegExp(r'[/、\\,，&+]|\s+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .join(' ');

  if (normArtists(prefix) == normArtists(cleanArtist)) {
    return suffix;
  }

  // 3. 检查 artists 引用列表
  if (artists != null &&
      artists.any((a) => a.name.trim().toLowerCase() == prefixNorm)) {
    return suffix;
  }

  // 4. 检查 prefix 是否为 cleanArtist 中的任一子歌手
  final subArtists = cleanArtist
      .split(RegExp(r'[/、\\,，&+]'))
      .map((e) => e.trim().toLowerCase())
      .where((e) => e.isNotEmpty)
      .toList();
  if (subArtists.contains(prefixNorm)) {
    return suffix;
  }

  // 5. 若 prefix 包含多个歌手，且每一个都在 cleanArtist 里
  final prefixSubArtists = prefix
      .split(RegExp(r'[/、\\,，&+]'))
      .map((e) => e.trim().toLowerCase())
      .where((e) => e.isNotEmpty)
      .toList();
  if (prefixSubArtists.isNotEmpty &&
      prefixSubArtists.every((pa) => artistNorm.contains(pa))) {
    return suffix;
  }

  // 不匹配歌手前缀，安全保留原标题
  return trimmed;
}

class ArtistRef {
  const ArtistRef({required this.id, required this.name, this.avatarUrl});

  final String id;
  final String name;
  final String? avatarUrl;
}

List<ArtistRef> parseArtists(
  Map<String, dynamic> json, {
  String? fallbackName,
}) {
  final artists = <ArtistRef>[];
  void addFromMap(Map<String, dynamic> item) {
    final id =
        asString(item['id']) ??
        asString(item['author_id']) ??
        asString(item['AuthorID']) ??
        asString(item['AuthorId']) ??
        asString(item['singerid']) ??
        asString(item['singer_id']) ??
        asString(item['SingerId']) ??
        asString(item['SingerID']) ??
        asString(item['singer_id_new']) ??
        asString(item['encode_singer_id']) ??
        asString(item['singerId']) ??
        asString(item['authorId']);
    final name =
        asString(item['name']) ??
        asString(item['author_name']) ??
        asString(item['SingerName']) ??
        asString(item['singername']) ??
        asString(item['singer_name']) ??
        asString(item['singerName']) ??
        asString(item['authorName']);
    if (id == null || id.isEmpty || name == null || name.isEmpty) {
      return;
    }
    if (artists.any((artist) => artist.id == id)) {
      return;
    }
    artists.add(
      ArtistRef(
        id: id,
        name: name,
        avatarUrl: normalizeImageUrl(
          asString(item['sizable_avatar']) ?? asString(item['avatar']),
        ),
      ),
    );
  }

  for (final key in const [
    'singerinfo',
    'authors',
    'author',
    'singers',
    'Singers',
  ]) {
    final value = json[key];
    if (value is List) {
      for (final item in value.whereType<Map<String, dynamic>>()) {
        addFromMap(item);
      }
    } else if (value is Map<String, dynamic>) {
      addFromMap(value);
    }
  }

  addFromMap(json);

  if (artists.isEmpty && fallbackName != null && fallbackName.isNotEmpty) {
    final names = fallbackName
        .split(RegExp(r'\s*[/、,，&]\s*'))
        .where((name) => name.trim().isNotEmpty);
    for (final name in names) {
      artists.add(ArtistRef(id: '', name: name.trim()));
    }
  }
  return artists;
}

class PlayUrl {
  const PlayUrl({
    required this.url,
    required this.hash,
    this.privStatus = 0,
    this.actualBr,
    this.actualFormat,
  });

  final String url;
  final String hash;

  /// 权限状态：1 = 需要 VIP，10 = 需要购买专辑。
  /// 上游可能返回 integer 或 string，统一用 asInt 解析。
  final int privStatus;

  /// 服务端实际返回的码率（如 128 / 320 / 999+）。
  /// 为 null 表示接口未提供或未解析；服务端可能把请求的无损降级为 320K/128K，
  /// UI 需以实际值展示，避免「假无损」。
  final int? actualBr;

  /// 服务端实际返回的格式（如 "mp3" / "flac"），接口未提供时由直链后缀推断。
  final String? actualFormat;

  bool get requiresVip => privStatus == 1;

  /// 根据实际码率推断人类可读的音质档位（不比较请求档位）。
  String get actualQualityLabel =>
      qualityLabelFor(br: actualBr, format: null, requested: null);

  /// 实际音质标签：仅当实际低于 [requested] 时返回非空（假无损/降级提示）。
  String labelFor(AudioQuality requested) =>
      qualityLabelFor(br: actualBr, format: actualFormat, requested: requested);

  /// 统一的实际档位推导（供控制器直接调用，免去临时构造对象）。
  ///
  /// - 有码率：按码率分档（`>=900` FLAC、`>=300` 320K），且只在
  ///   「实际低于请求档位」时返回，避免请求 320K 拿到 FLAC 这类升级噪声；
  /// - 无码率、有格式：仅在**请求无损却拿到非无损容器**时提示，
  ///   否则返回空串——避免把「320K → MP3」这类无差别情况显示成降级。
  static String qualityLabelFor({
    int? br,
    String? format,
    AudioQuality? requested,
  }) {
    // 0/负数视为「接口未提供码率」，退化为容器格式判断，避免显示成「0K」。
    // 部分来源给的是 bps（如 320000），统一归一到 kbps 再分档。
    final normalizedBr = br == null || br <= 0
        ? null
        : (br >= 10000 ? br ~/ 1000 : br);
    if (normalizedBr != null) {
      final label = normalizedBr >= 900
          ? 'FLAC'
          : (normalizedBr >= 300 ? '320K' : '${normalizedBr}K');
      if (requested != null &&
          _qualityRank(label) >= _qualityRank(requested.badge)) {
        return '';
      }
      return label;
    }
    final fmt = format?.toLowerCase();
    if (fmt == null || fmt.isEmpty) return '';
    if (requested != AudioQuality.lossless) return '';
    return fmt == 'flac' ? '' : fmt.toUpperCase();
  }

  /// 档位排序：无损 > 320K > 其它。
  static int _qualityRank(String label) {
    final upper = label.toUpperCase();
    if (upper == 'FLAC') return 3;
    if (upper == '320K') return 2;
    return 1;
  }

  /// 从播放直链后缀推断容器格式。
  ///
  /// 酷狗 `/song/url` 的响应可能只有 url/hash/priv_status、没有格式字段，
  /// 只能靠直链后缀判断，用于识别「请求无损却被降级成 mp3」的情况。
  static String? formatFromUrl(String url) {
    if (url.isEmpty) return null;
    final path = Uri.tryParse(url)?.path ?? url;
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return null;
    final ext = path.substring(dot + 1).toLowerCase();
    return switch (ext) {
      'flac' => 'flac',
      'mp3' => 'mp3',
      'm4a' || 'mp4' => 'm4a',
      'wav' => 'wav',
      'ape' => 'ape',
      _ => null,
    };
  }

  factory PlayUrl.fromJson(Map<String, dynamic> json) {
    final urls = asList(json['url']).whereType<String>().toList();
    final url = urls.isNotEmpty ? urls.first : '';
    final rawBr = asInt(json['br'] ?? json['bitrate']);
    return PlayUrl(
      url: url,
      hash: asString(json['hash']) ?? '',
      privStatus: asInt(json['priv_status']) ?? 0,
      actualBr: rawBr != null && rawBr > 0 ? rawBr : null,
      actualFormat:
          asString(json['ext'] ?? json['format'] ?? json['type']) ??
          formatFromUrl(url),
    );
  }
}

/// 播放地址需要 VIP 权限时抛出，供播放器捕获后自动领取并重试。
class VipRequiredException implements Exception {
  const VipRequiredException([this.message = '该歌曲需要 VIP 才能播放']);

  final String message;

  @override
  String toString() => message;
}

/// 本曲**确定**没有可播放音源时抛出（地址解析成功但为空，或服务端以
/// 确定性业务码明确不放行：版权下架、需购买专辑等），与网络/解码这类
/// 「可能只是暂时不行」的失败区分开。
///
/// 播放器据此走「一次即判定、立即自动跳过」，而不是按连续失败阈值等
/// 第 N 次——收藏列表里零散的无音源歌夹在能播的歌之间时，成功起播会把
/// 连续失败计数清零，永远等不到阈值（issue #25）。
class NoPlayableSourceException implements Exception {
  const NoPlayableSourceException([this.message = '这首歌暂时没有可播放地址']);

  final String message;

  @override
  String toString() => message;
}

/// 本地音频文件不存在/读不到时抛出（被移动、删除、外接盘未挂载、
/// MediaStore 里是过期条目）。见 issue #32。
///
/// 与 [NoPlayableSourceException] 一样属于**确定性**失败：重试没有意义，
/// 播放器一次即判跳过。单独成类型是为了给出可行动的提示（"文件不在了"
/// 而不是含糊的"暂无可播放音源"），并顺带触发一次本地库重扫。
class LocalAudioMissingException implements Exception {
  const LocalAudioMissingException(this.path);

  final String path;

  @override
  String toString() => '本地文件已不存在：$path';
}

/// 本地音频格式不被当前播放内核支持时抛出（如 Android 的 APE/WMA/AIFF，
/// ExoPlayer 没有对应解析器）。判定见 `services/local_audio_formats.dart`。
class LocalAudioFormatException implements Exception {
  const LocalAudioFormatException(this.message);

  final String message;

  @override
  String toString() => message;
}

class LyricLine {
  const LyricLine({
    required this.time,
    required this.text,
    this.duration,
    this.translation,
    this.romanization,
    this.words = const [],
  });

  final Duration time;
  final String text;
  final Duration? duration;
  final String? translation;
  final String? romanization;
  final List<LyricWord> words;

  LyricLine copyWith({String? translation, String? romanization}) {
    return LyricLine(
      time: time,
      text: text,
      duration: duration,
      translation: translation ?? this.translation,
      romanization: romanization ?? this.romanization,
      words: words,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LyricLine &&
        other.time == time &&
        other.text == text &&
        other.duration == duration &&
        other.translation == translation &&
        other.romanization == romanization &&
        _lyricWordsEqual(other.words, words);
  }

  @override
  int get hashCode => Object.hash(
    time,
    text,
    duration,
    translation,
    romanization,
    Object.hashAll(words),
  );

  int activeWordIndex(Duration position) {
    if (words.isEmpty) {
      return -1;
    }
    var active = -1;
    for (var index = 0; index < words.length; index++) {
      final word = words[index];
      if (position >= word.time) {
        active = index;
      } else {
        break;
      }
    }
    return active;
  }

  Map<String, dynamic> toCache() => {
    'timeMs': time.inMilliseconds,
    'text': text,
    'durationMs': duration?.inMilliseconds,
    'translation': translation,
    'romanization': romanization,
    'words': words.map((w) => w.toCache()).toList(),
  };

  factory LyricLine.fromCache(Map<String, dynamic> json) {
    return LyricLine(
      time: Duration(milliseconds: asInt(json['timeMs']) ?? 0),
      text: asString(json['text']) ?? '',
      duration: durationFromMilliseconds(json['durationMs']),
      translation: asString(json['translation']),
      romanization: asString(json['romanization']),
      words: (json['words'] as List? ?? const [])
          .whereType<Map>()
          .map((w) => LyricWord.fromCache(asMap(w)))
          .toList(),
    );
  }
}

/// 词曲作者（从歌词正文提取的弱数据：有就展示，无则隐藏对应行）。
class LyricCredits {
  const LyricCredits({this.lyricist, this.composer});

  /// 作词。
  final String? lyricist;

  /// 作曲。
  final String? composer;

  bool get isEmpty => lyricist == null && composer == null;
}

/// 从歌词正文提取词曲作者：大量 LRC/KRC 头部即 `作词：xxx` / `作曲：xxx`。
///
/// 只扫前 [maxLines] 行（署名行都在头部）；冒号兼容半角/全角；
/// 命中多条时取第一条。无命中返回空 [LyricCredits]，调用方隐藏对应行。
LyricCredits extractLyricCredits(List<LyricLine> lines, {int maxLines = 12}) {
  String? lyricist;
  String? composer;
  // 行首允许残留时间标签（如 `[00:00.00]`，未解析的原始行也能处理）。
  final pattern = RegExp(r'^(?:\[[^\]]*\]\s*)*(作词|作曲)\s*[:：]\s*(.+?)\s*$');
  for (final line in lines.take(maxLines)) {
    final match = pattern.firstMatch(line.text.trim());
    if (match == null) continue;
    final name = match.group(2)!.trim();
    if (name.isEmpty) continue;
    if (match.group(1) == '作词') {
      lyricist ??= name;
    } else {
      composer ??= name;
    }
    if (lyricist != null && composer != null) break;
  }
  return LyricCredits(lyricist: lyricist, composer: composer);
}

class LyricWord {
  const LyricWord({
    required this.time,
    required this.duration,
    required this.text,
  });

  final Duration time;
  final Duration duration;
  final String text;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LyricWord &&
        other.time == time &&
        other.duration == duration &&
        other.text == text;
  }

  @override
  int get hashCode => Object.hash(time, duration, text);

  Map<String, dynamic> toCache() => {
    'timeMs': time.inMilliseconds,
    'durationMs': duration.inMilliseconds,
    'text': text,
  };

  factory LyricWord.fromCache(Map<String, dynamic> json) {
    return LyricWord(
      time: Duration(milliseconds: asInt(json['timeMs']) ?? 0),
      duration: Duration(milliseconds: asInt(json['durationMs']) ?? 0),
      // KRC 的空格是带时间的独立词，trim 会改掉缓存后的逐字歌词（词间空格
      // 丢失）。与上游 87c35a1 的修复一致，这里不要走 asString 的 trim。
      text: json['text']?.toString() ?? '',
    );
  }
}

/// 逐字歌词列表的值比较（LyricLine == 的辅助，避免 List == 走同一性）。
bool _lyricWordsEqual(List<LyricWord> a, List<LyricWord> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 歌曲高潮片段信息（/song/climax）。
class SongClimax {
  const SongClimax({
    required this.startTime,
    required this.endTime,
    required this.hash,
  });

  final Duration startTime;
  final Duration endTime;
  final String hash;

  bool get isValid => endTime > startTime && endTime > Duration.zero;

  factory SongClimax.fromJson(Map<String, dynamic> json) {
    return SongClimax(
      startTime: Duration(milliseconds: asInt(json['start_time']) ?? 0),
      endTime: Duration(milliseconds: asInt(json['end_time']) ?? 0),
      hash: asString(json['hash']) ?? '',
    );
  }
}
