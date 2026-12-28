// CommentListView 评论增强：楼层回复 / 二级回复 / 分类与热词筛选 / 评论数刷新。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/comment_list_view.dart';
import 'package:shiyin_music/ui/pages/comment_page.dart';

typedef _MainHandler =
    Future<MusicCommentResponse> Function(int page, int pageSize);
typedef _RawHandler =
    Future<Map<String, dynamic>> Function(String? key, int page, int pageSize);
typedef _CountHandler =
    Future<Map<String, dynamic>> Function(Map<String, Object?> call);

class _FakeCommentExtraApi extends Fake implements MusicApi {
  _FakeCommentExtraApi({
    this.defaultItems = const [],
    this.newestItems = const [],
    this.defaultCount,
    this.childrenid,
    this.defaultHandler,
    this.floorHandler,
    this.classifyHandler,
    this.hotwordHandler,
    this.countHandler,
    this.replyError,
  });

  List<MusicCommentItem> defaultItems;
  final List<MusicCommentItem> topLikedItems = const [];
  List<MusicCommentItem> newestItems;
  int? defaultCount;
  String? childrenid;

  _MainHandler? defaultHandler;
  final _MainHandler? topLikedHandler = null;
  final _MainHandler? newestHandler = null;
  _RawHandler? floorHandler;
  _RawHandler? classifyHandler;
  _RawHandler? hotwordHandler;
  _CountHandler? countHandler;
  final Object? sendError = null;
  Object? replyError;
  final Object? deleteError = null;

  final queries = <Map<String, Object?>>[];
  final floorCalls = <Map<String, Object?>>[];
  final classifyCalls = <Map<String, Object?>>[];
  final hotwordCalls = <Map<String, Object?>>[];
  final countCalls = <Map<String, Object?>>[];
  final sendCalls = <Map<String, Object?>>[];
  final replyCalls = <Map<String, Object?>>[];
  final deleteCalls = <Map<String, Object?>>[];

  MusicCommentResponse _response(
    List<MusicCommentItem> items,
    int page,
    int? count,
  ) {
    return MusicCommentResponse(
      count: count ?? items.length,
      childrenid: childrenid,
      list: page == 1 ? items : const [],
    );
  }

  @override
  Future<MusicCommentResponse> musicComments(
    String mixsongid, {
    int page = 1,
    int pageSize = 30,
  }) {
    queries.add({
      'kind': 'default',
      'mixsongid': mixsongid,
      'page': page,
      'pageSize': pageSize,
    });
    final handler = defaultHandler;
    if (handler != null) return handler(page, pageSize);
    return Future.value(_response(defaultItems, page, defaultCount));
  }

  @override
  Future<MusicCommentResponse> musicTopLikedComments(
    String mixsongid, {
    String? hash,
    String? childrenId,
    int page = 1,
    int pageSize = 20,
  }) {
    queries.add({
      'kind': 'topLiked',
      'mixsongid': mixsongid,
      'childrenId': childrenId,
      'page': page,
      'pageSize': pageSize,
      'hash': hash,
    });
    final handler = topLikedHandler;
    if (handler != null) return handler(page, pageSize);
    return Future.value(_response(topLikedItems, page, defaultCount));
  }

  @override
  Future<MusicCommentResponse> musicNewestComments(
    String mixsongid, {
    String? hash,
    String? childrenId,
    int page = 1,
    int pageSize = 20,
  }) {
    queries.add({
      'kind': 'newest',
      'mixsongid': mixsongid,
      'childrenId': childrenId,
      'page': page,
      'pageSize': pageSize,
      'hash': hash,
    });
    final handler = newestHandler;
    if (handler != null) return handler(page, pageSize);
    return Future.value(_response(newestItems, page, defaultCount));
  }

  @override
  Future<Map<String, dynamic>> commentFloor(
    String tid, {
    String? specialId,
    String? mixsongid,
    String resourceType = 'song',
    int page = 1,
    int pageSize = 30,
    int showClassify = 1,
    int showHotwordList = 1,
    String? code,
  }) {
    floorCalls.add({
      'tid': tid,
      'specialId': specialId,
      'mixsongid': mixsongid,
      'resourceType': resourceType,
      'page': page,
      'pageSize': pageSize,
      'showClassify': showClassify,
      'showHotwordList': showHotwordList,
      'code': code,
    });
    final handler = floorHandler;
    if (handler != null) return handler(tid, page, pageSize);
    return Future.value({
      'status': 1,
      'error_code': 0,
      'list': const [],
    });
  }

  @override
  Future<Map<String, dynamic>> musicCommentClassify(
    String mixsongid, {
    String? typeId,
    int page = 1,
    int pageSize = 30,
    int sort = 1,
  }) {
    classifyCalls.add({
      'mixsongid': mixsongid,
      'typeId': typeId,
      'page': page,
      'pageSize': pageSize,
      'sort': sort,
    });
    final handler = classifyHandler;
    if (handler != null) return handler(typeId, page, pageSize);
    return Future.value({
      'status': 1,
      'error_code': 0,
      'list': const [],
    });
  }

  @override
  Future<Map<String, dynamic>> musicCommentHotword(
    String mixsongid, {
    String? hotWord,
    int page = 1,
    int pageSize = 30,
  }) {
    hotwordCalls.add({
      'mixsongid': mixsongid,
      'hotWord': hotWord,
      'page': page,
      'pageSize': pageSize,
    });
    final handler = hotwordHandler;
    if (handler != null) return handler(hotWord, page, pageSize);
    return Future.value({
      'status': 1,
      'error_code': 0,
      'list': const [],
    });
  }

  @override
  Future<Map<String, dynamic>> commentCount({
    String? hash,
    String? specialId,
  }) {
    final call = {'hash': hash, 'specialId': specialId};
    countCalls.add(call);
    final handler = countHandler;
    if (handler != null) return handler(call);
    return Future.value({'status': 1, 'error_code': 0, 'count': 0});
  }

