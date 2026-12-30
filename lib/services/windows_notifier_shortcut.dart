import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// local_notifier 在 Windows 上经 WinToast 使用 [appName] 作为进程
/// AppUserModelID（AUMID），并复用
/// `%APPDATA%\Microsoft\Windows\Start Menu\Programs\<appName>.lnk`。
///
/// WinToast 只校验该快捷方式的 AUMID 是否一致，不校验它的目标 exe 是否仍是
/// 当前进程。旧快捷方式如果还指向已删除/搬迁的其它 exe，Windows 会按 AUMID
/// 取到这个快捷方式，任务栏图标变成系统默认的空白页图标。这里在调用
/// `localNotifier.setup` 之前检查该快捷方式：目标不是当前 exe 就删掉，随后
/// WinToast 会按当前 exe 重新创建正确的快捷方式。
Future<void> repairStaleNotifierShortcut({
  required String appName,
  String? appDataPath,
  String? executablePath,
  void Function(String message)? onLog,
}) async {
  if (!Platform.isWindows) return;
  final appData = (appDataPath ?? Platform.environment['APPDATA'])?.trim();
  final exe = (executablePath ?? Platform.resolvedExecutable).trim();
  if (appData == null || appData.isEmpty || exe.isEmpty) return;
  await repairStaleNotifierShortcutFile(
    shortcutPath: notifierShortcutPath(appDataPath: appData, appName: appName),
    executablePath: exe,
    onLog: onLog,
  );
}

/// WinToast / local_notifier 维护的开始菜单快捷方式路径。
@visibleForTesting
String notifierShortcutPath({
  required String appDataPath,
  required String appName,
}) {
  final base = appDataPath.endsWith('\\')
      ? appDataPath.substring(0, appDataPath.length - 1)
      : appDataPath;
  return '$base\\Microsoft\\Windows\\Start Menu\\Programs\\$appName.lnk';
}

/// 检查 [shortcutPath] 是否指向 [executablePath]；不是则删除并返回 true。
///
/// 删除后由后续的 `localNotifier.setup` 重建快捷方式。文件不存在、读取或
/// 删除失败都静默返回 false，不影响通知初始化流程。
@visibleForTesting
Future<bool> repairStaleNotifierShortcutFile({
  required String shortcutPath,
  required String executablePath,
  void Function(String message)? onLog,
}) async {
  final log = onLog ?? debugPrint;
  try {
    final file = File(shortcutPath);
    if (!await file.exists()) return false;
    final bytes = await file.readAsBytes();
    if (shortcutReferencesExecutable(bytes, executablePath)) return false;
    await file.delete();
    log(
      '[时音][local_notifier] 已删除指向其他程序的旧开始菜单快捷方式，'
      '随后由 WinToast 按当前程序重建: $shortcutPath',
    );
    return true;
  } catch (error) {
    log('[时音][local_notifier] 检查/修复开始菜单快捷方式失败（忽略）: $error');
    return false;
  }
}

/// 快捷方式文件是否引用了 [executablePath]。
///
/// WinToast 通过 IShellLink::SetPath 写入绝对路径，.lnk 的 LinkInfo 里同时
/// 保存 ANSI 与 UTF-16LE 两种形式。这里忽略大小写对完整路径做包含判断，
/// 避免手写完整的 Shell Link 解析；路径先统一成反斜杠。
@visibleForTesting
bool shortcutReferencesExecutable(List<int> bytes, String executablePath) {
  final target = executablePath.trim().replaceAll('/', r'\').toLowerCase();
  if (target.isEmpty) return false;
  final ansi = latin1.decode(bytes, allowInvalid: true).toLowerCase();
  if (ansi.contains(target)) return true;
  // UTF-16LE：.lnk 结构里的宽字符字段按 2 字节对齐，但整体起点不保证，
  // 两种奇偶相位都查一次。
  for (final offset in const <int>[0, 1]) {
    final units = <int>[];
    for (var i = offset; i + 1 < bytes.length; i += 2) {
      units.add(bytes[i] | (bytes[i + 1] << 8));
    }
    if (String.fromCharCodes(units).toLowerCase().contains(target)) {
      return true;
    }
  }
  return false;
}
