// 路径分隔符统一回归（上游 6ef61b1c）：
// - 目录拼接统一使用平台分隔符（Windows 真实跑 `\`），不再手拼 `/`；
// - 比较处（历史目录去重、在播文件判定等）按归一化分隔符比较；
// - 存量索引路径不重写，新写入路径用平台分隔符。
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiyin_music/config/app_config.dart';
import 'package:shiyin_music/services/download_service.dart';
import 'package:shiyin_music/services/path_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory tempRoot;
  late TestDefaultBinaryMessenger messenger;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempRoot = await Directory.systemTemp.createTemp('shiyin_path_sep_');
    messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathProviderChannel, (call) async {
      switch (call.method) {
        case 'getTemporaryDirectory':
        case 'getApplicationDocumentsDirectory':
        case 'getApplicationSupportDirectory':
          return tempRoot.path;
      }
      return null;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(pathProviderChannel, null);
    try {
      await tempRoot.delete(recursive: true);
    } catch (_) {}
  });

  group('path_utils', () {
    test('joinPath 使用平台分隔符并处理已有尾部分隔符', () {
      final base = 'C:\\Users\\demo\\Documents';
      final expected =
          'C:\\Users\\demo\\Documents${Platform.pathSeparator}name.mp3';
      // Windows 下验证真实 `\`；非 Windows 下只是同构验证分隔符去重。
      if (Platform.isWindows) {
        expect(joinPath(base, 'name.mp3'), expected);
        expect(joinPath('$base\\', 'name.mp3'), expected);
        expect(joinPath('$base/', 'name.mp3'), expected);
        expect(joinPath('$base///', 'name.mp3'), expected);
        expect(joinPath('C:\\', 'name.mp3'), 'C:\\name.mp3');
      } else {
        expect(joinPath('/tmp/demo', 'name.mp3'), '/tmp/demo/name.mp3');
        expect(joinPath('/tmp/demo/', 'name.mp3'), '/tmp/demo/name.mp3');
        expect(joinPath('/', 'name.mp3'), '/name.mp3');
      }
    });

    test('joinPath 归一目录内部分隔符，盘符根不丢分隔符', () {
      if (Platform.isWindows) {
        // 用户自定义目录 D:/Music（设置弹窗不转换 '/'）拼接后不得混合分隔符。
        expect(joinPath('D:/Music', 'xxx.mp3'), r'D:\Music\xxx.mp3');
        expect(joinPath('D:/Music/', 'xxx.mp3'), r'D:\Music\xxx.mp3');
        expect(
          joinPath(r'D:\Music/Sub\A', 'xxx.mp3'),
          r'D:\Music\Sub\A\xxx.mp3',
        );
        expect(joinPath('C:/', 'name.mp3'), r'C:\name.mp3');
        expect(joinPath('C:/', 'name.mp3'), joinPath('C:\\', 'name.mp3'));
      } else {
        expect(joinPath(r'D:\Music', 'xxx.mp3'), 'D:/Music/xxx.mp3');
        expect(joinPath(r'D:\Music\\', 'xxx.mp3'), 'D:/Music/xxx.mp3');
        expect(joinPath(r'/tmp/a\b', 'xxx.mp3'), '/tmp/a/b/xxx.mp3');
        expect(joinPath('\\', 'name.mp3'), '/name.mp3');
      }
    });

    test('isSamePath 统一分隔符与尾部分隔符，保持大小写语义', () {
      expect(isSamePath(r'D:\Music\a.mp3', 'D:/Music/a.mp3'), isTrue);
      expect(isSamePath(r'D:\Music\song', r'D:\Music\song\\'), isTrue);
      expect(isSamePath(r'D:\Music\a.mp3', r'D:\music\a.mp3'), isFalse);
      expect(isSamePath(r'D:\Music', r'D:\Music2'), isFalse);
    });
  });

  group('默认目录 / 自定义目录使用平台分隔符', () {
    test('桌面默认下载目录：<Downloads>/<下载目录名> 不再出现混合分隔符', () async {
      final service = DownloadService()
        ..testDownloadsDirectoryProvider = () async => tempRoot;

      final dir = await service.downloadDir();

      expect(dir.path, joinPath(tempRoot.path, AppConfig.downloadDirName));
      expect(dir.existsSync(), isTrue);
      if (Platform.isWindows) {
        // tempRoot 本身是原生 `\` 路径，拼接后不应再出现 `/`。
        expect(dir.path.contains('/'), isFalse);
        expect(
          dir.path.endsWith('\\${AppConfig.downloadDirName}'),
          isTrue,
        );
      }
    });

    test('桌面自定义下载目录：保持用户目录并自然拼接', () async {
      final custom = joinPath(tempRoot.path, '我的下载');
      await DownloadService.setCustomDownloadDir(custom);
      final service = DownloadService()
        ..testDownloadsDirectoryProvider = () async => tempRoot;

      final dir = await service.downloadDir();

      expect(dir.path, custom);
      expect(dir.existsSync(), isTrue);
    });

    test('自定义目录带 / 时，新拼接路径使用平台分隔符且不改写存量目录', () async {
      final custom = Platform.isWindows
          ? '${tempRoot.path.replaceAll('\\', '/')}/我的下载'
          : '${tempRoot.path}/我的下载';
      await DownloadService.setCustomDownloadDir(custom);
      final service = DownloadService()
        ..testDownloadsDirectoryProvider = () async => tempRoot;

      final dir = await service.downloadDir();
      final target = joinPath(dir.path, 'xxx.mp3');

      expect(dir.path, custom);
      expect(isSamePath(target, '$custom/xxx.mp3'), isTrue);
      if (Platform.isWindows) {
        expect(target.contains('/'), isFalse);
        expect(target, '${tempRoot.path}\\我的下载\\xxx.mp3');
      }
    });

    test('播放缓存目录使用平台分隔符拼接', () async {
      final dir = await DownloadService().playCacheDir();

      expect(dir.path, joinPath(tempRoot.path, AppConfig.playCacheDirName));
      expect(dir.existsSync(), isTrue);
      if (Platform.isWindows) {
        expect(dir.path.contains('/'), isFalse);
      }
    });
  });

  group('历史目录归一化', () {
    test('legacyDownloadDirs 生成的默认候选使用平台分隔符', () async {
      final dirs = await DownloadService().legacyDownloadDirs();
      final paths = dirs.map((d) => d.path).toList();
      final expected = joinPath(tempRoot.path, AppConfig.downloadDirName);

      expect(paths, contains(expected));
      if (Platform.isWindows) {
        for (final path in paths) {
          expect(path.contains('/'), isFalse, reason: '不应出现混合分隔符: $path');
        }
      }
    });

    test('legacyDownloadDirs 按归一化比较排除当前目录（历史记录带 `/`）', () async {
      final current = joinPath(tempRoot.path, 'current_download');
      // 模拟旧版本记入历史的另一种分隔符写法（Windows 上 `\` → `/`）。
      final historyVariant = current.replaceAll('\\', '/');
      SharedPreferences.setMockInitialValues({
        DownloadService.downloadDirOverrideKey: current,
        DownloadService.downloadDirOverrideHistoryKey: [historyVariant],
      });

      final dirs = await DownloadService().legacyDownloadDirs();

      expect(
        dirs.any((d) => isSamePath(d.path, current)),
        isFalse,
        reason: '当前目录（即使历史里是另一种分隔符写法）不能出现在历史候选里',
      );
    });
  });
}
