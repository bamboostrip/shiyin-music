import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_models.dart';
import 'music_api.dart';

/// 云端播放记录同步服务：
/// - 持有并持久化「同步播放记录」开关（默认关闭）；
/// - 在播放器起播/暂停/完成/切歌/退出时，按会话上报 CSCC 真实播放事件
///   （`start` / `end`），同一会话 start / end 各只报一次；
/// - 所有上报都 fire-and-forget：失败仅日志、不重试、不影响播放流程。
class PlaybackReportService extends ChangeNotifier {
  PlaybackReportService({
    MusicApi? api,
    FutureOr<bool> Function()? isLoggedIn,
    DateTime Function()? clock,
  }) : _api = api,
       _isLoggedInOverride = isLoggedIn,
       _clock = clock ?? DateTime.now;

  /// 生产共享实例：设置页开关与播放器上报读同一份状态。
  static final PlaybackReportService instance = PlaybackReportService();

  /// 「同步播放记录」开关持久化键（默认 false）。
  static const String syncSettingKey = 'shiyin_cloud_history_sync_enabled';

  /// CSCC `end` 事件默认 state。
  static const String defaultEndState = '完整播放';

  /// AuthController 持久化登录凭据的键（与 LoginSession.isValid 同口径：
  /// token 或 sessionId 任一非空即视为已登录）；开关开启时据此判断登录态。
  static const String _sessionTokenKey = 'shiyin_token';
  static const String _sessionIdKey = 'shiyin_session_id';

  MusicApi? _api;
  final FutureOr<bool> Function()? _isLoggedInOverride;
  final DateTime Function() _clock;

  bool _enabled = false;
  int _settingRevision = 0;
  _ListenSession? _active;
  Future<void> _tail = Future<void>.value();
  final Set<Future<void>> _inFlight = <Future<void>>{};

  /// 当前开关状态（默认 false）。
  bool get enabled => _enabled;

  /// 当前正在上报的播放会话（无会话时为 null）。
  String? get activeMixSongId => _active?.mixSongId;

  /// 绑定上报所用 API（PlayerController 创建时调用）。
  void attachApi(MusicApi api) {
    _api = api;
  }

