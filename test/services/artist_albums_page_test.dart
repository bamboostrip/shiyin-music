// 歌手专辑分页接口（上游 #188 / ddaed139）：分页结束由 total / extra.page_total
// 判定，不能用过滤后的条目数猜，避免缺 album_id 的脏数据把下一页截断。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';

class _FakeEnvelopeClient implements ApiClientInterface {
  _FakeEnvelopeClient(this.response);

  dynamic response;
  final List<Map<String, Object?>> envelopeCalls = [];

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
  ]) async => throw UnimplementedError('应走 getEnvelope');

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) async {
    envelopeCalls.add({...query});
    return response;
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async => throw UnimplementedError();

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async => throw UnimplementedError();

  @override
  void close() {}
}

Map<String, dynamic> _album(int id) => {
  'album_id': id,
  'album_name': '专辑$id',
  'sizable_cover': 'https://example.com/$id.jpg',
};

void main() {
  group('MusicApi.artistAlbumsPage', () {
    test('用 total 判定分页并过滤缺 album_id 的脏数据（不提前截断）', () async {
      final dirty = <String, dynamic>{'album_name': '无 ID 专辑'};
      final client = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'info': [dirty, for (var i = 1; i <= 29; i++) _album(i)],
        'total': 31,
      });
      final api = MusicApi(client);

      final first = await api.artistAlbumsPage('123', page: 1, pageSize: 30);

      expect(client.envelopeCalls.single['id'], '123');
      expect(client.envelopeCalls.single['page'], 1);
      expect(client.envelopeCalls.single['pagesize'], 30);
      expect(client.envelopeCalls.single['sort'], 'new');
      expect(first.albums.length, 29, reason: '缺 album_id 的脏数据被过滤');
      expect(first.total, 31);
      expect(first.hasMore, isTrue, reason: '过滤后 29 条但 total=31，仍有下一页');

      final last = await api.artistAlbumsPage('123', page: 2, pageSize: 30);
      expect(last.hasMore, isFalse);
    });

    test('extra.page_total 优先于 total', () async {
      final client = _FakeEnvelopeClient({
        'info': [_album(1)],
        'total': 100,
        'extra': {'page_total': 2},
      });
      final api = MusicApi(client);

      final page2 = await api.artistAlbumsPage('123', page: 2, pageSize: 10);
      expect(page2.hasMore, isFalse);

      final page1 = await api.artistAlbumsPage('123', page: 1, pageSize: 10);
      expect(page1.hasMore, isTrue);
    });

    test('没有分页元数据时按过滤前的原始条目数判满页', () async {
      final dirty = <String, dynamic>{'album_name': '无 ID 专辑'};
      final client = _FakeEnvelopeClient({
        'info': [dirty, for (var i = 1; i <= 29; i++) _album(i)],
      });
      final api = MusicApi(client);

      final page = await api.artistAlbumsPage('123', page: 1, pageSize: 30);
      expect(page.albums.length, 29);
      expect(page.hasMore, isTrue, reason: '原始 30 条满页，脏数据不应导致提前结束');
    });

    test('真实信封（data 包裹列表与分页元数据）也能正确解析', () async {
      final client = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'data': {
          'info': [_album(1), _album(2)],
          'total': 25,
          'extra': {'page_total': 3},
        },
      });
      final api = MusicApi(client);

      final page1 = await api.artistAlbumsPage('123', page: 1, pageSize: 10);
      expect(page1.albums.map((a) => a.id), ['1', '2']);
      expect(page1.total, 25);
      expect(page1.hasMore, isTrue, reason: 'page 1 < extra.page_total=3');

      final page3 = await api.artistAlbumsPage('123', page: 3, pageSize: 10);
      expect(page3.hasMore, isFalse);
    });

    test('data 直接是列表、total 在信封同级时仍按 total 判定', () async {
      final client = _FakeEnvelopeClient({
        'status': 1,
        'error_code': 0,
        'data': [_album(1)],
        'total': 25,
      });
      final api = MusicApi(client);

      final page1 = await api.artistAlbumsPage('123', page: 1, pageSize: 10);
      expect(page1.albums.map((a) => a.id), ['1']);
      expect(page1.total, 25);
      expect(page1.hasMore, isTrue, reason: '1 * 10 < total=25');

      final page3 = await api.artistAlbumsPage('123', page: 3, pageSize: 10);
      expect(page3.hasMore, isFalse);
    });

    test('artistAlbums 便捷方法委托 artistAlbumsPage 并返回专辑列表', () async {
      final client = _FakeEnvelopeClient({
        'list': [_album(7), _album(8)],
        'total': 2,
      });
      final api = MusicApi(client);

      final albums = await api.artistAlbums('123', page: 1, pageSize: 20);

      expect(albums.map((a) => a.id), ['7', '8']);
      expect(client.envelopeCalls.single['pagesize'], 20);
    });
  });
}
