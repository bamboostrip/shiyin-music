import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/playlist_extras.dart';
import 'package:shiyin_music/services/music_api.dart';

class _ScriptedClient implements ApiClientInterface {
  _ScriptedClient(this.responses);

  final Map<String, Object?> responses;
  final List<Map<String, Object?>> calls = [];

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
    calls.add({'method': 'GET', 'path': path, 'query': Map.of(query)});
    final response = responses[path];
    if (response is Exception) throw response;
    return response;
  }

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) =>
      get(path, query);

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    calls.add({
      'method': 'POST',
      'path': path,
      'query': Map.of(query),
      'body': body,
    });
    return responses[path];
  }

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) =>
      post(path, query: query, body: body);

  @override
  void close() {}
}

void main() {
  group('rawApiFailureMessage', () {
    test('成功信封 / 已解包响应均返回 null', () {
      expect(rawApiFailureMessage(const {}), isNull);
      expect(
        rawApiFailureMessage(const {
          'status': 1,
          'errcode': 0,
          'error': '',
          'data': <String, dynamic>{},
        }),
        isNull,
      );
      expect(
        rawApiFailureMessage(const {'status': '200', 'err_code': '0'}),
        isNull,
      );
      expect(rawApiFailureMessage(const {'status': 1, 'data': []}), isNull);
    });

    test('失败信封识别 status / 各错误码别名并取错误文案', () {
      expect(
        rawApiFailureMessage(const {
          'status': 0,
          'errcode': 40001,
          'error': '参数错误',
          'data': <String, dynamic>{},
        }),
        '参数错误',
      );
      expect(
        rawApiFailureMessage(const {
          'status': 1,
          'err_code': 50001,
          'errmsg': '曲谱服务繁忙',
        }),
        '曲谱服务繁忙',
      );
      expect(
        rawApiFailureMessage(const {'status': 1, 'errorCode': '123'}),
        contains('123'),
      );
      expect(
        rawApiFailureMessage(const {'status': 0, 'data': <String, dynamic>{}}),
        contains('状态码'),
      );
      expect(rawApiFailureMessage(const {'errCode': 9}), contains('9'));
      expect(
        rawApiFailureMessage(const {'err_code': 9, 'errCode': 0}),
        contains('9'),
      );
    });
  });

  group('playlist tags', () {
    Map<String, dynamic> realTags() => {
      'data': [
        {
          'parent_id': '0',
          'sort': '1',
          'tag_id': '5',
          'tag_name': '场景',
          'son': [
            {
              'parent_id': '5',
              'tag_id': '587',
              'tag_name': '学习',
              'sort': '1',
            },
            {
              'parent_id': '5',
              'tag_id': '660',
              'tag_name': '工作',
              'sort': '2',
            },
          ],
        },
        {
          'parent_id': '0',
          'sort': '2',
          'tag_id': '1',
          'tag_name': '主题',
          'son': [
            {
              'parent_id': '1',
              'tag_id': '9',
              'tag_name': '流行',
              'sort': '1',
            },
          ],
        },
      ],
      'errcode': 0,
      'status': 1,
      'error': '',
    };

    test('解析真实结构：分组 + son 叶子标签', () {
      final catalog = parsePlaylistTags(realTags());
      expect(catalog.isEmpty, isFalse);
      expect(catalog.groups, hasLength(2));
      expect(catalog.groups.first.id, '5');
      expect(catalog.groups.first.name, '场景');
      expect(
        catalog.groups.first.tags.map((tag) => '${tag.id}:${tag.name}'),
        ['587:学习', '660:工作'],
      );
      expect(catalog.allTags.map((tag) => tag.name), ['学习', '工作', '流行']);
    });

  });

  test('tags 兼容 children/camelCase 与平铺标签', () {
    final catalog = parsePlaylistTags({
      'data': {
        'list': [
          {
            'tagId': 'g1',
            'tagName': '风格',
            'children': [
              {'tagId': 7, 'name': '民谣'},
              {'tag_id': '8', 'tag_name': '摇滚'},
              {'tag_id': '8', 'tag_name': '摇滚'},
            ],
          },
        ],
      },
    });
    expect(catalog.groups, hasLength(1));
    expect(catalog.groups.single.tags.map((tag) => tag.name), ['民谣', '摇滚']);

    final flat = parsePlaylistTags({
      'data': [
        {'tag_id': '1', 'tag_name': '流行'},
        {'tag_id': '2', 'tag_name': '古风'},
      ],
    });
    expect(flat.groups, hasLength(1));
    expect(flat.groups.single.tags.map((tag) => tag.id), ['1', '2']);
  });

  group('playlist effect', () {
    Map<String, dynamic> realPayload() => {
      'has_next': 1,
      'total': 2621,
      'info': [
        {
          'list_create_listid': 591,
          'source': 1,
          'is_pri': 0,
          'intro': '整理近期全网刷屏的网络热歌',
          'list_create_userid': 2129562164,
          'musiclib_tags': [
            {'tag_id': 9, 'tag_name': '流行', 'parent_id': 8},
            {'tag_id': 1104, 'tag_name': '通勤', 'parent_id': 5},
            {'tag_id': 9, 'tag_name': '流行', 'parent_id': 8},
          ],
          'name': '2027抖音热搜爆火的网络热歌 | 精选推荐',
          'count': 104,
          'pic': 'http://c1.kgimg.com/custom/{size}/20261130/a.jpg',
          'list_create_username': '海月',
          'global_collection_id': 'collection_3_2129562164_591_0',
          'heat': 13700789,
          'type': 0,
        },
        {
          'list_create_listid': 35,
          'intro': '天赐的声音现场',
          'list_create_userid': 2169106116,
          'musiclib_tags': [],
          'name': '天赐的声音｜神级综艺 封神现场',
          'count': '286',
          'pic': 'http://c1.kgimg.com/custom/{size}/b.jpg',
          'list_create_username': '木偶戏',
          'global_collection_id': 'collection_3_2169106116_35_0',
          'heat': '36278754',
          'type': 0,
        },
        {'name': '缺少 id 的脏数据'},
      ],
    };

    test('解析真实 data.info 结构与字段容错', () {
      final page = parseEffectPlaylistPage({'data': realPayload()});
      expect(page.total, 2621);
      expect(page.hasMore, isTrue);
      expect(page.items, hasLength(2));
      final first = page.items.first;
      expect(first.playlist.id, 'collection_3_2129562164_591_0');
      expect(first.playlist.title, '2027抖音热搜爆火的网络热歌 | 精选推荐');
      expect(
        first.playlist.coverUrl,
        'http://c1.kgimg.com/custom/480/20261130/a.jpg',
      );
      expect(first.playlist.songCount, 104);
      expect(first.playlist.playCount, 13700789);
      expect(first.playlist.creatorName, '海月');
      expect(first.playlist.listId, '591');
      expect(first.tags, ['流行', '通勤']);
      expect(first.intro, '整理近期全网刷屏的网络热歌');

      final second = page.items[1];
      expect(second.playlist.songCount, 286);
      expect(second.playlist.playCount, 36278754);
      expect(second.playlist.coverUrl, 'http://c1.kgimg.com/custom/480/b.jpg');
    });

    test('has_next=0 与缺省时按页大小兜底，脏数据不抛异常', () {
      final stopped = parseEffectPlaylistPage({
        'data': {'has_next': 0, 'info': realPayload()['info']},
      });
      expect(stopped.hasMore, isFalse);

      final fallback = parseEffectPlaylistPage({
        'info': [
          {'global_collection_id': 'g1', 'name': '一'},
          {'global_collection_id': 'g2', 'name': '二'},
        ],
      }, pageSize: 2);
      expect(fallback.hasMore, isTrue);
      expect(
        parseEffectPlaylistPage(const {}).items,
        isEmpty,
      );
    });
  });

  group('sheet collections', () {
    Map<String, dynamic> realCollection() => {
      'tag_list': ['推荐', '钢琴'],
      'title': '宝藏推荐 | 那些有意思的独立音乐人的谱单',
      'collection_type': 1,
      'view_num': 486900,
      'collection_id': '59',
      'song_list': [
        {
          'song_name': '夜空中最亮的星',
          'album_audio_id': 32054655,
          'audio_id': 104410,
        },
        {
          'song_name': '南山南',
          'album_audio_id': 32145284,
          'audio_id': 4257452,
        },
      ],
      'info': '',
      'icon': 'http://mobileservice.bssdl.kugou.com/a.jpg',
    };

    test('解析 data.good_selection.list 与未解包形态', () {
      final unwrapped = parseSheetCollections({
        'good_selection': {
          'list': [realCollection()],
        },
      });
      expect(unwrapped, hasLength(1));
      final item = unwrapped.single;
      expect(item.id, '59');
      expect(item.title, '宝藏推荐 | 那些有意思的独立音乐人的谱单');
      expect(item.coverUrl, 'http://mobileservice.bssdl.kugou.com/a.jpg');
      expect(item.tags, ['推荐', '钢琴']);
      expect(item.viewNum, 486900);
      expect(item.collectionType, 1);
      expect(item.total, 2);
      expect(item.songPreview.map((s) => s.name), ['夜空中最亮的星', '南山南']);

      final wrapped = parseSheetCollections({
        'status': 1,
        'errcode': 0,
        'data': {
          'good_selection': {
            'list': [realCollection()],
          },
        },
      });
      expect(wrapped.single.id, '59');

      final bareList = parseSheetCollections({
        'data': [realCollection()],
      });
      expect(bareList.single.id, '59');
    });

    test('其它模块键与脏数据兜底', () {
      final items = parseSheetCollections({
        'other_module': {
          'list': [
            {'collection_id': 100, 'title': '其它合集', 'icon': ''},
            {'title': '没有 id'},
          ],
        },
      });
      expect(items, hasLength(1));
      expect(items.single.id, '100');
      expect(items.single.total, isNull);
    });

    test('解析合集详情：song_list + opern_list', () {
      final detail = parseSheetCollectionDetail({
        'data': {
          'img_url': 'http://imge.kugou.com/quickentry/a.jpg',
          'opern_type': 1,
          'author': 'joy',
          'tag_list': ['推荐', '钢琴'],
          'author_avatar': 'http://imge.kugou.com/avatar.jpg',
          'opern_list': [
            {
              'opern_id': '9001',
              'opern_name': '一路生花',
              'opern_author': '温奕心',
              'opern_type': 1,
              'source': 2,
              'opern_cover': 'http://imge.kugou.com/stdmusic/{size}/c.jpg',
              'view_num': 1234,
            },
          ],
          'total': '18',
          'collection_type': 1,
          'view_num': 486900,
          'song_list': [
            {
              'view_num': 80101,
              'is_publish': 1,
              'hash': '766877C1D3DD28BE7546506922EA17D7',
              'song_name': '夜空中最亮的星',
              'album_audio_id': 32054655,
              'author': '逃跑计划',
              'pic': 'http://imge.kugou.com/stdmusic/{size}/d.jpg',
              'audio_id': 104410,
            },
            {
              'song_name': '无 hash 下架曲',
              'album_audio_id': 1,
              'author': '佚名',
            },
          ],
          'name': '宝藏推荐谱单',
          'info': '合集简介',
        },
      });
      expect(detail.name, '宝藏推荐谱单');
      expect(detail.author, 'joy');
      expect(detail.coverUrl, 'http://imge.kugou.com/quickentry/a.jpg');
      expect(detail.tags, ['推荐', '钢琴']);
      expect(detail.total, 18);
      expect(detail.viewNum, 486900);
      expect(detail.info, '合集简介');
      expect(detail.operns, hasLength(1));
      expect(detail.operns.single.id, '9001');
      expect(detail.operns.single.opernName, '一路生花');
      expect(
        detail.operns.single.coverUrl,
        'http://imge.kugou.com/stdmusic/480/c.jpg',
      );
      expect(detail.songs, hasLength(2));
      final song = detail.songs.first;
      expect(song.name, '夜空中最亮的星');
      expect(song.artist, '逃跑计划');
      expect(song.hash, '766877C1D3DD28BE7546506922EA17D7');
      expect(song.albumAudioId, '32054655');
      expect(
        song.coverUrl,
        'http://imge.kugou.com/stdmusic/480/d.jpg',
      );
      final converted = song.toSong();
      expect(converted.title, '夜空中最亮的星');
      expect(converted.hash, '766877C1D3DD28BE7546506922EA17D7');
      expect(converted.albumAudioId, '32054655');
      expect(detail.songs[1].hash, isEmpty);
      expect(detail.songs[1].toSong().hash, isEmpty);
    });
  });

  group('sheet hot / list / detail', () {
    Map<String, dynamic> realHotItem() => {
      'opern_author': '温奕心',
      'hash': '4F18553F2AF06E355AD75A5EE6173456',
      'source': 2,
      'third': {'id': ''},
      'audio_id': 92351310,
      'song_name': '一路生花',
      'opern_type': 1,
      'opern_name': '一路生花',
      'album_audio_id': 317568292,
      'score_type': 2,
      'mark': '',
      'opern_id': '1575308687008997376',
      'display_version': 'version1',
      'pay_type': 1,
      'jump_type': 4,
      'opern_cover': 'http://imge.kugou.com/stdmusic/{size}/20251016/a.jpg',
      'view_num': 373836,
    };

    test('热门曲谱解析（含字符串数字容错）', () {
      final items = parseSheetHot({
        'list': [
          realHotItem(),
          {
            'opern_id': 1003972908391891620,
            'opern_name': '还在流浪',
            'opern_author': '周杰伦',
            'opern_type': '1',
            'source': '1',
            'view_num': '57459',
            'opern_cover': 'http://imge.kugou.com/stdmusic/{size}/b.jpg',
          },
          {'opern_name': null},
        ],
      });
      expect(items, hasLength(2));
      final first = items.first;
      expect(first.id, '1575308687008997376');
      expect(first.opernName, '一路生花');
      expect(first.author, '温奕心');
      expect(first.opernType, 1);
      expect(first.source, '2');
      expect(first.viewNum, 373836);
      expect(first.songName, '一路生花');
      expect(first.albumAudioId, '317568292');
      expect(
        first.coverUrl,
        'http://imge.kugou.com/stdmusic/480/20251016/a.jpg',
      );
      expect(first.displayTitle, '一路生花');
      expect(sheetOpernTypeLabel(first.opernType), '钢琴谱');

      final second = items[1];
      expect(second.id, '1003972908391891620');
      expect(second.opernType, 1);
      expect(second.viewNum, 57459);
      expect(sheetOpernTypeLabel(98), '简谱');
      expect(sheetOpernTypeLabel(100), '钢琴简谱');
      expect(sheetOpernTypeLabel(99), '其他曲谱');
    });

    test('歌曲曲谱清单解析：song 信息回填到 list 条目', () {
      final result = parseSheetList({
        'data': {
          'song': {
            'is_publish': 1,
            'hash': '4F18553F2AF06E355AD75A5EE6173456',
            'author_name': '温奕心',
            'album_audio_id': 317568292,
            'album_id': 45305792,
            'audio_length': 256286,
            'album_cover': 'http://imge.kugou.com/stdmusic/{size}/s.jpg',
            'audio_id': 92351310,
            'ori_audio_id': 92351310,
            'songname': '一路生花',
          },
          'total': 17,
          'list': [
            {
              'opern_tune': '',
              'id': '351829072_5_1',
              'version_info': '智能钢琴谱',
              'third': {'sheet_data_type': '1', 'preview_url': 'https://y.qq.com/x'},
              'avg_score': 0,
              'opern_type': 1,
              'source': 5,
              'pics': [],
              'g_stats': {'display_count': 0},
              'g_user': {
                'userid': 520033058,
                'nickname': '曲谱助手',
                'avatar': 'http://imge.kugou.com/avatar.jpg',
              },
            },
            {
              'opern_tune': 'C',
              'id': '911562864464171444',
              'version_info': '钢琴独奏版',
              'avg_score': 4.7,
              'opern_type': 1,
              'source': 1,
              'pics': [
                'https://webimg.kgimg.com/a.jpg',
                'https://webimg.kgimg.com/a.jpg',
                'https://webimg.kgimg.com/b.jpg',
              ],
              'g_stats': {'display_count': 545},
              'g_user': {
                'userid': 520032960,
                'nickname': '第三方',
                'avatar': 'http://imge.kugou.com/third.jpg',
              },
              'view_num': '1999',
            },
          ],
        },
      });
      expect(result.song, isNotNull);
      expect(result.song!.name, '一路生花');
      expect(result.song!.artist, '温奕心');
      expect(result.song!.hash, '4F18553F2AF06E355AD75A5EE6173456');
      expect(result.song!.albumAudioId, '317568292');
      expect(result.song!.albumId, '45305792');
      expect(result.song!.duration, const Duration(milliseconds: 256286));
      expect(
        result.song!.coverUrl,
        'http://imge.kugou.com/stdmusic/480/s.jpg',
      );
      expect(result.total, 17);
      expect(result.items, hasLength(2));

      final first = result.items.first;
      expect(first.id, '351829072_5_1');
      expect(first.opernName, isNull);
      expect(first.versionInfo, '智能钢琴谱');
      expect(first.songName, '一路生花');
      expect(first.author, '温奕心');
      expect(first.coverUrl, 'http://imge.kugou.com/stdmusic/480/s.jpg');
      expect(first.previewUrl, 'https://y.qq.com/x');
      expect(first.publisherName, '曲谱助手');
      expect(first.displayTitle, '智能钢琴谱');

      final second = result.items[1];
      expect(second.opernTune, 'C');
      expect(second.avgScore, 4.7);
      expect(second.pics, [
        'https://webimg.kgimg.com/a.jpg',
        'https://webimg.kgimg.com/b.jpg',
      ]);
      expect(second.viewNum, 1999);
      expect(second.publisherName, '第三方');
    });

    test('曲谱详情解析（真实 data 字段）', () {
      final detail = parseSheetDetail({
        'data': {
          'opern_tune': 'C',
          'id': '1575308687008997376',
          'version_info': 'AI曲谱伴奏版',
          'released_at': '2022-01-21 08:58:38',
          'audio_id': 92351310,
          'display_version': 'version1',
          'userid': 520033058,
          'opern_author': '温奕心',
          'opern_name': '一路生花',
          'ai_opern': [
            {
              'tune': 'C',
              'delay': 0,
              'audio_file': '',
              'xml_file': 'https://yuekubssdlbig.kugou.com/a.xml',
            },
          ],
          'opern_type': 1,
          'source': 2,
          'pics': [
            'https://webimg.kgimg.com/p1.jpg',
            'http://webimg.kgimg.com/p2.jpg',
          ],
          'song': {
            'is_publish': 1,
            'hash': '4F18553F2AF06E355AD75A5EE6173456',
            'author_name': '温奕心',
            'album_audio_id': 317568292,
            'album_id': 45305792,
            'audio_length': 256286,
            'album_cover': 'http://imge.kugou.com/stdmusic/{size}/s.jpg',
            'audio_id': 92351310,
            'songname': '一路生花',
          },
          'g_user': {
            'userid': 520033058,
            'nickname': '曲谱助手',
            'avatar': 'http://imge.kugou.com/avatar.jpg',
          },
          'view_num': '8888',
        },
      });
      expect(detail.isEmpty, isFalse);
      expect(detail.id, '1575308687008997376');
      expect(detail.name, '一路生花');
      expect(detail.author, '温奕心');
      expect(detail.opernType, 1);
      expect(detail.tune, 'C');
      expect(detail.versionInfo, 'AI曲谱伴奏版');
      expect(detail.source, '2');
      expect(detail.publisherName, '曲谱助手');
      expect(detail.viewNum, 8888);
      expect(detail.aiOpernCount, 1);
      expect(detail.pics, hasLength(2));
      expect(detail.hasPlayableSong, isTrue);
      expect(detail.song!.albumAudioId, '317568292');
      expect(
        detail.coverUrl,
        'http://imge.kugou.com/stdmusic/480/s.jpg',
      );
      expect(parseSheetDetail(const {}).isEmpty, isTrue);
    });
  });

  group('MusicApi + ApiClientInterface 真实解包链路', () {
    test('数组型解包包装、Map 原样透传、失败信封不被当空数据', () async {
      final client = _ScriptedClient({
        '/playlist/tags': [
          {
            'tag_id': '5',
            'tag_name': '场景',
            'son': [
              {'tag_id': '587', 'tag_name': '学习'},
            ],
          },
        ],
        '/playlist/effect': {
          'has_next': 1,
          'total': 2,
          'info': [
            {
              'global_collection_id': 'collection_3_1_2_0',
              'name': '音效歌单一',
              'pic': 'http://c1.kgimg.com/custom/{size}/a.jpg',
              'count': 12,
              'musiclib_tags': [
                {'tag_name': '流行'},
              ],
            },
          ],
        },
        '/sheet/collection': {
          'good_selection': {
            'list': [
              {
                'collection_id': '59',
                'title': '宝藏推荐谱单',
                'icon': 'http://mobileservice.bssdl.kugou.com/a.jpg',
                'tag_list': ['推荐', '钢琴'],
              },
            ],
          },
        },
        '/sheet/collection/detail': {
          'name': '宝藏推荐谱单',
          'total': 18,
          'song_list': [
            {
              'song_name': '夜空中最亮的星',
              'hash': 'HASH1',
              'album_audio_id': 32054655,
              'author': '逃跑计划',
              'pic': 'http://imge.kugou.com/stdmusic/{size}/d.jpg',
            },
          ],
          'opern_list': [],
        },
        '/sheet/hot': {
          'list': [
            {
              'opern_id': '1575308687008997376',
              'opern_name': '一路生花',
              'opern_author': '温奕心',
              'source': 2,
              'opern_type': 1,
            },
          ],
        },
        '/sheet/list': {
          'song': {
            'songname': '一路生花',
            'author_name': '温奕心',
            'album_audio_id': 317568292,
            'album_cover': 'http://imge.kugou.com/stdmusic/{size}/s.jpg',
          },
          'total': 1,
          'list': [
            {
              'id': '911562864464171444',
              'version_info': '钢琴独奏版',
              'opern_type': 1,
              'source': 1,
            },
          ],
        },
        '/sheet/detail': {
          'id': '1575308687008997376',
          'opern_name': '一路生花',
          'opern_author': '温奕心',
          'opern_type': 1,
          'source': 2,
          'song': {
            'songname': '一路生花',
            'hash': 'HASH2',
            'album_audio_id': 317568292,
          },
        },
        '/sheet/detail-fail': {
          'status': 0,
          'errcode': 50001,
          'error': '曲谱服务繁忙',
          'data': <String, dynamic>{},
        },
      });
      final api = MusicApi(client);

      // 1) /playlist/tags：真实传输层解包成裸数组，MusicApi 包成 {'data': raw}
      final tagsRaw = await api.playlistTags();
      expect(tagsRaw['data'], isA<List<dynamic>>());
      final catalog = parsePlaylistTags(tagsRaw);
      expect(catalog.groups.single.tags.single.name, '学习');

      // 2) /playlist/effect：解包为根 Map，分页/字段解析
      final effectRaw = await api.playlistEffect(page: 2, pageSize: 15);
      final effect = parseEffectPlaylistPage(effectRaw, pageSize: 15);
      expect(effect.items.single.playlist.title, '音效歌单一');
      expect(effect.items.single.tags, ['流行']);
      expect(effect.hasMore, isTrue);

      // 3) /sheet/collection：解包为根 Map（good_selection）
      final collections = parseSheetCollections(
        await api.sheetCollection(position: 2),
      );
      expect(collections.single.id, '59');
      expect(collections.single.tags, ['推荐', '钢琴']);

      // 4) /sheet/collection/detail
      final detail = parseSheetCollectionDetail(
        await api.sheetCollectionDetail('59', page: 3),
      );
      expect(detail.name, '宝藏推荐谱单');
      expect(detail.songs.single.hash, 'HASH1');

      // 5) /sheet/hot
      final hot = parseSheetHot(await api.sheetHot(opernType: 1));
      expect(hot.single.opernName, '一路生花');
      expect(hot.single.source, '2');

      // 6) /sheet/list
      final sheetList = parseSheetList(
        await api.sheetList(
          albumAudioId: '317568292',
          opernType: 1,
          page: 2,
          pageSize: 10,
        ),
      );
      expect(sheetList.song!.name, '一路生花');
      expect(sheetList.items.single.versionInfo, '钢琴独奏版');
      expect(sheetList.items.single.author, '温奕心');

      // 7) /sheet/detail
      final sheetDetail = parseSheetDetail(
        await api.sheetDetail('1575308687008997376', source: '2'),
      );
      expect(sheetDetail.name, '一路生花');
      expect(sheetDetail.hasPlayableSong, isTrue);

      // 查询参数对齐
      final collectionCall = client.calls.firstWhere(
        (call) => call['path'] == '/sheet/collection',
      );
      expect(collectionCall['query'], {'position': 2});
      final collectionDetailCall = client.calls.firstWhere(
        (call) => call['path'] == '/sheet/collection/detail',
      );
      expect(collectionDetailCall['query'], {
        'collection_id': '59',
        'page': 3,
      });
      final hotCall = client.calls.firstWhere(
        (call) => call['path'] == '/sheet/hot',
      );
      expect(hotCall['query'], {'opern_type': 1});
      final listCall = client.calls.firstWhere(
        (call) => call['path'] == '/sheet/list',
      );
      expect(listCall['query'], {
        'album_audio_id': '317568292',
        'opern_type': 1,
        'page': 2,
        'pagesize': 10,
      });
      final detailCall = client.calls.firstWhere(
        (call) => call['path'] == '/sheet/detail',
      );
      expect(detailCall['query'], {'id': '1575308687008997376', 'source': '2'});
      final effectCall = client.calls.firstWhere(
        (call) => call['path'] == '/playlist/effect',
      );
      expect(effectCall['query'], {'page': 2, 'pagesize': 15});
    });

    test('失败信封透传：校验识别失败且解析返回空数据不抛异常', () async {
      final client = _ScriptedClient({
        '/playlist/tags': {
          'status': 0,
          'errcode': 40001,
          'error': '标签服务异常',
          'data': <String, dynamic>{},
        },
        '/sheet/hot': {
          'status': 0,
          'errcode': 50001,
          'error': '曲谱服务繁忙',
          'data': <String, dynamic>{},
        },
        '/playlist/effect': {
          'status': 0,
          'error_code': 50002,
          'error': '音效歌单暂不可用',
          'data': <String, dynamic>{},
        },
      });
      final api = MusicApi(client);

      final tags = await api.playlistTags();
      expect(rawApiFailureMessage(tags), '标签服务异常');
      expect(parsePlaylistTags(tags).isEmpty, isTrue);

      final hot = await api.sheetHot();
      expect(rawApiFailureMessage(hot), '曲谱服务繁忙');
      expect(parseSheetHot(hot), isEmpty);

      final effect = await api.playlistEffect();
      expect(rawApiFailureMessage(effect), '音效歌单暂不可用');
      expect(parseEffectPlaylistPage(effect).items, isEmpty);
    });
  });
}
