import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client.dart' show ApiException;
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';

typedef _PageHandler = Map<String, dynamic> Function(int page, int pageSize);

class _PagedPlaylistClient implements ApiClientInterface {
  _PagedPlaylistClient(this.handler);

  final _PageHandler handler;
  final List<Map<String, Object?>> calls = [];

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
    expect(path, '/user/playlist');
    calls.add(Map<String, Object?>.of(query));
    final page = int.tryParse('${query['page'] ?? 1}') ?? 1;
    final pageSize = int.tryParse('${query['pagesize'] ?? 30}') ?? 30;
    return handler(page, pageSize);
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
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

Map<String, dynamic> _item(int index) => {
  'name': '歌单$index',
  'global_collection_id': 'gid-$index',
  'listid': 'list-$index',
  'type': 0,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('userPlaylistsAll 自动翻页拉全超过单页上限的歌单（issue #56）', () async {
    final client = _PagedPlaylistClient((page, pageSize) {
      const total = 132;
      final start = (page - 1) * pageSize;
      final count = start >= total ? 0 : (total - start).clamp(0, pageSize);
      return {
        'userid': '1',
        'list_count': total,
        'info': [for (var i = start; i < start + count; i++) _item(i)],
      };
    });

    final playlists = await MusicApi(client).userPlaylistsAll();

    expect(client.calls.length, 2);
    expect(client.calls[0]['page'], 1);
    expect(client.calls[0]['pagesize'], 100);
    expect(client.calls[1]['page'], 2);
    expect(playlists.length, 132);
    expect(playlists.map((p) => p.id).toSet().length, 132);

    // 排序在合并之后统一做：前两个保持原位，其余整体反转。
    expect(playlists[0].id, 'gid-0');
    expect(playlists[1].id, 'gid-1');
    expect(playlists[2].id, 'gid-131');
    expect(playlists.last.id, 'gid-2');
  });

  test('无 list_count 时满页继续翻页、不足一页停止', () async {
    final client = _PagedPlaylistClient((page, pageSize) {
      const total = 132;
      final start = (page - 1) * pageSize;
      final count = start >= total ? 0 : (total - start).clamp(0, pageSize);
      return {
        'userid': '1',
        'info': [for (var i = start; i < start + count; i++) _item(i)],
      };
    });

    final playlists = await MusicApi(client).userPlaylistsAll();

    expect(client.calls.length, 2);
    expect(playlists.length, 132);
  });

  test('不足一页时只请求一次', () async {
    final client = _PagedPlaylistClient((page, pageSize) {
      return {
        'userid': '1',
        'list_count': 5,
        'info': [for (var i = 0; i < 5; i++) _item(i)],
      };
    });

    final playlists = await MusicApi(client).userPlaylistsAll();

    expect(client.calls.length, 1);
    expect(playlists.length, 5);
  });

  test('服务端把 pagesize 压小（如 30）时仍按 list_count 翻到全部', () async {
    final client = _PagedPlaylistClient((page, pageSize) {
      const total = 132;
      const serverCap = 30;
      final start = (page - 1) * serverCap;
      final count = start >= total ? 0 : (total - start).clamp(0, serverCap);
      return {
        'userid': '1',
        'list_count': total,
        'info': [for (var i = start; i < start + count; i++) _item(i)],
      };
    });

    final playlists = await MusicApi(client).userPlaylistsAll();

    expect(client.calls.length, 5);
    expect(playlists.length, 132);
    expect(playlists.map((p) => p.id).toSet().length, 132);
  });

  test('跨页重复 id 去重', () async {
    final client = _PagedPlaylistClient((page, pageSize) {
      final items = <Map<String, dynamic>>[];
      if (page == 1) {
        for (var i = 0; i < 100; i++) {
          items.add(_item(i));
        }
      } else if (page == 2) {
        for (var i = 90; i < 105; i++) {
          items.add(_item(i));
        }
      }
      return {'userid': '1', 'info': items};
    });

    final playlists = await MusicApi(client).userPlaylistsAll();

    expect(client.calls.length, 2);
    expect(playlists.length, 105);
    expect(playlists.map((p) => p.id).toSet().length, 105);
  });

  test('服务端忽略 page 参数时不会死循环', () async {
    final client = _PagedPlaylistClient((page, pageSize) {
      return {
        'userid': '1',
        'info': [for (var i = 0; i < 100; i++) _item(i)],
      };
    });

    final playlists = await MusicApi(client).userPlaylistsAll();

    expect(client.calls.length, 2);
    expect(playlists.length, 100);
  });

  test('后续页返回业务失败信封时抛错，不把前几页当完整列表返回', () async {
    final client = _PagedPlaylistClient((page, pageSize) {
      if (page == 1) {
        return {
          'userid': '1',
          'status': 1,
          'error_code': 0,
          'list_count': 132,
          'info': [for (var i = 0; i < 100; i++) _item(i)],
        };
      }
      return {
        'status': 0,
        'error_code': 20017,
        'msg': '登录态已失效',
      };
    });

    await expectLater(
      MusicApi(client).userPlaylistsAll(),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('登录态已失效'),
        ),
      ),
    );
    expect(client.calls.length, 2, reason: '失败页必须立即中止，不能返回前 100 条残缺结果');
  });

  test('userPlaylists 单页接口保持只请求一次', () async {
    final client = _PagedPlaylistClient((page, pageSize) {
      return {
        'userid': '1',
        'list_count': 10,
        'info': [for (var i = 0; i < 10; i++) _item(i)],
      };
    });

    final playlists = await MusicApi(client).userPlaylists(pageSize: 10);

    expect(client.calls.length, 1);
    expect(playlists.length, 10);
  });
}
