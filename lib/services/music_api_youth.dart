part of 'music_api.dart';

/// 概念版（youth）频道 / 动态 / 收听上报 / 会员。
mixin _MusicApiYouth on _MusicApiBase {
  /// 概念版频道列表（`GET /youth/channel/all`）。
  Future<Map<String, dynamic>> youthChannelAll({
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/youth/channel/all', {
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// 概念版频道推荐（`GET /youth/channel/amway`）。
  Future<Map<String, dynamic>> youthChannelAmway(
    String globalCollectionId,
  ) async {
    final raw = await _client.get('/youth/channel/amway', {
      'global_collection_id': globalCollectionId,
    });
    return _asRawMap(raw);
  }

  /// 概念版频道详情（`POST /youth/channel/detail`）。
  Future<Map<String, dynamic>> youthChannelDetail(
    String globalCollectionIds,
  ) async {
    final raw = await _client.post(
      '/youth/channel/detail',
      query: {'global_collection_id': globalCollectionIds},
    );
    return _asRawMap(raw);
  }

  /// 相似频道（`POST /youth/channel/similar`）。
  Future<Map<String, dynamic>> youthChannelSimilar(String channelId) async {
    final raw = await _client.post(
      '/youth/channel/similar',
      query: {'channel_id': channelId},
    );
    return _asRawMap(raw);
  }

  /// 概念版频道歌曲（`GET /youth/channel/song`）。
  Future<Map<String, dynamic>> youthChannelSongs(
    String globalCollectionId, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/youth/channel/song', {
      'global_collection_id': globalCollectionId,
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// 概念版频道歌曲详情（`GET /youth/channel/song/detail`）。
  Future<Map<String, dynamic>> youthChannelSongDetail(
    String globalCollectionId,
    String fileid,
  ) async {
    final raw = await _client.get('/youth/channel/song/detail', {
      'global_collection_id': globalCollectionId,
      'fileid': fileid,
    });
    return _asRawMap(raw);
  }

  /// 订阅 / 取消订阅概念版频道（`POST /youth/channel/sub`）。
  ///
  /// [t] 为 1 表示订阅（默认），0 表示取消订阅；失败信封抛 [ApiException]。
  Future<Map<String, dynamic>> youthChannelSub(
    String globalCollectionId, {
    int t = 1,
  }) async {
    final raw = await _client.postEnvelope(
      '/youth/channel/sub',
      query: {'global_collection_id': globalCollectionId, 't': t},
    );
    _ensureWriteSuccess(raw, t == 0 ? '取消订阅频道' : '订阅频道');
    return _asRawMap(raw);
  }

  /// 概念版动态（`GET /youth/dynamic`）。
  Future<Map<String, dynamic>> youthDynamic() async {
    final raw = await _client.get('/youth/dynamic');
    return _asRawMap(raw);
  }

  /// 概念版最近动态（`GET /youth/dynamic/recent`）。
  Future<Map<String, dynamic>> youthDynamicRecent() async {
    final raw = await _client.get('/youth/dynamic/recent');
    return _asRawMap(raw);
  }

  /// 上报概念版收听歌曲（`POST /youth/listen/song`）。
  ///
  /// [mixSongId] 默认 666075191（与 .NET 控制器及 engine 缺省一致）；
  /// 失败信封抛 [ApiException]。
  Future<Map<String, dynamic>> youthListenSong({
    int mixSongId = 666075191,
  }) async {
    final raw = await _client.postEnvelope(
      '/youth/listen/song',
      query: {'mixsongid': mixSongId},
    );
    _ensureWriteSuccess(raw, '上报收听歌曲');
    return _asRawMap(raw);
  }

  /// 概念版联合会员（`GET /youth/union/vip`）。
  Future<Map<String, dynamic>> youthUnionVip() async {
    final raw = await _client.get('/youth/union/vip');
    return _asRawMap(raw);
  }

  /// 概念版用户歌曲（`GET /youth/user/song`）。
  Future<Map<String, dynamic>> youthUserSongs({
    String? userId,
    int page = 1,
    int pageSize = 30,
    int listType = 0,
  }) async {
    final raw = await _client.get('/youth/user/song', {
      if (userId != null && userId.isNotEmpty) 'userid': userId,
      'page': page,
      'pagesize': pageSize,
      'type': listType,
    });
    return _asRawMap(raw);
  }

  /// 上报概念版会员广告播放（`POST /youth/vip`）；失败信封抛 [ApiException]。
  Future<Map<String, dynamic>> youthVip() async {
    final raw = await _client.postEnvelope('/youth/vip');
    _ensureWriteSuccess(raw, '上报会员广告播放');
    return _asRawMap(raw);
  }
}
