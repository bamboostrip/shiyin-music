import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/search_extras.dart';
import 'package:shiyin_music/services/music_api.dart';

class _FakeApiClient implements ApiClientInterface {
  _FakeApiClient(this.response) : _handler = null;

  _FakeApiClient.handler(
    Future<dynamic> Function(String path, Map<String, Object?> query) handler,
  ) : response = null,
      _handler = handler;

  final dynamic response;
  final Future<dynamic> Function(String path, Map<String, Object?> query)?
  _handler;
  final List<String> requestedPaths = [];
  final List<Map<String, Object?>> requestedQueries = [];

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
    requestedPaths.add(path);
    requestedQueries.add(Map<String, Object?>.of(query));
    final handler = _handler;
    if (handler != null) return handler(path, query);
    return response;
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async => throw UnimplementedError();

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) => get(path, query);

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => post(path, query: query, body: body);

  @override
  void close() {}
}

void main() {
  final groupedResponse = [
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
      ],
    },
    {
      'LableName': 'MV',
      'RecordDatas': [
        {'HintInfo': '周杰伦 晴天 MV'},
      ],
    },
  ];

  group('MusicApi.searchSuggestRaw（生产 SearchSuggestRawSource 实现）', () {
    test('生产 MusicApi 实例实现 SearchSuggestRawSource', () {
      final api = MusicApi(_FakeApiClient(groupedResponse));
      expect(api, isA<SearchSuggestRawSource>());
    });

    test('请求 /search/suggest 并携带 keywords，返回原始分组可解析为多分组', () async {
      final client = _FakeApiClient(groupedResponse);
      final api = MusicApi(client);

      final raw = await api.searchSuggestRaw('周杰伦');
      expect(raw, groupedResponse);
      expect(client.requestedPaths, ['/search/suggest']);
      expect(client.requestedQueries, [
        {'keywords': '周杰伦'},
      ]);

      final groups = parseSearchSuggestGroups(raw);
      expect(groups.map((g) => g.label).toList(), ['', '专辑', 'MV']);
      expect(groups[0].items, ['周杰伦', '周杰伦 晴天']);
      expect(groups[1].items, ['周杰伦 叶惠美']);
      expect(groups[2].items, ['周杰伦 晴天 MV']);
    });

    test('既有 searchSuggest 扁平返回行为保持不变', () async {
      final client = _FakeApiClient(groupedResponse);
      final api = MusicApi(client);

      expect(await api.searchSuggest('周杰伦'), ['周杰伦', '周杰伦 晴天']);
      expect(client.requestedPaths, ['/search/suggest']);
      expect(client.requestedQueries.single['keywords'], '周杰伦');
    });

    test('未解包 {data: [...]} 原始分组同样可解析', () async {
      final client = _FakeApiClient({'data': groupedResponse});
      final api = MusicApi(client);

      final raw = await api.searchSuggestRaw('周杰伦');
      final groups = parseSearchSuggestGroups(raw);
      expect(groups.map((g) => g.label).toList(), ['', '专辑', 'MV']);
    });
  });

  group('MusicApi.searchDefault 兼容 Rust 提升后的裸字符串/数组', () {
    test('data 提升为裸字符串时包装为 default_word 并可解析', () async {
      final client = _FakeApiClient('周杰伦');
      final api = MusicApi(client);

      final map = await api.searchDefault();
      expect(client.requestedPaths, ['/search/default']);
      expect(map, {'default_word': '周杰伦'});
      expect(parseSearchDefaultWord(map), '周杰伦');
    });

    test('data 提升为数组时保留并可解析首个词', () async {
      final client = _FakeApiClient(['夜曲', '晴天']);
      final api = MusicApi(client);

      final map = await api.searchDefault();
      expect(map, {
        'words': ['夜曲', '晴天'],
      });
      expect(parseSearchDefaultWord(map), '夜曲');
    });

    test('普通 Map 成功响应保持原样；失败信封不被包装', () async {
      final success = MusicApi(
        _FakeApiClient({'status': 1, 'error_code': 0, 'show_word': '林俊杰'}),
      );
      final successMap = await success.searchDefault();
      expect(successMap['show_word'], '林俊杰');
      expect(parseSearchDefaultWord(successMap), '林俊杰');

      final failure = MusicApi(
        _FakeApiClient({
          'status': 0,
          'error_code': 1001,
          'error': '上游失败',
          'show_word': '不该返回',
        }),
      );
      final failureMap = await failure.searchDefault();
      expect(failureMap['status'], 0);
      expect(parseSearchDefaultWord(failureMap), isNull);
    });
  });

  group('MusicApi Raw 分类搜索裸数组响应（第 1/2 页）', () {
    test('searchAlbum 裸数组包装为 lists，第 1/2 页均可解析', () async {
      final client = _FakeApiClient.handler((path, query) async {
        if (path == '/search/album') {
          final page = query['page'];
          return page == 1
              ? [
                  {
                    'albumid': '1',
                    'albumname': '第一页专辑',
                    'singer': '周杰伦',
                    'songcount': '10',
                    'img': 'http://img/1/{size}.jpg',
                  },
                ]
              : [
                  {
                    'albumid': '2',
                    'albumname': '第二页专辑',
                    'singer': '周杰伦',
                    'songcount': '12',
                    'img': 'http://img/2/{size}.jpg',
                  },
                ];
        }
        throw StateError('unexpected path: $path');
      });
      final api = MusicApi(client);

      final page1 = await api.searchAlbum('周杰伦', page: 1);
      expect(page1, isA<Map<String, dynamic>>());
      final parsed1 = parseSearchAlbumsRaw(page1);
      expect(parsed1.single.albumId, '1');
      expect(parsed1.single.albumName, '第一页专辑');
      expect(parsed1.single.coverUrl, 'http://img/1/480.jpg');

      final page2 = await api.searchAlbum('周杰伦', page: 2);
      final parsed2 = parseSearchAlbumsRaw(page2);
      expect(parsed2.single.albumId, '2');
      expect(parsed2.single.albumName, '第二页专辑');
      expect(parsed2.single.songCount, 12);

      expect(client.requestedPaths, ['/search/album', '/search/album']);
      expect(client.requestedQueries.map((q) => q['page']).toList(), [1, 2]);
    });

    test('searchAuthor / searchSpecial 裸数组第 1/2 页均可解析', () async {
      final client = _FakeApiClient.handler((path, query) async {
        final page = query['page'];
        if (path == '/search/author') {
          return [
            {
              'author_id': page == 1 ? '10' : '11',
              'author_name': page == 1 ? '第一页歌手' : '第二页歌手',
              'sizable_avatar': 'http://img/a/{size}.jpg',
            },
          ];
        }
        if (path == '/search/special') {
          return [
            {
              'gid': page == 1 ? 'g1' : 'g2',
              'specialname': page == 1 ? '第一页歌单' : '第二页歌单',
              'nickname': '创建者',
              'song_count': '20',
            },
          ];
        }
        throw StateError('unexpected path: $path');
      });
      final api = MusicApi(client);

      final authors1 = parseSearchArtistsRaw(
        await api.searchAuthor('周杰伦', page: 1),
      );
      final authors2 = parseSearchArtistsRaw(
        await api.searchAuthor('周杰伦', page: 2),
      );
      expect(authors1.single.name, '第一页歌手');
      expect(authors2.single.name, '第二页歌手');
      expect(authors1.single.avatarUrl, 'http://img/a/480.jpg');

      final specials1 = parseSearchPlaylistsRaw(
        await api.searchSpecial('周杰伦', page: 1),
      );
      final specials2 = parseSearchPlaylistsRaw(
        await api.searchSpecial('周杰伦', page: 2),
      );
      expect(specials1.single.title, '第一页歌单');
      expect(specials2.single.title, '第二页歌单');
      expect(specials2.single.id, 'g2');
    });

    test('Map 响应原样透传行为不变', () async {
      final payload = {
        'status': 1,
        'error_code': 0,
        'lists': [
          {'albumid': '9', 'albumname': '原样专辑'},
        ],
      };
      final api = MusicApi(_FakeApiClient(payload));
      expect(await api.searchAlbum('周杰伦'), payload);
      expect(await api.searchAuthor('周杰伦'), payload);
      expect(await api.searchSpecial('周杰伦'), payload);
      expect(await api.searchMixed('周杰伦'), payload);
      expect(await api.searchComplex('周杰伦'), payload);
    });

    test('searchComplex / searchMixed 裸数组同样包装为 lists 并可解析', () async {
      final raw = [
        {'FileHash': 'H1', 'OriSongName': '晴天', 'SingerName': '周杰伦'},
      ];
      final api = MusicApi(_FakeApiClient(raw));

      final complex = parseSearchAggregate(
        await api.searchComplex('周杰伦'),
        page: 1,
        pageSize: 30,
      );
      final mixed = parseSearchAggregate(
        await api.searchMixed('周杰伦'),
        page: 1,
        pageSize: 30,
      );
      expect(complex.songs.single.hash, 'H1');
      expect(mixed.songs.single.title, '晴天');
    });
  });
}
