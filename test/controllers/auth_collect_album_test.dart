// 收藏专辑（issue #47）：
// - 列表刷新为空时不能把歌单库清空，也不能据此误报收藏失败；
// - 刷新到非空列表但仍查不到专辑时才报错；
// - 收藏专辑缺 listid 时不能拿专辑 id 去删除歌单。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/cache_service.dart';
import 'package:shiyin_music/services/music_api.dart';

/// `/user/playlist` 里一条收藏专辑条目：musiclib_id 是专辑 id，listid 是歌单 id。
const Map<String, dynamic> _albumEntry = {
  'name': '叶惠美',
  'musiclib_id': '2997052',
  'type': 1,
  'source': 2,
  'list_create_listid': '2997052',
  'list_create_gid': '',
  'listid': '998877',
  'count': 10,
};

class _FakeAlbumClient implements ApiClientInterface {
  _FakeAlbumClient({this.userPlaylists = const []});

  List<Map<String, dynamic>> userPlaylists;
  Map<String, dynamic> Function(int page, int pageSize)? playlistHandler;
  Map<String, dynamic> postResp = const {'status': 1, 'error_code': 0};
  int playlistCalls = 0;
  final posts = <String>[];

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
    if (path == '/user/playlist') {
      playlistCalls++;
      final handler = playlistHandler;
      if (handler != null) {
        final page = int.tryParse('${query['page'] ?? 1}') ?? 1;
        final pageSize = int.tryParse('${query['pagesize'] ?? 30}') ?? 30;
        return handler(page, pageSize);
      }
      return {'userid': 'u1', 'info': userPlaylists};
    }
    throw UnimplementedError(path);
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    posts.add(path);
    if (path == '/album/sub') return postResp;
    throw UnimplementedError(path);
  }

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

AuthController _buildAuth(_FakeAlbumClient client) {
  final auth = AuthController(MusicApi(client), CacheService());
  addTearDown(auth.dispose);
  return auth;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('收藏后列表里出现该专辑：不报错', () async {
    final client = _FakeAlbumClient(userPlaylists: [_albumEntry]);
    final auth = _buildAuth(client);

    await auth.collectAlbum(name: '叶惠美', albumId: '2997052', singerId: '3520');

    expect(auth.errorMessage, isNull);
    expect(auth.playlists.where((p) => p.isCollectedAlbum), hasLength(1));
    expect(client.posts, ['/album/sub']);
  });

  test('用户歌单超过单页上限时跨页刷新仍能找到收藏专辑（issue #56）', () async {
    final client = _FakeAlbumClient()
      ..playlistHandler = (page, pageSize) {
        if (page == 1) {
          return {
            'userid': 'u1',
            'list_count': 101,
            'info': [
              for (var i = 0; i < 100; i++)
                {
                  'name': '旧歌单$i',
                  'global_collection_id': 'gid-$i',
                  'listid': 'list-$i',
                  'type': 0,
                },
            ],
          };
        }
        return {
          'userid': 'u1',
          'list_count': 101,
          'info': [_albumEntry],
        };
      };
    final auth = _buildAuth(client);

    await auth.collectAlbum(name: '叶惠美', albumId: '2997052', singerId: '3520');

    expect(auth.errorMessage, isNull);
    expect(client.playlistCalls, 2, reason: '刷新歌单必须翻页而不是只取第一页');
    expect(auth.playlists.where((p) => p.isCollectedAlbum), hasLength(1));
  });

  test('翻页中途返回业务失败信封时保留旧列表，不把残缺结果当成功', () async {
    final client = _FakeAlbumClient()
      ..playlistHandler = (page, pageSize) {
        if (page == 1) {
          return {
            'userid': 'u1',
            'status': 1,
            'error_code': 0,
            'list_count': 132,
            'info': [
              for (var i = 0; i < 100; i++)
                {
                  'name': '旧歌单$i',
                  'global_collection_id': 'gid-$i',
                  'listid': 'list-$i',
                  'type': 0,
                },
            ],
          };
        }
        return {'status': 0, 'error_code': 20017, 'msg': '登录态已失效'};
      };
    final auth = _buildAuth(client)
      ..playlists = [const PlaylistSummary(id: 'keep', title: '已保存歌单')];

    await auth.collectAlbum(name: '叶惠美', albumId: '2997052', singerId: '3520');

    expect(auth.errorMessage, contains('登录态已失效'));
    expect(client.playlistCalls, 2);
    expect(auth.playlists.single.id, 'keep', reason: '残缺页不得覆盖旧列表');
  });

  test('刷新列表为空：保留旧列表，不误报收藏失败', () async {
    final client = _FakeAlbumClient(userPlaylists: const []);
    final auth = _buildAuth(client)
      ..playlists = [const PlaylistSummary(id: '1', title: '旧歌单', listId: '9')];

    await auth.collectAlbum(name: '叶惠美', albumId: '2997052');

    expect(auth.errorMessage, isNull);
    expect(auth.playlists, hasLength(1), reason: '空结果不能把歌单库清空');
    expect(auth.playlists.single.title, '旧歌单');
  });

  test('刷新到非空列表但没有该专辑：明确报错', () async {
    final client = _FakeAlbumClient(
      userPlaylists: [
        {'name': '别的歌单', 'type': 0, 'listid': '5'},
      ],
    );
    final auth = _buildAuth(client);

    await auth.collectAlbum(name: '叶惠美', albumId: '2997052');

    expect(auth.errorMessage, isNotNull);
  });

  test('收藏专辑缺 listid：不拿专辑 id 当 listid 删除', () async {
    final client = _FakeAlbumClient();
    final auth = _buildAuth(client);
    auth.playlists = [
      const PlaylistSummary(
        id: '998877',
        title: '叶惠美',
        type: 1,
        sourceListId: '2997052',
        musiclibId: '2997052',
      ),
    ];

    await expectLater(
      auth.deleteOrUncollectPlaylist(auth.playlists.single),
      throwsA(isA<Exception>()),
    );
    expect(client.posts, isEmpty, reason: '缺 listid 时不能发删除请求');
  });
}
