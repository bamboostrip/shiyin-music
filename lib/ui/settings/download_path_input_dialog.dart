import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// 手动输入下载目录的弹窗。
///
/// 系统文件夹选择器在部分平台（Windows 旧式 FolderBrowserDialog、Android
/// 的 SAF 目录树）只能逐级点选，深层目录要点很多次；这里给一个可直接
/// 粘贴完整路径的入口。弹窗只负责输入与非空校验，返回值由调用方探测
/// 可写并持久化（见 `DownloadLocationSettings`）。
class DownloadPathInputDialog extends StatefulWidget {
  const DownloadPathInputDialog({super.key, this.initialPath});

  /// 预填路径（通常是当前生效的下载目录）。
  final String? initialPath;

  @override
  State<DownloadPathInputDialog> createState() =>
      _DownloadPathInputDialogState();
}

class _DownloadPathInputDialogState extends State<DownloadPathInputDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: normalizeDirectoryInput(widget.initialPath ?? ''),
  );
  String? _error;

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
    Navigator.of(context).pop(path);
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
      title: const Text('手动输入下载位置'),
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
  final driveRoot = RegExp(r'^[A-Za-z]:[\\/]$');
  while (path.length > 1 && (path.endsWith('\\') || path.endsWith('/'))) {
    if (path == '/' || driveRoot.hasMatch(path)) break;
    path = path.substring(0, path.length - 1);
  }
  return path;
}
