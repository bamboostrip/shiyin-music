// issue #51：旧版默认 currentLine 的副行范围一次性迁移为 allLines
// （切行不再逐行翻转/伸缩入场，翻译静态显示在所有行）。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/widgets/apple_lyrics/layout/lyric_aux_scope.dart';
import 'package:shiyin_music/widgets/apple_lyrics/layout/lyric_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('v2 旧默认 currentLine 首次 seed 后迁移为 allLines', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'lyric_aux_scope': 'currentLine',
      'lyric_aux_scope_migrated_v2': true,
    });

    await LyricPreferences.instance.seedShiyinDefaults();

    expect(LyricPreferences.instance.auxScope, LyricAuxScope.allLines);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('lyric_aux_scope'), 'allLines');
    expect(prefs.getBool('lyric_aux_scope_migrated_v3'), isTrue);
  });

  test('未知副行范围回落 allLines', () {
    expect(auxScopeFromName(null), LyricAuxScope.allLines);
    expect(auxScopeFromName('bad'), LyricAuxScope.allLines);
    expect(auxScopeFromName('currentLine'), LyricAuxScope.currentLine);
  });
}
