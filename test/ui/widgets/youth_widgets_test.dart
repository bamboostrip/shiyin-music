import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/youth_extras.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/widgets/youth_widgets.dart';

class _FakeSongDetailApi extends Fake implements MusicApi {
  _FakeSongDetailApi(this.responses);

  final List<Object> responses;
  final List<List<String>> calls = <List<String>>[];

  @override
  Future<Map<String, dynamic>> youthChannelSongDetail(
    String globalCollectionId,
    String fileid,
  ) {
    calls.add(<String>[globalCollectionId, fileid]);
    if (responses.isEmpty) return Future.value(<String, dynamic>{});
    final next = responses.removeAt(0);
    if (next is Future<Map<String, dynamic>>) return next;
    if (next is Exception) return Future<Map<String, dynamic>>.error(next);
    return Future.value(next as Map<String, dynamic>);
  }
}

ThemeData _lightTheme() => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF5B8DEF)),
);

ThemeData _darkTheme() => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF5B8DEF),
    brightness: Brightness.dark,
  ),
);

Widget _wrap(
  Widget child, {
  ThemeData? theme,
  double textScale = 1.0,
  bool inScaffold = true,
}) {
  return MaterialApp(
    theme: theme ?? _lightTheme(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: inScaffold ? Scaffold(body: child) : child,
  );
}

Map<String, dynamic> _detailRaw({
  String title = '夜曲',
  String? description = '这首歌背后的故事',
}) {
  return <String, dynamic>{
    'status': 1,
    'errcode': 0,
    'data': <String, dynamic>{
      'fileid': 'f1',
      'hash': 'h1',
      'songname': title,
      'singername': '周杰伦',
      'album_name': '十一月的萧邦',
      'timelen': 225000,
      'description': ?description,
    },
  };
}

void main() {
  group('YouthSubscribeButton', () {
    testWidgets('未订阅/已订阅/忙碌态展示与点击回调', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _wrap(
          Center(
            child: YouthSubscribeButton(
              subscribed: false,
              busy: false,
              onPressed: () => taps++,
            ),
          ),
        ),
      );
      expect(find.text('订阅'), findsOneWidget);
      expect(find.byType(FilledButton), findsOneWidget);
      await tester.tap(find.byType(FilledButton));
      expect(taps, 1);

      await tester.pumpWidget(
        _wrap(
          Center(
            child: YouthSubscribeButton(
              subscribed: true,
              busy: false,
              onPressed: () => taps++,
            ),
          ),
        ),
      );
      expect(find.text('已订阅'), findsOneWidget);
      expect(find.byType(OutlinedButton), findsOneWidget);
      final outlined = tester.widget<OutlinedButton>(
        find.byType(OutlinedButton),
      );
      expect(outlined.onPressed, isNotNull);
      await tester.tap(find.byType(OutlinedButton));
      expect(taps, 2);

      await tester.pumpWidget(
        _wrap(
          Center(
            child: YouthSubscribeButton(
              subscribed: false,
              busy: true,
              onPressed: () => taps++,
            ),
          ),
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final filled = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(filled.onPressed, isNull);
      await tester.tap(find.byType(FilledButton), warnIfMissed: false);
      expect(taps, 2);
    });
  });

  group('YouthChannelCard', () {
    YouthChannel buildChannel() => const YouthChannel(
      globalCollectionId: 'g1',
      title: '深夜电台',
      description: '治愈系音乐故事合集',
      creator: '小酷',
      songCount: 12,
      subscribed: false,
    );

    testWidgets('展示标题/描述/元信息，卡片与订阅按钮点击互不干扰', (tester) async {
      var cardTaps = 0;
      var subTaps = 0;
      await tester.pumpWidget(
        _wrap(
          ListView(
            children: [
              YouthChannelCard(
                key: const ValueKey('card_g1'),
                channel: buildChannel(),
                onTap: () => cardTaps++,
                onSubscribeToggle: () => subTaps++,
              ),
            ],
          ),
        ),
      );
      expect(find.text('深夜电台'), findsOneWidget);
      expect(find.text('治愈系音乐故事合集'), findsOneWidget);
      expect(find.text('小酷 · 12 首歌曲'), findsOneWidget);
      expect(find.text('订阅'), findsOneWidget);

      await tester.tap(find.text('深夜电台'));
      expect(cardTaps, 1);

      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('youth_subscribe_g1')),
          matching: find.byType(FilledButton),
        ),
      );
      expect(subTaps, 1);
      expect(cardTaps, 1);
    });

    testWidgets('已订阅 + 忙碌态禁用订阅按钮', (tester) async {
      await tester.pumpWidget(
        _wrap(
          ListView(
            children: [
              YouthChannelCard(
                channel: const YouthChannel(
                  globalCollectionId: 'g2',
                  title: '已订阅频道',
                  subscribed: true,
                ),
                busy: true,
                onSubscribeToggle: () {},
              ),
            ],
          ),
        ),
      );
      expect(find.text('已订阅'), findsOneWidget);
      final outlined = tester.widget<OutlinedButton>(
        find.byType(OutlinedButton),
      );
      expect(outlined.onPressed, isNull);
    });

    testWidgets('深色主题 + 大字号窄屏不溢出', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrap(
          ListView(
            children: [
              YouthChannelCard(
                channel: const YouthChannel(
                  globalCollectionId: 'g1',
                  title: '一个名字非常非常长的青春概念版频道标题',
                  description: '很长的频道描述文案，用来验证在大字号与窄屏下不会发生布局溢出。',
                  creator: '官方频道运营账号',
                  songCount: 128,
                  subscribed: true,
                ),
                onTap: () {},
                onSubscribeToggle: () {},
              ),
            ],
          ),
          theme: _darkTheme(),
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('一个名字非常非常长的青春概念版频道标题'), findsOneWidget);
    });
  });

  group('YouthLoadMoreFooter', () {
    testWidgets('加载更多 / 加载中 / 失败重试 / 没有更多', (tester) async {
      var loadMoreTaps = 0;
      await tester.pumpWidget(
        _wrap(
          YouthLoadMoreFooter(
            loading: false,
            hasError: false,
            hasMore: true,
            onLoadMore: () => loadMoreTaps++,
          ),
        ),
      );
      expect(find.text('加载更多'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('youth_load_more_button')));
      expect(loadMoreTaps, 1);

      await tester.pumpWidget(
        _wrap(
          YouthLoadMoreFooter(
            loading: true,
            hasError: false,
            hasMore: true,
            onLoadMore: () => loadMoreTaps++,
          ),
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.pumpWidget(
        _wrap(
          YouthLoadMoreFooter(
            loading: false,
            hasError: true,
            hasMore: true,
            onLoadMore: () => loadMoreTaps++,
          ),
        ),
      );
      expect(find.text('加载更多失败'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('youth_load_more_retry')));
      expect(loadMoreTaps, 2);

      await tester.pumpWidget(
        _wrap(
          YouthLoadMoreFooter(
            loading: false,
            hasError: false,
            hasMore: false,
            onLoadMore: () => loadMoreTaps++,
            endText: '没有更多频道了',
          ),
        ),
      );
      expect(find.text('没有更多频道了'), findsOneWidget);
    });
  });

  group('YouthSongDetailSheet', () {
    testWidgets('加载中 → 展示歌曲信息与音乐故事', (tester) async {
      final completer = Completer<Map<String, dynamic>>();
      final api = _FakeSongDetailApi([completer.future]);
      await tester.pumpWidget(
        _wrap(
          YouthSongDetailSheet(
            api: api,
            globalCollectionId: 'g1',
            fileid: 'f1',
          ),
        ),
      );
      expect(find.text('歌曲详情'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(api.calls, [
        ['g1', 'f1'],
      ]);

      completer.complete(_detailRaw());
      await tester.pumpAndSettle();
      expect(find.text('夜曲'), findsOneWidget);
      expect(find.text('周杰伦'), findsOneWidget);
      expect(find.text('专辑：十一月的萧邦'), findsOneWidget);
      expect(find.text('时长：03:45'), findsOneWidget);
      expect(find.text('音乐故事'), findsOneWidget);
      expect(find.text('这首歌背后的故事'), findsOneWidget);
    });

    testWidgets('失败信封展示重试，重试成功后展示详情；空数据显示空态', (tester) async {
      final api = _FakeSongDetailApi([
        <String, dynamic>{
          'status': 0,
          'errcode': 403,
          'error': '无权查看',
          'data': <String, dynamic>{},
        },
        _detailRaw(title: '重试后的歌', description: null),
        <String, dynamic>{'status': 1, 'data': <String, dynamic>{}},
      ]);
      await tester.pumpWidget(
        _wrap(
          YouthSongDetailSheet(
            api: api,
            globalCollectionId: 'g1',
            fileid: 'f2',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('服务暂时不可用，请稍后重试'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('youth_song_detail_retry')));
      await tester.pumpAndSettle();
      expect(find.text('重试后的歌'), findsOneWidget);
      expect(find.text('专辑：十一月的萧邦'), findsOneWidget);
      expect(find.text('音乐故事'), findsNothing);

      await tester.pumpWidget(
        _wrap(
          YouthSongDetailSheet(
            key: ValueKey('sheet_f3'),
            api: api,
            globalCollectionId: 'g1',
            fileid: 'f3',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无歌曲详情'), findsOneWidget);
      expect(api.calls.length, 3);
    });

    testWidgets('show() 以底部弹层打开并可关闭；深色主题 + 大字号不溢出', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _FakeSongDetailApi([_detailRaw()]);
      await tester.pumpWidget(
        MaterialApp(
          theme: _darkTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2.0)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => YouthSongDetailSheet.show(
                    context,
                    api: api,
                    globalCollectionId: 'g1',
                    fileid: 'f1',
                  ),
                  child: const Text('打开详情'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开详情'));
      await tester.pumpAndSettle();
      expect(find.text('歌曲详情'), findsOneWidget);
      expect(find.text('夜曲'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('歌曲详情'), findsNothing);
    });
  });

  group('YouthLoginGuide', () {
    testWidgets('展示标题/副文案并触发登录回调', (tester) async {
      var loginTaps = 0;
      await tester.pumpWidget(
        _wrap(
          YouthLoginGuide(
            icon: Icons.dynamic_feed_outlined,
            title: '登录后查看青春动态',
            subtitle: '登录酷狗账号后可查看动态',
            onLogin: () => loginTaps++,
          ),
        ),
      );
      expect(find.text('登录后查看青春动态'), findsOneWidget);
      expect(find.text('登录酷狗账号后可查看动态'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('youth_login_button')));
      expect(loginTaps, 1);
    });
  });
}
