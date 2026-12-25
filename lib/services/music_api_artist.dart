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

  /// 关注歌手；失败信封抛 [ApiException]。
  Future<void> artistFollow(String id) async {
    final raw = await _client.postEnvelope(
      '/artist/follow',
      query: {'id': id},
    );
    _ensureWriteSuccess(raw, '关注');
  }

  /// 取消关注歌手；失败信封抛 [ApiException]。
  Future<void> artistUnfollow(String id) async {
    final raw = await _client.postEnvelope(
      '/artist/unfollow',
      query: {'id': id},
    );
    _ensureWriteSuccess(raw, '取消关注');
  }

  /// 获取关注歌手的新歌。
  Future<Map<String, dynamic>> artistFollowNewsongs({
    int lastAlbumId = 0,
    int pageSize = 30,
    int optSort = 1,
  }) async {
    final raw = await _client.post(
      '/artist/follow/newsongs',
      query: {
        'last_album_id': lastAlbumId,
        'pagesize': pageSize,
        'opt_sort': optSort,
      },
    );
    return _asRawMap(raw);
  }

  /// 歌手荣誉（`POST /artist/honour`）。
  Future<Map<String, dynamic>> artistHonour(
    String id, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.post(
      '/artist/honour',
      query: {'id': id, 'page': page, 'pagesize': pageSize},
    );
    return _asRawMap(raw);
  }

  /// 歌手列表（`GET /artist/lists`）。
  Future<Map<String, dynamic>> artistLists({
    int musician = 0,
    int sexType = 0,
    int type = 0,
    int hotSize = 30,
  }) async {
    final raw = await _client.get('/artist/lists', {
      'musician': musician,
      'sextypes': sexType,
      'type': type,
      'hotsize': hotSize,
    });
    return _asRawMap(raw);
  }

  /// 歌手分类列表（`GET /singer/list`）。
  Future<Map<String, dynamic>> singerList({
    int sexType = 0,
    int type = 0,
    int hotSize = 200,
  }) async {
    final raw = await _client.get('/singer/list', {
      'sextype': sexType,
      'type': type,
      'hotsize': hotSize,
    });
    return _asRawMap(raw);
  }

  /// 歌手视频（`GET /artist/videos`）。
  Future<Map<String, dynamic>> artistVideos(
    String id, {
    int page = 1,
    int pageSize = 30,
    String tag = 'all',
  }) async {
    final raw = await _client.get('/artist/videos', {
      'id': id,
      'page': page,
      'pagesize': pageSize,
      'tag': tag,
    });
    return _asRawMap(raw);
  }

  /// 歌手扩展图片（`GET /artist/extend`）。
  Future<Map<String, dynamic>> artistExtendImages(String authorId) async {
    final raw = await _client.get('/artist/extend', {'author_id': authorId});
    return _asRawMap(raw);
  }

  /// 专辑商城（`GET /album/shop`）。
  Future<Map<String, dynamic>> albumShop() async {
    final raw = await _client.get('/album/shop');
    return _asRawMap(raw);
  }

  /// 当前用户是否已关注指定歌手。
  ///
  /// 响应结构在不同通道/版本间有差异（`info`/`list`/`lists` 数组、外层
  /// `data` 包裹等），这里递归收集数组对象里的歌手/用户 id 做容错判断；
  /// 优先读 `singerid`/`singer_id`/`artist_id`，缺失时回退 `userid`。
  /// 解析失败或请求异常时返回 false，不向上抛出。
  Future<bool> isArtistFollowed(String artistId) async {
    final target = artistId.trim();
    if (target.isEmpty) return false;
    try {
      final raw = await _client.get('/user/follow');
      final ids = <String>{};
      _collectFollowedIds(raw, ids);
      return ids.contains(target);
    } catch (_) {
      return false;
    }
  }

  void _collectFollowedIds(
    dynamic node,
    Set<String> ids, {
    bool asEntry = false,
    int depth = 0,
  }) {
    if (node == null || depth > 8) return;
    if (node is List) {
      for (final item in node) {
        _collectFollowedIds(item, ids, asEntry: true, depth: depth + 1);
      }
      return;
    }
    if (node is Map) {
      if (asEntry) {
        final id = _followedIdFromEntry(node);
        if (id != null) ids.add(id);
      }
      for (final entry in node.entries) {
        final key = entry.key.toString();
        final value = entry.value;
        if (value is List) {
          _collectFollowedIds(value, ids, depth: depth + 1);
        } else if (value is Map) {
          // `info`/`list`/`lists` 也可能直接是单个对象而非数组。
          const containerKeys = {
            'info',
            'list',
            'lists',
            'singer_list',
            'singerlist',
            'follow_list',
            'followList',
          };
          _collectFollowedIds(
            value,
            ids,
            asEntry: containerKeys.contains(key),
            depth: depth + 1,
          );
        }
      }
      return;
    }
    if (asEntry) {
      final text = asString(node);
      if (text != null) ids.add(text);
    }
  }

  String? _followedIdFromEntry(Map<dynamic, dynamic> entry) {
    for (final key in const [
      'singerid',
      'singer_id',
      'singerId',
      'SingerId',
      'SingerID',
      'artist_id',
      'artistId',
      'artistid',
      'ArtistId',
      'ArtistID',
    ]) {
      final value = asString(entry[key]);
      if (value != null) return value;
    }
    for (final key in const ['userid', 'user_id', 'userId', 'UserId', 'UserID']) {
      final value = asString(entry[key]);
      if (value != null) return value;
    }
    return null;
  }
}
