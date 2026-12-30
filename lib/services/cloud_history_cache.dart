import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../config/app_config.dart';
import 'cloud_history_replay.dart';

/// 云端播放记录的本地同步快照。
///
/// [cursor] 是下一次增量同步的断点（`bp`）；[replay] 保存重放后的工作集、
/// 墓碑时间与本地删除水位，恢复后可直接继续应用后续分页。
class CloudHistorySnapshot {
  const CloudHistorySnapshot({
    required this.cursor,
    required this.replay,
    this.complete = false,
  });

  static const int schemaVersion = 1;

  final String? cursor;
  final CloudHistoryReplay replay;

  /// 重放结果是否已覆盖到云端日志末尾（游标之后没有更多分页）。
  ///
  /// 为 false 表示列表只包含较早的部分记录（同步中途落盘或首屏预览），
  /// 页面据此提示“仍在加载完整历史”；旧缓存缺少该字段时按 false 处理。
  final bool complete;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': schemaVersion,
    'cursor': cursor,
    'complete': complete,
    'replay': replay.toJson(),
  };

  static CloudHistorySnapshot? fromJson(Object? raw) {
    if (raw is! Map) return null;
    try {
      final json = Map<String, dynamic>.from(raw);
      if (_intValue(json['version']) != schemaVersion) return null;
      final replay = CloudHistoryReplay.fromJson(json['replay']);
      if (replay == null) return null;
      final rawCursor = json['cursor'];
      final cursor = rawCursor is String && rawCursor.trim().isNotEmpty
          ? rawCursor.trim()
          : null;
      return CloudHistorySnapshot(
        cursor: cursor,
        replay: replay,
        complete: json['complete'] == true,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 云端播放记录缓存接口。
///
/// [save] 的入参是已序列化好的快照 JSON（调用方在调用时同步编码，避免后续
/// 重放状态继续变化影响写入内容）。实现应保证同一账号的写入按调用顺序落盘。
abstract class CloudHistoryCache {
  /// 生产共享实例：按账号落盘、写入串行化，多个页面实例共用同一份缓存。
  static final CloudHistoryCache shared = FileCloudHistoryCache();

  Future<CloudHistorySnapshot?> load(String accountKey);

  Future<void> save(String accountKey, Map<String, dynamic> payload);

  Future<void> clear(String accountKey);
}

/// 文件缓存：每个账号一个 JSON 文件，放在应用支持目录下。
///
/// 不放进 SharedPreferences：播放历史可能上千条，而桌面端 prefs 每次写入
/// 都会整文件重编码，放大卡顿。读取/解析失败一律按无缓存处理，由页面回落
/// 到一次全量分页同步，不让坏缓存阻塞页面。
class FileCloudHistoryCache implements CloudHistoryCache {
  FileCloudHistoryCache({
    Future<Directory> Function()? supportDirectoryProvider,
  }) : _supportDirectoryProvider =
           supportDirectoryProvider ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _supportDirectoryProvider;
  Future<Directory?>? _directoryFuture;
  final Map<String, Future<void>> _writeTails = <String, Future<void>>{};

  Future<Directory?> _directory() {
    return _directoryFuture ??= _resolveDirectory();
  }

  Future<Directory?> _resolveDirectory() async {
    try {
      final support = await _supportDirectoryProvider();
      final dir = Directory(
        '${support.path}${Platform.pathSeparator}'
        '${AppConfig.cloudHistoryCacheDirName}',
      );
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } catch (error) {
      // 例如测试环境没有 path_provider 平台实现：安静降级为无缓存。
      debugPrint('[时音][cloud-history-cache] 初始化缓存目录失败（本次跳过缓存）: $error');
      return null;
    }
  }

  static String _digest(String accountKey) =>
      sha1.convert(utf8.encode(accountKey)).toString();

  File _fileFor(Directory dir, String accountKey) => File(
    '${dir.path}${Platform.pathSeparator}history_${_digest(accountKey)}.json',
  );

  File _tempFileFor(Directory dir, String accountKey) => File(
    '${dir.path}${Platform.pathSeparator}history_${_digest(accountKey)}.json.tmp',
  );

  @override
  Future<CloudHistorySnapshot?> load(String accountKey) async {
    try {
      // 等待该账号在途写结束再读：写入虽是“临时文件 + rename”原子替换，但
      // 仍要避免读到替换前的旧快照或与 clear 交错。
      final pending = _writeTails[accountKey];
      if (pending != null) {
        await pending.catchError((Object _) {});
      }
      final dir = await _directory();
      if (dir == null) return null;
      final file = _fileFor(dir, accountKey);
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      final snapshot = CloudHistorySnapshot.fromJson(jsonDecode(raw));
      if (snapshot == null) {
        debugPrint('[时音][cloud-history-cache] 缓存内容无效，按无缓存处理');
        return null;
      }
      return snapshot;
    } catch (error) {
      debugPrint('[时音][cloud-history-cache] 读取缓存失败（按无缓存处理）: $error');
      return null;
    }
  }

  @override
  Future<void> save(String accountKey, Map<String, dynamic> payload) {
    // 同步编码冻结当前快照，再排进该账号的串行写链，避免旧写覆盖新写。
    final encoded = jsonEncode(payload);
    final previous = _writeTails[accountKey] ?? Future<void>.value();
    final next = previous
        .catchError((Object _) {})
        .then((_) async {
          final dir = await _directory();
          if (dir == null) return;
          final target = _fileFor(dir, accountKey);
          final temp = _tempFileFor(dir, accountKey);
          try {
            // 先写临时文件再 rename 原子替换：应用在写入中途被杀时，旧快照
            // 仍完整可读，不会留下半截 JSON。
            await temp.writeAsString(encoded, flush: true);
            await temp.rename(target.path);
          } catch (_) {
            try {
              if (await temp.exists()) await temp.delete();
            } catch (_) {
              // 清理临时文件失败不影响旧快照。
            }
            rethrow;
          }
        });
    final tail = next.catchError((Object _) {});
    _writeTails[accountKey] = tail;
    // 写链结束后移除表项，避免长期运行累积已完成账号。
    unawaited(
      tail.whenComplete(() {
        if (identical(_writeTails[accountKey], tail)) {
          _writeTails.remove(accountKey);
        }
      }),
    );
    return next;
  }

  @override
  Future<void> clear(String accountKey) {
    final previous = _writeTails[accountKey] ?? Future<void>.value();
    final next = previous
        .catchError((Object _) {})
        .then((_) async {
          final dir = await _directory();
          if (dir == null) return;
          final file = _fileFor(dir, accountKey);
          if (await file.exists()) await file.delete();
          final temp = _tempFileFor(dir, accountKey);
          if (await temp.exists()) await temp.delete();
        });
    final tail = next.catchError((Object _) {});
    _writeTails[accountKey] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_writeTails[accountKey], tail)) {
          _writeTails.remove(accountKey);
        }
      }),
    );
    return next;
  }
}

/// 内存缓存（测试用）：同样走 JSON 编解码，覆盖序列化/反序列化路径。
class MemoryCloudHistoryCache implements CloudHistoryCache {
  final Map<String, String> _entries = <String, String>{};

  int get length => _entries.length;

  @override
  Future<CloudHistorySnapshot?> load(String accountKey) async {
    final raw = _entries[accountKey];
    if (raw == null) return null;
    try {
      return CloudHistorySnapshot.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(String accountKey, Map<String, dynamic> payload) async {
    final encoded = jsonEncode(payload);
    if (_entries[accountKey] == encoded) return;
    _entries[accountKey] = encoded;
  }

  @override
  Future<void> clear(String accountKey) async {
    _entries.remove(accountKey);
  }
}

int? _intValue(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}
