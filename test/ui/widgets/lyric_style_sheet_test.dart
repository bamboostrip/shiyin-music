// 「歌词样式」弹层（issue #42）：字重 / 对齐 / 行距三项预设，点「完成」
// 才把整份外观随 pop 返回；设置页瓦片副标题同步显示当前三项。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/player/landscape_player.dart';
import 'package:shiyin_music/ui/settings/playback_settings_section.dart';
import 'package:shiyin_music/ui/widgets/lyric_style_sheet.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

/// 最近一次弹层 pop 回来的外观（关闭/取消时为 null）。
LyricAppearance? _lastResult;

/// 点按钮打开弹层；「完成」后结果落在 [_lastResult]。
Future<void> openSheet(
  WidgetTester tester, {
  LyricAppearance selected = LyricAppearance.defaults,
}) async {
  _lastResult = null;
  await tester.pumpWidget(
    _host(
      Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () async {
              _lastResult = await showLyricStyleSheet(
                context: context,
                selected: selected,
              );
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

void main() {
  tearDown(() => debugDesktopFormFactorOverride = null);

  group('歌词样式弹层', () {
    testWidgets('车机/移动端走底部弹层：三项预设都在，默认选中标准/向左/标准', (tester) async {
      debugDesktopFormFactorOverride = false;
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await openSheet(tester);

      expect(find.text('歌词样式'), findsOneWidget);
      expect(find.text('字重'), findsOneWidget);
      expect(find.text('对齐'), findsOneWidget);
      expect(find.text('行距'), findsOneWidget);
      // 三档字重 + 三个方向 + 三档行距。
      for (final label in const [
        '标准',
        '偏细',
        '更细',
        '向左',
        '居中',
        '向右',
        '紧凑',
        '宽松',
      ]) {
        expect(find.text(label), findsWidgets, reason: '缺少选项 $label');
      }
    });

    testWidgets('选「居中 + 更细 + 宽松」后点完成，返回对应外观', (tester) async {
      debugDesktopFormFactorOverride = false;
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await openSheet(tester);

      await tester.tap(find.text('更细'));
      await tester.pump();
      await tester.tap(find.text('居中'));
      await tester.pump();
      await tester.tap(find.text('宽松'));
      await tester.pump();
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();

      // 弹层已关闭，只剩触发按钮；返回的正是选中的那三项。
      expect(find.text('完成'), findsNothing);
      expect(find.text('打开'), findsOneWidget);
      expect(
        _lastResult,
        const LyricAppearance(
          fontWeight: LyricFontWeight.lightest,
          alignment: LyricTextAlignment.center,
          lineSpacing: LyricLineSpacing.loose,
        ),
      );
    });

    testWidgets('关闭键直接取消，返回 null', (tester) async {
      debugDesktopFormFactorOverride = false;
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await openSheet(tester);

      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      expect(find.text('完成'), findsNothing);
      expect(_lastResult, isNull);
    });

    testWidgets('PC 形态走对话框，并提示分栏歌词不跟随对齐', (tester) async {
      debugDesktopFormFactorOverride = true;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await openSheet(tester);

      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('PC 分栏歌词固定左对齐'), findsOneWidget);
    });
  });

  group('设置页瓦片与样式映射', () {
    test('瓦片副标题拼出当前三项', () {
      expect(
        lyricAppearanceSummary(LyricAppearance.defaults),
        '标准 · 向左 · 行距标准',
      );
      expect(
        lyricAppearanceSummary(
          const LyricAppearance(
            fontWeight: LyricFontWeight.lightest,
            alignment: LyricTextAlignment.center,
            lineSpacing: LyricLineSpacing.loose,
          ),
        ),
        '更细 · 居中 · 行距宽松',
      );
    });

    test('分栏歌词样式随外观改对齐与行距', () {
      final theme = Typography.material2021().white;
      final left = landscapeLyricStyleFor(theme, compact: false);
      final centered = landscapeLyricStyleFor(
        theme,
        compact: false,
        appearance: const LyricAppearance(
          alignment: LyricTextAlignment.center,
          lineSpacing: LyricLineSpacing.loose,
          fontWeight: LyricFontWeight.lightest,
        ),
      );

      expect(left.lineTextAlign, TextAlign.left);
      expect(centered.lineTextAlign, TextAlign.center);
      expect(centered.contentAlignment, CrossAxisAlignment.center);
      expect(centered.lineGap, greaterThan(left.lineGap));
      expect(centered.activeStyle.fontWeight, FontWeight.w700);
      expect(left.activeStyle.fontWeight, FontWeight.w900);
    });
  });
}
