import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/playlist_export.dart';

Song _song(String title, String artist, [Duration? duration]) => Song(
  id: title,
  title: title,
  artist: artist,
  hash: title,
  duration: duration,
);

void main() {
  group('playlistExportFileName', () {
    test('过滤 Windows 非法字符并保留中文歌单名', () {
      final name = playlistExportFileName('我喜欢的:音乐/2026?');
      expect(name, '歌单 - 我喜欢的_音乐_2026_.txt');
      expect(name, isNot(contains(RegExp(r'[<>:"/\\|?*]'))));
    });

    test('空白标题回退默认名，非法字符替换为下划线', () {
      expect(playlistExportFileName('   '), '歌单.txt');
      expect(playlistExportFileName('///'), '歌单 - ___.txt');
    });

    test('超长标题按 rune 截断在 60 字以内', () {
      final name = playlistExportFileName('歌' * 200);
      expect(name, '歌单 - ${'歌' * 60}.txt');
    });
  });

  group('encodePlaylistExport', () {
    test('按原始顺序输出表头与制表符分隔字段', () {
      final bytes = encodePlaylistExport([
        _song('晴天', '周杰伦', const Duration(minutes: 4, seconds: 29)),
        _song('稻香', '周杰伦', const Duration(hours: 1, minutes: 2, seconds: 3)),
        _song('无时长', '未知'),
      ]);
      final lines = const LineSplitter().convert(utf8.decode(bytes));

      expect(lines.first, '序号\t歌名\t歌手\t时长');
      expect(lines[1], '1\t晴天\t周杰伦\t04:29');
      expect(lines[2], '2\t稻香\t周杰伦\t1:02:03');
      expect(lines[3], '3\t无时长\t未知\t--:--');
    });

    test('转义歌名/歌手中的反斜杠、制表符与换行', () {
      final bytes = encodePlaylistExport([
        _song(r'A\B', 'C\tD\nE'),
      ]);
      final text = utf8.decode(bytes);
      expect(text, contains('1\tA\\\\B\tC\\tD\\nE\t--:--'));
    });

    test('空列表仅输出表头', () {
      final text = utf8.decode(encodePlaylistExport(const []));
      expect(text.trim(), '序号\t歌名\t歌手\t时长');
    });
  });

  group('writePlaylistExportToDirectory', () {
    test('写入 UTF-8 文件，同名时追加序号避免覆盖', () async {
      final dir = await Directory.systemTemp.createTemp('shiyin_export_test');
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final bytes = Uint8List.fromList(utf8.encode('v1'));
      final second = Uint8List.fromList(utf8.encode('v2'));

      final firstPath = await writePlaylistExportToDirectory(
        dir,
        '歌单.txt',
        bytes,
      );
      final secondPath = await writePlaylistExportToDirectory(
        dir,
        '歌单.txt',
        second,
      );

      expect(firstPath, endsWith('歌单.txt'));
      expect(secondPath, endsWith('歌单 (2).txt'));
      expect(await File(firstPath).readAsString(), 'v1');
      expect(await File(secondPath).readAsString(), 'v2');
    });
  });
}
