// 云盘入口位置（issue #45 的布局改动做成可选项）：默认回到「我的」页底部
// 折叠分组，喜欢的用户可在设置-外观与个性化-字体与布局里并入快捷网格。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认关闭 = 云盘留在「我的」页底部的折叠分组', () async {
    SharedPreferences.setMockInitialValues({});
    final theme = ThemeController();
    await theme.load();

    expect(theme.libraryCloudInQuickGrid, isFalse);
  });

  test('打开后立即生效并持久化，重新加载（模拟重启）保持', () async {
    SharedPreferences.setMockInitialValues({});
    final first = ThemeController();
    await first.load();

    await first.setLibraryCloudInQuickGrid(true);
    expect(first.libraryCloudInQuickGrid, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('theme.library_cloud_in_quick_grid'), isTrue);

    final second = ThemeController();
    await second.load();
    expect(second.libraryCloudInQuickGrid, isTrue);
  });

  test('键被写成非布尔值时不抛错，回落默认（底部折叠分组）', () async {
    SharedPreferences.setMockInitialValues({
      'theme.library_cloud_in_quick_grid': 'yes',
      'theme.font_scale': 1.2,
    });
    final theme = ThemeController();
    await theme.load();

    expect(theme.libraryCloudInQuickGrid, isFalse);
    expect(theme.fontScale, 1.2, reason: '单个脏键不能中断整段设置恢复');
  });

  test('同值幂等：不重复落盘、不重复通知', () async {
    SharedPreferences.setMockInitialValues({});
    final theme = ThemeController();
    await theme.load();

    var notifications = 0;
    theme.addListener(() => notifications++);

    // 默认就是 false，再设 false 不该有任何动静。
    await theme.setLibraryCloudInQuickGrid(false);
    expect(notifications, 0);

    await theme.setLibraryCloudInQuickGrid(true);
    expect(notifications, 1);

    await theme.setLibraryCloudInQuickGrid(false);
    expect(notifications, 2);
  });
}
