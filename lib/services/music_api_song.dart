part of 'music_api.dart';

/// 歌曲播放地址 / 高潮片段 / 云盘 / 评论。
mixin _MusicApiSong on _MusicApiBase {
  Future<MusicCommentResponse> musicComments(
    String mixsongid, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/comment/music', {
      'mixsongid': mixsongid,
      'page': page,
      'pagesize': pageSize,
    });
    return _parseCommentResponse(raw);
  }

  /// 歌曲评论主接口（含分类、热词等附加信息），返回原始响应。
  Future<Map<String, dynamic>> musicMainComments(
    String mixsongid, {
    String? hash,
    int page = 1,
    int pageSize = 20,
  }) async {
    final raw = await _client.get('/comment/music/main', {
      'mixsongid': mixsongid,
      'page': page,
      'pagesize': pageSize,
      'show_classify': 1,
      'show_hotword_list': 1,
      if (hash != null && hash.isNotEmpty) 'hash': hash,
    });
    return _asRawMap(raw);
  }

  /// 歌曲最热评论。
  Future<MusicCommentResponse> musicTopLikedComments(
    String mixsongid, {
    String? hash,
    String? childrenId,
    int page = 1,
    int pageSize = 20,
  }) async {
    final raw = await _client.get('/comment/music/topliked', {
      'mixsongid': mixsongid,
      'page': page,
      'pagesize': pageSize,
      if (hash != null && hash.isNotEmpty) 'hash': hash,
      if (childrenId != null && childrenId.trim().isNotEmpty)
        'childrenid': childrenId.trim(),
    });
    return _parseCommentResponse(raw);
  }

  /// 歌曲最新评论。
  Future<MusicCommentResponse> musicNewestComments(
    String mixsongid, {
    String? hash,
    String? childrenId,
    int page = 1,
    int pageSize = 20,
  }) async {
    final raw = await _client.get('/comment/music/newest', {
      'mixsongid': mixsongid,
      'page': page,
      'pagesize': pageSize,
      if (hash != null && hash.isNotEmpty) 'hash': hash,
      if (childrenId != null && childrenId.trim().isNotEmpty)
        'childrenid': childrenId.trim(),
    });
    return _parseCommentResponse(raw);
  }

  /// 发送歌曲评论。
  Future<void> sendMusicComment({
    required String mixsongid,
    required String content,
    String? name,
  }) async {
    final trimmedName = name?.trim();
    final raw = await _client.postEnvelope(
      '/comment/music/send',
      query: {
        'mixsongid': mixsongid,
        'content': content,
        if (trimmedName != null && trimmedName.isNotEmpty) 'name': trimmedName,
      },
    );
    _ensureWriteSuccess(raw, '发送评论');
  }

  /// 回复歌曲评论。
  Future<void> replyMusicComment({
    required String mixsongid,
    required String tid,
    required String content,
    String? pid,
    String? replyUserName,
    String? replyContent,
    String? name,
  }) async {
    final trimmedName = name?.trim();
    final raw = await _client.postEnvelope(
      '/comment/reply',
      query: {
        'mixsongid': mixsongid,
        'tid': tid,
        'content': content,
        if (pid != null && pid.trim().isNotEmpty) 'pid': pid,
        if (replyUserName != null && replyUserName.trim().isNotEmpty)
          'reply_user_name': replyUserName,
        if (replyContent != null && replyContent.trim().isNotEmpty)
          'reply_content': replyContent,
        if (trimmedName != null && trimmedName.isNotEmpty) 'name': trimmedName,
      },
    );
    _ensureWriteSuccess(raw, '回复评论');
  }

  /// 删除歌曲评论。
  Future<void> deleteMusicComment({
    required String mixsongid,
    required String commentId,
    String? tid,
  }) async {
    final raw = await _client.postEnvelope(
      '/comment/delete',
      query: {
        'mixsongid': mixsongid,
        'cid': commentId,
        if (tid != null && tid.trim().isNotEmpty) 'tid': tid,
      },
    );
    _ensureWriteSuccess(raw, '删除评论');
  }

  /// 歌单评论（`GET /comment/playlist`）。
  Future<Map<String, dynamic>> playlistComments(
    String id, {
    int page = 1,
    int pageSize = 30,
    int showClassify = 1,
    int showHotwordList = 1,
  }) async {
    final raw = await _client.get('/comment/playlist', {
      'id': id,
      'page': page,
      'pagesize': pageSize,
      'show_classify': showClassify,
      'show_hotword_list': showHotwordList,
    });
    return _asRawMap(raw);
  }

  /// 专辑评论（`GET /comment/album`）。
  Future<Map<String, dynamic>> albumComments(
    String id, {
    int page = 1,
    int pageSize = 30,
    int showClassify = 1,
    int showHotwordList = 1,
  }) async {
    final raw = await _client.get('/comment/album', {
      'id': id,
      'page': page,
      'pagesize': pageSize,
      'show_classify': showClassify,
      'show_hotword_list': showHotwordList,
    });
    return _asRawMap(raw);
  }

  /// 评论数量（`GET /comment/count`）。
  Future<Map<String, dynamic>> commentCount({
    String? hash,
    String? specialId,
  }) async {
    final raw = await _client.get('/comment/count', {
      if (hash != null && hash.isNotEmpty) 'hash': hash,
      if (specialId != null && specialId.isNotEmpty) 'special_id': specialId,
    });
    return _asRawMap(raw);
  }

  /// 楼层评论（`GET /comment/floor`）。
  Future<Map<String, dynamic>> commentFloor(
    String tid, {
    String? specialId,
    String? mixsongid,
    String resourceType = 'song',
    int page = 1,
    int pageSize = 30,
    int showClassify = 1,
    int showHotwordList = 1,
    String? code,
  }) async {
    final raw = await _client.get('/comment/floor', {
      if (specialId != null && specialId.isNotEmpty) 'special_id': specialId,
      'tid': tid,
      if (mixsongid != null && mixsongid.isNotEmpty) 'mixsongid': mixsongid,
      'resource_type': resourceType,
      'page': page,
      'pagesize': pageSize,
      'show_classify': showClassify,
      'show_hotword_list': showHotwordList,
      if (code != null && code.isNotEmpty) 'code': code,
    });
    return _asRawMap(raw);
  }

  /// 歌曲评论分类（`GET /comment/music/classify`）。
  Future<Map<String, dynamic>> musicCommentClassify(
    String mixsongid, {
    String? typeId,
    int page = 1,
    int pageSize = 30,
    int sort = 1,
  }) async {
    final raw = await _client.get('/comment/music/classify', {
      'mixsongid': mixsongid,
      if (typeId != null && typeId.isNotEmpty) 'type_id': typeId,
      'page': page,
      'pagesize': pageSize,
      'sort': sort,
    });
    return _asRawMap(raw);
  }

  /// 歌曲评论热词（`GET /comment/music/hotword`）。
  Future<Map<String, dynamic>> musicCommentHotword(
    String mixsongid, {
    String? hotWord,
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/comment/music/hotword', {
      'mixsongid': mixsongid,
      if (hotWord != null && hotWord.isNotEmpty) 'hot_word': hotWord,
      'page': page,
      'pagesize': pageSize,
    });
    return _asRawMap(raw);
  }

  /// 评论响应统一校验：保留既有 [musicComments] 行为（失败且无评论列表时
  /// 抛 [ApiException]，有列表数据仍返回解析结果）。
  MusicCommentResponse _parseCommentResponse(dynamic raw) {
    final json = asMap(raw);
    final response = MusicCommentResponse.fromJson(json);
    // Rust 层失败时仍回传原始信封（status/error_code/msg）。list 为空
    // 且 status 非成功时必须抛错，否则 UI 会误显示「还没有人评论」。
    final status = response.status ?? asInt(json['status']);
    final errorCode = response.errorCode ?? asInt(_rawErrorCode(json));
    final ok =
        (status == null || status == 1 || status == 200) &&
        (errorCode == null || errorCode == 0);
    if (!ok && (response.list == null || response.list!.isEmpty)) {
      throw ApiException(
        response.message ?? response.msg ?? '评论服务暂不可用',
        statusCode: errorCode,
      );
    }
    return response;
  }

  /// 获取歌曲高潮片段时间信息，无高潮时返回 null。
  Future<SongClimax?> songClimax(String hash) async {
    final raw = await _client.get('/song/climax', {'hash': hash});
    final json = asMap(raw);
    final items = raw is List ? raw : asList(json['data']);
    for (final item in items.whereType<Map<String, dynamic>>()) {
      final climax = SongClimax.fromJson(item);
      if (climax.isValid) return climax;
    }
    return null;
  }

  /// [hashOnly] 为 true 时只按 hash 取地址（不传专辑/音频 id）。
  ///
  /// 私人 FM（酷狗官方猜你喜欢）下发的歌曲没有稳定可用的专辑/音频 id，
  /// 带上它们反而会让服务端查不到音源；该场景下的播放链路统一走 hash。
  Future<PlayUrl> songUrl(
    Song song, {
    AudioQuality quality = AudioQuality.standard,
    bool hashOnly = false,
  }) async {
    // album_audio_id 必须是数字 ID：历史数据/部分入口可能把 hash 塞进来，
    // 传给 /v5/url 会让 CDN 令牌（mx）错误（上游 165eb46）。album_id 为空
    // 时不下发，交给引擎的默认值 0。
    final albumAudioId = song.albumAudioId;
    final numericAlbumAudioId =
        albumAudioId != null && RegExp(r'^\d+$').hasMatch(albumAudioId)
        ? albumAudioId
        : null;
    final albumId = song.albumId;
    final raw = await _client.get('/song/url', {
      'hash': song.hash,
      'quality': quality.apiValue,
      if (!hashOnly) ...{
        if (albumId != null && albumId.isNotEmpty) 'album_id': albumId,
        'album_audio_id': ?numericAlbumAudioId,
      },
      'free_part': false,
    });
    // Rust 层失败时会回传原始信封（status/error_code/msg；成功时通常已被
    // unwrap 成 data 本身）。业务错误不能当成「空地址」；限流/会话失效
    // 仍转成可重试的 ApiException，避免连续误跳。
    if (raw == null) {
      throw ApiException('播放地址响应为空，请稍后重试');
    }
    final json = asMap(raw);
    if (json.isEmpty) {
      throw ApiException('播放地址响应异常，请稍后重试');
    }
    final status = asInt(json['status']);
    // 错误码字段存在多个别名，且缺省/空白/数值 0 都表示「没有错误码」；
    // 只要任一别名非零或无法解析就保守按可重试错误处理，不能只读首个
    // 非空字段而漏掉同时存在的其他错误码，误判为确定性无音源。
    var hasNonZeroErrorCode = false;
    for (final key in const [
      'err_code',
      'error_code',
      'errcode',
      'errorCode',
      'errCode',
    ]) {
      final raw = json[key];
      if (raw == null) continue;
      final text = raw.toString().trim();
      if (text.isEmpty) continue;
      final asInteger = int.tryParse(text);
      final isZero =
          asInteger == 0 || (asInteger == null && double.tryParse(text) == 0);
      if (!isZero) {
        hasNonZeroErrorCode = true;
        break;
      }
    }
    final ok =
        (status == null || status == 1 || status == 200) &&
        !hasNonZeroErrorCode;
    final playUrl = PlayUrl.fromJson(json);
    if (!ok) {
      if (playUrl.requiresVip) throw const VipRequiredException();
      // 酷狗 /song/url 对部分受版权/播放策略限制的曲目返回
      // `{"status":3,"priv_status":0}`，不带 error_code，也没有 url。
      // 这是「当前客户端请求未被放行」的确定性结果，不是网络抖动：
      // 若当成普通 ApiException，会走 2s 重试并按连续 3 次失败才跳；
      // 正常歌单里夹一首时 streak 永远到不了阈值（issue #57）。
      // 带非零/非法错误码的失败仍保留可重试分类（如限流/会话/上游故障）。
      // priv_status=10（需购买专辑）的 status=3 组合尚未实测确认，这里不扩大
      // 免重试范围，只处理已复现的「无错误码、无权限标记、无地址」形态。
      if (status == 3 &&
          !hasNonZeroErrorCode &&
          playUrl.url.isEmpty &&
          playUrl.privStatus == 0) {
        throw const NoPlayableSourceException('这首歌当前不可播放');
      }
      throw ApiException(
        asString(json['msg']) ?? asString(json['message']) ?? '播放地址获取失败',
      );
    }
    if (playUrl.url.isEmpty && playUrl.requiresVip) {
      throw const VipRequiredException();
    }
    return playUrl;
  }

  /// 获取云盘歌曲列表（分页）。
  Future<CloudDriveResult> cloudDrive({int page = 1, int pageSize = 30}) async {
    final json = asMap(
      await _client.get('/user/cloud', {'page': page, 'pagesize': pageSize}),
    );
    final info = CloudDriveInfo.fromJson(json);
    final songs = asList(json['list'])
        .whereType<Map<String, dynamic>>()
        .map(CloudDriveSongMeta.fromJson)
        .where((item) => item.song.hash.isNotEmpty)
        .map((item) => item.song)
        .toList();
    return CloudDriveResult(info: info, songs: songs);
  }

  /// 获取云盘歌曲的播放地址。
  Future<PlayUrl> cloudSongUrl(Song song) async {
    final json = asMap(
      await _client.get('/user/cloud/url', {
        'hash': song.hash,
        'album_audio_id': song.albumAudioId,
        'audio_id': song.albumAudioId,
        'name': song.title,
      }),
    );
    final url = asString(json['url']) ?? '';
    final hash = asString(json['hash']) ?? song.hash;
    return PlayUrl(url: url, hash: hash);
  }
}
