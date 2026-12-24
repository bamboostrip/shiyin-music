import 'dart:io';

/// 统一用平台分隔符拼接目录与文件名。
///
/// `Directory.path`（path_provider 给的应用目录、Windows 盘符路径）本身带
/// 平台分隔符，若再手拼 `/` 会得到 `C:\Users\…\Documents/shiyin_downloads/xxx`
/// 这类混合路径：磁盘上能打开，但与用户自定义目录、历史目录、索引字符串
/// 按字符串比较时可能失配。目录内部的分隔符先统一为平台分隔符，
/// 已有尾部分隔符（`/` 或 `\`）会被去掉，根路径（`/`、`C:\`）保留分隔符语义。
String joinPath(String dir, String name) {
  final sep = Platform.pathSeparator;
  // 先把 dir 内部的分隔符统一到平台形态（用户自定义目录可能带 '/'
  // 或 '\'），再裁剪尾部分隔符；盘符根 C:\ / C:/ 裁剪后仍会补回 sep。
  final normalized = Platform.isWindows
      ? dir.replaceAll('/', sep)
      : dir.replaceAll('\\', sep);
  final trimmed = normalized.replaceFirst(RegExp(r'[/\\]+$'), '');
  if (trimmed.isEmpty) {
    return '$sep$name';
  }
  return '$trimmed$sep$name';
}

/// 路径比较归一化：把 `\` 统一成 `/`，并去掉非根路径的尾部分隔符。
///
/// **保持原大小写语义**（不做小写折叠）：是否大小写不敏感由平台文件系统
/// 决定，比较层不改变既有行为。仅用于比较，不用于写回索引——新写入的路径
/// 始终是 [joinPath] 的平台分隔符形态。
String normalizePathForComparison(String path) {
  var normalized = path.replaceAll('\\', '/');
  if (normalized.length > 1) {
    if (RegExp(r'^[A-Za-z]:/$').hasMatch(normalized)) {
      return normalized;
    }
    while (normalized.length > 1 && normalized.endsWith('/')) {
      final stripped = normalized.substring(0, normalized.length - 1);
      if (RegExp(r'^[A-Za-z]:$').hasMatch(stripped)) break;
      normalized = stripped;
    }
  }
  return normalized;
}

/// 两个路径是否指向同一位置（忽略分隔符差异与尾部多余分隔符）。
bool isSamePath(String a, String b) =>
    normalizePathForComparison(a) == normalizePathForComparison(b);
