import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/comment_extra.dart';

void main() {
  group('评论失败信封判定', () {
    test('status 为 1/200 或缺省且错误码为 0 或缺省时为成功', () {
      expect(isCommentEnvelopeSuccess(const {'status': 1, 'err_code': 0}), isTrue);
      expect(
        isCommentEnvelopeSuccess(const {'status': '200', 'error_code': '0'}),
        isTrue,
      );
      expect(isCommentEnvelopeSuccess(const {}), isTrue);
      expect(
        isCommentEnvelopeSuccess(const {'status': 1, 'errcode': ''}),
        isTrue,
      );
      expect(isCommentEnvelopeSuccess(const {'status': '1'}), isTrue);
    });

    test('非成功 status 或非零错误码均为失败信封', () {
      expect(isCommentEnvelopeSuccess(const {'status': 0, 'err_code': 0}), isFalse);
      expect(
        isCommentEnvelopeSuccess(const {'status': 1, 'error_code': 30001}),
        isFalse,
      );
      expect(
        isCommentEnvelopeSuccess(const {'status': '1', 'errorCode': '1'}),
        isFalse,
      );
      expect(
        isCommentEnvelopeSuccess(const {'status': 200, 'errCode': 2}),
        isFalse,
      );
      expect(isCommentEnvelopeSuccess(const {'err_code': 5}), isFalse);
    });

    test('失败消息按 error/err/msg/message 顺序提取，兼容 data 包络', () {
      expect(
        commentEnvelopeErrorMessage(const {
          'error': '评论服务不可用',
          'msg': '备用消息',
        }),
        '评论服务不可用',
      );
      expect(
        commentEnvelopeErrorMessage(const {'msg': '服务繁忙'}),
        '服务繁忙',
      );
      expect(
        commentEnvelopeErrorMessage(const {
          'status': 0,
          'data': {'message': '嵌套失败原因'},
        }),
        '嵌套失败原因',
      );
      expect(commentEnvelopeErrorMessage(const {'status': 0}), isNull);
    });
  });

  group('CommentListResult 容错解析', () {
    test('失败信封返回 null（区分空数据）', () {
      expect(
        CommentListResult.tryParse(const {
          'status': 0,
          'err_code': 4001,
          'error': '楼层不存在',
        }),
        isNull,
      );
      expect(
        CommentListResult.tryParse(const {'status': 1, 'err_code': 4001}),
        isNull,
      );
      expect(CommentListResult.tryParse(const {}), isNull);
    });

    test('成功空数据返回空列表而非 null', () {
      final result = CommentListResult.tryParse(const {
        'status': 1,
        'error_code': 0,
        'list': [],
      });
      expect(result, isNotNull);
      expect(result!.items, isEmpty);
      expect(result.hasMore, isFalse);
    });

    test('扁平响应：字符串/数字混用、snake_case/camelCase 多候选字段', () {
      final result = CommentListResult.tryParse(const {
        'status': '1',
        'error_code': '0',
        'count': '12',
        'current_page': '1',
        'maxPage': '2',
        'list': [
          {
            'comment_id': '501',
            'content': '楼层回复一',
            'user_name': '小红',
            'userid': '8',
            'reply_num': '2',
            'addtime': '2026-12-25',
          },
          {'id': 502, 'comment_content': '字段别名正文', 'nickname': '小刚'},
          'invalid-entry',
          null,
        ],
        'classify_list': [
          {'id': 5, 'label': '好评', 'cnt': '10'},
          {'type_id': '6', 'name': '剧情', 'count': 2},
        ],
        'hot_word_list': [
          {'content': '晴天', 'count': '3'},
          {'hot_word': '副歌', 'cnt': 1},
          '纯字符串热词',
        ],
      }, page: 1, pageSize: 30);

      expect(result, isNotNull);
      final parsed = result!;
      expect(parsed.items, hasLength(2));
      expect(parsed.items[0].id, 501);
      expect(parsed.items[0].content, '楼层回复一');
      expect(parsed.items[0].userName, '小红');
      expect(parsed.items[0].userId, 8);
      expect(parsed.items[0].replyNum, 2);
      expect(parsed.items[1].id, 502);
      expect(parsed.items[1].content, '字段别名正文');
      expect(parsed.items[1].userName, '小刚');
      expect(parsed.count, 12);
      expect(parsed.currentPage, 1);
      expect(parsed.maxPage, 2);
      expect(parsed.hasMore, isTrue);
      expect(parsed.classifyList, hasLength(2));
      expect(parsed.classifyList[0].id, 5);
      expect(parsed.classifyList[0].typeId, '5');
      expect(parsed.classifyList[0].label, '好评');
      expect(parsed.classifyList[0].cnt, 10);
      expect(parsed.classifyList[1].id, 6);
      expect(parsed.classifyList[1].typeId, '6');
      expect(parsed.classifyList[1].label, '剧情');
      expect(parsed.classifyList[1].cnt, 2);
      expect(parsed.hotWordList, hasLength(3));
      expect(parsed.hotWordList[0].content, '晴天');
      expect(parsed.hotWordList[0].count, 3);
      expect(parsed.hotWordList[1].content, '副歌');
      expect(parsed.hotWordList[1].count, 1);
      expect(parsed.hotWordList[2].content, '纯字符串热词');
    });

    test('未提升的 data 包络与直接 data 数组均可解析', () {
      final nested = CommentListResult.tryParse(const {
        'status': 1,
        'error_code': 0,
        'data': {
          'list': [
            {'id': 11, 'content': '包络内评论', 'replyNum': '3'},
          ],
          'currentPage': 1,
          'maxPage': 1,
          'childrenid': 'POOL-1',
          'classifyList': [
            {'typeId': '9', 'title': '伴奏'},
          ],
          'hotWordList': [
            {'label': '高音'},
          ],
        },
      }, page: 1, pageSize: 30);
      expect(nested, isNotNull);
      expect(nested!.items.single.content, '包络内评论');
      expect(nested.items.single.replyNum, 3);
      expect(nested.hasMore, isFalse);
      expect(nested.childrenid, 'POOL-1');
      expect(nested.classifyList.single.typeId, '9');
      expect(nested.classifyList.single.label, '伴奏');
      expect(nested.hotWordList.single.content, '高音');

      final directList = CommentListResult.tryParse(const {
        'status': 1,
        'data': [
          {'id': 7, 'content': '直接数组评论'},
        ],
      }, page: 1, pageSize: 30);
      expect(directList, isNotNull);
      expect(directList!.items.single.id, 7);
      expect(directList.items.single.content, '直接数组评论');
    });

    test('hasMore 判定：优先显式 has_more，其次 maxPage，最后按满页回退', () {
      final explicit = CommentListResult.tryParse(const {
        'status': 1,
        'has_more': 'false',
        'maxPage': 5,
        'current_page': 1,
        'list': [],
      }, page: 1, pageSize: 30);
      expect(explicit!.hasMore, isFalse);

      final byMaxPage = CommentListResult.tryParse(const {
        'status': 1,
        'maxPage': 3,
        'current_page': 2,
        'list': [
          {'id': 1},
        ],
      }, page: 2, pageSize: 30);
      expect(byMaxPage!.hasMore, isTrue);

      final fullPage = CommentListResult.tryParse({
        'status': 1,
        'list': List.generate(2, (i) => {'id': i + 1, 'content': '评论$i'}),
      }, page: 1, pageSize: 2);
      expect(fullPage!.hasMore, isTrue);

      final partial = CommentListResult.tryParse({
        'status': 1,
        'list': [
          {'id': 1},
        ],
      }, page: 1, pageSize: 2);
      expect(partial!.hasMore, isFalse);
    });
  });

  group('CommentCountResult 解析', () {
    test('失败信封返回 null；成功信封支持多字段与 data 包络', () {
      expect(
        CommentCountResult.tryParse(const {
          'status': 0,
          'err_code': 30001,
          'error': '统计服务不可用',
        }),
        isNull,
      );
      expect(
        CommentCountResult.tryParse(const {'status': 1, 'count': '88'})!.count,
        88,
      );
      expect(
        CommentCountResult.tryParse(const {
          'status': 200,
          'data': {'comment_count': 99},
        })!.count,
        99,
      );
      expect(
        CommentCountResult.tryParse(const {
          'status': 1,
          'data': {'count': '0'},
        })!.count,
        0,
      );
      expect(
        CommentCountResult.tryParse(const {'status': 1, 'msg': 'ok'})!.count,
        isNull,
      );
    });
  });
}
