import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/ui/settings/download_path_input_dialog.dart';

/// 手动输入下载路径弹窗：预填、规范化、空值校验与取消语义。
void main() {
  /// 弹出弹窗，返回读取其返回值的闭包（弹窗关闭后由 pumpAndSettle 完成）。
  Future<String? Function()> openDialog(
    WidgetTester tester, {
    String? initialPath,
  }) async {
    String? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<String>(
                  context: context,
                  builder: (_) =>
                      DownloadPathInputDialog(initialPath: initialPath),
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
    return () => result;
  }

  testWidgets('预填并规范化当前路径', (tester) async {
    await openDialog(tester, initialPath: r'  D:\Music\dl\  ');
    expect(find.text(r'D:\Music\dl'), findsOneWidget);
  });

  testWidgets('输入带引号和尾分隔符的路径，确定后返回规范化结果', (tester) async {
    final result = await openDialog(tester);

    await tester.enterText(find.byType(TextField), r'  "D:\Music\dl\"  ');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(result(), r'D:\Music\dl');
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('空路径提示错误且不关闭弹窗', (tester) async {
    final result = await openDialog(tester);

    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(find.text('请输入文件夹路径'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(result(), isNull);

    // 重新输入后错误提示消失。
    await tester.enterText(find.byType(TextField), r'D:\Music');
    await tester.pump();
    expect(find.text('请输入文件夹路径'), findsNothing);
  });

  testWidgets('取消返回 null', (tester) async {
    final result = await openDialog(tester);

    await tester.enterText(find.byType(TextField), r'D:\Music');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(result(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
  });
}
