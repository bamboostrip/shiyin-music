import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/services/windows_notifier_shortcut.dart';

List<int> _utf16le(String value) => <int>[
  for (final unit in value.codeUnits) ...[unit & 0xFF, (unit >> 8) & 0xFF],
];

void main() {
  final exe =
      r'D:\AllCode\flutter\shiyin-music\build\windows\x64\runner\Debug\ShiYinMusic.exe';

  group('notifierShortcutPath', () {
    test('拼出开始菜单 Programs 下的 WinToast 快捷方式路径', () {
      expect(
        notifierShortcutPath(
          appDataPath: r'C:\Users\Bambo\AppData\Roaming',
          appName: '时音',
        ),
        r'C:\Users\Bambo\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\时音.lnk',
      );
    });

    test('appDataPath 末尾带反斜杠时不会出现双反斜杠', () {
      expect(
        notifierShortcutPath(
          appDataPath: 'C:\\Users\\Bambo\\AppData\\Roaming\\',
          appName: '时音',
        ),
        r'C:\Users\Bambo\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\时音.lnk',
      );
    });
  });

  group('shortcutReferencesExecutable', () {
    test('识别 UTF-16LE 编码的目标路径（忽略大小写）', () {
      final bytes = <int>[
        0x4C,
        0x00,
        ..._utf16le(exe.toUpperCase()),
        0x00,
        0x00,
      ];
      expect(shortcutReferencesExecutable(bytes, exe), isTrue);
    });

    test('识别 ANSI 编码的目标路径', () {
      final bytes = <int>[0x4C, 0x00, ...exe.codeUnits, 0x00];
      expect(shortcutReferencesExecutable(bytes, exe), isTrue);
    });

    test('识别奇数偏移的 UTF-16LE 目标路径', () {
      final bytes = <int>[0x00, ..._utf16le(exe), 0x00, 0x00];
      expect(shortcutReferencesExecutable(bytes, exe), isTrue);
    });

    test('exe 路径传入正斜杠时会归一化为反斜杠再比较', () {
      final bytes = <int>[..._utf16le(exe)];
      expect(
        shortcutReferencesExecutable(bytes, exe.replaceAll(r'\', '/')),
        isTrue,
      );
    });

    test('目标指向其它（或已不存在的）exe 时返回 false', () {
      final other =
          r'D:\AllCode\flutter\kgka_Music_hl_automotive\build\windows\x64\runner\Debug\kgka_music_hl.exe';
      final bytes = <int>[..._utf16le(other)];
      expect(shortcutReferencesExecutable(bytes, exe), isFalse);
    });

    test('空字节或空路径不误判', () {
      expect(shortcutReferencesExecutable(const <int>[], exe), isFalse);
      expect(shortcutReferencesExecutable(_utf16le(exe), '  '), isFalse);
    });
  });

  group('repairStaleNotifierShortcutFile', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('shiyin_notifier_lnk_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('删除目标不是当前 exe 的旧快捷方式并返回 true', () async {
      final shortcut = File('${tempDir.path}\\时音.lnk');
      final stale =
          r'D:\AllCode\flutter\kgka_Music_hl_automotive\build\windows\x64\runner\Debug\kgka_music_hl.exe';
      await shortcut.writeAsBytes(<int>[
        0x4C,
        0x00,
        ..._utf16le(stale),
        0x00,
        0x00,
      ]);
      final logs = <String>[];

      final removed = await repairStaleNotifierShortcutFile(
        shortcutPath: shortcut.path,
        executablePath: exe,
        onLog: logs.add,
      );

      expect(removed, isTrue);
      expect(await shortcut.exists(), isFalse);
      expect(logs.single, contains('已删除指向其他程序的旧开始菜单快捷方式'));
    });

    test('目标已是当前 exe 的快捷方式保持不动并返回 false', () async {
      final shortcut = File('${tempDir.path}\\时音.lnk');
      await shortcut.writeAsBytes(<int>[
        0x4C,
        0x00,
        ..._utf16le(exe),
        0x00,
        0x00,
      ]);
      final logs = <String>[];

      final removed = await repairStaleNotifierShortcutFile(
        shortcutPath: shortcut.path,
        executablePath: exe,
        onLog: logs.add,
      );

      expect(removed, isFalse);
      expect(await shortcut.exists(), isTrue);
      expect(logs, isEmpty);
    });

    test('快捷方式不存在时静默返回 false', () async {
      final logs = <String>[];
      final removed = await repairStaleNotifierShortcutFile(
        shortcutPath: '${tempDir.path}\\not-exists.lnk',
        executablePath: exe,
        onLog: logs.add,
      );

      expect(removed, isFalse);
      expect(logs, isEmpty);
    });
  });
}
