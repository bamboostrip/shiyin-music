// 灵动（Apple Music 风）样式消费歌词样式 / 行高线性口径 / 副行默认仅当前行
// 且直接吸附（issue #51 第 3 条）。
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
    // 预置一次性迁移标记，避免 setUp 的 reset 之后 seedShiyinDefaults
    // 再次触发迁移把测试里主动写入的旧值改掉（迁移本身另有专门用例）。
    SharedPreferences.setMockInitialValues(<String, Object>{
      'lyric_aux_scope_migrated_v4': true,
      'lyric_line_spacing_linear_v1': true,
    });
    debugDesktopFormFactorOverride = false;
    await LyricPreferences.instance.reset();
  });

  tearDown(() {
    debugDesktopFormFactorOverride = null;
  });

  test('非桌面形态：字重/对齐/行距下发到灵动偏好，副行保持仅当前行', () async {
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
    expect(
      prefs.fontWeightValue,
      appleFontWeightFor(
        LyricFontWeight.lightest,
        platformDefault: LyricPreferences.defaultFontWeightForCurrentPlatform,
      ),
      reason: '灵动字重映射：标准保持平台默认，偏细/更细逐级变细',
    );
    expect(prefs.lyricPosition, LyricPosition.center);
    expect(
      prefs.lineSpacing,
      closeTo(
        appleLineSpacingFor(
          LyricLineSpacing.compact,
          platformDefault:
              LyricPreferences.defaultLineSpacingForCurrentPlatform,
        ),
        1e-9,
      ),
    );
    // 副行默认仅当前行：不再为了「去掉入场动画」而强制所有行都预留副行高度
    // （那会把每一行的行距都额外拉大，正是 issue #51 车机间距过大的成因之一）。
    expect(prefs.auxScope, LyricAuxScope.currentLine);
    expect(prefs.showTranslation, isTrue);

    // 行高倍率直接取行距系数（线性口径），不再乘 fontSize / 15。
    expect(LyricLayout.lineHeight, closeTo(prefs.lineSpacing, 1e-9));
    expect(
      LyricPreferences.defaultFontSizeForCurrentPlatform * LyricLayout.lineHeight,
      closeTo(
        LyricPreferences.defaultFontSizeForCurrentPlatform * prefs.lineSpacing,
        1e-9,
      ),
    );
  });

  test('行高线性口径：29px 字号 + 1.45 行距得到约 42px 行高（issue #51 车机）',
      () async {
    final prefs = LyricPreferences.instance;
    await prefs.setFontSize(29);
    await prefs.setLineSpacing(1.45);

    expect(LyricLayout.lineHeight, closeTo(1.45, 1e-9));
    final mainLineHeight = 29 * LyricLayout.lineHeight;
    // 旧公式 (29 / 15) * 1.45 ≈ 2.8 倍行高 ≈ 81px；线性口径为 42.05px。
    expect(mainLineHeight, closeTo(42.05, 1e-9));
    expect(
      LyricLayout.lineHeightForRows(mainLineHeight, 2),
      closeTo(42.05 + 42.05 * LyricLayout.wrapLineHeightFactor, 1e-9),
    );
    expect(LyricLayout.wrapLineHeightFactor, 0.9);

    // 字号变化不再二次放大行高倍率：40px 仍是 1.45 倍。
    await prefs.setFontSize(40);
    expect(LyricLayout.lineHeight, closeTo(1.45, 1e-9));
    expect(40 * LyricLayout.lineHeight, closeTo(58.0, 1e-9));
  });

  test('行高随行距档位缩放（标准 → 紧凑，线性且受 1.1em 下限保护）', () async {
    await syncAppleLyricPreferences(
      lyricScale: 1.0,
      showTranslation: true,
      showRomanization: false,
      appearance: LyricAppearance.defaults,
    );
    final standard = LyricLayout.lineHeight;
    expect(
      standard,
      closeTo(LyricPreferences.defaultLineSpacingForCurrentPlatform, 1e-9),
    );

    await syncAppleLyricPreferences(
      lyricScale: 1.0,
      showTranslation: true,
      showRomanization: false,
      appearance: const LyricAppearance(
        lineSpacing: LyricLineSpacing.compact,
      ),
    );
    final compact = LyricLayout.lineHeight;
    final expectedCompact = appleLineSpacingFor(
      LyricLineSpacing.compact,
      platformDefault: LyricPreferences.defaultLineSpacingForCurrentPlatform,
    );
    expect(compact, closeTo(expectedCompact, 1e-9));
    expect(compact, lessThan(standard));
    expect(compact, greaterThanOrEqualTo(kAppleMinLineSpacing - 1e-9));

    // 字号倍率变化不改变行高倍率（线性口径）。
    await syncAppleLyricPreferences(
      lyricScale: 1.5,
      showTranslation: true,
      showRomanization: false,
      appearance: LyricAppearance.defaults,
    );
    expect(
      LyricLayout.lineHeight,
      closeTo(LyricPreferences.defaultLineSpacingForCurrentPlatform, 1e-9),
      reason: '行高倍率不应随字号二次放大',
    );
    expect(
      LyricPreferences.instance.fontSize,
      closeTo(
        // 字号倍率仍受平台上下限夹取：Pad 默认 40px × 1.5 = 60 会被上限 50 夹住
        // （Linux CI 上设备被识别为 Pad，Windows 本地默认 50×1.5 不触顶）。
        (LyricPreferences.defaultFontSizeForCurrentPlatform * 1.5).clamp(
          LyricPreferences.minFontSizeForCurrentPlatform,
          LyricPreferences.maxFontSizeForCurrentPlatform,
        ),
        0.001,
      ),
    );
  });

  test('appleLineSpacingFor：线性换算并钳制 1.1em 下限', () {
    // 手机基准 1.45：紧凑 1.131 / 标准 1.45 / 宽松 1.914。
    expect(
      appleLineSpacingFor(LyricLineSpacing.compact, platformDefault: 1.45),
      closeTo(1.131, 1e-9),
    );
    expect(
      appleLineSpacingFor(LyricLineSpacing.standard, platformDefault: 1.45),
      closeTo(1.45, 1e-9),
    );
    expect(
      appleLineSpacingFor(LyricLineSpacing.loose, platformDefault: 1.45),
      closeTo(1.914, 1e-9),
    );
    // Pad / 桌面基准 1.25：紧凑 0.975 兜到 1.1，标准 1.25，宽松 1.65。
    expect(
      appleLineSpacingFor(LyricLineSpacing.compact, platformDefault: 1.25),
      closeTo(kAppleMinLineSpacing, 1e-9),
    );
    expect(
      appleLineSpacingFor(LyricLineSpacing.standard, platformDefault: 1.25),
      closeTo(1.25, 1e-9),
    );
    expect(
      appleLineSpacingFor(LyricLineSpacing.loose, platformDefault: 1.25),
      closeTo(1.65, 1e-9),
    );
  });

  test('appleFontWeightFor：标准保持平台默认，偏细/更细逐级变细', () {
    // 手机平台默认 w600。
    expect(
      appleFontWeightFor(LyricFontWeight.standard, platformDefault: 600),
      600,
    );
    expect(
      appleFontWeightFor(LyricFontWeight.lighter, platformDefault: 600),
      500,
    );
    expect(
      appleFontWeightFor(LyricFontWeight.lightest, platformDefault: 600),
      400,
    );
    // Pad 平台默认 w900。
    expect(
      appleFontWeightFor(LyricFontWeight.standard, platformDefault: 900),
      900,
    );
    expect(
      appleFontWeightFor(LyricFontWeight.lighter, platformDefault: 900),
      700,
    );
    expect(
      appleFontWeightFor(LyricFontWeight.lightest, platformDefault: 900),
      600,
    );
  });

  test('桌面形态：不覆盖字重/对齐/行距，也不改写副行范围', () async {
    debugDesktopFormFactorOverride = true;
    final prefs = LyricPreferences.instance;
    await prefs.setFontWeight(700);
    await prefs.setLyricPosition(LyricPosition.right);
    await prefs.setLineSpacing(1.6);
    await prefs.setAuxScope(LyricAuxScope.hidePlayed);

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

    expect(prefs.fontWeightValue, 700);
    expect(prefs.lineSpacing, closeTo(1.6, 1e-9));
    expect(prefs.lyricPosition, LyricPosition.right);
    expect(prefs.auxScope, LyricAuxScope.hidePlayed);
  });

  test('并发同步只保留最后一次请求的外观', () async {
    final first = syncAppleLyricPreferences(
      lyricScale: 1.0,
      showTranslation: true,
      showRomanization: false,
      appearance: const LyricAppearance(
        fontWeight: LyricFontWeight.lightest,
        alignment: LyricTextAlignment.left,
        lineSpacing: LyricLineSpacing.compact,
      ),
    );
    final second = syncAppleLyricPreferences(
      lyricScale: 1.0,
      showTranslation: true,
      showRomanization: false,
      appearance: const LyricAppearance(
        fontWeight: LyricFontWeight.lighter,
        alignment: LyricTextAlignment.right,
        lineSpacing: LyricLineSpacing.loose,
      ),
    );
    await Future.wait([first, second]);

    final prefs = LyricPreferences.instance;
    expect(
      prefs.fontWeightValue,
      appleFontWeightFor(
        LyricFontWeight.lighter,
        platformDefault: LyricPreferences.defaultFontWeightForCurrentPlatform,
      ),
    );
    expect(prefs.lyricPosition, LyricPosition.right);
    expect(
      prefs.lineSpacing,
      closeTo(
        appleLineSpacingFor(
          LyricLineSpacing.loose,
          platformDefault:
              LyricPreferences.defaultLineSpacingForCurrentPlatform,
        ),
        1e-9,
      ),
    );
  });

  testWidgets('副行默认仅当前行：切行进度立即吸附到 0/1，无翻转过渡中间态', (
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
    final position = ValueNotifier<Duration>(
      const Duration(milliseconds: 1000),
    );
    Widget build() => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 360,
          height: 600,
          child: AppleLyricsView(
            lines: lines,
            currentTimeMs: 1000,
            positionListenable: position,
            isPlaying: true,
            forceDarkBackground: true,
          ),
        ),
      ),
    );

    await tester.pumpWidget(build());
    await tester.pump();
    final dynamic state = tester.state(find.byType(AppleLyricsView));
    expect(state.auxProgressForTest(0), 1.0);
    expect(state.auxProgressForTest(1), 0.0, reason: '非当前行不占副行高度');
    expect(state.auxProgressForTest(2), 0.0);
    // 只有当前行叠加副行高度；非当前行保持纯主行高（issue #51 车机间距）。
    expect(state.auxSubHeightForTest(0), greaterThan(0));
    expect(state.auxExtraForTest(0), greaterThan(0));
    expect(state.auxExtraForTest(1), 0.0);
    expect(state.auxExtraForTest(2), 0.0);

    // 切到下一句：进度在同一帧直接吸附到目标，不存在 0<progress<1 的中间态。
    position.value = const Duration(milliseconds: 6000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(state.auxProgressForTest(0), 0.0);
    expect(state.auxProgressForTest(1), 1.0);
    expect(state.auxProgressForTest(2), 0.0);
    expect(state.auxExtraForTest(0), 0.0);
    expect(state.auxExtraForTest(1), greaterThan(0));
    expect(state.auxExtraForTest(2), 0.0);

    // 连续推进若干帧也不应出现过渡中间值。
    for (var f = 0; f < 5; f++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(state.auxProgressForTest(0), 0.0);
      expect(state.auxProgressForTest(1), 1.0);
      expect(state.auxProgressForTest(2), 0.0);
    }

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    position.dispose();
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
    expect(
      standard,
      closeTo(LyricPreferences.defaultLineSpacingForCurrentPlatform, 1e-9),
    );

    await tester.pumpWidget(
      build(const LyricAppearance(lineSpacing: LyricLineSpacing.compact)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      LyricLayout.lineHeight,
      closeTo(
        appleLineSpacingFor(
          LyricLineSpacing.compact,
          platformDefault:
              LyricPreferences.defaultLineSpacingForCurrentPlatform,
        ),
        1e-9,
      ),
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
  Duration lyricOffset = Duration.zero;

  @override
  bool get isPlaying => false;

  @override
  bool get isPreparing => false;

  @override
  Future<void> seekToAndPlay(Duration position) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
