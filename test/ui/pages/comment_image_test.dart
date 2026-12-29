// 评论配图：主评论 / 楼层回复缩略图渲染与全屏预览。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/comment_list_view.dart';
import 'package:shiyin_music/ui/widgets/artwork.dart';

class _FailingImageHttpClient extends Fake implements HttpClient {
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    throw const SocketException('no image network in widget test');
  }
}

class _FakeImageCommentApi extends Fake implements MusicApi {
  _FakeImageCommentApi({
    required this.items,
    this.floorRaw = const {'status': 1, 'error_code': 0, 'list': []},
  });

  final List<MusicCommentItem> items;
  final Map<String, dynamic> floorRaw;

  @override
  Future<MusicCommentResponse> musicComments(
    String mixsongid, {
    int page = 1,
    int pageSize = 30,
  }) async {
    return MusicCommentResponse(
      count: items.length,
      list: page == 1 ? items : const [],
    );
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
  }) async {
    return floorRaw;
  }
}

Widget _host(MusicApi api) {
  return MaterialApp(
    home: Scaffold(
      body: CommentListView(api: api, mixsongid: '123'),
    ),
  );
}

Finder _thumbLabel(String label) => find.bySemanticsLabel(label);

List<ResizeImage> _resizeImages(WidgetTester tester) => tester
    .widgetList<Image>(find.byType(Image))
    .map((widget) => widget.image)
    .whereType<ResizeImage>()
    .toList();

void _mockNoImageNetwork() {
  debugNetworkImageHttpClientProvider = () => _FailingImageHttpClient();
  addTearDown(() => debugNetworkImageHttpClientProvider = null);
}

/// Flutter 的 _verifyInvariants 在 addTearDown 之前执行，需在测试体末尾显式复位。
void _unmockImageNetwork() => debugNetworkImageHttpClientProvider = null;

List<CommentImage> _images(int count) => [
  for (var i = 1; i <= count; i++)
    CommentImage(url: 'https://img.example/$i.jpg', width: 800, height: 600),
];

