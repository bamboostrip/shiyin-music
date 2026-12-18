// 「歌词动效」选择弹层（issue #26 / #50）：移动端底部弹层展示各套样式，
// 选中后把枚举回传给调用方（落盘由 PlayerController 负责）。
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/form_factor.dart';
import 'package:shiyin_music/ui/widgets/lyric_motion_style_sheet.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    debugDesktopFormFactorOverride = false;
    await ThemeController.instance.setCarModeEnabled(false);
  });
  tearDown(() async {
    debugDesktopFormFactorOverride = null;
    debugDefaultTargetPlatformOverride = null;
    await ThemeController.instance.setCarModeEnabled(false);
  });

  testWidgets('移动端底部弹层：选「灵动」后回传 lively', (tester) async {
    LyricMotionStyle? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showLyricMotionStyleSheet(
                  context: context,
                  selected: LyricMotionStyle.standard,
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

    expect(find.text('标准'), findsOneWidget);
    expect(find.text('灵动'), findsOneWidget);
    expect(find.text('景深'), findsOneWidget);

    await tester.tap(find.text('灵动'));
    await tester.pumpAndSettle();

    expect(result, LyricMotionStyle.lively);
  });

  testWidgets('桌面形态用对话框，展示三项并可选景深', (tester) async {
    debugDesktopFormFactorOverride = true;
    LyricMotionStyle? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showLyricMotionStyleSheet(
                  context: context,
                  selected: LyricMotionStyle.standard,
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

    expect(find.text('歌词动效'), findsOneWidget);
    expect(find.text('景深'), findsOneWidget);

    await tester.tap(find.text('景深'));
    await tester.pumpAndSettle();

    expect(result, LyricMotionStyle.depth);
  });

  testWidgets('选中项显示勾选标记', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showLyricMotionStyleSheet(
                context: context,
                selected: LyricMotionStyle.lively,
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  });

  testWidgets('Android 非车机底部弹层新增 Folia，点选回传 folia', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    LyricMotionStyle? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showLyricMotionStyleSheet(
                  context: context,
                  selected: LyricMotionStyle.standard,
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
    expect(find.text('标准'), findsOneWidget);
    expect(find.text('灵动'), findsOneWidget);
    expect(find.text('景深'), findsOneWidget);
    expect(find.text('Folia'), findsOneWidget);
    expect(find.byIcon(Icons.flare_rounded), findsOneWidget);

    await tester.tap(find.text('Folia'));
    await tester.pumpAndSettle();
    expect(result, LyricMotionStyle.folia);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('车机模式和桌面隐藏 Folia，不留下看得到却不可用的入口', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await ThemeController.instance.setCarModeEnabled(true);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showLyricMotionStyleSheet(
                context: context,
                selected: LyricMotionStyle.standard,
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('Folia'), findsNothing);
    expect(find.text('景深'), findsOneWidget);
    // 用返回键收起底部弹层，再切换桌面形态重开。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('歌词动效'), findsNothing);

    await ThemeController.instance.setCarModeEnabled(false);
    debugDesktopFormFactorOverride = true;
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('Folia'), findsNothing);
    expect(find.text('标准'), findsOneWidget);
    expect(find.text('灵动'), findsOneWidget);
    expect(find.text('景深'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}
