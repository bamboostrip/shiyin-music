import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/prefs_write.dart';

/// 「我的」页四个歌单分组折叠状态的持久化键。
///
/// **设备级、不按账号隔离**（issue #43 的多账号评估结论）：
/// 折叠状态是「我怎么看这个页面」的布局习惯，与 `playback_state`、
/// 播放页版式等 UI 偏好同级别；按账号隔离要额外处理切号重载、登出与
/// 删号留下的孤儿键，收益不匹配风险。键名不带 uid；若将来产品明确要求
/// 按账号记忆，新增带 uid 的键并在此回退即可。
const String kLibrarySectionExpandedPrefKey = 'ui.library_section_expanded';

/// 「我的」页分组折叠状态的记忆控制器（issue #43）。
///
/// 四个分组（我创建的歌单 / 我收藏的歌单 / 收藏的专辑 / 我的云盘）的
/// 展开状态原先写死在页面字段里，每次冷启动都会回到默认值。本控制器：
/// - 冷启动 [load] 读回上次状态；
/// - 每次切换 [setXxxExpanded] 立即落盘（一次一个 JSON 值，避免
///   Windows 上多次整表重写 prefs）。
class LibrarySectionController extends ChangeNotifier {
  bool _createdExpanded = true;
  bool _collectedExpanded = true;
  bool _albumsExpanded = false;
  bool _cloudExpanded = true;

  /// 页面可能在 [load] 的 prefs future 完成前就销毁：迟到的读盘结果
  /// 不能再改状态或 notifyListeners（会命中 used-after-disposed 断言）。
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  bool get createdExpanded => _createdExpanded;
  bool get collectedExpanded => _collectedExpanded;
  bool get albumsExpanded => _albumsExpanded;
  bool get cloudExpanded => _cloudExpanded;

  /// 从 prefs 读回上次的折叠状态；读失败或数据损坏时保持默认值。
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_disposed) return;
      final raw = prefs.getString(kLibrarySectionExpandedPrefKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;

      var changed = false;
      bool readField(String key, bool current) {
        final value = decoded[key];
        if (value is! bool || value == current) return current;
        changed = true;
        return value;
      }

      _createdExpanded = readField('created', _createdExpanded);
      _collectedExpanded = readField('collected', _collectedExpanded);
      _albumsExpanded = readField('albums', _albumsExpanded);
      _cloudExpanded = readField('cloud', _cloudExpanded);
      if (changed) notifyListeners();
    } catch (_) {
      // prefs 不可用或 JSON 损坏：按默认值展示，不影响页面。
    }
  }

  Future<void> setCreatedExpanded(bool value) =>
      _set(value, (v) => _createdExpanded = v, _createdExpanded);

  Future<void> setCollectedExpanded(bool value) =>
      _set(value, (v) => _collectedExpanded = v, _collectedExpanded);

  Future<void> setAlbumsExpanded(bool value) =>
      _set(value, (v) => _albumsExpanded = v, _albumsExpanded);

  Future<void> setCloudExpanded(bool value) =>
      _set(value, (v) => _cloudExpanded = v, _cloudExpanded);

  /// 同值幂等：不通知、不写盘，避免连点造成空重建与无谓写盘。
  Future<void> _set(bool value, void Function(bool) apply, bool current) async {
    if (value == current) return;
    apply(value);
    if (!_disposed) notifyListeners();
    await _persist();
  }

  /// 落盘失败只吞掉异常：折叠的会话内效果已经生效，不该因一次写盘失败
  /// 把界面回滚成用户没选的样子。
  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringIfChanged(
        kLibrarySectionExpandedPrefKey,
        jsonEncode(<String, bool>{
          'created': _createdExpanded,
          'collected': _collectedExpanded,
          'albums': _albumsExpanded,
          'cloud': _cloudExpanded,
        }),
      );
    } catch (_) {}
  }
}
