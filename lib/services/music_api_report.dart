part of 'music_api.dart';

/// 概念版（youth）播放历史、听歌排行与 CSCC 听歌事件上报。
mixin _MusicApiReport on _MusicApiBase {
  /// 获取概念版播放历史（游标分页）；保留原始信封校验业务失败，失败抛
  /// [ApiException]（避免失败信封被静默解析成空页）。
  Future<CloudPlayHistoryPage> youthPlayHistory({
    String? bp,
    int deviceType = 1,
  }) async {
    final raw = await _client.getEnvelope('/youth/playhistory', {
      'type': deviceType,
      if (bp != null && bp.isNotEmpty) 'bp': bp,
    });
    _ensureWriteSuccess(raw, '获取云端播放历史');
    return CloudPlayHistoryPage.fromJson(asMap(raw));
  }

  /// 上报概念版播放历史（新增或删除记录）。
  Future<YouthPlayHistoryUploadResult> uploadYouthPlayHistory({
    required String mixSongId,
    int? operatedAt,
    int playCount = 1,
    int operation = 1,
  }) async {
    final raw = await _client.post(
      '/youth/playhistory/upload',
      query: {
        'mxid': mixSongId,
        'ot': ?operatedAt,
        'pc': playCount,
        'op': operation,
      },
    );
    return YouthPlayHistoryUploadResult.fromJson(asMap(raw));
  }

  /// 删除概念版播放历史记录（operation=0 墓碑记录）。
  Future<YouthPlayHistoryUploadResult> removeYouthPlayHistory(
    String mixSongId, {
    int? operatedAt,
  }) {
    return uploadYouthPlayHistory(
      mixSongId: mixSongId,
      operatedAt: operatedAt,
      operation: 0,
    );
  }

  /// 获取概念版听歌排行。
  Future<Map<String, dynamic>> youthListenRank({int type = 0}) async {
    final raw = await _client.get('/youth/listen/rank', {'type': type});
    return _asRawMap(raw);
  }

  /// 获取概念版听歌排行总数。
  Future<Map<String, dynamic>> youthListenRankTotal() async {
    final raw = await _client.get('/youth/listen/rank/total');
    return _asRawMap(raw);
  }

  /// 上报 CSCC 听歌事件；[event] 仅允许 `start`（开始播放）或 `end`（结束播放）。
  Future<CsccListenReportResult> reportListenEvent({
    required String event,
    required String mixSongId,
    int? durationMs,
    String? state,
  }) async {
    if (event != 'start' && event != 'end') {
      throw ArgumentError.value(event, 'event', '仅支持 start 或 end');
    }
    final raw = await _client.post(
      '/user/listen/report',
      query: {
        'event': event,
        'mixsongid': mixSongId,
        'duration': ?durationMs,
        if (state != null && state.isNotEmpty) 'state': state,
      },
    );
    return CsccListenReportResult.fromJson(asMap(raw));
  }

  /// 上报普通播放历史；保留原始信封（不解包 data）校验失败信封，失败抛
  /// [ApiException]。
  Future<void> uploadPlayHistory(
    String mixSongId, {
    int? timestamp,
    int playCount = 1,
  }) async {
    final raw = await _client.postEnvelope(
      '/playhistory/upload',
      query: {'mxid': mixSongId, 'time': ?timestamp, 'pc': playCount},
    );
    _ensureWriteSuccess(raw, '上传播放历史');
  }

  /// 普通用户播放历史（游标分页，`GET /user/history`）。
  Future<Map<String, dynamic>> userPlayHistory({String? bp}) async {
    final raw = await _client.get('/user/history', {
      if (bp != null && bp.isNotEmpty) 'bp': bp,
    });
    return _asRawMap(raw);
  }

  /// 普通用户听歌排行（`GET /user/listen`）。
  Future<Map<String, dynamic>> userListenRank({int type = 0}) async {
    final raw = await _client.get('/user/listen', {'type': type});
    return _asRawMap(raw);
  }

  /// 关注歌手的新歌消息（`GET /user/follow/message`）。
  Future<Map<String, dynamic>> userFollowMessage(
    String artistId, {
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/user/follow/message', {
      'artistId': artistId,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// 用户收藏的视频（`GET /user/video/collect`）。
  Future<Map<String, dynamic>> userVideoCollect({
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/user/video/collect', {
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// 用户点赞的视频（`GET /user/video/love`）。
  Future<Map<String, dynamic>> userVideoLove({int pageSize = 30}) async {
    final raw = await _client.get('/user/video/love', {'pagesize': pageSize});
    return _asRawMap(raw);
  }

  /// 收藏数量（`GET /favorite/count`）。
  Future<Map<String, dynamic>> favoriteCount({String mixSongIds = ''}) async {
    final raw = await _client.get('/favorite/count', {
      'mixsongids': mixSongIds,
    });
    return _asRawMap(raw);
  }

  /// 最近播放歌曲（`POST /lastest/songs/listen`）。
  Future<Map<String, dynamic>> latestSongsListen({int pageSize = 30}) async {
    final raw = await _client.post(
      '/lastest/songs/listen',
      query: {'pagesize': pageSize},
    );
    return _asRawMap(raw);
  }
}
