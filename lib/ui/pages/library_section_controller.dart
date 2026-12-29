import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/prefs_write.dart';

/// 「我的」页各分组（听歌时光机 / 歌单 / 收藏的专辑 / 我的云盘）折叠状态的
/// 持久化键。
///
/// **设备级、不按账号隔离**（issue #43 的多账号评估结论）：
/// 折叠状态是「我怎么看这个页面」的布局习惯，与 `playback_state`、
/// 播放页版式等 UI 偏好同级别；按账号隔离要额外处理切号重载、登出与
/// 删号留下的孤儿键，收益不匹配风险。键名不带 uid；若将来产品明确要求
/// 按账号记忆，新增带 uid 的键并在此回退即可。
const String kLibrarySectionExpandedPrefKey = 'ui.library_section_expanded';

/// 进程级折叠状态缓存（issue #43 的「切页伸缩」回归的修复点）。
///
/// 页面原本只能在 initState 里发起**异步**读盘：首帧用编译期默认值画出
/// 「全部展开」，读盘回来才经 `_CollapsibleSection` 的 AnimatedCrossFade
/// 演 220ms 收起——用户看到的就是「收起来的歌单栏快速伸缩一下」。
///
/// 由 `main` 在 runApp 之前 [LibrarySectionController.prime] 填好，页面
/// [LibrarySectionController.load] 同步取用，首帧即持久化状态；每次落盘后
/// 同步刷新，桌面端分区被 LRU 淘汰后重建也能直接命中，不必再读盘。
///
/// null = 没有预读或没有持久化值（缺键/损坏）——此时退回异步读盘，
/// 行为与改动前一致（无持久化值时默认值本来就是正确画面，不会闪）。
Map<String, bool>? _cachedState;

/// 「我的」页分组折叠状态的记忆控制器（issue #43）。
///
/// 五个分组（听歌时光机 / 我创建的歌单 / 我收藏的歌单 / 收藏的专辑 /
/// 我的云盘）的
/// 展开状态原先写死在页面字段里，每次冷启动都会回到默认值。本控制器：
/// - 冷启动 [load] 读回上次状态；
/// - 每次切换 [setXxxExpanded] 立即落盘（一次一个 JSON 值，避免
///   Windows 上多次整表重写 prefs）。
class LibrarySectionController extends ChangeNotifier {
  bool _createdExpanded = true;
  bool _collectedExpanded = true;
  bool _albumsExpanded = false;
  bool _cloudExpanded = true;
  bool _timeMachineExpanded = true;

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
  bool get timeMachineExpanded => _timeMachineExpanded;

  /// 启动阶段（runApp 之前）预读一次折叠状态，填进进程级缓存。
  ///
  /// 读盘失败只留下空缓存：页面退回异步读盘，行为等同改动前，绝不影响
  /// 启动。耗时是一次已预热的 SharedPreferences 内存读（themeController
  /// 在它之前已经把实例建好）。
  static Future<void> prime() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _cachedState = _decode(prefs.getString(kLibrarySectionExpandedPrefKey));
    } catch (_) {
      _cachedState = null;
    }
  }

  /// 解码持久化的 JSON；缺键、类型不符、JSON 损坏一律返回 null（= 没有
  /// 可用状态，按默认值展示）。
  static Map<String, bool>? _decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final values = <String, bool>{};
      for (final entry in decoded.entries) {
        final value = entry.value;
        if (value is bool) values['${entry.key}'] = value;
      }
      return values;
    } catch (_) {
      return null;
    }
  }

  /// 仅测试用：清掉进程级缓存，模拟「新进程还没预读」。
  ///
  /// 缓存是静态的，同一测试文件里的多个用例会互相看到对方的落盘结果；
  /// 需要走异步读盘路径的用例（如模拟重启）必须先调它。
  @visibleForTesting
  static void resetCacheForTest() => _cachedState = null;

  /// 从 prefs 读回上次的折叠状态；读失败或数据损坏时保持默认值。
  Future<void> load() async {
    // 启动已预读：**同步**套用（返回前状态就位）。此刻页面还没建出来，
    // 没有监听者需要通知，也绝不能 notify——那会在 initState 里触发
    // setState。
    final cached = _cachedState;
    if (cached != null) {
      _apply(cached);
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_disposed) return;
      final decoded = _decode(prefs.getString(kLibrarySectionExpandedPrefKey));
      if (decoded == null) return;
      if (_apply(decoded)) notifyListeners();
    } catch (_) {
      // prefs 不可用或 JSON 损坏：按默认值展示，不影响页面。
    }
  }

  /// 套用解码后的状态，返回是否真的发生了变化。
  bool _apply(Map<String, bool> decoded) {
    var changed = false;
    bool readField(String key, bool current) {
      final value = decoded[key];
      if (value == null || value == current) return current;
      changed = true;
      return value;
    }

    _createdExpanded = readField('created', _createdExpanded);
    _collectedExpanded = readField('collected', _collectedExpanded);
    _albumsExpanded = readField('albums', _albumsExpanded);
    _cloudExpanded = readField('cloud', _cloudExpanded);
    // 旧版持久化 JSON 没有该键：缺省保持展开（与新增分组前的可见性一致）。
    _timeMachineExpanded = readField('timeMachine', _timeMachineExpanded);
    return changed;
  }

  Future<void> setCreatedExpanded(bool value) =>
      _set(value, (v) => _createdExpanded = v, _createdExpanded);

  Future<void> setCollectedExpanded(bool value) =>
      _set(value, (v) => _collectedExpanded = v, _collectedExpanded);

  Future<void> setAlbumsExpanded(bool value) =>
      _set(value, (v) => _albumsExpanded = v, _albumsExpanded);

  Future<void> setCloudExpanded(bool value) =>
      _set(value, (v) => _cloudExpanded = v, _cloudExpanded);

  Future<void> setTimeMachineExpanded(bool value) =>
      _set(value, (v) => _timeMachineExpanded = v, _timeMachineExpanded);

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
    final snapshot = <String, bool>{
      'created': _createdExpanded,
      'collected': _collectedExpanded,
      'albums': _albumsExpanded,
      'cloud': _cloudExpanded,
      'timeMachine': _timeMachineExpanded,
    };
    // 缓存先同步：写盘失败也不该让后续重建拿到旧状态（会话内真相优先）。
    _cachedState = snapshot;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringIfChanged(
        kLibrarySectionExpandedPrefKey,
        jsonEncode(snapshot),
      );
    } catch (_) {}
  }
}
