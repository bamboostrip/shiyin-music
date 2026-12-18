import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/core/services/player_frame_driver.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/widgets/folia_lyrics/folia_lyrics_view.dart';

const _lines = <LyricLine>[
  LyricLine(
    time: Duration.zero,
    text: '星光落在窗前',
    translation: 'Starlight at the window',
    romanization: 'xing guang luo zai chuang qian',
    words: [
      LyricWord(
        time: Duration.zero,
        duration: Duration(milliseconds: 500),
        text: '星光',
      ),
      LyricWord(
        time: Duration(milliseconds: 500),
        duration: Duration(milliseconds: 500),
        text: '落在',
      ),
      LyricWord(
        time: Duration(seconds: 1),
        duration: Duration(milliseconds: 900),
        text: '窗前',
      ),
    ],
  ),
  LyricLine(
    time: Duration(seconds: 4),
    text: '让晚风慢慢唱',
    translation: 'Let the evening breeze sing',
    romanization: 'rang wan feng man man chang',
  ),
  LyricLine(
    time: Duration(seconds: 8),
    text: '我们向着远方',
    translation: 'We head for the distance',
  ),
  LyricLine(time: Duration(seconds: 12), text: '直到天边发亮'),
];

const _stageGestureKey = ValueKey('folia_stage_gesture');

