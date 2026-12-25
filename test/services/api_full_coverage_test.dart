import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client.dart' show ApiException;
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';

class _Call {
  _Call(this.method, this.path, this.query, this.body, this.viaEnvelope);

  final String method;
  final String path;
  final Map<String, Object?> query;
  final Map<String, Object?>? body;
  final bool viaEnvelope;
}

class _RecordingClient implements ApiClientInterface {
  _RecordingClient(this.response);

  dynamic response;
  Object? error;
  final List<_Call> calls = [];

  @override
  String? token;
  @override
  String? t1;
  @override
  String? sessionId;

  Future<dynamic> _respond(
    String method,
    String path,
    Map<String, Object?> query,
    Map<String, Object?>? body,
    bool viaEnvelope,
  ) async {
    calls.add(
      _Call(
        method,
        path,
        Map<String, Object?>.of(query),
        body == null ? null : Map<String, Object?>.of(body),
        viaEnvelope,
      ),
    );
    final failure = error;
    if (failure != null) throw failure;
    return response;
  }

  @override
  Future<dynamic> get(String path, [Map<String, Object?> query = const {}]) =>
      _respond('GET', path, query, null, false);

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) => _respond('GET', path, query, null, true);

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => _respond('POST', path, query, body, false);

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => _respond('POST', path, query, body, true);

  @override
  void close() {}
}

class _ApiCase {
  _ApiCase({
    required this.name,
    required this.invoke,
    required this.method,
    required this.path,
    required this.query,
    this.viaEnvelope = false,
    this.response,
  });

  final String name;
  final Future<dynamic> Function(MusicApi api) invoke;
  final String method;
  final String path;
  final Map<String, Object?> query;
  final bool viaEnvelope;
  final dynamic response;
}

const Map<String, dynamic> _okResponse = {
  'status': 1,
  'error_code': 0,
  'data': <String, dynamic>{},
};

