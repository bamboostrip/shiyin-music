import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/services/folder_launcher.dart';

/// Android「打开所在目录」原生桥的 Dart 侧契约。
///
/// 真实的 DocumentsUI / 文件管理器行为无法在单测里复现，这里固定三件事：
/// - 结果码到 [FolderOpenOutcome] 的映射（含未知码不得当成"已打开"）；
/// - 通道未注册（桌面宿主 / 旧版原生）与原生抛异常时不得抛给调用方；
/// - 请求参数形态（路径原样透传，编码交给原生）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('shiyin_music/folder');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  const musicDir = '/storage/emulated/0/Download/音乐';

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  group('FolderLauncher.openDirectory', () {
    const cases = <String, FolderOpenOutcome>{
      'opened': FolderOpenOutcome.opened,
      'picker': FolderOpenOutcome.picker,
      'appPrivate': FolderOpenOutcome.appPrivate,
      'unsupported': FolderOpenOutcome.unsupported,
      'unavailable': FolderOpenOutcome.unavailable,
    };

    for (final entry in cases.entries) {
      test('原生返回 ${entry.key} → ${entry.value.name}', () async {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'openDirectory');
          expect(call.arguments, <String, Object?>{'path': musicDir});
          return entry.key;
        });

        expect(await FolderLauncher.openDirectory(musicDir), entry.value);
      });
    }

    test('未知结果码按 failed：没打开就不能当成已打开', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => 'opened?');
      expect(
        await FolderLauncher.openDirectory(musicDir),
        FolderOpenOutcome.failed,
      );
    });

    test('原生返回 null 按 failed', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      expect(
        await FolderLauncher.openDirectory(musicDir),
        FolderOpenOutcome.failed,
      );
    });

    test('通道未注册（桌面宿主/旧版原生）→ failed，不抛异常', () async {
      // 不装 mock handler：invokeMethod 抛 MissingPluginException。
      expect(
        await FolderLauncher.openDirectory(musicDir),
        FolderOpenOutcome.failed,
      );
    });

    test('原生抛 PlatformException → failed，不抛异常', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'boom', message: 'startActivity failed');
      });
      expect(
        await FolderLauncher.openDirectory(musicDir),
        FolderOpenOutcome.failed,
      );
    });
  });

  group('FolderLauncher.fromCode', () {
    test('覆盖全部原生结果码', () {
      expect(FolderLauncher.fromCode('opened'), FolderOpenOutcome.opened);
      expect(FolderLauncher.fromCode('picker'), FolderOpenOutcome.picker);
      expect(
        FolderLauncher.fromCode('appPrivate'),
        FolderOpenOutcome.appPrivate,
      );
      expect(
        FolderLauncher.fromCode('unsupported'),
        FolderOpenOutcome.unsupported,
      );
      expect(
        FolderLauncher.fromCode('unavailable'),
        FolderOpenOutcome.unavailable,
      );
    });

    test('空/未知码兜底为 failed', () {
      expect(FolderLauncher.fromCode(null), FolderOpenOutcome.failed);
      expect(FolderLauncher.fromCode(''), FolderOpenOutcome.failed);
      expect(FolderLauncher.fromCode('OPENED'), FolderOpenOutcome.failed);
    });
  });
}
