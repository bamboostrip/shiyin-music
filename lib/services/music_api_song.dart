part of 'music_api.dart';

/// 歌曲播放地址 / 高潮片段 / 云盘 / 评论。
mixin _MusicApiSong on _MusicApiBase {
  Future<MusicCommentResponse> musicComments(
    String mixsongid, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final json = asMap(
      await _client.get('/comment/music', {
        'mixsongid': mixsongid,
        'page': page,
        'pagesize': pageSize,
      }),
    );
    final response = MusicCommentResponse.fromJson(json);
    // Rust 层失败时仍回传原始信封（status/error_code/msg）。list 为空
    // 且 status 非成功时必须抛错，否则 UI 会误显示「还没有人评论」。
    final status = response.status ?? asInt(json['status']);
    final errorCode = response.errorCode ?? asInt(json['error_code']);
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

  /// 发表歌曲评论（issue #47）。
  ///
  /// [childrenid] 取自评论列表响应的 `childrenid`（缺省时由 Rust 侧按
  /// mixsongid 反查）；上游用 status/error_code 表达成功与否，这里统一转成
  /// [ApiException]，调用方只管 Toast。
  Future<void> sendMusicComment({
    required String mixsongid,
    required String content,
    String? childrenid,
    String? songName,
  }) async {
    final json = asMap(
      await _client.post(
        '/comment/music/send',
        body: {
          'mixsongid': mixsongid,
          'content': content,
          if (childrenid != null && childrenid.isNotEmpty)
            'childrenid': childrenid,
          if (songName != null && songName.isNotEmpty) 'name': songName,
        },
      ),
    );
    final status = asInt(json['status']);
    final errorCode = asInt(json['error_code']) ?? asInt(json['err_code']);
    final ok =
        (status == null || status == 1 || status == 200) &&
        (errorCode == null || errorCode == 0);
    if (!ok) {
      // 上游同一响应里 `msg` 可能是「发送成功」这类泛化文案，具体原因在
      // `message`（如「歌曲不存在」），优先展示后者。
      throw ApiException(
        asString(json['message']) ?? asString(json['msg']) ?? '评论发送失败',
        statusCode: errorCode,
      );
    }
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
    // unwrap 成 data 本身）。业务错误不能当成「空地址」——以前会一路落到
    // NoPlayableSourceException，被播放器按确定性下架一次即跳；限流/会话
    // 失效/200 错误体时会连续误跳。这里统一转成可重试的 ApiException。
    if (raw == null) {
      throw ApiException('播放地址响应为空，请稍后重试');
    }
    final json = asMap(raw);
    if (json.isEmpty) {
      throw ApiException('播放地址响应异常，请稍后重试');
    }
    final status = asInt(json['status']);
    final errorCode = asInt(json['error_code']);
    final ok =
        (status == null || status == 1 || status == 200) &&
        (errorCode == null || errorCode == 0);
    final playUrl = PlayUrl.fromJson(json);
    if (!ok) {
      if (playUrl.requiresVip) throw const VipRequiredException();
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
