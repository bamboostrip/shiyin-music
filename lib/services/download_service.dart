import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_config.dart';
import '../models/music_models.dart';
import 'android_storage_access.dart';
import 'audio_file_format.dart';
import 'download_metadata_writer.dart';
import 'flac_tag_writer.dart';
import 'id3_tag_writer.dart';
import 'image_disk_cache.dart';
import 'path_utils.dart';

/// 下载任务类型。
enum DownloadTaskKind { download, playCache }

/// 下载文件命名模板：`{歌手}-{歌名}`（默认，历史行为）或 `{歌名}-{歌手}`，
/// 连接符可选 `-` 或两侧各带一个空格的 ` - `（issue #34：不少用户的曲库按
/// `歌手 - 歌名` 命名，下载文件与之对齐）。
///
/// 只作用于**新下载**；播放缓存恒用默认模板——内部缓存按 codec 探测的
/// 路径匹配索引，模板混入只会制造索引失配，且缓存文件名用户不可见。
enum DownloadNameTemplate {
  artistTitle('artist-title', '歌手-歌名', '-', '周杰伦-晴天.mp3'),
  titleArtist('title-artist', '歌名-歌手', '-', '晴天-周杰伦.mp3'),
  artistTitleSpaced(
    'artist-title-spaced',
    '歌手 - 歌名',
    ' - ',
    '周杰伦 - 晴天.mp3',
  ),
  titleArtistSpaced(
    'title-artist-spaced',
    '歌名 - 歌手',
    ' - ',
    '晴天 - 周杰伦.mp3',
  );

  const DownloadNameTemplate(
    this.storedValue,
    this.label,
    this.separator,
    this.example,
  );

  /// prefs 存储值（settings.download_name_template）。
  final String storedValue;

  /// 设置项展示名。
  final String label;

  /// 歌手与歌名之间的连接符；两段各自清洗后已无首尾空白，直接拼接。
  final String separator;

  /// 示例文件名（真实感展示，帮用户理解各模板的差别）。
  final String example;
}

/// 历史下载目录名全集（当前名 + 改名前旧名）：配合文档/下载两个父目录
/// 组合出全部历史落点，供 [DownloadService.legacyDownloadDirs] 对账。
const Set<String> _legacyDownloadDirNameCandidates = {
  AppConfig.downloadDirName,
  AppConfig.legacyDownloadDirName,
};

/// 内部待执行任务。
class _PendingTask {
  _PendingTask({
    required this.kind,
    required this.song,
    required this.quality,
    required this.url,
    required this.completer,
    this.onProgress,
  });

  final DownloadTaskKind kind;
  final Song song;
  final AudioQuality quality;
  final String url;
  final Completer<String> completer;
  final void Function(int received, int total)? onProgress;
}

/// 歌曲下载服务（IO 层 + dio 下载 + 并发管理）。
///
/// 下载到持久目录（用户主动下载），播放缓存到临时目录（系统可清理）。
/// 两者共享并发上限，用户主动下载优先。
class DownloadService {
  DownloadService();

  /// 用户自定义下载目录的 prefs 键（设置页「下载 - 下载位置」写入，
  /// 桌面与 Android 共用）。
  ///
  /// 空 / 未设置 = 跟随系统默认（桌面为系统「下载」目录下的
  /// [AppConfig.downloadDirName] 子目录，Android 为应用专属外部目录）。
  /// 只影响之后的新下载；
  /// 已有条目的索引是绝对路径，文件留在原处仍可播可删；换目录前的
  /// 旧自定义目录会记入 [downloadDirOverrideHistoryKey]，下次对账
  /// 按「以文件为准」语义搬入新目录（见 [legacyDownloadDirs]）。
  static const String downloadDirOverrideKey = 'download_dir_override';

  /// 下载文件命名模板 prefs key（见 [DownloadNameTemplate]）。
  static const String downloadNameTemplateKey = 'settings.download_name_template';

  /// prefs 存储值 → 模板。缺失/脏值一律回退默认 [DownloadNameTemplate.artistTitle]
  /// （与 `settings.download_quality` 的脏值策略一致：手改/旧数据不能把下载锁死）。
  static DownloadNameTemplate nameTemplateFromStored(String? stored) =>
      DownloadNameTemplate.values.firstWhere(
        (t) => t.storedValue == stored,
        orElse: () => DownloadNameTemplate.artistTitle,
      );

  /// 模板 → prefs 存储值。
  static String storedNameTemplateValue(DownloadNameTemplate template) =>
      template.storedValue;

  /// 读取当前命名模板（按需 getInstance：SharedPreferences 有内存缓存，
  /// 与 [downloadDir] 的读取模式一致；逐任务读取使队列中途改模板对后续
  /// 任务立即生效）。
  static Future<DownloadNameTemplate> loadNameTemplate() async {
    final prefs = await SharedPreferences.getInstance();
    return nameTemplateFromStored(prefs.getString(downloadNameTemplateKey));
  }

  /// 任务落盘文件名：用户下载按设置模板；播放缓存恒默认模板（见
  /// [DownloadNameTemplate] 的说明）。
  Future<String> fileNameForTask(
    Song song,
    AudioQuality quality,
    DownloadTaskKind kind,
  ) {
    if (kind != DownloadTaskKind.download) {
      return Future.value(fileNameFor(song, quality));
    }
    return loadNameTemplate().then(
      (template) => fileNameFor(song, quality, template: template),
    );
  }

  /// 历史自定义下载目录的 prefs 键（StringList，最多保留
  /// [_maxOverrideHistory] 条）：每次换目录/恢复默认时把被替换掉的
  /// 旧自定义目录记入，供 [legacyDownloadDirs] 对账找回。
  /// 不记的话旧文件永远“以文件为准”不了，与上面的搬移注释自相矛盾。
  static const String downloadDirOverrideHistoryKey =
      'download_dir_override_history';
  static const int _maxOverrideHistory = 10;

