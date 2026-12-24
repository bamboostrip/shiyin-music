import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import '../models/music_models.dart';
import 'download_service.dart';
import 'path_utils.dart';

/// 歌单 TXT 导出：默认文件名与 UTF-8 制表符分隔文本编码。
///
/// 对齐上游 `464f7b49` 的导出格式：首行为表头，每行一首歌，字段按
/// 序号 / 歌名 / 歌手 / 时长 排列，按歌单原始顺序输出（含下架曲目）。

/// 生成系统保存 dialog 使用的文件名：过滤 Windows/macOS 非法字符并限长。
String playlistExportFileName(String title) {
  final stem = title
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  if (stem.isEmpty) return '歌单.txt';
  // 非 ASCII 名按 rune 截断，避免超过常见 255 字节文件名上限。
  return '歌单 - ${String.fromCharCodes(stem.runes.take(60))}.txt';
}

/// UTF-8 文本，制表符分隔字段，每首歌一行（按传入顺序）。
Uint8List encodePlaylistExport(Iterable<Song> songs) {
  final text = StringBuffer('序号\t歌名\t歌手\t时长\r\n');
  var index = 0;
  for (final song in songs) {
    text
      ..write(++index)
      ..write('\t${_escapeField(song.title)}')
      ..write('\t${_escapeField(song.artist)}')
      ..write('\t${_formatDuration(song.duration)}\r\n');
  }
  return Uint8List.fromList(utf8.encode(text.toString()));
}

String _escapeField(String value) => value
    .replaceAll(r'\', r'\\')
    .replaceAll('\t', r'\t')
    .replaceAll('\r', r'\r')
    .replaceAll('\n', r'\n');

String _formatDuration(Duration? duration) {
  if (duration == null || duration.isNegative) return '--:--';
  final hours = duration.inHours;
  final minutes = (duration.inMinutes % 60).toString().padLeft(2, '0');
  final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
  final time = hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  final milliseconds = duration.inMilliseconds % 1000;
  return milliseconds == 0
      ? time
      : '$time.${milliseconds.toString().padLeft(3, '0')}';
}

/// 将导出内容写入 [dir]，同名时追加 ` (2)`、` (3)` 避免覆盖用户已有文件。
/// 返回实际写入的文件路径。
Future<String> writePlaylistExportToDirectory(
  Directory dir,
  String fileName,
  Uint8List bytes,
) async {
  if (!dir.existsSync()) {
    await dir.create(recursive: true);
  }
  final dot = fileName.lastIndexOf('.');
  final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
  final ext = dot > 0 ? fileName.substring(dot) : '';
  var target = File(joinPath(dir.path, fileName));
  for (var n = 2; target.existsSync(); n++) {
    target = File(joinPath(dir.path, '$stem ($n)$ext'));
  }
  await target.writeAsBytes(bytes);
  return target.path;
}

/// 选择导出目录并落盘；用户取消返回 null，选择器异常回退下载目录。
///
/// fork 的 `file_picker` 11.x 尚无 `saveFile`，因此用「选目录 + 固定文件名」
/// 实现保存；取消选择不写文件，不让用户误以为导出成功。
Future<String?> savePlaylistExport({
  required String fileName,
  required Uint8List bytes,
}) async {
  try {
    final picked = await FilePicker.getDirectoryPath(dialogTitle: '选择导出位置');
    if (picked == null) return null;
    return await writePlaylistExportToDirectory(
      Directory(picked),
      fileName,
      bytes,
    );
  } catch (error) {
    debugPrint('[playlist-export] 选择导出目录或写入失败，回退下载目录: $error');
    try {
      final dir = await DownloadService().downloadDir();
      return await writePlaylistExportToDirectory(dir, fileName, bytes);
    } catch (fallbackError) {
      debugPrint('[playlist-export] 回退目录写入失败: $fallbackError');
      // 选择目录与回退目录都失败：向上抛出让调用方提示导出失败，
      // 不能返回 null 与「用户取消」混淆成静默无反应。
      rethrow;
    }
  }
}
