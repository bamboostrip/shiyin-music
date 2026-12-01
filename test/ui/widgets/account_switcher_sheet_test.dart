// 切换账号面板的关闭语义回归：
// 空闲时点遮罩可关闭（底部抽屉的常规预期），下滑始终不关闭；只有标题栏关闭
// 按钮与系统返回键在切号/移除在途时被禁用。在途时遮罩点击同样由面板内
// PopScope 拦下——否则面板被划走，切号其实已完成，用户既看不到结果也没有
// 任何 toast（「静默成功」）。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/widgets/account_switcher_sheet.dart';

/// 面板交互用的假控制器：只实现面板真正会读的成员；[switchGate] 非 null 时
/// switchAccount 挂起，用来构造「切号在途」。
class _FakeSheetAuth extends ChangeNotifier implements AuthController {
  _FakeSheetAuth({this.switchGate, this.switchSucceeds = false});

  final Completer<void>? switchGate;
  final bool switchSucceeds;

  @override
  UserProfile? profile;

  @override
  List<SavedAccount> savedAccounts = const [
    SavedAccount(userId: '1001', nickname: '甲', lastUsedAt: 100),
    SavedAccount(userId: '1002', nickname: '乙', lastUsedAt: 200),
  ];

  @override
  String? get currentUserId => '1001';
  @override
  int identityRevision = 0;

  @override
  bool isLoading = false;

  @override
  String? errorMessage;

  @override
  Future<bool> switchAccount(String userId) async {
    final gate = switchGate;
    if (gate != null) await gate.future;
    return switchSucceeds;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMusicApi implements MusicApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 打开面板并把「切换账号」标题呈现在屏幕上。
Future<void> _openSheet(WidgetTester tester, AuthController auth) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () =>
                  showAccountSwitcherSheet(context, auth, _FakeMusicApi()),
              child: const Text('打开面板'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开面板'));
  await tester.pumpAndSettle();
  expect(find.text('切换账号'), findsOneWidget);
}

/// 标题栏关闭按钮（面板里唯一带「关闭」tooltip 的 IconButton）。
IconButton _closeButton(WidgetTester tester) {
  return tester.widget<IconButton>(
    find.ancestor(
      of: find.byTooltip('关闭'),
      matching: find.byType(IconButton),
    ),
  );
}

void main() {
  testWidgets('空闲时点遮罩可关闭面板，下滑关不掉，右上角关闭按钮可以关', (tester) async {
    final auth = _FakeSheetAuth();
    addTearDown(auth.dispose);
    await _openSheet(tester, auth);

    // 遮罩在左上角 (10,10)：空闲时点它应关闭面板。
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('切换账号'), findsNothing, reason: '空闲时点遮罩应关闭面板');

    // 重新打开验证下滑与关闭按钮仍按原语义。
    await _openSheet(tester, auth);
    await tester.drag(find.text('切换账号'), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(find.text('切换账号'), findsOneWidget, reason: '不得下滑关闭面板');

    expect(_closeButton(tester).onPressed, isNotNull);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('切换账号'), findsNothing);
  });

  testWidgets('切号成功：面板主动关闭不受在途 PopScope 影响', (tester) async {
    final auth = _FakeSheetAuth(switchSucceeds: true);
    addTearDown(auth.dispose);
    await _openSheet(tester, auth);

    // 点非当前账号发起切号，成功路径会以 Navigator.pop() 主动关面板。
    await tester.tap(find.text('UID 1002'));
    await tester.pumpAndSettle();
    expect(
      find.text('切换账号'),
      findsNothing,
      reason: '切号成功后面板应主动关闭（强制 pop 不被在途 PopScope 拦截）',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('切号在途：关闭按钮禁用，系统返回与遮罩都关不掉面板', (tester) async {
    final gate = Completer<void>();
    final auth = _FakeSheetAuth(switchGate: gate);
    addTearDown(auth.dispose);
    await _openSheet(tester, auth);

    // 点一个非当前账号发起切号：请求被 gate 挂住，面板进入在途态。
    await tester.tap(find.text('UID 1002'));
    await tester.pump();
    expect(
      find.byType(LinearProgressIndicator),
      findsOneWidget,
      reason: '在途时应显示进度条',
    );

    expect(_closeButton(tester).onPressed, isNull, reason: '在途时关闭按钮必须禁用');

    // 在途进度条是不定长动画，pumpAndSettle 永远 settle 不了，只能单帧推进。
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('切换账号'), findsOneWidget, reason: '在途时系统返回不得关闭面板');

    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    expect(find.text('切换账号'), findsOneWidget, reason: '在途时点遮罩不得关闭面板');

    // 放行：切号失败（假控制器恒 false），面板保持打开并恢复可关闭。
    gate.complete();
    await tester.pumpAndSettle();
    expect(_closeButton(tester).onPressed, isNotNull);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('切换账号'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
