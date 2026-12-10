import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 「在文件管理器中显示目录」在 Android 上的结果。
///
/// 与原生 `FolderLauncher.kt` 的结果码字符串一一对应，改动需两边同步。
enum FolderOpenOutcome {
  /// 系统文件管理器/文档浏览器已直接定位到该目录。
  opened,

  /// 已退化为系统目录选择器并定位到该目录（用户可当场浏览）。
  picker,

  /// 目录在应用专属空间（`Android/data/<包名>/…`），其他应用无权浏览。
  appPrivate,

  /// 路径不在共享存储，无法映射成系统文档 URI（未知挂载点等）。
  unsupported,

  /// 设备上没有能承接的应用（部分车机系统没有文件管理器/文档浏览器）。
  unavailable,

  /// 原生通道不可用或调用异常（桌面宿主、旧版原生未注册等）。
  failed,
}

/// 把「歌曲所在目录」交给系统文件管理器的 Android 原生桥。
///
/// 为什么必须走原生：Android 没有「打开文件夹」的通用 Intent，而 `file://`
/// 从 Android 7 起就会被 StrictMode 的 FileUriExposed 拦在系统解析之前
/// （既拉不起应用，也不会弹选择器——旧实现 `Uri.file()` + url_launcher 正是
/// 死在这一步）。唯一可行的口径是系统文档浏览器的目录 VIEW：
/// `content://com.android.externalstorage.documents/document/<root:path>` +
/// MIME `vnd.android.document/directory`，而路径 → document URI 的映射需要
/// 存储卷 ID，只能由原生完成。详见 `FolderLauncher.kt`。
///
/// 非 Android 宿主调用会拿到 [FolderOpenOutcome.failed]（通道未注册），不会
/// 抛异常；桌面端各自的 `explorer`/`open`/`xdg-open` 分支不受影响。
class FolderLauncher {
  const FolderLauncher._();

  /// 原生通道名（MainActivity 注册）。
  static const MethodChannel channel = MethodChannel('shiyin_music/folder');

  /// 打开 [path] 所在目录，返回原生处理结果（从不抛异常）。
  static Future<FolderOpenOutcome> openDirectory(String path) async {
    try {
      final code = await channel.invokeMethod<String>(
        'openDirectory',
        <String, Object?>{'path': path},
      );
      return fromCode(code);
    } on MissingPluginException {
      // 旧版原生 / 桌面宿主 / 测试环境：没有该通道，按失败处理由调用方兜底。
      debugPrint('[FolderLauncher] 原生通道未注册，按不可用处理: $path');
    } on PlatformException catch (error) {
      debugPrint('[FolderLauncher] 打开目录失败: $error');
    }
    return FolderOpenOutcome.failed;
  }

  /// 结果码 → 枚举。未知码一律按 [FolderOpenOutcome.failed]：宁可多一步兜底
  /// 提示，也不能把没打开的目录当成"已打开"。
  @visibleForTesting
  static FolderOpenOutcome fromCode(String? code) {
    return switch (code) {
      'opened' => FolderOpenOutcome.opened,
      'picker' => FolderOpenOutcome.picker,
      'appPrivate' => FolderOpenOutcome.appPrivate,
      'unsupported' => FolderOpenOutcome.unsupported,
      'unavailable' => FolderOpenOutcome.unavailable,
      _ => FolderOpenOutcome.failed,
    };
  }
}
