import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/user_activity.dart';

void main() {
  group('isSuccessEnvelope / envelopeErrorMessage', () {
    test('成功信封：status 1/200 或缺省且错误码为 0 或缺省', () {
      expect(isSuccessEnvelope({'status': 1, 'err_code': 0}), isTrue);
      expect(isSuccessEnvelope({'status': 200, 'error_code': 0}), isTrue);
      expect(isSuccessEnvelope({'status': '1'}), isTrue);
      expect(isSuccessEnvelope({'status': '200', 'errcode': '0'}), isTrue);
      expect(isSuccessEnvelope({}), isTrue);
      expect(isSuccessEnvelope({'data': []}), isTrue);
      // 已解包形态：裸 Map、{'data': [...]} 都应视为成功。
      expect(
        isSuccessEnvelope({
          'messages': [
            {'id': 1},
          ],
        }),
        isTrue,
      );
      expect(
        isSuccessEnvelope({
          'data': [
            {'id': 1},
          ],
        }),
        isTrue,
      );
    });

    test('失败信封识别与文案', () {
      final failure = {'status': 0, 'err_code': 1001, 'error': '上游校验失败'};
      expect(isSuccessEnvelope(failure), isFalse);
      expect(envelopeErrorMessage(failure), '上游校验失败');
      expect(isSuccessEnvelope({'status': 1, 'err_code': 20010}), isFalse);
      expect(isSuccessEnvelope({'status': 1, 'errorCode': '500'}), isFalse);
      expect(isSuccessEnvelope({'status': 200, 'errCode': 1}), isFalse);
      expect(isSuccessEnvelope({'error': 'token invalid'}), isFalse);
      expect(isSuccessEnvelope({'status': 0}), isFalse);
      expect(envelopeErrorMessage({'status': 0}), contains('0'));
      // 真实链路保留的失败信封（unwrapData 不再展平）。
      final preserved = {
        'status': 0,
        'errcode': 20028,
        'data': <String, dynamic>{},
      };
      expect(isSuccessEnvelope(preserved), isFalse);
      expect(envelopeErrorMessage(preserved), contains('20028'));
      expect(
        isSuccessEnvelope({'status': 1, 'err_code': 0, 'error': ''}),
        isTrue,
      );
    });
  });

  group('关注消息解析', () {
    test('嵌套歌曲对象 / 内嵌 JSON / 数字字符串 / 秒级时间 / 封面占位符', () {
      final result = parseFollowMessageResponse({
        'status': 1,
        'err_code': 0,
        'data': {
          'messages': [
            {
              'msgid': 101,
              'msg': '周杰伦发布了新歌',
              'time': 1735123200,
              'song': {
                'songname': '晴天',
                'author_name': '周杰伦',
                'hash': 'HASH_A',
                'mixsongid': 555,
                'album_audio_id': '666',
                'album_name': '叶惠美',
                'timelength': '269000',
                'sizable_cover': 'https://img.example.com/{size}/a.jpg',
              },
            },
            {
              'id': 'm2',
              'content':
                  '{"songname":"七里香","hash":"HASH_B","author_name":"周杰伦","duration":"299.5"}',
            },
            {
              'id': 'm3',
              'title': '直播预告',
              'msg': '今晚八点直播',
              'addtime': '1735036800',
            },
          ],
        },
      });
      expect(result.isSuccess, isTrue);
      expect(result.items, hasLength(3));

      final first = result.items[0];
      expect(first.displayTitle, '晴天');
      expect(first.summary, '周杰伦发布了新歌');
      expect(first.artistName, '周杰伦');
      expect(first.coverUrl, 'https://img.example.com/480/a.jpg');
      expect(first.duration, const Duration(milliseconds: 269000));
      expect(
        first.time,
        DateTime.fromMillisecondsSinceEpoch(1735123200 * 1000),
      );
      expect(first.canPlay, isTrue);
      final song = first.toSong()!;
      expect(song.title, '晴天');
      expect(song.hash, 'HASH_A');
      expect(song.id, '555');
      expect(song.albumAudioId, '666');
      expect(song.albumName, '叶惠美');
      expect(song.coverUrl, 'https://img.example.com/480/a.jpg');
      expect(song.duration, const Duration(milliseconds: 269000));

      final second = result.items[1];
      expect(second.songName, '七里香');
      expect(second.text, isNull);
      expect(second.hash, 'HASH_B');
      expect(second.duration, const Duration(milliseconds: 299500));
      expect(second.canPlay, isTrue);

      final third = result.items[2];
      expect(third.displayTitle, '直播预告');
      expect(third.summary, '今晚八点直播');
      expect(third.canPlay, isFalse);
      expect(third.toSong(), isNull);
      expect(
        third.time,
        DateTime.fromMillisecondsSinceEpoch(1735036800 * 1000),
      );
    });

    test('空数据与失败信封区分', () {
      final empty = parseFollowMessageResponse({
        'status': 1,
        'err_code': 0,
        'data': {'messages': []},
      });
      expect(empty.isSuccess, isTrue);
      expect(empty.items, isEmpty);

      final emptyTopList = parseFollowMessageResponse({
        'status': 1,
        'data': [],
      });
      expect(emptyTopList.isSuccess, isTrue);
      expect(emptyTopList.items, isEmpty);

      final failure = parseFollowMessageResponse({
        'status': 0,
        'err_code': 1001,
        'error': '未登录',
      });
      expect(failure.isSuccess, isFalse);
      expect(failure.items, isEmpty);
      expect(failure.errorMessage, '未登录');
    });

    test('平铺列表 / data.list / 数字键映射均可解析', () {
      final r1 = parseFollowMessageResponse({
        'status': 1,
        'data': {
          'list': [
            {'name': '消息一', 'hash': 'H1'},
          ],
        },
      });
      expect(r1.items.single.displayTitle, '消息一');

      final r2 = parseFollowMessageResponse({
        'status': 1,
        'data': [
          {'name': '消息二'},
        ],
      });
      expect(r2.items.single.displayTitle, '消息二');

      final r3 = parseFollowMessageResponse({
        'status': 1,
        'data': {
          '0': {'name': '消息三'},
          '1': {'name': '消息四'},
        },
      });
      expect(r3.items.map((e) => e.displayTitle), ['消息三', '消息四']);
    });
  });

  group('视频收藏/喜欢解析', () {
    test('收藏列表：info 列表 + hasMore/total + 字段容错', () {
      final result = parseVideoCollectResponse(
        {
          'status': 1,
          'error_code': 0,
          'data': {
            'info': [
              {
                'video_id': 11,
                'video_hash': 'VHASH_1',
                'title': '演唱会现场',
                'author_name': '周杰伦',
                'cover_url': 'https://img.example.com/{size}/v.jpg',
                'duration': 185,
                'collect_time': 1735123200,
              },
              {
                'id': 'v2',
                'file_hash': 'VHASH_2',
                'name': 12345,
                'nickname': '歌迷',
                'time_length': '75.5',
              },
            ],
            'has_more': 1,
            'total': 40,
          },
        },
        page: 1,
        pageSize: 30,
      );
      expect(result.isSuccess, isTrue);
      expect(result.hasMore, isTrue);
      expect(result.total, 40);
      expect(result.items, hasLength(2));

      final first = result.items[0];
      expect(first.id, '11');
      expect(first.hash, 'VHASH_1');
      expect(first.title, '演唱会现场');
      expect(first.author, '周杰伦');
      expect(first.coverUrl, 'https://img.example.com/480/v.jpg');
      expect(first.duration, const Duration(seconds: 185));
      expect(
        first.time,
        DateTime.fromMillisecondsSinceEpoch(1735123200 * 1000),
      );
      expect(first.canOpen, isTrue);

      final second = result.items[1];
      expect(second.title, '12345');
      expect(second.author, '歌迷');
      expect(second.duration, const Duration(milliseconds: 75500));
      expect(second.canOpen, isTrue);
    });

    test('收藏列表分页 hasMore 推导：显式标记优先、total 次之、满页兜底', () {
      final explicitFalse = parseVideoCollectResponse(
        {
          'status': 1,
          'data': {
            'list': [
              {'hash': 'a'},
            ],
            'has_more': 0,
          },
        },
        page: 1,
        pageSize: 1,
      );
      expect(explicitFalse.hasMore, isFalse);

      final byTotal = parseVideoCollectResponse(
        {
          'status': 1,
          'data': {
            'list': [
              {'hash': 'a'},
              {'hash': 'b'},
            ],
            'total': 5,
          },
        },
        page: 1,
        pageSize: 2,
      );
      expect(byTotal.hasMore, isTrue);

      final lastPage = parseVideoCollectResponse(
        {
          'status': 1,
          'data': {
            'list': [
              {'hash': 'e'},
            ],
            'total': 5,
          },
        },
        page: 3,
        pageSize: 2,
      );
      expect(lastPage.hasMore, isFalse);

      final fullPage = parseVideoCollectResponse(
        {
          'status': 1,
          'data': {
            'list': [
              {'hash': 'a'},
              {'hash': 'b'},
            ],
          },
        },
        page: 1,
        pageSize: 2,
      );
      expect(fullPage.hasMore, isTrue);

      final partialPage = parseVideoCollectResponse(
        {
          'status': 1,
          'data': {
            'list': [
              {'hash': 'a'},
            ],
          },
        },
        page: 1,
        pageSize: 2,
      );
      expect(partialPage.hasMore, isFalse);

      final empty = parseVideoCollectResponse(
        {
          'status': 1,
          'data': {'list': []},
        },
        page: 1,
        pageSize: 2,
      );
      expect(empty.isSuccess, isTrue);
      expect(empty.items, isEmpty);
      expect(empty.hasMore, isFalse);
    });

    test('喜欢视频单页解析与失败信封', () {
      final result = parseVideoLoveResponse({
        'status': 1,
        'data': {
          'list': [
            {'hash': 'LIKE_1', 'video_name': '喜欢的视频', 'username': '作者甲'},
          ],
          'total': 10,
        },
      });
      expect(result.isSuccess, isTrue);
      expect(result.items.single.title, '喜欢的视频');
      expect(result.items.single.author, '作者甲');
      expect(result.hasMore, isTrue);

      final failure = parseVideoLoveResponse({
        'status': 0,
        'err_code': 500,
        'errmsg': '服务异常',
      });
      expect(failure.isSuccess, isFalse);
      expect(failure.errorMessage, '服务异常');
    });
  });

  group('视频地址解析', () {
    test('data.url / 列表 / 协议相对地址 / 失败信封', () {
      expect(
        parseVideoUrlResponse({
          'status': 1,
          'data': {'url': 'https://v.example.com/a.mp4'},
        }),
        'https://v.example.com/a.mp4',
      );
      expect(
        parseVideoUrlResponse({
          'status': 1,
          'data': {'play_url': '//v.example.com/b.mp4'},
        }),
        'https://v.example.com/b.mp4',
      );
      expect(
        parseVideoUrlResponse({
          'status': 1,
          'data': {
            'urls': [
              {'url': 'http://v.example.com/c.mp4'},
            ],
          },
        }),
        'http://v.example.com/c.mp4',
      );
      expect(
        parseVideoUrlResponse({
          'status': 1,
          'data': {'url': 'ftp://bad'},
        }),
        isNull,
      );
      expect(
        parseVideoUrlResponse({'status': 1, 'data': <String, dynamic>{}}),
        isNull,
      );
      expect(
        parseVideoUrlResponse({
          'status': 0,
          'err_code': 1,
          'data': {'url': 'https://v.example.com/a.mp4'},
        }),
        isNull,
      );
    });
  });

  group('收藏数量解析', () {
    test('支持 data 数字 / data.count / 根 total / 映射求和', () {
      expect(parseFavoriteCountResponse({'status': 1, 'data': 128}), 128);
      expect(parseFavoriteCountResponse({'status': 1, 'data': '88'}), 88);
      expect(
        parseFavoriteCountResponse({
          'status': 1,
          'data': {'count': 66},
        }),
        66,
      );
      expect(
        parseFavoriteCountResponse({
          'status': 1,
          'data': {'total': '42'},
        }),
        42,
      );
      expect(parseFavoriteCountResponse({'status': 1, 'total': 7}), 7);
      expect(
        parseFavoriteCountResponse({
          'status': 1,
          'error_code': 0,
          'data': {'1': 2, '2': 3},
        }),
        5,
      );
      // 空列表不代表 0：接口未返回/不适用时返回 null，避免误显示「0 首」。
      expect(parseFavoriteCountResponse({'status': 1, 'data': []}), isNull);
      // 已解包形态：裸 Map 按歌曲计数。
      expect(parseFavoriteCountResponse({'count': 3}), 3);
      expect(
        parseFavoriteCountResponse({
          'data': {'mix_1': 2},
        }),
        2,
      );
    });

    test('失败信封 / 无法解析返回 null', () {
      expect(
        parseFavoriteCountResponse({
          'status': 0,
          'err_code': 1001,
          'data': {'count': 99},
        }),
        isNull,
      );
      expect(
        parseFavoriteCountResponse({'status': 1, 'data': <String, dynamic>{}}),
        isNull,
      );
      expect(parseFavoriteCountResponse({'status': 1, 'data': 'abc'}), isNull);
      expect(parseFavoriteCountResponse({'status': 1, 'data': -1}), isNull);
      expect(
        parseFavoriteCountResponse({
          'status': 0,
          'errcode': 20028,
          'data': <String, dynamic>{},
        }),
        isNull,
      );
    });
  });

  group('已解包形态与失败信封（真实链路）', () {
    test('关注消息：裸 Map / 裸列表包装 / 保留的失败信封', () {
      final bareMap = parseFollowMessageResponse({
        'messages': [
          {'title': '裸 Map 消息', 'hash': 'H1'},
        ],
      });
      expect(bareMap.isSuccess, isTrue);
      expect(bareMap.items.single.displayTitle, '裸 Map 消息');

      final wrappedList = parseFollowMessageResponse({
        'data': [
          {'title': '裸列表包装消息'},
        ],
      });
      expect(wrappedList.isSuccess, isTrue);
      expect(wrappedList.items.single.displayTitle, '裸列表包装消息');

      final failure = parseFollowMessageResponse({
        'status': 0,
        'errcode': 20028,
        'data': <String, dynamic>{},
      });
      expect(failure.isSuccess, isFalse);
      expect(failure.items, isEmpty);
    });

    test('视频列表：裸 Map / 裸列表包装 / 保留的失败信封', () {
      final bareCollect = parseVideoCollectResponse(
        {
          'info': [
            {'hash': 'h1'},
          ],
          'has_more': 1,
        },
        page: 1,
        pageSize: 30,
      );
      expect(bareCollect.isSuccess, isTrue);
      expect(bareCollect.hasMore, isTrue);
      expect(bareCollect.items.single.hash, 'h1');

      final wrappedList = parseVideoCollectResponse(
        {
          'data': [
            {'hash': 'h2'},
          ],
        },
        page: 1,
        pageSize: 30,
      );
      expect(wrappedList.isSuccess, isTrue);
      expect(wrappedList.items.single.hash, 'h2');
      expect(wrappedList.hasMore, isFalse);

      final bareLove = parseVideoLoveResponse({
        'list': [
          {'hash': 'l1'},
        ],
        'total': 1,
      });
      expect(bareLove.isSuccess, isTrue);
      expect(bareLove.items.single.hash, 'l1');

      final failure = {
        'status': 0,
        'errcode': 20028,
        'data': <String, dynamic>{},
      };
      expect(
        parseVideoCollectResponse(failure, page: 1, pageSize: 30).isSuccess,
        isFalse,
      );
      expect(parseVideoLoveResponse(failure).isSuccess, isFalse);
    });

    test('视频地址与收藏数：裸 Map / 失败信封', () {
      expect(
        parseVideoUrlResponse({'url': 'https://v.example.com/bare.mp4'}),
        'https://v.example.com/bare.mp4',
      );
      expect(
        parseVideoUrlResponse({
          'status': 0,
          'errcode': 20028,
          'data': <String, dynamic>{},
        }),
        isNull,
      );
    });
  });

  group('parseFlexibleDateTime / formatRelativeTime', () {
    test('时间戳单位容错', () {
      final sec = DateTime(2025, 1, 1);
      final ms = sec.millisecondsSinceEpoch;
      expect(parseFlexibleDateTime(ms ~/ 1000), sec);
      expect(parseFlexibleDateTime(ms), sec);
      expect(parseFlexibleDateTime('$ms'), sec);
      expect(parseFlexibleDateTime('${ms ~/ 1000}'), sec);
      expect(parseFlexibleDateTime(ms * 1000), sec);
      expect(parseFlexibleDateTime('2025-01-01T00:00:00'), sec);
      expect(parseFlexibleDateTime(0), isNull);
      expect(parseFlexibleDateTime('not a time'), isNull);
      expect(parseFlexibleDateTime(null), isNull);
    });

    test('相对时间分段', () {
      final now = DateTime(2026, 12, 25, 12);
      expect(formatRelativeTime(null, now: now), '');
      expect(
        formatRelativeTime(now.subtract(const Duration(seconds: 20)), now: now),
        '刚刚',
      );
      expect(
        formatRelativeTime(now.add(const Duration(seconds: 30)), now: now),
        '刚刚',
      );
      expect(
        formatRelativeTime(now.subtract(const Duration(minutes: 5)), now: now),
        '5 分钟前',
      );
      expect(
        formatRelativeTime(now.subtract(const Duration(hours: 3)), now: now),
        '3 小时前',
      );
      expect(
        formatRelativeTime(now.subtract(const Duration(hours: 30)), now: now),
        '昨天',
      );
      expect(
        formatRelativeTime(now.subtract(const Duration(days: 3)), now: now),
        '3 天前',
      );
      expect(formatRelativeTime(DateTime(2026, 11, 20, 8), now: now), '11-20');
      expect(
        formatRelativeTime(DateTime(2025, 1, 2, 8), now: now),
        '2025-01-02',
      );
    });
  });
}
