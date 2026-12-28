import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client.dart' show ApiException;
import 'package:shiyin_music/core/api_client_interface.dart';
import 'package:shiyin_music/services/music_api.dart';

class _Call {
  _Call(this.method, this.path, this.query, this.body);

  final String method;
  final String path;
  final Map<String, Object?> query;
  final Map<String, Object?>? body;
}

class _RecordingClient implements ApiClientInterface {
  _RecordingClient(this.response);

  dynamic response;
  Object? error;
  final List<_Call> calls = [];

  @override
  String? token;
  @override
  String? t1;
  @override
  String? sessionId;

  Future<dynamic> _respond(
    String method,
    String path,
    Map<String, Object?> query,
    Map<String, Object?>? body,
  ) async {
    calls.add(
      _Call(
        method,
        path,
        Map<String, Object?>.of(query),
        body == null ? null : Map<String, Object?>.of(body),
      ),
    );
    final failure = error;
    if (failure != null) throw failure;
    return response;
  }

  @override
  Future<dynamic> get(String path, [Map<String, Object?> query = const {}]) =>
      _respond('GET', path, query, null);

  @override
  Future<dynamic> getEnvelope(
    String path, [
    Map<String, Object?> query = const {},
  ]) => _respond('GET_ENVELOPE', path, query, null);

