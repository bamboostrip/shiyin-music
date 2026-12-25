// 媒体目录容错解析模型单测：
// - 信封成功/失败口径（status 1/200 或缺省 + err_code 等为 0 或缺省）；
// - 视频 / 歌曲 / 长音频专辑 / 歌单 / IP / 场景 / 主题 的多种真实形态
//   （裸 List、{'data': [...]}、data.info、卡片内嵌列表、字段字符串/数字混用）；
// - 失败信封返回 failed，空数据返回空集合（区分「失败」与「空」）；
// - 图片 {size} 占位符经 normalizeImageUrl 替换；歌曲映射兼容嵌套字段。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/media_extras.dart';

Map<String, dynamic> _failureEnvelope({String error = '上游风控'}) => {
  'status': 0,
  'errcode': 20010,
  'error': error,
  'data': <String, dynamic>{},
};

void main() {
  group('信封与通用工具', () {
    test('成功信封口径与 MusicApi._ensureWriteSuccess 一致', () {
      expect(isMediaEnvelopeSuccess({}), isTrue);
      expect(isMediaEnvelopeSuccess({'status': 1, 'data': []}), isTrue);
      expect(isMediaEnvelopeSuccess({'status': '200', 'err_code': '0'}), isTrue);
      expect(isMediaEnvelopeSuccess({'errorCode': 0, 'errCode': 0}), isTrue);
      expect(isMediaEnvelopeSuccess({'status': 0, 'data': {}}), isFalse);
      expect(isMediaEnvelopeSuccess({'status': 1, 'err_code': 400}), isFalse);
      expect(isMediaEnvelopeSuccess({'errcode': '1001'}), isFalse);
      expect(isMediaEnvelopeSuccess({'status': 200, 'error_code': 1}), isFalse);
      expect(isMediaEnvelopeSuccess({'err_code': 'abc'}), isFalse);
    });

    test('失败信封错误文案：error 优先，回退错误码/状态码', () {
      expect(mediaEnvelopeError(_failureEnvelope()), '上游风控');
      expect(
        mediaEnvelopeError({'status': 0, 'err_code': 115}),
        '115',
      );
      expect(mediaEnvelopeError({'status': 0, 'data': {}}), '状态码 0');
      expect(mediaEnvelopeError({'status': 1}), isNull);
    });

    test('总数提取只认明确总数字段，不把当页 count 当总数', () {
      expect(mediaResponseTotal({'data': {'total': 42}}), 42);
      expect(
        mediaResponseTotal({
          'data': {
            'info': [],
            'total_count': '7',
          },
        }),
        7,
      );
      expect(mediaResponseTotal({'totalSize': 9}), 9);
      expect(mediaResponseTotal({'data': {'count': 3}}), isNull);
      expect(mediaResponseTotal({'data': []}), isNull);
      expect(mediaResponseTotal({'data': {'paging': {'total': 12}}}), 12);
    });

    test('mediaMetaLine 跳过空值并去重', () {
      expect(mediaMetaLine(['作者', null, ' ', '作者', '12 集']), '作者 · 12 集');
      expect(mediaMetaLine([null, '']), '');
    });
  });

  group('视频解析 parseMediaVideos', () {
    test('裸列表 / data 包裹 / 分辨率盒子 hash / 去重 / 图片占位符替换', () {
      final json = <String, dynamic>{
        'data': [
          {
            'video_id': 1001,
            'video_name': '视频一',
            'hash': 'H1',
            'author_name': '作者甲',
            'cover': 'https://img.example/{size}/v1.jpg',
            'timelen': 185000,
            'play_count': '2300',
            'tag': 'MV',
          },
          {
            'video_id': '1002',
            'video_name': '盒子视频',
            'sizable_cover': 'https://img.example/v2_{size}.jpg',
            'h264': {'fhd_hash': 'H264H', 'hd_hash': 'HDH'},
            'duration': 95,
            'singer': '作者乙',
          },
          // 与第一条同 hash：去重
          {'video_id': '1003', 'video_name': '视频一重复', 'hash': 'H1'},
          // 无效条目（无 id / hash / 明确视频名）
          {'cover': 'https://img.example/x.jpg'},
        ],
      };
      final result = parseMediaVideos(json);
      expect(result.failed, isFalse);
      final videos = result.data!;
      expect(videos, hasLength(2));
      final first = videos.first;
      expect(first.id, '1001');
      expect(first.hash, 'H1');
      expect(first.title, '视频一');
      expect(first.author, '作者甲');
      expect(first.coverUrl, 'https://img.example/480/v1.jpg');
      expect(first.duration, const Duration(seconds: 185));
      expect(first.playCount, 2300);
      expect(first.tag, 'MV');
      final second = videos[1];
      expect(second.id, '1002');
      expect(second.hash, 'H264H');
      expect(second.coverUrl, 'https://img.example/v2_480.jpg');
      expect(second.duration, const Duration(seconds: 95));
      expect(second.author, '作者乙');
    });

    test('伪装成普通 Map 的卡片内嵌 video_list 也能收集', () {
      final json = {
        'status': 1,
        'data': {
          'card_name': '推荐视频卡',
          'video_list': [
            {'video_id': 'v2', 'video_name': '卡片内视频', 'hash': 'H2'},
          ],
        },
      };
      final parsed = parseMediaVideos(json);
      expect(parsed.failed, isFalse);
      expect(parsed.data!.single.title, '卡片内视频');
      expect(parsed.data!.single.hash, 'H2');
    });

    test('失败信封返回 failed，空数据返回空列表而非失败', () {
      final failed = parseMediaVideos(_failureEnvelope());
      expect(failed.failed, isTrue);
      expect(failed.error, '上游风控');
      final empty = parseMediaVideos({'data': []});
      expect(empty.failed, isFalse);
      expect(empty.data, isEmpty);
    });
  });

  group('歌曲映射 mediaSongFromJson / parseMediaSongs', () {
    test('扁平字段歌曲', () {
      final song = mediaSongFromJson({
        'songname': '歌手甲 - 平铺歌',
        'author_name': '歌手甲',
        'hash': 'HS1',
        'album_audio_id': 'aa1',
        'album_id': 'al1',
        'album_name': '专辑一',
        'sizable_cover': 'https://img.example/{size}/c.jpg',
        'timelen': 245000,
      });
      expect(song, isNotNull);
      expect(song!.id, 'aa1');
      expect(song.albumAudioId, 'aa1');
      expect(song.title, '平铺歌');
      expect(song.artist, '歌手甲');
      expect(song.hash, 'HS1');
      expect(song.albumId, 'al1');
      expect(song.albumName, '专辑一');
      expect(song.coverUrl, 'https://img.example/480/c.jpg');
      expect(song.duration, const Duration(seconds: 245));
    });

    test('嵌套 base/audio_info/album_info 歌曲（只产出一条，不把 audio_info 误当歌曲）', () {
      final json = {
        'data': [
          {
            'songname': '歌手乙 - 嵌套歌',
            'base': {'author_name': '歌手乙', 'album_id': 'al2'},
            'audio_info': {
              'hash': 'HN',
              'duration': 200000,
              'hash_128': 'HN128',
            },
            'album_info': {
              'album_name': '嵌套专辑',
              'sizable_cover': 'https://img.example/nested_{size}.jpg',
            },
          },
        ],
      };
      final songs = parseMediaSongs(json);
      expect(songs, hasLength(1));
      final song = songs.single;
      expect(song.hash, 'HN');
      expect(song.title, '嵌套歌');
      expect(song.artist, '歌手乙');
      expect(song.albumId, 'al2');
      expect(song.albumName, '嵌套专辑');
      expect(song.duration, const Duration(seconds: 200));
      expect(song.coverUrl, 'https://img.example/nested_480.jpg');
    });

    test('搜索式字段 OriSongName/Suffix/FileHash/Duration/Image', () {
      final song = mediaSongFromJson({
        'OriSongName': '晴天',
        'Suffix': '(Live)',
        'SingerName': '周杰伦',
        'FileHash': 'HSEARCH',
        'Duration': '269',
        'Image': 'https://img.example/search.jpg',
        'MixSongID': 'mix1',
      });
      expect(song, isNotNull);
      expect(song!.title, '晴天 (Live)');
      expect(song.rawTitle, '晴天 (Live)');
      expect(song.hash, 'HSEARCH');
      expect(song.albumAudioId, 'mix1');
      expect(song.duration, const Duration(seconds: 269));
      expect(song.coverUrl, 'https://img.example/search.jpg');
    });

    test('无 hash 歌曲仍可解析（供 UI 置灰降级），仅标题的包装卡片不误判为歌曲', () {
      final json = {
        'data': [
          {'audio_id': '9', 'audio_name': '下架曲', 'author_name': '歌手丙'},
          {
            'title': '卡片包装',
            'songs': [
              {'songname': '卡片歌曲', 'author_name': '丁', 'hash': 'HCARD'},
            ],
          },
        ],
      };
      final result = parseMediaSongResult(json);
      expect(result.failed, isFalse);
      final songs = result.data!;
      expect(songs, hasLength(2));
      expect(songs[0].title, '下架曲');
      expect(songs[0].hash, isEmpty);
      expect(songs[1].title, '卡片歌曲');
      expect(songs[1].hash, 'HCARD');
    });

    test('失败信封：parseMediaSongResult failed，parseMediaSongs 返回空', () {
      final result = parseMediaSongResult(_failureEnvelope(error: '无版权'));
      expect(result.failed, isTrue);
      expect(result.error, '无版权');
      expect(parseMediaSongs(_failureEnvelope()), isEmpty);
      final empty = parseMediaSongResult({'data': []});
      expect(empty.failed, isFalse);
      expect(empty.data, isEmpty);
    });
  });

  group('长音频专辑解析 parseMediaAlbums / parseMediaAlbumDetail', () {
    test('data.info 列表 + 排行榜卡片内嵌 album_list', () {
      final json = {
        'data': {
          'info': [
            {
              'album_id': 501,
              'album_name': '深夜电台',
              'author_name': '主播甲',
              'sizable_cover': 'https://img.example/{size}/a1.jpg',
              'intro': '每晚陪你入睡',
              'category': '情感',
              'audio_count': 36,
              'update_time': '2026-12-20',
              'album_tag': ['VIP', '助眠'],
            },
            {
              'album_id': '502',
              'album_name': '历史故事',
              'authors': [
                {'name': '主播乙'},
              ],
              'cover': 'https://img.example/a2.jpg',
            },
          ],
        },
      };
      final result = parseMediaAlbums(json);
      expect(result.failed, isFalse);
      final albums = result.data!;
      expect(albums, hasLength(2));
      expect(albums[0].id, '501');
      expect(albums[0].title, '深夜电台');
      expect(albums[0].author, '主播甲');
      expect(albums[0].coverUrl, 'https://img.example/480/a1.jpg');
      expect(albums[0].intro, '每晚陪你入睡');
      expect(albums[0].category, '情感');
      expect(albums[0].trackCount, 36);
      expect(albums[0].updateTime, '2026-12-20');
      expect(albums[0].isVip, isTrue);
      expect(albums[0].subtitle, contains('36 集'));
      expect(albums[1].author, '主播乙');
    });

    test('卡片内嵌 album_list 也能展开收集并去重', () {
      final json = {
        'data': [
          {
            'card_name': '热播榜',
            'album_list': [
              {'album_id': 'r1', 'album_name': '榜单一', 'author_name': 'A'},
              {'album_id': 'r2', 'album_name': '榜单二', 'author_name': 'B'},
            ],
          },
        ],
      };
      final parsed = parseMediaAlbums(json);
      expect(parsed.failed, isFalse);
      expect(parsed.data!.map((a) => a.id), ['r1', 'r2']);
    });

    test('专辑详情：列表 data、裸 Map + fallbackId、失败信封', () {
      final fromList = parseMediaAlbumDetail({
        'data': [
          {'album_id': 'd1', 'album_name': '详情专辑', 'intro': '详情简介'},
        ],
      });
      expect(fromList.failed, isFalse);
      expect(fromList.data!.title, '详情专辑');

      final bareMap = parseMediaAlbumDetail(
        {
          'data': {'album_name': '无 id 详情', 'author_name': '作者'},
        },
        fallbackId: 'f1',
      );
      expect(bareMap.failed, isFalse);
      expect(bareMap.data!.id, 'f1');
      expect(bareMap.data!.title, '无 id 详情');

      final failed = parseMediaAlbumDetail(
        _failureEnvelope(),
        fallbackId: 'f1',
      );
      expect(failed.failed, isTrue);
      final empty = parseMediaAlbumDetail({'data': []});
      expect(empty.failed, isFalse);
      expect(empty.data, isNull);
    });
  });

  group('歌单解析 parseMediaPlaylists', () {
    test('specialid/specialname/global_collection_id 与通用 id+title+count', () {
      final json = {
        'data': {
          'info': [
            {
              'specialid': 'sp1',
              'global_collection_id': 'g1',
              'listid': 'l1',
              'specialname': 'IP 精选歌单',
              'imgurl': 'https://img.example/{size}/p1.jpg',
              'songcount': 25,
              'nickname': '编辑',
              'intro': '歌单简介',
              'play_count': 1200,
              'tag_name': '二次元',
            },
            {
              'id': 'p2',
              'title': '通用歌单',
              'song_count': 8,
              'cover': 'https://img.example/p2.jpg',
            },
            // 通用 IP 形态（id + name + icon）不应被识别为歌单
            {'id': 'ip1', 'name': 'IP 条目', 'icon': 'https://img.example/i.png'},
          ],
        },
      };
      final result = parseMediaPlaylists(json);
      expect(result.failed, isFalse);
      final lists = result.data!;
      expect(lists, hasLength(2));
      expect(lists[0].id, 'sp1');
      expect(lists[0].globalId, 'g1');
      expect(lists[0].listId, 'l1');
      expect(lists[0].title, 'IP 精选歌单');
      expect(lists[0].coverUrl, 'https://img.example/480/p1.jpg');
      expect(lists[0].songCount, 25);
      expect(lists[0].author, '编辑');
      expect(lists[0].intro, '歌单简介');
      expect(lists[0].playCount, 1200);
      expect(lists[0].tag, '二次元');
      expect(lists[1].id, 'p2');
      expect(lists[1].title, '通用歌单');
      expect(lists[1].songCount, 8);
    });

    test('失败信封', () {
      final failed = parseMediaPlaylists(_failureEnvelope());
      expect(failed.failed, isTrue);
      expect(parseMediaPlaylists({'data': []}).data, isEmpty);
    });
  });

  group('IP 解析', () {
    test('ipZone 专区列表（显式 zone 字段与通用 id+name+icon）', () {
      final json = {
        'data': [
          {
            'zone_id': 'z1',
            'zone_name': '国风专区',
            'zone_icon': 'https://img.example/{size}/z1.png',
            'description': '国风音乐',
          },
          {
            'id': 'z2',
            'name': 'ACG 专区',
            'icon': 'https://img.example/z2.png',
            'tag': '动漫',
            'count': 12,
          },
        ],
      };
      final result = parseMediaIps(json);
      expect(result.failed, isFalse);
      final zones = result.data!;
      expect(zones, hasLength(2));
      expect(zones[0].id, 'z1');
      expect(zones[0].title, '国风专区');
      expect(zones[0].coverUrl, 'https://img.example/480/z1.png');
      expect(zones[0].intro, '国风音乐');
      expect(zones[1].tag, '动漫');
      expect(zones[1].count, 12);
    });

    test('ipDetail：列表 / 无 id 回退 fallbackId / 失败', () {
      final detail = parseMediaIpDetail({
        'data': [
          {'ip_id': 'ip1', 'ip_name': 'IP 一', 'cover': 'https://img.example/ip1.jpg'},
        ],
      }, fallbackId: 'fallback');
      expect(detail.failed, isFalse);
      expect(detail.data!.id, 'ip1');
      expect(detail.data!.title, 'IP 一');

      final fallback = parseMediaIpDetail(
        {'data': {'ip_name': '仅名字', 'intro': '简介'}},
        fallbackId: 'ip-fallback',
      );
      expect(fallback.failed, isFalse);
      expect(fallback.data!.id, 'ip-fallback');
      expect(fallback.data!.title, '仅名字');

      expect(parseMediaIpDetail(_failureEnvelope()).failed, isTrue);
    });

    test('ipZoneHome 混合内容：专区 + IP 列表 + 歌单/专辑/歌曲/视频（IP 不被误当歌单）', () {
      final json = {
        'status': 1,
        'data': {
          'zone_id': 'z1',
          'zone_name': '国风专区',
          'zone_icon': 'https://img.example/{size}/z1.png',
          'ip_list': [
            {
              'ip_id': 'ip1',
              'ip_name': 'IP 一',
              'cover': 'https://img.example/ip1.jpg',
            },
          ],
          'playlist_list': [
            {
              'specialid': 'sp1',
              'global_collection_id': 'g1',
              'specialname': '专区歌单',
              'songcount': 10,
            },
          ],
          'album_list': [
            {'album_id': 'al1', 'album_name': '专区专辑', 'author_name': '歌手'},
          ],
          'songs': [
            {'songname': '专区歌曲', 'author_name': '歌手', 'hash': 'SH1'},
          ],
          'video_list': [
            {'video_id': 'vd1', 'video_name': '专区视频', 'hash': 'VH1'},
          ],
        },
      };
      final result = parseMediaIpZoneHome(json);
      expect(result.failed, isFalse);
      final home = result.data!;
      expect(home.zone, isNotNull);
      expect(home.zone!.id, 'z1');
      expect(home.zone!.title, '国风专区');
      expect(home.ips.map((i) => i.id), ['ip1']);
      expect(home.playlists.map((p) => p.id), ['sp1']);
      expect(home.albums.map((a) => a.id), ['al1']);
      expect(home.songs.map((s) => s.hash), ['SH1']);
      expect(home.videos.map((v) => v.hash), ['VH1']);
      expect(home.hasContent, isTrue);
    });

    test('ipZoneHome 无专区壳、直接 IP 列表时：只产 IP，不误产歌单', () {
      final parsed = parseMediaIpZoneHome({
        'data': [
          {'id': 'i1', 'name': 'IP 一', 'icon': 'https://img.example/i1.png'},
          {'id': 'i2', 'name': 'IP 二', 'cover': 'https://img.example/i2.png'},
        ],
      });
      expect(parsed.failed, isFalse);
      final home = parsed.data!;
      expect(home.zone, isNull);
      expect(home.ips.map((i) => i.id), ['i1', 'i2']);
      expect(home.playlists, isEmpty);
      expect(home.albums, isEmpty);
      expect(home.songs, isEmpty);

      final empty = parseMediaIpZoneHome({'data': {}});
      expect(empty.failed, isFalse);
      expect(empty.data!.hasContent, isFalse);
      expect(parseMediaIpZoneHome(_failureEnvelope()).failed, isTrue);
    });
  });

  group('场景解析', () {
    test('sceneLists 场景列表', () {
      final result = parseMediaScenes({
        'data': {
          'info': [
            {
              'scene_id': 'sc1',
              'scene_name': '睡前',
              'scene_icon': 'https://img.example/{size}/sc1.png',
              'description': '助眠场景',
              'tag': '夜晚',
            },
            {'id': 'sc2', 'name': '开车', 'icon': 'https://img.example/sc2.png'},
          ],
        },
      });
      expect(result.failed, isFalse);
      final scenes = result.data!;
      expect(scenes, hasLength(2));
      expect(scenes[0].id, 'sc1');
      expect(scenes[0].title, '睡前');
      expect(scenes[0].coverUrl, 'https://img.example/480/sc1.png');
      expect(scenes[0].description, '助眠场景');
      expect(scenes[0].tag, '夜晚');
      expect(scenes[1].id, 'sc2');
      expect(scenes[1].title, '开车');
    });

    test('sceneModule 模块列表排除场景本体（scene_id/scene_name）', () {
      final json = {
        'data': {
          'scene_id': 'sc1',
          'scene_name': '睡前',
          'scene_icon': 'https://img.example/scene.png',
          'module_list': [
            {
              'module_id': 'm1',
              'module_name': '轻音乐',
              'module_icon': 'https://img.example/m1.png',
              'module_desc': '轻柔纯音',
              'count': 20,
            },
            {'id': 'm2', 'name': '白噪音', 'icon': 'https://img.example/m2.png'},
          ],
        },
      };
      final result = parseMediaSceneModules(json);
      expect(result.failed, isFalse);
      final modules = result.data!;
      expect(modules, hasLength(2));
      expect(modules[0].id, 'm1');
      expect(modules[0].title, '轻音乐');
      expect(modules[0].description, '轻柔纯音');
      expect(modules[0].count, 20);
      expect(modules[1].id, 'm2');
      expect(modules[1].title, '白噪音');
      expect(modules[0].subtitle, contains('轻柔纯音'));
    });

    test('sceneModuleInfo：标签（显式 tag 字段 + tags 容器内 {id,name} 混合）与模块', () {
      final result = parseMediaSceneModuleInfo({
        'data': {
          'module_id': 'm1',
          'module_name': '轻音乐',
          'tags': [
            {'id': 11, 'name': '睡前'},
            {'tag_id': '12', 'tag_name': '开车'},
            {'id': 13, 'name': '学习'},
          ],
        },
      });
      expect(result.failed, isFalse);
      final info = result.data!;
      expect(info.module, isNotNull);
      expect(info.module!.id, 'm1');
      // 保持响应原始顺序（tags 容器内顺序）
      expect(info.tags.map((t) => t.name), ['睡前', '开车', '学习']);
      expect(info.tags.firstWhere((t) => t.name == '睡前').id, '11');
      expect(info.isEmpty, isFalse);

      // 字符串标签数组
      final tags = parseMediaSceneTags({
        'data': {
          'tags': ['爵士', '民谣'],
        },
      });
      expect(tags.map((t) => t.name), ['爵士', '民谣']);
      expect(tags.map((t) => t.id), ['爵士', '民谣']);

      // 失败 / 空
      final failed = parseMediaSceneModuleInfo(_failureEnvelope());
      expect(failed.failed, isTrue);
      final empty = parseMediaSceneModuleInfo({'data': {}});
      expect(empty.failed, isFalse);
      expect(empty.data!.isEmpty, isTrue);
    });

    test('sceneListsV2 讨论区条目', () {
      final result = parseMediaSceneFeed({
        'data': {
          'list': [
            {
              'id': 'p1',
              'title': '求推荐歌单',
              'content': '适合深夜听的歌',
              'user_name': '小明',
              'avatar': 'https://img.example/{size}/u1.png',
              'like_count': '23',
              'comment_count': 4,
              'create_time': '2026-12-24 22:00',
              'tag_name': '讨论',
            },
            {
              'post_id': 'p2',
              'title': '纯标题讨论帖',
              'nickname': '小红',
              'create_time': 1766570000,
            },
          ],
        },
      });
      expect(result.failed, isFalse);
      final items = result.data!;
      expect(items, hasLength(2));
      expect(items[0].id, 'p1');
      expect(items[0].title, '求推荐歌单');
      expect(items[0].content, '适合深夜听的歌');
      expect(items[0].author, '小明');
      expect(items[0].avatarUrl, 'https://img.example/480/u1.png');
      expect(items[0].likeCount, 23);
      expect(items[0].commentCount, 4);
      expect(items[0].tag, '讨论');
      expect(items[1].id, 'p2');
      expect(items[1].title, '纯标题讨论帖');
      expect(items[1].content, '纯标题讨论帖');
      expect(items[1].author, '小红');
      expect(parseMediaSceneFeed(_failureEnvelope()).failed, isTrue);
    });
  });

  group('主题解析', () {
    test('themePlaylists：theme_id 系列与通用 {id,name,cover} 均识别', () {
      final result = parseMediaThemes({
        'data': {
          'info': [
            {
              'theme_id': 't1',
              'theme_name': '治愈系',
              'theme_pic': 'https://img.example/{size}/t1.jpg',
              'description': '温暖治愈',
              'song_count': 15,
              'tag': '精选',
            },
            {
              'id': 9,
              'name': '通用主题',
              'cover': 'https://img.example/t2.jpg',
              'song_count': 3,
            },
          ],
        },
      });
      expect(result.failed, isFalse);
      final themes = result.data!;
      expect(themes, hasLength(2));
      expect(themes[0].id, 't1');
      expect(themes[0].title, '治愈系');
      expect(themes[0].coverUrl, 'https://img.example/480/t1.jpg');
      expect(themes[0].description, '温暖治愈');
      expect(themes[0].songCount, 15);
      expect(themes[0].tag, '精选');
      expect(themes[1].id, '9');
      expect(themes[1].title, '通用主题');
      expect(parseMediaThemes(_failureEnvelope()).failed, isTrue);
    });

    test('themeMusicDetail：主题元信息 + 歌曲列表 / 仅 id 列表', () {
      final withSongs = parseThemeMusicDetail({
        'data': {
          'theme_category_id': 't1',
          'theme_category_name': '治愈系',
          'theme_pic': 'https://img.example/t1.jpg',
          'songs': [
            {'songname': '治愈歌曲一', 'author_name': 'A', 'hash': 'H1'},
            {'songname': '治愈歌曲二', 'author_name': 'B', 'hash': 'H2'},
          ],
        },
      }, fallbackId: 't1');
      expect(withSongs.failed, isFalse);
      final detail = withSongs.data!;
      expect(detail.theme, isNotNull);
      expect(detail.theme!.id, 't1');
      expect(detail.theme!.title, '治愈系');
      expect(detail.songs.map((s) => s.hash), ['H1', 'H2']);
      expect(detail.songIds, isEmpty);

      final idsOnly = parseThemeMusicDetail({
        'data': {
          'theme_id': 't2',
          'theme_name': 'id 主题',
          'song_ids': [101, '102', 0],
        },
      }, fallbackId: 't2');
      expect(idsOnly.failed, isFalse);
      expect(idsOnly.data!.theme!.title, 'id 主题');
      expect(idsOnly.data!.songs, isEmpty);
      expect(idsOnly.data!.songIds, ['101', '102']);
      expect(parseThemeMusicDetail(_failureEnvelope()).failed, isTrue);
    });

    test('extractMediaIds：裸数组 / song_ids 逗号串 / songid_list 混合对象，忽略信封元数据', () {
      expect(extractMediaIds({
        'data': [101, '102', 0, 'x', null],
      }), ['101', '102']);
      expect(extractMediaIds({
        'status': 1,
        'data': {
          'song_ids': '5, 6,5',
        },
      }), ['5', '6']);
      expect(extractMediaIds({
        'data': {
          'songid_list': [
            {'songid': 7},
            {'audio_id': '8'},
            {'id': 0},
          ],
          'total': 2,
        },
      }), ['7', '8']);
      expect(extractMediaIds({
        'data': {'list': []},
      }), isEmpty);
    });
  });
}