  /// 读取用户自定义下载目录；未设置（空 / 空白）返回 null。
  static Future<String?> customDownloadDirOverride() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(downloadDirOverrideKey);
    if (raw == null || raw.trim().isEmpty) return null;
    return raw.trim();
  }

  /// 写入 / 清除自定义下载目录（[dir] 传 null 恢复系统默认）。
  ///
  /// 被替换掉的旧自定义目录会记入历史（见
  /// [downloadDirOverrideHistoryKey]），以便对账找回留在旧目录的文件；
  /// 值不变时不重复记录。
  static Future<void> setCustomDownloadDir(String? dir) async {
    final prefs = await SharedPreferences.getInstance();
    final previous = await customDownloadDirOverride();
    final next = (dir == null || dir.trim().isEmpty) ? null : dir.trim();
    if (previous != null && previous != next) {
      final history = List<String>.of(
        prefs.getStringList(downloadDirOverrideHistoryKey) ?? const [],
      )..remove(previous);
      history.insert(0, previous);
      while (history.length > _maxOverrideHistory) {
        history.removeLast();
      }
      await prefs.setStringList(downloadDirOverrideHistoryKey, history);
    }
    if (next == null) {
      await prefs.remove(downloadDirOverrideKey);
    } else {
      await prefs.setString(downloadDirOverrideKey, next);
    }
  }

  /// 读取历史自定义下载目录（去重、去空、去当前值，由调用方过滤）。
  static Future<List<String>> customDownloadDirHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(downloadDirOverrideHistoryKey);
    if (list == null) return const [];
    return list.where((e) => e.trim().isNotEmpty).toList();
  }

  /// 测试注入：替代 path_provider 的 [getDownloadsDirectory]（单测环境没有
  /// 平台实现，会抛 UnsupportedError / MissingPluginException）。
  @visibleForTesting
  Future<Directory?> Function()? testDownloadsDirectoryProvider;

  /// 探测目录是否可用作下载位置：确保存在并真实可写。
  ///
  /// 设置页保存前调用：选到不可写目录（权限不足、只读介质、路径是文件等）
  /// 时提前报错，而不是存下来等下载时才失败。成功返回目录；失败抛
  /// [StateError]（信息已是用户可读文案，可直接 Toast）。
  static Future<Directory> ensureWritableDir(String path) async {
    final dir = Directory(path);
    try {
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      final probe = File(joinPath(dir.path, '.shiyin_write_test'));
      await probe.writeAsString('ok');
      await probe.delete();
      return dir;
    } catch (error) {
      throw StateError('该文件夹不可写，换一个位置试试（$error）');
    }
  }

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(minutes: 10),
  ));
  final Map<String, CancelToken> _cancelTokens = {};
  // key -> 在途 .part 路径（清理时识别 transient 半成品）
  final Map<String, String> _partPaths = {};
  final int _maxConcurrent = AppConfig.maxConcurrentDownloads;
  int _running = 0;
  final List<_PendingTask> _queue = [];
  // 在途/排队任务索引（kind:cacheKey → 任务）：同键同类请求复用现有任务的
  // 完成 future，防止重复入队后两个 dio 流追加同一个 .part 文件、互相覆盖
  // 取消令牌/半成品注册表。
  final Map<String, _PendingTask> _tasksByKey = {};

  static String _registryKey(DownloadTaskKind kind, String cacheKey) =>
      '${kind.name}:$cacheKey';

  /// 取同键在途/排队任务，否则创建并入队。
  _PendingTask _taskFor({
    required DownloadTaskKind kind,
    required Song song,
    required AudioQuality quality,
    required String url,
    void Function(int received, int total)? onProgress,
  }) {
    final existing = _tasksByKey[_registryKey(kind, cacheKeyFor(song, quality))];
    if (existing != null) {
      return existing;
    }
    final task = _PendingTask(
      kind: kind,
      song: song,
      quality: quality,
      url: url,
      completer: Completer<String>(),
      onProgress: onProgress,
    );
    _tasksByKey[_registryKey(kind, cacheKeyFor(song, quality))] = task;
    _enqueue(task);
    return task;
  }

  /// 持久下载目录。
  ///
  /// 所有支持自定义下载位置的平台（桌面 + Android）优先使用用户在
  /// 设置页选择的目录；Android 选到系统公共目录时需要「所有文件访问」
  /// 权限（见 [AndroidStorageAccess]），未授权或目录不可用时回退默认目录，
  /// 避免整个下载功能被一个已失效的路径卡死。
  ///
  /// - Android：默认 App 专属外部目录（`Android/data/<包名>/files/
  ///   shiyin_downloads`），无需存储权限，卸载自动清理，不被系统相册/
  ///   音乐扫描。API29+ 分区存储下公共 Download 裸写必 EACCES。
  ///   存量用户旧索引仍是公共目录绝对路径，文件本身还在就继续可播可删；
  ///   新下载落新目录，目录大小统计口径随之切换（一次性显示回落，属预期）。
  /// - 桌面端（Windows/Linux/macOS）：系统"下载"目录（path_provider 的
  ///   getDownloadsDirectory：Windows 是 shell Downloads 已知目录，Linux 是
  ///   XDG Downloads）——与"歌曲已保存到下载目录"的通知文案、更新包
  ///   落点（app_update_service 同用 Downloads）保持一致；
  ///   用户在设置页设置了自定义「下载位置」时优先使用所选目录；
  /// - 其他平台（iOS 等）或获取失败时回退到应用文档目录。
  Future<Directory> downloadDir() async {
    if (Platform.isAndroid) {
      final custom = await customDownloadDirOverride();
      if (custom != null) {
        final resolved = await _resolveAndroidCustomDir(custom);
        if (resolved != null) return resolved;
      }
      try {
        final external = await getExternalStorageDirectory();
        if (external != null) {
          return _ensureDir(
            Directory(joinPath(external.path, AppConfig.downloadDirName)),
          );
        }
      } catch (_) {
        // 取外部目录失败（如外置存储未挂载）则落到文档目录兜底
      }
      final base = await getApplicationDocumentsDirectory();
      return _ensureDir(
        Directory(joinPath(base.path, AppConfig.downloadDirName)),
      );
    }
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      // 用户自定义下载位置（设置-下载-下载位置）优先于系统 Downloads。
      // 目录失效（卷未挂载、共享盘断开）时 _ensureDir 抛错，由调用方转
      // 用户可读提示；对账侧已有「下载根不可用时保留全部条目」兜底。
      final custom = await customDownloadDirOverride();
      if (custom != null) {
        return _ensureDir(Directory(custom));
      }
      final downloadsDir = testDownloadsDirectoryProvider != null
          ? await testDownloadsDirectoryProvider!()
          : await getDownloadsDirectory();
      if (downloadsDir != null) {
        final dir = Directory(
          joinPath(downloadsDir.path, AppConfig.downloadDirName),
        );
        return _ensureDir(dir);
      }
      final base = await getApplicationDocumentsDirectory();
      return _ensureDir(
        Directory(joinPath(base.path, AppConfig.downloadDirName)),
      );
    }
    final base = await getApplicationDocumentsDirectory();
    return _ensureDir(
      Directory(joinPath(base.path, AppConfig.downloadDirName)),
    );
  }

  /// Android 用户自定义目录解析：不可用时返回 null，由 [downloadDir]
  /// 回退默认目录（而不是让每次下载都失败）。
  ///
  /// 判定顺序：
  /// 1. 目录在应用专属目录内（`Android/data/<包名>/files` / 文档目录）：
  ///    无需权限，直接创建使用；
  /// 2. 目录在公共存储（如 `Music`、`Download`）：先看「所有文件访问」标志，
  ///    标志为未授权时**再做一次真实写入探测**——权限标志
  ///    （`isExternalStorageManager`）在部分 ROM / 授权返回时序下会滞后或
  ///    误报，以实际可写为准，避免「明明能写却被判成不可用」；
  /// 3. 真实不可写（未授权、卷离线、只读介质、路径指向文件）：记日志后
  ///    回退默认目录，设置值保留，存储恢复后自动重新生效。
  Future<Directory?> _resolveAndroidCustomDir(String path) async {
    final appDirs = await _androidAppDirs();
    final withinAppDirs = isPathWithinDirectories(path, appDirs);
    if (!withinAppDirs &&
        !await AndroidStorageAccess.hasSharedStorageAccess()) {
      // 标志说未授权：可能是真的没授权，也可能只是标志滞后/误报。用一次
      // 探测写做最终判定（探测失败会抛 StateError，消息可直接给用户看）。
      try {
        final dir = await ensureWritableDir(path);
        debugPrint(
          '[DownloadService] 「所有文件访问」标志为未授权，但目录实际可写，'
          '继续使用自定义目录: $path',
        );
        return dir;
      } catch (error) {
        debugPrint(
          '[DownloadService] 自定义下载目录不可用（$error），'
          '本次回退默认目录: $path',
        );
        return null;
      }
    }
    try {
      return await _ensureDir(Directory(path));
    } on FileSystemException catch (error) {
      debugPrint(
        '[DownloadService] 自定义下载目录不可用（$error），'
        '本次回退默认目录: $path',
      );
      return null;
    }
  }

  /// 目录确保存在；创建失败（如 XDG 目录指向无权限位置）原样抛出，
  /// 由调用方转为用户可读的下载失败提示。
  Future<Directory> _ensureDir(Directory dir) async {
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Android 应用专属目录（无需「所有文件访问」即可读写）。
  ///
  /// 「应用专属 vs 公共存储」的判据只用到这两处：外置存储的
  /// `Android/data/<包名>/files` 与应用文档目录。取不到的候选直接跳过
  /// （path_provider 偶发不可用），此时按「公共存储」处理 —— 保守侧：
  /// 多扫一次无副作用的媒体库，好过漏扫导致车机看不到歌。
  Future<List<String>> _androidAppDirs() async {
    final appDirs = <String>[];
    try {
      final external = await getExternalStorageDirectory();
      if (external != null) appDirs.add(external.path);
    } catch (_) {
      // path_provider 偶尔不可用：退化为仍需权限判断，保守侧更安全
    }
    try {
      appDirs.add((await getApplicationDocumentsDirectory()).path);
    } catch (_) {}
    return appDirs;
  }

  /// [path] 是否落在 Android 系统会索引的公共存储（而非应用专属目录）。
  ///
  /// 旧下载修复用它决定要不要触发媒体库扫描：应用专属目录
  /// （`Android/data/<包名>/files`、应用文档目录）本身不被系统索引，扫了
  /// 也没有意义；只有用户把下载位置自定义到公共目录（`Music`、`Download`
  /// 等，需要「所有文件访问」）时，MediaStore/车机蓝牙列表才认这些文件。
  ///
  /// 非 Android 平台恒为 false：桌面端 [scanForMediaLibrary] 本就是 no-op。
  Future<bool> isSharedStoragePath(String path) async {
    if (!Platform.isAndroid) return false;
    if (path.trim().isEmpty) return false;
    return !isPathWithinDirectories(path, await _androidAppDirs());
  }

  /// 清理目录里崩溃残留的标签临时文件（`.id3.tmp` / `.tag.tmp`）。
  ///
  /// 标签写入是「同目录临时文件 + rename」：写到一半被系统杀进程会留下一个
  /// 与音频同级的大文件（无损动辄几十 MB）。播放缓存目录的 `.part` 有清理
  /// 器，下载目录此前没有，用户自定义到公共「下载」目录时会一直堆着。
  ///
  /// 只删「够旧」的：修复可与新下载并发，尚在写入的临时文件 mtime 是新的。
  /// 认不出的后缀一律不碰，返回删除的个数。
  Future<int> cleanStaleTagTempFilesIn(
    Directory dir, {
    Duration minAge = const Duration(hours: 1),
  }) async {
    if (!dir.existsSync()) return 0;
    final now = DateTime.now();
    var removed = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final path = entity.path;
        if (!path.endsWith(Id3TagWriter.tempSuffix) &&
            !path.endsWith(FlacTagWriter.tempSuffix)) {
          continue;
        }
        try {
          final modified = (await entity.stat()).modified;
          if (now.difference(modified) < minAge) continue;
          await entity.delete();
          removed++;
        } catch (_) {
          // 单个文件失败（被占用/竞态删除）：跳过，下次再清
        }
      }
    } catch (error) {
      debugPrint('[DownloadService] 清理标签临时文件失败（已忽略）: $error');
    }
    if (removed > 0) {
      debugPrint('[DownloadService] 清理标签临时文件 $removed 个: ${dir.path}');
    }
    return removed;
  }

  /// 历史下载目录候选（不含当前目录），供索引与磁盘对账。
  ///
  /// 桌面端目录布局历经过两次变更——改名（ka_music_* → shiyin_*）与
  /// Windows 下载目录对齐系统 Downloads（此前落在文档目录）——旧索引条目
  /// 里的绝对路径可能指向以下任一历史位置：
  /// - `<文档目录>/shiyin_downloads`、`<文档目录>/ka_music_downloads`
  ///   （415b76a 前 Windows/macOS 的下载落点；改名迁移只重写了索引
  ///   字符串时文件仍留在 ka_music 目录）
  /// - `<系统下载目录>/ka_music_downloads`（改名前的 Linux 落点）
  /// - 历史自定义目录（[customDownloadDirHistory]）：换过下载位置后旧目录
  ///   里的文件仍在原处，不纳入搬移就会变成「换了目录 = 旧歌丢索引」。
  ///
  /// Android 只把**应用专属目录**当历史候选：
  /// - 默认落点（`Android/data/<包名>/files/shiyin_downloads`、外置存储
  ///   不可用时的文档目录）参与搬移——用户首次改到自定义目录后，旧下载
  ///   跟着搬走，不会留在既看不见、又随卸载删除的私有目录里；
  /// - 用户主动选过的公共目录（如「音乐」「下载」）**不参与搬移**：恢复
  ///   默认或换目录时，文件保留在用户选择的位置，不会被静默移回应用
  ///   专属目录（那样其他播放器/车机就看不到这些歌了）。索引仍指向原
  ///   文件，照常可播可删。
  Future<List<Directory>> legacyDownloadDirs() async {
    final dirs = <Directory>[];
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      Directory? docs;
      Directory? downloads;
      try {
        docs = await getApplicationDocumentsDirectory();
      } catch (_) {}
      try {
        downloads = await getDownloadsDirectory();
      } catch (_) {}
      for (final base in [docs, downloads]) {
        if (base == null) continue;
        for (final name in _legacyDownloadDirNameCandidates) {
          dirs.add(Directory(joinPath(base.path, name)));
        }
      }
      // 桌面历史自定义目录：换位置后旧文件搬入当前目录，与「以文件为准」
      // 的桌面口径一致。
      try {
        for (final historyPath in await customDownloadDirHistory()) {
          dirs.add(Directory(historyPath));
        }
      } catch (_) {
        // prefs 读取失败不影响既有历史目录对账
      }
    } else if (Platform.isAndroid) {
      final bases = <Directory?>[];
      try {
        bases.add(await getExternalStorageDirectory());
      } catch (_) {}
      try {
        bases.add(await getApplicationDocumentsDirectory());
      } catch (_) {}
      for (final base in bases) {
        if (base == null) continue;
        for (final name in _legacyDownloadDirNameCandidates) {
          dirs.add(Directory(joinPath(base.path, name)));
        }
      }
    }
    // 排除当前下载目录（macOS/Linux 下文档目录兜底路径可能与历史路径重合；
    // 历史数据可能带另一种分隔符/尾部分隔符，按归一化比较）。
    Directory? current;
    try {
      current = await downloadDir();
    } catch (_) {}
    final resolved = current;
    if (resolved != null) {
      dirs.removeWhere((d) => isSamePath(d.path, resolved.path));
    }
    return dirs;
  }

  /// 配置了自定义下载目录、但当前解析不到它（权限被回收、卷离线等）。
  ///
  /// 对账用：[downloadDir] 此时会回退默认目录，若仍按「文件已被外部删除」
  /// 口径裁剪索引，存储恢复后条目就丢了。返回 true 时对账只做保留与采用。
  Future<bool> customDownloadDirUnavailable() async {
    final custom = await customDownloadDirOverride();
    if (custom == null) return false;
    try {
      final current = await downloadDir();
      return !isSamePath(current.path, custom);
    } catch (_) {
      return true;
    }
  }

  /// 临时播放缓存目录。
  Future<Directory> playCacheDir() async {
    final base = await getTemporaryDirectory();
    final dir = Directory(joinPath(base.path, AppConfig.playCacheDirName));
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 文件名清洗时单段（歌手/歌名）的码点上限。
  ///
  /// Windows NTFS 单组件 255 字符 + 未开 LongPathsEnabled 时整路径 260：
  /// 叠加下载目录前缀与"歌手-歌名.flac"两段，超长歌名（酷狗常见
  /// "【超清Hi-Res】…"长后缀）会在 CreateFile 处永久失败且重试必现。
  /// 120 码点（中文约 120 字）对单曲名足够宽裕。
  static const int _kMaxNameComponentLength = 120;

  /// 文件命名：模板决定歌手/歌名的先后与连接符；`{ext}` 按音质。
  String fileNameFor(
    Song song,
    AudioQuality quality, {
    DownloadNameTemplate template = DownloadNameTemplate.artistTitle,
  }) {
    final ext = quality == AudioQuality.lossless ? 'flac' : 'mp3';
    final safeArtist = _sanitizeFileName(song.artist);
    final safeTitle = _sanitizeFileName(song.title);
    final name = (safeArtist.isNotEmpty && safeTitle.isNotEmpty)
        ? switch (template) {
            DownloadNameTemplate.artistTitle ||
            DownloadNameTemplate.artistTitleSpaced =>
              '$safeArtist${template.separator}$safeTitle',
            DownloadNameTemplate.titleArtist ||
            DownloadNameTemplate.titleArtistSpaced =>
              '$safeTitle${template.separator}$safeArtist',
          }
        : song.hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    return '$name.$ext';
  }

  /// 移除文件名中不合法的字符（供单测）。
  ///
  /// - 三平台文件系统非法字符 `\ / : * ? " < > |` → `_`；
  /// - 控制字符（0x00-0x1F，API 偶发 `\n` 等）整段剥离：Linux 文件名合法
  ///   而 Windows CreateFile 拒绝，两端行为必须一致；
  /// - 压缩连续 `_` 与首尾空白/下划线；
  /// - 超长截断到 [_kMaxNameComponentLength] 码点（Windows 255 字符/组件
  ///   与 MAX_PATH 260 限制，避免超长歌名成为"重试必失败"的毒丸下载）。
  @visibleForTesting
  String sanitizeFileName(String name) => _sanitizeFileName(name);

  String _sanitizeFileName(String name) {
    var cleaned = name
        .replaceAll(RegExp(r'[\x00-\x1f]'), '')
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceFirst(RegExp(r'^_+'), '')
        .replaceFirst(RegExp(r'_+$'), '')
        .trim();
    if (cleaned.length > _kMaxNameComponentLength) {
      cleaned = cleaned.substring(0, _kMaxNameComponentLength)
          .replaceFirst(RegExp(r'[_\s]+$'), '');
    }
    return cleaned;
  }

  /// 缓存 key：{hash}_{quality.apiValue}
  String cacheKeyFor(Song song, AudioQuality quality) {
    final safeHash = song.hash.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    return '${safeHash}_${quality.apiValue}';
  }

  /// 下载到持久目录（用户下载）。支持断点续传。
  ///
  /// [onProgress] 回调 (received, total)。返回最终文件路径。
  Future<String> download({
    required Song song,
    required AudioQuality quality,
    required String url,
    required void Function(int received, int total) onProgress,
  }) {
    final task = _taskFor(
      kind: DownloadTaskKind.download,
      song: song,
      quality: quality,
      url: url,
      onProgress: onProgress,
    );
    return task.completer.future;
  }

  /// 下载到临时缓存目录（播放缓存）。无进度上报（静默）。
  Future<String> cacheForPlayback({
    required Song song,
    required AudioQuality quality,
    required String url,
  }) {
    final task = _taskFor(
      kind: DownloadTaskKind.playCache,
      song: song,
      quality: quality,
      url: url,
    );
    return task.completer.future;
  }

  void _enqueue(_PendingTask task) {
    // 用户下载优先：插入队列头部之后（在其它下载任务之后、播放缓存之前）
    if (task.kind == DownloadTaskKind.download) {
      // 插入到第一个 playCache 任务之前
      final firstPlayCache = _queue
          .indexWhere((t) => t.kind == DownloadTaskKind.playCache);
      if (firstPlayCache >= 0) {
        _queue.insert(firstPlayCache, task);
      } else {
        _queue.add(task);
      }
    } else {
      _queue.add(task);
    }
    _processQueue();
  }

  Future<void> _processQueue() async {
    if (_running >= _maxConcurrent) return;
    if (_queue.isEmpty) return;

    final task = _queue.removeAt(0);
    _running++;

    try {
      final path = await _executeTask(task);
      task.completer.complete(path);
    } catch (error) {
      task.completer.completeError(error);
    } finally {
      // 出注册表后同键新请求才会重新入队；其间到达的请求拿到已完成的
      // future（成功得路径/失败得错误），不会重复下载。
      _tasksByKey.remove(
        _registryKey(task.kind, cacheKeyFor(task.song, task.quality)),
      );
      _running--;
      _processQueue();
    }
  }

  Future<String> _executeTask(_PendingTask task) async {
    final key = cacheKeyFor(task.song, task.quality);
    final fileName =
        await fileNameForTask(task.song, task.quality, task.kind);
    final dir = task.kind == DownloadTaskKind.download
        ? await downloadDir()
        : await playCacheDir();
    final targetPath = joinPath(dir.path, fileName);
    // .part 带 cacheKey：不同歌曲清洗出同名文件（大小写变体/非法字符
    // 归一）时若共用 partPath，并发下载会互相写对方的半成品。
    final partPath = '$targetPath.$key.part';
    final partFile = File(partPath);
    // 续传版本标识 sidecar（强 ETag + 资源指纹，见 [downloadWithResume]）。
    final validatorFile = File(_resumeValidatorPath(partPath));
    // 升级迁移：旧版 partPath 为 $targetPath.part（不带 key），新版无法
    // 复用，残留即垃圾。首次遇到顺手删除，避免公共 Download 目录堆积。
    final legacyPart = File('$targetPath.part');
    if (legacyPart.path != partPath) {
      if (legacyPart.existsSync()) {
        try {
          await legacyPart.delete();
        } catch (_) {}
      }
      final legacyValidator = File(_resumeValidatorPath(legacyPart.path));
      if (legacyValidator.existsSync()) {
        try {
          await legacyValidator.delete();
        } catch (_) {}
      }
    }
    final resourceFingerprint = resumeResourceFingerprint(
      source: task.song.source.name,
      hash: task.song.hash,
      quality: task.quality.apiValue,
      url: task.url,
    );
    final cancelToken = CancelToken();
    // 注册表按 kind:cacheKey 隔离：下载与播放缓存写不同目录的 .part，
    // 同歌同音质可并行；若共用平键会互相覆盖取消令牌注册。
    final registryKey = _registryKey(task.kind, key);
    _cancelTokens[registryKey] = cancelToken;
    _partPaths[registryKey] = partPath;

    try {
      try {
        await downloadWithResume(
          dio: _dio,
          url: task.url,
          partPath: partPath,
          onProgress: task.onProgress,
          cancelToken: cancelToken,
          resourceFingerprint: resourceFingerprint,
        );
      } on DioException catch (error) {
        // 416 Range Not Satisfiable：.part 比远端资源还长（脏数据），
        // 删掉整包重下，否则该任务永久失败。版本 sidecar 一并清掉。
        if (error.response?.statusCode == 416) {
          try {
            await File(partPath).delete();
          } on Exception {
            // 删除失败（被占用等）：交给下一次重试再清。
          }
          try {
            await validatorFile.delete();
          } on Exception {
            // 同上：sidecar 清理失败交给下一次重试。
          }
          await downloadWithResume(
            dio: _dio,
            url: task.url,
            partPath: partPath,
            onProgress: task.onProgress,
            cancelToken: cancelToken,
            resourceFingerprint: resourceFingerprint,
          );
        } else {
          rethrow;
        }
      }

      // 落盘前内容校验（上游 2fed4b66 + d5834488 的校验部分）：HTTP 200
      // 不等于音频，空/超短文件、HTML/JSON 错误页一律拒绝。用户下载与播放
      // 缓存共用本路径，两者都会被拦下。失败删掉 .part 与 sidecar，不留垃圾。
      //
      // 旧库修复（DownloadController.repairDownloadedFiles）对不支持的旧
      // 文件仍是「跳过、不删」，口径只在这里的新落盘路径生效。
      final audioExt = await audioExtension(partFile);
      if (audioExt == null) {
        try {
          if (partFile.existsSync()) await partFile.delete();
        } on FileSystemException catch (error) {
          debugPrint('[DownloadService] 删除非法下载内容失败（已忽略）: $error');
        }
        try {
          if (validatorFile.existsSync()) await validatorFile.delete();
        } on FileSystemException catch (error) {
          debugPrint('[DownloadService] 删除版本标识失败（已忽略）: $error');
        }
        throw const FormatException('下载内容不是可识别的音频');
      }

      // 下载完成，重命名 .part 为最终文件。目标已存在且**音频长度**与本次
      // 产物不同视为"同名不同歌"（大小写不敏感文件系统上大小写变体、或
      // 非法字符归一后的碰撞），换名保留两份，绝不静默覆盖另一首歌；
      // 音频长度相同几乎必为同一内容（同歌重下，目标可能已带 ID3 标签），
      // 覆盖无副作用。
      final finalPath = resolveNonCollidingPath(targetPath, partPath);
      if (finalPath != targetPath && File(targetPath).existsSync()) {
        debugPrint(
          '[DownloadService] 目标文件已存在且音频长度不同，避免覆盖: '
          '$targetPath -> ${File(finalPath).uri.pathSegments.last}',
        );
      }
      await File(partPath).rename(finalPath);

      // 扩展名纠正（上游 3.3.0 `d688884`）：文件名在**请求音质**时就定好了
      // 扩展名，而服务端可能降级下发别的编码（flac → 320/128，
      // 见 DownloadController 的 _downloadQualityFallbackChain）。按真实字节
      // 改名，第三方播放器 / 车机才会选对解析器。
      //
      // 只对用户下载做：播放缓存文件由本 App 自己按 codec 探测播放，改名
      // 反而会让缓存索引里的路径失配。
      var outputPath = finalPath;
      if (task.kind == DownloadTaskKind.download) {
        outputPath = await _correctExtension(finalPath);
      }

      return outputPath;
    } finally {
      try {
        // 取消：删掉半成品（上游口径：取消不保留可续传状态）。
        if (cancelToken.isCancelled && partFile.existsSync()) {
          await partFile.delete();
        }
        // part 已不存在（成功 rename / 校验失败删除 / 取消删除）时同步清
        // sidecar，不留孤儿 `.etag`。
        if (!partFile.existsSync() && validatorFile.existsSync()) {
          await validatorFile.delete();
        }
      } on FileSystemException catch (error) {
        debugPrint('[DownloadService] 清理临时文件失败（已忽略）: $error');
      } finally {
        _cancelTokens.remove(registryKey);
        _partPaths.remove(registryKey);
      }
    }
  }

  /// 按真实编码纠正扩展名（公开封装，供旧下载修复复用）。
  ///
  /// 与 [_correctExtension] 同一条路径：识别不出格式、扩展名已经正确、
  /// rename 失败（被占用/权限）时都原样返回；纠正后与另一首歌撞名（同歌
  /// 不同音质并存）走 [resolveNonCollidingPath] 的防覆盖决策，绝不覆盖。
  Future<String> correctExtension(String path) => _correctExtension(path);

  /// 按真实编码纠正扩展名，返回（可能已改名的）路径。
  ///
  /// 识别不出格式就原样返回，绝不为了「看起来整齐」删文件。
  Future<String> _correctExtension(String path) async {
    try {
      final format = await inspectAudioFile(path);
      final extension = switch (format.format) {
        AudioFileFormat.mp3 => '.mp3',
        AudioFileFormat.flac => '.flac',
        AudioFileFormat.unsupported => null,
      };
      if (extension == null || path.toLowerCase().endsWith(extension)) {
        return path;
      }
      final dot = path.lastIndexOf('.');
      // 最后一个点落在目录名里 = 文件名本身没有扩展名（用户手动改名等）：
      // 不猜。否则会拼出「My.mp3/歌曲」这种把文件搬进别的目录的怪路径。
      if (dot <= path.lastIndexOf(RegExp(r'[/\\]'))) return path;
      final corrected = '${path.substring(0, dot)}$extension';
      // 纠正后可能与另一首歌撞名（同歌不同音质并存）：走同一套防覆盖决策。
      final target = File(corrected).existsSync()
          ? resolveNonCollidingPath(corrected, path)
          : corrected;
      await File(path).rename(target);
      debugPrint(
        '[DownloadService] 扩展名按真实编码纠正: '
        '${File(path).uri.pathSegments.last} -> ${File(target).uri.pathSegments.last}',
      );
      return target;
    } catch (error) {
      debugPrint('[DownloadService] 扩展名纠正失败（保留原路径）: $error');
      return path;
    }
  }

  /// 为刚落盘的下载写标签与歌词（用户主动下载才调用）。
  ///
  /// 与上游的差别见 [DownloadMetadataWriter] 顶部：不联网取封面、
  /// 不引入 `audio_metadata_reader` 回读旧标签。
  Future<DownloadMetadataResult> writeDownloadMetadata({
    required String filePath,
    required Song song,
    String? lyricsText,
    bool saveLyricsFile = false,
  }) async {
    Uint8List? coverBytes;
    final coverUrl = song.coverUrl;
    if (coverUrl != null && coverUrl.isNotEmpty) {
      coverBytes = await _cachedCoverBytes(coverUrl);
    }
    return DownloadMetadataWriter.write(
      filePath: filePath,
      song: song,
      lyricsText: lyricsText,
      saveLyricsFile: saveLyricsFile,
      coverBytes: coverBytes,
    );
  }

  /// 触发一次系统媒体库扫描（Android 才有效，其他平台内部 no-op）。
  ///
  /// 必须在**标签写完之后**再扫：MediaStore 在扫描当刻就把音频的
  /// 艺人/专辑/封面快照进索引，先扫后写标签的话，系统音乐库、车机蓝牙
  /// 列表会一直显示「未知艺人」直到文件被再次扫描。
  Future<void> scanForMediaLibrary(String filePath) =>
      AndroidStorageAccess.scanFile(filePath);

  /// 从封面磁盘缓存读取某 URL 的封面原始字节；未命中 / 读取失败返回 null。
  ///
  /// 封面禁止 http 二次下载：多一次联网会拖慢下载收尾（弱网下最长 4s），
  /// 且下载链路本就可能是离线/受限网络。缓存未命中时跳过 APIC 帧即可，
  /// 文本标签照常写入。命中率取决于该封面在下载前是否被界面加载过。
  Future<Uint8List?> _cachedCoverBytes(String url) async {
    try {
      final file = await ImageDiskCache.instance.lookup(url);
      if (file == null) return null;
      final bytes = await file.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  /// 目标已存在且与 .part 音频内容长度不一致时，返回带序号的备选路径。
  ///
  /// 下载完成落盘与历史目录搬移（DownloadController.reconcileDownloads）
  /// 共用的同名冲突决策：目标不存在或**音频字节数**相同（几乎必为同一
  /// 内容）→ 原路径；音频字节数不同（"同名不同歌"）→ "(n)" 备选名，绝不
  /// 静默覆盖。
  ///
  /// 注意比较的是剥掉 ID3v2 标签后的长度而不是文件总大小：本 fork 下载
  /// 完成后会给 mp3 写标签，重下同一首歌时目标文件比新的纯音频 `.part`
  /// 多出一段标签；按总大小比较会把它误判成"同名不同歌"而多存一份
  /// `(2).mp3`，用户看到重复文件。
  String resolveNonCollidingPath(String targetPath, String partPath) {
    final partFile = File(partPath);
    if (!partFile.existsSync()) return targetPath;
    final target = File(targetPath);
    if (!target.existsSync() ||
        _audioContentLength(target) == _audioContentLength(partFile)) {
      return targetPath;
    }
    final dot = targetPath.lastIndexOf('.');
    final stem = dot > 0 ? targetPath.substring(0, dot) : targetPath;
    final ext = dot > 0 ? targetPath.substring(dot) : '';
    var index = 2;
    while (File('$stem ($index)$ext').existsSync()) {
      index++;
    }
    return '$stem ($index)$ext';
  }

  /// 文件的有效音频字节数：总大小减去文件头的元数据块。
  ///
  /// [resolveNonCollidingPath] 用它判断「同名是不是同一首歌」：同歌重下时
  /// 目标文件已经带过标签，直接比总大小会多出标签字节，被误判成
  /// 「同名不同歌」而多存一份 `(2).mp3`。
  ///
  /// 两种容器都要剥：
  /// - MP3/部分 FLAC 可能带 ID3v2 前缀（[Id3TagWriter.existingTagLengthSync]）；
  /// - 真正的 FLAC 在 `fLaC` 之后是元数据块链（STREAMINFO/Vorbis comment/
  ///   PICTURE…），写完标签后这段会变长，同样要跳过。
  static int _audioContentLength(File file) {
    final total = file.lengthSync();
    final id3 = Id3TagWriter.existingTagLengthSync(file);
    return total - id3 - _flacMetadataLength(file, id3);
  }

  /// `fLaC` 标记之后、音频帧之前的元数据块总长度（含块头）；非 FLAC 返回 0。
  static int _flacMetadataLength(File file, int start) {
    RandomAccessFile? reader;
    try {
      reader = file.openSync();
      final length = reader.lengthSync();
      if (start + 4 > length) return 0;
      reader.setPositionSync(start);
      if (!const [0x66, 0x4c, 0x61, 0x43]
          .every((byte) => reader!.readByteSync() == byte)) {
        return 0;
      }
      var consumed = 4;
      var last = false;
      var guard = 0;
      while (!last && guard++ < 1024) {
        if (start + consumed + 4 > length) return 0;
        final header = <int>[
          reader.readByteSync(),
          reader.readByteSync(),
          reader.readByteSync(),
          reader.readByteSync(),
        ];
        last = header[0] & 0x80 != 0;
        final blockLength = (header[1] << 16) | (header[2] << 8) | header[3];
        consumed += 4 + blockLength;
      }
      return consumed <= length ? consumed : 0;
    } catch (_) {
      // 读失败时退回「不剥元数据」：宁可多存一份，也不要误判成同一首覆盖。
      return 0;
    } finally {
      try {
        reader?.closeSync();
      } catch (_) {}
    }
  }

  /// 断点续传决策（纯函数，供单测）：已有 .part 且服务器确认 Range
  /// （HTTP 206）才续传追加；服务器忽略 Range 返回 200 全量时必须整体
  /// 重写——dio.download 的默认 FileMode.write 是"打开即截断"，与
  /// Range 头组合会把 .part 截断后只写进后半段字节，rename 出损坏文件
  /// （文件存在、能过存在性校验，解码必错）。返回值为实际续传偏移。
  @visibleForTesting
  static int resolveResumeOffset({
    required int existingPartLength,
    required int statusCode,
  }) {
    if (existingPartLength <= 0) return 0;
    return statusCode == HttpStatus.partialContent ? existingPartLength : 0;
  }

  /// 强 ETag 语法（RFC 9110）：双引号包裹的 opaque-tag。弱 ETag
  /// （`W/"..."`）或缺失不接受——只有强校验值才能证明 206 追加的是同一
  /// 版本字节（上游 `7ec968a2`）。
  static final RegExp _strongEtag = RegExp(r'^"[!#-~]*"$');

  /// 续传资源指纹：来源 / hash / 请求音质 / 请求 URL 的 sha256。
  ///
  /// 与 sidecar 中的强 ETag 一起证明「这份 .part 属于哪个资源」：换歌、
  /// 换音质、换签名 URL 都视为不同资源，不续传。
  @visibleForTesting
  static String resumeResourceFingerprint({
    required String source,
    required String hash,
    required String quality,
    required String url,
  }) {
    final identity = jsonEncode([source, hash, quality, url]);
    return sha256.convert(utf8.encode(identity)).toString();
  }

  /// 续传版本标识 sidecar 路径：与 `.part` 同级，`<partPath>.etag`。
  static String _resumeValidatorPath(String partPath) => '$partPath.etag';

  static Future<void> _deleteIfExists(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException catch (error) {
      debugPrint('[DownloadService] 清理临时文件失败（已忽略）: $error');
    }
  }

  /// 流式下载到 .part，支持正确的断点续传（见 [resolveResumeOffset]）。
  ///
  /// 防音源换版串拼（上游 `7ec968a2`）：`.part` 旁放 `$partPath.etag`
  /// sidecar，两行内容 = 资源指纹 + 强 ETag。
  /// - 只有 part 与 sidecar 同时存在、指纹匹配、强 ETag 合法才续传，
  ///   请求头同时带 `Range` 与 `If-Range`；旧 `.part` 无 sidecar 时从头
  ///   重下（不报错、不删用户成品）；
  /// - 某些 CDN 忽略 If-Range 仍回 206：响应 ETag 与记录不符则取消流、
  ///   offset 归零重下；
  /// - `offset == 0` 时先截断旧 part（FileMode.write），再写 sidecar；
  ///   响应无强 ETag 则删掉旧 sidecar（下次不可续传）；
  /// - 取消时删 part 与 sidecar。
  @visibleForTesting
  static Future<void> downloadWithResume({
    required Dio dio,
    required String url,
    required String partPath,
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
    String? resourceFingerprint,
  }) async {
    final partFile = File(partPath);
    final validator = File(_resumeValidatorPath(partPath));
    final resource = resourceFingerprint ??
        resumeResourceFingerprint(
          source: '',
          hash: '',
          quality: '',
          url: url,
        );
    final existingLength =
        partFile.existsSync() ? await partFile.length() : 0;

    var offset = 0;
    String? tag;
    if (existingLength > 0 &&
        validator.existsSync() &&
        await validator.length() <= 4096) {
      try {
        final lines = await validator.readAsLines();
        if (lines.length == 2 &&
            lines.first == resource &&
            _strongEtag.hasMatch(lines.last)) {
          tag = lines.last;
          offset = existingLength;
        }
      } on FileSystemException {
        // 旧断点或损坏的版本标识不能证明资源一致，从头请求。
      }
    }

    Future<Response<ResponseBody>> request() => dio.get<ResponseBody>(
          url,
          options: Options(
            responseType: ResponseType.stream,
            // 酷狗 CDN 校验 UA（与播放代理注入的一致），缺失会 403。
            headers: <String, dynamic>{
              HttpHeaders.userAgentHeader: AppConfig.kugouUserAgent,
              if (offset > 0) HttpHeaders.rangeHeader: 'bytes=$offset-',
              if (offset > 0) HttpHeaders.ifRangeHeader: tag!,
            },
          ),
          cancelToken: cancelToken,
        );

    try {
      Response<ResponseBody> response;
      try {
        response = await request();
      } on DioException catch (error) {
        // 416 Range Not Satisfiable：.part 比远端资源还长（脏数据），
        // 删掉整包重下，否则该任务永久失败（只重试一次）。
        if (offset == 0 ||
            error.response?.statusCode !=
                HttpStatus.requestedRangeNotSatisfiable) {
          rethrow;
        }
        offset = 0;
        tag = null;
        await _deleteIfExists(partFile);
        await _deleteIfExists(validator);
        response = await request();
      }
      var body = response.data;
      if (body == null) {
        throw StateError('下载响应为空');
      }
      // 某些 CDN 忽略 If-Range 仍返回 206：未确认版本时不能把新版本字节
      // 追加到旧版本 .part 后面，取消流、清掉版本标识后从头重下。
      if (offset > 0 &&
          response.statusCode == HttpStatus.partialContent &&
          response.headers.value(HttpHeaders.etagHeader) != tag) {
        await body.stream.listen(null).cancel();
        offset = 0;
        tag = null;
        response = await request();
        body = response.data;
        if (body == null) {
          throw StateError('下载响应为空');
        }
      }
      // 错误页拒绝（内容类型的维度）：HTML/JSON 错误页即使 HTTP 200 也不
      // 写盘。大小写与参数（`text/html; charset=utf-8`）都按媒体类型前缀识别。
      final contentType = response.headers
              .value(HttpHeaders.contentTypeHeader)
              ?.trim()
              .toLowerCase() ??
          '';
      if (contentType.startsWith('text/html') ||
          contentType.startsWith('application/json')) {
        await body.stream.listen(null).cancel();
        // 与落盘前内容校验同口径：清掉旧 .part/.etag，避免下次续传拿
        // 过期断点去拼新内容。
        await _deleteIfExists(partFile);
        await _deleteIfExists(validator);
        throw const FormatException('服务器返回错误页面');
      }
      // 服务器忽略 Range 返回 200 时整包重写（resolveResumeOffset 返回 0）。
      offset = resolveResumeOffset(
        existingPartLength: offset,
        statusCode: response.statusCode ?? 0,
      );
      // 200（服务器忽略 Range）时整包重写；206 时在已有 .part 之后追加。
      final sink = partFile.openSync(
        mode: offset > 0 ? FileMode.append : FileMode.write,
      );
      var received = 0;
      // 206 的 contentLength 是"本次剩余字节数"，+offset 还原整包大小。
      final contentTotal = body.contentLength;
      // 期望总长：已知时用于截断校验。未知（-1）则跳过校验，保持旧行为。
      final expectedTotal = contentTotal >= 0 ? offset + contentTotal : null;
      var cancelled = false;
      try {
        if (offset == 0) {
          // 先截断旧 part（openSync FileMode.write 已截断）再写 sidecar：
          // 进程中断也不会把旧内容当成新版本。仅接受强 ETag。
          final next = response.headers.value(HttpHeaders.etagHeader);
          if (next != null && _strongEtag.hasMatch(next)) {
            // 先删旧 sidecar 再写新的：写失败/中断时没有 sidecar 只会
            // 退化到整包重下，不会拿旧版本标识去续新版本 part。
            await _deleteIfExists(validator);
            await validator.writeAsString('$resource\n$next', flush: true);
          } else {
            await _deleteIfExists(validator);
          }
        }
        await for (final chunk in body.stream) {
          if (cancelToken != null && cancelToken.isCancelled) {
            throw cancelToken.cancelError ??
                DioException.requestCancelled(
                  requestOptions: response.requestOptions,
                  reason: '下载已取消',
                );
          }
          sink.writeFromSync(chunk);
          received += chunk.length;
          onProgress?.call(
            offset + received,
            contentTotal >= 0 ? offset + contentTotal : 0,
          );
        }
        await sink.flush();
      } catch (_) {
        cancelled = cancelToken?.isCancelled ?? false;
        rethrow;
      } finally {
        await sink.close();
        if (cancelled) {
          await _deleteIfExists(partFile);
          await _deleteIfExists(validator);
        }
      }
      if (received == 0 && offset == 0) {
        throw StateError('下载内容为空');
      }
      // 截断校验：流“干净结束”但字节不足时不 rename，保留 .part 供续传。
      // 弱网/代理提前 FIN 即落在此分支，避免残缺文件被当完整落盘。
      if (expectedTotal != null && offset + received != expectedTotal) {
        throw StateError(
          '下载不完整：已收 ${offset + received}，期望 $expectedTotal，'
          '保留半成品供续传',
        );
      }
    } catch (_) {
      // 取消时清理 part 与 sidecar（覆盖请求阶段/建连阶段被取消）。
      if (cancelToken != null && cancelToken.isCancelled) {
        await _deleteIfExists(partFile);
        await _deleteIfExists(validator);
      }
      rethrow;
    }
  }

  /// 指定 kind 的在途/排队任务 key 快照（平键，与调用方索引键同构；
  /// 清理时保留对应索引条目，任务结束会自己写回）。
  Set<String> inFlightKeysFor(DownloadTaskKind kind) => _tasksByKey.keys
      .where((k) => k.startsWith('${kind.name}:'))
      .map((k) => k.substring(kind.name.length + 1))
      .toSet();

  /// 取消下载/缓存任务。
  Future<void> cancel(
    String cacheKey, {
    DownloadTaskKind kind = DownloadTaskKind.download,
  }) async {
    final token = _cancelTokens[_registryKey(kind, cacheKey)];
    if (token != null && !token.isCancelled) {
      token.cancel();
    }
  }

  /// 删除文件（若存在），连同同名的 `.lrc` 边文件。
  ///
  /// 边文件只在「内嵌失败」或用户勾选「同时保存 LRC」时产生；删歌时留下
  /// 孤立的 `.lrc` 会让下次下载同名歌读到上一首的歌词（同名不同歌场景）。
  Future<void> deleteFile(String path) async {
    final file = File(path);
    if (file.existsSync()) {
      await file.delete();
    }
    try {
      final sidecar = File(DownloadMetadataWriter.lyricsFilePath(path));
      if (await sidecar.exists()) await sidecar.delete();
    } catch (error) {
      debugPrint('[DownloadService] 删除 LRC 边文件失败（已忽略）: $error');
    }
  }

  /// 获取文件大小（字节），不存在返回 0。
  Future<int> fileSize(String path) async {
    final file = File(path);
    if (file.existsSync()) {
      return await file.length();
    }
    return 0;
  }

  /// 获取下载目录的总大小（字节）。
  Future<int> getDownloadDirSize() async {
    final dir = await downloadDir();
    return _dirSizeOffMainIsolate(dir);
  }

  /// 获取播放缓存目录的总大小（字节）。
  Future<int> getPlayCacheDirSize() async {
    final dir = await playCacheDir();
    return _dirSizeOffMainIsolate(dir);
  }

  /// 目录树可能包含数千文件（整库下载）、被占用的文件（Windows 锁定/
  /// 删除中的文件 stat 会抛异常）或路径超长：
  /// - 遍历放到独立 isolate 执行，避免冻结 UI（打开缓存管理弹窗即触发）；
  /// - 单个条目失败跳过，而不是让整趟统计归零（归零会静默禁用"清理"按钮）。
  /// 目录路径本身先在主 isolate 解析（path_provider 是平台通道，不能跨
  /// isolate 调用），只把可发送的 String 带进 isolate。
  static Future<int> _dirSizeOffMainIsolate(Directory dir) async {
    if (!dir.existsSync()) return 0;
    final path = dir.path;
    return Isolate.run(() {
      var total = 0;
      final List<FileSystemEntity> entries;
      try {
        entries = Directory(
          path,
        ).listSync(recursive: true, followLinks: false);
      } catch (_) {
        return total;
      }
      for (final entity in entries) {
        if (entity is! File) continue;
        try {
          total += entity.lengthSync();
        } catch (_) {
          // 单文件 stat 失败（占用/竞态删除/权限）：跳过继续统计。
        }
      }
      return total;
    });
  }

  /// 清空整个播放缓存目录。
  ///
  /// [excludePaths] 中的文件跳过（在播文件）；`.part` 半成品默认跳过——
  /// 在途任务结束会自己 rename，删了必失败；超过 24h 的孤儿 part（崩溃
  /// 残留）才顺手回收，避免无限堆积。`.part.etag` 续传版本 sidecar 跟随
  /// 对应 part：在途/新鲜 part 的 sidecar 保留，part 缺失或过期时一并删。
  Future<void> clearPlayCacheDir({Set<String> excludePaths = const {}}) async {
    final dir = await playCacheDir();
    if (!dir.existsSync()) return;
    final inFlightParts = Set.of(_partPaths.values);
    bool isFreshPart(File part) {
      try {
        final stat = part.statSync();
        return DateTime.now().difference(stat.modified) <
            const Duration(hours: 24);
      } catch (_) {
        return true;
      }
    }

    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final path = entity.path;
      if (excludePaths.any((excluded) => isSamePath(excluded, path))) continue;
      if (path.endsWith('.part.etag')) {
        final partPath = path.substring(0, path.length - '.etag'.length);
        if (inFlightParts.contains(partPath)) continue;
        final part = File(partPath);
        // part 仍在且未过期 → part 不会被清，sidecar 也要留着供续传。
        if (part.existsSync() && isFreshPart(part)) continue;
        try {
          await entity.delete();
        } catch (_) {}
        continue;
      }
      if (path.endsWith('.part')) {
        if (inFlightParts.contains(path)) continue;
        try {
          final stat = await entity.stat();
          if (DateTime.now().difference(stat.modified) <
              const Duration(hours: 24)) {
            continue;
          }
        } catch (_) {
          continue;
        }
      }
      try {
        await entity.delete();
      } catch (_) {}
      if (path.endsWith('.part')) {
        // 删 part 时一并删 sidecar，避免留下孤儿 `.etag`。
        try {
          final validator = File(_resumeValidatorPath(path));
          if (validator.existsSync()) await validator.delete();
        } catch (_) {}
      }
    }
  }

  /// LRU 清理播放缓存至 [maxBytes]（默认 [AppConfig.playCacheMaxBytes]）以下。
  ///
  /// [entries] 为当前缓存索引（按 cachedAt 升序排列）。
  /// [excludePaths] 中的文件跳过清理（如正在播放的文件）。
  Future<void> prunePlayCache(
    List<({String cacheKey, String filePath, DateTime cachedAt})> entries, {
    int? maxBytes,
    Set<String> excludePaths = const {},
  }) async {
    int totalSize = 0;
    final fileSizes = <String, int>{};
    for (final entry in entries) {
      final size = await fileSize(entry.filePath);
      fileSizes[entry.filePath] = size;
      totalSize += size;
    }

    final limit = maxBytes ?? AppConfig.playCacheMaxBytes;
    if (limit < 0) return; // 小于 0 代表无限制
    if (totalSize <= limit) return;

    // 按 cachedAt 升序删除最旧条目
    final sorted = List.of(entries)
      ..sort((a, b) => a.cachedAt.compareTo(b.cachedAt));

    for (final entry in sorted) {
      if (totalSize <= limit) break;
      if (excludePaths.any((excluded) => isSamePath(excluded, entry.filePath))) {
        continue;
      }
      final size = fileSizes[entry.filePath] ?? 0;
      await deleteFile(entry.filePath);
      totalSize -= size;
    }
  }

  /// 关闭 Dio（应用退出时调用）。
  void dispose() {
    _dio.close();
  }
}