  @override
  Future<dynamic> post(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => _respond('POST', path, query, body);

  @override
  Future<dynamic> postEnvelope(
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) => _respond('POST_ENVELOPE', path, query, body);

  @override
  void close() {}
}

Map<String, dynamic> _commentResponse(String content) => {
  'status': 1,
  'error_code': 0,
  'count': 1,
  'current_page': 1,
  'maxPage': 2,
  'list': [
    {
      'id': 1001,
      'content': content,
      'addtime': '2026-01-01',
      'user_name': '听众',
      'user_id': 7,
    },
  ],
};

void main() {
  group('歌曲评论接口', () {
    test('musicComments 保持既有路径/参数与解析行为', () async {
      final client = _RecordingClient(_commentResponse('原评论'));
      final api = MusicApi(client);

      final response = await api.musicComments('9001', page: 2, pageSize: 30);

      final call = client.calls.single;
      expect(call.method, 'GET');
      expect(call.path, '/comment/music');
      expect(call.query, {'mixsongid': '9001', 'page': 2, 'pagesize': 30});
      expect(response.list!.single.content, '原评论');

      client.response = {'status': 0, 'error_code': 30001, 'msg': '评论不可用'};
      await expectLater(
        api.musicComments('9001'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.message, 'message', contains('评论不可用'))
              .having((e) => e.statusCode, 'statusCode', 30001),
        ),
      );
    });

    test('musicMainComments 请求路径与 query（hash 可选）', () async {
      final client = _RecordingClient({
        'status': 1,
        'error_code': 0,
        'hot_word_list': [],
        'classify_list': [],
        'list': [],
      });
      final api = MusicApi(client);

      final result = await api.musicMainComments(
        '9001',
        hash: 'HASH_MAIN',
        page: 2,
        pageSize: 10,
      );

      expect(result['status'], 1);
      final call = client.calls.single;
      expect(call.method, 'GET');
      expect(call.path, '/comment/music/main');
      expect(call.query, {
        'mixsongid': '9001',
        'page': 2,
        'pagesize': 10,
        'show_classify': 1,
        'show_hotword_list': 1,
        'hash': 'HASH_MAIN',
      });

      await api.musicMainComments('9001');
      expect(client.calls.last.path, '/comment/music/main');
      expect(client.calls.last.query, {
        'mixsongid': '9001',
        'page': 1,
        'pagesize': 20,
        'show_classify': 1,
        'show_hotword_list': 1,
      });
    });

    test(
      'musicTopLikedComments / musicNewestComments 请求路径/query 与解析',
      () async {
        final client = _RecordingClient(_commentResponse('最热'));
        final api = MusicApi(client);

        final top = await api.musicTopLikedComments(
          '9002',
          hash: 'H2',
          childrenId: ' 240542217 ',
          page: 3,
          pageSize: 15,
        );
        expect(client.calls.last.method, 'GET');
        expect(client.calls.last.path, '/comment/music/topliked');
        expect(client.calls.last.query, {
          'mixsongid': '9002',
          'page': 3,
          'pagesize': 15,
          'hash': 'H2',
          'childrenid': '240542217',
        });
        expect(top.list!.single.content, '最热');
        expect(top.count, 1);
        expect(top.currentPage, 1);
        expect(top.maxPage, 2);

        await api.musicTopLikedComments('9002', childrenId: '   ');
        expect(client.calls.last.query, {
          'mixsongid': '9002',
          'page': 1,
          'pagesize': 20,
        });

        client.response = _commentResponse('最新');
        final newest = await api.musicNewestComments(
          '9003',
          childrenId: '240542218',
        );
        expect(client.calls.last.method, 'GET');
        expect(client.calls.last.path, '/comment/music/newest');
        expect(client.calls.last.query, {
          'mixsongid': '9003',
          'page': 1,
          'pagesize': 20,
          'childrenid': '240542218',
        });
        expect(newest.list!.single.content, '最新');

        // 空白 childrenId 不注入 query。
        await api.musicNewestComments('9003', childrenId: '   ');
        expect(client.calls.last.query, {
          'mixsongid': '9003',
          'page': 1,
          'pagesize': 20,
        });
      },
    );

    test(
      'musicTopLikedComments / musicNewestComments 失败信封抛 ApiException',
      () async {
        for (final path in ['topliked', 'newest']) {
          final client = _RecordingClient({
            'status': 0,
            'error_code': 30001,
            'message': '评论服务不可用',
          });
          final api = MusicApi(client);
          final future = path == 'topliked'
              ? api.musicTopLikedComments('9001')
              : api.musicNewestComments('9001');
          await expectLater(
            future,
            throwsA(
              isA<ApiException>()
                  .having((e) => e.message, 'message', contains('评论服务不可用'))
                  .having((e) => e.statusCode, 'statusCode', 30001),
            ),
            reason: '$path 失败信封应抛错',
          );
        }
      },
    );

    test('sendMusicComment 路径/query/name 裁剪与失败信封', () async {
      final client = _RecordingClient({'status': 1, 'error_code': 0});
      final api = MusicApi(client);

      await api.sendMusicComment(
        mixsongid: '9001',
        content: '好听',
        name: '  小明  ',
      );
      var call = client.calls.single;
      expect(call.method, 'POST_ENVELOPE');
      expect(call.path, '/comment/music/send');
      expect(call.query, {'mixsongid': '9001', 'content': '好听', 'name': '小明'});
      expect(call.body, isNull);

      client.response = {'status': 1};
      await api.sendMusicComment(mixsongid: '9001', content: '好听', name: '   ');
      expect(client.calls.last.query, {'mixsongid': '9001', 'content': '好听'});

      client.response = {'status': 0, 'error_code': 41001, 'msg': '内容违规'};
      await expectLater(
        api.sendMusicComment(mixsongid: '9001', content: 'bad'),
        throwsA(
          isA<ApiException>()
              .having(
                (e) => e.message,
                'message',
                allOf(contains('发送评论失败'), contains('内容违规')),
              )
              .having((e) => e.statusCode, 'statusCode', 41001),
        ),
      );

      // 无消息时回退错误码
      client.response = {'status': 1, 'error_code': 41002};
      await expectLater(
        api.sendMusicComment(mixsongid: '9001', content: 'bad'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            allOf(contains('错误码'), contains('41002')),
          ),
        ),
      );

      // 消息优先级 error > err > msg > message
      client.response = {
        'status': 0,
        'error': '服务错误',
        'err': '次要',
        'msg': '再次要',
        'message': '最后',
      };
      await expectLater(
        api.sendMusicComment(mixsongid: '9001', content: 'bad'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            allOf(contains('服务错误'), isNot(contains('最后'))),
          ),
        ),
      );
    });

