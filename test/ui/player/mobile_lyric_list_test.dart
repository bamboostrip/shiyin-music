import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/player/karaoke_painter.dart';
import 'package:shiyin_music/ui/player/lyric_line_motion.dart';
import 'package:shiyin_music/ui/player/lyric_karaoke_text.dart';
import 'package:shiyin_music/ui/player/lyric_seek_pointer_button.dart';
import 'package:shiyin_music/ui/player/mobile_lyric_list.dart';

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  /// 歌词样式设置（issue #42）：本文件用例不验证样式，用默认值即可。
  @override
  LyricAppearance lyricAppearance = LyricAppearance.defaults;
  @override
  bool isPersonalFmActive = false;

  @override
  bool isLoadingPersonalFm = false;

  @override
  Future<bool> startPersonalFm({List<Song>? initialSongs}) async => false;

  _FakePlayerController({
    Duration initialPosition = Duration.zero,
    bool initialIsPlaying = false,
  }) : _position = initialPosition,
       _isPlaying = initialIsPlaying;

  Duration _position;
  final bool _isPlaying;
  Duration? lastSeekPosition;
  int seekCalls = 0;

  @override
  Duration get smoothPosition => _position;

  @override
  Duration get position => _position;

  @override
  bool get isPlaying => _isPlaying;

  @override
  bool get isScrubbing => false;

  @override
  bool get isPreparing => false;

  @override
  List<LyricLine> lyrics = [];

  @override
  int activeLyricIndex = 0;

  final ValueNotifier<Duration> _posNotifier = ValueNotifier(Duration.zero);

  @override
  ValueNotifier<Duration> get positionListenable => _posNotifier;

  void updatePosition(Duration newPos, int newActiveIndex) {
    _position = newPos;
    activeLyricIndex = newActiveIndex;
    _posNotifier.value = newPos;
    notifyListeners();
  }

  @override
  Future<void> seekToAndPlay(Duration targetPosition) async {
    seekCalls++;
    lastSeekPosition = targetPosition;
    _position = targetPosition;
    _posNotifier.value = targetPosition;
    notifyListeners();
  }

  // 歌词进度偏移（PlayerController 接口）：测试默认零偏移。
  @override
  Duration get lyricPosition => smoothPosition;

  @override
  Duration lyricOffset = Duration.zero;

  @override
  bool get hasLyricOffset => false;

  @override
  String get lyricOffsetLabel => '无偏移';

  @override
  Future<void> adjustLyricOffset(Duration delta) async {}

  @override
  Future<void> resetLyricOffset() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 测量某行文本相对列表视口中心的纵向位置（用于断言 38% 焦点线对齐）。
double _lineCenterDy(WidgetTester tester, Key listKey, String text) {
  final listBox = tester.renderObject<RenderBox>(find.byKey(listKey));
  final lineBox = tester.renderObject<RenderBox>(find.text(text));
  return lineBox.localToGlobal(
    lineBox.size.center(Offset.zero),
    ancestor: listBox,
  ).dy;
}

List<LyricLine> _generateLyrics(int count) => List.generate(
  count,
  (i) => LyricLine(time: Duration(seconds: i * 5), text: 'Lyric line number $i'),
);

const _listKey = ValueKey('mobile_lyric_list');

Widget _wrap(MobileLyricList child) => MaterialApp(
  home: Scaffold(
    body: SizedBox(width: 360, height: 640, child: child),
  ),
);

