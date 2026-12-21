// issue #51：副行范围恢复「仅当前行」（v4 迁移覆盖中间版本落盘的 allLines），
// 行高改线性口径后旧版落盘行距一次性重置为新平台默认。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/widgets/apple_lyrics/layout/lyric_aux_scope.dart';
import 'package:shiyin_music/widgets/apple_lyrics/layout/lyric_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LyricPreferences.instance.reset();
  });

  test('v3 中间版本落盘的 allLines 首次 seed 后恢复为 currentLine', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'lyric_aux_scope': 'allLines',
      'lyric_aux_scope_migrated_v2': true,
    });

    await LyricPreferences.instance.seedShiyinDefaults();

    expect(LyricPreferences.instance.auxScope, LyricAuxScope.currentLine);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('lyric_aux_scope'), 'currentLine');
    expect(prefs.getBool('lyric_aux_scope_migrated_v4'), isTrue);
  });

  test('已迁移用户手动选择的副行范围与行距不被 seed 覆盖', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('lyric_aux_scope_migrated_v4', true);
    await prefs.setBool('lyric_line_spacing_linear_v1', true);
    await LyricPreferences.instance.setAuxScope(LyricAuxScope.allLines);
    await LyricPreferences.instance.setLineSpacing(1.6);

    await LyricPreferences.instance.seedShiyinDefaults();

    expect(LyricPreferences.instance.auxScope, LyricAuxScope.allLines);
    expect(LyricPreferences.instance.lineSpacing, closeTo(1.6, 1e-9));
  });

  test('旧行高口径落盘的行距首次 seed 后重置为新平台默认', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      // 旧公式下桌面/平板落盘的 0.8，在线性口径下会紧到贴字。
      'lyric_line_spacing': 0.8,
    });

    await LyricPreferences.instance.seedShiyinDefaults();

    final expected = LyricPreferences.defaultLineSpacingForCurrentPlatform;
    expect(expected, isNot(closeTo(0.8, 1e-9)));
    expect(LyricPreferences.instance.lineSpacing, closeTo(expected, 1e-9));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getDouble('lyric_line_spacing'), closeTo(expected, 1e-9));
    expect(prefs.getBool('lyric_line_spacing_linear_v1'), isTrue);
  });

  test('未知副行范围回落 currentLine', () {
    expect(auxScopeFromName(null), LyricAuxScope.currentLine);
    expect(auxScopeFromName('bad'), LyricAuxScope.currentLine);
    expect(auxScopeFromName('currentLine'), LyricAuxScope.currentLine);
    expect(auxScopeFromName('allLines'), LyricAuxScope.allLines);
    expect(auxScopeFromName('hidePlayed'), LyricAuxScope.hidePlayed);
  });
}