Widget _host({
  List<LyricLine> lines = _lines,
  Duration position = Duration.zero,
  bool isPlaying = false,
  bool isPageVisible = true,
  bool tickerModeEnabled = true,
  double lyricScale = 1,
  String seed = 'test-song',
  bool showTranslation = true,
  bool showRomanization = false,
  ValueChanged<Duration>? onSeek,
  VoidCallback? onLongPress,
  double width = 360,
  double height = 560,
}) {
  return MaterialApp(
    home: Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: SizedBox(
          width: width,
          height: height,
          child: TickerMode(
            enabled: tickerModeEnabled,
            child: FoliaLyricsView(
              lines: lines,
              currentPosition: position,
              isPlaying: isPlaying,
              isPageVisible: isPageVisible,
              lyricScale: lyricScale,
              paletteSeed: seed,
              showTranslation: showTranslation,
              showRomanization: showRomanization,
              onSeek: onSeek ?? (_) {},
              onLongPress: onLongPress,
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('静止时用 Canvas 画出舞台、当前句和翻译，语义同步', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_host());

    expect(find.byType(FoliaLyricsView), findsOneWidget);
    expect(find.byKey(const ValueKey('folia_stage_canvas')), findsOneWidget);
    expect(
      find.bySemanticsLabel('星光落在窗前\nStarlight at the window'),
      findsOneWidget,
    );
    final dynamic state = tester.state(find.byType(FoliaLyricsView));
    expect(state.activeIndexForTest as int, 0);
    expect(state.isAnimatingForTest as bool, isFalse);
    expect(state.cachedArtworkCountForTest as int, lessThanOrEqualTo(3));
    expect(state.cachedArtworkCountForTest as int, greaterThan(0));
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    semantics.dispose();
  });

  testWidgets('外部位置更新驱动换句、翻译/音译优先级与字号重建', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(position: const Duration(seconds: 4, milliseconds: 200)),
    );
    final dynamic state = tester.state(find.byType(FoliaLyricsView));
    expect(state.activeIndexForTest as int, 1);
    expect(
      find.bySemanticsLabel('让晚风慢慢唱\nLet the evening breeze sing'),
      findsOneWidget,
    );

    await tester.pumpWidget(
      _host(
        position: const Duration(seconds: 4, milliseconds: 200),
        showTranslation: false,
        showRomanization: true,
        lyricScale: 1.35,
        width: 390,
        height: 610,
      ),
    );
    await tester.pump();
    expect(
      find.bySemanticsLabel('让晚风慢慢唱\nrang wan feng man man chang'),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel('让晚风慢慢唱\nLet the evening breeze sing'),
      findsNothing,
    );
    expect(state.activeIndexForTest as int, 1);
    expect(state.cachedArtworkCountForTest as int, lessThanOrEqualTo(3));

    await tester.pumpWidget(
      _host(
        position: const Duration(seconds: 4, milliseconds: 200),
        showTranslation: false,
        showRomanization: false,
      ),
    );
    await tester.pump();
    expect(find.bySemanticsLabel('让晚风慢慢唱'), findsOneWidget);

    // 歌词时间戳之外的末端保持最后一句；回到前奏则显示首句但未开始扫光。
    await tester.pumpWidget(_host(position: const Duration(minutes: 2)));
    await tester.pump();
    expect(state.activeIndexForTest as int, 3);
    await tester.pumpWidget(_host(position: const Duration(seconds: 1)));
    await tester.pump();
    expect(state.activeIndexForTest as int, 0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    semantics.dispose();
  });

  testWidgets('只有播放且可见才挂共享帧驱动；暂停、隐藏、TickerMode 关闭和卸载都停表', (tester) async {
    await tester.pumpWidget(
      _host(position: const Duration(seconds: 1), isPlaying: true),
    );
    final dynamic state = tester.state(find.byType(FoliaLyricsView));
    expect(state.isAnimatingForTest as bool, isTrue);
    expect(PlayerFrameDriver.instance.hasListeners, isTrue);
    final before = state.displayedPositionForTest as Duration;
    await tester.pump(const Duration(milliseconds: 48));
    final after = state.displayedPositionForTest as Duration;
    expect(
      after - before,
      greaterThanOrEqualTo(const Duration(milliseconds: 32)),
    );
    expect(after - before, lessThanOrEqualTo(const Duration(milliseconds: 64)));

    await tester.pumpWidget(
      _host(position: const Duration(seconds: 1), isPlaying: false),
    );
    await tester.pump();
    expect(state.isAnimatingForTest as bool, isFalse);
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);
    expect(
      state.displayedPositionForTest as Duration,
      const Duration(seconds: 1),
    );
    await tester.pump(const Duration(milliseconds: 160));
    expect(
      state.displayedPositionForTest as Duration,
      const Duration(seconds: 1),
    );

    await tester.pumpWidget(
      _host(
        position: const Duration(seconds: 1),
        isPlaying: true,
        isPageVisible: false,
      ),
    );
    await tester.pump();
    expect(state.isAnimatingForTest as bool, isFalse);
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);

    await tester.pumpWidget(
      _host(
        position: const Duration(seconds: 1),
        isPlaying: true,
        tickerModeEnabled: false,
      ),
    );
    await tester.pump();
    expect(state.isAnimatingForTest as bool, isFalse);
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);

    await tester.pumpWidget(
      _host(position: const Duration(seconds: 1), isPlaying: true),
    );
    await tester.pump();
    expect(state.isAnimatingForTest as bool, isTrue);
    final beforeDispose = state.displayedPositionForTest as Duration;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);
    expect(
      state.displayedPositionForTest as Duration,
      beforeDispose,
      reason: '卸载后不再有帧回调修改状态',
    );
  });

  testWidgets('上滑进入浏览，预览下一句；点击时间胶囊 seek 并恢复跟随', (tester) async {
    final seenSeeks = <Duration>[];
    await tester.pumpWidget(
      _host(position: const Duration(seconds: 1), onSeek: seenSeeks.add),
    );
    final dynamic state = tester.state(find.byType(FoliaLyricsView));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_stageGestureKey)),
    );
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -42));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(state.isBrowsingForTest as bool, isTrue);
    expect(state.previewIndexForTest as int, 1);
    expect(state.activeIndexForTest as int, 0, reason: '浏览不改变实际播放进度');
    expect(state.cachedArtworkCountForTest as int, lessThanOrEqualTo(3));
    expect(
      find.byKey(const ValueKey('folia_lyric_seek_pointer_button')),
      findsOneWidget,
    );
    expect(find.text('00:04'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('folia_lyric_seek_pointer_button')),
    );
    await tester.pump();
    expect(seenSeeks, [const Duration(seconds: 4)]);
    expect(state.isBrowsingForTest as bool, isFalse);
    expect(state.previewIndexForTest, isNull);
    expect(
      find.byKey(const ValueKey('folia_lyric_seek_pointer_button')),
      findsNothing,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('浏览后静置四秒自动回到播放焦点；长按触发进度弹层回调', (tester) async {
    var longPresses = 0;
    await tester.pumpWidget(
      _host(
        position: const Duration(seconds: 1),
        isPlaying: false,
        onLongPress: () => longPresses++,
      ),
    );
    final dynamic state = tester.state(find.byType(FoliaLyricsView));
    final stage = find.byKey(_stageGestureKey);

    await tester.longPress(stage);
    await tester.pump();
    expect(longPresses, 1);
    expect(state.isBrowsingForTest as bool, isFalse);

    final gesture = await tester.startGesture(tester.getCenter(stage));
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -42));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(state.previewIndexForTest as int, 1);

    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(state.isBrowsingForTest as bool, isFalse);
    expect(state.previewIndexForTest, isNull);
    expect(
      find.byKey(const ValueKey('folia_lyric_seek_pointer_button')),
      findsNothing,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('切歌换种子会清空浏览态并换配色缓存，空歌词不占用帧驱动', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(position: const Duration(seconds: 1), seed: 'A'),
    );
    final dynamic state = tester.state(find.byType(FoliaLyricsView));

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_stageGestureKey)),
    );
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -42));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(state.isBrowsingForTest as bool, isTrue);

    await tester.pumpWidget(
      _host(
        position: Duration.zero,
        seed: 'B',
        isPlaying: true,
        lines: const [LyricLine(time: Duration.zero, text: '新歌的第一句')],
      ),
    );
    await tester.pump();
    expect(state.isBrowsingForTest as bool, isFalse);
    expect(find.bySemanticsLabel('新歌的第一句'), findsOneWidget);
    expect(state.cachedArtworkCountForTest as int, lessThanOrEqualTo(3));

    await tester.pumpWidget(
      _host(
        position: Duration.zero,
        seed: 'B',
        isPlaying: true,
        lines: const [],
      ),
    );
    await tester.pump();
    expect(state.isAnimatingForTest as bool, isFalse);
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);
    expect(find.byType(FoliaLyricsView), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    semantics.dispose();
  });

  testWidgets('逐字裁剪跟随文字自身坐标：后段点亮像素显著多于前段', (tester) async {
    final boundaryKey = GlobalKey();
    const timedLines = [
      LyricLine(
        time: Duration.zero,
        text: '让星光照亮前方',
        translation: 'Let the stars light the way',
        words: [
          LyricWord(
            time: Duration.zero,
            duration: Duration(seconds: 2),
            text: '让星光照亮前方',
          ),
        ],
      ),
      LyricLine(time: Duration(seconds: 4), text: '下一句'),
    ];

    Future<int> countBrightPixels(Duration position) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: _host(lines: timedLines, position: position),
        ),
      );
      await tester.pump();
      final boundary =
          boundaryKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      final result = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data;
      });
      final bytes = result!.buffer.asUint8List();
      var bright = 0;
      for (var i = 0; i < bytes.length; i += 4) {
        if (bytes[i] + bytes[i + 1] + bytes[i + 2] > 640) bright++;
      }
      return bright;
    }

    // 两次的入场/缩放都已完成（>420ms），背景与星尘相位相同（暂停不积分），
    // 只差扫光覆盖的字符数。若裁剪路径漏掉 TextPainter 左上角偏移，亮字会
    // 被裁到画布外，两张图都没有高亮像素，此用例会失败。
    final early = await countBrightPixels(const Duration(milliseconds: 480));
    final late = await countBrightPixels(const Duration(milliseconds: 1650));
    expect(early, greaterThan(20), reason: '前半段已经点亮的字必须真实可见');
    expect(late, greaterThan(early * 1.4), reason: '后段更多字进入高亮状态');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
