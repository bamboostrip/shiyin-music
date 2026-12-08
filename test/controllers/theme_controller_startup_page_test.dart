// 启动打开页面（issue #45）：默认推荐，可切到「我的」等，持久化并随重启恢复。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认推荐（保持升级前行为）', () async {
    SharedPreferences.setMockInitialValues({});
    final theme = ThemeController();
    await theme.load();

    expect(theme.startupPage, StartupPage.recommended);
    expect(theme.startupPage.label, '推荐');
  });

  test('切到「我的」：状态与持久化同步，重新加载后保持', () async {
    SharedPreferences.setMockInitialValues({});
    final first = ThemeController();
    await first.load();

    await first.setStartupPage(StartupPage.mine);
    expect(first.startupPage, StartupPage.mine);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('theme.startup_page'), 'mine');

    // 新实例重新加载 = 模拟应用重启。
    final second = ThemeController();
    await second.load();
    expect(second.startupPage, StartupPage.mine);
  });

  test('非法持久化值回落推荐', () async {
    SharedPreferences.setMockInitialValues({'theme.startup_page': 'nope'});
    final theme = ThemeController();
    await theme.load();

    expect(theme.startupPage, StartupPage.recommended);
  });

  test('键被写成非字符串时不抛错，回落推荐且其余设置照常加载', () async {
    SharedPreferences.setMockInitialValues({
      'theme.startup_page': 123,
      'theme.font_scale': 1.2,
    });
    final theme = ThemeController();
    await theme.load();

    expect(theme.startupPage, StartupPage.recommended);
    expect(theme.fontScale, 1.2, reason: '单个脏键不能中断整段设置恢复');
  });

  test('页面到 shell 索引 / 桌面首页子 tab 的映射', () {
    expect(StartupPage.mine.shellIndex, 0);
    expect(StartupPage.recommended.shellIndex, 1);
    expect(StartupPage.rank.shellIndex, 2);
    expect(StartupPage.radio.shellIndex, 3);

    expect(StartupPage.recommended.desktopHomeTab, 0);
    expect(StartupPage.rank.desktopHomeTab, 1);
    expect(StartupPage.radio.desktopHomeTab, 2);
    // 「我的」在桌面走 library 分区，不消费子 tab 值。
    expect(StartupPage.mine.desktopHomeTab, 0);
  });
}