  @override
  Future<void> sendMusicComment({
    required String mixsongid,
    required String content,
    String? name,
  }) async {
    sendCalls.add({
      'mixsongid': mixsongid,
      'content': content,
      'name': name,
    });
    final error = sendError;
    if (error != null) throw error;
  }

  @override
  Future<void> replyMusicComment({
    required String mixsongid,
    required String tid,
    required String content,
    String? pid,
    String? replyUserName,
    String? replyContent,
    String? name,
  }) async {
    replyCalls.add({
      'mixsongid': mixsongid,
      'tid': tid,
      'content': content,
      'pid': pid,
      'replyUserName': replyUserName,
      'replyContent': replyContent,
      'name': name,
    });
    final error = replyError;
    if (error != null) throw error;
  }

  @override
  Future<void> deleteMusicComment({
    required String mixsongid,
    required String commentId,
    String? tid,
  }) async {
    deleteCalls.add({
      'mixsongid': mixsongid,
      'commentId': commentId,
      'tid': tid,
    });
    final error = deleteError;
    if (error != null) throw error;
  }
}

Widget _host(
  _FakeCommentExtraApi api, {
  Key? key,
  int? currentUserId,
  String? hash,
  String? specialId,
  ValueChanged<int?>? onCountChanged,
}) {
  return MaterialApp(
    home: Scaffold(
      body: CommentListView(
        key: key,
        api: api,
        mixsongid: '123',
        currentUserId: currentUserId,
        hash: hash,
        specialId: specialId,
        onCountChanged: onCountChanged,
      ),
    ),
  );
}

/// 等 SnackBar 完整走完显示/定时/退出，避免测试结束时 Timer 未决。
Future<void> _drainSnackBar(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

FilterChip _chip(WidgetTester tester, String label) {
  return tester.widget<FilterChip>(
    find.ancestor(of: find.text(label), matching: find.byType(FilterChip)),
  );
}

IconButton _refreshButton(WidgetTester tester) {
  return tester.widget<IconButton>(
    find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '刷新评论数',
    ),
  );
}

const _defaultComment = MusicCommentItem(
  id: 1,
  tid: 'tid-1',
  content: '默认排序评论',
  userName: '甲',
  replyNum: 1,
);

const _chipsResponse = MusicCommentResponse(
  count: 1,
  list: [_defaultComment],
  classifyList: [
    CommentClassifyItem(id: 5, typeId: '5', label: '好评'),
    CommentClassifyItem(id: 6, typeId: '6', label: '中评'),
  ],
  hotWordList: [CommentHotWord(content: '晴天')],
);

