part of 'music_api.dart';

/// 歌曲音频 / 专辑 / 排行榜辅助 / KMR / 权限 / 图片 / 播放地址新接口。
mixin _MusicApiAudio on _MusicApiBase {
  /// 专辑信息（`GET /album`）。
  Future<Map<String, dynamic>> albumInfo(
    String albumId, {
    String? fields,
  }) async {
    final raw = await _client.get('/album', {
      'album_id': albumId,
      if (fields != null && fields.isNotEmpty) 'fields': fields,
    });
    return _asRawMap(raw);
  }

  // ----- 排行榜辅助 -----

  /// 榜单信息（`GET /rank/info`）。
  Future<Map<String, dynamic>> rankInfo({
    int rankId = 0,
    int rankCid = 0,
    int albumImg = 1,
    String zone = '',
  }) async {
    final raw = await _client.get('/rank/info', {
      'rankid': rankId,
      'rank_cid': rankCid,
      'album_img': albumImg,
      'zone': zone,
    });
    return _asRawMap(raw);
  }

  /// 榜单顶部信息（`GET /rank/top`）。
  Future<Map<String, dynamic>> rankTop() async {
    final raw = await _client.get('/rank/top');
    return _asRawMap(raw);
  }

  /// 榜单往期列表（`GET /rank/vol`）。
  Future<Map<String, dynamic>> rankVol({int rankId = 0, int? rankCid}) async {
    final raw = await _client.get('/rank/vol', {
      'rank_id': rankId,
      'rank_cid': ?rankCid,
    });
    return _asRawMap(raw);
  }

  // ----- 音频 -----

  /// 音频基础信息（`GET /audio`）。
  Future<Map<String, dynamic>> audioInfo(String hash) async {
    final raw = await _client.get('/audio', {'hash': hash});
    return _asRawMap(raw);
  }

  /// 相关音频（`GET /audio/related`）。
  Future<Map<String, dynamic>> audioRelated(
    int albumAudioId, {
    int page = 1,
    int pageSize = 30,
    String sort = 'all',
    int type = 0,
    int showType = 0,
    bool showDetail = true,
  }) async {
    final raw = await _client.get('/audio/related', {
      'album_audio_id': albumAudioId,
      'page': page,
      'pagesize': pageSize,
      'sort': sort,
      'type': type,
      'show_type': showType,
      'show_detail': showDetail,
    });
    return _asRawMap(raw);
  }

  /// 伴奏匹配（`GET /audio/accompany/matching`）。
  Future<Map<String, dynamic>> audioAccompanyMatching(
    String hash, {
    int? mixId,
    String? fileName,
  }) async {
    final raw = await _client.get('/audio/accompany/matching', {
      'hash': hash,
      'mixId': ?mixId,
      if (fileName != null && fileName.isNotEmpty) 'fileName': fileName,
    });
    return _asRawMap(raw);
  }

  /// 听歌识曲：PCM 自动 base64 编码后放入 query `pcm`（POST /audio/match）。
  Future<Map<String, dynamic>> audioMatch(List<int> pcm) async {
    final raw = await _client.post(
      '/audio/match',
      query: {'pcm': base64Encode(pcm)},
    );
    return _asRawMap(raw);
  }

  /// KTV 总数（`GET /audio/ktv/total`）。
  Future<Map<String, dynamic>> audioKtvTotal({
    int songId = 0,
    String? songHash,
    String? singerName,
  }) async {
    final raw = await _client.get('/audio/ktv/total', {
      'songId': songId,
      if (songHash != null && songHash.isNotEmpty) 'songHash': songHash,
      if (singerName != null && singerName.isNotEmpty)
        'singerName': singerName,
    });
    return _asRawMap(raw);
  }

  /// 歌曲榜单信息（`GET /song/ranking`）。
  Future<Map<String, dynamic>> songRanking(String albumAudioId) async {
    final raw = await _client.get('/song/ranking', {
      'album_audio_id': albumAudioId,
    });
    return _asRawMap(raw);
  }

  /// 歌曲榜单筛选（`GET /song/ranking/filter`）。
  Future<Map<String, dynamic>> songRankingFilter(
    String albumAudioId, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/song/ranking/filter', {
      'album_audio_id': albumAudioId,
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// KMR 音频 MV（`GET /kmr/audio/mv`）。
  Future<Map<String, dynamic>> kmrAudioMv(
    String albumAudioIds, {
    String? fields,
  }) async {
    final raw = await _client.get('/kmr/audio/mv', {
      'album_audio_id': albumAudioIds,
      if (fields != null && fields.isNotEmpty) 'fields': fields,
    });
    return _asRawMap(raw);
  }

  /// KMR 音频（`GET /kmr/audio`）。
  Future<Map<String, dynamic>> kmrAudio(
    String albumAudioIds, {
    String? fields,
  }) async {
    final raw = await _client.get('/kmr/audio', {
      'album_audio_id': albumAudioIds,
      if (fields != null && fields.isNotEmpty) 'fields': fields,
    });
    return _asRawMap(raw);
  }

  /// 权限精简信息（`GET /privilege/lite`）。
  Future<Map<String, dynamic>> privilegeLite(
    String hash, {
    String? albumIds,
  }) async {
    final raw = await _client.get('/privilege/lite', {
      'hash': hash,
      if (albumIds != null && albumIds.isNotEmpty) 'album_id': albumIds,
    });
    return _asRawMap(raw);
  }

  /// 歌曲图片（`GET /images`）。
  Future<Map<String, dynamic>> songImages(
    String hash, {
    String? albumIds,
    String? albumAudioIds,
    int count = 5,
  }) async {
    final raw = await _client.get('/images', {
      'hash': hash,
      if (albumIds != null && albumIds.isNotEmpty) 'album_id': albumIds,
      if (albumAudioIds != null && albumAudioIds.isNotEmpty)
        'album_audio_id': albumAudioIds,
      'count': count,
    });
    return _asRawMap(raw);
  }

  /// 音频图片（`GET /images/audio`）。
  Future<Map<String, dynamic>> audioImages(
    String hash, {
    String? audioIds,
    String? albumAudioIds,
    String? fileNames,
    int count = 5,
  }) async {
    final raw = await _client.get('/images/audio', {
      'hash': hash,
      if (audioIds != null && audioIds.isNotEmpty) 'audio_id': audioIds,
      if (albumAudioIds != null && albumAudioIds.isNotEmpty)
        'album_audio_id': albumAudioIds,
      if (fileNames != null && fileNames.isNotEmpty) 'filename': fileNames,
      'count': count,
    });
    return _asRawMap(raw);
  }

  /// 新版播放地址（`GET /song/url/new`）。
  Future<Map<String, dynamic>> songUrlNew(
    String hash, {
    String? albumAudioId,
    bool freePart = false,
  }) async {
    final raw = await _client.get('/song/url/new', {
      'hash': hash,
      if (albumAudioId != null && albumAudioId.isNotEmpty)
        'album_audio_id': albumAudioId,
      'free_part': freePart,
    });
    return _asRawMap(raw);
  }
}
