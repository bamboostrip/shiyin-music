part of 'music_api.dart';

/// 媒体目录：视频 / 长音频 / IP / 场景 / 主题。
mixin _MusicApiMedia on _MusicApiBase {
  /// 视频详情（`GET /video/detail`）。
  Future<Map<String, dynamic>> videoDetail(String id) async {
    final raw = await _client.get('/video/detail', {'id': id});
    return _asRawMap(raw);
  }

  /// 视频播放地址（`GET /video/url`）。
  Future<Map<String, dynamic>> videoUrl(String hash) async {
    final raw = await _client.get('/video/url', {'hash': hash});
    return _asRawMap(raw);
  }

  // ----- 长音频 -----

  /// 长音频专辑详情（`GET /longaudio/album/detail`）。
  Future<Map<String, dynamic>> longAudioAlbumDetail(String albumId) async {
    final raw = await _client.get('/longaudio/album/detail', {
      'album_id': albumId,
    });
    return _asRawMap(raw);
  }

  /// 长音频专辑曲目（`GET /longaudio/album/audios`）。
  Future<Map<String, dynamic>> longAudioAlbumAudios(
    String albumId, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/longaudio/album/audios', {
      'album_id': albumId,
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// 长音频每日推荐（`GET /longaudio/daily/recommend`）。
  Future<Map<String, dynamic>> longAudioDailyRecommend({
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/longaudio/daily/recommend', {
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// 长音频排行榜推荐（`GET /longaudio/rank/recommend`）。
  Future<Map<String, dynamic>> longAudioRankRecommend() async {
    final raw = await _client.get('/longaudio/rank/recommend');
    return _asRawMap(raw);
  }

  /// 长音频会员推荐（`GET /longaudio/vip/recommend`）。
  Future<Map<String, dynamic>> longAudioVipRecommend() async {
    final raw = await _client.get('/longaudio/vip/recommend');
    return _asRawMap(raw);
  }

  /// 长音频每周推荐（`GET /longaudio/week/recommend`）。
  Future<Map<String, dynamic>> longAudioWeekRecommend() async {
    final raw = await _client.get('/longaudio/week/recommend');
    return _asRawMap(raw);
  }

  // ----- IP -----

  /// IP 资源列表（`GET /ip`）。
  Future<Map<String, dynamic>> ipResources(
    String id, {
    String type = 'audios',
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/ip', {
      'id': id,
      'type': type,
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// IP 详情（`GET /ip/detail`）。
  Future<Map<String, dynamic>> ipDetail(String id) async {
    final raw = await _client.get('/ip/detail', {'id': id});
    return _asRawMap(raw);
  }

  /// IP 歌单（`GET /ip/playlist`）。
  Future<Map<String, dynamic>> ipPlaylist(
    String id, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/ip/playlist', {
      'id': id,
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// IP 专区（`GET /ip/zone`）。
  Future<Map<String, dynamic>> ipZone() async {
    final raw = await _client.get('/ip/zone');
    return _asRawMap(raw);
  }

  /// IP 专区首页（`GET /ip/zone/home`）。
  Future<Map<String, dynamic>> ipZoneHome(String id) async {
    final raw = await _client.get('/ip/zone/home', {'id': id});
    return _asRawMap(raw);
  }

  // ----- 场景 -----

  /// 场景列表（`GET /scene/lists`）。
  Future<Map<String, dynamic>> sceneLists() async {
    final raw = await _client.get('/scene/lists');
    return _asRawMap(raw);
  }

  /// 场景音频列表（`GET /scene/audio/list`）。
  Future<Map<String, dynamic>> sceneAudioList(
    String sceneId, {
    String? moduleId,
    String? tag,
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/scene/audio/list', {
      'id': sceneId,
      if (moduleId != null && moduleId.isNotEmpty) 'module_id': moduleId,
      if (tag != null && tag.isNotEmpty) 'tag': tag,
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// 场景合集列表（`GET /scene/collection/list`）。
  Future<Map<String, dynamic>> sceneCollectionList({
    String? tagId,
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/scene/collection/list', {
      if (tagId != null && tagId.isNotEmpty) 'tag_id': tagId,
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// 场景列表 v2（`GET /scene/lists/v2`）；[sort] 默认 `rec`。
  Future<Map<String, dynamic>> sceneListsV2(
    String sceneId, {
    int page = 1,
    int pageSize = 30,
    String sort = 'rec',
  }) async {
    final raw = await _client.get('/scene/lists/v2', {
      'id': sceneId,
      'page': page,
      'pagesize': pageSize,
      'sort': sort,
    });
    return _asRawMap(raw);
  }

  /// 场景模块（`GET /scene/module`）。
  Future<Map<String, dynamic>> sceneModule(String sceneId) async {
    final raw = await _client.get('/scene/module', {'id': sceneId});
    return _asRawMap(raw);
  }

  /// 场景模块信息（`GET /scene/module/info`）。
  Future<Map<String, dynamic>> sceneModuleInfo(
    String sceneId,
    String moduleId,
  ) async {
    final raw = await _client.get('/scene/module/info', {
      'id': sceneId,
      'module_id': moduleId,
    });
    return _asRawMap(raw);
  }

  /// 场景音乐（`GET /scene/music`）。
  Future<Map<String, dynamic>> sceneMusic(
    String sceneId, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/scene/music', {
      'id': sceneId,
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// 场景视频列表（`GET /scene/video/list`）。
  Future<Map<String, dynamic>> sceneVideoList({
    String? tagId,
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/scene/video/list', {
      if (tagId != null && tagId.isNotEmpty) 'tag_id': tagId,
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  // ----- 主题 -----

  /// 主题音乐（`GET /theme/music`）。
  Future<Map<String, dynamic>> themeMusic(String ids) async {
    final raw = await _client.get('/theme/music', {'ids': ids});
    return _asRawMap(raw);
  }

  /// 主题歌单（`GET /theme/playlist`）。
  Future<Map<String, dynamic>> themePlaylists() async {
    final raw = await _client.get('/theme/playlist');
    return _asRawMap(raw);
  }

  /// 主题音乐详情（`GET /theme/music/detail`）。
  Future<Map<String, dynamic>> themeMusicDetail(String id) async {
    final raw = await _client.get('/theme/music/detail', {'id': id});
    return _asRawMap(raw);
  }

  /// 主题歌单曲目（`GET /theme/playlist/track`）。
  Future<Map<String, dynamic>> themePlaylistTrack(String themeId) async {
    final raw = await _client.get('/theme/playlist/track', {
      'theme_id': themeId,
    });
    return _asRawMap(raw);
  }
}
