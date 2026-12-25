import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/artist_extras.dart';

void main() {
  group('isArtistExtrasEnvelopeSuccess', () {
    test('status 1/200 或缺省且错误码为 0/缺省时成功', () {
      expect(isArtistExtrasEnvelopeSuccess(const {}), isTrue);
      expect(isArtistExtrasEnvelopeSuccess(const {'status': 1}), isTrue);
      expect(
        isArtistExtrasEnvelopeSuccess(const {
          'status': '200',
          'error_code': '0',
        }),
        isTrue,
      );
      expect(isArtistExtrasEnvelopeSuccess(const {'status': 0}), isFalse);
      expect(
        isArtistExtrasEnvelopeSuccess(const {'status': 1, 'errcode': 50002}),
        isFalse,
      );
      expect(
        isArtistExtrasEnvelopeSuccess(const {'status': 1, 'errCode': '1'}),
        isFalse,
      );
    });
  });

  group('parseArtistExtendImages', () {
    test('解析真实 /artist/extend data[].imgs[].file 结构（含解包后 data 列表形态）', () {
      final raw = {
        'data': [
          {
            'base': {
              'author_id': 3520,
              'author_name': '周杰伦',
              'avatar': 'http://img/avatar/{size}.jpg',
            },
            'imgs': [
              {
                'id': 551578,
                'file': 'http://imge.kugou.com/v2/mobile_portrait/a.jpg',
                'hash': 'a',
                'publish_time': '2015-01-01',
                'source': 0,
                'type': 4,
              },
              {
                'id': 4999620,
                'file': 'http://imge.kugou.com/v2/mobile_portrait/b.jpg',
                'hash': 'b',
                'publish_time': '2012-01-01',
                'source': 0,
                'type': 4,
              },
              {
                'id': 4999621,
                'file': 'http://imge.kugou.com/v2/mobile_portrait/a.jpg',
              },
            ],
          },
        ],
      };
      final images = parseArtistExtendImages(raw);
      expect(images, hasLength(2));
      expect(images[0].url, 'http://imge.kugou.com/v2/mobile_portrait/a.jpg');
      expect(images[0].id, '551578');
      expect(images[0].publishTime, '2015-01-01');
      expect(images[1].caption, '2012-01-01');
    });

    test('兼容未解包信封与多候选字段/大小写/占位符', () {
      final raw = {
        'status': 1,
        'error_code': 0,
        'data': [
          {
            'imgUrl': '//cdn.example.com/pic/{size}.jpg',
            'title': '舞台照',
            'type': '3',
          },
          {'sizable_image': 'https://cdn.example.com/b.jpg'},
          {'image': 'not-a-url'},
        ],
      };
      final images = parseArtistExtendImages(raw);
      expect(images, hasLength(2));
      expect(images[0].url, 'https://cdn.example.com/pic/480.jpg');
      expect(images[0].title, '舞台照');
      expect(images[0].type, 3);
      expect(images[1].url, 'https://cdn.example.com/b.jpg');
    });

    test('失败信封与空数据返回空列表', () {
      expect(
        parseArtistExtendImages(const {
          'status': 0,
          'error_code': 40001,
          'data': [
            {'file': 'http://x/a.jpg'},
          ],
        }),
        isEmpty,
      );
      expect(parseArtistExtendImages(const {'status': 1, 'data': []}), isEmpty);
      expect(parseArtistExtendImages(const {}), isEmpty);
    });
  });

  group('parseArtistFollowNewsongs', () {
    test('解析专辑分组、嵌套歌曲映射为 Song、游标与满页 hasMore', () {
      final raw = {
        'status': 1,
        'error_code': 0,
        'data': {
          'last_album_id': '9001',
          'info': [
            {
              'album_id': '123',
              'album_name': '最伟大的作品',
              'author_name': '周杰伦',
              'sizable_cover': 'http://img/cover/{size}.jpg',
              'publish_time': '2022-07-15',
              'song_count': 2,
              'songs': [
                {
                  'mixsongid': 1,
                  'songname': '最伟大的作品',
                  'hash': 'h1',
                  'Duration': 264,
                  'singername': '周杰伦',
                },
                {
                  'mixsongid': 2,
                  'song_name': '还在流浪',
                  'FileHash': 'h2',
                  'timelength': 220000,
                },
                {'mixsongid': 3, 'songname': '无版权占位', 'hash': ''},
              ],
            },
            {
              'album_id': '124',
              'album_name': '第二张',
              'author_name': '林俊杰',
              'songs': [
                {
                  'MixSongID': '4',
                  'OriSongName': '新歌',
                  'FileHash': 'h4',
                  'SingerName': '林俊杰',
                },
              ],
            },
          ],
        },
      };
      final page = parseArtistFollowNewsongs(
        raw,
        requestedLastAlbumId: 0,
        pageSize: 2,
      );
      expect(page, isNotNull);
      expect(page!.lastAlbumId, 9001);
      expect(page.hasMore, isTrue);
      expect(page.groups, hasLength(2));
      final first = page.groups.first;
      expect(first.albumId, '123');
      expect(first.albumName, '最伟大的作品');
      expect(first.coverUrl, 'http://img/cover/480.jpg');
      expect(first.songs.map((s) => s.hash), ['h1', 'h2']);
      expect(first.songs[0].title, '最伟大的作品');
      expect(first.songs[0].duration, const Duration(seconds: 264));
      expect(first.songNames, containsAll(['最伟大的作品', '还在流浪', '无版权占位']));
      expect(first.songCount, 2);
      expect(page.groups[1].songs.single.title, '新歌');
      expect(page.groups[1].songs.single.artist, '林俊杰');
    });

    test('已解包 Map 与 data 数组形态都能解析，游标回退末条 album_id', () {
      final unwrapped = {
        'info': [
          {
            'albumId': '55',
            'albumName': '未包装',
            'songs': [
              {'hash': 'hx', 'songname': '歌', 'singer': 'A'},
            ],
          },
        ],
      };
      final a = parseArtistFollowNewsongs(unwrapped, pageSize: 30);
      expect(a, isNotNull);
      expect(a!.groups.single.albumName, '未包装');
      expect(a.lastAlbumId, 55);
      expect(a.hasMore, isFalse);

      final wrappedList = {
        'data': [
          {
            'album_id': '77',
            'album_name': '数组形态',
            'songs': [
              {'hash': 'h7', 'songname': '七', 'singer': 'B'},
            ],
          },
        ],
      };
      final b = parseArtistFollowNewsongs(
        wrappedList,
        requestedLastAlbumId: 0,
        pageSize: 1,
      );
      expect(b, isNotNull);
      expect(b!.groups.single.albumName, '数组形态');
      expect(b.lastAlbumId, 77);
      expect(b.hasMore, isTrue);
    });

    test('平铺的同专辑歌曲合并为一个分组', () {
      final raw = {
        'info': [
          {
            'album_id': '88',
            'album_name': '专辑A',
            'hash': 'x1',
            'songname': '歌1',
            'singername': 'S',
          },
          {
            'album_id': '88',
            'album_name': '专辑A',
            'hash': 'x2',
            'songname': '歌2',
            'singername': 'S',
          },
        ],
      };
      final page = parseArtistFollowNewsongs(raw, pageSize: 30);
      expect(page!.groups, hasLength(1));
      expect(page.groups.single.songs.map((s) => s.hash), ['x1', 'x2']);
      expect(page.groups.single.songNames, ['歌1', '歌2']);
    });

    test('失败信封返回 null，空成功数据返回空页', () {
      expect(
        parseArtistFollowNewsongs(const {
          'status': 0,
          'err_code': 500,
          'info': [
            {'album_id': '1'},
          ],
        }),
        isNull,
      );
      final empty = parseArtistFollowNewsongs(const {'status': 1, 'info': []});
      expect(empty, isNotNull);
      expect(empty!.groups, isEmpty);
      expect(empty.hasMore, isFalse);
    });
  });

  group('parseArtistVideos', () {
    test('解析分页结果、字段别名与 hasMore（total/page_total/has_next）', () {
      final page1 = {
        'status': 1,
        'total': 3,
        'data': {
          'info': [
            {
              'video_id': 'v1',
              'video_name': '晴天 MV',
              'video_hash': 'h1',
              'sizable_cover': 'http://img/v1/{size}.jpg',
              'duration': 269,
              'author_name': '周杰伦',
              'play_count': '12000',
              'publish_time': '2003-07-31',
              'tag_name': '官方',
            },
            {
              'videoId': 'v2',
              'videoName': '现场版',
              'hash': 'h2',
              'cover': 'http://img/v2.jpg',
              'timelength': 185000,
              'authorName': '周杰伦',
              'hot': 500,
            },
            {'hash': 'h3', 'name': '无 id 也可打开'},
          ],
        },
      };
      final parsed = parseArtistVideos(page1, page: 1, pageSize: 2);
      expect(parsed, isNotNull);
      expect(parsed!.videos, hasLength(3));
      expect(parsed.hasMore, isTrue);
      expect(parsed.videos[0].id, 'v1');
      expect(parsed.videos[0].title, '晴天 MV');
      expect(parsed.videos[0].coverUrl, 'http://img/v1/480.jpg');
      expect(
        parsed.videos[0].duration,
        const Duration(minutes: 4, seconds: 29),
      );
      expect(parsed.videos[0].playCount, 12000);
      expect(parsed.videos[0].tag, '官方');
      expect(parsed.videos[1].duration, const Duration(seconds: 185));
      expect(parsed.videos[2].id, '');
      expect(parsed.videos[2].canOpen, isTrue);

      final page2 = parseArtistVideos(
        {
          'status': 1,
          'total': '3',
          'info': [
            {'video_id': 'v3'},
          ],
        },
        page: 2,
        pageSize: 2,
      );
      expect(page2!.hasMore, isFalse);

      final explicit = parseArtistVideos({
        'info': [
          {'video_id': 'x'},
        ],
        'has_next': 0,
      }, pageSize: 1);
      expect(explicit!.hasMore, isFalse);

      final pageTotal = parseArtistVideos({
        'info': [
          {'video_id': 'x'},
        ],
        'page_total': '3',
      }, page: 2);
      expect(pageTotal!.hasMore, isTrue);
    });

    test('支持 data 裸数组包装与失败信封/空结果', () {
      final wrapped = parseArtistVideos(
        {
          'data': [
            {'video_id': 'v9', 'video_name': '数组视频', 'hash': 'h9'},
          ],
        },
        page: 1,
        pageSize: 30,
      );
      expect(wrapped!.videos.single.title, '数组视频');
      expect(
        parseArtistVideos(const {
          'status': 0,
          'error': '上游失败',
          'info': [
            {'video_id': 'v'},
          ],
        }),
        isNull,
      );
      final empty = parseArtistVideos(const {'status': 1, 'info': []});
      expect(empty!.videos, isEmpty);
      expect(empty.hasMore, isFalse);
    });
  });

  group('parseArtistHonours', () {
    test('解析 data.info / 分组结构 / 多候选字段与分页', () {
      final raw = {
        'status': 1,
        'error_code': 0,
        'data': {
          'total': '3',
          'info': [
            {
              'honour_id': 'h1',
              'honour_name': '金曲奖最佳国语男歌手',
              'honour_desc': '第19届金曲奖',
              'year': '2008',
              'description': '获奖记录',
              'icon': 'http://img/h1/{size}.jpg',
            },
            {
              'id': 'h2',
              'name': '全球华语榜中榜',
              'subtitle': '最受欢迎男歌手',
              'award_time': 1262304000,
            },
          ],
        },
      };
      final page = parseArtistHonours(raw, page: 1, pageSize: 2);
      expect(page, isNotNull);
      expect(page!.items, hasLength(2));
      expect(page.hasMore, isTrue);
      expect(page.items[0].title, '金曲奖最佳国语男歌手');
      expect(page.items[0].subtitle, '第19届金曲奖');
      expect(page.items[0].date, '2008');
      expect(page.items[0].iconUrl, 'http://img/h1/480.jpg');
      expect(page.items[1].title, '全球华语榜中榜');
      expect(page.items[1].subtitle, '最受欢迎男歌手');
      expect(page.items[1].date, isNotNull);
      expect(page.items[1].date, contains('2010'));

      final grouped = {
        'data': [
          {
            'year': '2020',
            'list': [
              {'title': '年度最佳专辑', 'desc': '专辑奖'},
              '年度最受欢迎歌手',
            ],
          },
        ],
      };
      final groupedPage = parseArtistHonours(grouped, pageSize: 30);
      expect(groupedPage!.items.map((item) => item.title), [
        '年度最佳专辑',
        '年度最受欢迎歌手',
      ]);
      expect(groupedPage.hasMore, isFalse);
    });

    test('失败信封返回 null，空列表返回空页', () {
      expect(
        parseArtistHonours(const {
          'status': 0,
          'err_code': 1,
          'info': [
            {'title': 'x'},
          ],
        }),
        isNull,
      );
      final empty = parseArtistHonours(const {'status': 1, 'info': []});
      expect(empty!.items, isEmpty);
      expect(empty.hasMore, isFalse);
    });
  });

  group('parseArtistLists', () {
    test('解析已解包 ocean/v6/singer/list 形态：歌手条目、筛选项与 hasMore', () {
      final raw = {
        'info': [
          {
            'singerid': 3520,
            'singername': '周杰伦',
            'sizable_avatar': 'http://img/avatar/{size}.jpg',
            'song_count': '100',
            'fans': '100000',
            'sex': 1,
            'type': 2,
            'area': '中国',
          },
          {
            'author_id': '42',
            'author_name': '林俊杰',
            'avatar': 'http://img/jj.jpg',
            'song_num': 80,
            'music_count': 80,
          },
          {'singerid': 3520, 'singername': '周杰伦重复'},
          {'singerid': '', 'singername': ''},
        ],
        'total': '60',
        'type': [
          {'id': 0, 'name': '全部'},
          {'id': 2, 'name': '华语'},
        ],
        'sextype': [
          {'id': 0, 'name': '全部'},
          {'id': 1, 'name': '男'},
          {'id': 2, 'name': '女'},
        ],
      };
      final result = parseArtistLists(raw, requestedHotSize: 30);
      expect(result, isNotNull);
      expect(result!.artists, hasLength(2));
      expect(result.hasMore, isTrue);
      expect(result.total, 60);
      expect(result.artists[0].id, '3520');
      expect(result.artists[0].name, '周杰伦');
      expect(result.artists[0].avatarUrl, 'http://img/avatar/480.jpg');
      expect(result.artists[0].songCount, 100);
      expect(result.artists[0].fansCount, 100000);
      expect(result.artists[0].area, '中国');
      expect(result.artists[1].id, '42');
      expect(result.artists[1].name, '林俊杰');
      expect(result.typeOptions.map((o) => o.label), ['全部', '华语']);
      expect(result.sexOptions.map((o) => o.label), ['全部', '男', '女']);
    });

    test('支持 data 裸数组包装、无总数时的满页判定与失败信封', () {
      final wrapped = parseArtistLists({
        'data': [
          {'singerid': '1', 'singername': 'A'},
          {'singerid': '2', 'singername': 'B'},
        ],
      }, requestedHotSize: 2);
      expect(wrapped!.artists, hasLength(2));
      expect(wrapped.hasMore, isTrue);
      expect(wrapped.typeOptions, isEmpty);

      final empty = parseArtistLists(const {'data': []});
      expect(empty!.artists, isEmpty);
      expect(empty.hasMore, isFalse);

      expect(
        parseArtistLists(const {
          'status': 0,
          'error_code': 500,
          'info': [
            {'singerid': 1},
          ],
        }),
        isNull,
      );
    });
  });
}
