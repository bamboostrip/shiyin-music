// 真实 MusicApi + Fake ApiClientInterface 解包链路：
// 模拟真实通道把 {status, data} 解包成根（Map 原样、List 变裸数组，MusicApi
// 再包成 {'data': [...]}），失败信封原样保留；覆盖视频 / 长音频 / IP / 场景 /
// 主题五类全部媒体目录接口的请求路径、查询参数与解析器衔接。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/media_extras.dart';
import 'package:shiyin_music/models/song_extras.dart'
    show parseVideoDetailHash, parseVideoUrl;
import 'package:shiyin_music/services/music_api.dart';

class _RecordingClient extends Fake implements ApiClientInterface {
  _RecordingClient(this.handler);

  final Future<dynamic> Function(String path) handler;
  final List<Map<String, Object?>> requests = [];

  @override
  String? token;

  @override
  String? t1;

  @override
  String? sessionId;

  @override
  Future<dynamic> get(
    String path, [
    Map<String, Object?> query = const {},
  ]) async {
    requests.add({'method': 'GET', 'path': path, 'query': Map<String, Object?>.of(query)});
    return handler(path);
  }

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) => get(path, query);

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    requests.add({'method': 'POST', 'path': path, 'query': Map<String, Object?>.of(query)});
    return handler(path);
  }

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => post(path, query: query, body: body);

  @override
  void close() {}
}