void main() {
  testWidgets('带图评论展示缩略图，点击打开全屏翻页预览', (tester) async {
    _mockNoImageNetwork();
    final api = _FakeImageCommentApi(
      items: const [
        MusicCommentItem(
          id: 1,
          content: '带图评论',
          userName: '甲',
          images: [
            CommentImage(
              url: 'https://img.example/1.jpg',
              width: 1080,
              height: 1920,
            ),
            CommentImage(
              url: 'https://img.example/2.jpg',
              width: 1440,
              height: 633,
            ),
          ],
        ),
        MusicCommentItem(id: 2, content: '纯文字评论', userName: '乙'),
      ],
    );

    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();

    expect(find.text('带图评论'), findsOneWidget);
    expect(find.text('纯文字评论'), findsOneWidget);
    expect(find.byType(RetryableNetworkImage), findsNWidgets(2));
    final thumbResizes = _resizeImages(tester);
    expect(thumbResizes, isNotEmpty);
    // 评论配图宽高比不固定：必须等比缩放，不能走 exact 拉伸成方形。
    expect(
      thumbResizes.every((resize) => resize.policy == ResizeImagePolicy.fit),
      isTrue,
    );
    expect(thumbResizes.length, 2);
    // 竖图解码框高大于宽、横图宽大于高，保证 cover 裁剪时短边分辨率充足。
    expect(thumbResizes[0].height!, greaterThan(thumbResizes[0].width!));
    expect(thumbResizes[1].width!, greaterThan(thumbResizes[1].height!));
    expect(_thumbLabel('查看评论图片 1/2'), findsOneWidget);
    expect(_thumbLabel('查看评论图片 2/2'), findsOneWidget);

    await tester.tap(_thumbLabel('查看评论图片 1/2'));
    await tester.pumpAndSettle();

    expect(find.text('1/2'), findsOneWidget);
    expect(find.byType(PageView), findsOneWidget);
    final viewerResizes = _resizeImages(tester);
    expect(viewerResizes, isNotEmpty);
    expect(
      viewerResizes.every(
        (resize) =>
            resize.policy == ResizeImagePolicy.fit &&
            (resize.width ?? 0) > 600 &&
            resize.width == resize.height,
      ),
      isTrue,
    );

    // 方向键翻页，不被全局快进/切歌快捷键抢占。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);

    // 窗口尺寸变化不应改变已打开预览的解码尺寸（避免反复重新下载）。
    final decodeBeforeResize = viewerResizes.first.width;
    tester.view.physicalSize = const Size(1600, 1200);
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    final resizedViewerImages = _resizeImages(tester);
    expect(resizedViewerImages, isNotEmpty);
    expect(resizedViewerImages.first.width, decodeBeforeResize);

    // 未放大时水平滑动应交给 PageView 翻页。
    await tester.drag(find.byType(PageView), const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);

    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsNothing);
    _unmockImageNetwork();
  });

  testWidgets('空 URL 与非法协议被忽略，协议相对地址补全为 https', (tester) async {
    _mockNoImageNetwork();
    final api = _FakeImageCommentApi(
      items: const [
        MusicCommentItem(
          id: 3,
          content: '混排配图',
          images: [
            CommentImage(url: ''),
            CommentImage(url: '   '),
            CommentImage(),
            CommentImage(url: 'data:image/png;base64,AAAA'),
            CommentImage(url: '//cdn.example/a.jpg', width: 0, height: 0),
            CommentImage(
              url: 'http://webimg.example/b.jpg',
              width: 100,
              height: 10000,
            ),
          ],
        ),
      ],
    );

    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();

    expect(find.text('混排配图'), findsOneWidget);
    expect(find.byType(RetryableNetworkImage), findsNWidgets(2));
    expect(_thumbLabel('查看评论图片 1/2'), findsOneWidget);
    expect(_thumbLabel('查看评论图片 2/2'), findsOneWidget);
    final urls = tester
        .widgetList<RetryableNetworkImage>(find.byType(RetryableNetworkImage))
        .map((widget) => widget.url)
        .toList();
    expect(urls, ['https://cdn.example/a.jpg', 'http://webimg.example/b.jpg']);
    _unmockImageNetwork();
  });

  testWidgets('超过 9 张显示 +N 并从首张隐藏图开始预览，Esc 可退出', (tester) async {
    _mockNoImageNetwork();
    final api = _FakeImageCommentApi(
      items: [MusicCommentItem(id: 4, content: '十图评论', images: _images(10))],
    );

    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();

    expect(find.text('+2'), findsOneWidget);
    expect(_thumbLabel('另有 2 张评论图片，点击查看更多'), findsOneWidget);
    expect(find.byType(RetryableNetworkImage), findsNWidgets(8));

    await tester.tap(_thumbLabel('另有 2 张评论图片，点击查看更多'));
    await tester.pumpAndSettle();

    expect(find.text('9/10'), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.text('10/10'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('9/10'), findsNothing);
    _unmockImageNetwork();
  });

  testWidgets('快速连点只打开一层预览', (tester) async {
    _mockNoImageNetwork();
    final api = _FakeImageCommentApi(
      items: [MusicCommentItem(id: 5, content: '双图', images: _images(2))],
    );

    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();

    await tester.tap(_thumbLabel('查看评论图片 1/2'));
    // 预览路由已盖住列表，第二次点击落在模态遮罩上，防重门控应阻止叠加。
    await tester.tap(_thumbLabel('查看评论图片 2/2'), warnIfMissed: false);
    await tester.pumpAndSettle();

    expect(find.byType(CloseButton), findsOneWidget);
    expect(find.text('1/2'), findsOneWidget);
    _unmockImageNetwork();
  });

  testWidgets('窄屏下多图缩略图不溢出', (tester) async {
    _mockNoImageNetwork();
    tester.view.physicalSize = const Size(280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final api = _FakeImageCommentApi(
      items: [MusicCommentItem(id: 6, content: '窄屏', images: _images(3))],
    );
    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();

    expect(find.byType(RetryableNetworkImage), findsNWidgets(3));
    _unmockImageNetwork();
  });

  testWidgets('楼层回复的配图同样展示并可预览', (tester) async {
    _mockNoImageNetwork();
    final api = _FakeImageCommentApi(
      items: const [
        MusicCommentItem(
          id: 10,
          tid: 'tid-10',
          content: '主评论',
          userName: '甲',
          replyNum: 1,
        ),
      ],
      floorRaw: const {
        'status': 1,
        'error_code': 0,
        'list': [
          {
            'id': 101,
            'content': '带图回复',
            'user_name': '乙',
            'images': [
              {
                'url': 'https://img.example/reply.jpg',
                'width': 800,
                'height': 600,
              },
            ],
          },
        ],
      },
    );

    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();

    await tester.tap(find.text('1 条回复'));
    await tester.pumpAndSettle();

    expect(find.text('带图回复'), findsOneWidget);
    expect(_thumbLabel('查看评论图片 1/1'), findsOneWidget);

    await tester.tap(_thumbLabel('查看评论图片 1/1'));
    await tester.pumpAndSettle();
    expect(find.text('1/1'), findsOneWidget);
    _unmockImageNetwork();
  });
}
