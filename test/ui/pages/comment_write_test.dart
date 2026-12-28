// CommentListView 评论交互：排序切换、发评论、回复、删除。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/api_client.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/comment_list_view.dart';

class _CommentQuery {
  const _CommentQuery({
    required this.kind,
    required this.mixsongid,
    required this.childrenId,
    required this.page,
    required this.pageSize,
  });

  final String kind;
  final String mixsongid;
  final String? childrenId;
  final int page;
  final int pageSize;
}

class _FakeCommentApi extends Fake implements MusicApi {
  _FakeCommentApi({
    this.defaultItems = const [],
    this.topLikedItems = const [],
    this.topLikedMoreItems = const [],
    this.newestItems = const [],
    this.sendError,
    this.replyError,
    this.deleteError,
  });

  final List<MusicCommentItem> defaultItems;
  final List<MusicCommentItem> topLikedItems;

  /// 最热排序第 2 页及以后返回的列表（用于翻页测试）。
  final List<MusicCommentItem> topLikedMoreItems;
  final List<MusicCommentItem> newestItems;
  final String childrenid = 'pool-123';
  final Object? sendError;
  final Object? replyError;
  final Object? deleteError;

  final queries = <_CommentQuery>[];
  final sendCalls = <Map<String, Object?>>[];
  final replyCalls = <Map<String, Object?>>[];
  final deleteCalls = <Map<String, Object?>>[];

  MusicCommentResponse _response(List<MusicCommentItem> items) {
    return MusicCommentResponse(
      count: items.length,
      childrenid: childrenid,
      list: items,
    );
  }

  @override
  Future<MusicCommentResponse> musicComments(
    String mixsongid, {
    int page = 1,
    int pageSize = 30,
  }) async {
    queries.add(
      _CommentQuery(
        kind: 'default',
        mixsongid: mixsongid,
        childrenId: null,
        page: page,
        pageSize: pageSize,
      ),
    );
    return _response(defaultItems);
  }

  @override
  Future<MusicCommentResponse> musicTopLikedComments(
    String mixsongid, {
    String? hash,
    String? childrenId,
    int page = 1,
    int pageSize = 20,
  }) async {
    queries.add(
      _CommentQuery(
        kind: 'topLiked',
        mixsongid: mixsongid,
        childrenId: childrenId,
        page: page,
        pageSize: pageSize,
      ),
    );
    return _response(page == 1 ? topLikedItems : topLikedMoreItems);
  }

  @override
  Future<MusicCommentResponse> musicNewestComments(
    String mixsongid, {
    String? hash,
    String? childrenId,
    int page = 1,
    int pageSize = 20,
  }) async {
    queries.add(
      _CommentQuery(
        kind: 'newest',
        mixsongid: mixsongid,
        childrenId: childrenId,
        page: page,
        pageSize: pageSize,
      ),
    );
    return _response(newestItems);
  }

