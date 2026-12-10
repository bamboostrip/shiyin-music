import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/ui/settings/download_location_settings.dart';
import 'package:shiyin_music/ui/settings/download_path_input_dialog.dart';

/// 「下载位置」的确定性部分：路径规范化、file_picker 失败时的
/// PowerShell WinForms 兜底脚本构造与 -EncodedCommand 编码。
void main() {
  group('normalizeDirectoryInput', () {
    test('去首尾空白', () {
      expect(normalizeDirectoryInput('  D:\\Music\\dl  '), r'D:\Music\dl');
    });

    test('去掉「复制为路径」带的成对引号', () {
      expect(normalizeDirectoryInput(r'"D:\Music\dl"'), r'D:\Music\dl');
      expect(normalizeDirectoryInput("'D:\\Music\\dl'"), r'D:\Music\dl');
      // 引号内外的空白一起清掉。
      expect(normalizeDirectoryInput(r'  "D:\Music\dl"  '), r'D:\Music\dl');
    });

    test('不成对的引号原样保留（可能是合法文件名）', () {
      expect(normalizeDirectoryInput(r'D:\Music"'), r'D:\Music"');
    });

    test('去掉末尾多余分隔符，保留盘符根与 Unix 根', () {
      expect(normalizeDirectoryInput(r'D:\Music\dl\'), r'D:\Music\dl');
      expect(normalizeDirectoryInput('D:/Music/dl//'), 'D:/Music/dl');
      expect(normalizeDirectoryInput(r'C:\'), r'C:\');
      expect(normalizeDirectoryInput('C:/'), 'C:/');
      expect(normalizeDirectoryInput('/'), '/');
    });

    test('只有盘符时补成盘符根', () {
      expect(normalizeDirectoryInput('D:'), r'D:\');
      expect(normalizeDirectoryInput('d:'), r'd:\');
    });

    test('空串与纯空白返回空串', () {
      expect(normalizeDirectoryInput(''), '');
      expect(normalizeDirectoryInput('   '), '');
    });

    test('UNC 路径只去尾分隔符', () {
      expect(
        normalizeDirectoryInput(r'\\nas\share\music\'),
        r'\\nas\share\music',
      );
    });
  });

  group('isAbsoluteDirectoryPath', () {
    test('接受盘符路径、UNC 与 Unix/Android 绝对路径', () {
      expect(isAbsoluteDirectoryPath(r'D:\Music'), isTrue);
      expect(isAbsoluteDirectoryPath('D:/Music'), isTrue);
      expect(isAbsoluteDirectoryPath(r'D:\'), isTrue);
      expect(isAbsoluteDirectoryPath(r'\\nas\share\music'), isTrue);
      expect(isAbsoluteDirectoryPath('/storage/emulated/0/Music'), isTrue);
      expect(isAbsoluteDirectoryPath('/'), isTrue);
    });

    test('拒绝相对路径与未展开的环境变量', () {
      expect(isAbsoluteDirectoryPath('Music'), isFalse);
      expect(isAbsoluteDirectoryPath(r'Music\sub'), isFalse);
      expect(isAbsoluteDirectoryPath('D:'), isFalse);
      expect(isAbsoluteDirectoryPath(r'%USERPROFILE%\Music'), isFalse);
      expect(isAbsoluteDirectoryPath('~/Music'), isFalse);
    });
  });

  group('buildFolderBrowserScript', () {
    test('含初始目录时预填输入框，路径原样保留', () {
      final script = buildFolderBrowserScript(
        r'D:\SyncUp\Downloads\shiyin_downloads',
      );
      expect(
        script,
        contains(r"$text.Text = 'D:\SyncUp\Downloads\shiyin_downloads'"),
      );
      // 仍保留目录树浏览器，供不熟悉路径的用户点选。
      expect(script, contains('FolderBrowserDialog'));
      // 只有点「确定」才输出；取消时 stdout 为空即 null。
      expect(script, contains('DialogResult]::OK'));
      expect(script, contains(r'Write-Output $text.Text'));
    });

    test('无初始目录时不预填输入框', () {
      final script = buildFolderBrowserScript(null);
      expect(script, isNot(contains("\$text.Text = '")));
    });

    test("路径含单引号时转义为 '' 防止 PS 字符串提前闭合", () {
      final script = buildFolderBrowserScript(r"D:\Hank's Music");
      expect(script, contains(r"$text.Text = 'D:\Hank''s Music'"));
    });
  });

  group('encodePowerShellScript', () {
    test('输出为 Base64 的 UTF-16LE，可无损还原', () {
      const script = "Write-Output '/select,\"D:\\a b\\周杰伦.mp3\"'";
      final encoded = encodePowerShellScript(script);

      // Base64 还原出 UTF-16LE 字节，再按 UTF-16LE 解回原字符串。
      final bytes = base64Decode(encoded);
      final units = <int>[];
      for (var i = 0; i + 1 < bytes.length; i += 2) {
        units.add(bytes[i] | (bytes[i + 1] << 8));
      }
      expect(String.fromCharCodes(units), script);
    });
  });
}
