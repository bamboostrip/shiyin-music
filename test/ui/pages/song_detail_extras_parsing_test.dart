// 歌曲详情增强模块：容错解析单测（失败信封、多容器层级、字段混用）。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/song_extras.dart';

void main() {
  group('isExtrasEnvelopeSuccess', () {
    test('缺省 / status 1 / 200 / 错误码 0 视为成功', () {
      expect(isExtrasEnvelopeSuccess(const {}), isTrue);
      expect(isExtrasEnvelopeSuccess(const {'status': 1}), isTrue);
      expect(isExtrasEnvelopeSuccess(const {'status': '200'}), isTrue);
      expect(isExtrasEnvelopeSuccess(const {'err_code': 0}), isTrue);
      expect(isExtrasEnvelopeSuccess(const {'error_code': '0'}), isTrue);
      expect(
        isExtrasEnvelopeSuccess(const {'errcode': 0, 'status': 1}),
        isTrue,
      );
    });

    test('status 非 1/200 或错误码非 0 视为失败', () {
      expect(isExtrasEnvelopeSuccess(const {'status': 0}), isFalse);
      expect(isExtrasEnvelopeSuccess(const {'status': '500'}), isFalse);
      expect(isExtrasEnvelopeSuccess(const {'errcode': 1}), isFalse);
      expect(isExtrasEnvelopeSuccess(const {'status': 1, 'errCode': 300}), isFalse);
      expect(
        isExtrasEnvelopeSuccess(const {'errcode': 0, 'error_code': 1}),
        isFalse,
      );
    });
  });

  group('更多版本 audioRelated', () {
    test('总数：兼容 data.total / data[0].total / 数字字符串', () {
      expect(
        parseAudioRelatedTotal(const {
          'status': 1,
          'error_code': 0,
          'data': {'total': 7},
        }),
        7,
      );
      expect(
        parseAudioRelatedTotal(const {
          'status': 1,
          'data': {'total': '8'},
        }),
        8,
      );
      expect(
        parseAudioRelatedTotal(const {
          'status': 1,
          'data': [
            {'total': 6},
          ],
        }),
        6,
      );
      expect(
        parseAudioRelatedTotal(const {
          'status': 0,
          'err_code': -1,
          'data': {'total': 5},
        }),
        isNull,
      );
    });

    test('分页：data.info 列表映射为 Song（歌名清洗/封面/时长/标签）', () {
      final page = parseAudioRelatedPage(const {
        'status': 1,
        'error_code': 0,
        'data': {
          'total': 2,
          'info': [
            {
              'audio_id': 111,
              'album_audio_id': 9002,
              'audio_name': '歌手A - 原曲 (伴奏)',
              'author_name': '歌手A',
              'hash': 'ABC123',
              'album_id': 777,
              'album_name': '专辑A',
              'timelength': 245000,
              'sizable_cover': 'http://img.example/{size}/cover.jpg',
              'audio_tags': [
                {'tag_id': 1, 'tag_name': '伴奏'},
              ],
              'trans_param': {
                'union_cover': 'http://img.example/{size}/union.jpg',
              },
            },
            {
              'audio_name': '原曲 (Live)',
              'author_name': '歌手B',
              'mixsongid': '9003',
              'FileHash': 'DEF456',
              'duration': 180000,
              'cover': '//img.example/live.jpg',
            },
          ],
        },
      });
      expect(page, isNotNull);
      expect(page!.total, 2);
      expect(page.versions.length, 2);
      final first = page.versions.first;
      expect(first.song.title, '原曲 (伴奏)');
      expect(first.song.artist, '歌手A');
      expect(first.song.hash, 'ABC123');
      expect(first.song.id, '9002');
      expect(first.song.albumAudioId, '9002');
      expect(first.song.albumId, '777');
      expect(first.song.albumName, '专辑A');
      expect(first.song.duration, const Duration(milliseconds: 245000));
      expect(first.song.coverUrl, 'http://img.example/480/union.jpg');
      expect(first.tags, ['伴奏']);
      expect(first.playable, isTrue);

      final second = page.versions[1];
      expect(second.song.title, '原曲 (Live)');
      expect(second.song.artist, '歌手B');
      expect(second.song.hash, 'DEF456');
      expect(second.song.albumAudioId, '9003');
      expect(second.song.duration, const Duration(milliseconds: 180000));
      expect(second.song.coverUrl, 'https://img.example/live.jpg');
    });

    test('分页：兼容 data.lists 容器，失败信封返回 null，空列表返回空', () {
      final page = parseAudioRelatedPage(const {
        'status': 1,
        'data': {
          'lists': [
            {'songname': '版本B', 'singername': '歌手C', 'hash': 'H_B'},
          ],
        },
      });
      expect(page!.versions.single.song.title, '版本B');
      expect(page.versions.single.song.artist, '歌手C');

      expect(
        parseAudioRelatedPage(const {
          'status': 0,
          'err_code': -1,
          'data': {
            'info': [
              {'audio_name': '不该被解析', 'hash': 'X'},
            ],
          },
        }),
        isNull,
      );
      final empty = parseAudioRelatedPage(const {
        'status': 1,
        'error_code': 0,
        'data': {'total': 0, 'info': []},
      });
      expect(empty, isNotNull);
      expect(empty!.versions, isEmpty);
    });

    test('无 hash 的版本映射为不可播放而不是抛异常', () {
      final version = parseSongVersion(const {
        'audio_name': '原曲 (伴奏)',
        'author_name': '歌手A',
        'album_audio_id': 9004,
      });
      expect(version, isNotNull);
      expect(version!.playable, isFalse);
      expect(version.song.albumAudioId, '9004');
      expect(parseSongVersion(const {}), isNull);
    });
  });

  group('特权 / 音质 privilegeLite', () {
    test('data 数组 + hash 匹配 + relate_goods 递归解析', () {
      final privilege = parsePrivilegeLite(const {
        'status': 1,
        'error_code': 0,
        'data': [
          {'hash': 'OTHER', 'privilege': 8, 'quality': '128'},
          {
            'hash': 'HASH_CURRENT',
            'privilege': 10,
            'quality': '320',
            'status': '0',
            'relate_goods': [
              {'quality': '128', 'privilege': 8},
              {'quality': 'flac', 'privilege': 10},
              {'quality': 'high', 'privilege': '10'},
            ],
          },
        ],
      }, hash: 'hash_current');
      expect(privilege, isNotNull);
      expect(privilege!.privilege, 10);
      expect(privilege.needsVip, isTrue);
      expect(privilege.isFree, isFalse);
      expect(privilege.tierLabel, 'VIP');
      expect(privilege.qualityLabels, ['Hi-Res', '无损', '高品', '标准']);
      expect(privilege.badges, ['VIP', 'Hi-Res', '无损']);
    });

    test('data.info 包裹 + 免费标识 + camelCase relateGoods', () {
      final privilege = parsePrivilegeLite(const {
        'status': 1,
        'data': {
          'info': [
            {
              'hash': 'h',
              'privilege': '8',
              'quality': 'flac',
              'relateGoods': [
                {'quality': '320', 'privilege': 10},
              ],
            },
          ],
        },
      });
      expect(privilege, isNotNull);
      expect(privilege!.tierLabel, '免费');
      expect(privilege.qualityLabels, ['无损', '高品']);
      expect(privilege.badges, ['免费', '无损', '高品']);
    });

    test('失败信封 / 空数据返回 null', () {
      expect(
        parsePrivilegeLite(const {
          'status': 0,
          'err_code': -1,
          'data': [
            {'privilege': 8, 'quality': '128'},
          ],
        }),
        isNull,
      );
      expect(parsePrivilegeLite(const {'status': 1, 'data': []}), isNull);
      expect(parsePrivilegeLite(const {'status': 1, 'data': {}}), isNull);
    });
  });

  group('MV / video', () {
    test('kmrAudioMv：data 二维数组展平、封面/时长/字段容错', () {
      final mvs = parseAudioMvList(const {
        'status': 1,
        'error_code': 0,
        'data': [
          [
            {
              'video_id': 123,
              'mv_name': '原曲 MV',
              'singer': '歌手A',
              'thumb': 'http://img.example/{size}/thumb.jpg',
              'hdpic': null,
              'duration': 245000,
              'have_mp4': 1,
            },
          ],
          [
            {'hash': 'MV_HASH_ONLY', 'mv_name': 'Live MV', 'duration': 180},
          ],
        ],
      });
      expect(mvs.length, 2);
      expect(mvs.first.videoId, '123');
      expect(mvs.first.displayName, '原曲 MV');
      expect(mvs.first.singer, '歌手A');
      expect(mvs.first.coverUrl, 'http://img.example/480/thumb.jpg');
      expect(mvs.first.duration, const Duration(milliseconds: 245000));
      expect(mvs[1].hash, 'MV_HASH_ONLY');
      expect(mvs[1].duration, const Duration(seconds: 180));
    });

    test('kmrAudioMv：对象分组数组递归收集（已知 / 未知 key 包裹均不漏）', () {
      final grouped = parseAudioMvList(const {
        'status': 1,
        'error_code': 0,
        'data': [
          {
            'album_audio_id': 9001,
            'mv_list': [
              {'video_id': 111, 'mv_name': '分组 MV1', 'duration': 100000},
            ],
          },
          {
            'mv_detail': {
              'video_id': 222,
              'mv_name': '分组 MV2',
              'hash': 'MV_H2',
            },
          },
          {
            'mv_name': '无 id 分组',
            'info': [
              {'video_id': 333, 'mv_name': '分组 MV3'},
            ],
          },
          {
            'album_audio_id': 9002,
            'mv_list': [],
          },
        ],
      });
      expect(grouped.map((m) => m.videoId).toList(), ['111', '222', '333']);
      expect(grouped.first.duration, const Duration(milliseconds: 100000));
      expect(grouped[1].hash, 'MV_H2');
      expect(grouped.last.videoId, '333');
    });

    test('kmrAudioMv：失败 / 空 / 无可用 id 返回空列表', () {
      expect(
        parseAudioMvList(const {
          'status': 0,
          'err_code': -1,
          'data': [
            [
              {'video_id': 1},
            ],
          ],
        }),
        isEmpty,
      );
      expect(
        parseAudioMvList(const {'status': 1, 'error_code': 0, 'data': []}),
        isEmpty,
      );
      expect(
        parseAudioMvList(const {
          'status': 1,
          'data': [
            [
              {'mv_name': '无 id'},
            ],
          ],
        }),
        isEmpty,
      );
    });

    test('videoDetail 取 hash（含 h264 清晰度位）与失败降级', () {
      expect(
        parseVideoDetailHash(const {
          'status': 1,
          'error_code': 0,
          'data': [
            {
              'video_id': 11517822,
              'h264': {'fhd_hash': 'FHD_HASH', 'hd_hash': 'HD_HASH'},
            },
          ],
        }),
        'FHD_HASH',
      );
      expect(
        parseVideoDetailHash(const {
          'status': 1,
          'data': {
            'info': [
              {'hash': 'PLAIN_HASH'},
            ],
          },
        }),
        'PLAIN_HASH',
      );
      expect(
        parseVideoDetailHash(const {
          'status': 0,
          'err_code': -1,
          'data': [
            {'hash': 'X'},
          ],
        }),
        isNull,
      );
    });

    test('videoUrl 取播放地址与失败降级', () {
      expect(
        parseVideoUrl(const {
          'status': 1,
          'error_code': 0,
          'data': {
            'hash': 'FHD_HASH',
            'url': ['https://cdn.example/mv.mp4', 'https://cdn2.example/mv.mp4'],
          },
        }),
        'https://cdn.example/mv.mp4',
      );
      expect(
        parseVideoUrl(const {
          'status': 1,
          'data': [
            {'url': 'https://cdn.example/only.mp4'},
          ],
        }),
        'https://cdn.example/only.mp4',
      );
      expect(
        parseVideoUrl(const {
          'status': 0,
          'err_code': -1,
          'data': {
            'url': ['https://cdn.example/mv.mp4'],
          },
        }),
        isNull,
      );
      expect(
        parseVideoUrl(const {
          'status': 1,
          'data': {'url': []},
        }),
        isNull,
      );
    });
  });

  group('歌曲成绩单 songRanking', () {
    test('概览 data.info 与明细 data.list（camelCase / 时间戳）', () {
      final summary = parseSongRankingPage(const {
        'status': 1,
        'error_code': 0,
        'data': {
          'total': 2,
          'info': [
            {
              'rank_id': 6666,
              'rank_name': '酷狗飙升榜',
              'rank': 5,
              'rank_diff': '2',
              'rank_period': '第10期',
              'rank_date': '2026-12-20',
              'score': 12345,
            },
          ],
        },
      });
      expect(summary, isNotNull);
      expect(summary!.total, 2);
      final item = summary.items.single;
      expect(item.rankId, '6666');
      expect(item.rankName, '酷狗飙升榜');
      expect(item.rankNo, 5);
      expect(item.rankChange, 2);
      expect(item.period, '第10期');
      expect(item.date, '2026-12-20');
      expect(item.score, '12345');

      final filter = parseSongRankingPage(const {
        'status': 1,
        'data': {
          'list': [
            {
              'rankName': '酷狗新歌榜',
              'rankNo': '1',
              'rankChange': -3,
              'rankDate': 1766160000000,
              'score': '99',
            },
          ],
        },
      });
      expect(filter, isNotNull);
      final record = filter!.items.single;
      expect(record.rankName, '酷狗新歌榜');
      expect(record.rankNo, 1);
      expect(record.rankChange, -3);
      expect(record.date, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
      expect(record.score, '99');
    });

    test('聚合壳（rank_name + history）展开为明细并继承榜单名', () {
      final page = parseSongRankingPage(const {
        'status': 1,
        'data': {
          'info': [
            {
              'rank_id': 1,
              'rank_name': '榜单A',
              'history': [
                {'rank': 1, 'rank_date': '2026-01-01'},
                {'rank_no': 2, 'rank_date': '2026-01-02'},
              ],
            },
          ],
        },
      });
      expect(page, isNotNull);
      expect(page!.items.length, 2);
      expect(page.items.first.rankName, '榜单A');
      expect(page.items.first.rankNo, 1);
      expect(page.items.last.rankNo, 2);
    });

    test('失败信封返回 null，空数据返回空页', () {
      expect(
        parseSongRankingPage(const {
          'status': 0,
          'err_code': -1,
          'data': {
            'info': [
              {'rank_name': 'X'},
            ],
          },
        }),
        isNull,
      );
      final empty = parseSongRankingPage(const {
        'status': 1,
        'data': {'info': []},
      });
      expect(empty, isNotNull);
      expect(empty!.items, isEmpty);
      expect(empty.hasData, isFalse);
    });
  });

  group('K歌 / 伴奏', () {
    test('伴奏匹配字段容错（camelCase / snake_case / 失败信封）', () {
      final accompany = parseAccompanyMatching(const {
        'status': 1,
        'error_code': 0,
        'data': {
          'songId': 43522508,
          'songHash': 'HASH_CURRENT',
          'singerName': '希林娜依高',
          'fileName': '希林娜依高 - Shine Brighter',
        },
      });
      expect(accompany, isNotNull);
      expect(accompany!.hasData, isTrue);
      expect(accompany.songId, 43522508);
      expect(accompany.songHash, 'HASH_CURRENT');
      expect(accompany.singerName, '希林娜依高');
      expect(accompany.fileName, '希林娜依高 - Shine Brighter');

      final snake = parseAccompanyMatching(const {
        'status': 1,
        'data': {'song_id': '123', 'song_hash': 'H', 'singer_name': '歌手B'},
      });
      expect(snake!.songId, 123);
      expect(snake.songHash, 'H');
      expect(snake.singerName, '歌手B');

      expect(
        parseAccompanyMatching(const {
          'status': 0,
          'err_code': -1,
          'data': {'songId': 1},
        }),
        isNull,
      );
      expect(parseAccompanyMatching(const {'status': 1, 'data': {}}), isNull);
    });

    test('伴奏匹配：真实通道解包后的裸 Map 形态也能识别', () {
      final bare = parseAccompanyMatching(const {
        'songId': 43522508,
        'songHash': 'HASH_CURRENT',
        'singerName': '希林娜依高',
        'fileName': '希林娜依高 - Shine Brighter',
      });
      expect(bare, isNotNull);
      expect(bare!.matched, isTrue);
      expect(bare.songId, 43522508);
      expect(bare.songHash, 'HASH_CURRENT');
      expect(bare.singerName, '希林娜依高');

      // 字段名未知但 data 本体非空：仍视为匹配成功（展示「伴奏已匹配」）。
      final unknownFields = parseAccompanyMatching(const {'matched_opus': 1});
      expect(unknownFields, isNotNull);
      expect(unknownFields!.hasData, isTrue);

      // 裸空 Map / 仅信封字段：视为无数据。
      expect(parseAccompanyMatching(const {}), isNull);
      expect(
        parseAccompanyMatching(const {'status': 1, 'error_code': 0}),
        isNull,
      );
    });

    test('K 歌总数容错与失败降级', () {
      expect(
        parseAudioKtvTotal(const {
          'status': 1,
          'error_code': 0,
          'data': {'total': 12},
        }),
        12,
      );
      expect(
        parseAudioKtvTotal(const {
          'status': 1,
          'data': {'opusNum': '7'},
        }),
        7,
      );
      expect(parseAudioKtvTotal(const {'status': 1, 'data': 5}), 5);
      expect(
        parseAudioKtvTotal(const {
          'status': 0,
          'err_code': -1,
          'data': {'total': 12},
        }),
        isNull,
      );
      expect(parseAudioKtvTotal(const {'status': 1, 'data': {}}), isNull);
    });
  });

  group('歌曲 / 歌手图片', () {
    test('audioImages 二维数组 + imgs 映射 + 去重 + 尺寸归一', () {
      final images = parseSongImageList(const {
        'errcode': 0,
        'status': 1,
        'error_code': 0,
        'data': [
          [
            {
              'author_id': 1,
              'author_name': 'GRAHAM',
              'imgs': {
                '1': [
                  {'id': 1, 'sizable_portrait': 'http://img.example/{size}/a.jpg'},
                  {'id': 2, 'sizable_portrait': 'http://img.example/{size}/a.jpg'},
                  {'id': 3, 'sizable_portrait': 'http://img.example/{size}/b.jpg'},
                ],
              },
            },
          ],
        ],
      });
      expect(images.length, 2);
      expect(images.first.url, 'http://img.example/480/a.jpg');
      expect(images.first.caption, 'GRAHAM');
      expect(images.last.url, 'http://img.example/480/b.jpg');
    });

    test('images 嵌套分组 + 失败信封', () {
      final images = parseSongImageList(const {
        'status': 1,
        'error_code': 0,
        'data': {
          'album': [
            {'album_name': '专辑A', 'sizable_cover': 'https://img.example/c.jpg'},
          ],
          'author': [
            {'author_name': 'GRAHAM', 'sizable_portrait': 'https://img.example/p.jpg'},
          ],
        },
      });
      expect(images.map((e) => e.url).toSet(), {
        'https://img.example/c.jpg',
        'https://img.example/p.jpg',
      });
      expect(
        parseSongImageList(const {
          'errcode': 1,
          'data': [
            [
              {'sizable_portrait': 'https://img.example/a.jpg'},
            ],
          ],
        }),
        isEmpty,
      );
      expect(
        parseSongImageList(const {'status': 1, 'data': []}),
        isEmpty,
      );
    });
  });
}
