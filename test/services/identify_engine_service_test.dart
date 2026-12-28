import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/services/identify_service.dart';
import 'package:shiyin_music/services/music_api.dart';

/// 假 MusicApi：audioMatch 回放预置响应并记录 PCM；songUrl 按 hash 回放
/// 可播性，未登记的 hash 抛错（模拟探测失败）。
class _FakeMusicApi extends Fake implements MusicApi {
  _FakeMusicApi({
    this.response = const <String, dynamic>{},
    this.error,
    this.urlResponses,
    this.urlErrors,
  });

  Map<String, dynamic> response;
  Object? error;
  Map<String, Map<String, dynamic>>? urlResponses;
  Map<String, Object>? urlErrors;
  final List<List<int>> pcms = [];
  final List<String> probedHashes = [];
  int audioMatchCalls = 0;

  @override
  Future<Map<String, dynamic>> audioMatch(List<int> pcm) async {
    audioMatchCalls++;
    pcms.add(List<int>.of(pcm));
    final err = error;
    if (err != null) throw err;
    return response;
  }

  @override
  Future<PlayUrl> songUrl(
    Song song, {
    AudioQuality quality = AudioQuality.standard,
    bool hashOnly = false,
  }) async {
    probedHashes.add(song.hash);
    final probeError = urlErrors?[song.hash];
    if (probeError != null) throw probeError;
    final resp = urlResponses?[song.hash];
    if (resp == null) throw Exception('探测失败(测试模拟)');
    return PlayUrl.fromJson(resp);
  }
}

/// 假 ApiClientInterface：配合真实 MusicApi 验证 audioMatch 的 base64 编码、
/// _asRawMap 包装根数组以及 songUrl 死链探测全链路。
class _FakeAudioMatchClient implements ApiClientInterface {
  final List<String> postPaths = [];
  final List<String> getPaths = [];
  Map<String, Object?>? lastPostQuery;
  Map<String, Object?>? lastPostBody;
  Object? audioMatchResponse;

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
    getPaths.add(path);
    if (path == '/song/url') {
      final hash = query['hash']?.toString() ?? '';
      return <String, dynamic>{
        'url': <String>['http://cdn.example/$hash.mp3'],
        'priv_status': 0,
        'hash': hash,
      };
    }
    throw UnimplementedError('测试未登记的 GET: $path');
  }

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    postPaths.add(path);
    lastPostQuery = query;
    lastPostBody = body;
    if (path == '/audio/match') return audioMatchResponse;
    throw UnimplementedError('测试未登记的 POST: $path');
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

