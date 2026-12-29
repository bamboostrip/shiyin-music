// 「我的」页布局：概念版分组（默认）/ 顶部卡片，含旧版「云盘并入快捷网格」
// 布尔键的迁移与坏数据回退。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/library_layout.dart';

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

  test('新布局默认概念版，旧兼容 getter 为 false', () async {
    SharedPreferences.setMockInitialValues({});
    final theme = ThemeController();
    await theme.load();

    expect(theme.libraryLayout, LibraryLayout.concept);
    expect(theme.libraryCloudInQuickGrid, isFalse);
  });

  test('setLibraryLayout(cards) 写新键并同步旧键，重新加载保持', () async {
    SharedPreferences.setMockInitialValues({});
    final first = ThemeController();
    await first.load();
    var notifications = 0;
    first.addListener(() => notifications++);

    await first.setLibraryLayout(LibraryLayout.cards);
    expect(first.libraryLayout, LibraryLayout.cards);
    expect(first.libraryCloudInQuickGrid, isTrue);
    expect(notifications, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('theme.library_layout'), 'cards');
    expect(prefs.getBool('theme.library_cloud_in_quick_grid'), isTrue);

    // 同值幂等：不重复通知、不重复写盘。
    await first.setLibraryLayout(LibraryLayout.cards);
    expect(notifications, 1);

    final second = ThemeController();
    await second.load();
    expect(second.libraryLayout, LibraryLayout.cards);

    await second.setLibraryLayout(LibraryLayout.concept);
    expect(second.libraryCloudInQuickGrid, isFalse);
    final prefs2 = await SharedPreferences.getInstance();
    expect(prefs2.getString('theme.library_layout'), 'concept');
    expect(prefs2.getBool('theme.library_cloud_in_quick_grid'), isFalse);
  });

  test('旧键 true（升级前的卡片布局）迁移为 cards', () async {
    SharedPreferences.setMockInitialValues({
      'theme.library_cloud_in_quick_grid': true,
    });
    final theme = ThemeController();
    await theme.load();

    expect(theme.libraryLayout, LibraryLayout.cards);
  });

  test('旧键 false（升级前的底部云盘分组）迁移为 concept', () async {
    SharedPreferences.setMockInitialValues({
      'theme.library_cloud_in_quick_grid': false,
    });
    final theme = ThemeController();
    await theme.load();

    expect(theme.libraryLayout, LibraryLayout.concept);
  });

  test('新键优先于旧键', () async {
    SharedPreferences.setMockInitialValues({
      'theme.library_layout': 'cards',
      'theme.library_cloud_in_quick_grid': false,
    });
    final theme = ThemeController();
    await theme.load();

    expect(theme.libraryLayout, LibraryLayout.cards);
  });

  test('新键值非法时回落到旧键，旧键也非法则回落默认概念版', () async {
    SharedPreferences.setMockInitialValues({
      'theme.library_layout': 'unknown',
      'theme.library_cloud_in_quick_grid': true,
    });
    final first = ThemeController();
    await first.load();
    expect(first.libraryLayout, LibraryLayout.cards);

    SharedPreferences.setMockInitialValues({
      'theme.library_layout': 'unknown',
      'theme.library_cloud_in_quick_grid': 'not-a-bool',
    });
    final second = ThemeController();
    await second.load();
    expect(second.libraryLayout, LibraryLayout.concept);
  });

  test('新键类型损坏（非字符串）时不抛错并回落默认', () async {
    SharedPreferences.setMockInitialValues({
      'theme.library_layout': 123,
      'theme.font_scale': 1.2,
    });
    final theme = ThemeController();
    await theme.load();

    expect(theme.libraryLayout, LibraryLayout.concept);
    expect(theme.fontScale, 1.2, reason: '单个脏键不能中断整段设置恢复');
  });
}
