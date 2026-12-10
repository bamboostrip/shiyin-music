// 评论输入条（issue #47）：
// - 列表加载成功后底部出现输入条，发送时把 childrenid / 正文交给 API；
// - 发送成功后静默刷新第 1 页，不整页转圈。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/comment_list_view.dart';

class _FakeCommentApi implements MusicApi {
  final sent = <String>[];
  int listCalls = 0;

  @override
  Future<MusicCommentResponse> musicComments(
    String mixsongid, {
    int page = 1,
    int pageSize = 30,
  }) async {
    listCalls++;
    return MusicCommentResponse.fromJson({
      'childrenid': '123',
      'count': 1,
      'list': [
        {'id': 1, 'content': '先到的评论', 'user_name': 'A', 'addtime': '刚刚'},
      ],
    });
  }

  @override
  Future<void> sendMusicComment({
    required String mixsongid,
    required String content,
    String? childrenid,
    String? songName,
  }) async {
    sent.add('$childrenid|$content');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('评论输入条发送评论并刷新列表', (tester) async {
    final api = _FakeCommentApi();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentListView(api: api, mixsongid: '88', songName: '测试歌曲'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('先到的评论'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);

    await tester.enterText(find.byType(TextField), '测试评论');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    // childrenid 来自列表响应，正文去除首尾空白。
    expect(api.sent, ['123|测试评论']);
    // 发送成功后刷新第 1 页（首屏 1 次 + 刷新 1 次）。
    expect(api.listCalls, 2);
    expect(find.text('测试评论'), findsNothing);
  });
}