void main() {
  group('identifyWithApi（engine audioMatch 路径）', () {
    test('PCM 原样传入 audioMatch，容错解析上游字段并映射/排序/去重', () async {
      final pcm = <int>[1, 2, 3, 4];
      final api = _FakeMusicApi(
        response: <String, dynamic>{
          'status': 1,
          'data': <dynamic>[
            <String, dynamic>{
              'hash': 'aaa',
              'songname': '歌B',
              'singername': '歌手B',
              'album_audio_id': 222,
              'album_id': 'alb2',
              'albumname': '专辑B',
              'sizable_cover': 'http://c/b.jpg',
              'timelength': 210000,
              'dist': '0.20',
              'hash_320': 'aaa320',
              'hash_flac': 'aaaf',
            },
            <String, dynamic>{
              'hash': 'bbb',
              'songname': '歌A',
              'mixsongid': 111,
              'dist': 0.1,
              'timelength': 180000,
              'album': [
                <String, dynamic>{'albumname': '专辑A', 'img': 'stdmusic/a.jpg'},
              ],
              'authors': [
                <String, dynamic>{'author_name': '作者A'},
              ],
            },
            <String, dynamic>{'songname': '坏数据(无 hash)'},
            'not a map',
          ],
        },
        urlResponses: <String, Map<String, dynamic>>{
          'aaa': <String, dynamic>{'url': <String>['http://cdn/aaa.mp3'], 'priv_status': 0},
          'bbb': <String, dynamic>{'url': <String>['http://cdn/bbb.mp3'], 'priv_status': 0},
        },
      );

      final matches = await IdentifyService.identifyWithApi(api, pcm);

      expect(api.audioMatchCalls, 1);
      expect(api.pcms.single, pcm, reason: 'PCM 必须原样传给 audioMatch');
      expect(matches.map((m) => m.song.hash).toList(), ['bbb', 'aaa']);

      final first = matches[0];
      expect(first.song.title, '歌A');
      expect(first.song.artist, '作者A', reason: 'authors 首项兜底歌手名');
      expect(first.song.id, '111', reason: 'mixsongid 数字转字符串兜底 id');
      expect(first.song.albumName, '专辑A', reason: 'album 首项兜底专辑名');
      expect(first.song.artists.single.name, '作者A');
      expect(first.song.duration, const Duration(milliseconds: 180000));
      expect(first.confidence, closeTo(0.9, 1e-9));

      final second = matches[1];
      expect(second.song.title, '歌B');
      expect(second.song.artist, '歌手B');
      expect(second.song.id, '222', reason: 'album_audio_id 数字转字符串');
      expect(second.song.albumId, 'alb2');
      expect(second.song.albumName, '专辑B');
      expect(second.song.coverUrl, 'http://c/b.jpg');
      expect(second.song.duration, const Duration(milliseconds: 210000));
      expect(second.confidence, closeTo(0.8, 1e-9));
    });

    test('支持单条 data 对象、包裹数组字段、单条根对象与 camelCase 字段', () {
      final single = IdentifyService.parseAudioMatch(<String, dynamic>{
        'status': 1,
        'data': <String, dynamic>{
          'hash_320': 'h320',
          'songName': '单曲',
          'author_name': '歌手C',
          'album': <String, dynamic>{'albumName': '某专辑', 'albumId': 'albX'},
          'dist': '0.3',
          'durationMs': '123000',
          'sizableCover': 'stdmusic/x.jpg',
        },
      });
      expect(single, hasLength(1));
      expect(single.single.hash, 'h320', reason: '无主 hash 时回退 hash_320');
      expect(single.single.name, '单曲');
      expect(single.single.singer, '歌手C');
      expect(single.single.albumName, '某专辑');
      expect(single.single.albumId, 'albX');
      expect(single.single.durationMs, 123000);
      expect(single.single.dist, closeTo(0.3, 1e-9));
      expect(single.single.cover, 'stdmusic/x.jpg');

      final wrapped = IdentifyService.parseAudioMatch(<String, dynamic>{
        'status': 1,
        'lists': <dynamic>[
          <String, dynamic>{'hash': 'w1', 'filename': '文件'},
        ],
      });
      expect(wrapped.single.hash, 'w1');
      expect(wrapped.single.name, '文件');

      final nested = IdentifyService.parseAudioMatch(<String, dynamic>{
        'data': <String, dynamic>{
          'songs': <dynamic>[
            <String, dynamic>{'hash': 'n1'},
          ],
        },
      });
      expect(nested.single.hash, 'n1');

      final root = IdentifyService.parseAudioMatch(<String, dynamic>{
        'hash': 'rootHash',
        'songname': '根候选',
        'status': 1,
        'error_code': 0,
      });
      expect(root.single.hash, 'rootHash');
      expect(root.single.name, '根候选');

      final normalized = IdentifyService.parseAudioMatch(<String, dynamic>{
        'data': <dynamic>[
          <String, dynamic>{
            'hash': 'c1',
            'hashFlac': 'f1',
            'albumAudioId': 9,
            'albumId': 8,
            'albumName': 'A',
            'duration': '120',
            'dist': '2.5',
          },
        ],
      });
      expect(normalized.single.hash, 'c1');
      expect(normalized.single.hashFlac, 'f1');
      expect(normalized.single.albumAudioId, '9');
      expect(normalized.single.albumId, '8');
      expect(normalized.single.albumName, 'A');
      expect(normalized.single.durationMs, 120);
      expect(normalized.single.dist, 1.0, reason: 'dist 超界钳制到 1.0');
    });

    test('成功空结果/缺失候选返回空列表，不探测死链', () async {
      for (final raw in <Map<String, dynamic>>[
        <String, dynamic>{},
        <String, dynamic>{'status': 1},
        <String, dynamic>{'status': 1, 'error_code': 0},
        <String, dynamic>{'status': 200, 'data': <dynamic>[]},
        <String, dynamic>{'status': 1, 'data': null},
        <String, dynamic>{'status': 1, 'data': ''},
        <String, dynamic>{'status': 1, 'data': <String, dynamic>{}},
        <String, dynamic>{'data': <dynamic>[]},
      ]) {
        expect(IdentifyService.parseAudioMatch(raw), isEmpty, reason: '响应: $raw');
      }

      final api = _FakeMusicApi(
        response: <String, dynamic>{'status': 1, 'error_code': 0, 'data': <dynamic>[]},
      );
      final matches = await IdentifyService.identifyWithApi(api, <int>[1, 2]);
      expect(matches, isEmpty);
      expect(api.audioMatchCalls, 1);
      expect(api.probedHashes, isEmpty);
    });

    test('失败信封抛 ApiException（含 status/错误码/error 文本与空 data 形态）', () async {
      final failures = <Map<String, dynamic>>[
        <String, dynamic>{'status': 0, 'err_code': 123, 'error': '风控拦截'},
        <String, dynamic>{'status': 0, 'errorCode': 20010},
        <String, dynamic>{'status': 0, 'data': <dynamic>[]},
        <String, dynamic>{'errcode': 40001, 'errmsg': '限流'},
        <String, dynamic>{'error': '服务异常'},
      ];
      for (final raw in failures) {
        expect(
          () => IdentifyService.parseAudioMatch(raw),
          throwsA(isA<ApiException>()),
          reason: '应识别为失败信封: $raw',
        );
      }

      final api = _FakeMusicApi(
        response: <String, dynamic>{'status': 0, 'err_code': 123, 'error': '风控拦截'},
      );
      await expectLater(
        IdentifyService.identifyWithApi(api, <int>[1, 2]),
        throwsA(isA<ApiException>()),
      );
      expect(api.probedHashes, isEmpty, reason: '失败信封不应进入死链探测');
    });

    test('audioMatch 传输异常原样上抛（不吞成空结果）', () async {
      final api = _FakeMusicApi(error: ApiException('请求超时', statusCode: 408));
      await expectLater(
        IdentifyService.identifyWithApi(api, <int>[1]),
        throwsA(isA<ApiException>()),
      );
    });

    test('死链候选被过滤，VIP 受限与探测异常候选保留', () async {
      final api = _FakeMusicApi(
        response: <String, dynamic>{
          'status': 1,
          'data': <dynamic>[
            <String, dynamic>{'hash': 'dead', 'songname': '死链', 'dist': 0.1},
            <String, dynamic>{'hash': 'vip', 'songname': 'VIP', 'dist': 0.2},
            <String, dynamic>{'hash': 'ok', 'songname': '可播', 'dist': 0.3},
            <String, dynamic>{'hash': 'probe-error', 'songname': '抖动', 'dist': 0.4},
          ],
        },
        urlResponses: <String, Map<String, dynamic>>{
          'dead': <String, dynamic>{'url': <String>[], 'priv_status': 0},
          'vip': <String, dynamic>{'url': <String>[], 'priv_status': 1},
          'ok': <String, dynamic>{'url': <String>['http://a/b.mp3'], 'priv_status': 0},
          // probe-error 未登记 → songUrl 抛错 → 按可播保留（不误杀）
        },
      );

      final matches = await IdentifyService.identifyWithApi(api, <int>[1]);
      expect(
        matches.map((m) => m.song.hash).toList(),
        ['vip', 'ok', 'probe-error'],
      );
      expect(
        api.probedHashes.toSet(),
        {'dead', 'vip', 'ok', 'probe-error'},
      );
    });

    test('songUrl 抛确定性无源异常时按死链过滤，普通探测异常仍保留', () async {
      final api = _FakeMusicApi(
        response: <String, dynamic>{
          'status': 1,
          'data': <dynamic>[
            <String, dynamic>{'hash': 'denied', 'songname': '不放行', 'dist': 0.1},
            <String, dynamic>{'hash': 'probe-error', 'songname': '抖动', 'dist': 0.2},
            <String, dynamic>{'hash': 'ok', 'songname': '可播', 'dist': 0.3},
          ],
        },
        urlResponses: <String, Map<String, dynamic>>{
          'ok': <String, dynamic>{'url': <String>['http://a/ok.mp3'], 'priv_status': 0},
        },
        urlErrors: <String, Object>{
          'denied': const NoPlayableSourceException('这首歌当前不可播放'),
        },
      );

      final matches = await IdentifyService.identifyWithApi(api, <int>[1]);
      expect(matches.map((m) => m.song.hash).toList(), ['probe-error', 'ok']);
    });

    test('重复 hash 去重，保留置信度最高（dist 最小）的候选', () async {
      final api = _FakeMusicApi(
        response: <String, dynamic>{
          'status': 1,
          'data': <dynamic>[
            <String, dynamic>{'hash': 'dup', 'songname': '远', 'dist': 0.8},
            <String, dynamic>{'hash': 'dup', 'songname': '近', 'dist': 0.2},
            <String, dynamic>{'hash': 'other', 'songname': '其他', 'dist': 0.5},
          ],
        },
        urlResponses: <String, Map<String, dynamic>>{
          'dup': <String, dynamic>{'url': <String>['http://a/dup.mp3'], 'priv_status': 0},
          'other': <String, dynamic>{'url': <String>['http://a/o.mp3'], 'priv_status': 0},
        },
      );

      final matches = await IdentifyService.identifyWithApi(api, <int>[1]);
      expect(matches.map((m) => m.song.hash).toList(), ['dup', 'other']);
      expect(matches.first.song.title, '近');
      expect(matches.first.confidence, closeTo(0.8, 1e-9));
    });

    test('脏数据/非法字段不抛异常：缺 hash 跳过，dist 缺失按最差 1.0', () {
      final items = IdentifyService.parseAudioMatch(<String, dynamic>{
        'status': 1,
        'data': <dynamic>[
          null,
          'x',
          42,
          <dynamic>[],
          <String, dynamic>{'songname': '无 hash'},
          <String, dynamic>{'hash': 'h1', 'dist': 'abc', 'timelength': 'bad'},
        ],
      });
      expect(items, hasLength(1));
      expect(items.single.hash, 'h1');
      expect(items.single.dist, 1.0);
      expect(items.single.durationMs, 0);
    });

    test('真实 MusicApi.audioMatch：POST /audio/match query 为 base64 pcm，根数组包装后可解析', () async {
      final client = _FakeAudioMatchClient()
        ..audioMatchResponse = <dynamic>[
          <String, dynamic>{
            'hash': 'root-array-hash',
            'songname': '根数组候选',
            'singername': '歌手',
            'album_audio_id': 321,
            'dist': '0.25',
          },
        ];
      // 直接构造真实 MusicApi：不覆写 audioMatch，验证 base64 编码、_asRawMap
      // 把裸根数组包装成 {'data': [...]} 以及 songUrl 探测全链路。
      final api = MusicApi(client);
      final pcm = <int>[1, 2, 3, 4, 255];

      final matches = await IdentifyService.identifyWithApi(api, pcm);

      expect(client.postPaths, ['/audio/match']);
      expect(client.lastPostQuery, <String, Object?>{'pcm': base64Encode(pcm)});
      expect(client.lastPostBody, isNull);
      expect(client.getPaths, ['/song/url']);
      expect(matches, hasLength(1));
      expect(matches.single.song.hash, 'root-array-hash');
      expect(matches.single.song.title, '根数组候选');
      expect(matches.single.song.id, '321');
      expect(matches.single.confidence, closeTo(0.75, 1e-9));
    });

    test('Uint8List PCM 可直接传给 identifyWithApi', () async {
      final api = _FakeMusicApi(
        response: <String, dynamic>{
          'status': 1,
          'data': <dynamic>[
            <String, dynamic>{'hash': 'u1', 'dist': 0.5},
          ],
        },
        urlResponses: <String, Map<String, dynamic>>{
          'u1': <String, dynamic>{'url': <String>['http://a/u1.mp3'], 'priv_status': 0},
        },
      );
      final pcm = Uint8List.fromList(<int>[9, 8, 7]);
      final matches = await IdentifyService.identifyWithApi(api, pcm);
      expect(api.pcms.single, <int>[9, 8, 7]);
      expect(matches.single.song.hash, 'u1');
    });
  });
}
