// Raw 数组响应回归：真实通道会把 {status, data:[...]} 解包成裸 List，
// MusicApi 透传方法必须把数组保留在 {'data': raw} 中，而不是被 asMap 丢空。
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';

class _ListClient extends Fake implements ApiClientInterface {
  _ListClient(this.response);

  final Object? response;
  final requested = <String>[];

  @override
  String? token;

  @override
  String? t1;

  @override
  String? sessionId;

  @override
  Future<dynamic> get(String path, [Map<String, Object?> query = const {}]) async {
    requested.add(path);
    return response;
  }

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) async {
    return get(path, query);
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    requested.add(path);
    return response;
  }

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    return post(path, query: query, body: body);
  }

  @override
  void close() {}
}

void main() {
  group('MusicApi Raw 数组响应归一化', () {
    test('音频/媒体/发现/青春透传接口保留裸数组', () async {
      final list = [
        {'id': 1, 'name': 'a'},
        {'id': 2, 'name': 'b'},
      ];
      final client = _ListClient(list);
      final api = MusicApi(client);

      final results = await Future.wait([
        api.privilegeLite('hash'),
        api.audioImages('hash'),
        api.videoDetail('vid'),
        api.yueku(),
        api.youthChannelAll(),
        api.everydayStyleRecommend(),
      ]);
      for (final json in results) {
        expect(json['data'], list);
      }
      expect(client.requested, containsAll(['/privilege/lite', '/images/audio', '/video/detail', '/yueku', '/youth/channel/all']));
    });

    test('Map 响应原样透传不受影响', () async {
      final map = {
        'info': [
          {'hash': 'h1'},
        ],
        'total': 1,
      };
      final client = _ListClient(map);
      final api = MusicApi(client);

      final json = await api.audioImages('h1');
      expect(json, map);
      expect(json.containsKey('data'), isFalse);
    });
  });
}
