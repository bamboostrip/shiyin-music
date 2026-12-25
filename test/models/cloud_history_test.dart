import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';

void main() {
  group('CloudPlayHistoryPage.fromJson', () {
    test('songs 优先于 list，兼容数字/字符串混用与 bp/has_more 字符串', () {
      final page = CloudPlayHistoryPage.fromJson({
        'bp': 'cursor-2',
        'has_more': '1',
        'songs': [
          {
            'op': '1',
            'ot': '1700000000',
            'pc': '3',
            'mxid': '9001',
            'history_id': 123456,
            'info': {
              'songname': '晴天',
              'singerinfo': [
                {
                  'id': 10,
                  'name': '周杰伦',
                  'singer_pic': '//c1.kgimg.com/{size}/singer.jpg',
                },
              ],
              'hash': 'HASH_A',
              'album_id': 77,
              'album_name': '叶惠美',
              'cover': '//c1.kgimg.com/{size}/cover.jpg',
              'timelen': 269000,
              'mixsongid': 9001,
              'audio_id': 555,
              'fileid': '666',
            },
          },
        ],
        'list': [
          {'mxid': 111, 'op': 1},
        ],
      });
      expect(page.cursor, 'cursor-2');
      expect(page.hasMore, isTrue);
      expect(page.items.length, 1);
      final item = page.items.single;
      expect(item.mixSongId, 9001);
      expect(item.playedAtUnixSeconds, 1700000000);
      expect(item.playCount, 3);
      expect(item.operation, 1);
      expect(item.isTombstone, isFalse);
      expect(item.historyId, '123456');
      final info = item.info!;
      expect(info.name, '晴天');
      expect(info.singerText, '周杰伦');
      expect(info.singers.single.id, '10');
      expect(info.singers.single.name, '周杰伦');
      expect(
        info.singers.single.singerPic,
        'https://imge.kugou.com/400/singer.jpg',
      );
      expect(info.hash, 'HASH_A');
      expect(info.albumId, '77');
      expect(info.albumName, '叶惠美');
      expect(info.cover, 'https://imge.kugou.com/400/cover.jpg');
      expect(info.durationMs, 269000);
      expect(info.mixSongId, 9001);
      expect(info.audioId, '555');
      expect(info.fileId, '666');
    });

    test('songs 缺失时回退 list，并兼容外层 data 包裹', () {
      final page = CloudPlayHistoryPage.fromJson({
        'status': 1,
        'data': {
          'bp': 0,
          'has_more': 'false',
          'list': [
            {'mxid': 42, 'ot': 1700000001, 'pc': 1},
          ],
        },
      });
      expect(page.cursor, '0');
      expect(page.hasMore, isFalse);
      expect(page.items.single.mixSongId, 42);
    });

    test('has_more 支持 bool / 数字 / 字符串，缺省按 items 与 bp 判断', () {
      final cases = <Object, bool>{
        true: true,
        false: false,
        1: true,
        0: false,
        2: true,
        '1': true,
        '0': false,
        'true': true,
        'TRUE': true,
        'false': false,
      };
      for (final entry in cases.entries) {
        final page = CloudPlayHistoryPage.fromJson({
          'bp': 'cursor-1',
          'has_more': entry.key,
          'list': const [],
        });
        expect(page.hasMore, entry.value, reason: 'has_more=${entry.key}');
      }

      // 缺 has_more 但有 bp + songs → 还有更多。
      final missingFlagWithItems = CloudPlayHistoryPage.fromJson({
        'bp': 'cursor-2',
        'songs': [
          {'mxid': 1},
        ],
      });
      expect(missingFlagWithItems.hasMore, isTrue);

      // has_more=1 但没有 bp → false。
      final flagWithoutBp = CloudPlayHistoryPage.fromJson({
        'has_more': 1,
        'songs': [
          {'mxid': 1},
        ],
      });
      expect(flagWithoutBp.hasMore, isFalse);

      // 缺 has_more 且列表为空 → 即使有 bp 也没有更多。
      final missing = CloudPlayHistoryPage.fromJson({
        'bp': 'cursor-3',
        'list': const [],
      });
      expect(missing.hasMore, isFalse);
      expect(missing.cursor, 'cursor-3');
      expect(missing.items, isEmpty);

      final empty = CloudPlayHistoryPage.fromJson({'list': const []});
      expect(empty.hasMore, isFalse);
      expect(empty.cursor, isNull);
      expect(empty.items, isEmpty);
    });

    test('op=0 识别为墓碑记录，缺省 op 默认为 1', () {
      final page = CloudPlayHistoryPage.fromJson({
        'list': [
          {'mxid': 1, 'op': 0, 'history_id': 'h-1'},
          {'mxid': 2, 'operation': '0'},
          {'mxid': 3},
          {
            'mxid': '4',
            'op': '1',
            'pc': '2',
            'ot': '1700000002',
            'history_id': 'h-4',
          },
        ],
      });
      expect(page.items[0].isTombstone, isTrue);
      expect(page.items[0].info, isNull, reason: '无歌曲字段的墓碑记录 info 为空');
      expect(page.items[0].historyId, 'h-1');
      expect(page.items[1].isTombstone, isTrue);
      expect(page.items[2].operation, 1);
      expect(page.items[2].isTombstone, isFalse);
      expect(page.items[3].isTombstone, isFalse);
      expect(page.items[3].mixSongId, 4);
      expect(page.items[3].playedAtUnixSeconds, 1700000002);
      expect(page.items[3].playCount, 2);
      expect(page.items[3].historyId, 'h-4');
    });

    test('无 info 时从记录自身解析歌曲信息（覆盖字段别名）', () {
      final page = CloudPlayHistoryPage.fromJson({
        'songs': [
          {
            'mxid': 7788,
            'op': 1,
            'ot': 1700000100,
            'pc': 1,
            'history_id': 'self-1',
            'filename': '夜曲.flac',
            'authors': [
              {'author_id': 'a1', 'author_name': '周杰伦'},
              {'author_id': 'a2', 'author_name': '方文山'},
            ],
            'hash_std': 'HASH_B',
            'album_id': '88',
            'album_name': '十一月的萧邦',
            'album_sizable_cover': 'http://c1.kgimg.com/{size}/album.jpg',
            'timelength': 227,
            'audio_id': 112233,
            'fileid': 445566,
          },
        ],
      });
      final item = page.items.single;
      expect(item.mixSongId, 7788);
      final info = item.info!;
      expect(info.name, '夜曲.flac');
      expect(info.singerText, '周杰伦、方文山');
      expect(info.singers.map((singer) => singer.id), ['a1', 'a2']);
      expect(info.hash, 'HASH_B');
      expect(info.albumId, '88');
      expect(info.albumName, '十一月的萧邦');
      expect(info.cover, 'https://imge.kugou.com/400/album.jpg');
      expect(info.durationMs, 227);
      expect(info.audioId, '112233');
      expect(info.fileId, '445566');
    });

    test('根 mxid <= 0 视为未提供回退 info.mixSongId；根 mxid > 0 回填 info', () {
      final fallback = CloudPlayHistoryPage.fromJson({
        'songs': [
          {
            'mxid': 0,
            'info': {'mixsongid': 9001, 'songname': '晴天'},
          },
          {
            'mxid': -1,
            'info': {'mix_song_id': 9002, 'songname': '稻香'},
          },
        ],
      });
      expect(fallback.items[0].mixSongId, 9001);
      expect(fallback.items[1].mixSongId, 9002);

      final backfill = CloudPlayHistoryPage.fromJson({
        'songs': [
          {
            'mxid': 9003,
            'info': {'songname': '夜曲'},
          },
          {
            'mxid': 9004,
            'info': {'mixsongid': 0, 'songname': '七里香'},
          },
        ],
      });
      expect(backfill.items[0].mixSongId, 9003);
      expect(backfill.items[0].info!.mixSongId, 9003);
      expect(backfill.items[1].mixSongId, 9004);
      expect(backfill.items[1].info!.mixSongId, 9004);
    });
  });

  group('CloudPlayHistorySongInfo.fromJson', () {
    test('name/singer 为空时回退默认文案，author_name/singername 可作歌手', () {
      final info1 = CloudPlayHistorySongInfo.fromJson({
        'name': '   ',
        'singername': '陈奕迅',
      });
      expect(info1.name, '未知歌曲');
      expect(info1.singerText, '陈奕迅');
      expect(info1.singers.single.id, '0');
      expect(info1.singers.single.name, '陈奕迅');

      final info2 = CloudPlayHistorySongInfo.fromJson({
        'audio_name': '浮夸',
        'author_name': '',
        'singerinfo': <dynamic>[],
      });
      expect(info2.name, '浮夸');
      expect(info2.singerText, '未知歌手');

      final info3 = CloudPlayHistorySongInfo.fromJson({
        'songname': '稻香',
        'singerinfo': [
          {'singerid': 1, 'singer_name': '周杰伦'},
        ],
      });
      expect(info3.name, '稻香');
      expect(info3.singerText, '周杰伦');
    });

    test('ori_audio_name 可作歌名', () {
      final info = CloudPlayHistorySongInfo.fromJson({'ori_audio_name': '晴天'});
      expect(info.name, '晴天');
    });

    test('“歌手 - 歌名”前缀与歌手匹配时剥离前缀，不匹配/纯标题保持不变', () {
      // 无歌手信息：前缀补作歌手名，歌名取横线后的标题。
      final bare = CloudPlayHistorySongInfo.fromJson({
        'songname': '周杰伦 - 晴天',
      });
      expect(bare.name, '晴天');
      expect(bare.singerText, '周杰伦');
      expect(bare.singers, isNotEmpty);
      expect(bare.singers.single.name, '周杰伦');

      // 带 singers 列表且所有歌手都包含在前缀中（忽略大小写）→ 剥离。
      final withSingers = CloudPlayHistorySongInfo.fromJson({
        'songname': 'Jay Chou - 晴天',
        'singerinfo': [
          {'id': 1, 'name': 'jay chou'},
        ],
      });
      expect(withSingers.name, '晴天');
      expect(withSingers.singerText, 'jay chou');

      // 多个歌手都包含在前缀中 → 剥离。
      final multi = CloudPlayHistorySongInfo.fromJson({
        'songname': '周杰伦、方文山 - 夜曲',
        'singerinfo': [
          {'id': 1, 'name': '周杰伦'},
          {'id': 2, 'name': '方文山'},
        ],
      });
      expect(multi.name, '夜曲');
      expect(multi.singerText, '周杰伦、方文山');

      // 前缀与歌手不匹配 → 保留原始歌名。
      final mismatch = CloudPlayHistorySongInfo.fromJson({
        'songname': '林俊杰 - 晴天',
        'singerinfo': [
          {'id': 1, 'name': '周杰伦'},
        ],
      });
      expect(mismatch.name, '林俊杰 - 晴天');

      // 纯标题（无 “ - ”）保持不变。
      final plain = CloudPlayHistorySongInfo.fromJson({
        'songname': '晴天',
        'author_name': '周杰伦',
      });
      expect(plain.name, '晴天');
      expect(plain.singerText, '周杰伦');
      expect(plain.singers.single.name, '周杰伦');
    });

    test('封面别名优先级与 URL 归一化', () {
      final direct = CloudPlayHistorySongInfo.fromJson({
        'cover': '//c1.kgimg.com/{size}/cover.jpg',
        'pic': 'https://example.com/pic.jpg',
        'album_sizable_cover': 'https://example.com/album.jpg',
        'trans_param': {'union_cover': 'https://example.com/union.jpg'},
        'albuminfo': {'cover': 'https://example.com/info.jpg'},
      });
      expect(direct.cover, 'https://imge.kugou.com/400/cover.jpg');

      final pic = CloudPlayHistorySongInfo.fromJson({
        'cover': '',
        'pic': 'https://example.com/{SIZE}/pic.jpg',
      });
      expect(pic.cover, 'https://example.com/400/pic.jpg');

      final albumCover = CloudPlayHistorySongInfo.fromJson({
        'album_sizable_cover': 'http://example.com/{size}/album.jpg',
      });
      expect(albumCover.cover, 'https://example.com/400/album.jpg');

      final union = CloudPlayHistorySongInfo.fromJson({
        'trans_param': {'union_cover': '//c1.kgimg.com/{size}/union.jpg'},
      });
      expect(union.cover, 'https://imge.kugou.com/400/union.jpg');

      final albumInfo = CloudPlayHistorySongInfo.fromJson({
        'albuminfo': {
          'cover': 'https://example.com/{size}/info.jpg',
          'album_id': '321',
          'album_name': '专辑',
        },
      });
      expect(albumInfo.cover, 'https://example.com/400/info.jpg');
      expect(albumInfo.albumId, '321');
      expect(albumInfo.albumName, '专辑');
    });

    test('时长对齐 .NET：timelen/timelength 按毫秒，duration 按秒且 >10000 视为毫秒', () {
      // timelen/timelength 直接按毫秒，不再用 1000 阈值重解释。
      expect(
        CloudPlayHistorySongInfo.fromJson({'timelen': 269000}).durationMs,
        269000,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({'timelen': '269000'}).durationMs,
        269000,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({'timelength': 180}).durationMs,
        180,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({'timelength': 180000}).durationMs,
        180000,
      );
      // duration 为秒：<=10000 时 ×1000。
      expect(
        CloudPlayHistorySongInfo.fromJson({'duration': 240}).durationMs,
        240000,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({'duration': '240'}).durationMs,
        240000,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({'duration': 3000}).durationMs,
        3000000,
      );
      // duration >10000 时直接按毫秒。
      expect(
        CloudPlayHistorySongInfo.fromJson({'duration': 20000}).durationMs,
        20000,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({'duration': 240000}).durationMs,
        240000,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({'duration': '240000'}).durationMs,
        240000,
      );
      // 0 / 负数 / 缺失。
      expect(CloudPlayHistorySongInfo.fromJson({'duration': 0}).durationMs, 0);
      expect(
        CloudPlayHistorySongInfo.fromJson({'duration': -1}).durationMs,
        isNull,
      );
      expect(CloudPlayHistorySongInfo.fromJson({}).durationMs, isNull);
      // audio_info 兜底遵循同一套规则。
      expect(
        CloudPlayHistorySongInfo.fromJson({
          'audio_info': {'timelength_128': 269000},
        }).durationMs,
        269000,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({
          'audio_info': {'timelength': 180},
        }).durationMs,
        180,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({
          'audio_info': {'duration_128': 3000},
        }).durationMs,
        3000000,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({
          'audio_info': {'duration': 20000},
        }).durationMs,
        20000,
      );
      // audio_info 明确毫秒时长优先于根 duration 与 audio_info 秒级时长。
      expect(
        CloudPlayHistorySongInfo.fromJson({
          'duration': 240,
          'audio_info': {'timelength_128': 269000},
        }).durationMs,
        269000,
      );
      expect(
        CloudPlayHistorySongInfo.fromJson({
          'audio_info': {'duration_128': 300, 'timelength_128': 269000},
        }).durationMs,
        269000,
      );
    });

    test('audio_info 嵌套字段兜底解析，根字段优先', () {
      final nested = CloudPlayHistorySongInfo.fromJson({
        'audio_info': {
          'songname': '晴天',
          'hash_128': 'HASH_128',
          'img': '//c1.kgimg.com/{size}/audio.jpg',
          'timelength_128': 269000,
          'authors': [
            {'author_id': 'a1', 'author_name': '周杰伦'},
            {'author_id': 'a2', 'author_name': '方文山'},
          ],
          'album_id': '77',
          'album_name': '叶惠美',
          'audio_id': '555',
          'fileid': '666',
        },
      });
      expect(nested.name, '晴天');
      expect(nested.hash, 'HASH_128');
      expect(nested.cover, 'https://imge.kugou.com/400/audio.jpg');
      expect(nested.durationMs, 269000);
      expect(nested.singerText, '周杰伦、方文山');
      expect(nested.singers.map((singer) => singer.id), ['a1', 'a2']);
      expect(nested.albumId, '77');
      expect(nested.albumName, '叶惠美');
      expect(nested.audioId, '555');
      expect(nested.fileId, '666');

      // audio_info 的 name/filename、hash、author 字符串与 duration 规则。
      final nestedFallback = CloudPlayHistorySongInfo.fromJson({
        'audio_info': {
          'filename': '稻香.flac',
          'hash': 'HASH_A',
          'duration': 3000,
          'author': '周杰伦',
        },
      });
      expect(nestedFallback.name, '稻香.flac');
      expect(nestedFallback.hash, 'HASH_A');
      expect(nestedFallback.durationMs, 3000000);
      expect(nestedFallback.singerText, '周杰伦');

      // 根字段优先于 audio_info。
      final rootFirst = CloudPlayHistorySongInfo.fromJson({
        'songname': '根歌名',
        'hash': 'ROOT_HASH',
        'timelength': 180,
        'author_name': '根歌手',
        'audio_info': {
          'songname': '嵌套歌名',
          'hash_128': 'NESTED_HASH',
          'timelength_128': 269000,
          'img': 'https://example.com/nested.jpg',
          'author': '嵌套歌手',
        },
      });
      expect(rootFirst.name, '根歌名');
      expect(rootFirst.hash, 'ROOT_HASH');
      expect(rootFirst.durationMs, 180);
      expect(rootFirst.singerText, '根歌手');
      expect(rootFirst.cover, 'https://example.com/nested.jpg');

      // 记录本身只有 audio_info 时也能判定为歌曲信息。
      final page = CloudPlayHistoryPage.fromJson({
        'songs': [
          {
            'mxid': 9001,
            'audio_info': {'songname': '晴天', 'hash_128': 'HASH_128'},
          },
        ],
      });
      final info = page.items.single.info!;
      expect(info.name, '晴天');
      expect(info.hash, 'HASH_128');
    });
  });

  group('YouthPlayHistoryUploadResult.fromJson', () {
    test('兼容 camelCase', () {
      final result = YouthPlayHistoryUploadResult.fromJson({
        'accepted': true,
        'nextCursor': 'cursor-camel',
        'uploadedMixSongIds': [1, '2', 3.0],
        'failedMixSongIds': ['4', 5],
        'errorMessage': '部分失败',
      });
      expect(result.accepted, isTrue);
      expect(result.nextCursor, 'cursor-camel');
      expect(result.uploadedMixSongIds, [1, 2, 3]);
      expect(result.failedMixSongIds, [4, 5]);
      expect(result.errorMessage, '部分失败');
    });

    test('兼容 snake_case 与缺失字段', () {
      final result = YouthPlayHistoryUploadResult.fromJson({
        'accepted': 'false',
        'next_cursor': 'cursor-snake',
        'uploaded_mix_song_ids': ['11', 12],
        'failed_mix_song_ids': [13],
        'error_message': '上传被拒绝',
      });
      expect(result.accepted, isFalse);
      expect(result.nextCursor, 'cursor-snake');
      expect(result.uploadedMixSongIds, [11, 12]);
      expect(result.failedMixSongIds, [13]);
      expect(result.errorMessage, '上传被拒绝');

      final empty = YouthPlayHistoryUploadResult.fromJson({});
      expect(empty.accepted, isFalse);
      expect(empty.nextCursor, isNull);
      expect(empty.uploadedMixSongIds, isEmpty);
      expect(empty.failedMixSongIds, isEmpty);
      expect(empty.errorMessage, isNull);
    });

    test('accepted 支持数字/字符串并可从信封状态推断', () {
      expect(
        YouthPlayHistoryUploadResult.fromJson({'accepted': 1}).accepted,
        isTrue,
      );
      expect(
        YouthPlayHistoryUploadResult.fromJson({'accepted': 'true'}).accepted,
        isTrue,
      );
      expect(
        YouthPlayHistoryUploadResult.fromJson({
          'status': 1,
          'error_code': 0,
          'uploaded_mix_song_ids': [1],
        }).accepted,
        isTrue,
      );
      expect(
        YouthPlayHistoryUploadResult.fromJson({
          'status': 0,
          'error_code': 30001,
          'error': '失败',
        }).accepted,
        isFalse,
      );
      // .NET 错误码别名 err_code：即使 status=1 且带 uploaded 结果也判失败。
      expect(
        YouthPlayHistoryUploadResult.fromJson({
          'status': 1,
          'err_code': 50002,
          'uploaded_mix_song_ids': [1],
        }).accepted,
        isFalse,
      );
      expect(
        YouthPlayHistoryUploadResult.fromJson({
          'status': 1,
          'err_code': 0,
          'error_code': 50002,
          'uploaded_mix_song_ids': [1],
        }).accepted,
        isTrue,
        reason: 'err_code 优先于 error_code',
      );
    });
  });

  group('CsccListenReportResult.fromJson', () {
    test('兼容 camelCase', () {
      final result = CsccListenReportResult.fromJson({
        'accepted': true,
        'stage': 'post',
        'status': 200,
        'errorCode': 0,
        'message': 'ok',
      });
      expect(result.accepted, isTrue);
      expect(result.stage, 'post');
      expect(result.status, 200);
      expect(result.errorCode, 0);
      expect(result.message, 'ok');
    });

    test('兼容 snake_case 与字符串数字', () {
      final result = CsccListenReportResult.fromJson({
        'accepted': 0,
        'stage': 'gen',
        'status': '500',
        'error_code': '50001',
        'message': '握手失败',
      });
      expect(result.accepted, isFalse);
      expect(result.stage, 'gen');
      expect(result.status, 500);
      expect(result.errorCode, 50001);
      expect(result.message, '握手失败');
    });

    test('缺失 accepted 时按信封状态推断，缺失其他字段使用默认值', () {
      expect(
        CsccListenReportResult.fromJson({
          'status': 200,
          'error_code': 0,
        }).accepted,
        isTrue,
      );
      expect(
        CsccListenReportResult.fromJson({'status': 1, 'errcode': 0}).accepted,
        isTrue,
      );
      expect(
        CsccListenReportResult.fromJson({
          'status': 200,
          'error_code': 1001,
        }).accepted,
        isFalse,
      );
      expect(
        CsccListenReportResult.fromJson({
          'status': 1,
          'err_code': 50002,
        }).accepted,
        isFalse,
      );
      expect(
        CsccListenReportResult.fromJson({
          'status': 1,
          'err_code': 0,
          'error_code': 50002,
        }).accepted,
        isTrue,
        reason: 'err_code 优先于 error_code',
      );
      final empty = CsccListenReportResult.fromJson({});
      expect(empty.accepted, isFalse);
      expect(empty.stage, isNull);
      expect(empty.status, isNull);
      expect(empty.errorCode, isNull);
      expect(empty.message, isNull);
    });
  });
}