void main() {
  group('楼层回复', () {
    const parent = MusicCommentItem(
      id: 42,
      tid: 'tid-42',
      content: '主评论内容',
      userName: '小明',
      replyNum: 2,
      userId: 7,
    );

    testWidgets('replyNum>0 显示入口，展开调用 commentFloor 并展示楼层，支持收起', (
      tester,
    ) async {
      final api = _FakeCommentExtraApi(
        defaultItems: const [parent],
        floorHandler: (tid, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'count': 2,
          'current_page': 1,
          'maxPage': 1,
          'list': [
            {
              'id': 501,
              'tid': 'tid-42',
              'content': '楼层回复一',
              'user_name': '小红',
              'addtime': '刚刚',
            },
            {
              'id': 502,
              'tid': 'tid-42',
              'content': '楼层回复二',
              'user_name': '小刚',
            },
          ],
        },
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();
      expect(find.text('2 条回复'), findsOneWidget);
      expect(find.text('楼层回复一'), findsNothing);

      await tester.tap(find.text('2 条回复'));
      await tester.pumpAndSettle();

      expect(api.floorCalls, hasLength(1));
      final call = api.floorCalls.single;
      expect(call['tid'], 'tid-42');
      expect(call['mixsongid'], '123');
      expect(call['resourceType'], 'song');
      expect(call['page'], 1);
      expect(call['pageSize'], 30);
      expect(call['showClassify'], 1);
      expect(call['showHotwordList'], 1);
      expect(call['specialId'], isNull);
      expect(call['code'], isNull);
      expect(find.text('楼层回复一'), findsOneWidget);
      expect(find.text('楼层回复二'), findsOneWidget);
      expect(find.text('小红'), findsOneWidget);
      expect(find.text('收起回复'), findsOneWidget);
      expect(find.text('没有更多回复了'), findsOneWidget);

      // 通过入口按钮收起。
      await tester.tap(find.text('收起回复'));
      await tester.pumpAndSettle();
      expect(find.text('楼层回复一'), findsNothing);
      expect(find.text('2 条回复'), findsOneWidget);

      // 再次展开后通过楼层底部「收起」收起。
      await tester.tap(find.text('2 条回复'));
      await tester.pumpAndSettle();
      expect(api.floorCalls, hasLength(2));
      expect(find.text('楼层回复一'), findsOneWidget);
      await tester.tap(find.text('收起'));
      await tester.pumpAndSettle();
      expect(find.text('楼层回复一'), findsNothing);
      expect(find.text('2 条回复'), findsOneWidget);
    });

    testWidgets('楼层分页：加载更多追加下一页，失败展示重试并可恢复', (tester) async {
      const manyReplies = MusicCommentItem(
        id: 42,
        tid: 'tid-42',
        content: '多层评论',
        userName: '小明',
        replyNum: 5,
      );
      var page2Attempts = 0;
      final api = _FakeCommentExtraApi(
        defaultItems: const [manyReplies],
        floorHandler: (tid, page, pageSize) async {
          if (page == 1) {
            return {
              'status': 1,
              'error_code': 0,
              'current_page': 1,
              'maxPage': 2,
              'list': [
                {
                  'id': 501,
                  'tid': 'tid-42',
                  'content': '第一页回复',
                  'user_name': '小红',
                },
              ],
            };
          }
          page2Attempts++;
          if (page2Attempts == 1) {
            return {'status': 0, 'err_code': 4001, 'error': '楼层分页失败'};
          }
          return {
            'status': 1,
            'error_code': 0,
            'current_page': 2,
            'maxPage': 2,
            'list': [
              {
                'id': 502,
                'tid': 'tid-42',
                'content': '第二页回复',
                'user_name': '小刚',
              },
            ],
          };
        },
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();
      await tester.tap(find.text('5 条回复'));
      await tester.pumpAndSettle();
      expect(find.text('第一页回复'), findsOneWidget);
      expect(find.text('加载更多回复'), findsOneWidget);
      expect(find.text('没有更多回复了'), findsNothing);

      await tester.tap(find.text('加载更多回复'));
      await tester.pumpAndSettle();
      expect(page2Attempts, 1);
      expect(api.floorCalls, hasLength(2));
      expect(api.floorCalls.last['page'], 2);
      expect(find.text('第一页回复'), findsOneWidget);
      expect(find.text('加载失败，点击重试'), findsOneWidget);
      expect(find.text('第二页回复'), findsNothing);

      await tester.tap(find.text('加载失败，点击重试'));
      await tester.pumpAndSettle();
      expect(page2Attempts, 2);
      expect(api.floorCalls, hasLength(3));
      expect(api.floorCalls.last['page'], 2);
      expect(find.text('第二页回复'), findsOneWidget);
      expect(find.text('加载更多回复'), findsNothing);
      expect(find.text('没有更多回复了'), findsOneWidget);
      expect(find.text('加载失败，点击重试'), findsNothing);
    });

    testWidgets('楼层加载更多忙碌态显示进度且不重复请求', (tester) async {
      const manyReplies = MusicCommentItem(
        id: 42,
        tid: 'tid-42',
        content: '多层评论',
        userName: '小明',
        replyNum: 3,
      );
      final page2 = Completer<Map<String, dynamic>>();
      final api = _FakeCommentExtraApi(
        defaultItems: const [manyReplies],
        floorHandler: (tid, page, pageSize) {
          if (page == 1) {
            return Future.value({
              'status': 1,
              'error_code': 0,
              'current_page': 1,
              'maxPage': 2,
              'list': [
                {
                  'id': 501,
                  'tid': 'tid-42',
                  'content': '第一页回复',
                  'user_name': '小红',
                },
              ],
            });
          }
          return page2.future;
        },
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();
      await tester.tap(find.text('3 条回复'));
      await tester.pumpAndSettle();
      expect(find.text('加载更多回复'), findsOneWidget);

      await tester.tap(find.text('加载更多回复'));
      await tester.pump();
      expect(api.floorCalls, hasLength(2));
      expect(find.text('加载更多回复'), findsNothing);
      expect(find.text('加载失败，点击重试'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      page2.complete({
        'status': 1,
        'error_code': 0,
        'current_page': 2,
        'maxPage': 2,
        'list': [
          {
            'id': 502,
            'tid': 'tid-42',
            'content': '第二页回复',
            'user_name': '小刚',
          },
        ],
      });
      await tester.pump();
      await tester.pumpAndSettle();
      expect(api.floorCalls, hasLength(2));
      expect(find.text('第二页回复'), findsOneWidget);
      expect(find.text('没有更多回复了'), findsOneWidget);
    });

    testWidgets('楼层首屏失败信封展示错误并可重试；成功空数据显示空态', (tester) async {
      const singleReply = MusicCommentItem(
        id: 42,
        tid: 'tid-42',
        content: '主评论内容',
        userName: '小明',
        replyNum: 1,
      );
      var attempts = 0;
      final api = _FakeCommentExtraApi(
        defaultItems: const [singleReply],
        floorHandler: (tid, page, pageSize) async {
          attempts++;
          if (attempts == 1) {
            return {'status': 0, 'err_code': 4001, 'error': '楼层接口异常'};
          }
          return {
            'status': 1,
            'error_code': 0,
            'current_page': 1,
            'maxPage': 1,
            'list': [
              {
                'id': 501,
                'tid': 'tid-42',
                'content': '重试后楼层回复',
                'user_name': '小红',
              },
            ],
          };
        },
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1 条回复'));
      await tester.pumpAndSettle();

      expect(find.text('楼层回复加载失败'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('暂无回复'), findsNothing);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text('楼层回复加载失败'), findsNothing);
      expect(find.text('重试后楼层回复'), findsOneWidget);
      expect(find.text('收起'), findsOneWidget);

      await tester.tap(find.text('收起'));
      await tester.pumpAndSettle();
      api.floorHandler = (tid, page, pageSize) async => {
        'status': 1,
        'error_code': 0,
        'list': const [],
      };
      await tester.tap(find.text('1 条回复'));
      await tester.pumpAndSettle();
      expect(find.text('暂无回复'), findsOneWidget);
      expect(find.text('楼层回复加载失败'), findsNothing);
      expect(find.text('重试'), findsNothing);
      expect(find.text('收起'), findsOneWidget);
    });

    testWidgets('二级回复传 pid/replyUserName/replyContent，成功后刷新楼层与主评论回复数', (
      tester,
    ) async {
      const parentAfter = MusicCommentItem(
        id: 42,
        tid: 'tid-42',
        content: '主评论内容',
        userName: '小明',
        replyNum: 3,
        userId: 7,
      );
      var floorPage1Calls = 0;
      late final _FakeCommentExtraApi api;
      api = _FakeCommentExtraApi(
        defaultHandler: (page, pageSize) async {
          final reloaded = api.queries.length > 1;
          return MusicCommentResponse(
            count: reloaded ? 3 : 2,
            childrenid: 'POOL-42',
            list: [reloaded ? parentAfter : parent],
          );
        },
        floorHandler: (tid, page, pageSize) async {
          floorPage1Calls++;
          return {
            'status': 1,
            'error_code': 0,
            'current_page': 1,
            'maxPage': 1,
            'list': [
              {
                'id': 501,
                'tid': 'tid-42',
                'content': '楼层原回复',
                'user_name': '小红',
                'user_id': 8,
              },
              if (floorPage1Calls > 1)
                {
                  'id': 502,
                  'tid': 'tid-42',
                  'content': '我的二级回复',
                  'user_name': '潘总',
                  'user_id': 7,
                },
            ],
          };
        },
      );

      await tester.pumpWidget(_host(api, currentUserId: 7));
      await tester.pumpAndSettle();
      expect(find.text('2 条回复'), findsOneWidget);

      await tester.tap(find.text('2 条回复'));
      await tester.pumpAndSettle();
      expect(find.text('楼层原回复'), findsOneWidget);
      // 主列表响应带 childrenid 时，楼层请求自动带上评论池 specialId。
      expect(api.floorCalls.first['specialId'], 'POOL-42');

      await tester.tap(
        find.byKey(const ValueKey('comment-floor-reply-action-501')),
      );
      await tester.pump();
      expect(find.text('回复 @小红'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).decoration?.hintText,
        '回复 @小红…',
      );

      await tester.enterText(find.byType(TextField), '我的二级回复');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();

      expect(api.replyCalls, hasLength(1));
      final call = api.replyCalls.single;
      expect(call['mixsongid'], '123');
      expect(call['tid'], 'tid-42');
      expect(call['content'], '我的二级回复');
      expect(call['pid'], '501');
      expect(call['replyUserName'], '小红');
      expect(call['replyContent'], '楼层原回复');
      expect(call['name'], isNull);
      expect(api.sendCalls, isEmpty);

      // 成功后刷新主列表（replyNum=3）并重载楼层第一页（含新回复、保持展开）。
      expect(api.queries, hasLength(2));
      expect(api.floorCalls, hasLength(2));
      expect(api.floorCalls.last['page'], 1);
      expect(find.text('回复已发布'), findsOneWidget);
      expect(find.text('回复 @小红'), findsNothing);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isEmpty);
      expect(field.decoration?.hintText, '说点什么…');
      expect(find.text('我的二级回复'), findsOneWidget);
      expect(find.text('收起回复'), findsOneWidget);

      // 收起后主评论回复数已更新为 3。
      await tester.tap(find.text('收起回复'));
      await tester.pumpAndSettle();
      expect(find.text('3 条回复'), findsOneWidget);
      expect(find.text('我的二级回复'), findsNothing);

      await _drainSnackBar(tester);
    });

    testWidgets('楼层二级回复失败保留输入文本与回复目标，不刷新列表', (tester) async {
      const errorMessage = '回复评论失败：评论已关闭';
      final api = _FakeCommentExtraApi(
        defaultItems: const [parent],
        floorHandler: (tid, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'current_page': 1,
          'maxPage': 1,
          'list': [
            {
              'id': 501,
              'tid': 'tid-42',
              'content': '楼层原回复',
              'user_name': '小红',
            },
          ],
        },
        replyError: ApiException(errorMessage),
      );

      await tester.pumpWidget(_host(api, currentUserId: 7));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2 条回复'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('comment-floor-reply-action-501')),
      );
      await tester.pump();
      await tester.enterText(find.byType(TextField), '失败不丢内容');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();

      expect(api.replyCalls, hasLength(1));
      expect(api.replyCalls.single['pid'], '501');
      expect(find.textContaining(errorMessage), findsOneWidget);
      expect(find.text('回复 @小红'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, '失败不丢内容');
      expect(api.queries, hasLength(1));
      expect(api.floorCalls, hasLength(1));

      await _drainSnackBar(tester);
    });

    testWidgets('主评论回复仍传 pid=0 且不传引用字段（楼层展开时）', (tester) async {
      final api = _FakeCommentExtraApi(
        defaultItems: const [parent],
        floorHandler: (tid, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'current_page': 1,
          'maxPage': 1,
          'list': [
            {
              'id': 501,
              'tid': 'tid-42',
              'content': '楼层原回复',
              'user_name': '小红',
            },
          ],
        },
      );

      await tester.pumpWidget(_host(api, currentUserId: 7));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2 条回复'));
      await tester.pumpAndSettle();
      expect(find.text('楼层原回复'), findsOneWidget);

      await tester.tap(find.text('回复').first);
      await tester.pump();
      expect(find.text('回复 @小明'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '回复主评论');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();

      expect(api.replyCalls, hasLength(1));
      final call = api.replyCalls.single;
      expect(call['tid'], 'tid-42');
      expect(call['pid'], '0');
      expect(call['replyUserName'], isNull);
      expect(call['replyContent'], isNull);
      expect(api.queries, hasLength(2));
      expect(api.floorCalls, hasLength(2));

      await _drainSnackBar(tester);
    });
    testWidgets('空白 specialId 入参回退缓存的 childrenid，非空入参优先级更高', (tester) async {
      const replyParent = MusicCommentItem(
        id: 42,
        tid: 'tid-42',
        content: '主评论内容',
        userName: '小明',
        replyNum: 1,
      );
      final counts = <int?>[];
      final api = _FakeCommentExtraApi(
        defaultHandler: (page, pageSize) async => MusicCommentResponse(
          count: 1,
          childrenid: 'CHILD-CACHED',
          list: const [replyParent],
        ),
        floorHandler: (tid, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'current_page': 1,
          'maxPage': 1,
          'list': [
            {
              'id': 501,
              'tid': 'tid-42',
              'content': '楼层回复',
              'user_name': '小红',
            },
          ],
        },
        countHandler: (call) async => {
          'status': 1,
          'error_code': 0,
          'count': 88,
        },
      );

      await tester.pumpWidget(
        _host(
          api,
          hash: '   ',
          specialId: '   ',
          onCountChanged: counts.add,
        ),
      );
      await tester.pumpAndSettle();
      expect(counts, [1]);

      await tester.tap(find.text('1 条回复'));
      await tester.pumpAndSettle();
      expect(api.floorCalls, hasLength(1));
      expect(api.floorCalls.single['specialId'], 'CHILD-CACHED');

      await tester.tap(find.byTooltip('刷新评论数'));
      await tester.pumpAndSettle();
      expect(api.countCalls, hasLength(1));
      expect(api.countCalls.single, {
        'hash': null,
        'specialId': 'CHILD-CACHED',
      });
      expect(counts, [1, 88]);
      await _drainSnackBar(tester);

      // 非空入参（含首尾空白）优先于响应缓存，并做 trim。
      final api2 = _FakeCommentExtraApi(
        defaultItems: const [replyParent],
        defaultCount: 1,
        childrenid: 'CHILD-CACHED',
        floorHandler: (tid, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'list': const [],
        },
        countHandler: (call) async => {
          'status': 1,
          'error_code': 0,
          'count': 9,
        },
      );
      await tester.pumpWidget(
        _host(
          api2,
          key: const ValueKey('explicit-special-id-list'),
          specialId: '  EXPLICIT  ',
          onCountChanged: (_) {},
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('1 条回复'));
      await tester.pumpAndSettle();
      expect(api2.floorCalls.single['specialId'], 'EXPLICIT');
      await tester.tap(find.byTooltip('刷新评论数'));
      await tester.pumpAndSettle();
      expect(api2.countCalls.single, {
        'hash': null,
        'specialId': 'EXPLICIT',
      });
      await _drainSnackBar(tester);
    });

    testWidgets('切换排序时清理楼层回复目标，发送改走主评论发送', (tester) async {
      final api = _FakeCommentExtraApi(
        defaultItems: const [parent],
        newestItems: const [parent],
        childrenid: 'POOL-42',
        floorHandler: (tid, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'current_page': 1,
          'maxPage': 1,
          'list': [
            {
              'id': 501,
              'tid': 'tid-42',
              'content': '楼层原回复',
              'user_name': '小红',
            },
          ],
        },
      );

      await tester.pumpWidget(_host(api, currentUserId: 7));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2 条回复'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('comment-floor-reply-action-501')),
      );
      await tester.pump();
      expect(find.text('回复 @小红'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '切换排序后的评论');
      await tester.pump();

      await tester.tap(find.text('最新'));
      await tester.pumpAndSettle();

      expect(find.text('回复 @小红'), findsNothing);
      expect(find.text('楼层原回复'), findsNothing);
      expect(api.queries.last['kind'], 'newest');
      expect(api.queries.last['childrenId'], 'POOL-42');
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.decoration?.hintText, '说点什么…');
      expect(field.controller!.text, '切换排序后的评论');

      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(api.replyCalls, isEmpty);
      expect(api.sendCalls, hasLength(1));
      expect(api.sendCalls.single['content'], '切换排序后的评论');
      await _drainSnackBar(tester);
    });

    testWidgets('切换筛选时清理楼层回复目标，发送改走主评论发送', (tester) async {
      final api = _FakeCommentExtraApi(
        defaultItems: const [parent],
        floorHandler: (tid, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'current_page': 1,
          'maxPage': 1,
          'list': [
            {
              'id': 501,
              'tid': 'tid-42',
              'content': '楼层原回复',
              'user_name': '小红',
            },
          ],
          'classify_list': [
            {'id': 5, 'label': '好评', 'cnt': 3},
          ],
        },
        classifyHandler: (typeId, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'current_page': 1,
          'maxPage': 1,
          'list': [
            {'id': 201, 'content': '分类结果评论', 'user_name': '乙'},
          ],
        },
      );

      await tester.pumpWidget(_host(api, currentUserId: 7));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2 条回复'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('comment-floor-reply-action-501')),
      );
      await tester.pump();
      expect(find.text('回复 @小红'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '切换筛选后的评论');
      await tester.pump();

      await tester.tap(find.text('好评'));
      await tester.pumpAndSettle();

      expect(api.classifyCalls, hasLength(1));
      expect(find.text('分类结果评论'), findsOneWidget);
      expect(find.text('回复 @小红'), findsNothing);
      expect(find.text('楼层原回复'), findsNothing);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.decoration?.hintText, '说点什么…');
      expect(field.controller!.text, '切换筛选后的评论');

      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(api.replyCalls, isEmpty);
      expect(api.sendCalls, hasLength(1));
      expect(api.sendCalls.single['content'], '切换筛选后的评论');
      await _drainSnackBar(tester);
    });
  });

  group('评论分类与热词筛选', () {
    testWidgets('楼层响应携带 chips：点击分类/热词调用对应接口，排序组合与清空筛选正确', (
      tester,
    ) async {
      late final _FakeCommentExtraApi api;
      api = _FakeCommentExtraApi(
        defaultItems: const [_defaultComment],
        newestItems: const [_defaultComment],
        defaultCount: 1,
        floorHandler: (tid, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'current_page': 1,
          'maxPage': 1,
          'list': [
            {
              'id': 501,
              'tid': 'tid-1',
              'content': '楼层回复一',
              'user_name': '小红',
            },
          ],
          'classify_list': [
            {'id': 5, 'label': '好评', 'cnt': 10},
            {'id': 6, 'label': '剧情', 'cnt': 2},
          ],
          'hot_word_list': [
            {'content': '晴天', 'count': 3},
            {'content': '副歌', 'count': 1},
          ],
        },
        classifyHandler: (typeId, page, pageSize) async {
          final sort = api.classifyCalls.last['sort'];
          if (typeId == '5') {
            return {
              'status': 1,
              'error_code': 0,
              'current_page': 1,
              'maxPage': 1,
              'list': [
                {
                  'id': sort == 2 ? 201 : 200,
                  'content': sort == 2 ? '分类最新排序结果' : '分类默认排序结果',
                  'user_name': '乙',
                },
              ],
            };
          }
          return {
            'status': 1,
            'error_code': 0,
            'current_page': 1,
            'maxPage': 1,
            'list': [
              {'id': 202, 'content': '剧情筛选结果', 'user_name': '丙'},
            ],
          };
        },
        hotwordHandler: (word, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'current_page': 1,
          'maxPage': 1,
          'list': [
            {'id': 301, 'content': '热词筛选结果', 'user_name': '丁'},
          ],
        },
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();
      // chips 来自楼层响应，展开前不显示。
      expect(find.text('好评'), findsNothing);
      expect(find.text('#晴天'), findsNothing);

      await tester.tap(find.text('1 条回复'));
      await tester.pumpAndSettle();
      expect(find.text('全部'), findsOneWidget);
      expect(find.text('好评'), findsOneWidget);
      expect(find.text('剧情'), findsOneWidget);
      expect(find.text('#晴天'), findsOneWidget);
      expect(find.text('#副歌'), findsOneWidget);
      expect(_chip(tester, '全部').selected, isTrue);
      expect(_chip(tester, '好评').selected, isFalse);

      // 点击分类 chip -> musicCommentClassify(typeId, sort=1)。
      await tester.tap(find.text('好评'));
      await tester.pumpAndSettle();
      expect(api.classifyCalls, hasLength(1));
      expect(api.classifyCalls.single['mixsongid'], '123');
      expect(api.classifyCalls.single['typeId'], '5');
      expect(api.classifyCalls.single['page'], 1);
      expect(api.classifyCalls.single['pageSize'], 30);
      expect(api.classifyCalls.single['sort'], 1);
      expect(find.text('分类默认排序结果'), findsOneWidget);
      expect(find.text('默认排序评论'), findsNothing);
      expect(find.text('楼层回复一'), findsNothing);
      expect(_chip(tester, '好评').selected, isTrue);
      expect(_chip(tester, '全部').selected, isFalse);

      // 筛选态下切排序：仍走分类接口且 sort=2。
      await tester.tap(find.text('最新'));
      await tester.pumpAndSettle();
      expect(api.classifyCalls, hasLength(2));
      expect(api.classifyCalls.last['typeId'], '5');
      expect(api.classifyCalls.last['sort'], 2);
      expect(find.text('分类最新排序结果'), findsOneWidget);
      expect(find.text('分类默认排序结果'), findsNothing);
      expect(api.hotwordCalls, isEmpty);

      // 点击热词 chip -> musicCommentHotword(hotWord)，分类选中态清除。
      await tester.tap(find.text('#晴天'));
      await tester.pumpAndSettle();
      expect(api.hotwordCalls, hasLength(1));
      expect(api.hotwordCalls.single, {
        'mixsongid': '123',
        'hotWord': '晴天',
        'page': 1,
        'pageSize': 30,
      });
      expect(find.text('热词筛选结果'), findsOneWidget);
      expect(find.text('分类最新排序结果'), findsNothing);
      expect(_chip(tester, '#晴天').selected, isTrue);
      expect(_chip(tester, '好评').selected, isFalse);
      expect(_chip(tester, '全部').selected, isFalse);

      // 点击「全部」清空筛选：回到当前排序（最新）的未筛选列表。
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      expect(api.queries.last['kind'], 'newest');
      expect(api.queries.last['page'], 1);
      expect(api.queries.last['pageSize'], 30);
      expect(find.text('默认排序评论'), findsOneWidget);
      expect(find.text('热词筛选结果'), findsNothing);
      expect(_chip(tester, '全部').selected, isTrue);
      expect(_chip(tester, '#晴天').selected, isFalse);
    });

    testWidgets('快速切换筛选/排序时旧响应不覆盖新结果（代际守卫）', (tester) async {
      final classifyA = Completer<Map<String, dynamic>>();
      final hotwordFuture = Completer<Map<String, dynamic>>();
      final api = _FakeCommentExtraApi(
        defaultHandler: (page, pageSize) async => _chipsResponse,
        classifyHandler: (typeId, page, pageSize) {
          if (typeId == '5') return classifyA.future;
          return Future.value({
            'status': 1,
            'error_code': 0,
            'list': const [],
          });
        },
        hotwordHandler: (word, page, pageSize) => hotwordFuture.future,
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();
      expect(find.text('好评'), findsOneWidget);
      expect(find.text('#晴天'), findsOneWidget);

      await tester.tap(find.text('好评'));
      await tester.pump();
      expect(api.classifyCalls, hasLength(1));
      expect(api.classifyCalls.single['typeId'], '5');

      // 分类请求未返回时切到热词。
      await tester.tap(find.text('#晴天'));
      await tester.pump();
      expect(api.hotwordCalls, hasLength(1));

      hotwordFuture.complete({
        'status': 1,
        'error_code': 0,
        'list': [
          {'id': 901, 'content': '热词最终结果', 'user_name': '丁'},
        ],
      });
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('热词最终结果'), findsOneWidget);
      expect(_chip(tester, '#晴天').selected, isTrue);

      // 旧的分类响应晚到，必须被丢弃。
      classifyA.complete({
        'status': 1,
        'error_code': 0,
        'list': [
          {'id': 902, 'content': '分类过期结果', 'user_name': '乙'},
        ],
      });
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('热词最终结果'), findsOneWidget);
      expect(find.text('分类过期结果'), findsNothing);
      expect(_chip(tester, '#晴天').selected, isTrue);
    });

    testWidgets('筛选态下切排序：旧排序的分类响应晚到不覆盖新排序结果', (tester) async {
      final oldSort = Completer<Map<String, dynamic>>();
      final newSort = Completer<Map<String, dynamic>>();
      late final _FakeCommentExtraApi api;
      api = _FakeCommentExtraApi(
        defaultHandler: (page, pageSize) async => _chipsResponse,
        classifyHandler: (typeId, page, pageSize) {
          final sort = api.classifyCalls.last['sort'];
          if (sort == 2) return newSort.future;
          return oldSort.future;
        },
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();

      await tester.tap(find.text('好评'));
      await tester.pump();
      expect(api.classifyCalls, hasLength(1));
      expect(api.classifyCalls.single['sort'], 1);

      await tester.tap(find.text('最新'));
      await tester.pump();
      expect(api.classifyCalls, hasLength(2));
      expect(api.classifyCalls.last['typeId'], '5');
      expect(api.classifyCalls.last['sort'], 2);
      expect(api.queries.where((q) => q['kind'] == 'newest'), isEmpty);

      newSort.complete({
        'status': 1,
        'error_code': 0,
        'list': [
          {'id': 701, 'content': '分类最新结果', 'user_name': '丙'},
        ],
      });
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('分类最新结果'), findsOneWidget);

      oldSort.complete({
        'status': 1,
        'error_code': 0,
        'list': [
          {'id': 702, 'content': '分类旧排序结果', 'user_name': '丁'},
        ],
      });
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('分类最新结果'), findsOneWidget);
      expect(find.text('分类旧排序结果'), findsNothing);
      expect(_chip(tester, '好评').selected, isTrue);
    });

    testWidgets('筛选失败信封显示错误并可重试；筛选空结果显示空态并可清空', (tester) async {
      var classifyAttempts = 0;
      final api = _FakeCommentExtraApi(
        defaultHandler: (page, pageSize) async => _chipsResponse,
        classifyHandler: (typeId, page, pageSize) async {
          classifyAttempts++;
          if (classifyAttempts == 1) {
            return {'status': 1, 'err_code': 4001, 'msg': '筛选暂时不可用'};
          }
          return {
            'status': 1,
            'error_code': 0,
            'current_page': 1,
            'maxPage': 1,
            'list': [
              {'id': 21, 'content': '重试后分类结果', 'user_name': '乙'},
            ],
          };
        },
        hotwordHandler: (word, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'list': const [],
        },
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();

      await tester.tap(find.text('好评'));
      await tester.pumpAndSettle();
      expect(classifyAttempts, 1);
      expect(find.text('评论加载失败'), findsOneWidget);
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      expect(find.text('默认排序评论'), findsNothing);
      expect(find.text('还没有人评论，快来抢沙发吧！'), findsNothing);
      expect(find.text('好评'), findsOneWidget);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(classifyAttempts, 2);
      expect(find.text('重试后分类结果'), findsOneWidget);
      expect(find.text('评论加载失败'), findsNothing);

      // 成功空结果 -> 筛选空态 + 清空入口。
      await tester.tap(find.text('#晴天'));
      await tester.pumpAndSettle();
      expect(find.text('暂无相关评论'), findsOneWidget);
      expect(find.text('查看全部评论'), findsOneWidget);
      expect(find.text('重试后分类结果'), findsNothing);
      expect(find.text('好评'), findsOneWidget);

      await tester.tap(find.text('查看全部评论'));
      await tester.pumpAndSettle();
      expect(api.queries.last['kind'], 'default');
      expect(api.queries.last['page'], 1);
      expect(find.text('默认排序评论'), findsOneWidget);
      expect(find.text('暂无相关评论'), findsNothing);
      expect(_chip(tester, '全部').selected, isTrue);
    });
    testWidgets('热词筛选期间禁用排序控件且不重复请求；清空筛选后恢复排序', (tester) async {
      final api = _FakeCommentExtraApi(
        defaultHandler: (page, pageSize) async => _chipsResponse,
        hotwordHandler: (word, page, pageSize) async => {
          'status': 1,
          'error_code': 0,
          'current_page': 1,
          'maxPage': 1,
          'list': [
            {'id': 301, 'content': '热词筛选结果', 'user_name': '丁'},
          ],
        },
      );
      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();

      const sortDisabledHint = '热词筛选暂不支持切换排序';
      expect(find.byTooltip(sortDisabledHint), findsNothing);

      await tester.tap(find.text('#晴天'));
      await tester.pumpAndSettle();
      expect(api.hotwordCalls, hasLength(1));
      expect(find.text('热词筛选结果'), findsOneWidget);
      expect(find.byTooltip(sortDisabledHint), findsOneWidget);

      // 禁用态下点击「最新」不触发新请求、不改变结果。
      await tester.tap(find.text('最新'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(api.hotwordCalls, hasLength(1));
      expect(api.queries, hasLength(1));
      expect(find.text('热词筛选结果'), findsOneWidget);
      expect(find.byTooltip(sortDisabledHint), findsOneWidget);

      // 清空筛选后恢复可排序。
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      expect(api.queries.last['kind'], 'default');
      expect(find.text('默认排序评论'), findsOneWidget);
      expect(find.byTooltip(sortDisabledHint), findsNothing);

      await tester.tap(find.text('最新'));
      await tester.pumpAndSettle();
      expect(api.queries.last['kind'], 'newest');
    });
  });

  group('评论数刷新', () {
    const comment = MusicCommentItem(
      id: 1,
      content: '一条评论',
      userName: '甲',
    );

    testWidgets('优先调用 commentCount(hash/specialId) 并回调 onCountChanged', (
      tester,
    ) async {
      final counts = <int?>[];
      final api = _FakeCommentExtraApi(
        defaultItems: const [comment],
        defaultCount: 1,
        countHandler: (call) async => {
          'status': 1,
          'error_code': 0,
          'data': {'count': '128'},
        },
      );

      await tester.pumpWidget(
        _host(
          api,
          hash: ' HASH1 ',
          specialId: ' POOL1 ',
          onCountChanged: counts.add,
        ),
      );
      await tester.pumpAndSettle();
      expect(counts, [1]);

      await tester.tap(find.byTooltip('刷新评论数'));
      await tester.pumpAndSettle();

      expect(api.countCalls, hasLength(1));
      expect(api.countCalls.single, {'hash': 'HASH1', 'specialId': 'POOL1'});
      expect(counts, [1, 128]);
      expect(find.text('评论数已更新'), findsOneWidget);
      await _drainSnackBar(tester);
    });

    testWidgets('commentCount 失败信封不回调并提示失败，恢复后可重试成功', (
      tester,
    ) async {
      final counts = <int?>[];
      var attempts = 0;
      final api = _FakeCommentExtraApi(
        defaultItems: const [comment],
        defaultCount: 1,
        countHandler: (call) async {
          attempts++;
          if (attempts == 1) {
            return {'status': 0, 'err_code': 30001, 'error': '统计服务不可用'};
          }
          return {
            'status': 200,
            'data': {'comment_count': 77},
          };
        },
      );

      await tester.pumpWidget(
        _host(api, hash: 'HASH1', onCountChanged: counts.add),
      );
      await tester.pumpAndSettle();
      expect(counts, [1]);

      await tester.tap(find.byTooltip('刷新评论数'));
      await tester.pumpAndSettle();
      expect(attempts, 1);
      expect(counts, [1]);
      expect(find.textContaining('评论数刷新失败'), findsOneWidget);
      expect(_refreshButton(tester).onPressed, isNotNull);

      await tester.tap(find.byTooltip('刷新评论数'));
      await tester.pumpAndSettle();
      expect(api.countCalls, hasLength(2));
      expect(counts, [1, 77]);
      expect(find.text('评论数已更新'), findsOneWidget);
      await _drainSnackBar(tester);
    });

    testWidgets('未配置 hash/specialId 时回退首屏 count；带 childrenid 时走 specialId', (
      tester,
    ) async {
      // 1) 无 hash/specialId/childrenid -> 回退 musicComments(page:1, pageSize:1)。
      var calls = 0;
      final counts = <int?>[];
      final api = _FakeCommentExtraApi(
        defaultHandler: (page, pageSize) async {
          calls++;
          return MusicCommentResponse(
            count: 55 + calls,
            list: const [comment],
          );
        },
      );
      await tester.pumpWidget(_host(api, onCountChanged: counts.add));
      await tester.pumpAndSettle();
      expect(counts, [56]);

      await tester.tap(find.byTooltip('刷新评论数'));
      await tester.pumpAndSettle();
      expect(api.countCalls, isEmpty);
      expect(api.queries, hasLength(2));
      expect(api.queries.last['kind'], 'default');
      expect(api.queries.last['page'], 1);
      expect(api.queries.last['pageSize'], 1);
      expect(counts, [56, 57]);
      await _drainSnackBar(tester);

      // 2) 列表响应带 childrenid -> 刷新走 commentCount(specialId: childrenid)。
      final counts2 = <int?>[];
      final api2 = _FakeCommentExtraApi(
        defaultItems: const [comment],
        defaultCount: 3,
        childrenid: 'CHILD9',
        countHandler: (call) async => {
          'status': 1,
          'error_code': 0,
          'count': 66,
        },
      );
      await tester.pumpWidget(
        _host(
          api2,
          key: const ValueKey('childrenid-list'),
          onCountChanged: counts2.add,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('刷新评论数'));
      await tester.pumpAndSettle();
      expect(api2.countCalls, hasLength(1));
      expect(api2.countCalls.single, {'hash': null, 'specialId': 'CHILD9'});
      expect(counts2.last, 66);
      await _drainSnackBar(tester);
    });

    testWidgets('刷新评论数忙碌态禁用按钮并防重复点击', (tester) async {
      final completer = Completer<Map<String, dynamic>>();
      final counts = <int?>[];
      final api = _FakeCommentExtraApi(
        defaultItems: const [comment],
        defaultCount: 1,
        countHandler: (call) => completer.future,
      );

      await tester.pumpWidget(
        _host(api, hash: 'HASH1', onCountChanged: counts.add),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('刷新评论数'));
      await tester.pump();
      expect(api.countCalls, hasLength(1));
      expect(_refreshButton(tester).onPressed, isNull);
      await tester.tap(find.byTooltip('刷新评论数'), warnIfMissed: false);
      await tester.pump();
      expect(api.countCalls, hasLength(1));

      completer.complete({'status': 1, 'error_code': 0, 'count': 5});
      await tester.pump();
      await tester.pumpAndSettle();
      expect(api.countCalls, hasLength(1));
      expect(counts, [1, 5]);
      expect(_refreshButton(tester).onPressed, isNotNull);
      await _drainSnackBar(tester);
    });

    testWidgets('CommentPage 透传 hash/specialId/onCountChanged 到评论列表', (
      tester,
    ) async {
      final counts = <int?>[];
      final api = _FakeCommentExtraApi(
        defaultItems: const [comment],
        defaultCount: 1,
        countHandler: (call) async => {
          'status': 1,
          'error_code': 0,
          'count': 42,
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CommentPage(
            api: api,
            mixsongid: '123',
            currentUserId: 7,
            hash: 'HASH_PAGE',
            specialId: 'POOL_PAGE',
            onCountChanged: counts.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final list = tester.widget<CommentListView>(
        find.byType(CommentListView),
      );
      expect(list.currentUserId, 7);
      expect(list.hash, 'HASH_PAGE');
      expect(list.specialId, 'POOL_PAGE');
      expect(list.onCountChanged, isNotNull);

      await tester.tap(find.byTooltip('刷新评论数'));
      await tester.pumpAndSettle();
      expect(api.countCalls.single, {
        'hash': 'HASH_PAGE',
        'specialId': 'POOL_PAGE',
      });
      expect(counts.last, 42);
      await _drainSnackBar(tester);
    });
  });
}
