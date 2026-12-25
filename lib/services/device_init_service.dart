import 'package:flutter/foundation.dart';

import 'music_api.dart';

/// 设备初始化服务：包装 [MusicApi.registerDev]（GET /register/dev）。
///
/// 触发语义：
/// - 每个「账号 / 匿名」在一次应用会话内最多触发一次（按 userId 去重，未登录
///   归入匿名桶）；同一身份重复触发（登录通知、后台刷新、切回原账号）直接
///   复用首次结果，不会重复发请求。
/// - 永不向上抛异常：业务失败（返回 false）或网络/解析异常只记日志，绝不阻塞
///   登录或启动。
/// - 返回的 Future 仅供测试等待/观察；业务路径一律不 await。
///
/// 注意：Rust 引擎登出会把会话里的 dfid 重置为 "-"，因此登出清理会话时会调用
/// [forget] 释放去重占位，保证同一账号重新登录后能再次完成设备注册。
class DeviceInitService {
  DeviceInitService(
    MusicApi api, {
    Future<bool> Function()? registerDev,
    void Function(String message)? log,
  }) : _api = api,
       _registerDevOverride = registerDev,
       _log = log ?? debugPrint;

  /// 未登录身份在去重表里的 key。
  static const String anonymousKey = '<anonymous>';

  final MusicApi _api;
  final Future<bool> Function()? _registerDevOverride;
  final void Function(String message) _log;

  /// 已触发/在途的身份 → 结果 Future。同步占位保证并发重复触发也只发一次。
  final Map<String, Future<bool>> _attempts = <String, Future<bool>>{};

  /// 归一化身份 key：空 userId 归到匿名桶，其余按账号去重。
  static String keyFor(String? userId) {
    final uid = userId?.trim() ?? '';
    return uid.isEmpty ? anonymousKey : uid;
  }

  /// 是否已为该身份触发过设备初始化（含在途/失败）。
  bool hasAttempted(String? userId) => _attempts.containsKey(keyFor(userId));

  /// 释放某个身份的去重占位（登出/清理会话时用：引擎会清空 dfid）。
  void forget(String? userId) {
    _attempts.remove(keyFor(userId));
  }

  /// 确保设备初始化已触发；重复调用返回同一 Future，不会重复请求。
  ///
  /// [userId] 为当前登录账号（未登录传 null/空串）。返回 true 表示该次（首次）
  /// 注册成功；false 表示返回 false/抛异常（调用方无需处理，失败不影响流程）。
  Future<bool> ensureInitialized(String? userId) {
    final key = keyFor(userId);
    final existing = _attempts[key];
    if (existing != null) return existing;
    final attempt = _run(key);
    _attempts[key] = attempt;
    return attempt;
  }

  Future<bool> _run(String key) async {
    try {
      final ok = await (_registerDevOverride?.call() ?? _api.registerDev());
      if (ok) {
        _log('[DeviceInit] 设备初始化完成（$key）');
      } else {
        _log('[DeviceInit] 设备初始化未成功，返回 false（$key），忽略不阻塞');
      }
      return ok;
    } catch (error) {
      _log('[DeviceInit] 设备初始化异常（$key），忽略不阻塞: $error');
      return false;
    }
  }
}