    test('replyMusicComment 路径/query 可选参数与失败信封', () async {
      final client = _RecordingClient({'status': 1, 'error_code': 0});
      final api = MusicApi(client);

      await api.replyMusicComment(
        mixsongid: '9001',
        tid: 't-1',
        content: '回复内容',
        pid: 'p-1',
        replyUserName: '小红',
        replyContent: '原评论',
        name: ' 小明 ',
      );
      final call = client.calls.single;
      expect(call.method, 'POST_ENVELOPE');
      expect(call.path, '/comment/reply');
      expect(call.query, {
        'mixsongid': '9001',
        'tid': 't-1',
        'content': '回复内容',
        'pid': 'p-1',
        'reply_user_name': '小红',
        'reply_content': '原评论',
        'name': '小明',
      });

      client.response = {'status': 200, 'errcode': 0};
      await api.replyMusicComment(
        mixsongid: '9001',
        tid: 't-1',
        content: '仅必填',
        pid: '',
        replyUserName: '   ',
        name: '   ',
      );
      expect(client.calls.last.query, {
        'mixsongid': '9001',
        'tid': 't-1',
        'content': '仅必填',
      });

      client.response = {'status': 0, 'error_code': 42001, 'err': '回复失败原因'};
      await expectLater(
        api.replyMusicComment(mixsongid: '9001', tid: 't-1', content: 'x'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            allOf(contains('回复评论失败'), contains('回复失败原因')),
          ),
        ),
      );
    });

    test('deleteMusicComment 路径/query 与失败信封', () async {
      final client = _RecordingClient({'status': 1, 'error_code': 0});
      final api = MusicApi(client);

      await api.deleteMusicComment(
        mixsongid: '9001',
        commentId: 'c-1',
        tid: 't-1',
      );
      final call = client.calls.single;
      expect(call.method, 'POST_ENVELOPE');
      expect(call.path, '/comment/delete');
      expect(call.query, {'mixsongid': '9001', 'cid': 'c-1', 'tid': 't-1'});

      client.response = {'status': 1, 'errcode': 0};
      await api.deleteMusicComment(
        mixsongid: '9001',
        commentId: 'c-2',
        tid: '',
      );
      expect(client.calls.last.query, {'mixsongid': '9001', 'cid': 'c-2'});

      client.response = {'status': 0, 'error_code': 43001, 'error': '评论不存在'};
      await expectLater(
        api.deleteMusicComment(mixsongid: '9001', commentId: 'c-3'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            allOf(contains('删除评论失败'), contains('评论不存在')),
          ),
        ),
      );
    });
  });

  group('歌手关注接口', () {
    test('artistFollow / artistUnfollow 路径/query 与失败信封', () async {
      final client = _RecordingClient({'status': 1, 'error_code': 0});
      final api = MusicApi(client);

      await api.artistFollow('123');
      final followCall = client.calls.single;
      expect(followCall.method, 'POST_ENVELOPE');
      expect(followCall.path, '/artist/follow');
      expect(followCall.query, {'id': '123'});

      client.response = {'status': 200};
      await api.artistUnfollow('123');
      expect(client.calls.last.method, 'POST_ENVELOPE');
      expect(client.calls.last.path, '/artist/unfollow');
      expect(client.calls.last.query, {'id': '123'});

      client.response = {'status': 0, 'error_code': 50001, 'error': '操作太频繁'};
      await expectLater(
        api.artistFollow('123'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            allOf(contains('关注失败'), contains('操作太频繁')),
          ),
        ),
      );

      client.response = {'status': 1, 'errcode': 50002};
      await expectLater(
        api.artistUnfollow('123'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            allOf(contains('取消关注失败'), contains('50002')),
          ),
        ),
      );
    });

    test('artistFollowNewsongs 默认/自定义 query 与返回 asMap', () async {
      final client = _RecordingClient({
        'status': 1,
        'info': [
          {'mixsongid': 1},
        ],
      });
      final api = MusicApi(client);

      final result = await api.artistFollowNewsongs();
      expect(result['status'], 1);
      final call = client.calls.single;
      expect(call.method, 'POST');
      expect(call.path, '/artist/follow/newsongs');
      expect(call.query, {'last_album_id': 0, 'pagesize': 30, 'opt_sort': 1});

      await api.artistFollowNewsongs(
        lastAlbumId: 456,
        pageSize: 50,
        optSort: 2,
      );
      expect(client.calls.last.query, {
        'last_album_id': 456,
        'pagesize': 50,
        'opt_sort': 2,
      });
    });

    test('isArtistFollowed 解析多种响应结构并优先 singerid', () async {
      Future<bool> check(dynamic response, String id) async {
        final client = _RecordingClient(response);
        final followed = await MusicApi(client).isArtistFollowed(id);
        expect(client.calls.single.method, 'GET');
        expect(client.calls.single.path, '/user/follow');
        expect(client.calls.single.query, isEmpty);
        return followed;
      }

      final dataInfo = {
        'status': 1,
        'data': {
          'info': [
            {'singerid': '42', 'userid': '99'},
          ],
        },
      };
      expect(await check(dataInfo, '42'), isTrue);
      expect(
        await check(dataInfo, '99'),
        isFalse,
        reason: 'singerid 存在时不回退 userid',
      );

      expect(
        await check({
          'data': {
            'lists': [
              {'userid': 456},
            ],
          },
        }, '456'),
        isTrue,
      );
      expect(
        await check({
          'list': [
            {'singer_id': 789},
          ],
        }, '789'),
        isTrue,
      );
      expect(
        await check({
          'singer_list': [
            {'artist_id': '77'},
          ],
        }, '77'),
        isTrue,
      );
      expect(
        await check([
          {'artist_id': '88'},
          {'userid': 99},
        ], '88'),
        isTrue,
      );
      expect(
        await check([
          {'artist_id': '88'},
          {'userid': 99},
        ], '99'),
        isTrue,
      );
      expect(
        await check({
          'data': {
            'info': {
              'list': [
                {'artist_id': 7},
              ],
            },
          },
        }, '7'),
        isTrue,
      );
      expect(
        await check({
          'data': {
            'info': [
              {'singer_id': 1001},
            ],
          },
        }, '1002'),
        isFalse,
      );
      expect(
        await check({
          'info': ['1003'],
        }, '1003'),
        isTrue,
      );
      expect(await check({'status': 0, 'msg': '未登录'}, '42'), isFalse);
      expect(await check(null, '42'), isFalse);
    });

    test('isArtistFollowed 请求异常/空 id 时返回 false 不抛出', () async {
      final failing = _RecordingClient(null)..error = Exception('network');
      expect(await MusicApi(failing).isArtistFollowed('42'), isFalse);

      final emptyId = _RecordingClient({
        'info': [
          {'singerid': '42'},
        ],
      });
      expect(await MusicApi(emptyId).isArtistFollowed('   '), isFalse);
      expect(emptyId.calls, isEmpty, reason: '空 id 不应发起请求');
    });
  });

  group('概念版播放历史与上报接口', () {
    test('youthPlayHistory 请求路径/query 并解析外层 data 包裹与平铺结构', () async {
      final client = _RecordingClient({
        'status': 1,
        'error_code': 0,
        'data': {
          'bp': 'cursor-2',
          'has_more': 1,
          'songs': [
            {
              'op': 1,
              'ot': 1700000000,
              'pc': 2,
              'mxid': 9001,
              'history_id': 'h-1',
              'info': {
                'songname': '晴天',
                'singerinfo': [
                  {'id': 1, 'name': '周杰伦'},
                ],
                'hash': 'HASH',
                'cover': '//c1.kgimg.com/{size}/cover.jpg',
                'timelen': 269000,
              },
            },
          ],
        },
      });
      final api = MusicApi(client);

      final page = await api.youthPlayHistory(bp: 'cursor-1');
      final call = client.calls.single;
      expect(call.method, 'GET_ENVELOPE');
      expect(call.path, '/youth/playhistory');
      expect(call.query, {'type': 1, 'bp': 'cursor-1'});
      expect(page.cursor, 'cursor-2');
      expect(page.hasMore, isTrue);
      expect(page.items.single.mixSongId, 9001);
      expect(page.items.single.info!.name, '晴天');
      expect(
        page.items.single.info!.cover,
        'https://imge.kugou.com/400/cover.jpg',
      );

      client.response = {
        'bp': 'cursor-3',
        'has_more': false,
        'list': [
          {'mxid': 9002, 'op': 0, 'ot': 1700000010, 'history_id': 'h-2'},
        ],
      };
      final flatPage = await api.youthPlayHistory(deviceType: 2, bp: '');
      expect(client.calls.last.method, 'GET_ENVELOPE');
      expect(client.calls.last.query, {'type': 2});
      expect(flatPage.cursor, 'cursor-3');
      expect(flatPage.hasMore, isFalse);
      expect(flatPage.items.single.isTombstone, isTrue);
    });

    test('youthPlayHistory 业务失败信封抛 ApiException 而非静默空页', () async {
      final client = _RecordingClient({
        'status': 0,
        'err_code': 50002,
        'msg': '未登录',
      });
      final api = MusicApi(client);

      await expectLater(
        api.youthPlayHistory(bp: 'cursor-1'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 50002)
              .having(
                (e) => e.message,
                'message',
                allOf(contains('获取云端播放历史失败'), contains('未登录')),
              ),
        ),
      );
      expect(client.calls.single.method, 'GET_ENVELOPE');
      expect(client.calls.single.path, '/youth/playhistory');
    });

    test(
      'uploadYouthPlayHistory / removeYouthPlayHistory 路径/query 与结果解析',
      () async {
        final client = _RecordingClient({
          'accepted': true,
          'next_cursor': 'cursor-next',
          'uploaded_mix_song_ids': [9001],
          'failed_mix_song_ids': [],
          'error_message': null,
        });
        final api = MusicApi(client);

        final result = await api.uploadYouthPlayHistory(mixSongId: '9001');
        final call = client.calls.single;
        expect(call.method, 'POST');
        expect(call.path, '/youth/playhistory/upload');
        expect(call.query, {'mxid': '9001', 'pc': 1, 'op': 1});
        expect(call.body, isNull);
        expect(result.accepted, isTrue);
        expect(result.nextCursor, 'cursor-next');
        expect(result.uploadedMixSongIds, [9001]);
        expect(result.failedMixSongIds, isEmpty);
        expect(result.errorMessage, isNull);

        client.response = {
          'accepted': false,
          'nextCursor': 'cursor-camel',
          'uploadedMixSongIds': ['7001', 7002],
          'failedMixSongIds': [7003],
          'errorMessage': '部分失败',
        };
        final custom = await api.uploadYouthPlayHistory(
          mixSongId: '7001',
          operatedAt: 1700000100,
          playCount: 3,
          operation: 0,
        );
        expect(client.calls.last.query, {
          'mxid': '7001',
          'ot': 1700000100,
          'pc': 3,
          'op': 0,
        });
        expect(custom.accepted, isFalse);
        expect(custom.nextCursor, 'cursor-camel');
        expect(custom.uploadedMixSongIds, [7001, 7002]);
        expect(custom.failedMixSongIds, [7003]);
        expect(custom.errorMessage, '部分失败');

        client.response = {
          'accepted': true,
          'uploaded_mix_song_ids': [9001],
        };
        final removed = await api.removeYouthPlayHistory(
          '9001',
          operatedAt: 1700000200,
        );
        expect(client.calls.last.method, 'POST');
        expect(client.calls.last.path, '/youth/playhistory/upload');
        expect(client.calls.last.query, {
          'mxid': '9001',
          'ot': 1700000200,
          'pc': 1,
          'op': 0,
        });
        expect(removed.accepted, isTrue);
      },
    );

    test(
      'youthListenRank / youthListenRankTotal 路径/query 与 asMap 返回',
      () async {
        final client = _RecordingClient({
          'list': [
            {'mixsongid': 1},
          ],
          'total': 1,
        });
        final api = MusicApi(client);

        final rank = await api.youthListenRank();
        expect(rank['total'], 1);
        final call = client.calls.single;
        expect(call.method, 'GET');
        expect(call.path, '/youth/listen/rank');
        expect(call.query, {'type': 0});

        final rank2 = await api.youthListenRank(type: 2);
        expect(client.calls.last.query, {'type': 2});
        expect(rank2['list'], isA<List>());

        client.response = {'total': 99, 'listen_time': 3600};
        final total = await api.youthListenRankTotal();
        expect(client.calls.last.method, 'GET');
        expect(client.calls.last.path, '/youth/listen/rank/total');
        expect(client.calls.last.query, isEmpty);
        expect(total['total'], 99);
      },
    );

    test('reportListenEvent 路径/query 与 CsccListenReportResult 解析', () async {
      final client = _RecordingClient({
        'accepted': true,
        'stage': 'post',
        'status': 200,
        'errorCode': 0,
        'message': 'ok',
      });
      final api = MusicApi(client);

      final minimal = await api.reportListenEvent(
        event: 'start',
        mixSongId: '9001',
      );
      final call = client.calls.single;
      expect(call.method, 'POST');
      expect(call.path, '/user/listen/report');
      expect(call.query, {'event': 'start', 'mixsongid': '9001'});
      expect(minimal.accepted, isTrue);
      expect(minimal.stage, 'post');
      expect(minimal.status, 200);
      expect(minimal.errorCode, 0);
      expect(minimal.message, 'ok');

      client.response = {
        'accepted': false,
        'stage': 'gen',
        'status': 0,
        'error_code': 50001,
        'message': '握手失败',
      };
      final failed = await api.reportListenEvent(
        event: 'end',
        mixSongId: '9002',
        durationMs: 30000,
        state: 'foreground',
      );
      expect(client.calls.last.query, {
        'event': 'end',
        'mixsongid': '9002',
        'duration': 30000,
        'state': 'foreground',
      });
      expect(failed.accepted, isFalse);
      expect(failed.stage, 'gen');
      expect(failed.status, 0);
      expect(failed.errorCode, 50001);
      expect(failed.message, '握手失败');

      await api.reportListenEvent(
        event: 'start',
        mixSongId: '9003',
        durationMs: 5000,
        state: '',
      );
      expect(client.calls.last.query, {
        'event': 'start',
        'mixsongid': '9003',
        'duration': 5000,
      });
    });

    test('reportListenEvent 仅接受 start/end，非法 event 抛 ArgumentError 且不发请求', () async {
      final client = _RecordingClient({'accepted': true});
      final api = MusicApi(client);

      for (final event in ['play', 'heartbeat', '', 'START', 'pause']) {
        await expectLater(
          api.reportListenEvent(event: event, mixSongId: '9001'),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              contains('start'),
            ),
          ),
          reason: 'event=$event 应被拒绝',
        );
      }
      expect(client.calls, isEmpty);
    });

    test('uploadPlayHistory 路径/query 与失败信封校验', () async {
      final client = _RecordingClient({'status': 1, 'error_code': 0});
      final api = MusicApi(client);

      await api.uploadPlayHistory('9001');
      final call = client.calls.single;
      expect(call.method, 'POST_ENVELOPE');
      expect(call.path, '/playhistory/upload');
      expect(call.query, {'mxid': '9001', 'pc': 1});

      client.response = {'status': 200, 'errcode': 0};
      await api.uploadPlayHistory('9001', timestamp: 1700000000, playCount: 2);
      expect(client.calls.last.query, {
        'mxid': '9001',
        'time': 1700000000,
        'pc': 2,
      });

      // 空响应 / 无信封字段视为成功
      client.response = null;
      await api.uploadPlayHistory('9001');
      client.response = {
        'data': {'ignored': true},
      };
      await api.uploadPlayHistory('9001');

      client.response = {'status': 0, 'error_code': 30001, 'message': '未登录'};
      await expectLater(
        api.uploadPlayHistory('9001'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.message, 'message', contains('未登录'))
              .having((e) => e.statusCode, 'statusCode', 30001),
        ),
      );

      client.response = {'status': 1, 'errcode': 30002};
      await expectLater(
        api.uploadPlayHistory('9001'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            allOf(contains('错误码'), contains('30002')),
          ),
        ),
      );

      client.response = {'status': 400};
      await expectLater(
        api.uploadPlayHistory('9001'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            allOf(contains('上传播放历史失败'), contains('400')),
          ),
        ),
      );
    });
  });

  group('写操作信封校验（postEnvelope 保留原始信封）', () {
    test('失败信封带 data 对象/数组时仍识别为失败并抛 ApiException', () async {
      // 现有 fake 的 postEnvelope 记录为 POST_ENVELOPE 且返回原始信封、
      // 不做 unwrapData；断言写方法确实走 postEnvelope 且失败被识别。
      final client = _RecordingClient({
        'status': 0,
        'error_code': 41001,
        'msg': '内容违规',
        'data': {'reason': 'sensitive', 'retry': false},
      });
      final api = MusicApi(client);

      await expectLater(
        api.sendMusicComment(mixsongid: '9001', content: 'bad'),
        throwsA(
          isA<ApiException>()
              .having(
                (e) => e.message,
                'message',
                allOf(contains('发送评论失败'), contains('内容违规')),
              )
              .having((e) => e.statusCode, 'statusCode', 41001),
        ),
      );
      expect(client.calls.single.method, 'POST_ENVELOPE');
      expect(client.calls.single.path, '/comment/music/send');

      // data 为数组同样不能被当作成功。
      client.response = {
        'status': 0,
        'err_code': 50002,
        'data': ['失败详情'],
      };
      await expectLater(
        api.artistFollow('123'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 50002)
              .having((e) => e.message, 'message', contains('50002')),
        ),
      );
      expect(client.calls.last.method, 'POST_ENVELOPE');
      expect(client.calls.last.path, '/artist/follow');

      // .NET err_code 优先于 error_code 等别名。
      client.response = {
        'status': 1,
        'err_code': 60001,
        'error_code': 0,
        'data': {'ignored': true},
      };
      await expectLater(
        api.uploadPlayHistory('9001'),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 60001),
        ),
      );
      expect(client.calls.last.method, 'POST_ENVELOPE');
      expect(client.calls.last.path, '/playhistory/upload');

      // 错误文案别名：errmsg / error_message / error_msg。
      for (final key in const ['errmsg', 'error_message', 'error_msg']) {
        client.response = {
          'status': 0,
          'error_code': 500,
          key: '服务拒绝',
        };
        await expectLater(
          api.uploadPlayHistory('9001'),
          throwsA(
            isA<ApiException>()
                .having((e) => e.statusCode, 'statusCode', 500)
                .having((e) => e.message, 'message', contains('服务拒绝')),
          ),
          reason: key,
        );
      }
    });
  });
}