  /// 从 SharedPreferences 读取开关状态。读取期间若已显式切换过开关，
  /// 以较新的显式操作为准，避免启动恢复把用户刚拨动的开关覆盖回去。
  Future<void> loadEnabled() async {
    final revision = _settingRevision;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (revision != _settingRevision) return;
      final stored = prefs.getBool(syncSettingKey) ?? false;
      if (_enabled != stored) {
        _enabled = stored;
        if (!stored) _active = null;
        notifyListeners();
      }
    } catch (error) {
      _log('读取同步播放记录开关失败: $error');
    }
  }

  /// 切换并持久化「同步播放记录」开关。
  Future<void> setEnabled(bool value) async {
    _settingRevision++;
    final changed = _enabled != value;
    _enabled = value;
    if (!value) _active = null;
    if (changed) notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(syncSettingKey, value);
    } catch (error) {
      _log('保存同步播放记录开关失败: $error');
    }
  }

  /// 从歌曲解析 CSCC / 播放历史上报需要的 mixSongId。
  /// 仅酷狗在线歌曲可上报；优先 albumAudioId（mixsongid），回退 song.id。
  static String? mixSongIdOf(Song song) {
    if (song.source != SongSource.kugou || song.isCloudDrive) return null;
    for (final raw in <String?>[song.albumAudioId, song.id]) {
      final text = raw?.trim();
      if (text == null || text.isEmpty) continue;
      final id = int.tryParse(text);
      if (id != null && id > 0) return '$id';
    }
    return null;
  }

  /// 起播成功时调用：必要时先结束上一首歌的会话，再上报新会话的 `start`。
  /// 同一首歌的重复调用（引擎状态与起播成功钩子双触发）只记一次 start。
  Future<void> onPlaybackStarted(Song song) {
    if (!_enabled) {
      _active = null;
      return Future<void>.value();
    }
    final at = _clock();
    return _enqueue(() async {
      if (!_enabled) {
        _active = null;
        return;
      }
      if (!await _isLoggedIn()) {
        _active = null;
        return;
      }
      final mixSongId = mixSongIdOf(song);
      final current = _active;
      if (current != null) {
        if (mixSongId != null && current.mixSongId == mixSongId) {
          // 同一播放会话重复上报：start 只报一次。
          return;
        }
        // 切歌：先 end 旧歌（累计时长取切歌时刻），再 start 新歌。
        _finishActive(at: at, state: defaultEndState, reason: 'switch');
      }
      if (mixSongId == null) return;
      _active = _ListenSession(mixSongId: mixSongId, startedAt: at);
      _dispatchStart(mixSongId);
    });
  }

  /// 暂停 / 播完 / 停止 / 退出时调用：结束当前会话并上报 `end`。
  /// end 只报一次，累计时长非负，state 缺省为「完整播放」。
  Future<void> onPlaybackEnded({String state = defaultEndState}) {
    if (!_enabled) {
      _active = null;
      return Future<void>.value();
    }
    final at = _clock();
    return _enqueue(() async {
      if (!_enabled) {
        _active = null;
        return;
      }
      if (!await _isLoggedIn()) {
        _active = null;
        return;
      }
      _finishActive(at: at, state: state, reason: 'end');
    });
  }

  /// 等待已入队与在途的上报请求全部完成（仅测试/调试使用；不抛异常）。
  Future<void> waitForPendingReports() async {
    await _tail;
    while (_inFlight.isNotEmpty) {
      await Future.wait(_inFlight.toList());
    }
    await _tail;
  }

  Future<void> _enqueue(Future<void> Function() task) {
    final next = _tail.then((_) => task()).catchError((Object error) {
      _log('上报队列任务异常（忽略）: $error');
    });
    _tail = next;
    return next;
  }

  void _finishActive({
    required DateTime at,
    required String state,
    required String reason,
  }) {
    final active = _active;
    if (active == null) return;
    _active = null;
    final elapsedMs = at.difference(active.startedAt).inMilliseconds;
    final durationMs = elapsedMs < 0 ? 0 : elapsedMs;
    _dispatchEnd(active.mixSongId, durationMs, state, reason);
  }

  void _dispatchStart(String mixSongId) {
    final api = _api;
    if (api == null) return;
    _track(() async {
      try {
        final result = await api.reportListenEvent(
          event: 'start',
          mixSongId: mixSongId,
        );
        if (!result.accepted) {
          _log(
            'CSCC start 未被接受（不重试）: mixSongId=$mixSongId '
            'stage=${result.stage} status=${result.status} '
            'errorCode=${result.errorCode} message=${result.message}',
          );
        }
      } catch (error) {
        _log('CSCC start 上报失败（忽略）: mixSongId=$mixSongId $error');
      }
    }());
  }

  void _dispatchEnd(
    String mixSongId,
    int durationMs,
    String state,
    String reason,
  ) {
    final api = _api;
    if (api == null) return;
    final safeDurationMs = durationMs < 0 ? 0 : durationMs;
    final trimmedState = state.trim();
    final safeState = trimmedState.isEmpty ? defaultEndState : trimmedState;
    _track(() async {
      try {
        final result = await api.reportListenEvent(
          event: 'end',
          mixSongId: mixSongId,
          durationMs: safeDurationMs,
          state: safeState,
        );
        if (!result.accepted) {
          _log(
            'CSCC end 未被接受（不重试）: mixSongId=$mixSongId '
            'reason=$reason durationMs=$safeDurationMs state=$safeState '
            'stage=${result.stage} status=${result.status} '
            'errorCode=${result.errorCode} message=${result.message}',
          );
        }
      } catch (error) {
        _log(
          'CSCC end 上报失败（忽略）: mixSongId=$mixSongId '
          'durationMs=$safeDurationMs $error',
        );
      }
    }());
  }

  void _track(Future<void> task) {
    late final Future<void> wrapped;
    wrapped = task.whenComplete(() {
      _inFlight.remove(wrapped);
    });
    _inFlight.add(wrapped);
    unawaited(wrapped);
  }

  Future<bool> _isLoggedIn() async {
    try {
      final override = _isLoggedInOverride;
      if (override != null) return await override();
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString(_sessionTokenKey);
      if (token != null && token.trim().isNotEmpty) return true;
      final sessionId = prefs.getString(_sessionIdKey);
      return sessionId != null && sessionId.trim().isNotEmpty;
    } catch (error) {
      _log('读取登录态失败（按未登录忽略上报）: $error');
      return false;
    }
  }

  void _log(String message) {
    debugPrint('[时音][report] $message');
  }
}

class _ListenSession {
  _ListenSession({required this.mixSongId, required this.startedAt});

  final String mixSongId;
  final DateTime startedAt;
}
