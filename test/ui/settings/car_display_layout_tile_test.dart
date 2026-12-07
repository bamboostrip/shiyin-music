// 车机显示分节里的「播放页版式」入口（issue #42 第三条）。
//
// 这一项落在 外观与个性化 → 车机显示，和界面缩放同属「车机上长什么样」。
// 用例只锁入口与选值链路，版式本身的渲染在 immersve_car_player_test 里。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/player_controller.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/settings/car_display_settings_section.dart';

class _FakePlayerController extends ChangeNotifier implements PlayerController {
  @override
  CarPlayerLayout carPlayerLayout = CarPlayerLayout.immersive;

  final List<CarPlayerLayout> applied = <CarPlayerLayout>[];

  @override
  Future<void> setCarPlayerLayout(CarPlayerLayout layout) async {
    applied.add(layout);
    carPlayerLayout = layout;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  late _FakePlayerController player;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ThemeController();
    player = _FakePlayerController();
  });

  testWidgets('渲染「播放页版式」行，副标题带当前档位', (tester) async {
    await tester.pumpWidget(
      _host(
        SingleChildScrollView(
          child: CarDisplaySettingsSection(
            theme: ThemeController.instance,
            player: player,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('播放页版式'), findsOneWidget);
    expect(
      find.text('沉浸 · 大封面 + 全屏歌词，顶栏极简（md3Music 风）'),
      findsOneWidget,
    );
  });

  testWidgets('点开可选沉浸/分栏，选中分栏后写回控制器', (tester) async {
    await tester.pumpWidget(
      _host(
        SingleChildScrollView(
          child: CarDisplaySettingsSection(
            theme: ThemeController.instance,
            player: player,
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('播放页版式'));
    await tester.pumpAndSettle();

    expect(find.text('分栏'), findsOneWidget);
    expect(find.text('沉浸'), findsWidgets);

    await tester.tap(find.text('分栏'));
    await tester.pumpAndSettle();

    expect(player.applied, <CarPlayerLayout>[CarPlayerLayout.split]);
  });

  testWidgets('没传 player 时不渲染该行（老调用点/测试不受影响）', (tester) async {
    await tester.pumpWidget(
      _host(
        SingleChildScrollView(
          child: CarDisplaySettingsSection(theme: ThemeController.instance),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('播放页版式'), findsNothing);
    expect(find.text('界面缩放'), findsOneWidget);
  });
}
