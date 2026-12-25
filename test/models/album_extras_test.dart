import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/album_extras.dart';

void main() {
  group('parseAlbumInfoResponse', () {
    test('解析 /album data 包裹的完整专辑字段', () {
      final result = parseAlbumInfoResponse({
        'status': 1,
        'error_code': 0,
        'data': {
          'album_id': '123456',
          'album_name': '范特西',
          'author_name': '周杰伦',
          'author_id': '3520',
          'sizable_cover': 'https://x/cover_{size}.jpg',
          'publish_date': '2001-09-14',
          'language': '国语',
          'company': '阿尔发音乐',
          'intro': '第一行<br/>第二行<b>重点</b>',
          'song_count': '10',
          'heat': 987654,
        },
      });
      expect(result.failed, isFalse);
      final info = result.info;
      expect(info, isNotNull);
      expect(info!.id, '123456');
      expect(info.name, '范特西');
      expect(info.artistName, '周杰伦');
      expect(info.artistId, '3520');
      expect(info.coverUrl, 'https://x/cover_480.jpg');
      expect(info.publishDate, '2001-09-14');
      expect(info.language, '国语');
      expect(info.company, '阿尔发音乐');
      expect(info.intro, '第一行\n第二行重点');
      expect(info.songCount, 10);
      expect(info.heat, 987654);
      expect(info.hasInfo, isTrue);
    });

    test('兼容多层 data / album_info 包裹、camelCase 与 authors 兜底', () {
      final result = parseAlbumInfoResponse({
        'status': 200,
        'errCode': '0',
        'data': {
          'data': {
            'album_info': {
              'albumId': 7788,
              'albumName': 'JAY',
              'sizableCover': 'https://x/jay_{size}.png',
              'publishDate': '2000-11-07',
              'languageName': '国语',
              'publishCompany': '杰威尔',
              'authors': [
                {'author_id': 3520, 'author_name': '周杰伦'},
                {'author_id': 9001, 'author_name': '方文山'},
              ],
              'songList': [
                {
                  'base': {
                    'audio_name': '可爱女人',
                    'author_name': '周杰伦',
                    'album_id': '7788',
                    'album_audio_id': '10001',
                  },
                  'audio_info': {'hash': 'hash_keai', 'duration': 239000},
                  'album_info': {
                    'album_name': 'JAY',
                    'sizable_cover': 'https://x/jay.jpg',
                  },
                },
                {
                  'hash': 'hash_flat',
                  'songname': '周杰伦 - 完美主义',
                  'singername': '周杰伦',
                  'time_length': 254,
                },
                {'hash': '', 'audio_name': '无 hash 下架曲'},
              ],
            },
          },
        },
      });
      expect(result.failed, isFalse);
      final info = result.info!;
      expect(info.id, '7788');
      expect(info.name, 'JAY');
      expect(info.artistName, '周杰伦 / 方文山');
      expect(info.artistId, '3520');
      expect(info.coverUrl, 'https://x/jay_480.png');
      expect(info.publishDate, '2000-11-07');
      expect(info.language, '国语');
      expect(info.company, '杰威尔');
      expect(info.songs.length, 3, reason: '无 hash 的下架曲也保留在原始顺序中');
      expect(info.songs[0].hash, 'hash_keai');
      expect(info.songs[0].title, '可爱女人');
      expect(info.songs[0].artist, '周杰伦');
      expect(info.songs[0].albumAudioId, '10001');
      expect(info.songs[1].hash, 'hash_flat');
      expect(info.songs[1].title, '完美主义');
      expect(info.songs[2].hash, isEmpty);
      expect(info.songs[2].title, '无 hash 下架曲');
    });

    test('authors 列表在缺 author_name 时拼接为歌手名', () {
      final result = parseAlbumInfoResponse({
        'album_id': '1',
        'album_name': '合辑',
        'authors': [
          {'author_id': '11', 'author_name': 'A'},
          {'author_id': '22', 'author_name': 'B'},
        ],
      });
      expect(result.info!.artistName, 'A / B');
      expect(result.info!.artistId, '11');
    });

    test('部分字段缺失时降级为空而不抛异常', () {
      final result = parseAlbumInfoResponse({
        'status': 1,
        'data': {'album_name': '仅有名字'},
      });
      expect(result.failed, isFalse);
      final info = result.info;
      expect(info, isNotNull);
      expect(info!.name, '仅有名字');
      expect(info.coverUrl, isNull);
      expect(info.artistName, '');
      expect(info.publishDate, isNull);
      expect(info.language, isNull);
      expect(info.company, isNull);
      expect(info.intro, isNull);
      expect(info.songCount, isNull);
      expect(info.songs, isEmpty);
      expect(info.hasInfo, isTrue);
    });

    test('data 直接是列表（含 MusicApi 列表包裹后的 data 形状）时取第一条专辑', () {
      final result = parseAlbumInfoResponse({
        'status': 1,
        'data': [
          {'album_id': '1', 'album_name': '第一张'},
          {'album_id': '2', 'album_name': '第二张'},
        ],
      });
      expect(result.info!.name, '第一张');

      // 真实通道：Rust 解包后 data 列表变裸 List，MusicApi._asRawMap 重新包成
      // {'data': [...]}。
      final wrapped = parseAlbumInfoResponse({
        'data': [
          {'album_id': '3', 'album_name': '解包后专辑'},
        ],
      });
      expect(wrapped.failed, isFalse);
      expect(wrapped.info!.name, '解包后专辑');
    });

    test('失败信封与空数据区分', () {
      for (final envelope in [
        {'status': 0, 'err_code': 40001, 'error': '专辑不存在'},
        {'status': 500, 'errcode': 500, 'msg': '上游失败'},
        {'errorCode': 9, 'message': '参数错误'},
      ]) {
        final result = parseAlbumInfoResponse(envelope);
        expect(result.failed, isTrue, reason: envelope.toString());
        expect(result.info, isNull);
        expect(result.message, isNotNull);
      }
      final empty = parseAlbumInfoResponse({
        'status': 1,
        'error_code': 0,
        'data': {},
      });
      expect(empty.failed, isFalse);
      expect(empty.info, isNull);
      expect(parseAlbumInfoResponse(null).info, isNull);
    });

    test('mergeFallback 只补全缺失字段', () {
      const info = AlbumDetailInfo(id: '1', name: '');
      final merged = info.mergeFallback(
        id: '9',
        name: '入口标题',
        coverUrl: 'https://x/a.jpg',
        artistName: '入口歌手',
      );
      expect(merged.id, '1');
      expect(merged.name, '入口标题');
      expect(merged.coverUrl, 'https://x/a.jpg');
      expect(merged.artistName, '入口歌手');
    });
  });

  group('parseAlbumShopResponse / formatAlbumPrice', () {
    test('解析 album_list 真实字段（media_id 作为专辑 ID）', () {
      final result = parseAlbumShopResponse({
        'status': 1,
        'error_code': 0,
        'data': {
          'album_list': [
            {
              'album_name': '新碟一',
              'singer_name': '歌手A',
              'media_id': 88001,
              'topic_id': 66,
              'pic': 'https://x/88001_{size}.jpg',
              'price': 1200,
              'buy_num': 321,
            },
            {
              'album_name': '新碟二',
              'singer_name': '歌手B',
              'album_id': '88002',
              'cover': 'https://x/88002.jpg',
              'price': 1250,
            },
          ],
        },
      });
      expect(result.failed, isFalse);
      expect(result.items.length, 2);
      final first = result.items[0];
      expect(first.albumId, '88001');
      expect(first.name, '新碟一');
      expect(first.artistName, '歌手A');
      expect(first.topicId, 66);
      expect(first.coverUrl, 'https://x/88001_480.jpg');
      expect(first.price, 1200);
      expect(first.priceText, '¥12');
      expect(first.buyNum, 321);
      expect(first.canOpen, isTrue);
      final second = result.items[1];
      expect(second.albumId, '88002');
      expect(second.priceText, '¥12.50');
    });

    test('兼容 classify 分组嵌套 album_list 并跨组去重', () {
      final result = parseAlbumShopResponse({
        'status': 1,
        'data': {
          'classify': [
            {
              'classify_name': '华语',
              'album_list': [
                {'album_name': 'A', 'singer_name': 'S1', 'media_id': 1, 'pic': 'https://x/1.jpg'},
                {'album_name': 'B', 'singer_name': 'S2', 'media_id': 2, 'pic': 'https://x/2.jpg'},
              ],
            },
            {
              'classify_name': '欧美',
              'album_list': [
                {'album_name': 'B', 'singer_name': 'S2', 'media_id': 2, 'pic': 'https://x/2.jpg'},
                {'album_name': 'C', 'singer_name': 'S3', 'media_id': 3, 'pic': 'https://x/3.jpg'},
              ],
            },
          ],
        },
      });
      expect(result.failed, isFalse);
      expect(result.items.map((e) => e.albumId).toList(), ['1', '2', '3']);
    });

    test('data 直接是专辑列表也能解析', () {
      final result = parseAlbumShopResponse({
        'status': 1,
        'data': [
          {'album_name': 'D1', 'singer_name': 'S', 'media_id': 10, 'pic': 'https://x/10.jpg'},
          {'album_name': 'D2', 'singer_name': 'S', 'media_id': 11, 'pic': 'https://x/11.jpg'},
        ],
      });
      expect(result.items.length, 2);
      expect(result.items.first.name, 'D1');
    });

    test('camelCase 字段与缺 id 条目降级为不可进入', () {
      final result = parseAlbumShopResponse({
        'albumList': [
          {
            'albumName': 'Camel',
            'singerName': 'S',
            'mediaId': '20',
            'pic': 'https://x/20.jpg',
            'price': '9.90',
          },
          {
            'albumName': '无 ID 专辑',
            'singerName': 'S',
            'pic': 'https://x/none.jpg',
          },
        ],
      });
      expect(result.items.length, 2);
      expect(result.items[0].albumId, '20');
      expect(result.items[0].priceText, '¥9.90');
      expect(result.items[1].albumId, '');
      expect(result.items[1].canOpen, isFalse);
      expect(result.items[1].name, '无 ID 专辑');
    });

    test('失败信封与空列表区分', () {
      final failed = parseAlbumShopResponse({
        'status': 0,
        'err_code': 40003,
        'error': '唱片店维护中',
      });
      expect(failed.failed, isTrue);
      expect(failed.items, isEmpty);
      expect(failed.message, '唱片店维护中');

      final empty = parseAlbumShopResponse({
        'status': 1,
        'error_code': 0,
        'data': {'album_list': []},
      });
      expect(empty.failed, isFalse);
      expect(empty.items, isEmpty);
      expect(parseAlbumShopResponse(null).items, isEmpty);
    });

    test('formatAlbumPrice 整数与小数展示', () {
      expect(formatAlbumPrice(null), '');
      expect(formatAlbumPrice(0), '¥0');
      expect(formatAlbumPrice(1200), '¥12');
      expect(formatAlbumPrice(1250), '¥12.50');
      expect(formatAlbumPrice(1), '¥0.01');
    });
  });
}