void main() {
  late _RecordingClient client;
  late MusicApi api;

  setUp(() {
    final responses = <String, dynamic>{
      // 视频：detail 为裸数组（解包后），url 为裸 Map（已解包 data 根）
      '/video/detail': [
        {
          'video_id': 'V1',
          'video_name': '真实视频',
          'hash': 'VHASH1',
          'sizable_cover': 'https://img.example/{size}/v.jpg',
        },
      ],
      '/video/url': {
        'url': 'https://cdn.example/video.mp4',
        'backup_url': 'https://cdn.example/video_bak.mp4',
      },
      // 长音频
      '/longaudio/album/detail': {
        'album_id': 'A1',
        'album_name': '真实长音频',
        'author_name': '主播甲',
        'intro': '长音频简介',
        'sizable_cover': 'https://img.example/a1.jpg',
        'category': '有声书',
        'audio_count': 2,
      },
      '/longaudio/album/audios': {
        'info': [
          {
            'audio_id': 'au1',
            'audio_name': '第一章',
            'hash': 'AH1',
            'timelen': 60000,
            'author_name': '主播甲',
          },
          {
            'audio_id': 'au2',
            'audio_name': '第二章',
            'hash': 'AH2',
            'timelen': 90000,
            'author_name': '主播甲',
          },
        ],
        'total': 2,
      },
      '/longaudio/daily/recommend': [
        {
          'album_id': 'DA1',
          'album_name': '每日听书',
          'author_name': '主播甲',
          'cover': 'https://img.example/da1.jpg',
        },
      ],
      '/longaudio/rank/recommend': [
        {
          'card_name': '热播榜',
          'album_list': [
            {'album_id': 'RA1', 'album_name': '榜单听书'},
          ],
        },
      ],
      '/longaudio/vip/recommend': {
        'status': 0,
        'err_code': 20010,
        'error': '会员推荐不可用',
        'data': <String, dynamic>{},
      },
      '/longaudio/week/recommend': {'data': <dynamic>[]},
      // IP
      '/ip/zone': {
        'list': [
          {
            'zone_id': 'Z1',
            'zone_name': '真实专区',
            'zone_icon': 'https://img.example/z1.png',
          },
        ],
      },
      '/ip/zone/home': {
        'zone_id': 'Z1',
        'zone_name': '真实专区',
        'ip_list': [
          {
            'ip_id': 'IP1',
            'ip_name': '真实 IP',
            'cover': 'https://img.example/ip1.jpg',
          },
        ],
      },
      '/ip/detail': [
        {'ip_id': 'IP1', 'ip_name': '真实 IP 详情', 'intro': 'IP 简介'},
      ],
      '/ip': {
        'info': [
          {
            'songname': 'IP 歌曲',
            'author_name': '歌手',
            'hash': 'IPSH',
            'mixsongid': 'M1',
          },
        ],
        'total': 1,
      },
      '/ip/playlist': {
        'info': [
          {
            'specialid': 'SP1',
            'global_collection_id': 'G1',
            'specialname': 'IP 歌单',
            'songcount': 5,
            'nickname': '编辑',
          },
        ],
      },
      // 场景
      '/scene/lists': [
        {
          'scene_id': 'SC1',
          'scene_name': '睡前',
          'scene_icon': 'https://img.example/sc1.png',
        },
      ],
      '/scene/module': {
        'scene_id': 'SC1',
        'scene_name': '睡前',
        'modules': [
          {
            'module_id': 'MO1',
            'module_name': '轻音乐',
            'module_icon': 'https://img.example/mo1.png',
          },
        ],
      },
      '/scene/module/info': {
        'module_id': 'MO1',
        'module_name': '轻音乐',
        'tags': [
          {'id': 1, 'name': '全部轻音'},
          {'tag_id': '2', 'tag_name': '钢琴'},
        ],
      },
      '/scene/audio/list': {
        'info': [
          {'audio_id': 'SA1', 'audio_name': '场景音频', 'hash': 'SAH1'},
        ],
      },
      '/scene/collection/list': {
        'info': [
          {'specialid': 'CSP1', 'specialname': '场景合集歌单', 'songcount': 7},
        ],
      },
      '/scene/lists/v2': {
        'list': [
          {
            'id': 'F1',
            'content': '讨论正文',
            'user_name': '小明',
            'like_count': 3,
          },
        ],
      },
      '/scene/music': {
        'info': [
          {'songname': '场景推荐', 'author_name': '歌手', 'hash': 'SMH1'},
        ],
      },
      '/scene/video/list': {
        'info': [
          {'video_id': 'SV1', 'video_name': '场景视频', 'hash': 'SVH1'},
        ],
      },
      // 主题
      '/theme/playlist': {
        'info': [
          {
            'theme_id': 'T1',
            'theme_name': '治愈主题',
            'theme_pic': 'https://img.example/t1.jpg',
            'song_count': 2,
          },
        ],
      },
      '/theme/playlist/track': {
        'song_ids': [101, 102],
      },
      '/theme/music': {
        'info': [
          {'songname': '主题歌曲一', 'author_name': 'A', 'hash': 'TH1'},
          {'songname': '主题歌曲二', 'author_name': 'B', 'hash': 'TH2'},
        ],
      },
      '/theme/music/detail': {
        'theme_id': 'T1',
        'theme_name': '治愈主题',
        'songs': [
          {'songname': '主题详情歌曲', 'author_name': 'C', 'hash': 'TDH1'},
        ],
      },
    };
    client = _RecordingClient((path) async {
      final response = responses[path];
      if (response == null) return <String, dynamic>{};
      return response;
    });
    api = MusicApi(client);
  });

  Map<String, Object?> queryOf(String path, {String? type}) {
    final matches = client.requests.where((request) {
      if (request['path'] != path) return false;
      if (type != null && request['query'] is Map) {
        return (request['query'] as Map)['type'] == type;
      }
      return true;
    }).toList();
    expect(matches, isNotEmpty, reason: '未请求 $path');
    return matches.first['query']! as Map<String, Object?>;
  }

  test('视频：videoDetail 裸数组 → 取 hash → videoUrl → 取外部地址', () async {
    final detailRaw = await api.videoDetail('V1');
    expect(detailRaw['data'], isA<List>());
    expect(parseVideoDetailHash(detailRaw), 'VHASH1');
    final videos = parseMediaVideos(detailRaw);
    expect(videos.failed, isFalse);
    expect(videos.data!.single.title, '真实视频');
    expect(videos.data!.single.coverUrl, 'https://img.example/480/v.jpg');

    final urlRaw = await api.videoUrl('VHASH1');
    expect(parseVideoUrl(urlRaw), 'https://cdn.example/video.mp4');

    expect(queryOf('/video/detail'), {'id': 'V1'});
    expect(queryOf('/video/url'), {'hash': 'VHASH1'});
  });

  test('长音频：专辑详情 / 分页曲目 / 四个推荐板块（含失败与空数据区分）', () async {
    final detail = parseMediaAlbumDetail(
      await api.longAudioAlbumDetail('A1'),
      fallbackId: 'A1',
    );
    expect(detail.failed, isFalse);
    expect(detail.data!.title, '真实长音频');
    expect(detail.data!.author, '主播甲');
    expect(detail.data!.trackCount, 2);

    final audiosRaw = await api.longAudioAlbumAudios('A1', page: 2, pageSize: 15);
    final songs = parseMediaSongResult(audiosRaw);
    expect(songs.failed, isFalse);
    expect(songs.data!.map((song) => song.hash), ['AH1', 'AH2']);
    expect(songs.data!.first.duration, const Duration(seconds: 60));
    expect(songs.data!.first.albumAudioId, 'au1');
    expect(mediaResponseTotal(audiosRaw), 2);

    final daily = parseMediaAlbums(
      await api.longAudioDailyRecommend(page: 1, pageSize: 12),
    );
    expect(daily.failed, isFalse);
    expect(daily.data!.single.id, 'DA1');
    expect(daily.data!.single.title, '每日听书');

    final rank = parseMediaAlbums(await api.longAudioRankRecommend());
    expect(rank.failed, isFalse);
    expect(rank.data!.single.id, 'RA1');

    final vip = parseMediaAlbums(await api.longAudioVipRecommend());
    expect(vip.failed, isTrue);
    expect(vip.error, '会员推荐不可用');

    final week = parseMediaAlbums(await api.longAudioWeekRecommend());
    expect(week.failed, isFalse);
    expect(week.data, isEmpty);

    expect(queryOf('/longaudio/album/detail'), {'album_id': 'A1'});
    expect(queryOf('/longaudio/album/audios'), {
      'album_id': 'A1',
      'page': 2,
      'pagesize': 15,
    });
    expect(queryOf('/longaudio/daily/recommend'), {'page': 1, 'pagesize': 12});
  });

  test('IP：专区 / 专区首页 / 详情 / 资源（裸数组与 info 包裹）/ 歌单', () async {
    final zones = parseMediaIps(await api.ipZone());
    expect(zones.failed, isFalse);
    expect(zones.data!.single.id, 'Z1');
    expect(zones.data!.single.title, '真实专区');
    expect(zones.data!.single.coverUrl, 'https://img.example/z1.png');

    final home = parseMediaIpZoneHome(await api.ipZoneHome('Z1'));
    expect(home.failed, isFalse);
    expect(home.data!.zone!.title, '真实专区');
    expect(home.data!.ips.single.id, 'IP1');

    final detail = parseMediaIpDetail(
      await api.ipDetail('IP1'),
      fallbackId: 'IP1',
    );
    expect(detail.failed, isFalse);
    expect(detail.data!.title, '真实 IP 详情');
    expect(detail.data!.intro, 'IP 简介');

    final audiosRaw = await api.ipResources('IP1', type: 'audios', page: 1, pageSize: 20);
    final audios = parseMediaSongResult(audiosRaw);
    expect(audios.failed, isFalse);
    expect(audios.data!.single.hash, 'IPSH');
    expect(audios.data!.single.albumAudioId, 'M1');
    expect(mediaResponseTotal(audiosRaw), 1);

    final playlists = parseMediaPlaylists(
      await api.ipPlaylist('IP1', page: 1, pageSize: 20),
    );
    expect(playlists.failed, isFalse);
    final playlist = playlists.data!.single;
    expect(playlist.id, 'SP1');
    expect(playlist.globalId, 'G1');
    expect(playlist.title, 'IP 歌单');
    expect(playlist.songCount, 5);

    expect(queryOf('/ip/zone'), isEmpty);
    expect(queryOf('/ip/zone/home'), {'id': 'Z1'});
    expect(queryOf('/ip/detail'), {'id': 'IP1'});
    expect(queryOf('/ip', type: 'audios'), {
      'id': 'IP1',
      'type': 'audios',
      'page': 1,
      'pagesize': 20,
    });
    expect(queryOf('/ip/playlist'), {'id': 'IP1', 'page': 1, 'pagesize': 20});
  });

  test('场景：分类 / 模块 / 标签 / 音频 / 合集 / 讨论区 / 推荐 / 视频', () async {
    final scenes = parseMediaScenes(await api.sceneLists());
    expect(scenes.failed, isFalse);
    expect(scenes.data!.single.id, 'SC1');
    expect(scenes.data!.single.title, '睡前');

    final modules = parseMediaSceneModules(await api.sceneModule('SC1'));
    expect(modules.failed, isFalse);
    expect(modules.data!.single.id, 'MO1');
    expect(modules.data!.single.title, '轻音乐');

    final info = parseMediaSceneModuleInfo(
      await api.sceneModuleInfo('SC1', 'MO1'),
    );
    expect(info.failed, isFalse);
    expect(info.data!.module!.title, '轻音乐');
    expect(info.data!.tags.map((tag) => tag.name), ['全部轻音', '钢琴']);

    final audios = parseMediaSongResult(
      await api.sceneAudioList(
        'SC1',
        moduleId: 'MO1',
        tag: '2',
        page: 1,
        pageSize: 30,
      ),
    );
    expect(audios.failed, isFalse);
    expect(audios.data!.single.hash, 'SAH1');

    final collections = parseMediaPlaylists(
      await api.sceneCollectionList(page: 1, pageSize: 10),
    );
    expect(collections.failed, isFalse);
    expect(collections.data!.single.id, 'CSP1');

    final feed = parseMediaSceneFeed(
      await api.sceneListsV2('SC1', page: 1, pageSize: 10, sort: 'hot'),
    );
    expect(feed.failed, isFalse);
    expect(feed.data!.single.content, '讨论正文');
    expect(feed.data!.single.author, '小明');

    final music = parseMediaSongResult(
      await api.sceneMusic('SC1', page: 1, pageSize: 10),
    );
    expect(music.failed, isFalse);
    expect(music.data!.single.hash, 'SMH1');

    final videos = parseMediaVideos(
      await api.sceneVideoList(page: 1, pageSize: 10),
    );
    expect(videos.failed, isFalse);
    expect(videos.data!.single.hash, 'SVH1');

    expect(queryOf('/scene/lists'), isEmpty);
    expect(queryOf('/scene/module'), {'id': 'SC1'});
    expect(queryOf('/scene/module/info'), {'id': 'SC1', 'module_id': 'MO1'});
    expect(queryOf('/scene/audio/list'), {
      'id': 'SC1',
      'module_id': 'MO1',
      'tag': '2',
      'page': 1,
      'pagesize': 30,
    });
    expect(queryOf('/scene/collection/list'), {'page': 1, 'pagesize': 10});
    expect(queryOf('/scene/lists/v2'), {
      'id': 'SC1',
      'page': 1,
      'pagesize': 10,
      'sort': 'hot',
    });
    expect(queryOf('/scene/music'), {'id': 'SC1', 'page': 1, 'pagesize': 10});
    expect(queryOf('/scene/video/list'), {'page': 1, 'pagesize': 10});
  });

  test('主题：主题歌单 → 曲目 id → themeMusic 换详情 → 主题音乐详情', () async {
    final themes = parseMediaThemes(await api.themePlaylists());
    expect(themes.failed, isFalse);
    expect(themes.data!.single.id, 'T1');
    expect(themes.data!.single.title, '治愈主题');
    expect(themes.data!.single.coverUrl, 'https://img.example/t1.jpg');

    final trackRaw = await api.themePlaylistTrack('T1');
    final ids = extractMediaIds(trackRaw);
    expect(ids, ['101', '102']);

    final musicRaw = await api.themeMusic(ids.join(','));
    final songs = parseMediaSongs(musicRaw);
    expect(songs.map((song) => song.hash), ['TH1', 'TH2']);

    final detail = parseThemeMusicDetail(
      await api.themeMusicDetail('T1'),
      fallbackId: 'T1',
    );
    expect(detail.failed, isFalse);
    expect(detail.data!.theme!.title, '治愈主题');
    expect(detail.data!.songs.single.hash, 'TDH1');

    expect(queryOf('/theme/playlist'), isEmpty);
    expect(queryOf('/theme/playlist/track'), {'theme_id': 'T1'});
    expect(queryOf('/theme/music'), {'ids': '101,102'});
    expect(queryOf('/theme/music/detail'), {'id': 'T1'});
  });

  test('失败信封经真实 MusicApi 原样保留（不抛异常），解析器判 failed', () async {
    final failureClient = _RecordingClient((path) async {
      if (path == '/ip/zone') {
        return {
          'status': 0,
          'errcode': 20028,
          'error': 'IP 专区维护中',
          'data': <String, dynamic>{},
        };
      }
      return <String, dynamic>{};
    });
    final failureApi = MusicApi(failureClient);
    final raw = await failureApi.ipZone();
    expect(raw['status'], 0);
    expect(raw['data'], isEmpty);
    final parsed = parseMediaIps(raw);
    expect(parsed.failed, isTrue);
    expect(parsed.error, 'IP 专区维护中');
  });
}
