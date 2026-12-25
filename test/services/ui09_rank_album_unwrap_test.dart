import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client.dart';
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/models/album_extras.dart';
import 'package:shiyin_music/models/rank_extras.dart';
import 'package:shiyin_music/services/music_api.dart';

/// 模拟 RustApiClient._request：引擎返回原始 JSON 字符串后 jsonDecode 并走
/// 真实 unwrapData（成功信封解包 data，失败信封原样保留）。
class _UnwrapFakeClient implements ApiClientInterface {
  _UnwrapFakeClient(this.rawByPath);

  final Map<String, dynamic> rawByPath;
  final List<Map<String, Object?>> requests = [];

  @override
  String? token;
  @override
  String? t1;
  @override
  String? sessionId;

  dynamic _respond(String path, Map<String, Object?> query) {
    requests.add({'path': path, ...query});
    final raw = rawByPath[path];
    if (raw == null) {
      throw ApiException('no fixture for $path', statusCode: 404);
    }
    return unwrapData(jsonDecode(jsonEncode(raw)));
  }

  @override
  Future<dynamic> get(
    String path, [
    Map<String, Object?> query = const {},
  ]) async => _respond(path, query);

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) async => _respond(path, query);

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async => _respond(path, query);

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async => _respond(path, query);

  @override
  void close() {}
}

Map<String, dynamic> _volSuccessEnvelope() => {
  'status': 1,
  'error_code': 0,
  'data': {
    'timestamp': 1798168997,
    'info': [
      {
        'year': 2026,
        'vols': [
          {
            'volname2': '12月25日',
            'volid': 241087,
            'voltitle': '359期',
            'voltime': '2026-12-25 08:30:00',
            'volname': '359期',
            'outer_text': '2026-12-25 更新',
          },
          {
            'volname2': '12月24日',
            'volid': 239264,
            'voltitle': '358期',
            'voltime': '2026-12-24 08:30:00',
            'volname': '358期',
            'outer_text': '2026-12-24 更新',
          },
        ],
      },
    ],
  },
};

