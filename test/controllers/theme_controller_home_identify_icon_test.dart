// 首页识曲图标样式（issue #43）：默认与搜索页统一为波形图标，
// 喜欢原来品牌 Logo 的用户可在设置里切回；持久化并随重启恢复。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/controllers/theme_controller.dart';
import 'package:shiyin_music/models/music_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认波形图标（与搜索页/桌面顶栏统一）', () async {
    SharedPreferences.setMockInitialValues({});
    final theme = ThemeController();
    await theme.load();

    expect(theme.homeIdentifyIconStyle, HomeIdentifyIconStyle.waveform);
    expect(theme.homeIdentifyIconStyle.label, '波形图标');
  });

  test('切换品牌 Logo：状态与持久化同步，重新加载后保持', () async {
    SharedPreferences.setMockInitialValues({});
    final first = ThemeController();
    await first.load();

    await first.setHomeIdentifyIconStyle(HomeIdentifyIconStyle.brandLogo);
    expect(first.homeIdentifyIconStyle, HomeIdentifyIconStyle.brandLogo);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('theme.home_identify_icon'), 'brand_logo');

    // 新建实例重新加载，模拟应用重启后恢复上次选择。
    final second = ThemeController();
    await second.load();
    expect(second.homeIdentifyIconStyle, HomeIdentifyIconStyle.brandLogo);
  });

  test('非法持久化值回落波形', () async {
    SharedPreferences.setMockInitialValues({
      'theme.home_identify_icon': 'nope',
    });
    final theme = ThemeController();
    await theme.load();

    expect(theme.homeIdentifyIconStyle, HomeIdentifyIconStyle.waveform);
  });

  test('键被写成非字符串时不抛错，回落波形且其余设置照常加载', () async {
    SharedPreferences.setMockInitialValues({
      'theme.home_identify_icon': 123,
      'theme.font_scale': 1.2,
    });
    final theme = ThemeController();
    await theme.load();

    expect(theme.homeIdentifyIconStyle, HomeIdentifyIconStyle.waveform);
    expect(theme.fontScale, 1.2, reason: '单个脏键不能中断整段设置恢复');
  });
}
