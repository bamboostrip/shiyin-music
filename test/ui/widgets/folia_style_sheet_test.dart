import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/folia_stage_style.dart';
import 'package:shiyin_music/ui/widgets/folia_style_sheet.dart';

void main() {
  testWidgets('Folia 样式面板：从绘光开局，滚到底可选静帧并回传', (tester) async {
    FoliaStageStyle? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                picked = await showFoliaStyleSheet(
                  context: context,
                  selected: FoliaStageStyle.lumiere,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Folia 歌词样式'), findsOneWidget);
    expect(find.text('开源 Folia 的 19 种整页歌词动画，点选立即切换'), findsOneWidget);
    expect(find.byKey(const ValueKey('folia_style_lumiere')), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);

    final stillTile = find.byKey(
      ValueKey('folia_style_${FoliaStageStyle.still.id}'),
    );
    await tester.scrollUntilVisible(
      stillTile,
      220,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    expect(stillTile, findsOneWidget);
    expect(find.text('静帧'), findsOneWidget);

    await tester.tap(stillTile);
    await tester.pumpAndSettle();
    expect(picked, FoliaStageStyle.still);
    expect(find.text('Folia 歌词样式'), findsNothing);
  });

  testWidgets('Folia 样式面板：点选花火立即返回', (tester) async {
    FoliaStageStyle? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                picked = await showFoliaStyleSheet(
                  context: context,
                  selected: FoliaStageStyle.classic,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final hanabi = find.byKey(const ValueKey('folia_style_hanabi'));
    await tester.scrollUntilVisible(
      hanabi,
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(hanabi);
    await tester.pumpAndSettle();

    expect(picked, FoliaStageStyle.hanabi);
  });
}
