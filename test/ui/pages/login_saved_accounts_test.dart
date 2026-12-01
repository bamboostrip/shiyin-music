// 登录页接入回归：多账号用户回到登录页时，「已保存账号」快速登录区必须插在
// 页头之下、登录 Tab 之上（用户先看到「一键回老账号」，再看「重新登录」）；
// 「添加账号」模式由切换面板 push 出来，目的就是加新账号，不能出现这段入口。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/controllers/auth_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/music_api.dart';
import 'package:shiyin_music/ui/pages/login_page.dart';

/// 只实现登录页真正会读的成员（其余走 noSuchMethod，与本目录其它登录页测试
/// 的 fake 同一套写法）。
class _FakeAuth extends ChangeNotifier implements AuthController {
  @override
  bool isRestoring = false;
  @override
  bool isLoading = false;
  @override
  String? errorMessage;
  @override
  bool get isLoggedIn => false;
  // 「添加账号」模式在 initState 里记录进入时的活动账号（session?.userId）。
  @override
  LoginSession? session;
  @override
  String? get currentUserId => null;
  @override
  int identityRevision = 0;
  @override
  List<SavedAccount> get savedAccounts => const [
    SavedAccount(userId: '1001', nickname: '甲甲', lastUsedAt: 200),
    SavedAccount(userId: '1002', nickname: '乙乙', lastUsedAt: 100),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMusicApi implements MusicApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpLoginPage(WidgetTester tester, {bool isAddAccount = false}) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LoginPage(
          auth: _FakeAuth(),
          api: _FakeMusicApi(),
          isAddAccount: isAddAccount,
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('已保存账号区插在页头与登录 Tab 之间，且不打乱既有布局', (tester) async {
    await _pumpLoginPage(tester);
    await tester.pumpAndSettle();

    expect(find.text('已保存账号'), findsOneWidget);
    expect(find.text('甲甲'), findsOneWidget);
    expect(find.text('乙乙'), findsOneWidget);
    expect(find.text('或使用其他方式登录'), findsOneWidget);

    final headerY = tester.getTopLeft(find.text('请先登录后继续使用')).dy;
    final savedY = tester.getTopLeft(find.text('已保存账号')).dy;
    final tabY = tester.getTopLeft(find.text('手机号登录').first).dy;
    expect(headerY, lessThan(savedY), reason: '区块必须在页头之下');
    expect(savedY, lessThan(tabY), reason: '区块必须在登录 Tab 之上');
    expect(tester.takeException(), isNull);
  });

  testWidgets('添加账号模式不渲染已保存账号区', (tester) async {
    await _pumpLoginPage(tester, isAddAccount: true);
    await tester.pumpAndSettle();

    expect(find.text('已保存账号'), findsNothing);
    expect(find.text('甲甲'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
