import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// 选择下载目录的弹窗：可直接输入/粘贴路径，也可点「浏览...」调系统选择器。
///
/// 系统文件夹选择器在部分平台（Windows 旧式 FolderBrowserDialog、Android
/// 的 SAF 目录树）只能逐级点选，深层目录要点很多次，因此统一在本弹窗里
/// 提供路径输入。弹窗只负责输入与非空校验，返回值由调用方探测可写并
/// 持久化（见 `DownloadLocationSettings`）。
class DownloadPathInputDialog extends StatefulWidget {
  const DownloadPathInputDialog({super.key, this.initialPath, this.onBrowse});

  /// 预填路径（通常是当前生效的下载目录）。
  final String? initialPath;

  /// 打开系统文件夹选择器；返回 null 表示用户取消。
  ///
  /// 提供时显示「浏览...」按钮。由调用方注入，便于复用平台兜底逻辑，
  /// 也便于测试。
  final Future<String?> Function(String? initialDirectory)? onBrowse;

  @override
  State<DownloadPathInputDialog> createState() =>
      _DownloadPathInputDialogState();
}

class _DownloadPathInputDialogState extends State<DownloadPathInputDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: normalizeDirectoryInput(widget.initialPath ?? ''),
  );
  String? _error;
  bool _browsing = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final path = normalizeDirectoryInput(_controller.text);
    if (path.isEmpty) {
      setState(() => _error = '请输入文件夹路径');
      return;
    }
    if (!isAbsoluteDirectoryPath(path)) {
      setState(
        () => _error = '请输入完整路径，例如 D:\\Music 或 /storage/emulated/0/Music',
      );
      return;
    }
    Navigator.of(context).pop(path);
  }

  Future<void> _browse() async {
    final onBrowse = widget.onBrowse;
    if (onBrowse == null || _browsing) return;
    setState(() => _browsing = true);
    try {
      final current = normalizeDirectoryInput(_controller.text);
      final picked = await onBrowse(
        current.isEmpty ? widget.initialPath : current,
      );
      if (!mounted || picked == null) return;
      setState(() {
        _controller.text = picked;
        _controller.selection = TextSelection.collapsed(offset: picked.length);
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '打开文件夹选择器失败：$e');
    } finally {
      if (mounted) setState(() => _browsing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // 平台各异的路径示例：Android 是 /storage 挂载点，Windows 是盘符。
    final hint = switch (defaultTargetPlatform) {
      TargetPlatform.android => '/storage/emulated/0/Music',
      TargetPlatform.windows => r'D:\Music\shiyin_downloads',
      _ => '/home/user/Music',
    };
    return AlertDialog(
      title: const Text('选择下载位置'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              labelText: '文件夹路径',
              hintText: '例如 $hint',
              errorText: _error,
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.folder_outlined),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '支持直接粘贴完整路径；文件夹不存在时会自动创建。',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
        ],
      ),
      actions: [
        if (widget.onBrowse != null)
          TextButton.icon(
            onPressed: _browsing ? null : _browse,
            icon: _browsing
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.folder_open_rounded, size: 18),
            label: const Text('浏览...'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('确定')),
      ],
    );
  }
}

/// 规范化用户输入的目录：去首尾空白、去掉「复制为路径」带的成对引号、
/// 去掉末尾多余分隔符（保留盘符根 `C:\` 与 Unix 根 `/`）。
///
/// 只有盘符没有分隔符的 `D:` 补成 `D:\`：Windows 上 `D:` 表示「D 盘当前
/// 目录」，直接保存会解析到不可预期的位置。
///
/// 不做存在性判断：目录可能尚不存在（保存前由 `ensureWritableDir` 创建）。
String normalizeDirectoryInput(String raw) {
  var path = raw.trim();
  if (path.length >= 2) {
    final first = path[0];
    final last = path[path.length - 1];
    if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
      path = path.substring(1, path.length - 1).trim();
    }
  }
  if (RegExp(r'^[A-Za-z]:$').hasMatch(path)) path = '$path\\';
  final driveRoot = RegExp(r'^[A-Za-z]:[\\/]$');
  while (path.length > 1 && (path.endsWith('\\') || path.endsWith('/'))) {
    if (path == '/' || driveRoot.hasMatch(path)) break;
    path = path.substring(0, path.length - 1);
  }
  return path;
}

/// 是否为「完整路径」：盘符绝对路径、UNC 共享路径或 Unix 绝对路径。
///
/// 相对路径（`Music`、`%USERPROFILE%\Music`）会被拒绝：`Directory` 会相对
/// 进程工作目录解析，工作目录一变同一个配置就指向别处，下载文件也就丢了。
bool isAbsoluteDirectoryPath(String path) {
  if (path.startsWith('/')) return true; // Unix / Android
  if (path.startsWith(r'\\')) return true; // Windows UNC 或 \\?\ 长路径
  return RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);
}
