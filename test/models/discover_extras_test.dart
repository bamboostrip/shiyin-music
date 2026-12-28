import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/discover_extras.dart';

Map<String, dynamic> _song({
  String songname = '歌曲A',
  String author = '歌手A',
  String hash = 'HASH_A',
  String albumAudioId = '8001',
  String cover = 'http://img.kugou.com/{size}/a.jpg',
}) {
  return {
    'songname': songname,
    'author_name': author,
    'hash': hash,
    'mixsongid': '9001',
    'album_audio_id': albumAudioId,
    'sizable_cover': cover,
    'time_length': 259.16,
  };
}

void main() {
  group('失败信封判定', () {
    test('status / err_code 组合', () {
      expect(isDiscoverFailureEnvelope({'status': 1}), isFalse);
      expect(isDiscoverFailureEnvelope({'status': 200, 'err_code': 0}), isFalse);
      expect(isDiscoverFailureEnvelope({'data': []}), isFalse);
      expect(isDiscoverFailureEnvelope({'status': 0, 'error': '失败'}), isTrue);
      expect(
        isDiscoverFailureEnvelope({
          'status': 1,
          'err_code': 1001,
          'error': '参数错误',
        }),
        isTrue,
      );
      expect(isDiscoverFailureEnvelope({'errcode': '5'}), isTrue);
      expect(isDiscoverFailureEnvelope({'error_code': 7}), isTrue);
      expect(isDiscoverFailureEnvelope({'errorCode': 8}), isTrue);
      expect(isDiscoverFailureEnvelope({'errCode': '0'}), isFalse);
    });

    test('错误信息提取', () {
      expect(
        discoverErrorMessage({
          'status': 1,
          'err_code': 1001,
          'error': '参数错误',
        }),
        '参数错误',
      );
      expect(
        discoverErrorMessage({'status': 0, 'err_code': 1001}),
        '1001',
      );
      expect(discoverErrorMessage({'status': 500}), '500');
    });
  });

  group('parseDiscoverCards', () {
    test('兼容 {data: [...]} 裸数组包装与 Map 形态', () {
      final bare = parseDiscoverCards({
        'data': [
          {
            'banner_id': 'b1',
            'banner_title': '夏日歌单',
            'banner_img': 'https://img.test/{size}/b1.jpg',
          },
          {
            'id': 'b2',
            'extra': {
              'title': '夜间电台',
              'image': 'https://img.test/b2.jpg',
            },
          },
        ],
      });
      expect(bare.failed, isFalse);
      final cards = bare.data!;
      expect(cards, hasLength(2));
      expect(cards[0].id, 'b1');
      expect(cards[0].title, '夏日歌单');
      expect(cards[0].coverUrl, 'https://img.test/480/b1.jpg');
      expect(cards[1].id, 'b2');
      expect(cards[1].title, '夜间电台');
      expect(cards[1].coverUrl, 'https://img.test/b2.jpg');
    });

    test('Map 包裹 data.banners，并解析内嵌歌曲与副标题', () {
      final wrapped = parseDiscoverCards({
        'status': 1,
        'error_code': 0,
        'data': {
          'banners': [
            {
              'image': 'https://img.test/x.jpg',
              'title': '横幅',
              'sub_title': '副标题',
              'song_list': [
                _song(songname: '横幅歌曲', hash: 'HASH_BANNER'),
              ],
            },
          ],
        },
      });
      expect(wrapped.failed, isFalse);
      final card = wrapped.data!.single;
      expect(card.title, '横幅');
      expect(card.subtitle, '副标题');
      expect(card.songs.single.title, '横幅歌曲');
      expect(card.songs.single.hash, 'HASH_BANNER');
      expect(card.songs.single.albumAudioId, '8001');
    });

    test('失败信封返回 failed 而非空数据', () {
      final failed = parseDiscoverCards({
        'status': 0,
        'err_code': 1002,
        'error': '上游繁忙',
      });
      expect(failed.failed, isTrue);
      expect(failed.error, '上游繁忙');
      expect(failed.data, isNull);
    });

    test('空数据 / 异常形态安全返回空列表', () {
      expect(parseDiscoverCards({}).data, isEmpty);
      expect(parseDiscoverCards({'status': 1, 'data': {}}).data, isEmpty);
      final weird = parseDiscoverCards({
        'data': [
          {'songname': '歌曲', 'author_name': '歌手', 'hash': 'H'},
        ],
      });
      expect(weird.failed, isFalse);
      expect(weird.data, isEmpty);
    });
  });

  group('parseDiscoverSongGroups', () {
    test('{data: [...]} 扁平歌曲数组 + 字段别名 + 嵌套结构', () {
      final result = parseDiscoverSongGroups(
        {
          'data': [
            _song(songname: '歌曲A', author: '歌手A', hash: 'HASH_A'),
            {
              'audio_name': '别名歌',
              'singername': '别名歌手',
              'FileHash': 'HASH_FILE',
              'mixsongid': '9002',
              'sizable_cover': 'https://img.test/{size}/b.jpg',
              'timelen': 180000,
            },
            {
              'base': {
                'audio_name': '嵌套歌',
                'author_name': '嵌套歌手',
                'album_audio_id': '7700',
                'album_id': '6600',
              },
              'audio_info': {'hash_320': 'HASH_NESTED', 'duration': 200000},
              'album_info': {
                'album_name': '嵌套专辑',
                'sizable_cover': 'https://img.test/{size}/nested.jpg',
              },
            },
          ],
        },
        fallbackTitle: 'AI 推荐',
      );
      expect(result.failed, isFalse);
      final group = result.data!.single;
      expect(group.title, 'AI 推荐');
      expect(group.songs, hasLength(3));

      final first = group.songs[0];
      expect(first.title, '歌曲A');
      expect(first.artist, '歌手A');
      expect(first.hash, 'HASH_A');
      expect(first.albumAudioId, '8001');
      expect(first.coverUrl, 'http://img.kugou.com/480/a.jpg');
      expect(first.duration, const Duration(milliseconds: 259160));

      final second = group.songs[1];
      expect(second.title, '别名歌');
      expect(second.artist, '别名歌手');
      expect(second.hash, 'HASH_FILE');
      expect(second.albumAudioId, '9002');
      expect(second.coverUrl, 'https://img.test/480/b.jpg');
      expect(second.duration, const Duration(milliseconds: 180000));

      final third = group.songs[2];
      expect(third.title, '嵌套歌');
      expect(third.artist, '嵌套歌手');
      expect(third.hash, 'HASH_NESTED');
      expect(third.albumAudioId, '7700');
      expect(third.albumId, '6600');
      expect(third.albumName, '嵌套专辑');
      expect(third.coverUrl, 'https://img.test/480/nested.jpg');
      expect(third.duration, const Duration(milliseconds: 200000));
    });

    test('模块分组：Map 形态 modules / 嵌套 data.song_list 继承模块标题', () {
      final result = parseDiscoverSongGroups(
        {
          'status': 1,
          'error_code': 0,
          'data': {
            'modules': [
              {
                'module_name': '热门推荐',
                'songs': [
                  _song(songname: '热歌1', hash: 'H1'),
                  _song(songname: '热歌2', hash: 'H2'),
                ],
              },
              {
                'module_name': '新歌速递',
                'data': {
                  'song_list': [_song(songname: '新歌1', hash: 'H3')],
                },
              },
            ],
          },
        },
        fallbackTitle: '悦库推荐',
      );
      expect(result.failed, isFalse);
      expect(result.data, hasLength(2));
      expect(result.data![0].title, '热门推荐');
      expect(result.data![0].songs.map((s) => s.hash), ['H1', 'H2']);
      expect(result.data![1].title, '新歌速递');
      expect(result.data![1].songs.single.title, '新歌1');
    });

    test('好友 / 历史类分组：list 下按用户字段分组', () {
      final result = parseDiscoverSongGroups({
        'data': {
          'list': [
            {
              'user_name': '小明',
              'song_list': [_song(songname: '小明的歌', hash: 'HM1')],
            },
            {
              'nickname': '小红',
              'songs': [_song(songname: '小红的歌', hash: 'HH1')],
            },
          ],
        },
      });
      expect(result.failed, isFalse);
      expect(result.data!.map((g) => g.title), ['小明', '小红']);
      expect(result.data![0].songs.single.title, '小明的歌');
      expect(result.data![1].songs.single.title, '小红的歌');
      expect(result.data![0].subtitle, isNull);
    });

    test('失败信封返回 failed 且不抛异常', () {
      final failed = parseDiscoverSongGroups({
        'status': 1,
        'err_code': 3001,
        'errmsg': '无权限',
      });
      expect(failed.failed, isTrue);
      expect(failed.error, '无权限');
      expect(failed.data, isNull);
    });

    test('无 hash 的条目被丢弃；空数据 / 异常结构返回空列表', () {
      final noHash = parseDiscoverSongGroups({
        'data': [
          {'songname': '无hash', 'author_name': '歌手', 'mixsongid': '1'},
        ],
      });
      expect(noHash.failed, isFalse);
      expect(noHash.data, isEmpty);

      expect(parseDiscoverSongGroups({}).data, isEmpty);
      expect(
        parseDiscoverSongGroups({'status': 1, 'data': {'foo': 'bar'}}).data,
        isEmpty,
      );
      expect(parseDiscoverSongGroups({'data': 'oops'}).data, isEmpty);
    });
  });

  group('parseDiscoverAlbums', () {
    test('Map 形态 album_list：字段别名、日期格式化与内嵌歌曲', () {
      final result = parseDiscoverAlbums({
        'status': 1,
        'error_code': 0,
        'data': {
          'album_list': [
            {
              'album_id': 'a1',
              'album_name': '冬日限定',
              'singer_name': '周杰伦',
              'sizable_cover': 'https://img.test/{size}/a1.jpg',
              'publish_time': '2026-12-20 10:00:00',
              'songs': [_song(songname: '新碟歌', hash: 'H_ALBUM')],
            },
            {
              'albumid': 88,
              'albumname': '合集',
              'singers': [
                {'name': 'A'},
                {'name': 'B'},
              ],
              'cover': 'https://img.test/a2.jpg',
              'publish_time': 1766160000,
            },
          ],
        },
      });
      expect(result.failed, isFalse);
      expect(result.data, hasLength(2));
      final first = result.data![0];
      expect(first.id, 'a1');
      expect(first.name, '冬日限定');
      expect(first.artist, '周杰伦');
      expect(first.coverUrl, 'https://img.test/480/a1.jpg');
      expect(first.publishDate, '2026-12-20');
      expect(first.songs.single.hash, 'H_ALBUM');
      expect(first.songs.single.title, '新碟歌');

      final second = result.data![1];
      expect(second.id, '88');
      expect(second.name, '合集');
      expect(second.artist, 'A / B');
      expect(second.coverUrl, 'https://img.test/a2.jpg');
      expect(second.publishDate, '2025-12-20');
      expect(second.songs, isEmpty);
    });

    test('裸数组包装与单张专辑 Map 形态', () {
      final bare = parseDiscoverAlbums({
        'data': [
          {'album_name': '单张', 'cover': 'http://img.test/x.jpg'},
        ],
      });
      expect(bare.data!.single.name, '单张');

      final single = parseDiscoverAlbums({
        'status': 1,
        'data': {'album_name': '独张', 'author_name': '歌手X'},
      });
      expect(single.data!.single.name, '独张');
      expect(single.data!.single.artist, '歌手X');
    });

    test('失败信封与空数据', () {
      final failed = parseDiscoverAlbums({'status': 0, 'error': '失败'});
      expect(failed.failed, isTrue);
      expect(failed.error, '失败');
      expect(parseDiscoverAlbums({'data': {}}).data, isEmpty);
      expect(parseDiscoverAlbums({}).data, isEmpty);
    });
  });

  group('裸 Map 顶层（真实解包后形态）', () {
    test('parseDiscoverCards 裸 Map 卡片列表', () {
      final result = parseDiscoverCards({
        'banners': [
          {
            'title': '裸Map横幅',
            'image': 'https://img.test/{size}/top.jpg',
          },
        ],
        'total': 1,
      });
      expect(result.failed, isFalse);
      final card = result.data!.single;
      expect(card.title, '裸Map横幅');
      expect(card.coverUrl, 'https://img.test/480/top.jpg');
    });

    test('parseDiscoverSongGroups 裸 Map：song_list / modules / 单曲 Map', () {
      final flat = parseDiscoverSongGroups(
        {
          'song_list': [_song(songname: '裸Map歌曲', hash: 'H_TOP')],
          'total': 1,
        },
        fallbackTitle: '裸Map推荐',
      );
      expect(flat.failed, isFalse);
      final group = flat.data!.single;
      expect(group.title, '裸Map推荐');
      expect(group.songs.single.title, '裸Map歌曲');
      expect(group.songs.single.hash, 'H_TOP');

      final modules = parseDiscoverSongGroups({
        'modules': [
          {
            'module_name': '裸Map模块',
            'songs': [_song(songname: '模块歌', hash: 'H_MOD')],
          },
        ],
      });
      expect(modules.failed, isFalse);
      expect(modules.data!.single.title, '裸Map模块');
      expect(modules.data!.single.songs.single.hash, 'H_MOD');

      final singleSong = parseDiscoverSongGroups(
        _song(songname: '单曲Map', hash: 'H_SINGLE'),
        fallbackTitle: '单曲推荐',
      );
      expect(singleSong.failed, isFalse);
      expect(singleSong.data!.single.title, '单曲推荐');
      expect(singleSong.data!.single.songs.single.hash, 'H_SINGLE');
    });

    test('parseDiscoverAlbums 裸 Map：album_list 与单张专辑', () {
      final list = parseDiscoverAlbums({
        'album_list': [
          {
            'album_id': 'bare1',
            'album_name': '裸Map新碟',
            'singer_name': '裸Map歌手',
            'cover': 'https://img.test/bare.jpg',
          },
        ],
      });
      expect(list.failed, isFalse);
      final album = list.data!.single;
      expect(album.id, 'bare1');
      expect(album.name, '裸Map新碟');
      expect(album.artist, '裸Map歌手');
      expect(album.coverUrl, 'https://img.test/bare.jpg');

      final single = parseDiscoverAlbums({
        'album_name': '单张裸Map',
        'author_name': '歌手Y',
      });
      expect(single.failed, isFalse);
      expect(single.data!.single.name, '单张裸Map');
      expect(single.data!.single.artist, '歌手Y');
    });
  });

  group('真实响应字段映射回归', () {
    test('悦库 FM：电台封面取 imgUrl480，歌曲无封面时回退电台图标', () {
      final result = parseDiscoverSongGroups({
        'data': [
          {
            'fm_list': [
              {
                'fm_id': 223,
                'fm_name': '轻松',
                'banner': 'http://imge.kugou.com/fmbanner/480/b.jpg',
                'imgUrl480': 'http://imge.kugou.com/fmlogov2/480/a.jpg',
                'song_info': {
                  'hash': 'HASH_FM',
                  'songname': '电台曲',
                  'author_name': '歌手',
                },
              },
            ],
          },
        ],
      });
      expect(result.failed, isFalse);
      final group = result.data!.single;
      expect(group.title, '轻松');
      expect(group.songs.single.hash, 'HASH_FM');
      expect(group.coverUrl, 'http://imge.kugou.com/fmlogov2/480/a.jpg');
    });

    test('PC 电台：code 为图片地址时作封面，非地址的 code 不误当图片', () {
      final result = parseDiscoverCards({
        'status': 1,
        'error_code': 0,
        'data': [
          {
            'id': 1,
            'title': '有图电台',
            'code': 'http://mdpfilebssdlbig.kugou.com/a.jpg',
            'url': 'https://wave.kugou.com/',
          },
          {'id': 2, 'title': '无图电台', 'code': 0},
        ],
      });
      expect(result.failed, isFalse);
      expect(result.data!.length, 2);
      expect(
        result.data!.first.coverUrl,
        'http://mdpfilebssdlbig.kugou.com/a.jpg',
      );
      expect(result.data!.last.coverUrl, isNull);
    });

    test('青春卡片：ori_audio_name 作标题，嵌套专辑封面可解析', () {
      final result = parseDiscoverSongGroups({
        'status': 1,
        'error_code': 0,
        'card_info': {'card_id': 3005, 'card_title': '潮流尝鲜'},
        'song_list': [
          {
            'ori_audio_name': '改变自己',
            'author_name': '王力宏',
            'hash': 'HASH_YOUTH',
            'album_audio_id': '40289875',
            'album_info': {
              'album_name': '改变自己',
              'sizable_cover':
                  'https://youthimgbssdl.kugou.com/cover.jpg',
            },
          },
        ],
      });
      expect(result.failed, isFalse);
      final group = result.data!.single;
      expect(group.title, '潮流尝鲜');
      final song = group.songs.single;
      expect(song.title, '改变自己');
      expect(song.hash, 'HASH_YOUTH');
      expect(song.coverUrl, 'https://youthimgbssdl.kugou.com/cover.jpg');
    });

    test('历史推荐：优先 history_title，不把内部 history_name 直接展示', () {
      final result = parseDiscoverSongGroups({
        'status': 1,
        'error_code': 0,
        'data': {
          'lists': [
            {
              'history_name': 'RT_414439786_20261224',
              'date': '20261224',
              'history_title': '2026.12.24 推荐歌单',
              'song_list': [
                _song(
                  songname: '你的酒馆对我打了烊',
                  author: '陈雪凝',
                  hash: 'H_HISTORY_1',
                ),
              ],
            },
            {
              'history_name': 'RT_414439786_20261223',
              'date': '20261223',
              'history_title': '2026.12.23 推荐歌单',
              'song_list': [
                _song(songname: '明月', author: '关晓彤', hash: 'H_HISTORY_2'),
              ],
            },
          ],
        },
      });
      expect(result.failed, isFalse);
      expect(result.data!.map((g) => g.title), [
        '2026.12.24 推荐歌单',
        '2026.12.23 推荐歌单',
      ]);
      expect(result.data!.first.subtitle, isNull);
    });

    test('历史推荐缺少 history_title 时，把 RT 名称还原为可读日期', () {
      final result = parseDiscoverSongGroups({
        'status': 1,
        'error_code': 0,
        'lists': [
          {
            'history_name': 'RT_414439786_20261224',
            'date': '20261224',
            'song_list': [
              _song(songname: '历史歌', author: '歌手', hash: 'H_FALLBACK'),
            ],
          },
        ],
      });
      expect(result.failed, isFalse);
      expect(result.data!.single.title, '2026.12.24 推荐歌单');
      expect(result.data!.single.title, isNot(contains('RT_')));
    });

    test('刷刷：hash/audio_info 位于 song_extra 下仍能解析', () {
      final result = parseDiscoverSongGroups({
        'status': 1,
        'error_code': 0,
        'list': [
          {
            'id': '1579248775',
            'song': {
              'songname': '去寻找',
              'author_name': '牛奶咖啡',
              'album_audio_id': 32107358,
              'audio_id': 553710,
              'album_cover':
                  'http://imge.kugou.com/stdmusic/400/brush.jpg',
            },
            'song_extra': {
              'audio_info': {'hash': 'HASH_BRUSH', 'timelength': 254615},
              'base_info': {'album_name': 'Lost & Found去寻找'},
            },
          },
        ],
      });
      expect(result.failed, isFalse);
      final song = result.data!.single.songs.single;
      expect(song.title, '去寻找');
      expect(song.hash, 'HASH_BRUSH');
      expect(song.duration, const Duration(milliseconds: 254615));
      expect(
        song.coverUrl,
        'http://imge.kugou.com/stdmusic/400/brush.jpg',
      );
    });
  });
}
