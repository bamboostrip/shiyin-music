import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_models.dart';
import 'music_api.dart';

/// 云端播放记录同步服务：
/// - 持有并持久化「同步播放记录」开关（默认关闭）；
/// - 起播成功即把在线歌曲上报概念版云端播放历史（`/youth/playhistory/upload`，
///   `op=1`）：每次新起播（换歌、重新点播、单曲循环/曲末重播）只报一次，
///   同一轮起播内的暂停恢复、断网自动续播、切音质重载不重复记账；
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

  /// 「上传本机记录到云端」确认弹窗的「下次不再提示」持久化键（默认 false）。
  static const String uploadPromptDisabledKey =
      'shiyin_cloud_history_upload_prompt_disabled';

  /// CSCC `end` 事件默认 state。
  static const String defaultEndState = '完整播放';

  /// AuthController 持久化登录凭据的键（与 LoginSession.isValid 同口径：
  /// token 或 sessionId 任一非空即视为已登录）；开关开启时据此判断登录态。
  static const String _sessionTokenKey = 'shiyin_token';
  static const String _sessionIdKey = 'shiyin_session_id';

  /// AuthController `_userIdKey` 持久化的稳定账号 ID：同账号刷新 token 时不变，
  /// 用于识别切号（键名必须与 AuthController 保持一致）。
  static const String _sessionUserIdKey = 'shiyin_user_id';

  MusicApi? _api;
  final FutureOr<bool> Function()? _isLoggedInOverride;
  final DateTime Function() _clock;

  bool _enabled = false;
  int _settingRevision = 0;
  _ListenSession? _active;

  /// 本轮起播已上传概念版云端历史的 mixSongId（null 表示本轮尚未上传）。
  /// 新起播由 [beginPlaybackOccurrence] 清空；暂停恢复、断网自动续播、
  /// 切音质重载属于同一轮起播，不清空门控，因此不会重复记账；
  /// 提交前即写入，失败不自动重放（对齐 .NET CloudPlayHistoryUploadGate）。
  String? _cloudUploadedMixSongId;

  /// 最近一次上报时用于识别切号的账号指纹，变化时重置上传门控。
  String? _lastSessionKey;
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
        if (!stored) {
          _active = null;
          _cloudUploadedMixSongId = null;
          _lastSessionKey = null;
        }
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
    if (!value) {
      _active = null;
      _cloudUploadedMixSongId = null;
      _lastSessionKey = null;
    }
    if (changed) notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(syncSettingKey, value);
    } catch (error) {
      _log('保存同步播放记录开关失败: $error');
    }
  }

  /// 是否已选择「上传本机记录到云端」时不再弹出确认框。
  Future<bool> isUploadPromptDisabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(uploadPromptDisabledKey) ?? false;
    } catch (error) {
      _log('读取上传确认提示设置失败: $error');
      return false;
    }
  }

  /// 持久化「上传本机记录到云端」确认框的「下次不再提示」选择。
  Future<void> setUploadPromptDisabled(bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(uploadPromptDisabledKey, value);
    } catch (error) {
      _log('保存上传确认提示设置失败: $error');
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

  /// 开始一轮新的起播（换歌、显式重新点播、单曲循环/曲末点播放重播、
  /// 冷启动从 idle 起播）：清空本轮云端历史上传门控。
  ///
  /// 重置通过上报队列串行执行：若上一轮起播的上报任务仍在等待登录态/IO，
  /// 重置排在它之后、新一轮的 [onPlaybackStarted] 之前，避免旧任务把新一轮
  /// 的上传标记提前吃掉（反之亦然）。
  ///
  /// 重试（`isRetry: true`）与自动续播属于上一轮起播，不得调用本方法。
  void beginPlaybackOccurrence() {
    unawaited(
      _enqueue(() async {
        _cloudUploadedMixSongId = null;
      }),
    );
  }

  /// 引擎状态回调（真实起播/暂停恢复/自动续播/切音质重载）调用：只维护 CSCC
  /// 播放会话（同一会话 start 只报一次），**不触发云端历史上传**。
  ///
  /// 状态回调既区分不了「新一轮起播」与「暂停恢复」，也证明不了引擎正在放的
  /// 音源属于 currentSong（新歌加载失败后引擎可能仍持有上一首音源，此时状态
  /// 回调里的 currentSong 已是失败的新歌）。因此云端历史只由已确认的
  /// [onPlaybackStarted] 触发，避免把从未成功起播的歌曲记进历史。
  Future<void> onEnginePlaybackStarted(Song song) =>
      _onPlaybackStarted(song, allowHistoryUpload: false);

  /// 已确认的新起播（playSong 成功、单曲循环/曲末重播确认成功）调用：本轮
  /// 门控未上传过时上传一次云端历史，并维护 CSCC 播放会话（必要时先结束
  /// 上一首歌的会话）。同一轮起播内重复调用只上传一次、只记一次 start。
  Future<void> onPlaybackStarted(Song song) =>
      _onPlaybackStarted(song, allowHistoryUpload: true);

  Future<void> _onPlaybackStarted(
    Song song, {
    required bool allowHistoryUpload,
  }) {
    if (!_enabled) {
      _active = null;
      _cloudUploadedMixSongId = null;
      _lastSessionKey = null;
      return Future<void>.value();
    }
    final at = _clock();
    return _enqueue(() async {
      if (!_enabled) {
        _active = null;
        _cloudUploadedMixSongId = null;
        _lastSessionKey = null;
        return;
      }
      if (!await _isLoggedIn()) {
        _active = null;
        _cloudUploadedMixSongId = null;
        _lastSessionKey = null;
        return;
      }
      // 切号 / 重新登录后重置上传门控，避免新账号沿用旧账号的已上传标记。
      final sessionKey = await _sessionIdentity();
      if (sessionKey != null && sessionKey != _lastSessionKey) {
        _lastSessionKey = sessionKey;
        _cloudUploadedMixSongId = null;
      }
      final mixSongId = mixSongIdOf(song);
      final current = _active;
      if (current != null) {
        if (mixSongId != null && current.mixSongId == mixSongId) {
          // 同一播放会话重复上报：CSCC start 只报一次；云端历史同一轮只传一次
          // （显式重新点播已在 [beginPlaybackOccurrence] 清空门控，会走到这里再传）。
          if (allowHistoryUpload && mixSongId != _cloudUploadedMixSongId) {
            _cloudUploadedMixSongId = mixSongId;
            _dispatchHistoryUpload(mixSongId, at);
          }
          return;
        }
        // 切歌：先 end 旧歌（累计时长取切歌时刻），再 start 新歌。
        _finishActive(at: at, state: defaultEndState, reason: 'switch');
      }
      if (mixSongId == null) return;
      if (allowHistoryUpload && mixSongId != _cloudUploadedMixSongId) {
        _cloudUploadedMixSongId = mixSongId;
        _dispatchHistoryUpload(mixSongId, at);
      }
      _active = _ListenSession(mixSongId: mixSongId, startedAt: at);
      _dispatchStart(mixSongId);
    });
  }

  /// 暂停 / 播完 / 停止 / 退出时调用：结束当前会话并上报 `end`。
  /// end 只报一次，累计时长非负，state 缺省为「完整播放」。
  Future<void> onPlaybackEnded({String state = defaultEndState}) {
    if (!_enabled) {
      _active = null;
      _cloudUploadedMixSongId = null;
      _lastSessionKey = null;
      return Future<void>.value();
    }
    final at = _clock();
    return _enqueue(() async {
      if (!_enabled) {
        _active = null;
        _cloudUploadedMixSongId = null;
        _lastSessionKey = null;
        return;
      }
      if (!await _isLoggedIn()) {
        _active = null;
        _cloudUploadedMixSongId = null;
        _lastSessionKey = null;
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

  /// 起播即报概念版云端播放历史（op=1 新增）；失败仅日志，不重试。
  void _dispatchHistoryUpload(String mixSongId, DateTime at) {
    final api = _api;
    if (api == null) return;
    final operatedAt = at.millisecondsSinceEpoch ~/ 1000;
    _track(() async {
      try {
        final result = await api.uploadYouthPlayHistory(
          mixSongId: mixSongId,
          operatedAt: operatedAt,
          playCount: 1,
          operation: 1,
        );
        if (!result.accepted) {
          _log(
            '概念版云端播放历史上传未被接受（不重试）: mixSongId=$mixSongId '
            'error=${result.errorMessage}',
          );
        }
      } catch (error) {
        _log('概念版云端播放历史上传失败（忽略）: mixSongId=$mixSongId $error');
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

  /// 用于识别账号切换的稳定身份指纹：优先 userId（同账号刷新 token 不变），
  /// 缺失时回退 token / sessionId；注入 [_isLoggedInOverride] 的测试不建模账号身份。
  Future<String?> _sessionIdentity() async {
    if (_isLoggedInOverride != null) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final userId = prefs.getString(_sessionUserIdKey)?.trim();
      if (userId != null && userId.isNotEmpty) return 'uid:$userId';
      final token = prefs.getString(_sessionTokenKey)?.trim();
      if (token != null && token.isNotEmpty) return 'token:$token';
      final sessionId = prefs.getString(_sessionIdKey)?.trim();
      if (sessionId != null && sessionId.isNotEmpty) return 'sid:$sessionId';
    } catch (_) {
      // 读取失败交由 _isLoggedIn 按未登录处理。
    }
    return null;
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
