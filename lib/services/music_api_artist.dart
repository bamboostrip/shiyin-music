part of 'music_api.dart';

/// 歌手与专辑。
mixin _MusicApiArtist on _MusicApiBase {
  Future<ArtistDetail> artistDetail(String id) async {
    final json = asMap(await _client.get('/artist/detail', {'id': id}));
    return ArtistDetail.fromJson(json, id: id);
  }

  /// 获取歌手专辑列表。
  ///
  /// 只需要首批数据的调用方用这个便捷版本；需要判断「是否还有下一页」
  /// 请用 [artistAlbumsPage]——它保留接口的分页元数据。
  Future<List<ArtistAlbum>> artistAlbums(
    String id, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final result = await artistAlbumsPage(id, page: page, pageSize: pageSize);
    return result.albums;
  }

  /// 获取歌手专辑分页（含权威的分页结束判定，issue #188）。
  ///
  /// 接口同时给出 `total`（专辑总数）与 `extra.page_total`（总页数）。不能
  /// 以「过滤后的条目数 == pageSize」判断分页结束：一页里混入缺少 album_id
  /// 的脏数据会让过滤后的数量变小，真实存在的下一页被提前截断。
  Future<ArtistAlbumPage> artistAlbumsPage(
    String id, {
    int page = 1,
    int pageSize = 30,
  }) async {
    // 分页元数据（total / extra.page_total）与列表同级，必须用保留外层
    // 结构的请求，否则 ApiClient 会把 data 剥离掉。
    final raw = await _client.getEnvelope('/artist/albums', {
      'id': id,
      'page': page,
      'pagesize': pageSize,
      'sort': 'new',
    });
    // 兼容三种返回形态：真实信封（data 包裹业务字段）、Rust 通道把成功
    // data 提升后的扁平结构、以及直接返回列表。
    final envelope = asMap(raw);
    final payload = envelope['data'] ?? raw;
    final json = asMap(payload);
    final items = payload is List
        ? payload
        : asList(
            json['data'] ??
                json['albums'] ??
                json['list'] ??
                _firstListValue(json),
          );
    final albums = items
        .whereType<Map<String, dynamic>>()
        .map(ArtistAlbum.fromJson)
        .where((album) => album.id.isNotEmpty)
        .toList();

    final extra = asMap(json['extra'] ?? envelope['extra']);
    final pageTotal = _positiveInt(
      extra['page_total'] ??
          extra['pageTotal'] ??
          json['page_total'] ??
          envelope['page_total'],
    );
    final total = _positiveInt(
      json['total'] ?? envelope['total'] ?? extra['total'],
    );
    final bool hasMore;
    if (pageTotal != null) {
      hasMore = page < pageTotal;
    } else if (total != null && pageSize > 0) {
      hasMore = page * pageSize < total;
    } else {
      // 元数据缺失：用过滤前的原始条目数判断「满页」，避免脏数据截断。
      hasMore = pageSize > 0 && items.length >= pageSize;
    }
    return ArtistAlbumPage(albums: albums, hasMore: hasMore, total: total);
  }

  /// 分页字段可能是数字或数字字符串；0/负数视为「未提供」。
  int? _positiveInt(Object? value) {
    final parsed = asInt(value);
    return parsed == null || parsed <= 0 ? null : parsed;
  }

  /// 专辑详情（歌曲信息页：发行时间 / 简介 / 语种）。
  ///
  /// 上游按 album_id 精确返回，无数据（空 albumId / 空结果）返回 null，
  /// 调用方直接隐藏对应行，不抛错。
  Future<ArtistAlbum?> albumDetail(String albumId) async {
    if (albumId.trim().isEmpty) return null;
    final raw = await _client.get('/album/detail', {'album_id': albumId});
    final json = asMap(raw);
    final items = raw is List
        ? raw
        : asList(
            json['data'] ?? json['albums'] ?? json['list'] ?? _firstListValue(json),
          );
    for (final item in items.whereType<Map<String, dynamic>>()) {
      final album = ArtistAlbum.fromJson(item);
      if (album.id.isNotEmpty) return album;
    }
    return null;
  }

  Future<List<Song>> artistAudios(
    String id, {
    int page = 1,
    int pageSize = 30,
    String sort = 'hot',
  }) async {
    final raw = await _client.get('/artist/audios', {
      'id': id,
      'page': page,
      'pagesize': pageSize,
      'sort': sort,
    });

    final json = asMap(raw);
    final items = raw is List
        ? raw
        : asList(
            json['data'] ??
                json['songs'] ??
                json['song'] ??
                json['list'] ??
                json['info'] ??
                _firstListValue(json),
          );
    return items
        .whereType<Map<String, dynamic>>()
        .map((item) => Song.fromArtistAudio(item, artistId: id))
        .where((song) => song.hash.isNotEmpty)
        .toList();
  }

  /// 拉取专辑全部歌曲。
  ///
  /// 上游 /v1/album_audio/lite 单页上限 50（超过返回 invalid param），
  /// 因此按页循环直至拿不满一页，保证全量加载完整。
  Future<List<Song>> albumSongs(
    String id, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final songPage = await albumSongsPageAll(
      id,
      startPage: page,
      pageSize: pageSize,
    );
    return songPage.songs;
  }

  /// 全量拉取专辑曲目，保留原始顺序与原始条数（含无 hash 的下架曲目）。
  ///
  /// 与 [albumSongs] 同一翻页策略，额外保留 [SongPage.allSongs] 与
  /// [SongPage.rawItemCount]，供歌单/专辑详情页置灰展示与对账
  /// 元信息 count 和可播放条数（issue #6）。
  Future<SongPage> albumSongsPageAll(
    String id, {
    int startPage = 1,
    int pageSize = 50,
  }) async {
    final limit = pageSize.clamp(1, 50);
    final allSongs = <Song>[];
    final playableSongs = <Song>[];
    var rawItemCount = 0;
    var currentPage = startPage;
    // 防御页数上限（与 rankAudioAll 的 maxPages 同构）：
    // 防止上游异常数据（永远满页）导致翻页死循环。
    const maxPages = 30;
    for (var fetched = 0; fetched < maxPages; fetched++) {
      final songPage = await albumSongPage(
        id,
        page: currentPage,
        pageSize: limit,
      );
      allSongs.addAll(songPage.orderedSongs);
      playableSongs.addAll(songPage.songs);
      rawItemCount += songPage.rawItemCount;
      if (songPage.rawItemCount < limit) break;
      currentPage++;
    }
    return SongPage(
      songs: playableSongs,
      rawItemCount: rawItemCount,
      allSongs: allSongs,
    );
  }

  Future<SongPage> albumSongPage(
    String id, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/album/songs', {
      'id': id,
      'page': page,
      'pagesize': pageSize,
    });
    final json = asMap(raw);
    final items = raw is List
        ? raw
        : asList(
            json['songs'] ??
                json['data'] ??
                json['info'] ??
                _firstListValue(json),
          );
    final parsed = items
        .whereType<Map<String, dynamic>>()
        .map(Song.fromAlbum)
        .toList();
    final songs = parsed.where((song) => song.hash.isNotEmpty).toList();
    return SongPage(
      songs: songs,
      rawItemCount: items.length,
      allSongs: parsed,
    );
  }
}
