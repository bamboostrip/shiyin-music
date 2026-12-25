import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/search_extras.dart';

void main() {
  group('searchEnvelopeSucceeded', () {
    test('成功条件：status 1/200 或缺省，错误码 0 或缺省', () {
      expect(searchEnvelopeSucceeded({'status': 1, 'error_code': 0}), isTrue);
      expect(searchEnvelopeSucceeded({'status': '200', 'err_code': '0'}), isTrue);
      expect(searchEnvelopeSucceeded({'status': 1, 'errcode': ''}), isTrue);
      expect(searchEnvelopeSucceeded(const {}), isTrue);
      expect(searchEnvelopeSucceeded(const []), isTrue);
    });

    test('失败信封：status 非 1/200 或错误码非 0', () {
      expect(searchEnvelopeSucceeded({'status': 0}), isFalse);
      expect(searchEnvelopeSucceeded({'status': 1, 'error_code': 1001}), isFalse);
      expect(searchEnvelopeSucceeded({'status': 1, 'errcode': '5'}), isFalse);
      expect(searchEnvelopeSucceeded({'errorCode': 3}), isFalse);
      expect(searchEnvelopeSucceeded({'status': 500, 'error_code': 0}), isFalse);
      expect(searchEnvelopeSucceeded({'error_code': 'abc'}), isFalse);
    });
  });

  group('parseSearchDefaultWord', () {
    test('兼容 show_word / word / data 字符串 / 嵌套结构', () {
      expect(
        parseSearchDefaultWord({'status': 1, 'error_code': 0, 'show_word': '周杰伦'}),
        '周杰伦',
      );
      expect(
        parseSearchDefaultWord({'status': 1, 'word': '林俊杰'}),
        '林俊杰',
      );
      expect(parseSearchDefaultWord({'data': '晴天'}), '晴天');
      expect(
        parseSearchDefaultWord({
          'status': 1,
          'error_code': 0,
          'data': {'default_word': '夜曲'},
        }),
        '夜曲',
      );
      expect(
        parseSearchDefaultWord({
          'status': 1,
          'data': {
            'info': {'showWord': '"七里香"'},
          },
        }),
        '七里香',
      );
      expect(
        parseSearchDefaultWord({'show_word': '周杰伦\n附加说明'}),
        '周杰伦',
      );
    });

    test('失败信封 / 空响应 / 异常结构返回 null（静默回退）', () {
      expect(
        parseSearchDefaultWord({
          'status': 0,
          'error_code': 1001,
          'error': 'bad',
          'show_word': '不该返回',
        }),
        isNull,
      );
      expect(parseSearchDefaultWord({'status': 1, 'error_code': 0}), isNull);
      expect(parseSearchDefaultWord(const {}), isNull);
      expect(parseSearchDefaultWord(const []), isNull);
      expect(parseSearchDefaultWord(null), isNull);
      expect(parseSearchDefaultWord(123), isNull);
    });
  });

  group('parseSearchSuggestGroups', () {
    test('真实分组数组：LableName + RecordDatas/HintInfo', () {
      final groups = parseSearchSuggestGroups([
        {
          'LableName': '',
          'RecordCount': 2,
          'RecordDatas': [
            {'HintInfo': '周杰伦'},
            {'HintInfo': '周杰伦 晴天'},
          ],
        },
        {
          'LableName': '专辑',
          'RecordDatas': [
            {'HintInfo': '周杰伦 叶惠美'},
            {'HintInfo': ''},
          ],
        },
        {
          'LableName': 'MV',
          'RecordDatas': [
            {'HintInfo': '周杰伦 晴天 MV'},
          ],
        },
        {'LableName': '纠错', 'RecordDatas': []},
      ]);

      expect(groups.map((g) => g.label).toList(), ['', '专辑', 'MV']);
      expect(groups[0].items, ['周杰伦', '周杰伦 晴天']);
      expect(groups[1].items, ['周杰伦 叶惠美']);
      expect(groups[2].items, ['周杰伦 晴天 MV']);
    });

    test('兼容 {data: [...]} 与 {data: {info: [...]}} 包装', () {
      final wrapped = parseSearchSuggestGroups({
        'status': 1,
        'data': [
          {
            'LableName': '专辑',
            'RecordDatas': [
              {'HintInfo': '跨时代'},
            ],
          },
        ],
      });
      expect(wrapped.single.label, '专辑');
      expect(wrapped.single.items, ['跨时代']);

      final nested = parseSearchSuggestGroups({
        'data': {
          'LableName': 'MV',
          'info': [
            {'HintInfo': '晴天 MV'},
          ],
        },
      });
      expect(nested.single.label, 'MV');
      expect(nested.single.items, ['晴天 MV']);
    });

    test('旧平铺形态 {music: [{keyword}]} 兼容', () {
      final groups = parseSearchSuggestGroups({
        'music': [
          {'keyword': '七里香'},
          {'keyword': ''},
          {'keyword': '夜曲'},
        ],
      });
      expect(groups.single.label, '单曲');
      expect(groups.single.items, ['七里香', '夜曲']);
    });

    test('失败信封 / 异常响应返回空列表', () {
      expect(
        parseSearchSuggestGroups({
          'status': 0,
          'error_code': 1,
          'RecordDatas': [
            {'HintInfo': 'A'},
          ],
        }),
        isEmpty,
      );
      expect(parseSearchSuggestGroups(null), isEmpty);
      expect(parseSearchSuggestGroups(12), isEmpty);
      expect(parseSearchSuggestGroups({'foo': 'bar'}), isEmpty);
    });

    test('groupsFromFlatSuggestions 去空去重并保留顺序', () {
      final groups = groupsFromFlatSuggestions([' a ', '', 'a', 'b', '  ']);
      expect(groups.single.label, '');
      expect(groups.single.items, ['a', 'b']);
      expect(groupsFromFlatSuggestions(const []), isEmpty);
    });
  });

  group('parseSearchAggregate', () {
    Map<String, dynamic> complexPayload({Object? total = 60}) => {
      'status': 1,
      'error_code': 0,
      'total': total,
      'lists': [
        {
          'MixSongID': 1,
          'FileHash': 'H1',
          'OriSongName': '晴天',
          'SingerName': '周杰伦',
          'Duration': 269,
          'AlbumID': 'A1',
          'AlbumName': '叶惠美',
        },
        {
          'audioId': '2',
          'hash': 'H2',
          'songName': '七里香',
          'author_name': '周杰伦',
          'timelength': 299000,
        },
        {'MixSongID': '3', 'FileHash': '', 'OriSongName': '无 hash'},
      ],
      'authors': [
        {
          'author_id': 10,
          'author_name': '周杰伦',
          'sizable_avatar': 'http://img/a/{size}.jpg',
          'song_count': '100',
        },
      ],
      'albums': [
        {
          'albumid': 20,
          'albumname': '叶惠美',
          'singer': '周杰伦',
          'songcount': '11',
          'img': 'http://img/b/{size}.jpg',
        },
      ],
      'specials': [
        {
          'gid': 'gid-30',
          'specialname': '周杰伦精选',
          'nickname': '杰迷',
          'song_count': 50,
          'img': 'http://img/c/{size}.jpg',
          'specialid': '999',
        },
      ],
    };

    test('解析单曲/歌手/专辑/歌单混合分桶并做字段容错', () {
      final result = parseSearchAggregate(
        complexPayload(),
        page: 1,
        pageSize: 30,
      );

      expect(result.songs.map((s) => s.hash).toList(), ['H1', 'H2']);
      expect(result.songs.first.title, '晴天');
      expect(result.songs.first.artist, '周杰伦');
      expect(result.songs.last.title, '七里香');
      expect(result.songs.last.duration, const Duration(seconds: 299));

      expect(result.artists.single.id, '10');
      expect(result.artists.single.name, '周杰伦');
      expect(result.artists.single.avatarUrl, 'http://img/a/480.jpg');
      expect(result.artists.single.songCount, 100);

      expect(result.albums.single.albumId, '20');
      expect(result.albums.single.albumName, '叶惠美');
      expect(result.albums.single.artistName, '周杰伦');
      expect(result.albums.single.songCount, 11);
      expect(result.albums.single.coverUrl, 'http://img/b/480.jpg');

      expect(result.playlists.single.id, 'gid-30');
      expect(result.playlists.single.title, '周杰伦精选');
      expect(result.playlists.single.subtitle, '杰迷');
      expect(result.playlists.single.songCount, 50);
      expect(result.playlists.single.coverUrl, 'http://img/c/480.jpg');

      expect(result.total, 60);
      expect(result.hasMore, isTrue);
      expect(result.isEmpty, isFalse);
    });

    test('翻页 hasMore 由 total 决定，mixed 不支持翻页', () {
      expect(
        parseSearchAggregate(complexPayload(), page: 2, pageSize: 30).hasMore,
        isFalse,
      );
      expect(
        parseSearchAggregate(
          complexPayload(total: '60'),
          page: 1,
          pageSize: 30,
        ).hasMore,
        isTrue,
      );
      final mixed = parseSearchAggregate(
        complexPayload(),
        page: 1,
        pageSize: 30,
        supportsPaging: false,
      );
      expect(mixed.hasMore, isFalse);
    });

    test('无 total 时按当页条数推断 hasMore', () {
      final raw = {
        'status': 1,
        'lists': [
          for (var i = 0; i < 30; i++)
            {'FileHash': 'hash-$i', 'OriSongName': '歌$i'},
        ],
      };
      final result = parseSearchAggregate(raw, page: 1, pageSize: 30);
      expect(result.songs, hasLength(30));
      expect(result.hasMore, isTrue);
    });

    test('完整成功信封 {status,data:{...}} 与嵌套混合模块均可解析', () {
      final wrapped = parseSearchAggregate({
        'status': 1,
        'error_code': 0,
        'data': {
          'total': 1,
          'lists': [
            {'FileHash': 'H1', 'OriSongName': '晴天'},
          ],
        },
      }, page: 1, pageSize: 30);
      expect(wrapped.songs.single.hash, 'H1');
      expect(wrapped.hasMore, isFalse);

      final modules = parseSearchAggregate({
        'status': 1,
        'error_code': 0,
        'info': [
          {
            'type': 0,
            'title': '单曲',
            'lists': [
              {'FileHash': 'H2', 'OriSongName': '七里香'},
            ],
          },
          {
            'type': 1,
            'title': '专辑',
            'albums': [
              {'albumid': 'A2', 'albumname': '七里香'},
            ],
          },
        ],
      }, page: 1, pageSize: 30);
      expect(modules.songs.single.hash, 'H2');
      expect(modules.albums.single.albumId, 'A2');
    });

    test('跨列表去重，重复条目只保留一次', () {
      final raw = {
        'status': 1,
        'lists': [
          {'FileHash': 'H1', 'OriSongName': '晴天'},
        ],
        'extra': [
          {'FileHash': 'H1', 'OriSongName': '晴天'},
        ],
        'authors': [
          {'author_id': '10', 'author_name': '周杰伦'},
          {'singerid': '10', 'singername': '周杰伦'},
        ],
        'albums': [
          {'albumid': '20', 'albumname': '叶惠美'},
          {'album_id': '20', 'album_name': '叶惠美'},
        ],
      };
      final result = parseSearchAggregate(raw, page: 1, pageSize: 30);
      expect(result.songs, hasLength(1));
      expect(result.artists, hasLength(1));
      expect(result.albums, hasLength(1));
    });

    test('失败信封抛 SearchEnvelopeException（区分空结果）', () {
      expect(
        () => parseSearchAggregate({
          'status': 0,
          'error_code': 5000,
          'error': '上游错误',
          'lists': [
            {'FileHash': 'H1', 'OriSongName': '晴天'},
          ],
        }),
        throwsA(
          isA<SearchEnvelopeException>()
              .having((e) => e.statusCode, 'statusCode', 5000)
              .having((e) => e.message, 'message', '上游错误'),
        ),
      );
    });

    test('成功但字段异常/为空返回空结果而不是抛异常', () {
      final empty = parseSearchAggregate({
        'status': 1,
        'error_code': 0,
        'lists': ['not a map', 123, {'foo': 'bar'}],
      }, page: 1, pageSize: 30);
      expect(empty.isEmpty, isTrue);
      expect(empty.hasMore, isFalse);

      expect(
        parseSearchAggregate({'status': 1, 'lists': []}, page: 1, pageSize: 30)
            .isEmpty,
        isTrue,
      );
      expect(parseSearchAggregate(const {}, page: 1, pageSize: 30).isEmpty, isTrue);
    });

    test('merge 追加下一页并去重', () {
      final base = parseSearchAggregate({
        'status': 1,
        'total': 60,
        'lists': [
          {'FileHash': 'H1', 'OriSongName': '晴天'},
        ],
        'authors': [
          {'author_id': '10', 'author_name': '周杰伦'},
        ],
      }, page: 1, pageSize: 30);
      final next = parseSearchAggregate({
        'status': 1,
        'total': 60,
        'lists': [
          {'FileHash': 'H1', 'OriSongName': '晴天'},
          {'FileHash': 'H2', 'OriSongName': '七里香'},
        ],
        'authors': [
          {'author_id': '10', 'author_name': '周杰伦'},
          {'author_id': '11', 'author_name': '方文山'},
        ],
      }, page: 2, pageSize: 30);

      final merged = base.merge(next);
      expect(merged.songs.map((s) => s.hash).toList(), ['H1', 'H2']);
      expect(merged.artists.map((a) => a.id).toList(), ['10', '11']);
      expect(merged.total, 60);
      expect(merged.hasMore, isFalse);
    });
  });

  group('Raw 分类搜索解析', () {
    test('parseSearchAlbumsRaw：SearchAlbumItem 字段 + 过滤无 id', () {
      final albums = parseSearchAlbumsRaw({
        'status': 1,
        'error_code': 0,
        'lists': [
          {
            'albumid': 1,
            'albumname': '叶惠美',
            'singer': '周杰伦',
            'songcount': '11',
            'img': 'http://img/{size}.jpg',
          },
          {'albumid': '', 'albumname': '无效条目'},
        ],
      });
      expect(albums, hasLength(1));
      expect(albums.single.albumId, '1');
      expect(albums.single.albumName, '叶惠美');
      expect(albums.single.artistName, '周杰伦');
      expect(albums.single.songCount, 11);
      expect(albums.single.coverUrl, 'http://img/480.jpg');

      final directList = parseSearchAlbumsRaw([
        {'album_id': '2', 'album_name': '七里香', 'singername': '周杰伦'},
      ]);
      expect(directList.single.albumId, '2');
      expect(directList.single.albumName, '七里香');

      expect(
        () => parseSearchAlbumsRaw({'status': 0, 'error_code': 1}),
        throwsA(isA<SearchEnvelopeException>()),
      );
    });

    test('parseSearchArtistsRaw：author_id/author_name/sizable_avatar', () {
      final artists = parseSearchArtistsRaw({
        'status': 1,
        'error_code': 0,
        'lists': [
          {
            'author_id': 10,
            'author_name': '周杰伦',
            'sizable_avatar': 'http://img/a/{size}.jpg',
            'song_count': '200',
          },
          {
            'author_id': '10',
            'author_name': '周杰伦',
            'sizable_avatar': 'http://img/a/{size}.jpg',
          },
          {'foo': 'bar'},
        ],
      });
      expect(artists, hasLength(1));
      expect(artists.single.id, '10');
      expect(artists.single.name, '周杰伦');
      expect(artists.single.avatarUrl, 'http://img/a/480.jpg');
      expect(artists.single.songCount, 200);
      expect(
        () => parseSearchArtistsRaw({'status': 1, 'errcode': 9}),
        throwsA(isA<SearchEnvelopeException>()),
      );
    });

    test('parseSearchPlaylistsRaw：gid/specialname/nickname/song_count', () {
      final playlists = parseSearchPlaylistsRaw({
        'status': 1,
        'error_code': 0,
        'lists': [
          {
            'gid': 'g1',
            'specialname': '精选',
            'nickname': '杰迷',
            'song_count': '50',
            'total_play_count': '1234',
            'img': 'http://img/p/{size}.jpg',
            'specialid': '999',
          },
          {'specialid': '999', 'specialname': '无 gid 丢弃'},
        ],
      });
      expect(playlists, hasLength(1));
      expect(playlists.single.id, 'g1');
      expect(playlists.single.title, '精选');
      expect(playlists.single.subtitle, '杰迷');
      expect(playlists.single.songCount, 50);
      expect(playlists.single.playCount, 1234);
      expect(playlists.single.coverUrl, 'http://img/p/480.jpg');
      expect(
        () => parseSearchPlaylistsRaw({'status': 0}),
        throwsA(isA<SearchEnvelopeException>()),
      );
    });
  });
}
