import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client.dart' show ApiException;
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';

class _MutationApiClient implements ApiClientInterface {
  _MutationApiClient(this.response);

  Object? response;
  final List<({String path, Map<String, Object?> query})> posts = [];

  @override
  String? token;

  @override
  String? t1;

  @override
  String? sessionId;

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    posts.add((path: path, query: Map<String, Object?>.of(query)));
    return response;
  }

  @override
  Future<dynamic> get(
    String path, [
    Map<String, Object?> query = const {},
  ]) async => throw UnimplementedError(path);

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
  test('createPlaylist 把业务失败信封抛出，不再假装创建成功', () async {
    final api = MusicApi(
      _MutationApiClient(<String, dynamic>{
        'status': 0,
        'error_code': 30001,
        'msg': '歌单名称包含敏感词',
      }),
    );

    await expectLater(
      api.createPlaylist('测试歌单'),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('歌单名称包含敏感词'),
        ),
      ),
    );
  });

  test('collectPlaylist 把业务失败信封抛出', () async {
    final api = MusicApi(
      _MutationApiClient(<String, dynamic>{
        'status': '0',
        'errcode': '20017',
        'err': '登录态失效',
      }),
    );

    await expectLater(
      api.collectPlaylist(name: '收藏歌单', globalCollectionId: 'gid-1'),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('登录态失效'),
        ),
      ),
    );
  });

  test('deletePlaylist 把业务失败信封抛出', () async {
    final api = MusicApi(
      _MutationApiClient(<String, dynamic>{
        'status': 0,
        'error_code': 30002,
        'message': '删除失败',
      }),
    );

    await expectLater(
      api.deletePlaylist('998877'),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('删除失败'),
        ),
      ),
    );
  });

  test('成功信封（含字符串状态码）与无状态空回包保持兼容', () async {
    final client = _MutationApiClient(<String, dynamic>{
      'status': '1',
      'error_code': '0',
    });
    final api = MusicApi(client);

    await api.createPlaylist('正常歌单');
    await api.collectPlaylist(name: '正常收藏', globalCollectionId: 'gid-1');
    await api.deletePlaylist('123');

    expect(client.posts.map((call) => call.path).toList(), [
      '/playlist/create',
      '/playlist/add',
      '/playlist/del',
    ]);

    client.response = null;
    await api.deletePlaylist('124');
  });
}
