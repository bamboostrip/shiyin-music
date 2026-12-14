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
import 'package:shiyin_music/ui/settings/settings_widgets.dart';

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

  testWidgets('选中分栏后，瓦片副标题立即刷新（不等重开页面）', (tester) async {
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
    await tester.tap(find.text('分栏'));
    await tester.pumpAndSettle();

    // 设置页路由只监听了 ThemeController；瓦片必须自己订阅 player，
    // 否则选完仍是旧副标题，用户会以为没生效。
    expect(find.text('分栏 · 左封面右歌词，歌名压在歌词上方'), findsOneWidget);
  });

  testWidgets('分隔线不重复，且相邻两行之间恰好一条分隔线', (tester) async {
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

    double topOf(String text) => tester.getTopLeft(find.text(text)).dy;
    double bottomOf(String text) => tester.getBottomLeft(find.text(text)).dy;
    final dividerYs = <double>[
      for (
        var i = 0;
        i < tester.widgetList<SettingsDivider>(find.byType(SettingsDivider)).length;
        i++
      )
        tester.getTopLeft(find.byType(SettingsDivider).at(i)).dy,
    ];

    // 「界面缩放」与「播放页版式」之间只应有一条分隔线（修复前是连续两条）。
    expect(
      dividerYs
          .where((y) => y > bottomOf('界面缩放') && y < topOf('播放页版式'))
          .length,
      1,
    );
    // 版式行与顶部留白行之间在 issue #48 后插入了「隐藏系统栏」行：
    // 版式 → 隐藏系统栏 → 顶部留白，两侧各一条分隔线，不能缺也不能连两条。
    expect(
      dividerYs
          .where((y) => y > bottomOf('播放页版式') && y < topOf('隐藏系统栏'))
          .length,
      1,
    );
    expect(
      dividerYs
          .where((y) => y > bottomOf('隐藏系统栏') && y < topOf('顶部安全留白'))
          .length,
      1,
    );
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