List<_ApiCase> _buildCases() {
  return <_ApiCase>[
    // ----- auth -----
    _ApiCase(
      name: 'serverNow',
      invoke: (api) => api.serverNow(),
      method: 'POST',
      path: '/server/now',
      query: const {},
    ),
    _ApiCase(
      name: 'registerDev',
      invoke: (api) => api.registerDev(),
      method: 'GET',
      path: '/register/dev',
      query: const {},
      response: true,
    ),

    // ----- report / user -----
    _ApiCase(
      name: 'userPlayHistory 默认',
      invoke: (api) => api.userPlayHistory(),
      method: 'GET',
      path: '/user/history',
      query: const {},
    ),
    _ApiCase(
      name: 'userPlayHistory 显式',
      invoke: (api) => api.userPlayHistory(bp: 'CURSOR'),
      method: 'GET',
      path: '/user/history',
      query: const {'bp': 'CURSOR'},
    ),
    _ApiCase(
      name: 'userListenRank 默认',
      invoke: (api) => api.userListenRank(),
      method: 'GET',
      path: '/user/listen',
      query: const {'type': 0},
    ),
    _ApiCase(
      name: 'userListenRank 显式',
      invoke: (api) => api.userListenRank(type: 2),
      method: 'GET',
      path: '/user/listen',
      query: const {'type': 2},
    ),
    _ApiCase(
      name: 'userFollowMessage 默认',
      invoke: (api) => api.userFollowMessage('SINGER1'),
      method: 'GET',
      path: '/user/follow/message',
      query: const {'artistId': 'SINGER1', 'pagesize': 30},
    ),
    _ApiCase(
      name: 'userFollowMessage 显式',
      invoke: (api) => api.userFollowMessage('SINGER1', pageSize: 10),
      method: 'GET',
      path: '/user/follow/message',
      query: const {'artistId': 'SINGER1', 'pagesize': 10},
    ),
    _ApiCase(
      name: 'userVideoCollect 默认',
      invoke: (api) => api.userVideoCollect(),
      method: 'GET',
      path: '/user/video/collect',
      query: const {'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'userVideoCollect 显式',
      invoke: (api) => api.userVideoCollect(page: 2, pageSize: 15),
      method: 'GET',
      path: '/user/video/collect',
      query: const {'page': 2, 'pagesize': 15},
    ),
    _ApiCase(
      name: 'userVideoLove 默认',
      invoke: (api) => api.userVideoLove(),
      method: 'GET',
      path: '/user/video/love',
      query: const {'pagesize': 30},
    ),
    _ApiCase(
      name: 'userVideoLove 显式',
      invoke: (api) => api.userVideoLove(pageSize: 10),
      method: 'GET',
      path: '/user/video/love',
      query: const {'pagesize': 10},
    ),
    _ApiCase(
      name: 'favoriteCount 默认',
      invoke: (api) => api.favoriteCount(),
      method: 'GET',
      path: '/favorite/count',
      query: const {'mixsongids': ''},
    ),
    _ApiCase(
      name: 'favoriteCount 显式',
      invoke: (api) => api.favoriteCount(mixSongIds: '1,2'),
      method: 'GET',
      path: '/favorite/count',
      query: const {'mixsongids': '1,2'},
    ),
    _ApiCase(
      name: 'latestSongsListen 默认',
      invoke: (api) => api.latestSongsListen(),
      method: 'POST',
      path: '/lastest/songs/listen',
      query: const {'pagesize': 30},
    ),
    _ApiCase(
      name: 'latestSongsListen 显式',
      invoke: (api) => api.latestSongsListen(pageSize: 50),
      method: 'POST',
      path: '/lastest/songs/listen',
      query: const {'pagesize': 50},
    ),

    // ----- search -----
    _ApiCase(
      name: 'searchDefault',
      invoke: (api) => api.searchDefault(),
      method: 'GET',
      path: '/search/default',
      query: const {},
    ),
    _ApiCase(
      name: 'searchSpecial 默认',
      invoke: (api) => api.searchSpecial('周杰伦'),
      method: 'GET',
      path: '/search/special',
      query: const {'keywords': '周杰伦', 'page': 1},
    ),
    _ApiCase(
      name: 'searchSpecial 显式',
      invoke: (api) => api.searchSpecial('周杰伦', page: 2),
      method: 'GET',
      path: '/search/special',
      query: const {'keywords': '周杰伦', 'page': 2},
    ),
    _ApiCase(
      name: 'searchAlbum 默认',
      invoke: (api) => api.searchAlbum('晴天'),
      method: 'GET',
      path: '/search/album',
      query: const {'keywords': '晴天', 'page': 1},
    ),
    _ApiCase(
      name: 'searchAlbum 显式',
      invoke: (api) => api.searchAlbum('晴天', page: 3),
      method: 'GET',
      path: '/search/album',
      query: const {'keywords': '晴天', 'page': 3},
    ),
    _ApiCase(
      name: 'searchAuthor 默认',
      invoke: (api) => api.searchAuthor('周杰伦'),
      method: 'GET',
      path: '/search/author',
      query: const {'keywords': '周杰伦', 'page': 1},
    ),
    _ApiCase(
      name: 'searchAuthor 显式',
      invoke: (api) => api.searchAuthor('周杰伦', page: 2),
      method: 'GET',
      path: '/search/author',
      query: const {'keywords': '周杰伦', 'page': 2},
    ),
    _ApiCase(
      name: 'searchMixed 使用单数 keyword',
      invoke: (api) => api.searchMixed('晴天'),
      method: 'GET',
      path: '/search/mixed',
      query: const {'keyword': '晴天'},
    ),
    _ApiCase(
      name: 'searchComplex 默认',
      invoke: (api) => api.searchComplex('周杰伦'),
      method: 'GET',
      path: '/search/complex',
      query: const {'keywords': '周杰伦', 'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'searchComplex 显式',
      invoke: (api) => api.searchComplex('周杰伦', page: 2, pageSize: 15),
      method: 'GET',
      path: '/search/complex',
      query: const {'keywords': '周杰伦', 'page': 2, 'pagesize': 15},
    ),

    // ----- song / comment -----
    _ApiCase(
      name: 'playlistComments 默认',
      invoke: (api) => api.playlistComments('9001'),
      method: 'GET',
      path: '/comment/playlist',
      query: const {
        'id': '9001',
        'page': 1,
        'pagesize': 30,
        'show_classify': 1,
        'show_hotword_list': 1,
      },
    ),
    _ApiCase(
      name: 'playlistComments 显式',
      invoke: (api) => api.playlistComments(
        '9001',
        page: 2,
        pageSize: 10,
        showClassify: 0,
        showHotwordList: 0,
      ),
      method: 'GET',
      path: '/comment/playlist',
      query: const {
        'id': '9001',
        'page': 2,
        'pagesize': 10,
        'show_classify': 0,
        'show_hotword_list': 0,
      },
    ),
    _ApiCase(
      name: 'albumComments 默认',
      invoke: (api) => api.albumComments('77'),
      method: 'GET',
      path: '/comment/album',
      query: const {
        'id': '77',
        'page': 1,
        'pagesize': 30,
        'show_classify': 1,
        'show_hotword_list': 1,
      },
    ),
    _ApiCase(
      name: 'albumComments 显式',
      invoke: (api) => api.albumComments(
        '77',
        page: 2,
        pageSize: 10,
        showClassify: 0,
        showHotwordList: 0,
      ),
      method: 'GET',
      path: '/comment/album',
      query: const {
        'id': '77',
        'page': 2,
        'pagesize': 10,
        'show_classify': 0,
        'show_hotword_list': 0,
      },
    ),
    _ApiCase(
      name: 'commentCount 空参数',
      invoke: (api) => api.commentCount(),
      method: 'GET',
      path: '/comment/count',
      query: const {},
    ),
    _ApiCase(
      name: 'commentCount 显式',
      invoke: (api) => api.commentCount(hash: 'H1', specialId: 'S1'),
      method: 'GET',
      path: '/comment/count',
      query: const {'hash': 'H1', 'special_id': 'S1'},
    ),
    _ApiCase(
      name: 'commentFloor 默认',
      invoke: (api) => api.commentFloor('TID1'),
      method: 'GET',
      path: '/comment/floor',
      query: const {
        'tid': 'TID1',
        'resource_type': 'song',
        'page': 1,
        'pagesize': 30,
        'show_classify': 1,
        'show_hotword_list': 1,
      },
    ),
    _ApiCase(
      name: 'commentFloor 显式',
      invoke: (api) => api.commentFloor(
        'TID1',
        specialId: 'S1',
        mixsongid: 'M1',
        resourceType: 'video',
        page: 2,
        pageSize: 10,
        showClassify: 0,
        showHotwordList: 0,
        code: 'C1',
      ),
      method: 'GET',
      path: '/comment/floor',
      query: const {
        'special_id': 'S1',
        'tid': 'TID1',
        'mixsongid': 'M1',
        'resource_type': 'video',
        'page': 2,
        'pagesize': 10,
        'show_classify': 0,
        'show_hotword_list': 0,
        'code': 'C1',
      },
    ),
    _ApiCase(
      name: 'musicCommentClassify 默认',
      invoke: (api) => api.musicCommentClassify('9001'),
      method: 'GET',
      path: '/comment/music/classify',
      query: const {
        'mixsongid': '9001',
        'page': 1,
        'pagesize': 30,
        'sort': 1,
      },
    ),
    _ApiCase(
      name: 'musicCommentClassify 显式',
      invoke: (api) => api.musicCommentClassify(
        '9001',
        typeId: '5',
        page: 2,
        pageSize: 10,
        sort: 2,
      ),
      method: 'GET',
      path: '/comment/music/classify',
      query: const {
        'mixsongid': '9001',
        'type_id': '5',
        'page': 2,
        'pagesize': 10,
        'sort': 2,
      },
    ),
    _ApiCase(
      name: 'musicCommentHotword 默认',
      invoke: (api) => api.musicCommentHotword('9001'),
      method: 'GET',
      path: '/comment/music/hotword',
      query: const {'mixsongid': '9001', 'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'musicCommentHotword 显式',
      invoke: (api) => api.musicCommentHotword(
        '9001',
        hotWord: '晴天',
        page: 2,
        pageSize: 10,
      ),
      method: 'GET',
      path: '/comment/music/hotword',
      query: const {
        'mixsongid': '9001',
        'hot_word': '晴天',
        'page': 2,
        'pagesize': 10,
      },
    ),

    // ----- playlist / sheet -----
    _ApiCase(
      name: 'sheetCollection 默认 position=2',
      invoke: (api) => api.sheetCollection(),
      method: 'GET',
      path: '/sheet/collection',
      query: const {'position': 2},
    ),
    _ApiCase(
      name: 'sheetCollection 显式',
      invoke: (api) => api.sheetCollection(position: 1),
      method: 'GET',
      path: '/sheet/collection',
      query: const {'position': 1},
    ),
    _ApiCase(
      name: 'sheetCollectionDetail 默认',
      invoke: (api) => api.sheetCollectionDetail('COL1'),
      method: 'GET',
      path: '/sheet/collection/detail',
      query: const {'collection_id': 'COL1', 'page': 1},
    ),
    _ApiCase(
      name: 'sheetCollectionDetail 显式',
      invoke: (api) => api.sheetCollectionDetail('COL1', page: 2),
      method: 'GET',
      path: '/sheet/collection/detail',
      query: const {'collection_id': 'COL1', 'page': 2},
    ),
    _ApiCase(
      name: 'sheetDetail 默认',
      invoke: (api) => api.sheetDetail('SHEET1'),
      method: 'GET',
      path: '/sheet/detail',
      query: const {'id': 'SHEET1'},
    ),
    _ApiCase(
      name: 'sheetDetail 显式',
      invoke: (api) => api.sheetDetail('SHEET1', source: '2'),
      method: 'GET',
      path: '/sheet/detail',
      query: const {'id': 'SHEET1', 'source': '2'},
    ),
    _ApiCase(
      name: 'sheetHot 默认',
      invoke: (api) => api.sheetHot(),
      method: 'GET',
      path: '/sheet/hot',
      query: const {'opern_type': 1},
    ),
    _ApiCase(
      name: 'sheetHot 显式',
      invoke: (api) => api.sheetHot(opernType: 3),
      method: 'GET',
      path: '/sheet/hot',
      query: const {'opern_type': 3},
    ),
    _ApiCase(
      name: 'sheetList 默认',
      invoke: (api) => api.sheetList(),
      method: 'GET',
      path: '/sheet/list',
      query: const {'opern_type': 0, 'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'sheetList 显式',
      invoke: (api) => api.sheetList(
        albumAudioId: '123',
        opernType: 2,
        page: 2,
        pageSize: 10,
      ),
      method: 'GET',
      path: '/sheet/list',
      query: const {
        'album_audio_id': '123',
        'opern_type': 2,
        'page': 2,
        'pagesize': 10,
      },
    ),
    _ApiCase(
      name: 'playlistTags',
      invoke: (api) => api.playlistTags(),
      method: 'GET',
      path: '/playlist/tags',
      query: const {},
    ),
    _ApiCase(
      name: 'playlistEffect 默认',
      invoke: (api) => api.playlistEffect(),
      method: 'GET',
      path: '/playlist/effect',
      query: const {'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'playlistEffect 显式',
      invoke: (api) => api.playlistEffect(page: 2, pageSize: 10),
      method: 'GET',
      path: '/playlist/effect',
      query: const {'page': 2, 'pagesize': 10},
    ),

    // ----- artist / album -----
    _ApiCase(
      name: 'artistHonour 默认',
      invoke: (api) => api.artistHonour('S1'),
      method: 'POST',
      path: '/artist/honour',
      query: const {'id': 'S1', 'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'artistHonour 显式',
      invoke: (api) => api.artistHonour('S1', page: 2, pageSize: 10),
      method: 'POST',
      path: '/artist/honour',
      query: const {'id': 'S1', 'page': 2, 'pagesize': 10},
    ),
    _ApiCase(
      name: 'artistLists 默认',
      invoke: (api) => api.artistLists(),
      method: 'GET',
      path: '/artist/lists',
      query: const {
        'musician': 0,
        'sextypes': 0,
        'type': 0,
        'hotsize': 30,
      },
    ),
    _ApiCase(
      name: 'artistLists 显式',
      invoke: (api) => api.artistLists(
        musician: 1,
        sexType: 2,
        type: 3,
        hotSize: 10,
      ),
      method: 'GET',
      path: '/artist/lists',
      query: const {
        'musician': 1,
        'sextypes': 2,
        'type': 3,
        'hotsize': 10,
      },
    ),
    _ApiCase(
      name: 'singerList 默认 hotsize=200',
      invoke: (api) => api.singerList(),
      method: 'GET',
      path: '/singer/list',
      query: const {'sextype': 0, 'type': 0, 'hotsize': 200},
    ),
    _ApiCase(
      name: 'singerList 显式',
      invoke: (api) => api.singerList(sexType: 1, type: 2, hotSize: 50),
      method: 'GET',
      path: '/singer/list',
      query: const {'sextype': 1, 'type': 2, 'hotsize': 50},
    ),
    _ApiCase(
      name: 'artistVideos 默认',
      invoke: (api) => api.artistVideos('S1'),
      method: 'GET',
      path: '/artist/videos',
      query: const {'id': 'S1', 'page': 1, 'pagesize': 30, 'tag': 'all'},
    ),
    _ApiCase(
      name: 'artistVideos 显式',
      invoke: (api) =>
          api.artistVideos('S1', page: 2, pageSize: 10, tag: 'live'),
      method: 'GET',
      path: '/artist/videos',
      query: const {'id': 'S1', 'page': 2, 'pagesize': 10, 'tag': 'live'},
    ),
    _ApiCase(
      name: 'artistExtendImages',
      invoke: (api) => api.artistExtendImages('S1'),
      method: 'GET',
      path: '/artist/extend',
      query: const {'author_id': 'S1'},
    ),
    _ApiCase(
      name: 'albumShop',
      invoke: (api) => api.albumShop(),
      method: 'GET',
      path: '/album/shop',
      query: const {},
    ),

    // ----- discover -----
    _ApiCase(
      name: 'topAlbums 默认',
      invoke: (api) => api.topAlbums(),
      method: 'GET',
      path: '/top/album',
      query: const {'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'topAlbums 显式',
      invoke: (api) => api.topAlbums(page: 2, pageSize: 10),
      method: 'GET',
      path: '/top/album',
      query: const {'page': 2, 'pagesize': 10},
    ),
    _ApiCase(
      name: 'aiRecommend 默认',
      invoke: (api) => api.aiRecommend(),
      method: 'GET',
      path: '/ai/recommend',
      query: const {'album_audio_ids': ''},
    ),
    _ApiCase(
      name: 'aiRecommend 显式',
      invoke: (api) => api.aiRecommend(albumAudioIds: '1,2'),
      method: 'GET',
      path: '/ai/recommend',
      query: const {'album_audio_ids': '1,2'},
    ),
    _ApiCase(
      name: 'everydayStyleRecommend',
      invoke: (api) => api.everydayStyleRecommend(),
      method: 'GET',
      path: '/everyday/style/recommend',
      query: const {},
    ),
    _ApiCase(
      name: 'yueku',
      invoke: (api) => api.yueku(),
      method: 'GET',
      path: '/yueku',
      query: const {},
    ),
    _ApiCase(
      name: 'yuekuBanner',
      invoke: (api) => api.yuekuBanner(),
      method: 'GET',
      path: '/yueku/banner',
      query: const {},
    ),
    _ApiCase(
      name: 'yuekuFm',
      invoke: (api) => api.yuekuFm(),
      method: 'GET',
      path: '/yueku/fm',
      query: const {},
    ),
    _ApiCase(
      name: 'topCardYouth 默认 card_id=3005',
      invoke: (api) => api.topCardYouth(),
      method: 'GET',
      path: '/top/card/youth',
      query: const {'card_id': 3005, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'topCardYouth 显式',
      invoke: (api) => api.topCardYouth(
        cardId: 100,
        pageSize: 10,
        tagId: 'T1',
      ),
      method: 'GET',
      path: '/top/card/youth',
      query: const {'card_id': 100, 'pagesize': 10, 'tagid': 'T1'},
    ),
    _ApiCase(
      name: 'topIp',
      invoke: (api) => api.topIp(),
      method: 'GET',
      path: '/top/ip',
      query: const {},
    ),
    _ApiCase(
      name: 'pcDiantai',
      invoke: (api) => api.pcDiantai(),
      method: 'GET',
      path: '/pc/diantai',
      query: const {},
    ),
    _ApiCase(
      name: 'brush 默认',
      invoke: (api) => api.brush(),
      method: 'GET',
      path: '/brush',
      query: const {'song_pool_id': 0, 'mode': 'normal'},
    ),
    _ApiCase(
      name: 'brush 显式',
      invoke: (api) => api.brush(songPoolId: 7, mode: 'refresh'),
      method: 'GET',
      path: '/brush',
      query: const {'song_pool_id': 7, 'mode': 'refresh'},
    ),
    _ApiCase(
      name: 'everydayHistory 默认',
      invoke: (api) => api.everydayHistory(),
      method: 'POST',
      path: '/everyday/history',
      query: const {'mode': 'list', 'platform': 'ios'},
    ),
    _ApiCase(
      name: 'everydayHistory 显式',
      invoke: (api) => api.everydayHistory(
        mode: 'card',
        platform: 'android',
        historyName: 'H1',
        date: '2026-01-01',
      ),
      method: 'POST',
      path: '/everyday/history',
      query: const {
        'mode': 'card',
        'platform': 'android',
        'history_name': 'H1',
        'date': '2026-01-01',
      },
    ),
    _ApiCase(
      name: 'everydayFriend',
      invoke: (api) => api.everydayFriend(),
      method: 'POST',
      path: '/everyday/friend',
      query: const {},
    ),

    // ----- media / video / longaudio / ip / scene / theme -----
    _ApiCase(
      name: 'videoDetail',
      invoke: (api) => api.videoDetail('V1'),
      method: 'GET',
      path: '/video/detail',
      query: const {'id': 'V1'},
    ),
    _ApiCase(
      name: 'videoUrl',
      invoke: (api) => api.videoUrl('VH1'),
      method: 'GET',
      path: '/video/url',
      query: const {'hash': 'VH1'},
    ),
    _ApiCase(
      name: 'longAudioAlbumDetail',
      invoke: (api) => api.longAudioAlbumDetail('LA1'),
      method: 'GET',
      path: '/longaudio/album/detail',
      query: const {'album_id': 'LA1'},
    ),
    _ApiCase(
      name: 'longAudioAlbumAudios 默认',
      invoke: (api) => api.longAudioAlbumAudios('LA1'),
      method: 'GET',
      path: '/longaudio/album/audios',
      query: const {'album_id': 'LA1', 'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'longAudioAlbumAudios 显式',
      invoke: (api) => api.longAudioAlbumAudios('LA1', page: 2, pageSize: 10),
      method: 'GET',
      path: '/longaudio/album/audios',
      query: const {'album_id': 'LA1', 'page': 2, 'pagesize': 10},
    ),
    _ApiCase(
      name: 'longAudioDailyRecommend 默认',
      invoke: (api) => api.longAudioDailyRecommend(),
      method: 'GET',
      path: '/longaudio/daily/recommend',
      query: const {'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'longAudioDailyRecommend 显式',
      invoke: (api) => api.longAudioDailyRecommend(page: 2, pageSize: 10),
      method: 'GET',
      path: '/longaudio/daily/recommend',
      query: const {'page': 2, 'pagesize': 10},
    ),
    _ApiCase(
      name: 'longAudioRankRecommend',
      invoke: (api) => api.longAudioRankRecommend(),
      method: 'GET',
      path: '/longaudio/rank/recommend',
      query: const {},
    ),
    _ApiCase(
      name: 'longAudioVipRecommend',
      invoke: (api) => api.longAudioVipRecommend(),
      method: 'GET',
      path: '/longaudio/vip/recommend',
      query: const {},
    ),
    _ApiCase(
      name: 'longAudioWeekRecommend',
      invoke: (api) => api.longAudioWeekRecommend(),
      method: 'GET',
      path: '/longaudio/week/recommend',
      query: const {},
    ),
    _ApiCase(
      name: 'ipResources 默认',
      invoke: (api) => api.ipResources('IP1'),
      method: 'GET',
      path: '/ip',
      query: const {
        'id': 'IP1',
        'type': 'audios',
        'page': 1,
        'pagesize': 30,
      },
    ),
    _ApiCase(
      name: 'ipResources 显式',
      invoke: (api) => api.ipResources(
        'IP1',
        type: 'playlists',
        page: 2,
        pageSize: 10,
      ),
      method: 'GET',
      path: '/ip',
      query: const {
        'id': 'IP1',
        'type': 'playlists',
        'page': 2,
        'pagesize': 10,
      },
    ),
    _ApiCase(
      name: 'ipDetail',
      invoke: (api) => api.ipDetail('IP1'),
      method: 'GET',
      path: '/ip/detail',
      query: const {'id': 'IP1'},
    ),
    _ApiCase(
      name: 'ipPlaylist 默认',
      invoke: (api) => api.ipPlaylist('IP1'),
      method: 'GET',
      path: '/ip/playlist',
      query: const {'id': 'IP1', 'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'ipPlaylist 显式',
      invoke: (api) => api.ipPlaylist('IP1', page: 2, pageSize: 10),
      method: 'GET',
      path: '/ip/playlist',
      query: const {'id': 'IP1', 'page': 2, 'pagesize': 10},
    ),
    _ApiCase(
      name: 'ipZone',
      invoke: (api) => api.ipZone(),
      method: 'GET',
      path: '/ip/zone',
      query: const {},
    ),
    _ApiCase(
      name: 'ipZoneHome',
      invoke: (api) => api.ipZoneHome('IP1'),
      method: 'GET',
      path: '/ip/zone/home',
      query: const {'id': 'IP1'},
    ),
    _ApiCase(
      name: 'sceneLists',
      invoke: (api) => api.sceneLists(),
      method: 'GET',
      path: '/scene/lists',
      query: const {},
    ),
    _ApiCase(
      name: 'sceneAudioList 默认',
      invoke: (api) => api.sceneAudioList('SC1'),
      method: 'GET',
      path: '/scene/audio/list',
      query: const {'id': 'SC1', 'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'sceneAudioList 显式',
      invoke: (api) => api.sceneAudioList(
        'SC1',
        moduleId: 'M1',
        tag: 'T1',
        page: 2,
        pageSize: 10,
      ),
      method: 'GET',
      path: '/scene/audio/list',
      query: const {
        'id': 'SC1',
        'module_id': 'M1',
        'tag': 'T1',
        'page': 2,
        'pagesize': 10,
      },
    ),
    _ApiCase(
      name: 'sceneCollectionList 默认',
      invoke: (api) => api.sceneCollectionList(),
      method: 'GET',
      path: '/scene/collection/list',
      query: const {'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'sceneCollectionList 显式',
      invoke: (api) => api.sceneCollectionList(
        tagId: 'T1',
        page: 2,
        pageSize: 10,
      ),
      method: 'GET',
      path: '/scene/collection/list',
      query: const {'tag_id': 'T1', 'page': 2, 'pagesize': 10},
    ),
    _ApiCase(
      name: 'sceneListsV2 默认',
      invoke: (api) => api.sceneListsV2('SC1'),
      method: 'GET',
      path: '/scene/lists/v2',
      query: const {
        'id': 'SC1',
        'page': 1,
        'pagesize': 30,
        'sort': 'rec',
      },
    ),
    _ApiCase(
      name: 'sceneListsV2 显式',
      invoke: (api) =>
          api.sceneListsV2('SC1', page: 2, pageSize: 10, sort: 'hot'),
      method: 'GET',
      path: '/scene/lists/v2',
      query: const {
        'id': 'SC1',
        'page': 2,
        'pagesize': 10,
        'sort': 'hot',
      },
    ),
    _ApiCase(
      name: 'sceneModule',
      invoke: (api) => api.sceneModule('SC1'),
      method: 'GET',
      path: '/scene/module',
      query: const {'id': 'SC1'},
    ),
    _ApiCase(
      name: 'sceneModuleInfo',
      invoke: (api) => api.sceneModuleInfo('SC1', 'M1'),
      method: 'GET',
      path: '/scene/module/info',
      query: const {'id': 'SC1', 'module_id': 'M1'},
    ),
    _ApiCase(
      name: 'sceneMusic 默认',
      invoke: (api) => api.sceneMusic('SC1'),
      method: 'GET',
      path: '/scene/music',
      query: const {'id': 'SC1', 'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'sceneMusic 显式',
      invoke: (api) => api.sceneMusic('SC1', page: 2, pageSize: 10),
      method: 'GET',
      path: '/scene/music',
      query: const {'id': 'SC1', 'page': 2, 'pagesize': 10},
    ),
    _ApiCase(
      name: 'sceneVideoList 默认',
      invoke: (api) => api.sceneVideoList(),
      method: 'GET',
      path: '/scene/video/list',
      query: const {'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'sceneVideoList 显式',
      invoke: (api) =>
          api.sceneVideoList(tagId: 'T1', page: 2, pageSize: 10),
      method: 'GET',
      path: '/scene/video/list',
      query: const {'tag_id': 'T1', 'page': 2, 'pagesize': 10},
    ),
    _ApiCase(
      name: 'themeMusic',
      invoke: (api) => api.themeMusic('1,2'),
      method: 'GET',
      path: '/theme/music',
      query: const {'ids': '1,2'},
    ),
    _ApiCase(
      name: 'themePlaylists',
      invoke: (api) => api.themePlaylists(),
      method: 'GET',
      path: '/theme/playlist',
      query: const {},
    ),
    _ApiCase(
      name: 'themeMusicDetail',
      invoke: (api) => api.themeMusicDetail('TM1'),
      method: 'GET',
      path: '/theme/music/detail',
      query: const {'id': 'TM1'},
    ),
    _ApiCase(
      name: 'themePlaylistTrack',
      invoke: (api) => api.themePlaylistTrack('TP1'),
      method: 'GET',
      path: '/theme/playlist/track',
      query: const {'theme_id': 'TP1'},
    ),

    // ----- audio / album / rank / kmr / privilege / images / url -----
    _ApiCase(
      name: 'albumInfo 默认',
      invoke: (api) => api.albumInfo('A1'),
      method: 'GET',
      path: '/album',
      query: const {'album_id': 'A1'},
    ),
    _ApiCase(
      name: 'albumInfo 显式',
      invoke: (api) => api.albumInfo('A1', fields: 'intro'),
      method: 'GET',
      path: '/album',
      query: const {'album_id': 'A1', 'fields': 'intro'},
    ),
    _ApiCase(
      name: 'rankInfo 默认',
      invoke: (api) => api.rankInfo(),
      method: 'GET',
      path: '/rank/info',
      query: const {
        'rankid': 0,
        'rank_cid': 0,
        'album_img': 1,
        'zone': '',
      },
    ),
    _ApiCase(
      name: 'rankInfo 显式',
      invoke: (api) => api.rankInfo(
        rankId: 6666,
        rankCid: 2,
        albumImg: 0,
        zone: 'z1',
      ),
      method: 'GET',
      path: '/rank/info',
      query: const {
        'rankid': 6666,
        'rank_cid': 2,
        'album_img': 0,
        'zone': 'z1',
      },
    ),
    _ApiCase(
      name: 'rankTop',
      invoke: (api) => api.rankTop(),
      method: 'GET',
      path: '/rank/top',
      query: const {},
    ),
    _ApiCase(
      name: 'rankVol 默认',
      invoke: (api) => api.rankVol(),
      method: 'GET',
      path: '/rank/vol',
      query: const {'rank_id': 0},
    ),
    _ApiCase(
      name: 'rankVol 显式',
      invoke: (api) => api.rankVol(rankId: 6666, rankCid: 2),
      method: 'GET',
      path: '/rank/vol',
      query: const {'rank_id': 6666, 'rank_cid': 2},
    ),
    _ApiCase(
      name: 'audioInfo',
      invoke: (api) => api.audioInfo('H1'),
      method: 'GET',
      path: '/audio',
      query: const {'hash': 'H1'},
    ),
    _ApiCase(
      name: 'audioRelated 默认',
      invoke: (api) => api.audioRelated(9001),
      method: 'GET',
      path: '/audio/related',
      query: const {
        'album_audio_id': 9001,
        'page': 1,
        'pagesize': 30,
        'sort': 'all',
        'type': 0,
        'show_type': 0,
        'show_detail': true,
      },
    ),
    _ApiCase(
      name: 'audioRelated 显式',
      invoke: (api) => api.audioRelated(
        9001,
        page: 2,
        pageSize: 10,
        sort: 'hot',
        type: 1,
        showType: 2,
        showDetail: false,
      ),
      method: 'GET',
      path: '/audio/related',
      query: const {
        'album_audio_id': 9001,
        'page': 2,
        'pagesize': 10,
        'sort': 'hot',
        'type': 1,
        'show_type': 2,
        'show_detail': false,
      },
    ),
    _ApiCase(
      name: 'audioAccompanyMatching 默认',
      invoke: (api) => api.audioAccompanyMatching('H1'),
      method: 'GET',
      path: '/audio/accompany/matching',
      query: const {'hash': 'H1'},
    ),
    _ApiCase(
      name: 'audioAccompanyMatching 显式',
      invoke: (api) =>
          api.audioAccompanyMatching('H1', mixId: 5, fileName: 'a.mp3'),
      method: 'GET',
      path: '/audio/accompany/matching',
      query: const {'hash': 'H1', 'mixId': 5, 'fileName': 'a.mp3'},
    ),
    _ApiCase(
      name: 'audioMatch PCM 自动 base64 到 query.pcm',
      invoke: (api) => api.audioMatch([1, 2, 3, 4]),
      method: 'POST',
      path: '/audio/match',
      query: const {'pcm': 'AQIDBA=='},
    ),
    _ApiCase(
      name: 'audioKtvTotal 默认',
      invoke: (api) => api.audioKtvTotal(),
      method: 'GET',
      path: '/audio/ktv/total',
      query: const {'songId': 0},
    ),
    _ApiCase(
      name: 'audioKtvTotal 显式',
      invoke: (api) => api.audioKtvTotal(
        songId: 123,
        songHash: 'H1',
        singerName: 'S1',
      ),
      method: 'GET',
      path: '/audio/ktv/total',
      query: const {'songId': 123, 'songHash': 'H1', 'singerName': 'S1'},
    ),
    _ApiCase(
      name: 'songRanking',
      invoke: (api) => api.songRanking('9001'),
      method: 'GET',
      path: '/song/ranking',
      query: const {'album_audio_id': '9001'},
    ),
    _ApiCase(
      name: 'songRankingFilter 默认',
      invoke: (api) => api.songRankingFilter('9001'),
      method: 'GET',
      path: '/song/ranking/filter',
      query: const {'album_audio_id': '9001', 'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'songRankingFilter 显式',
      invoke: (api) =>
          api.songRankingFilter('9001', page: 2, pageSize: 10),
      method: 'GET',
      path: '/song/ranking/filter',
      query: const {'album_audio_id': '9001', 'page': 2, 'pagesize': 10},
    ),
    _ApiCase(
      name: 'kmrAudioMv 默认',
      invoke: (api) => api.kmrAudioMv('9001,9002'),
      method: 'GET',
      path: '/kmr/audio/mv',
      query: const {'album_audio_id': '9001,9002'},
    ),
    _ApiCase(
      name: 'kmrAudioMv 显式',
      invoke: (api) => api.kmrAudioMv('9001,9002', fields: 'hash,name'),
      method: 'GET',
      path: '/kmr/audio/mv',
      query: const {'album_audio_id': '9001,9002', 'fields': 'hash,name'},
    ),
    _ApiCase(
      name: 'kmrAudio 默认',
      invoke: (api) => api.kmrAudio('9001,9002'),
      method: 'GET',
      path: '/kmr/audio',
      query: const {'album_audio_id': '9001,9002'},
    ),
    _ApiCase(
      name: 'kmrAudio 显式',
      invoke: (api) => api.kmrAudio('9001,9002', fields: 'hash,name'),
      method: 'GET',
      path: '/kmr/audio',
      query: const {'album_audio_id': '9001,9002', 'fields': 'hash,name'},
    ),
    _ApiCase(
      name: 'privilegeLite 默认',
      invoke: (api) => api.privilegeLite('H1'),
      method: 'GET',
      path: '/privilege/lite',
      query: const {'hash': 'H1'},
    ),
    _ApiCase(
      name: 'privilegeLite 显式',
      invoke: (api) => api.privilegeLite('H1', albumIds: '1,2'),
      method: 'GET',
      path: '/privilege/lite',
      query: const {'hash': 'H1', 'album_id': '1,2'},
    ),
    _ApiCase(
      name: 'songImages 默认 count=5',
      invoke: (api) => api.songImages('H1'),
      method: 'GET',
      path: '/images',
      query: const {'hash': 'H1', 'count': 5},
    ),
    _ApiCase(
      name: 'songImages 显式',
      invoke: (api) => api.songImages(
        'H1',
        albumIds: '1',
        albumAudioIds: '2',
        count: 10,
      ),
      method: 'GET',
      path: '/images',
      query: const {
        'hash': 'H1',
        'album_id': '1',
        'album_audio_id': '2',
        'count': 10,
      },
    ),
    _ApiCase(
      name: 'audioImages 默认 count=5',
      invoke: (api) => api.audioImages('H1'),
      method: 'GET',
      path: '/images/audio',
      query: const {'hash': 'H1', 'count': 5},
    ),
    _ApiCase(
      name: 'audioImages 显式',
      invoke: (api) => api.audioImages(
        'H1',
        audioIds: '1',
        albumAudioIds: '2',
        fileNames: 'a.mp3',
        count: 8,
      ),
      method: 'GET',
      path: '/images/audio',
      query: const {
        'hash': 'H1',
        'audio_id': '1',
        'album_audio_id': '2',
        'filename': 'a.mp3',
        'count': 8,
      },
    ),
    _ApiCase(
      name: 'songUrlNew 默认',
      invoke: (api) => api.songUrlNew('H1'),
      method: 'GET',
      path: '/song/url/new',
      query: const {'hash': 'H1', 'free_part': false},
    ),
    _ApiCase(
      name: 'songUrlNew 显式',
      invoke: (api) =>
          api.songUrlNew('H1', albumAudioId: '99', freePart: true),
      method: 'GET',
      path: '/song/url/new',
      query: const {'hash': 'H1', 'album_audio_id': '99', 'free_part': true},
    ),

    // ----- youth -----
    _ApiCase(
      name: 'youthChannelAll 默认',
      invoke: (api) => api.youthChannelAll(),
      method: 'GET',
      path: '/youth/channel/all',
      query: const {'page': 1, 'pagesize': 30},
    ),
    _ApiCase(
      name: 'youthChannelAll 显式',
      invoke: (api) => api.youthChannelAll(page: 2, pageSize: 10),
      method: 'GET',
      path: '/youth/channel/all',
      query: const {'page': 2, 'pagesize': 10},
    ),
    _ApiCase(
      name: 'youthChannelAmway',
      invoke: (api) => api.youthChannelAmway('G1'),
      method: 'GET',
      path: '/youth/channel/amway',
      query: const {'global_collection_id': 'G1'},
    ),
    _ApiCase(
      name: 'youthChannelDetail POST query',
      invoke: (api) => api.youthChannelDetail('G1,G2'),
      method: 'POST',
      path: '/youth/channel/detail',
      query: const {'global_collection_id': 'G1,G2'},
    ),
    _ApiCase(
      name: 'youthChannelSimilar POST query',
      invoke: (api) => api.youthChannelSimilar('C1'),
      method: 'POST',
      path: '/youth/channel/similar',
      query: const {'channel_id': 'C1'},
    ),
    _ApiCase(
      name: 'youthChannelSongs 默认',
      invoke: (api) => api.youthChannelSongs('G1'),
      method: 'GET',
      path: '/youth/channel/song',
      query: const {
        'global_collection_id': 'G1',
        'page': 1,
        'pagesize': 30,
      },
    ),
    _ApiCase(
      name: 'youthChannelSongs 显式',
      invoke: (api) =>
          api.youthChannelSongs('G1', page: 2, pageSize: 10),
      method: 'GET',
      path: '/youth/channel/song',
      query: const {
        'global_collection_id': 'G1',
        'page': 2,
        'pagesize': 10,
      },
    ),
    _ApiCase(
      name: 'youthChannelSongDetail',
      invoke: (api) => api.youthChannelSongDetail('G1', 'F1'),
      method: 'GET',
      path: '/youth/channel/song/detail',
      query: const {'global_collection_id': 'G1', 'fileid': 'F1'},
    ),
    _ApiCase(
      name: 'youthChannelSub 默认 t=1',
      invoke: (api) => api.youthChannelSub('G1'),
      method: 'POST',
      path: '/youth/channel/sub',
      query: const {'global_collection_id': 'G1', 't': 1},
      viaEnvelope: true,
    ),
    _ApiCase(
      name: 'youthChannelSub 取消订阅 t=0',
      invoke: (api) => api.youthChannelSub('G1', t: 0),
      method: 'POST',
      path: '/youth/channel/sub',
      query: const {'global_collection_id': 'G1', 't': 0},
      viaEnvelope: true,
    ),
    _ApiCase(
      name: 'youthDynamic',
      invoke: (api) => api.youthDynamic(),
      method: 'GET',
      path: '/youth/dynamic',
      query: const {},
    ),
    _ApiCase(
      name: 'youthDynamicRecent',
      invoke: (api) => api.youthDynamicRecent(),
      method: 'GET',
      path: '/youth/dynamic/recent',
      query: const {},
    ),
    _ApiCase(
      name: 'youthListenSong 默认 mixsongid=666075191',
      invoke: (api) => api.youthListenSong(),
      method: 'POST',
      path: '/youth/listen/song',
      query: const {'mixsongid': 666075191},
      viaEnvelope: true,
    ),
    _ApiCase(
      name: 'youthListenSong 显式',
      invoke: (api) => api.youthListenSong(mixSongId: 123),
      method: 'POST',
      path: '/youth/listen/song',
      query: const {'mixsongid': 123},
      viaEnvelope: true,
    ),
    _ApiCase(
      name: 'youthUnionVip',
      invoke: (api) => api.youthUnionVip(),
      method: 'GET',
      path: '/youth/union/vip',
      query: const {},
    ),
    _ApiCase(
      name: 'youthUserSongs 默认',
      invoke: (api) => api.youthUserSongs(),
      method: 'GET',
      path: '/youth/user/song',
      query: const {'page': 1, 'pagesize': 30, 'type': 0},
    ),
    _ApiCase(
      name: 'youthUserSongs 显式',
      invoke: (api) => api.youthUserSongs(
        userId: 'U1',
        page: 2,
        pageSize: 10,
        listType: 2,
      ),
      method: 'GET',
      path: '/youth/user/song',
      query: const {
        'userid': 'U1',
        'page': 2,
        'pagesize': 10,
        'type': 2,
      },
    ),
    _ApiCase(
      name: 'youthVip',
      invoke: (api) => api.youthVip(),
      method: 'POST',
      path: '/youth/vip',
      query: const {},
      viaEnvelope: true,
    ),
  ];
}

void main() {
  group('MusicApi 全路由覆盖', () {
    for (final c in _buildCases()) {
      test('${c.name} -> ${c.method} ${c.path}', () async {
        final client = _RecordingClient(c.response ?? _okResponse);
        final api = MusicApi(client);

        await c.invoke(api);

        expect(client.calls, hasLength(1));
        final call = client.calls.single;
        expect(call.method, c.method);
        expect(call.path, c.path);
        expect(call.query, c.query);
        expect(call.viaEnvelope, c.viaEnvelope);
      });
    }

    test('audioMatch 对任意二进制 PCM 做标准 base64 编码', () async {
      final client = _RecordingClient(_okResponse);
      final api = MusicApi(client);
      final pcm = <int>[0, 1, 2, 127, 128, 250, 255];

      await api.audioMatch(pcm);

      expect(client.calls.single.method, 'POST');
      expect(client.calls.single.path, '/audio/match');
      expect(client.calls.single.query, {'pcm': base64Encode(pcm)});
      expect(client.calls.single.viaEnvelope, isFalse);
    });

    test('registerDev 兼容 bool / data 包裹 / 字符串', () async {
      final client = _RecordingClient(true);
      final api = MusicApi(client);

      expect(await api.registerDev(), isTrue);
      expect(client.calls.single.method, 'GET');
      expect(client.calls.single.path, '/register/dev');

      client.response = {
        'status': 1,
        'error_code': 0,
        'data': true,
      };
      expect(await api.registerDev(), isTrue);

      client.response = {'data': false};
      expect(await api.registerDev(), isFalse);

      client.response = false;
      expect(await api.registerDev(), isFalse);

      client.response = 'true';
      expect(await api.registerDev(), isTrue);
    });

    test('写操作失败信封抛 ApiException（保留错误码与消息）', () async {
      final writers = <(String, Future<dynamic> Function(MusicApi))>[
        ('youthChannelSub', (api) => api.youthChannelSub('G1')),
        ('youthChannelSub 取消', (api) => api.youthChannelSub('G1', t: 0)),
        ('youthListenSong', (api) => api.youthListenSong()),
        ('youthVip', (api) => api.youthVip()),
      ];
      for (final (name, invoke) in writers) {
        final client = _RecordingClient({
          'status': 0,
          'error_code': 40001,
          'msg': '服务拒绝',
        });
        final api = MusicApi(client);

        await expectLater(
          invoke(api),
          throwsA(
            isA<ApiException>()
                .having((e) => e.statusCode, 'statusCode', 40001)
                .having((e) => e.message, 'message', contains('服务拒绝')),
          ),
          reason: name,
        );
        expect(client.calls.single.viaEnvelope, isTrue);
      }
    });

    test('写操作成功信封正常返回 map', () async {
      final client = _RecordingClient(_okResponse);
      final api = MusicApi(client);

      expect(await api.youthChannelSub('G1'), _okResponse);
      expect(await api.youthListenSong(), _okResponse);
      expect(await api.youthVip(), _okResponse);
      expect(client.calls.every((call) => call.viaEnvelope), isTrue);
    });
  });
}
