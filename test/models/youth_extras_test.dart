import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/youth_extras.dart';

void main() {
  group('parseYouthChannelsResponse / parseYouthChannelItem', () {
    test('裸数组形态与多候选字段解析、封面占位符归一化', () {
      final raw = <String, dynamic>{
        'data': <dynamic>[
          <String, dynamic>{
            'global_collection_id': 'g1',
            'channel_id': 'c1',
            'name': '深夜电台',
            'desc': '治愈系音乐故事',
            'pic': 'https://img.example.com/{size}/a.jpg',
            'is_sub': 1,
            'song_count': 12,
            'nickname': '小酷',
          },
          <String, dynamic>{
            'globalCollectionId': 'g2',
            'channel_name': '清晨歌单',
            'isSub': '0',
            'sizable_cover': 'https://img.example.com/b.jpg',
          },
        ],
      };
      final result = parseYouthChannelsResponse(raw, pageSize: 20);
      expect(result.isSuccess, isTrue);
      expect(result.items, hasLength(2));
      expect(result.hasMore, isFalse);
      final first = result.items[0];
      expect(first.globalCollectionId, 'g1');
      expect(first.channelId, 'c1');
      expect(first.title, '深夜电台');
      expect(first.description, '治愈系音乐故事');
      expect(first.coverUrl, 'https://img.example.com/480/a.jpg');
      expect(first.subscribed, isTrue);
      expect(first.songCount, 12);
      expect(first.creator, '小酷');
      final second = result.items[1];
      expect(second.effectiveId, 'g2');
      expect(second.displayTitle, '清晨歌单');
      expect(second.subscribed, isFalse);
    });

    test('信封 data.info 嵌套 + has_more/total 元数据', () {
      final raw = <String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': <String, dynamic>{
          'info': <dynamic>[
            <String, dynamic>{
              'global_collection_id': 'g1',
              'name': '频道一',
              'sub_status': '1',
              'base': <String, dynamic>{'creator': '官方'},
            },
            <String, dynamic>{
              'global_collection_id': 'g2',
              'name': '频道二',
              'is_subscribed': 0,
            },
          ],
          'has_more': 1,
          'total_count': 5,
        },
      };
      final result = parseYouthChannelsResponse(raw, pageSize: 20);
      expect(result.isSuccess, isTrue);
      expect(result.items, hasLength(2));
      expect(result.hasMore, isTrue);
      expect(result.total, 5);
      expect(result.items[0].subscribed, isTrue);
      expect(result.items[0].creator, '官方');
      expect(result.items[1].subscribed, isFalse);
    });

    test('失败信封不被当作空数据', () {
      final result = parseYouthChannelsResponse(<String, dynamic>{
        'status': 0,
        'errcode': 1001,
        'error': '上游校验失败',
        'data': <String, dynamic>{},
      });
      expect(result.isSuccess, isFalse);
      expect(result.items, isEmpty);
      expect(result.errorMessage, '上游校验失败');
    });

    test('单对象详情形态与脏条目降级', () {
      final single = parseYouthChannelsResponse(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'global_collection_id': 'g9',
          'name': '单人频道',
          'sub_status': '0',
        },
      });
      expect(single.isSuccess, isTrue);
      expect(single.items, hasLength(1));
      expect(single.items.single.effectiveId, 'g9');
      expect(single.items.single.subscribed, isFalse);

      final dirty = parseYouthChannelsResponse(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'list': <dynamic>[
            <String, dynamic>{'foo': 'bar'},
            <String, dynamic>{'id': 'only-id', 'title': '仅有通用 id'},
            null,
            'oops',
          ],
        },
      });
      expect(dirty.isSuccess, isTrue);
      expect(dirty.items, hasLength(1));
      expect(dirty.items.single.effectiveId, 'only-id');
    });

    test('hasMore 由 total 与 loadedBefore 推断', () {
      final first = parseYouthChannelsResponse(<String, dynamic>{
        'data': <String, dynamic>{
          'list': <dynamic>[
            <String, dynamic>{'global_collection_id': 'g1'},
            <String, dynamic>{'global_collection_id': 'g2'},
          ],
          'total': 3,
        },
      }, pageSize: 2, loadedBefore: 0);
      expect(first.hasMore, isTrue);
      expect(first.total, 3);

      final second = parseYouthChannelsResponse(<String, dynamic>{
        'data': <String, dynamic>{
          'list': <dynamic>[
            <String, dynamic>{'global_collection_id': 'g3'},
          ],
          'total': 3,
        },
      }, pageSize: 2, loadedBefore: 2);
      expect(second.hasMore, isFalse);
    });

    test('count 不再当总数：缺 total/has_more 时按 pageSize 推断翻页', () {
      final result = parseYouthChannelsResponse(<String, dynamic>{
        'data': <String, dynamic>{
          'list': <dynamic>[
            <String, dynamic>{'global_collection_id': 'g1'},
            <String, dynamic>{'global_collection_id': 'g2'},
          ],
          // 上游 count 可能是当页条数：不得据此判定没有下一页。
          'count': 2,
        },
      }, pageSize: 2, loadedBefore: 0);
      expect(result.total, isNull);
      expect(result.hasMore, isTrue);
    });
  });

  group('parseYouthSongsResponse / parseYouthSongItem', () {
    test('嵌套 audio_info/base/album_info 与扁平 camelCase 混合解析', () {
      final raw = <String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': <String, dynamic>{
          'songs': <dynamic>[
            <String, dynamic>{
              'fileid': 'f1',
              'mixsongid': 101,
              'audio_info': <String, dynamic>{'hash': 'h1', 'duration': 215000},
              'base': <String, dynamic>{
                'audio_name': '夜曲',
                'author_name': '周杰伦',
                'album_id': 'a1',
                'album_audio_id': 'm1',
              },
              'album_info': <String, dynamic>{
                'album_name': '十一月的萧邦',
                'sizable_cover': 'http://c.example.com/{size}.jpg',
              },
            },
            <String, dynamic>{
              'songName': 'Camel Song',
              'hash_320': 'h2',
              'singerName': '歌手B',
              'time_length': 180,
              'fileId': 'f2',
              'cover': 'http://c2.example.com/cover.jpg',
              'mixSongId': '103',
            },
            <String, dynamic>{'foo': 'no hash'},
          ],
        },
      };
      final result = parseYouthSongsResponse(raw, pageSize: 20);
      expect(result.isSuccess, isTrue);
      expect(result.items, hasLength(2));

      final first = result.items[0];
      expect(first.song.hash, 'h1');
      expect(first.song.title, '夜曲');
      expect(first.song.artist, '周杰伦');
      expect(first.song.albumName, '十一月的萧邦');
      expect(first.song.coverUrl, 'http://c.example.com/480.jpg');
      expect(first.song.duration, const Duration(milliseconds: 215000));
      expect(first.song.albumAudioId, 'm1');
      expect(first.song.albumId, 'a1');
      expect(first.fileid, 'f1');
      expect(first.mixSongId, 101);

      final second = result.items[1];
      expect(second.song.hash, 'h2');
      expect(second.song.title, 'Camel Song');
      expect(second.song.artist, '歌手B');
      expect(second.song.duration, const Duration(seconds: 180));
      expect(second.mixSongId, 103);
      expect(second.fileid, 'f2');
    });

    test('失败信封区分失败与空列表', () {
      final failed = parseYouthSongsResponse(<String, dynamic>{
        'status': 0,
        'err_code': 2002,
        'msg': '频道不存在',
        'data': <String, dynamic>{},
      });
      expect(failed.isSuccess, isFalse);
      expect(failed.errorMessage, '频道不存在');
      expect(failed.items, isEmpty);

      final empty = parseYouthSongsResponse(<String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': <String, dynamic>{'songs': <dynamic>[]},
      });
      expect(empty.isSuccess, isTrue);
      expect(empty.items, isEmpty);
      expect(empty.hasMore, isFalse);
    });
  });

  group('parseYouthSubscribeState', () {
    test('响应带明确状态时以返回为准', () {
      expect(
        parseYouthSubscribeState(
          <String, dynamic>{
            'status': 1,
            'data': <String, dynamic>{'is_sub': 1},
          },
          requested: false,
        ),
        isTrue,
      );
      expect(
        parseYouthSubscribeState(
          <String, dynamic>{
            'status': 1,
            'data': <String, dynamic>{'sub_status': '0'},
          },
          requested: true,
        ),
        isFalse,
      );
    });

    test('未带明确状态时以请求目标为准，且不误读信封 status', () {
      expect(
        parseYouthSubscribeState(
          <String, dynamic>{'status': 1, 'errcode': 0, 'data': <String, dynamic>{}},
          requested: false,
        ),
        isFalse,
      );
      expect(
        parseYouthSubscribeState(
          <String, dynamic>{'status': 1, 'errcode': 0, 'data': <dynamic>[]},
          requested: true,
        ),
        isTrue,
      );
      expect(
        parseYouthSubscribeState(
          <String, dynamic>{'status': 1, 'data': true},
          requested: false,
        ),
        isTrue,
      );
    });
  });

  group('动态 / 最近访问 / 安利', () {
    test('动态解析标题、正文、作者、时间与内嵌歌曲', () {
      final raw = <String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': <String, dynamic>{
          'list': <dynamic>[
            <String, dynamic>{
              'id': 'd1',
              'title': '周末歌单',
              'content': '分享三首歌',
              'create_time': 1700000000,
              'user': <String, dynamic>{'nickname': '小酷'},
              'cover': 'http://img.example.com/d1/{size}.jpg',
              'songs': <dynamic>[
                <String, dynamic>{'hash': 'h1', 'songname': '歌曲一', 'singername': '歌手一'},
                <String, dynamic>{'hash': 'h2', 'filename': '歌曲二', 'author_name': '歌手二'},
              ],
              'channel_id': 'c9',
            },
            <String, dynamic>{'skip': 'not a dynamic'},
          ],
        },
      };
      final result = parseYouthDynamicResponse(raw);
      expect(result.isSuccess, isTrue);
      expect(result.items, hasLength(1));
      expect(result.hasMore, isFalse);
      final item = result.items.single;
      expect(item.id, 'd1');
      expect(item.title, '周末歌单');
      expect(item.content, '分享三首歌');
      expect(item.bodyText, '分享三首歌');
      expect(item.author, '小酷');
      expect(item.coverUrl, 'http://img.example.com/d1/480.jpg');
      expect(item.channelId, 'c9');
      expect(item.time, isNotNull);
      expect(item.songs.map((s) => s.song.title), ['歌曲一', '歌曲二']);
      expect(item.songs.first.song.artist, '歌手一');
    });

    test('动态失败信封与空数据区分', () {
      final failed = parseYouthDynamicResponse(<String, dynamic>{
        'status': 0,
        'errcode': 401,
        'error': '请先登录',
        'data': <String, dynamic>{},
      });
      expect(failed.isSuccess, isFalse);
      expect(failed.errorMessage, '请先登录');

      final empty = parseYouthDynamicResponse(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{'list': <dynamic>[]},
      });
      expect(empty.isSuccess, isTrue);
      expect(empty.items, isEmpty);
    });

    test('最近访问支持分列表（channels/users）与混合列表推断', () {
      final split = parseYouthRecentResponse(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'channels': <dynamic>[
            <String, dynamic>{
              'global_collection_id': 'c1',
              'name': '常听频道',
              'song_count': 8,
              'last_time': 1700000000,
            },
          ],
          'users': <dynamic>[
            <String, dynamic>{
              'userid': 'u1',
              'nickname': '阿酷',
              'signature': '音乐是生活',
            },
          ],
        },
      });
      expect(split.isSuccess, isTrue);
      expect(split.items, hasLength(2));
      expect(split.items[0].isChannel, isTrue);
      expect(split.items[0].channelId, 'c1');
      expect(split.items[0].displayTitle, '常听频道');
      expect(split.items[0].subtitle, '8 首歌曲');
      expect(split.items[1].isChannel, isFalse);
      expect(split.items[1].userId, 'u1');
      expect(split.items[1].displayTitle, '阿酷');
      expect(split.items[1].subtitle, '音乐是生活');

      final mixed = parseYouthRecentResponse(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'list': <dynamic>[
            <String, dynamic>{'type': 'channel', 'channel_id': 'c2', 'name': '频道2'},
            <String, dynamic>{'type': 'user', 'userid': 'u9', 'nickname': '用户9'},
          ],
        },
      });
      expect(mixed.items, hasLength(2));
      expect(mixed.items[0].isChannel, isTrue);
      expect(mixed.items[0].channelId, 'c2');
      expect(mixed.items[1].isChannel, isFalse);
      expect(mixed.items[1].userId, 'u9');

      final failed = parseYouthRecentResponse(<String, dynamic>{
        'status': 0,
        'errcode': 500,
        'data': <String, dynamic>{},
      });
      expect(failed.isSuccess, isFalse);
    });

    test('频道安利支持文案与推荐频道列表，并区分失败信封', () {
      final textOnly = parseYouthAmwayResponse(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{'content': '这是一段频道安利文案'},
      });
      expect(textOnly.isSuccess, isTrue);
      expect(textOnly.text, '这是一段频道安利文案');
      expect(textOnly.channels, isEmpty);
      expect(textOnly.isEmpty, isFalse);

      final withChannels = parseYouthAmwayResponse(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'list': <dynamic>[
            <String, dynamic>{'global_collection_id': 'g2', 'name': '推荐频道'},
          ],
        },
      });
      expect(withChannels.isSuccess, isTrue);
      expect(withChannels.channels, hasLength(1));
      expect(withChannels.channels.single.effectiveId, 'g2');

      final failed = parseYouthAmwayResponse(<String, dynamic>{
        'status': 0,
        'errcode': 404,
        'error': '安利信息不存在',
        'data': <String, dynamic>{},
      });
      expect(failed.isSuccess, isFalse);
      expect(failed.isEmpty, isTrue);
    });
  });

  group('歌曲详情 / 联合会员', () {
    test('歌曲详情解析歌曲信息与故事正文，失败信封区分失败', () {
      final ok = parseYouthSongDetailResponse(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'fileid': 'f1',
          'hash': 'h1',
          'songname': '夜曲',
          'singername': '周杰伦',
          'album_name': '十一月的萧邦',
          'description': '这首歌背后的故事',
        },
      });
      expect(ok.isSuccess, isTrue);
      expect(ok.isEmpty, isFalse);
      expect(ok.item!.song.title, '夜曲');
      expect(ok.item!.song.artist, '周杰伦');
      expect(ok.description, '这首歌背后的故事');

      final failed = parseYouthSongDetailResponse(<String, dynamic>{
        'status': 0,
        'err_code': 403,
        'error': '无权查看',
        'data': <String, dynamic>{},
      });
      expect(failed.isSuccess, isFalse);
      expect(failed.isEmpty, isTrue);

      final empty = parseYouthSongDetailResponse(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{},
      });
      expect(empty.isSuccess, isTrue);
      expect(empty.isEmpty, isTrue);
    });

    test('联合会员解析状态、类型、到期时间与键值列表', () {
      final status = parseYouthUnionVipResponse(<String, dynamic>{
        'is_vip': 1,
        'vip_type': 'SVIP',
        'expire_time': 1735689600,
        'remaining_days': 12,
        'auto_renew': false,
        'trace_id': 'debug-noise-ignored?',
      });
      expect(status.isSuccess, isTrue);
      expect(status.isEmpty, isFalse);
      expect(status.isVip, isTrue);
      expect(status.title, 'SVIP');
      expect(status.expireText, isNotNull);
      expect(status.expireText, isNotEmpty);
      expect(
        status.entries.any((e) => e.label == '剩余天数' && e.value == '12'),
        isTrue,
      );
      expect(
        status.entries.any((e) => e.label == '自动续费' && e.value == '否'),
        isTrue,
      );

      final envelope = parseYouthUnionVipResponse(<String, dynamic>{
        'status': 1,
        'errcode': 0,
        'data': <String, dynamic>{'is_vip': 0, 'vip_type': '概念版'},
      });
      expect(envelope.isSuccess, isTrue);
      expect(envelope.isVip, isFalse);
      expect(envelope.title, '概念版');

      final failed = parseYouthUnionVipResponse(<String, dynamic>{
        'status': 0,
        'errcode': 10000,
        'error': '系统繁忙',
        'data': <String, dynamic>{},
      });
      expect(failed.isSuccess, isFalse);
      expect(failed.errorMessage, '系统繁忙');
      expect(failed.isEmpty, isTrue);

      final empty = parseYouthUnionVipResponse(<String, dynamic>{});
      expect(empty.isSuccess, isTrue);
      expect(empty.isEmpty, isTrue);
    });
  });
}
