import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/model_parsing.dart';
import '../models/user_activity.dart';
import 'music_api.dart';

/// 服务器时间校准服务。
///
/// 通过 `POST /server/now` 获取服务器时间，计算并缓存与本机时间的偏移；
/// [now] 返回校准后的当前时间。失败时静默回退本机时间（偏移保持上一次的
/// 有效值或 0），并按 [retryInterval] 退避，避免频繁重试。
///
/// 页面可在首次加载时懒触发 [ensureSynced]；不依赖 App 启动钩子。
class ServerClock {
  ServerClock({
    MusicApi? api,
    DateTime Function()? localNow,
    this.refreshInterval = const Duration(minutes: 10),
    this.retryInterval = const Duration(minutes: 1),
  }) : _api = api,
       _localNow = localNow ?? DateTime.now;

  /// 全局默认实例；测试可替换为注入固定时钟的实例。
  static ServerClock instance = ServerClock();

  final MusicApi? _api;
  final DateTime Function() _localNow;

  /// 校准成功后的有效时长：期间 [ensureSynced] 不再发请求。
  final Duration refreshInterval;

  /// 校准失败后的退避时长：期间不重复请求。
  final Duration retryInterval;

  Duration _offset = Duration.zero;
  DateTime? _lastSuccessLocal;
  DateTime? _lastFailureLocal;
  Future<void>? _inFlight;

  /// 当前缓存的「服务器时间 - 本机时间」偏移。
  Duration get offset => _offset;

  /// 是否已成功校准过至少一次。
  bool get hasSynced => _lastSuccessLocal != null;

  /// 当前时间（本机时间 + 已校准偏移）；未校准时即本机时间。
  DateTime now() => _localNow().add(_offset);

  bool _isFresh(DateTime localNow) {
    final last = _lastSuccessLocal;
    if (last == null) return false;
    final elapsed = localNow.difference(last);
    return !elapsed.isNegative && elapsed < refreshInterval;
  }

  bool _isBackoff(DateTime localNow) {
    final last = _lastFailureLocal;
    if (last == null) return false;
    final elapsed = localNow.difference(last);
    return !elapsed.isNegative && elapsed < retryInterval;
  }

  /// 懒触发校准：已新鲜 / 退避中 / 已有在途请求时直接复用，不会重复请求。
  Future<void> ensureSynced({MusicApi? api}) {
    return sync(api: api);
  }

  /// 触发一次校准（失败不抛出）；`force: true` 忽略新鲜期与退避。
  Future<void> sync({MusicApi? api, bool force = false}) {
    final effective = api ?? _api;
    if (effective == null) return Future<void>.value();
    final localNow = _localNow();
    if (!force && (_isFresh(localNow) || _isBackoff(localNow))) {
      return Future<void>.value();
    }
    final running = _inFlight;
    if (running != null) return running;

    late final Future<void> future;
    future = _syncInternal(effective).whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
    _inFlight = future;
    return future;
  }

  Future<void> _syncInternal(MusicApi api) async {
    final startLocal = _localNow();
    try {
      final raw = await api.serverNow();
      final endLocal = _localNow();
      final serverTime = parseServerTimeResponse(raw);
      if (serverTime == null) {
        _lastFailureLocal = endLocal;
        return;
      }
      // 用请求往返的中点对齐，降低网络延迟带来的系统性偏差。
      final latency = endLocal.difference(startLocal);
      final localMid = startLocal.add(latency ~/ 2);
      _offset = serverTime.difference(localMid);
      _lastSuccessLocal = endLocal;
      _lastFailureLocal = null;
    } catch (_) {
      // 失败静默回退本机时间，不向上抛异常。
      _lastFailureLocal = _localNow();
    }
  }

  /// 重置缓存（测试用）。
  @visibleForTesting
  void reset() {
    _offset = Duration.zero;
    _lastSuccessLocal = null;
    _lastFailureLocal = null;
    _inFlight = null;
  }
}

const List<String> _serverTimeKeys = <String>[
  'time',
  'now',
  'timestamp',
  'ts',
  'server_time',
  'serverTime',
  'now_time',
  'nowTime',
  'current_time',
  'currentTime',
  'server_now',
  'serverNow',
  'milliseconds',
  'millisecond',
  'seconds',
  'second',
];

DateTime? _parseServerTimeNode(Object? node, {required int depth}) {
  if (node == null || depth > 2) return null;
  if (node is num || node is String) {
    return parseFlexibleDateTime(node);
  }
  if (node is Map) {
    final map = asMap(node);
    for (final key in _serverTimeKeys) {
      final value = map[key];
      if (value == null || value is Map || value is List) continue;
      final parsed = parseFlexibleDateTime(value);
      if (parsed != null) return parsed;
    }
    for (final key in const ['data', 'result', 'info']) {
      final parsed = _parseServerTimeNode(map[key], depth: depth + 1);
      if (parsed != null) return parsed;
    }
  }
  return null;
}

/// 解析 `/server/now` 响应：支持毫秒/秒/微秒时间戳与日期字符串，
/// 字段兼容 `data`/`time`/`now`/`timestamp` 等；失败信封返回 null。
DateTime? parseServerTimeResponse(Map<String, dynamic> raw) {
  if (!isSuccessEnvelope(raw)) return null;
  final fromRoot = _parseServerTimeNode(raw, depth: 0);
  if (fromRoot != null) return fromRoot;
  return null;
}
