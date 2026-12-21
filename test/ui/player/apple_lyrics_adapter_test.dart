// 灵动（Apple Music 风）样式消费歌词样式 / 行高公式修正 / 翻译默认所有行
// 静态显示（issue #51 第 3 条）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/player/apple_lyrics_adapter.dart';
import 'package:shiyin_music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:shiyin_music/widgets/apple_lyrics/layout/lyric_aux_scope.dart';
import 'package:shiyin_music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:shiyin_music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:shiyin_music/widgets/apple_lyrics/models/lyric_line.dart'
    as apple;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    debugDesktopFormFactorOverride = false;
    await LyricPreferences.instance.reset();
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  test('非桌面形态：字重/对齐/行距下发到灵动偏好，副行默认所有行', () async {
    await syncAppleLyricPreferences(
      lyricScale: 1.0,
      showTranslation: true,
      showRomanization: false,
      appearance: const LyricAppearance(
        fontWeight: LyricFontWeight.lightest,
        alignment: LyricTextAlignment.center,
        lineSpacing: LyricLineSpacing.compact,
      ),
    );

    final prefs = LyricPreferences.instance;
    expect(
      prefs.fontSize,
      closeTo(LyricPreferences.defaultFontSizeForCurrentPlatform, 0.001),
    );
    expect(prefs.fontWeightValue, 500, reason: '更细档对应其余行 w500');
    expect(prefs.lyricPosition, LyricPosition.center);
    expect(
      prefs.lineSpacing,
      closeTo(
        LyricPreferences.defaultLineSpacingForCurrentPlatform *
            LyricLineSpacing.compact.factor,
        1e-9,
      ),
    );
    expect(prefs.auxScope, LyricAuxScope.allLines);
    expect(prefs.showTranslation, isTrue);

    // 行高系数（em）跟随所选行距档位。
    final baseEm =
        (LyricPreferences.defaultFontSizeForCurrentPlatform / 15) *
        LyricPreferences.defaultLineSpacingForCurrentPlatform;
    expect(
      LyricLayout.lineHeight,
      closeTo(baseEm * LyricLineSpacing.compact.factor, 1e-9),
    );
  });

  test('行高随行距档位缩放（compact 相对标准乘以 0.78）', () async {
    await syncAppleLyricPreferences(
      lyricScale: 1.0,
      showTranslation: true,
      showRomanization: false,
      appearance: LyricAppearance.defaults,
    );
    final standard = LyricLayout.lineHeight;
    final fontSize = LyricPreferences.instance.fontSize;

    await syncAppleLyricPreferences(
      lyricScale: 1.0,
      showTranslation: true,
      showRomanization: false,
      appearance: const LyricAppearance(
        lineSpacing: LyricLineSpacing.compact,
      ),
    );
    final compact = LyricLayout.lineHeight;

    expect(
      standard,
      closeTo(
        (fontSize / 15) * LyricPreferences.defaultLineSpacingForCurrentPlatform,
        1e-9,
      ),
    );
    expect(
      compact,
      closeTo(standard * LyricLineSpacing.compact.factor, 1e-9),
    );
  });

  test('桌面形态：不覆盖字重/对齐/行距，仅同步字号与副行范围', () async {
    debugDesktopFormFactorOverride = true;
    final beforeWeight = LyricPreferences.instance.fontWeightValue;
    final beforeLineSpacing = LyricPreferences.instance.lineSpacing;

    await syncAppleLyricPreferences(
      lyricScale: 1.0,
      showTranslation: true,
      showRomanization: false,
      appearance: const LyricAppearance(
        fontWeight: LyricFontWeight.lightest,
        alignment: LyricTextAlignment.center,
        lineSpacing: LyricLineSpacing.compact,
      ),
    );

    final prefs = LyricPreferences.instance;
    expect(prefs.fontWeightValue, beforeWeight);
    expect(prefs.lineSpacing, closeTo(beforeLineSpacing, 1e-9));
    expect(prefs.lyricPosition, LyricPosition.left);
    expect(prefs.auxScope, LyricAuxScope.allLines);
  });

  testWidgets('副行默认所有行静态显示，切行不播翻转入场动画（issue #51）', (
    tester,
  ) async {
    final lines = [
      for (var i = 0; i < 3; i++)
        apple.LyricLine(
          startTime: i * 5000,
          duration: 5000,
          text: '第 $i 句',
          translation: '译文 $i',
        ),
    ];
    Widget build(int currentMs) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 360,
          height: 600,
          child: AppleLyricsView(
            lines: lines,
            currentTimeMs: currentMs,
            isPlaying: true,
            forceDarkBackground: true,
          ),
        ),
      ),
    );

    await tester.pumpWidget(build(1000));
    await tester.pump();
    final dynamic state = tester.state(find.byType(AppleLyricsView));
    expect(state.auxProgressForTest(0), 1.0);
    expect(state.auxProgressForTest(1), 1.0, reason: '非当前行也静态显示译文');
    expect(state.auxProgressForTest(2), 1.0);

    // 切到下一句：所有行进度仍立即为 1，不存在翻转/伸缩过渡中间态。
    await tester.pumpWidget(build(6000));
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      expect(state.auxProgressForTest(i), 1.0);
    }

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('灵动组件收到外观变更后实际刷新行距（紧凑档生效）', (tester) async {
    final player = _FakeApplePlayer();
    Widget build(LyricAppearance appearance) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 360,
          height: 600,
          child: ShiyinAppleLyrics(
            player: player,
            songHash: 'hash-adapter',
            lyrics: const [
              LyricLine(
                time: Duration.zero,
                text: '第一句',
                translation: '译文一',
              ),
            ],
            showTranslation: true,
            showRomanization: false,
            lyricScale: 1.0,
            appearance: appearance,
            isPageVisible: true,
          ),
        ),
      ),
    );

    await tester.pumpWidget(build(LyricAppearance.defaults));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final standard = LyricLayout.lineHeight;

    await tester.pumpWidget(
      build(const LyricAppearance(lineSpacing: LyricLineSpacing.compact)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      LyricLayout.lineHeight,
      closeTo(standard * LyricLineSpacing.compact.factor, 1e-9),
      reason: '灵动样式必须消费歌词样式的行距档位',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    player.dispose();
  });
}

class _FakeApplePlayer extends ChangeNotifier implements PlayerController {
  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier<Duration>(
    Duration.zero,
  );

  @override
  Duration get lyricPosition => Duration.zero;

  @override
  bool get isPlaying => false;

  @override
  bool get isPreparing => false;

  @override
  Future<void> seekToAndPlay(Duration position) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