  @override
  Future<void> sendMusicComment({
    required String mixsongid,
    required String content,
    String? name,
  }) async {
    sendCalls.add({'mixsongid': mixsongid, 'content': content, 'name': name});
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

Widget _host(_FakeCommentApi api, {int? currentUserId}) {
  return MaterialApp(
    home: Scaffold(
      body: CommentListView(
        api: api,
        mixsongid: '123',
        currentUserId: currentUserId,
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

IconButton _sendButton(WidgetTester tester) {
  return tester.widget<IconButton>(
    find.widgetWithIcon(IconButton, Icons.send_rounded),
  );
}

void main() {
  group('排序切换', () {
    testWidgets('默认排序首屏调用 musicComments；切最热/最新调用对应接口并展示列表', (
      tester,
    ) async {
      final api = _FakeCommentApi(
        defaultItems: const [
          MusicCommentItem(id: 1, content: '默认排序评论', userName: '甲'),
        ],
        topLikedItems: const [
          MusicCommentItem(id: 2, content: '最热排序评论', userName: '乙'),
        ],
        newestItems: const [
          MusicCommentItem(id: 3, content: '最新排序评论', userName: '丙'),
        ],
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();

      expect(find.text('默认排序评论'), findsOneWidget);
      expect(api.queries, hasLength(1));
      expect(api.queries.last.kind, 'default');
      expect(api.queries.last.mixsongid, '123');
      expect(api.queries.last.page, 1);
      expect(api.queries.last.pageSize, 30);

      await tester.tap(find.text('最热'));
      await tester.pumpAndSettle();

      expect(api.queries.last.kind, 'topLiked');
      expect(api.queries.last.mixsongid, '123');
      expect(api.queries.last.childrenId, 'pool-123');
      expect(api.queries.last.page, 1);
      expect(api.queries.last.pageSize, 30);
      expect(find.text('最热排序评论'), findsOneWidget);
      expect(find.text('默认排序评论'), findsNothing);

      await tester.tap(find.text('最新'));
      await tester.pumpAndSettle();

      expect(api.queries.last.kind, 'newest');
      expect(api.queries.last.childrenId, 'pool-123');
      expect(api.queries.last.page, 1);
      expect(api.queries.last.pageSize, 30);
      expect(find.text('最新排序评论'), findsOneWidget);
      expect(find.text('最热排序评论'), findsNothing);
    });

    testWidgets('最热排序下加载更多继续调用 musicTopLikedComments 的第 2 页', (
      tester,
    ) async {
      final api = _FakeCommentApi(
        defaultItems: const [
          MusicCommentItem(id: 1, content: '默认排序评论', userName: '甲'),
        ],
        topLikedItems: List.generate(
          30,
          (i) => MusicCommentItem(
            id: 100 + i,
            content: '最热评论$i',
            userName: '用户$i',
          ),
        ),
        topLikedMoreItems: const [
          MusicCommentItem(id: 999, content: '最热第二页评论', userName: '丁'),
        ],
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();

      await tester.tap(find.text('最热'));
      await tester.pumpAndSettle();
      expect(find.text('最热评论0'), findsOneWidget);

      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();

      final pageTwo = api.queries
          .where((q) => q.kind == 'topLiked' && q.page == 2)
          .toList();
      expect(pageTwo, hasLength(1));
      expect(pageTwo.single.childrenId, 'pool-123');
      expect(pageTwo.single.pageSize, 30);
      expect(find.text('最热第二页评论'), findsOneWidget);
    });
  });

  group('发表评论', () {
    testWidgets('输入文本点发送调用 sendMusicComment，成功后刷新列表并清空输入框', (
      tester,
    ) async {
      final api = _FakeCommentApi(
        defaultItems: const [
          MusicCommentItem(id: 1, content: '第一条评论', userName: '甲'),
        ],
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();
      expect(_sendButton(tester).onPressed, isNull);

      final fieldBefore = tester.widget<TextField>(find.byType(TextField));
      expect(fieldBefore.decoration?.hintText, '说点什么…');

      await tester.enterText(find.byType(TextField), '  新评论内容  ');
      await tester.pump();
      expect(_sendButton(tester).onPressed, isNotNull);

      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();

      expect(api.sendCalls, hasLength(1));
      expect(api.sendCalls.single['mixsongid'], '123');
      expect(api.sendCalls.single['content'], '新评论内容');
      expect(api.replyCalls, isEmpty);
      // 成功后重新加载首屏（保持当前默认排序）。
      expect(api.queries, hasLength(2));
      expect(api.queries.last.kind, 'default');
      expect(api.queries.last.page, 1);
      expect(find.textContaining('评论已发布'), findsOneWidget);

      final fieldAfter = tester.widget<TextField>(find.byType(TextField));
      expect(fieldAfter.controller!.text, isEmpty);
      expect(fieldAfter.decoration?.hintText, '说点什么…');

      await _drainSnackBar(tester);
    });

    testWidgets('发送失败显示服务端原因并保留已输入文本', (tester) async {
      const errorMessage = '发送评论失败：请先登录酷狗账号后再发表评论。';
      final api = _FakeCommentApi(
        defaultItems: const [
          MusicCommentItem(id: 1, content: '第一条评论', userName: '甲'),
        ],
        sendError: ApiException(errorMessage),
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '登录前的评论');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();

      expect(api.sendCalls, hasLength(1));
      expect(find.textContaining(errorMessage), findsOneWidget);
      expect(find.textContaining('评论已发布'), findsNothing);
      // 失败不刷新列表，且保留输入文本。
      expect(api.queries, hasLength(1));
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, '登录前的评论');

      await _drainSnackBar(tester);
    });
  });

  group('回复评论', () {
    const target = MusicCommentItem(
      id: 42,
      content: '原评论内容',
      userName: '小明',
      userId: 7,
    );

    testWidgets('点击回复后发送调用 replyMusicComment 且参数正确，成功后清空回复目标并刷新', (
      tester,
    ) async {
      final api = _FakeCommentApi(defaultItems: const [target]);

      await tester.pumpWidget(_host(api, currentUserId: 7));
      await tester.pumpAndSettle();

      await tester.tap(find.text('回复'));
      await tester.pump();

      expect(find.text('回复 @小明'), findsOneWidget);
      var field = tester.widget<TextField>(find.byType(TextField));
      expect(field.decoration?.hintText, '回复 @小明…');

      // 取消回复目标后恢复默认提示。
      await tester.tap(find.text('取消'));
      await tester.pump();
      expect(find.text('回复 @小明'), findsNothing);
      field = tester.widget<TextField>(find.byType(TextField));
      expect(field.decoration?.hintText, '说点什么…');

      // 再次点击回复并发送。
      await tester.tap(find.text('回复'));
      await tester.pump();
      expect(find.text('回复 @小明'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '我也觉得');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();

      expect(api.replyCalls, hasLength(1));
      final call = api.replyCalls.single;
      expect(call['mixsongid'], '123');
      expect(call['tid'], '42');
      expect(call['content'], '我也觉得');
      expect(call['pid'], '0');
      // 仅回复主评论：不传 replyUserName/replyContent，避免后端拼接引用正文。
      expect(call['replyUserName'], isNull);
      expect(call['replyContent'], isNull);
      expect(api.sendCalls, isEmpty);
      expect(api.queries, hasLength(2));
      expect(find.textContaining('回复已发布'), findsOneWidget);
      // 成功后清空回复目标与输入框。
      expect(find.text('回复 @小明'), findsNothing);
      field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isEmpty);
      expect(field.decoration?.hintText, '说点什么…');

      await _drainSnackBar(tester);
    });

    testWidgets('模型 tid 与 id 不同时回复优先传 tid', (tester) async {
      const targetWithTid = MusicCommentItem(
        id: 42,
        tid: 'tid-9001',
        content: '原评论内容',
        userName: '小明',
        userId: 7,
      );
      final api = _FakeCommentApi(defaultItems: const [targetWithTid]);

      await tester.pumpWidget(_host(api, currentUserId: 7));
      await tester.pumpAndSettle();

      await tester.tap(find.text('回复'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '按 tid 回复');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();

      expect(api.replyCalls, hasLength(1));
      expect(api.replyCalls.single['tid'], 'tid-9001');
      expect(api.replyCalls.single['pid'], '0');
      expect(api.replyCalls.single['replyUserName'], isNull);
      expect(api.replyCalls.single['replyContent'], isNull);

      await _drainSnackBar(tester);
    });

    testWidgets('回复失败显示服务端原因并保留输入文本与回复目标', (tester) async {
      const errorMessage = '回复评论失败：评论不存在';
      final api = _FakeCommentApi(
        defaultItems: const [target],
        replyError: ApiException(errorMessage),
      );

      await tester.pumpWidget(_host(api, currentUserId: 7));
      await tester.pumpAndSettle();

      await tester.tap(find.text('回复'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '回复内容');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();

      expect(api.replyCalls, hasLength(1));
      expect(find.textContaining(errorMessage), findsOneWidget);
      expect(api.queries, hasLength(1));
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, '回复内容');
      expect(find.text('回复 @小明'), findsOneWidget);
      expect(field.decoration?.hintText, '回复 @小明…');

      await _drainSnackBar(tester);
    });
  });

  group('删除评论', () {
    const ownComment = MusicCommentItem(
      id: 11,
      content: '我的评论',
      userName: '我',
      userId: 7,
    );
    const otherComment = MusicCommentItem(
      id: 12,
      content: '别人的评论',
      userName: '他',
      userId: 8,
    );

    testWidgets('currentUserId 为空或与评论作者不一致时不显示删除按钮', (tester) async {
      final api = _FakeCommentApi(
        defaultItems: const [ownComment, otherComment],
      );

      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();
      expect(find.text('回复'), findsNWidgets(2));
      expect(find.text('删除'), findsNothing);

      await tester.pumpWidget(_host(api, currentUserId: 99));
      await tester.pumpAndSettle();
      expect(find.text('回复'), findsNWidgets(2));
      expect(find.text('删除'), findsNothing);
    });

    testWidgets('本人评论显示删除，确认后调用 deleteMusicComment 并刷新列表', (tester) async {
      final api = _FakeCommentApi(
        defaultItems: const [ownComment, otherComment],
      );

      await tester.pumpWidget(_host(api, currentUserId: 7));
      await tester.pumpAndSettle();

      // 仅本人评论展示删除。
      expect(find.text('删除'), findsOneWidget);

      // 取消不调用接口。
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.text('删除这条评论？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.deleteCalls, isEmpty);
      expect(find.text('删除这条评论？'), findsNothing);

      // 确认删除。
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.pumpAndSettle();

      expect(api.deleteCalls, hasLength(1));
      expect(api.deleteCalls.single['mixsongid'], '123');
      expect(api.deleteCalls.single['commentId'], '11');
      // 主评论删除不传 tid。
      expect(api.deleteCalls.single['tid'], isNull);
      expect(api.queries, hasLength(2));
      expect(api.queries.last.kind, 'default');
      expect(find.textContaining('已删除'), findsOneWidget);

      await _drainSnackBar(tester);
    });

    testWidgets('删除失败显示服务端原因且不刷新列表', (tester) async {
      const errorMessage = '删除评论失败：无权删除该评论';
      final api = _FakeCommentApi(
        defaultItems: const [ownComment],
        deleteError: ApiException(errorMessage),
      );

      await tester.pumpWidget(_host(api, currentUserId: 7));
      await tester.pumpAndSettle();

      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.pumpAndSettle();

      expect(api.deleteCalls, hasLength(1));
      expect(find.textContaining(errorMessage), findsOneWidget);
      expect(api.queries, hasLength(1));

      await _drainSnackBar(tester);
    });
  });

  group('MusicCommentItem.fromJson 模型兼容', () {
    test('comment_id 与 id 不同时优先 comment_id，tid 缺省回退为 id 字符串', () {
      final item = MusicCommentItem.fromJson({'comment_id': 9001, 'id': 1001});
      expect(item.id, 9001);
      expect(item.tid, '9001');
    });

    test('id 非数字而 comment_id 有效时 id 取自 comment_id', () {
      final item = MusicCommentItem.fromJson({
        'id': 'not-a-number',
        'comment_id': '456',
      });
      expect(item.id, 456);
      expect(item.tid, '456');
    });

    test('显式 tid 优先于 id 回退，cid 作为第三顺位', () {
      final withTid = MusicCommentItem.fromJson({
        'comment_id': 111,
        'tid': 'tid-222',
      });
      expect(withTid.id, 111);
      expect(withTid.tid, 'tid-222');

      final onlyCid = MusicCommentItem.fromJson({'cid': 789});
      expect(onlyCid.id, 789);
      expect(onlyCid.tid, '789');
    });
  });
}
