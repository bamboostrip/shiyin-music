import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 译/音显示开关的持久化键。
///
/// 移动端歌词页、PC/车机分栏播放页与车机沉浸播放页共用同一份设置：
/// 在任一版式里关掉翻译，切到另一版式仍是关的。
const String kLyricShowTranslationPrefKey = 'settings.lyric_show_translation';
const String kLyricShowRomanizationPrefKey = 'settings.lyric_show_romanization';

/// 译/音显示开关的共享状态（issue #42）。
///
/// 播放页有两套版式（分栏 / 沉浸），歌词面板与「更多」菜单分属两棵子树，
/// 开关状态原先各自 `setState` + 手写 prefs 读写。抽成控制器后：
/// - 两套版式共用同一份读写逻辑与同一组键；
/// - 谁改了都 `notifyListeners`，宿主用 `AnimatedBuilder` 接一次即可。
class LyricToggleController extends ChangeNotifier {
  LyricToggleController({
    bool showTranslation = true,
    bool showRomanization = false,
  }) : _showTranslation = showTranslation,
       _showRomanization = showRomanization;

  bool _showTranslation;
  bool _showRomanization;

  /// 宿主可能在 [load] 的 prefs future 完成前就退出播放页；迟到的读盘结果
  /// 不能再改状态或 notifyListeners（会命中 used-after-disposed 断言）。
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// 是否显示歌词翻译（默认开，与移动端歌词页一致）。
  bool get showTranslation => _showTranslation;

  /// 是否显示拼音/音译（默认关）。
  bool get showRomanization => _showRomanization;

  /// 从 prefs 读回用户选择；读失败保持构造时的默认值（不阻断播放页）。
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_disposed) return;
      final translation = prefs.getBool(kLyricShowTranslationPrefKey);
      final romanization = prefs.getBool(kLyricShowRomanizationPrefKey);
      var changed = false;
      if (translation != null && translation != _showTranslation) {
        _showTranslation = translation;
        changed = true;
      }
      if (romanization != null && romanization != _showRomanization) {
        _showRomanization = romanization;
        changed = true;
      }
      if (changed) notifyListeners();
    } catch (_) {
      // prefs 不可用（冷启动竞态/测试环境）时按默认值展示，不影响播放。
    }
  }

  /// 同值幂等：不写盘、不通知，避免菜单连点造成空重建。
  ///
  /// 已销毁时只落盘不通知：回调可能比宿主晚一拍（弹层关闭动画期间），
  /// 用户这次选择仍该保存，但不能对已 dispose 的 notifier 发通知。
  Future<void> setShowTranslation(bool show) async {
    if (_showTranslation == show) return;
    _showTranslation = show;
    if (!_disposed) notifyListeners();
    await _persist(kLyricShowTranslationPrefKey, show);
  }

  Future<void> setShowRomanization(bool show) async {
    if (_showRomanization == show) return;
    _showRomanization = show;
    if (!_disposed) notifyListeners();
    await _persist(kLyricShowRomanizationPrefKey, show);
  }

  /// 落盘失败只吞掉异常：开关的会话内效果已经生效，不该因为一次写盘失败
  /// 把界面回滚成用户没选的样子。
  Future<void> _persist(String key, bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, value);
    } catch (_) {}
  }
}