void main() {
  final testLyrics = [
    const LyricLine(
      time: Duration(seconds: 0),
      text: 'First line of lyric',
      translation: '第一句歌词',
    ),
    const LyricLine(
      time: Duration(seconds: 5),
      text: 'Second line of lyric',
      translation: '第二句歌词',
      romanization: 'di er ju ge ci',
    ),
    const LyricLine(
      time: Duration(seconds: 10),
      text: 'Third line of lyric',
      translation: '第三句歌词',
    ),
  ];

  testWidgets(
    'MobileLyricList renders lines and translations based on switches',
    (tester) async {
      final player = _FakePlayerController();
      player.lyrics = testLyrics;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 640,
              child: MobileLyricList(
                player: player,
                songHash: 'hash1',
                lyrics: testLyrics,
                activeIndex: 0,
                showTranslation: true,
                showRomanization: false,
                lyricScale: 1.0,
                isPageVisible: true,
              ),
            ),
          ),
        ),
      );

      expect(find.text('First line of lyric'), findsOneWidget);
      expect(find.text('第一句歌词'), findsOneWidget);
      expect(find.text('di er ju ge ci'), findsNothing);

      // Rebuild with romanization enabled
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 640,
              child: MobileLyricList(
                player: player,
                songHash: 'hash1',
                lyrics: testLyrics,
                activeIndex: 0,
                showTranslation: false,
                showRomanization: true,
                lyricScale: 1.0,
                isPageVisible: true,
              ),
            ),
          ),
        ),
      );

      expect(find.text('di er ju ge ci'), findsOneWidget);
      expect(find.text('第一句歌词'), findsNothing);
    },
  );

  testWidgets('Tapping a lyric line triggers seekToAndPlay', (tester) async {
    final player = _FakePlayerController();
    player.lyrics = testLyrics;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 640,
            child: MobileLyricList(
              player: player,
              songHash: 'hash1',
              lyrics: testLyrics,
              activeIndex: 0,
              showTranslation: false,
              showRomanization: false,
              lyricScale: 1.0,
              isPageVisible: true,
            ),
          ),
        ),
      ),
    );

    // Tap on second line
    await tester.tap(find.text('Second line of lyric'));
    await tester.pump();

    expect(player.seekCalls, 1);
    expect(player.lastSeekPosition, const Duration(seconds: 5));
  });

  testWidgets('Scrolling lyric list shows seek pointer button', (tester) async {
    final player = _FakePlayerController();
    player.lyrics = testLyrics;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 640,
            child: MobileLyricList(
              player: player,
              songHash: 'hash1',
              lyrics: testLyrics,
              activeIndex: 0,
              showTranslation: false,
              showRomanization: false,
              lyricScale: 1.0,
              isPageVisible: true,
            ),
          ),
        ),
      ),
    );

    // Drag list
    await tester.drag(find.text('First line of lyric'), const Offset(0, -60));
    await tester.pump();

    final seekPointer = find.byKey(
      const ValueKey('mobile_lyric_seek_pointer_button'),
    );
    expect(seekPointer, findsOneWidget);

    // Tapping seek pointer triggers seek
    await tester.tap(seekPointer);
    await tester.pump();

    expect(player.seekCalls, 1);
  });

  testWidgets('选句跳转按歌词偏移补偿反推音频位置', (tester) async {
    Future<void> pumpAndTap({
      required Duration offset,
      required String lineText,
      required Duration expectedTarget,
    }) async {
      final player = _FakePlayerController();
      player.lyrics = testLyrics;
      player.lyricOffset = offset;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 640,
              child: MobileLyricList(
                key: UniqueKey(),
                player: player,
                songHash: 'hash1',
                lyrics: testLyrics,
                activeIndex: 0,
                showTranslation: false,
                showRomanization: false,
                lyricScale: 1.0,
                isPageVisible: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text(lineText));
      await tester.pump();
      expect(player.seekCalls, 1);
      expect(player.lastSeekPosition, expectedTarget);
    }

    // 正偏移 = 歌词提前：第 2 句(5s) 需在 4.5s 起播才刚好高亮
    await pumpAndTap(
      offset: const Duration(milliseconds: 500),
      lineText: 'Second line of lyric',
      expectedTarget: const Duration(seconds: 4, milliseconds: 500),
    );

    // 负偏移 = 歌词延后：第 2 句(5s) 需在 5.5s 起播
    await pumpAndTap(
      offset: const Duration(milliseconds: -500),
      lineText: 'Second line of lyric',
      expectedTarget: const Duration(seconds: 5, milliseconds: 500),
    );

    // 首句 0s 在正偏移下反推出负数 → 夹取到 0
    await pumpAndTap(
      offset: const Duration(seconds: 1),
      lineText: 'First line of lyric',
      expectedTarget: Duration.zero,
    );
  });

  testWidgets('时间胶囊显示补偿后时间且点击按补偿后位置跳转', (tester) async {
    final player = _FakePlayerController();
    player.lyrics = testLyrics;
    player.lyricOffset = const Duration(seconds: 1);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 640,
            child: MobileLyricList(
              player: player,
              songHash: 'hash1',
              lyrics: testLyrics,
              activeIndex: 0,
              showTranslation: false,
              showRomanization: false,
              lyricScale: 1.0,
              isPageVisible: true,
            ),
          ),
        ),
      ),
    );

    await tester.drag(find.text('First line of lyric'), const Offset(0, -60));
    await tester.pump();

    final pointer = tester.widget<LyricSeekPointerButton>(
      find.byKey(const ValueKey('mobile_lyric_seek_pointer_button')),
    );
    // 焦点行可能是第 0 句(目标夹 0 → 00:00)或第 1 句(5s-1s → 00:04)，
    // 但绝不能显示未补偿的原始行时间 00:05/00:10。
    expect(pointer.timeText, isNot('00:05'));
    expect(pointer.timeText, isNot('00:10'));

    await tester.tap(
      find.byKey(const ValueKey('mobile_lyric_seek_pointer_button')),
    );
    await tester.pump();

    expect(player.seekCalls, 1);
    expect(
      pointer.timeText,
      formatDuration(player.lastSeekPosition!),
      reason: '胶囊显示的时间必须与实际跳转位置一致',
    );
  });

  testWidgets('手动浏览时出现「回到当前」按钮，点击立即恢复跟随', (tester) async {
    final lyrics = _generateLyrics(40);
    final player = _FakePlayerController();
    player.lyrics = lyrics;
    player.activeLyricIndex = 0;

    await tester.pumpWidget(
      _wrap(
        MobileLyricList(
          key: _listKey,
          player: player,
          songHash: 'hash1',
          lyrics: lyrics,
          activeIndex: 0,
          showTranslation: false,
          showRomanization: false,
          lyricScale: 1.0,
          isPageVisible: true,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('回到当前'), findsNothing);

    await tester.drag(find.text('Lyric line number 0'), const Offset(0, -200));
    await tester.pumpAndSettle();

    expect(find.text('回到当前'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_lyric_seek_pointer_button')),
      findsOneWidget,
    );

    await tester.tap(find.text('回到当前'));
    await tester.pumpAndSettle();

    expect(find.text('回到当前'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_lyric_seek_pointer_button')),
      findsNothing,
    );
    expect(
      _lineCenterDy(tester, _listKey, 'Lyric line number 0'),
      closeTo(640 * 0.38, 30),
    );
  });

  testWidgets(
    'Dragging list preserves active lyric size/style and keeps focused line standard size with heightened color',
    (tester) async {
      final longLyrics = List.generate(
        15,
        (i) => LyricLine(
          time: Duration(seconds: i * 5),
          text: 'Line number $i of lyric song',
        ),
      );
      final player = _FakePlayerController();
      player.lyrics = longLyrics;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 640,
              child: MobileLyricList(
                player: player,
                songHash: 'hash1',
                lyrics: longLyrics,
                activeIndex: 0,
                showTranslation: false,
                showRomanization: false,
                lyricScale: 1.0,
                isPageVisible: true,
              ),
            ),
          ),
        ),
      );

      // Drag list up so a non-playing line moves into center
      await tester.drag(
        find.text('Line number 0 of lyric song'),
        const Offset(0, -180),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final styleWidgets = tester
          .widgetList<AnimatedDefaultTextStyle>(
            find.byType(AnimatedDefaultTextStyle),
          )
          .toList();

      final activeStyles = styleWidgets.where((w) => w.style.fontSize == 26.0);
      expect(activeStyles, isNotEmpty);
      expect(activeStyles.first.style.fontWeight, FontWeight.w900);

      final focusedStyles = styleWidgets.where(
        (w) => w.style.fontSize == 20.0 && (w.style.color?.a ?? 0) > 0.8,
      );
      expect(focusedStyles, isNotEmpty);

      // Normal non-focused, non-playing lines have size 20.0 and lower opacity (alpha 0.35)
      final normalStyles = styleWidgets.where(
        (w) => w.style.fontSize == 20.0 && (w.style.color?.a ?? 0) < 0.5,
      );
      expect(normalStyles, isNotEmpty);
    },
  );

  group('active line positioning', () {
    testWidgets(
      'mid-song entry centers active line on the 38% focus line',
      (tester) async {
        final lyrics = _generateLyrics(40);
        final player = _FakePlayerController();
        player.lyrics = lyrics;
        player.activeLyricIndex = 25;

        await tester.pumpWidget(
          _wrap(
            MobileLyricList(
              key: _listKey,
              player: player,
              songHash: 'hash1',
              lyrics: lyrics,
              activeIndex: 25,
              showTranslation: false,
              showRomanization: false,
              lyricScale: 1.0,
              isPageVisible: true,
            ),
          ),
        );
        await tester.pump();

        expect(
          _lineCenterDy(tester, _listKey, 'Lyric line number 25'),
          closeTo(640 * 0.38, 30),
        );
      },
    );

    testWidgets(
      'isPageVisible false -> true transition centers active line',
      (tester) async {
        final lyrics = _generateLyrics(40);
        final player = _FakePlayerController();
        player.lyrics = lyrics;
        player.activeLyricIndex = 25;

        MobileLyricList build(bool visible) => MobileLyricList(
          key: _listKey,
          player: player,
          songHash: 'hash1',
          lyrics: lyrics,
          activeIndex: 25,
          showTranslation: false,
          showRomanization: false,
          lyricScale: 1.0,
          isPageVisible: visible,
        );

        await tester.pumpWidget(_wrap(build(false)));
        await tester.pump();
        await tester.pumpWidget(_wrap(build(true)));
        await tester.pump();

        expect(
          _lineCenterDy(tester, _listKey, 'Lyric line number 25'),
          closeTo(640 * 0.38, 30),
        );
      },
    );

    testWidgets(
      'deep index in a long list still centers despite row-height estimate drift',
      (tester) async {
        // 150 行且翻译开关打开但行内无翻译数据：固定行高估算(68px)与
        // 真实行高(~43px)偏差随索引线性放大，定位必须靠收敛逻辑兜底。
        final lyrics = _generateLyrics(150);
        final player = _FakePlayerController();
        player.lyrics = lyrics;
        player.activeLyricIndex = 110;

        await tester.pumpWidget(
          _wrap(
            MobileLyricList(
              key: _listKey,
              player: player,
              songHash: 'hash1',
              lyrics: lyrics,
              activeIndex: 110,
              showTranslation: true,
              showRomanization: false,
              lyricScale: 1.0,
              isPageVisible: true,
            ),
          ),
        );
        await tester.pump();

        expect(
          _lineCenterDy(tester, _listKey, 'Lyric line number 110'),
          closeTo(640 * 0.38, 30),
        );
      },
    );

    testWidgets(
      'auto-resume after user scrolls far away and stays idle 3.5s',
      (tester) async {
        final lyrics = _generateLyrics(150);
        final player = _FakePlayerController();
        player.lyrics = lyrics;
        player.activeLyricIndex = 0;

        await tester.pumpWidget(
          _wrap(
            MobileLyricList(
              key: _listKey,
              player: player,
              songHash: 'hash1',
              lyrics: lyrics,
              activeIndex: 0,
              showTranslation: false,
              showRomanization: false,
              lyricScale: 1.0,
              isPageVisible: true,
            ),
          ),
        );
        await tester.pump();

        // 远离正在播放的第 0 行
        await tester.fling(
          find.text('Lyric line number 0'),
          const Offset(0, -3000),
          4000,
        );
        await tester.pumpAndSettle();

        // 歌曲继续播放，切到下一行
        player.updatePosition(const Duration(seconds: 5), 1);
        await tester.pump();

        // 停留超过 3.5s，等待自动恢复 + 恢复动画完成
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        await tester.pump();

        expect(
          _lineCenterDy(tester, _listKey, 'Lyric line number 1'),
          closeTo(640 * 0.38, 30),
        );
      },
    );
  });

  testWidgets('景深样式：当前行对齐 43% 焦点线', (tester) async {
    final lyrics = _generateLyrics(20);
    final player = _FakePlayerController();
    player.lyrics = lyrics;
    player.activeLyricIndex = 5;

    await tester.pumpWidget(
      _wrap(
        MobileLyricList(
          key: _listKey,
          player: player,
          songHash: 'hash1',
          lyrics: lyrics,
          activeIndex: 5,
          showTranslation: false,
          showRomanization: false,
          lyricScale: 1.0,
          isPageVisible: true,
          motionStyle: LyricMotionStyle.depth,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      _lineCenterDy(tester, _listKey, 'Lyric line number 5'),
      closeTo(640 * 0.43, 30),
      reason: '景深样式沿用参考实现的 0.43 焦点线，而不是默认 0.38',
    );
  });

  testWidgets('切换歌词动效样式后当前行重新对齐新焦点线', (tester) async {
    final lyrics = _generateLyrics(20);
    final player = _FakePlayerController();
    player.lyrics = lyrics;
    player.activeLyricIndex = 5;

    MobileLyricList build(LyricMotionStyle style) => MobileLyricList(
      key: _listKey,
      player: player,
      songHash: 'hash1',
      lyrics: lyrics,
      activeIndex: 5,
      showTranslation: false,
      showRomanization: false,
      lyricScale: 1.0,
      isPageVisible: true,
      motionStyle: style,
    );

    await tester.pumpWidget(_wrap(build(LyricMotionStyle.standard)));
    await tester.pumpAndSettle();
    final viewportHeight = tester
        .getSize(find.byKey(_listKey))
        .height;
    expect(
      _lineCenterDy(tester, _listKey, 'Lyric line number 5'),
      closeTo(viewportHeight * 0.38, 8),
    );

    // 切到景深：焦点线从 38% 变 43%，列表应立即补一次定位，
    // 而不是让当前行停在旧位置直到下一次切句。
    await tester.pumpWidget(_wrap(build(LyricMotionStyle.depth)));
    await tester.pumpAndSettle();

    expect(
      _lineCenterDy(tester, _listKey, 'Lyric line number 5'),
      closeTo(viewportHeight * 0.43, 8),
    );
  });

  testWidgets('歌词动效样式：景深给非当前行加图层，标准/灵动零额外图层', (
    tester,
  ) async {
    final player = _FakePlayerController();
    player.lyrics = testLyrics;

    MobileLyricList build(LyricMotionStyle style) => MobileLyricList(
      player: player,
      songHash: 'hash1',
      lyrics: testLyrics,
      activeIndex: 1,
      showTranslation: true,
      showRomanization: false,
      lyricScale: 1.0,
      isPageVisible: true,
      motionStyle: style,
    );

    Finder insideMotion(Type type) => find.descendant(
      of: find.byType(LyricLineMotion),
      matching: find.byType(type),
    );

    // 景深：非当前行按距离模糊（不做 ±3 截断），且没有弹性缩放。
    await tester.pumpWidget(_wrap(build(LyricMotionStyle.depth)));
    await tester.pumpAndSettle();

    expect(insideMotion(ImageFiltered), findsWidgets);
    expect(insideMotion(Transform), findsNothing);

    // 标准样式：同一套歌词不应再有任何模糊/缩放图层。
    await tester.pumpWidget(_wrap(build(LyricMotionStyle.standard)));
    await tester.pumpAndSettle();

    expect(insideMotion(ImageFiltered), findsNothing);
    expect(insideMotion(Transform), findsNothing);

    // 灵动：由整页 Apple 歌词组件接管，行级列表不应再自建图层。
    await tester.pumpWidget(_wrap(build(LyricMotionStyle.lively)));
    await tester.pumpAndSettle();

    expect(insideMotion(ImageFiltered), findsNothing);
    expect(insideMotion(Transform), findsNothing);
  });
  // 歌词样式（issue #42）：字重 / 对齐 / 行距由 LyricAppearance 驱动，
  // 默认档：当前行 900 / 其余行 700、左对齐。
  group('歌词样式设置（issue #42）', () {
    MobileLyricList build(LyricAppearance appearance) => MobileLyricList(
      player: _FakePlayerController(initialPosition: Duration.zero),
      songHash: 'hash1',
      lyrics: testLyrics,
      activeIndex: 0,
      showTranslation: true,
      showRomanization: false,
      lyricScale: 1.0,
      isPageVisible: true,
      appearance: appearance,
    );

    /// 主歌词行的样式挂在 AnimatedDefaultTextStyle 上（Text 自身不带 style，
    /// 由外层继承），译文/音译行则是行内 style。
    TextStyle mainStyleOf(WidgetTester tester, String text) => tester
        .widget<AnimatedDefaultTextStyle>(
          find
              .ancestor(
                of: find.text(text),
                matching: find.byType(AnimatedDefaultTextStyle),
              )
              .first,
        )
        .style;

    TextStyle inlineStyleOf(WidgetTester tester, String text) =>
        tester.widget<Text>(find.text(text)).style!;

    testWidgets('默认外观：左对齐、当前行 900、其余行 700', (tester) async {
      await tester.pumpWidget(_wrap(build(LyricAppearance.defaults)));
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(find.text('First line of lyric')).textAlign,
        TextAlign.left,
      );
      expect(
        mainStyleOf(tester, 'First line of lyric').fontWeight,
        FontWeight.w900,
      );
      expect(inlineStyleOf(tester, '第二句歌词').fontWeight, FontWeight.w700);
    });

    testWidgets('居中 + 更细 + 宽松：对齐与字重随设置变化', (tester) async {
      await tester.pumpWidget(
        _wrap(
          build(
            const LyricAppearance(
              fontWeight: LyricFontWeight.lightest,
              alignment: LyricTextAlignment.center,
              lineSpacing: LyricLineSpacing.loose,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(find.text('First line of lyric')).textAlign,
        TextAlign.center,
      );
      expect(
        mainStyleOf(tester, 'First line of lyric').fontWeight,
        FontWeight.w700,
      );
      expect(inlineStyleOf(tester, '第二句歌词').fontWeight, FontWeight.w500);
    });
  });

  // issue #49：非当前行是 Text（靠 Column 居中也能"看起来居中"），当前行却是
  // KaraokeLinePainter 自绘——对齐必须真的传进 painter 并撑满段宽，否则高亮行
  // 会恒靠左，用户在设置里选「居中」也毫无反应。
  group('逐字高亮行跟随对齐设置（issue #49）', () {
    LyricLine wordedLine() => const LyricLine(
      time: Duration.zero,
      // 故意用短句：短句的段宽最容易收缩成固有宽（issue #49 的触发形态），
      // 长句撑满行宽反而看不出问题。
      text: 'Oh hey',
      words: [
        LyricWord(
          time: Duration.zero,
          duration: Duration(milliseconds: 400),
          text: 'Oh ',
        ),
        LyricWord(
          time: Duration(milliseconds: 400),
          duration: Duration(milliseconds: 800),
          text: 'hey',
        ),
      ],
    );

    /// 播放中且有逐字时间戳 → 当前行走 LyricText / KaraokeLinePainter。
    Future<KaraokeLinePainter> pumpPlayingLine(
      WidgetTester tester,
      LyricTextAlignment alignment,
    ) async {
      final lyrics = [wordedLine()];
      await tester.pumpWidget(
        _wrap(
          MobileLyricList(
            player: _FakePlayerController(
              initialIsPlaying: true,
              initialPosition: const Duration(milliseconds: 900),
            )..lyrics = lyrics,
            songHash: 'hash1',
            lyrics: lyrics,
            activeIndex: 0,
            showTranslation: false,
            showRomanization: false,
            lyricScale: 1.0,
            isPageVisible: true,
            appearance: LyricAppearance(alignment: alignment),
          ),
        ),
      );
      await tester.pump();

      final customPaint = tester.widget<CustomPaint>(
        find
            .descendant(
              of: find.byType(LyricText),
              matching: find.byType(CustomPaint),
            )
            .first,
      );
      // 排版资源由 LyricText 的 State 持有并释放，测试不要插手。
      return customPaint.painter! as KaraokeLinePainter;
    }

    for (final alignment in LyricTextAlignment.values) {
      testWidgets('${alignment.label}：高亮行拿到同一对齐且段宽撑满整行', (tester) async {
        final painter = await pumpPlayingLine(tester, alignment);

        expect(
          tester.widget<LyricText>(find.byType(LyricText)).textAlign,
          alignment.textAlign,
          reason: '对齐必须传进 LyricText（漏传会退回 TextAlign.start，高亮行恒靠左）',
        );
        expect(painter.textAlign, alignment.textAlign);
        // SizedBox 360 - ListView 左右各 20 内边距 = 320：段宽必须等于整行宽，
        // textAlign 才有分配空间（见 karaoke_painter 的 minWidth 说明）。
        expect(
          painter.width,
          320,
          reason: '${alignment.label} 的段宽应撑满整行，而不是收缩成文本固有宽',
        );
      });
    }
  });
}
