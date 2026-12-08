// 译/音共享开关控制器（issue #42）：
//   1. load 从同一组 prefs 键读回状态；
//   2. load 未完成就被 dispose 时，迟到的结果不得再改状态/通知；
//   3. set 同值幂等，异值通知并落盘。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/ui/player/lyric_toggle_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('load 读回已持久化的译/音开关', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kLyricShowTranslationPrefKey: false,
      kLyricShowRomanizationPrefKey: true,
    });
    final controller = LyricToggleController();
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.showTranslation, isFalse);
    expect(controller.showRomanization, isTrue);
  });

  test('load 未完成就被 dispose：迟到的结果不再应用', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kLyricShowTranslationPrefKey: false,
    });
    final controller = LyricToggleController();

    final loading = controller.load();
    controller.dispose();
    await loading;

    // 宿主（播放页）已经销毁，读盘结果不该再改状态，更不该 notifyListeners。
    expect(controller.showTranslation, isTrue);
  });

  test('dispose 后 set：不通知也不抛错，仍尽力落盘', () async {
    final controller = LyricToggleController();
    controller.dispose();

    // 回调可能比宿主晚一拍（弹层关闭动画期间）。已销毁就不再 notify，
    // 但用户这次选择仍应写盘，下次进入播放页生效。
    await expectLater(controller.setShowTranslation(false), completes);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kLyricShowTranslationPrefKey), isFalse);
  });

  test('set 同值幂等，异值通知并落盘', () async {
    final controller = LyricToggleController();
    addTearDown(controller.dispose);
    var notifications = 0;
    controller.addListener(() => notifications++);

    // 默认已是 true：同值不通知、不写盘。
    await controller.setShowTranslation(true);
    expect(notifications, 0);

    await controller.setShowTranslation(false);
    expect(controller.showTranslation, isFalse);
    expect(notifications, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kLyricShowTranslationPrefKey), isFalse);

    // 再点一次同值：仍不重复通知。
    await controller.setShowTranslation(false);
    expect(notifications, 1);
  });
}
