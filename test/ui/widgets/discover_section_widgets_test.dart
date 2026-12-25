import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/discover_extras.dart';
import 'package:shiyin_music/models/song.dart';
import 'package:shiyin_music/ui/widgets/discover_section_widgets.dart';

Widget _wrap(Widget child, {double textScale = 1.0}) {
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

Song _song(String name, String hash) => Song(
  id: 'id_$hash',
  title: name,
  artist: '$name歌手',
  hash: hash,
);

void main() {
  testWidgets('DiscoverSection：empty 整块隐藏', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const DiscoverSection(
          title: '隐藏板块',
          status: DiscoverSectionStatus.empty,
        ),
      ),
    );
    expect(find.text('隐藏板块'), findsNothing);
  });

  testWidgets('DiscoverSection：loading / ready 展示', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const Column(
          children: [
            DiscoverSection(
              title: '加载板块',
              status: DiscoverSectionStatus.loading,
            ),
            DiscoverSection(
              title: '就绪板块',
              status: DiscoverSectionStatus.ready,
              child: Text('就绪内容'),
            ),
          ],
        ),
      ),
    );
    expect(find.text('加载板块'), findsOneWidget);
    expect(find.text('加载中…'), findsOneWidget);
    expect(find.text('就绪板块'), findsOneWidget);
    expect(find.text('就绪内容'), findsOneWidget);
  });

  testWidgets('DiscoverSection：失败展示紧凑重试行并触发重试', (tester) async {
    var retried = 0;
    await tester.pumpWidget(
      _wrap(
        DiscoverSection(
          title: '失败板块',
          status: DiscoverSectionStatus.failed,
          errorMessage: 'socket error',
          onRetry: () => retried++,
        ),
      ),
    );
    expect(find.text('失败板块'), findsOneWidget);
    expect(find.textContaining('加载失败'), findsOneWidget);
    expect(find.textContaining('网络连接失败'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '重试'));
    expect(retried, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DiscoverSection：登录提示与引导文案', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const Column(
          children: [
            DiscoverSection(
              title: '好友板块',
              status: DiscoverSectionStatus.loginRequired,
              hintText: '登录后查看每日好友推荐',
            ),
            DiscoverSection(
              title: 'AI 板块',
              status: DiscoverSectionStatus.guide,
              hintText: '播放几首歌后，为你生成 AI 推荐',
            ),
          ],
        ),
      ),
    );
    expect(find.text('登录后查看每日好友推荐'), findsOneWidget);
    expect(find.text('播放几首歌后，为你生成 AI 推荐'), findsOneWidget);
  });

  testWidgets('DiscoverCoverRail：横向卡片、可播放/不可播放角标与点击', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final songs = [_song('歌曲A', 'HA'), _song('歌曲B', 'HB'), _song('歌曲C', 'HC')];
    final tapped = <String>[];
    await tester.pumpWidget(
      _wrap(
        DiscoverCoverRail<Song>(
          items: songs,
          itemWidth: 112,
          titleOf: (song) => song.title,
          subtitleOf: (song) => song.artist,
          coverOf: (song) => song.coverUrl,
          onTapOf: (song) => song.hash == 'HC' ? null : () => tapped.add(song.hash),
        ),
      ),
    );
    expect(find.byType(ListView), findsOneWidget);
    expect(find.text('歌曲A'), findsOneWidget);
    expect(find.text('歌曲B'), findsOneWidget);
    // 可播放条目 2 个，各带一枚播放角标；不可播放条目无角标。
    expect(find.byIcon(Icons.play_arrow_rounded), findsNWidgets(2));

    await tester.tap(find.text('歌曲A'));
    expect(tapped, ['HA']);
    await tester.tap(find.text('歌曲C'), warnIfMissed: false);
    expect(tapped, ['HA']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DiscoverCoverRail：宽屏切换为网格，放大字号不溢出', (tester) async {
    tester.view.physicalSize = const Size(1100, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final items = [
      _song('这是一个很长很长的歌曲名称用来测试两行省略效果', 'H1'),
      _song('歌曲二', 'H2'),
      _song('歌曲三', 'H3'),
      _song('歌曲四', 'H4'),
      _song('歌曲五', 'H5'),
    ];
    await tester.pumpWidget(
      _wrap(
        DiscoverCoverRail<Song>(
          items: items,
          itemWidth: 112,
          titleOf: (song) => song.title,
          subtitleOf: (song) => song.artist,
          coverOf: (song) => song.coverUrl,
          onTapOf: (song) => () {},
        ),
        textScale: 2.0,
      ),
    );
    expect(find.byType(GridView), findsOneWidget);
    expect(find.byType(ListView), findsNothing);
    expect(find.text('歌曲二'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DiscoverBannerCarousel：滑动切换与点击回调', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    DiscoverCardItem? tapped;
    final cards = [
      DiscoverCardItem(
        id: 'b1',
        title: '第一张',
        songs: [_song('横幅歌一', 'HB1')],
      ),
      DiscoverCardItem(
        id: 'b2',
        title: '第二张',
        songs: [_song('横幅歌二', 'HB2')],
      ),
    ];
    await tester.pumpWidget(
      _wrap(
        DiscoverBannerCarousel(
          cards: cards,
          onTapOf: (card) => card.hasSongs ? () => tapped = card : null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第一张'), findsOneWidget);
    await tester.tap(find.text('第一张'));
    expect(tapped?.id, 'b1');

    await tester.drag(find.byType(PageView), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.text('第二张'), findsOneWidget);
    await tester.tap(find.text('第二张'));
    expect(tapped?.id, 'b2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('DiscoverBannerCarousel：无歌卡片不可点且无手型光标', (tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var tapCount = 0;
    final cards = [
      const DiscoverCardItem(id: 'static', title: '静态横幅'),
      DiscoverCardItem(
        id: 'playable',
        title: '可播横幅',
        songs: [_song('可播歌', 'HB')],
      ),
    ];
    await tester.pumpWidget(
      _wrap(
        DiscoverBannerCarousel(
          cards: cards,
          onTapOf: (card) => card.hasSongs ? () => tapCount++ : null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final clickCursor = find.byWidgetPredicate(
      (widget) =>
          widget is MouseRegion && widget.cursor == SystemMouseCursors.click,
    );
    expect(find.text('静态横幅'), findsOneWidget);
    // 无歌横幅：静态展示，无手型光标，点击无效。
    expect(clickCursor, findsNothing);
    await tester.tap(find.text('静态横幅'));
    expect(tapCount, 0);

    // 可播横幅：有手型光标且点击回调生效。
    await tester.drag(find.byType(PageView), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.text('可播横幅'), findsOneWidget);
    expect(clickCursor, findsWidgets);
    await tester.tap(find.text('可播横幅'));
    expect(tapCount, 1);
    expect(tester.takeException(), isNull);
  });
}
