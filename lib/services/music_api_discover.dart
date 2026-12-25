part of 'music_api.dart';

/// 发现页：新碟 / AI 推荐 / 乐库 / 电台 / 每日历史与好友。
mixin _MusicApiDiscover on _MusicApiBase {
  /// 新碟上架（`GET /top/album`）。
  Future<Map<String, dynamic>> topAlbums({
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/top/album', {
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// AI 推荐（`GET /ai/recommend`）。
  Future<Map<String, dynamic>> aiRecommend({String albumAudioIds = ''}) async {
    final raw = await _client.get('/ai/recommend', {
      'album_audio_ids': albumAudioIds,
    });
    return _asRawMap(raw);
  }

  /// 每日风格推荐（`GET /everyday/style/recommend`）。
  Future<Map<String, dynamic>> everydayStyleRecommend() async {
    final raw = await _client.get('/everyday/style/recommend');
    return _asRawMap(raw);
  }

  /// 乐库首页（`GET /yueku`）。
  Future<Map<String, dynamic>> yueku() async {
    final raw = await _client.get('/yueku');
    return _asRawMap(raw);
  }

  /// 乐库 Banner（`GET /yueku/banner`）。
  Future<Map<String, dynamic>> yuekuBanner() async {
    final raw = await _client.get('/yueku/banner');
    return _asRawMap(raw);
  }

  /// 乐库 FM（`GET /yueku/fm`）。
  Future<Map<String, dynamic>> yuekuFm() async {
    final raw = await _client.get('/yueku/fm');
    return _asRawMap(raw);
  }

  /// 概念版推荐卡（`GET /top/card/youth`）；[cardId] 默认 3005。
  Future<Map<String, dynamic>> topCardYouth({
    int cardId = 3005,
    int pageSize = 30,
    String? tagId,
  }) async {
    final raw = await _client.get('/top/card/youth', {
      'card_id': cardId,
      'pagesize': pageSize,
      if (tagId != null && tagId.isNotEmpty) 'tagid': tagId,
    });
    return _asRawMap(raw);
  }

  /// IP 榜（`GET /top/ip`）。
  Future<Map<String, dynamic>> topIp() async {
    final raw = await _client.get('/top/ip');
    return _asRawMap(raw);
  }

  /// PC 电台（`GET /pc/diantai`）。
  Future<Map<String, dynamic>> pcDiantai() async {
    final raw = await _client.get('/pc/diantai');
    return _asRawMap(raw);
  }

  /// 刷歌池（`GET /brush`）。
  Future<Map<String, dynamic>> brush({
    int songPoolId = 0,
    String mode = 'normal',
  }) async {
    final raw = await _client.get('/brush', {
      'song_pool_id': songPoolId,
      'mode': mode,
    });
    return _asRawMap(raw);
  }

  /// 每日历史（`POST /everyday/history`）。
  Future<Map<String, dynamic>> everydayHistory({
    String mode = 'list',
    String platform = 'ios',
    String? historyName,
    String? date,
  }) async {
    final raw = await _client.post(
      '/everyday/history',
      query: {
        'mode': mode,
        'platform': platform,
        if (historyName != null && historyName.isNotEmpty)
          'history_name': historyName,
        if (date != null && date.isNotEmpty) 'date': date,
      },
    );
    return _asRawMap(raw);
  }

  /// 每日好友（`POST /everyday/friend`）。
  Future<Map<String, dynamic>> everydayFriend() async {
    final raw = await _client.post('/everyday/friend');
    return _asRawMap(raw);
  }
}
