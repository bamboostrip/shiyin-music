part of 'music_api.dart';

/// 搜索（酷狗站内）。
mixin _MusicApiSearch on _MusicApiBase, _MusicApiArtist
    implements SearchSuggestRawSource {
  Future<List<SearchHotCategory>> searchHotKeywords() async {
    final json = asMap(await _client.get('/search/hot'));
    return asList(json['list'])
        .whereType<Map<String, dynamic>>()
        .map(SearchHotCategory.fromJson)
        .toList();
  }

  /// 搜索联想词。
  ///
  /// `/search/suggest` 的响应经 transport 把 `data` 提升为根后是「分组数组」：
  /// `[{RecordDatas:[{HintInfo:"..."}]}, ...]`，主分组在前。历史上还出现过
  /// `{data: [...]}` 与更早的平铺 `{music: [{keyword: ...}]}` 两种形态，
  /// 三种都兼容——只认其中一种会在后端调整时静默变空（上游 c113193 的坑）。
  Future<List<String>> searchSuggest(String keywords) async {
    final raw = await _client.get('/search/suggest', {'keywords': keywords});

    final List<dynamic> groups;
    if (raw is List) {
      groups = raw;
    } else {
      final json = asMap(raw);
      if (json['data'] is List) {
        // 未解包 data 的形态。
        groups = asList(json['data']);
      } else {
        // 更早的平铺结构：{music: [{keyword: '...'}]}。
        return asList(json['music'])
            .whereType<Map<String, dynamic>>()
            .map((item) => asString(item['keyword']) ?? '')
            .where((keyword) => keyword.isNotEmpty)
            .toList();
      }
    }
    if (groups.isEmpty) return const [];

    List<String> readGroup(Object? group) => asList(asMap(group)['RecordDatas'])
        .whereType<Map>()
        .map((item) => asString(asMap(item)['HintInfo']) ?? '')
        .where((hint) => hint.isNotEmpty)
        .toList();

    // 主分组通常是最相关的「歌曲」联想；为空时再退到其余分组。
    final primary = readGroup(groups.first);
    final source = primary.isNotEmpty
        ? primary
        : groups.skip(1).expand(readGroup).toList();

    final result = <String>[];
    final seen = <String>{};
    for (final hint in source) {
      if (seen.add(hint)) result.add(hint);
    }
    return result;
  }

  /// 原始分组搜索联想（保留上游 `LableName`/`RecordDatas` 等分组信息）。
  ///
  /// [searchSuggest] 只返回主分组扁平词；此方法实现 [SearchSuggestRawSource]
  /// 供搜索页按分组（专辑/MV/纠错等）展示，解析与空/失败回退由 UI 层处理。
  @override
  Future<Object?> searchSuggestRaw(String keywords) async =>
      _client.get('/search/suggest', {'keywords': keywords});

  Future<List<Song>> searchSongs(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/search', {
      'keywords': keywords,
      'page': page,
      'pagesize': pageSize,
      'type': 'song',
    });
    // API returns either a plain array or { songs: [...] }
    final List songs;
    if (raw is List) {
      songs = raw;
    } else {
      final json = asMap(raw);
      songs = asList(json['songs'] ?? json['song'] ?? json['lists']);
    }
    // 不要按 trans_param.cid / FailProcess 预过滤「死链」（issue #40）：
    // 酷狗 v3 complexsearch 里 cid=-1 && FailProcess==0 对应的是免费/UGC 内容，
    // 大量有完整音源（FileHash/HQ/SQ/Res）和专辑封面的歌曲会被这样误杀。
    // 真正播不了的歌由播放链路的失败提示兜底，不在搜索阶段凭字段猜测剔除。
    // 这里只过滤连 hash 都没有、根本无法起播的条目。
    return songs
        .whereType<Map<String, dynamic>>()
        .map(Song.fromSearch)
        .where((song) => song.hash.isNotEmpty)
        .toList();
  }

  Future<List<SearchArtistResult>> searchArtists(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async {
    // 酷狗 complexsearch 不支持 singer 类型搜索，
    // 改为搜索歌曲后从结果中提取去重歌手。
    final songs = await searchSongs(keywords, page: page, pageSize: pageSize);
    final seen = <String>{};
    final artists = <SearchArtistResult>[];
    for (final song in songs) {
      for (final artist in song.artists) {
        if (artist.id.isNotEmpty && seen.add(artist.id)) {
          artists.add(
            SearchArtistResult(
              id: artist.id,
              name: artist.name,
              avatarUrl: artist.avatarUrl,
            ),
          );
        } else if (artist.id.isEmpty &&
            artist.name.isNotEmpty &&
            seen.add('name:${artist.name}')) {
          artists.add(SearchArtistResult(id: '', name: artist.name));
        }
      }
    }
    // 搜索接口不返回头像，通过 artistDetail 并行补全
    final needAvatar = artists
        .where(
          (a) =>
              a.id.isNotEmpty && (a.avatarUrl == null || a.avatarUrl!.isEmpty),
        )
        .toList();
    if (needAvatar.isNotEmpty) {
      final details = await Future.wait(
        needAvatar.map((a) async {
          try {
            return await artistDetail(a.id);
          } catch (_) {
            return null;
          }
        }),
      );
      for (var i = 0; i < needAvatar.length; i++) {
        final detail = details[i];
        if (detail != null &&
            detail.avatarUrl != null &&
            detail.avatarUrl!.isNotEmpty) {
          final idx = artists.indexOf(needAvatar[i]);
          if (idx >= 0) {
            artists[idx] = SearchArtistResult(
              id: needAvatar[i].id,
              name: needAvatar[i].name,
              avatarUrl: detail.avatarUrl,
              songCount: needAvatar[i].songCount,
            );
          }
        }
      }
    }
    return artists;
  }

  Future<List<SearchAlbumResult>> searchAlbums(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/search', {
      'keywords': keywords,
      'page': page,
      'pagesize': pageSize,
      'type': 'album',
    });
    final List items;
    if (raw is List) {
      items = raw;
    } else {
      final json = asMap(raw);
      // 兼容多种可能的字段名和嵌套结构
      items = asList(
        json['info'] ??
            json['album'] ??
            json['albums'] ??
            json['list'] ??
            json['lists'] ??
            json['items'] ??
            asMap(json['album'])['info'] ??
            asMap(json['data'])['info'],
      );
    }
    return items
        .whereType<Map<String, dynamic>>()
        .map(SearchAlbumResult.fromJson)
        .where((a) => a.albumId.isNotEmpty)
        .toList();
  }

  /// 搜索歌单（`/search?type=special`）。
  ///
  /// 注意：`api.json` 里的独立路由 `/search/special` 属于 .NET 版接口，
  /// 本仓库的 Rust 引擎没有该路由（会返回 `Unknown route`）；实际支持的
  /// 是通用 `/search` 的 `type=special` 分支，返回 `{lists: [...]}`。
  /// 网关同类接口还存在 `{info|list: [...]}` / `{data: {info: [...]}}`
  /// 等包装形态，这里一并兼容，避免上游换包装时整页歌单静默为空。
  /// id 为空（gid 与 specialid 都缺失）的条目无法打开详情，直接过滤。
  Future<List<PlaylistSummary>> searchPlaylists(
    String keywords, {
    int page = 1,
  }) async {
    final raw = await _client.get('/search', {
      'keywords': keywords,
      'page': page,
      'pagesize': 30,
      'type': 'special',
    });
    final List items;
    if (raw is List) {
      items = raw;
    } else {
      final json = asMap(raw);
      final data = asMap(json['data']);
      // `data` 既可能是 `{info: [...]}`，也可能直接是数组（网关实现差异），
      // 两种都兼容，避免上游换包装时整页歌单静默为空。
      items = json['data'] is List
          ? asList(json['data'])
          : asList(
              json['info'] ??
                  json['list'] ??
                  json['lists'] ??
                  json['items'] ??
                  data['info'] ??
                  data['list'] ??
                  data['lists'] ??
                  data['items'],
            );
    }
    return items
        .whereType<Map<String, dynamic>>()
        .map(PlaylistSummary.fromSearch)
        .where((playlist) => playlist.id.isNotEmpty)
        .toList();
  }

  /// 默认搜索关键词（`GET /search/default`）。
  ///
  /// Rust 成功时会把上游 `data` 提升为根（可能直接是字符串/数组）：`asMap`
  /// 对非 Map 会得到空表而丢数据，这里把裸字符串/数组包成可解析的 Map，
  /// 返回值类型与既有接口保持一致。
  Future<Map<String, dynamic>> searchDefault() async {
    final raw = await _client.get('/search/default');
    if (raw is Map) return asMap(raw);
    if (raw is List) return {'words': raw};
    final word = asString(raw);
    if (word != null) return {'default_word': word};
    return const {};
  }

  /// Raw 搜索响应兼容：上游/网关可能直接返回数组（`api.json` 中
  /// `/search/album`、`/search/special` 即数组形态），`asMap` 会把数组丢成
  /// 空表，导致第 2 页解析恒为空并静默终止翻页。这里包成解析器可识别的
  /// `{lists: [...]}` 形态；既有 Map 响应原样透传，行为不变。
  Map<String, dynamic> _searchPayload(dynamic raw) {
    if (raw is List) return {'lists': raw};
    return asMap(raw);
  }

  /// 歌单搜索（`GET /search/special`）。
  Future<Map<String, dynamic>> searchSpecial(
    String keywords, {
    int page = 1,
  }) async {
    final raw = await _client.get('/search/special', {
      'keywords': keywords,
      'page': page,
    });
    return _searchPayload(raw);
  }

  /// 专辑搜索（`GET /search/album`）。
  Future<Map<String, dynamic>> searchAlbum(
    String keywords, {
    int page = 1,
  }) async {
    final raw = await _client.get('/search/album', {
      'keywords': keywords,
      'page': page,
    });
    return _searchPayload(raw);
  }

  /// 作者 / 歌手搜索（`GET /search/author`）。
  Future<Map<String, dynamic>> searchAuthor(
    String keywords, {
    int page = 1,
  }) async {
    final raw = await _client.get('/search/author', {
      'keywords': keywords,
      'page': page,
    });
    return _searchPayload(raw);
  }

  /// 综合混合搜索（`GET /search/mixed`）。
  Future<Map<String, dynamic>> searchMixed(String keyword) async {
    final raw = await _client.get('/search/mixed', {'keyword': keyword});
    return _searchPayload(raw);
  }

  /// 复杂搜索（`GET /search/complex`）。
  Future<Map<String, dynamic>> searchComplex(
    String keywords, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final raw = await _client.get('/search/complex', {
      'keywords': keywords,
      'page': page,
      'pagesize': pageSize,
    });
    return _searchPayload(raw);
  }
}
