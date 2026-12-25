import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/models/rank_extras.dart';

void main() {
  group('parseRankVolResponse', () {
    test('解析 data.info 包裹的真实形态并映射期数参数', () {
      final result = parseRankVolResponse({
        'status': 1,
        'error_code': 0,
        'data': {
          'total': 3,
          'info': [
            {
              'rank_id': 6666,
              'rank_cid': 0,
              'vol': '0',
              'vol_name': '当前期',
              'vol_date': '2026-12-25',
              'is_current': 1,
            },
            {
              'rank_id': 6666,
              'rank_cid': 90001,
              'vol': '32',
              'vol_name': '第32期',
              'vol_date': '2026-12-18',
            },
            {
              'rank_id': 7001,
              'rank_cid': 7,
              'vol': '31',
              'vol_name': '第31期',
              'vol_date': '2026-12-11',
            },
          ],
        },
      });

      expect(result.failed, isFalse);
      expect(result.items.length, 3);

      final current = result.items[0];
      expect(current.rankId, 6666);
      expect(current.rankCid, 0);
      expect(current.isCurrent, isTrue);
      expect(current.displayTitle, '当前期');
      expect(current.date, '2026-12-25');
      expect(current.isBasePeriod(baseRankId: 6666, baseRankCid: 0), isTrue);
      expect(current.canSwitchFrom(baseRankId: 6666, baseRankCid: 0), isFalse);

      final byCid = result.items[1];
      expect(byCid.rankId, 6666);
      expect(byCid.rankCid, 90001);
      expect(byCid.resolveRankId(6666), 6666);
      expect(byCid.resolveRankCid(0), 90001);
      expect(byCid.canSwitchFrom(baseRankId: 6666, baseRankCid: 0), isTrue);
      expect(byCid.isBasePeriod(baseRankId: 6666, baseRankCid: 0), isFalse);
      expect(byCid.canSelect(baseRankId: 6666, baseRankCid: 0), isTrue);

      final byId = result.items[2];
      expect(byId.rankId, 7001);
      expect(byId.rankCid, 7);
      expect(byId.resolveRankId(6666), 7001);
      expect(byId.canSwitchFrom(baseRankId: 6666, baseRankCid: 0), isTrue);
    });

    test('兼容 camelCase 字段与由 vol 兜底生成标题', () {
      final result = parseRankVolResponse({
        'status': 200,
        'errCode': '0',
        'data': {
          'volList': [
            {
              'rankId': '7777',
              'rankCid': '8888',
              'vol': 32,
              'vol_date': 1766000000,
            },
            {
              'rank_id': 0,
              'volname': 'vol.31',
              'date': '2026-12-11',
            },
          ],
        },
      });

      expect(result.failed, isFalse);
      expect(result.items.length, 2);
      final first = result.items[0];
      expect(first.rankId, 7777);
      expect(first.rankCid, 8888);
      expect(first.displayTitle, '第32期');
      expect(first.date, isNotNull);
      expect(first.date!, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
      final second = result.items[1];
      expect(second.rankId, isNull);
      expect(second.displayTitle, 'vol.31');
      expect(second.date, '2026-12-11');
      expect(second.canSelect(baseRankId: 6666, baseRankCid: 0), isFalse);
    });

    test('只有展示字段没有区分参数时不可切换', () {
      final result = parseRankVolResponse({
        'status': 1,
        'data': [
          {'vol': '1', 'vol_name': '第1期', 'vol_date': '2026-01-01'},
          {'vol': '2', 'vol_name': '第2期', 'vol_date': '2026-01-08'},
        ],
      });
      expect(result.failed, isFalse);
      expect(result.items.length, 2);
      for (final item in result.items) {
        expect(item.hasExplicitTarget, isFalse);
        expect(item.canSwitchFrom(baseRankId: 6666, baseRankCid: 0), isFalse);
        expect(item.canSelect(baseRankId: 6666, baseRankCid: 0), isFalse);
      }
    });

    test('失败信封返回 failed 而不当作空列表', () {
      for (final envelope in [
        {'status': 0, 'err_code': 40001, 'error': '参数错误'},
        {'status': 500, 'error_code': 500, 'msg': '服务异常'},
        {'errcode': '7', 'errmsg': '风控拦截'},
      ]) {
        final result = parseRankVolResponse(envelope);
        expect(result.failed, isTrue, reason: envelope.toString());
        expect(result.items, isEmpty);
        expect(result.message, isNotNull);
      }
    });

    test('成功空列表不算失败', () {
      final result = parseRankVolResponse({
        'status': 1,
        'error_code': 0,
        'data': {'info': []},
      });
      expect(result.failed, isFalse);
      expect(result.items, isEmpty);
    });

    test('去重并忽略无展示字段且无参数的脏项', () {
      final result = parseRankVolResponse({
        'info': [
          {'rank_id': 1, 'rank_cid': 2, 'vol_name': 'A'},
          {'rank_id': 1, 'rank_cid': 2, 'vol_name': 'A duplicate'},
          {'foo': 'bar'},
          'invalid',
        ],
      });
      expect(result.items.length, 1);
      expect(result.items.single.displayTitle, 'A');
    });
  });

  group('parseRankInfoResponse / parseRankTopResponse', () {
    test('rankInfo 单对象 data 包裹解析', () {
      final meta = parseRankInfoResponse({
        'status': 1,
        'error_code': 0,
        'data': {
          'rankid': 6666,
          'rankname': '酷狗飙升榜',
          'intro': '全曲库热度涨幅榜',
          'update_frequency': '每天更新',
          'imgurl': 'https://x/cover_{size}.jpg',
          'song_total': '100',
          'update_time': '2026-12-25',
        },
      });
      expect(meta, isNotNull);
      expect(meta!.rankId, 6666);
      expect(meta.rankName, '酷狗飙升榜');
      expect(meta.intro, '全曲库热度涨幅榜');
      expect(meta.updateFrequency, '每天更新');
      expect(meta.updateDate, '2026-12-25');
      expect(meta.coverUrl, 'https://x/cover_480.jpg');
      expect(meta.songCount, 100);
      expect(meta.hasContent, isTrue);
    });

    test('rankInfo 兼容 info 列表嵌套与 camelCase、时间戳日期', () {
      final meta = parseRankInfoResponse({
        'data': {
          'info': [
            {
              'rankId': 8888,
              'rankName': 'TOP500',
              'description': '经典榜单',
              'updateFrequency': '每周四',
              'publishDate': 1700000000,
            },
          ],
        },
      });
      expect(meta, isNotNull);
      expect(meta!.rankId, 8888);
      expect(meta.rankName, 'TOP500');
      expect(meta.intro, '经典榜单');
      expect(meta.updateFrequency, '每周四');
      expect(meta.updateDate, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    });

    test('rankInfo 失败信封或空数据返回 null', () {
      expect(
        parseRankInfoResponse({'status': 0, 'err_code': 40001, 'error': 'x'}),
        isNull,
      );
      expect(parseRankInfoResponse({'status': 1, 'data': {}}), isNull);
      expect(parseRankInfoResponse(null), isNull);
    });

    test('rankTop 递归解析 info/children，并支持 rankId 与同名匹配', () {
      final metas = parseRankTopResponse({
        'status': 1,
        'data': {
          'info': [
            {
              'rankid': 6666,
              'rankname': '酷狗飙升榜',
              'intro': '飙升介绍',
              'children': [
                {
                  'rank_id': 7001,
                  'rank_name': '子榜A',
                  'update_frequency': '每日',
                },
              ],
            },
            {'rank_id': 8888, 'rank_name': '酷狗TOP500', 'intro': 'TOP介绍'},
          ],
        },
      });
      expect(metas.length, 3);
      expect(findRankTopMeta(metas, rankId: 8888)?.intro, 'TOP介绍');
      expect(
        findRankTopMeta(metas, rankId: 9999, rankName: '子榜A')?.rankId,
        7001,
      );
      expect(findRankTopMeta(metas, rankId: 9999, rankName: '不存在'), isNull);
    });

    test('rankTop 失败信封返回空列表', () {
      expect(
        parseRankTopResponse({'status': 0, 'error_code': 1, 'error': 'err'}),
        isEmpty,
      );
      expect(parseRankTopResponse({'status': 1, 'data': {}}), isEmpty);
    });
  });

  test('RankHeaderMeta.mergeFallback 以主信息优先并补全缺失字段', () {
    const primary = RankHeaderMeta(
      rankId: 6666,
      rankName: '飙升榜',
      intro: '',
      updateFrequency: '每日更新',
    );
    const fallback = RankHeaderMeta(
      rankId: 6666,
      rankName: '其他名',
      intro: '来自 rankTop 的简介',
      updateFrequency: '每周更新',
      updateDate: '2026-12-25',
      coverUrl: 'https://x/b.jpg',
      songCount: 100,
    );
    final merged = primary.mergeFallback(fallback);
    expect(merged.rankName, '飙升榜');
    expect(merged.intro, '来自 rankTop 的简介');
    expect(merged.updateFrequency, '每日更新');
    expect(merged.updateDate, '2026-12-25');
    expect(merged.coverUrl, 'https://x/b.jpg');
    expect(merged.songCount, 100);
    expect(primary.mergeFallback(null).intro, '');
  });

  group('真实往期结构与 rankCid 依据', () {
    test('年份分组 info[].vols[]：volid 映射为切期 rankCid，日期规范化', () {
      // 字段形态来自公开旧版 /api/v3/rank/vol 实测（rankid=6666）：
      // data.info[].vols[] = {volid, volname, voltitle, volname2, voltime, outer_text}。
      final result = parseRankVolResponse({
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
          {
            'year': 2025,
            'vols': [
              {
                'volname2': '1月2日',
                'volid': 213449,
                'voltitle': '200期',
                'voltime': '2025-01-02 08:30:00',
                'volname': '200期',
              },
            ],
          },
        ],
      });
      expect(result.failed, isFalse);
      expect(result.items.length, 3);
      final current = result.items[0];
      expect(current.rankCid, 241087);
      expect(current.rankId, isNull, reason: '往期项未给 rank_id 时沿用榜单自身 rankId');
      expect(current.displayTitle, '359期');
      expect(current.date, '2026-12-25');
      expect(current.resolveRankId(6666), 6666);
      expect(current.resolveRankCid(0), 241087);
      expect(current.isBasePeriod(baseRankId: 6666, baseRankCid: 241087), isTrue);
      expect(current.canSwitchFrom(baseRankId: 6666, baseRankCid: 241087), isFalse);

      final previous = result.items[1];
      expect(previous.rankCid, 239264);
      expect(previous.displayTitle, '358期');
      expect(previous.date, '2026-12-24');
      expect(previous.resolveRankId(6666), 6666);
      expect(previous.resolveRankCid(241087), 239264);
      expect(
        previous.canSwitchFrom(baseRankId: 6666, baseRankCid: 241087),
        isTrue,
      );
      expect(
        previous.isBasePeriod(baseRankId: 6666, baseRankCid: 241087),
        isFalse,
      );
      expect(result.items[2].rankCid, 213449);
      expect(result.items[2].date, '2025-01-02');
    });

    test('年份分组套在 data 包裹下与 MusicApi 包裹后的 data 列表均可解析', () {
      final viaDataList = parseRankVolResponse({
        'data': [
          {
            'year': 2026,
            'vols': [
              {'volid': 239264, 'volname': '358期', 'voltime': '2026-12-24 08:30:00'},
            ],
          },
        ],
      });
      expect(viaDataList.items.single.rankCid, 239264);
      expect(viaDataList.items.single.displayTitle, '358期');

      final wrapped = parseRankVolResponse({
        'data': {'info': [{'vols': [{'volid': 241087, 'volname': '359期'}]}]},
      });
      expect(wrapped.items.single.rankCid, 241087);
    });

    test('响应根同时带 rank_id/rank_cid 与 info 列表时优先展开列表而非误当单条', () {
      final result = parseRankVolResponse({
        'rank_id': 6666,
        'rank_cid': 241087,
        'info': [
          {'volid': 239264, 'volname': '358期'},
          {'volid': 237422, 'volname': '357期'},
        ],
      });
      expect(result.items.length, 2);
      expect(result.items[0].displayTitle, '358期');
      expect(result.items[0].rankCid, 239264);
      expect(result.items[0].rankId, isNull);
    });

    test('rankInfo 解析 rank_cid 并合并到 RankHeaderMeta', () {
      final meta = parseRankInfoResponse({
        'rankid': 6666,
        'rank_cid': 239264,
        'rankname': '酷狗飙升榜',
        'intro': '第358期简介',
        'update_frequency': '每天更新',
      });
      expect(meta, isNotNull);
      expect(meta!.rankId, 6666);
      expect(meta.rankCid, 239264);
      const fallback = RankHeaderMeta(rankCid: 241087, songCount: 100);
      final merged = const RankHeaderMeta(rankId: 6666).mergeFallback(fallback);
      expect(merged.rankCid, 241087);
      expect(merged.songCount, 100);
    });

    test('findRankTopMeta 支持 rankCid 精确匹配且不跨期回退', () {
      final metas = parseRankTopResponse({
        'info': [
          {
            'rankid': 6666,
            'rank_cid': 241087,
            'rankname': '酷狗飙升榜',
            'intro': '当前期简介',
          },
          {
            'rankid': 6666,
            'rank_cid': 239264,
            'rankname': '酷狗飙升榜',
            'intro': '历史期简介',
          },
        ],
      });
      expect(metas.length, 2);
      expect(metas[0].rankCid, 241087);
      // 历史期按 rankCid 精确命中，未命中不按 rankId/名称回退。
      expect(
        findRankTopMeta(
          metas,
          rankId: 0,
          rankCid: 239264,
          allowNameFallback: false,
        )?.intro,
        '历史期简介',
      );
      expect(
        findRankTopMeta(
          metas,
          rankId: 0,
          rankCid: 999999,
          allowNameFallback: false,
        ),
        isNull,
      );
      // 当前期传 rankId + rankCid：rank_cid 不同的条目不会按 rankId 命中。
      expect(
        findRankTopMeta(metas, rankId: 6666, rankCid: 239264)?.intro,
        '历史期简介',
      );
      expect(
        findRankTopMeta(metas, rankId: 6666, rankCid: 241087)?.intro,
        '当前期简介',
      );
    });

    test('RankCategory 解析 rank_cid / 缓存往返 / 旧缓存缺省为 0', () {
      final rank = RankCategory.fromJson({
        'rankid': 6666,
        'rankname': '酷狗飙升榜',
        'rank_cid': '241087',
        'ranktype': 2,
      });
      expect(rank.rankId, 6666);
      expect(rank.rankCid, 241087);
      final cached = RankCategory.fromCache(rank.toCache());
      expect(cached.rankCid, 241087);

      final camel = RankCategory.fromJson({
        'rank_id': 8888,
        'rank_name': 'TOP500',
        'rankCid': 241089,
      });
      expect(camel.rankId, 8888);
      expect(camel.rankName, 'TOP500');
      expect(camel.rankCid, 241089);

      final legacy = RankCategory.fromJson({'rankid': 1, 'rankname': '旧榜'});
      expect(legacy.rankCid, 0);
      final legacyCache = RankCategory.fromCache({
        'rankId': 1,
        'rankName': '旧榜',
      });
      expect(legacyCache.rankCid, 0);
    });
  });
}
