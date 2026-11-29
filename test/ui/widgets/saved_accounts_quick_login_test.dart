// 登录页「已保存账号」快速登录区：多账号用户退出/冷启动回到登录页时可以
// 免验证码切回本机保存过的某个账号。这里覆盖渲染条件（空列表 / 已登录 /
// 恢复中）、切号调用、失败路径、二次确认删除与在途禁点。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/widgets/saved_accounts_quick_login.dart';

/// 只实现区块真正会读的成员；其余走 noSuchMethod（与 login_account_selection_test
/// 的 fake 同一套写法）。[switchGate] 非 null 时 switchAccount 挂起，用来构造
/// 「切号在途、用户连点」的场景。
class _FakeAuth extends ChangeNotifier implements AuthController {
  _FakeAuth({
    this.accounts = const [],
    this.currentUserId,
    this.isLoading = false,
    this.isRestoring = false,
    this.switchResult = true,
    this.switchError,
    this.switchGate,
  });

  /// 本机保存账号（可改：removeAccount 后由 fake 自己抹掉并通知）。
  List<SavedAccount> accounts;

  @override
  String? currentUserId;

  @override
  bool isLoading;

  @override
  bool isRestoring;

  @override
  String? errorMessage;

  /// switchAccount 的返回值 / 失败文案。
  bool switchResult;
  String? switchError;
  final Completer<void>? switchGate;

  /// 调用记录：切号走了哪个 userId、移除走了哪个 userId。
  final List<String> switchCalls = [];
  final List<String> removeCalls = [];

  @override
  List<SavedAccount> get savedAccounts => accounts;

  @override
  Future<bool> switchAccount(String userId) async {
    switchCalls.add(userId);
    final gate = switchGate;
    if (gate != null) await gate.future;
    errorMessage = switchError;
    return switchResult;
  }

  @override
  Future<void> removeAccount(String userId) async {
    removeCalls.add(userId);
    accounts = accounts.where((account) => account.userId != userId).toList();
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const List<SavedAccount> _twoAccounts = [
  SavedAccount(userId: '1001', nickname: '甲甲', lastUsedAt: 200),
  SavedAccount(userId: '1002', nickname: '乙乙', lastUsedAt: 100),
];

Future<void> _pumpBlock(WidgetTester tester, _FakeAuth auth) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SavedAccountsQuickLogin(auth: auth),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('没有已保存账号：标题与瓦片都不渲染（整块空）', (tester) async {
    final auth = _FakeAuth();
    addTearDown(auth.dispose);
    await _pumpBlock(tester, auth);

    expect(find.text('已保存账号'), findsNothing);
    expect(find.text('点按直接登录'), findsNothing);
    expect(find.text('或使用其他方式登录'), findsNothing);
    expect(find.textContaining('UID'), findsNothing);
    expect(find.byType(IconButton), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('两个账号：渲染昵称与 UID，点第一行按 userId 切号', (tester) async {
    final auth = _FakeAuth(accounts: _twoAccounts);
    addTearDown(auth.dispose);
    await _pumpBlock(tester, auth);

    expect(find.text('已保存账号'), findsOneWidget);
    expect(find.text('点按直接登录'), findsOneWidget);
    expect(find.text('甲甲'), findsOneWidget);
    expect(find.text('UID 1001'), findsOneWidget);
    expect(find.text('乙乙'), findsOneWidget);
    expect(find.text('UID 1002'), findsOneWidget);
    // 紧凑行高：登录页里它只是入口，不能抢主表单的位置。
    expect(
      tester.getSize(find.byType(InkWell).first).height,
      lessThanOrEqualTo(60),
    );

    await tester.tap(find.text('甲甲'));
    await tester.pump();
    await tester.pump();

    expect(auth.switchCalls, ['1001']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切号失败：不崩、区块仍在，错误路径被走到', (tester) async {
    final auth = _FakeAuth(
      accounts: _twoAccounts,
      switchResult: false,
      switchError: '网络连接失败，请稍后重试',
    );
    addTearDown(auth.dispose);
    await _pumpBlock(tester, auth);

    await tester.tap(find.text('甲甲'));
    await tester.pump();
    await tester.pump();

    expect(auth.switchCalls, ['1001']);
    expect(find.text('已保存账号'), findsOneWidget, reason: '失败后登录页仍在');
    expect(find.text('甲甲'), findsOneWidget, reason: '失败的条目不能被吞掉');
    expect(auth.removeCalls, isEmpty, reason: '非「登录态失效」的失败不引导移除，用户可重试');
    expect(tester.takeException(), isNull);
  });

  testWidgets('点 ✕：二次确认后才移除，且不触发切号', (tester) async {
    final auth = _FakeAuth(accounts: _twoAccounts);
    addTearDown(auth.dispose);
    await _pumpBlock(tester, auth);

    await tester.tap(find.byTooltip('移除账号').first);
    await tester.pumpAndSettle();
    expect(find.text('移除账号'), findsOneWidget, reason: '必须先二次确认');
    expect(auth.removeCalls, isEmpty);

    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();

    expect(auth.removeCalls, ['1001']);
    expect(auth.switchCalls, isEmpty, reason: '点 ✕ 只删条目，不得切号');
    expect(find.text('甲甲'), findsNothing);
    expect(find.text('乙乙'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('控制器在途（isLoading）时整块禁点：点击不触发切号', (tester) async {
    final auth = _FakeAuth(accounts: _twoAccounts, isLoading: true);
    addTearDown(auth.dispose);
    await _pumpBlock(tester, auth);

    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(
      tester
          .widgetList<IgnorePointer>(
            find.ancestor(
              of: find.text('甲甲'),
              matching: find.byType(IgnorePointer),
            ),
          )
          .any((widget) => widget.ignoring),
      isTrue,
      reason: '在途时瓦片必须被 IgnorePointer 包住',
    );

    // 命中测试会被忽略，tap 落不到瓦片上（也不该报警告）。
    await tester.tap(find.text('甲甲'), warnIfMissed: false);
    await tester.pump();
    expect(auth.switchCalls, isEmpty);
    // 进度条是循环动画：收尾卸载掉，避免留下一直在调度帧的 ticker。
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('已登录（currentUserId 非空）：整块不渲染', (tester) async {
    final auth = _FakeAuth(accounts: _twoAccounts, currentUserId: '1001');
    addTearDown(auth.dispose);
    await _pumpBlock(tester, auth);

    expect(find.text('已保存账号'), findsNothing);
    expect(find.text('甲甲'), findsNothing);
    expect(find.text('乙乙'), findsNothing);
  });

  testWidgets('恢复中（isRestoring）：列表未读完前不渲染', (tester) async {
    final auth = _FakeAuth(accounts: _twoAccounts, isRestoring: true);
    addTearDown(auth.dispose);
    await _pumpBlock(tester, auth);

    expect(find.text('已保存账号'), findsNothing);
  });

  testWidgets('切号在途连点：只入队一次切号，并显示细进度条', (tester) async {
    final gate = Completer<void>();
    final auth = _FakeAuth(accounts: _twoAccounts, switchGate: gate);
    addTearDown(auth.dispose);
    await _pumpBlock(tester, auth);

    await tester.tap(find.text('甲甲'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    // 在途时点第二行：局部 _busy 已置位，不得重复入队。
    await tester.tap(find.text('乙乙'), warnIfMissed: false);
    await tester.pump();
    expect(auth.switchCalls, ['1001']);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