void main() {
  group('MusicApi + 真实 unwrapData 解包链路', () {
    test('rankVol：成功信封解包为裸 Map，年份分组 volid 解析为切期 rankCid', () async {
      final client = _UnwrapFakeClient({'/rank/vol': _volSuccessEnvelope()});
      final api = MusicApi(client);

      final raw = await api.rankVol(rankId: 6666, rankCid: 241087);

      expect(client.requests.single['path'], '/rank/vol');
      expect(client.requests.single['rank_id'], 6666);
      expect(client.requests.single['rank_cid'], 241087);
      // unwrapData 把 data 解包为 Map；_asRawMap 对 Map 原样透传。
      expect(raw.containsKey('info'), isTrue);
      expect(raw.containsKey('status'), isFalse);

      final result = parseRankVolResponse(raw);
      expect(result.failed, isFalse);
      expect(result.items.length, 2);
      expect(result.items[0].rankCid, 241087);
      expect(result.items[0].displayTitle, '359期');
      expect(result.items[0].date, '2026-12-25');
      expect(
        result.items[0].isBasePeriod(baseRankId: 6666, baseRankCid: 241087),
        isTrue,
      );
      expect(result.items[1].rankCid, 239264);
      expect(
        result.items[1].canSwitchFrom(baseRankId: 6666, baseRankCid: 241087),
        isTrue,
      );
      expect(result.items[1].resolveRankId(6666), 6666);
      expect(result.items[1].resolveRankCid(241087), 239264);
    });

    test('rankVol：失败信封不被 unwrapData 展平，解析为 failed 而非空列表', () async {
      final client = _UnwrapFakeClient({
        '/rank/vol': {
          'status': 0,
          'err_code': 40001,
          'error': '榜单期数不可用',
          'data': <String, dynamic>{},
        },
      });
      final api = MusicApi(client);

      final raw = await api.rankVol(rankId: 6666, rankCid: 241087);
      expect(raw['status'], 0);
      expect(raw['err_code'], 40001);

      final result = parseRankVolResponse(raw);
      expect(result.failed, isTrue);
      expect(result.message, '榜单期数不可用');
      expect(result.items, isEmpty);
    });

    test('rankVol：data 为裸列表时 _asRawMap 包成 data 列表并可解析', () async {
      final client = _UnwrapFakeClient({
        '/rank/vol': {
          'status': 1,
          'data': [
            {
              'rank_id': 6666,
              'rank_cid': 239264,
              'vol_name': '358期',
              'vol_date': '2026-12-24',
            },
          ],
        },
      });
      final api = MusicApi(client);

      final raw = await api.rankVol(rankId: 6666);
      expect(raw['data'], isA<List<dynamic>>());
      final result = parseRankVolResponse(raw);
      expect(result.items.single.rankCid, 239264);
      expect(result.items.single.displayTitle, '358期');
    });

    test('rankInfo：成功信封解包后解析 rank_cid/intro，data 列表包裹同样可读', () async {
      final client = _UnwrapFakeClient({
        '/rank/info': {
          'status': 1,
          'error_code': 0,
          'data': {
            'rankid': 6666,
            'rank_cid': 241087,
            'rankname': '酷狗飙升榜',
            'intro': '全曲库热度涨幅榜',
            'update_frequency': '每天更新',
            'update_date': '2026-12-25',
          },
        },
      });
      final api = MusicApi(client);

      final raw = await api.rankInfo(rankId: 6666, rankCid: 241087);
      expect(client.requests.single['rankid'], 6666);
      expect(client.requests.single['rank_cid'], 241087);
      expect(raw.containsKey('status'), isFalse);

      final meta = parseRankInfoResponse(raw);
      expect(meta, isNotNull);
      expect(meta!.rankId, 6666);
      expect(meta.rankCid, 241087);
      expect(meta.rankName, '酷狗飙升榜');
      expect(meta.intro, '全曲库热度涨幅榜');
      expect(meta.updateDate, '2026-12-25');

      client.rawByPath['/rank/info'] = {
        'status': 1,
        'data': [
          {'rankid': 6666, 'rank_cid': 239264, 'intro': '列表形态简介'},
        ],
      };
      final listRaw = await api.rankInfo(rankId: 6666, rankCid: 239264);
      expect(listRaw['data'], isA<List<dynamic>>());
      final listMeta = parseRankInfoResponse(listRaw);
      expect(listMeta?.rankCid, 239264);
      expect(listMeta?.intro, '列表形态简介');
    });

    test('albumInfo：成功信封解包后解析专辑字段/曲目，data 列表与失败信封均可识别', () async {
      final client = _UnwrapFakeClient({
        '/album': {
          'status': 1,
          'error_code': 0,
          'data': {
            'album_id': '123456',
            'album_name': '范特西',
            'author_name': '周杰伦',
            'author_id': '3520',
            'publish_date': '2001-09-14',
            'language': '国语',
            'company': '阿尔发音乐',
            'intro': '一张跨时代的专辑。',
            'songs': [
              {
                'hash': 'hash_keai',
                'audio_name': '可爱女人',
                'author_name': '周杰伦',
                'album_audio_id': '10001',
              },
            ],
          },
        },
      });
      final api = MusicApi(client);

      final raw = await api.albumInfo('123456');
      expect(client.requests.single['path'], '/album');
      expect(client.requests.single['album_id'], '123456');
      expect(raw['album_name'], '范特西');
      expect(raw.containsKey('status'), isFalse);

      final parsed = parseAlbumInfoResponse(raw);
      expect(parsed.failed, isFalse);
      final info = parsed.info!;
      expect(info.id, '123456');
      expect(info.name, '范特西');
      expect(info.artistName, '周杰伦');
      expect(info.artistId, '3520');
      expect(info.publishDate, '2001-09-14');
      expect(info.language, '国语');
      expect(info.company, '阿尔发音乐');
      expect(info.intro, '一张跨时代的专辑。');
      expect(info.songs.single.hash, 'hash_keai');
      expect(info.songs.single.title, '可爱女人');

      // data 为列表：unwrapData 返回裸 List → _asRawMap 包成 {'data': [...]}。
      client.rawByPath['/album'] = {
        'status': 1,
        'data': [
          {'album_id': '1', 'album_name': '列表包裹专辑'},
        ],
      };
      final listRaw = await api.albumInfo('1');
      expect(listRaw['data'], isA<List<dynamic>>());
      expect(parseAlbumInfoResponse(listRaw).info?.name, '列表包裹专辑');

      // 失败信封：保持 status/错误码，解析为 failed 而不是空数据。
      client.rawByPath['/album'] = {
        'status': 0,
        'err_code': 40001,
        'error': '专辑不存在',
        'data': <String, dynamic>{},
      };
      final failedRaw = await api.albumInfo('404');
      final failed = parseAlbumInfoResponse(failedRaw);
      expect(failed.failed, isTrue);
      expect(failed.info, isNull);
    });

    test('albumShop：成功信封解包后解析 album_list，data 列表与失败信封均可识别', () async {
      final client = _UnwrapFakeClient({
        '/album/shop': {
          'status': 1,
          'error_code': 0,
          'data': {
            'album_list': [
              {
                'album_name': '新碟一',
                'singer_name': '歌手A',
                'media_id': 88001,
                'topic_id': 66,
                'pic': 'https://x/1_{size}.jpg',
                'price': 1200,
                'buy_num': 321,
              },
            ],
          },
        },
      });
      final api = MusicApi(client);

      final raw = await api.albumShop();
      expect(client.requests.single['path'], '/album/shop');
      expect(raw.containsKey('album_list'), isTrue);
      expect(raw.containsKey('status'), isFalse);

      final parsed = parseAlbumShopResponse(raw);
      expect(parsed.failed, isFalse);
      final album = parsed.items.single;
      expect(album.albumId, '88001');
      expect(album.name, '新碟一');
      expect(album.artistName, '歌手A');
      expect(album.coverUrl, 'https://x/1_480.jpg');
      expect(album.priceText, '¥12');
      expect(album.buyNum, 321);

      // data 为列表：_asRawMap 包成 {'data': [...]}。
      client.rawByPath['/album/shop'] = {
        'status': 1,
        'data': [
          {'album_name': '列表新碟', 'singer_name': '歌手B', 'media_id': 2},
        ],
      };
      final listRaw = await api.albumShop();
      expect(listRaw['data'], isA<List<dynamic>>());
      expect(parseAlbumShopResponse(listRaw).items.single.name, '列表新碟');

      // 失败信封。
      client.rawByPath['/album/shop'] = {
        'status': 0,
        'err_code': 40003,
        'error': '唱片店维护中',
        'data': <String, dynamic>{},
      };
      final failed = parseAlbumShopResponse(await api.albumShop());
      expect(failed.failed, isTrue);
      expect(failed.message, '唱片店维护中');
      expect(failed.items, isEmpty);
    });
  });
}
