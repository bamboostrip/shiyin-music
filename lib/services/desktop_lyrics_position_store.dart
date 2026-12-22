import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Offset;

import 'package:path_provider/path_provider.dart';

/// 桌面歌词悬浮窗位置的独立小文件存储（**只由主窗引擎读写**）。
///
/// 为什么不放 SharedPreferences：Windows/Linux 的 legacy prefs 每次 `set*`
/// 都把**整份** prefs 做 `jsonEncode` 再 `writeAsStringSync`。主窗 prefs 文件
/// 可能是 MB 级（实测 1.8 MB 时约 40ms/次），拖动结束要写 left/bottom 两个
/// 键合计约 80ms，会同步卡住主窗 isolate（松手瞬间掉帧）；而且 prefs 由
/// 主窗/子窗两引擎各自缓存整文件快照，跨引擎写盘会互相覆盖（历史"关闭后
/// 记不住位置"的根因）。
///
/// 窗口位置只有两个数字，单独一个小文件（<100B）异步写，开销可忽略。旧版
/// 存在 SharedPreferences（`desktop_lyrics.window.*`）的位置由
/// `WindowsDesktopLyricsBridge.loadStoredOverlayOrigin` 首次加载时迁移进来。
class OverlayPositionStore {
  const OverlayPositionStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider = directoryProvider;

  /// 进程级单例；测试可替换为内存实现或临时目录实现。
  static OverlayPositionStore instance = const OverlayPositionStore();

  static const String fileName = 'desktop_lyrics_window.json';

  /// 位置文件所在目录；缺省用应用支持目录（与 shared_preferences.json 同目录）。
  final Future<Directory> Function()? _directoryProvider;

  /// 写队列：拖动结束上报与关窗补存可能并发到达，串行化避免同一小文件
  /// 被两次 `writeAsString`（截断+写）交错写坏。
  static Future<void> _writeQueue = Future<void>.value();

  Future<File> _resolveFile() async {
    final provider = _directoryProvider;
    final dir = provider != null
        ? await provider()
        : await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  /// 读取窗口落点（**底边左角**逻辑坐标）；无记录/损坏/无权限返回 null。
  Future<Offset?> read() async {
    try {
      // 等排队中的写完成，读到的才是最新内容。
      await _writeQueue;
      final file = await _resolveFile();
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      final left = (decoded['left'] as num?)?.toDouble();
      final bottom = (decoded['bottom'] as num?)?.toDouble();
      if (left == null || bottom == null || !left.isFinite || !bottom.isFinite) {
        return null;
      }
      return Offset(left, bottom);
    } on Exception {
      // 文件损坏/无权限/测试环境无 path_provider：当作无记录。
      return null;
    }
  }

  /// 写入窗口落点（底边左角逻辑坐标）。失败吞掉：不影响悬浮窗使用。
  Future<void> write(Offset bottomLeft) {
    final task = _writeQueue.then((_) => _writeFile(bottomLeft));
    _writeQueue = task;
    return task;
  }

  Future<void> _writeFile(Offset bottomLeft) async {
    try {
      final file = await _resolveFile();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode(<String, double>{
          'left': bottomLeft.dx,
          'bottom': bottomLeft.dy,
        }),
        flush: true,
      );
    } on Exception {
      // 位置记忆失败不影响展示（下次关闭再试）。
    }
  }
}
