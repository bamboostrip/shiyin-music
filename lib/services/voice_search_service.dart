import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../ui/widgets/toast.dart';

/// 语音点歌（系统语音助手/车机语音）的原生通道客户端。
///
/// 只负责 Activity 那条路：助手以 `MEDIA_PLAY_FROM_SEARCH` 拉起/复用
/// MainActivity → 原生提取 query → 推给 Dart 或暂存在原生侧。
/// 媒体会话热路径不经过这里（audio_service 直接调
/// MusicAudioHandler.playFromSearch）。
///
/// 握手是**拉取式**的：原生不再等 Dart 发一次 `ready`，而是把「有没有话要
/// 说」变成 Dart 主动 `takePending` 的查询。一次性 ready 的问题是 Activity
/// 重建后 ready 不会重发（引擎还在、初始化早已完成），暂存的 query 就永久
/// 滞留；拉取式则每次挂回调、每次回前台都能补取一次。
class VoiceSearchService {
  VoiceSearchService._();

  static final VoiceSearchService instance = VoiceSearchService._();

  static const MethodChannel _channel = MethodChannel(
    'shiyin_music/voice_search',
  );

  /// 冷启动 replay 防护窗口：同一句 query 在该窗口内重复到达只处理一次
  /// （原生消费 action 是第一道闸，这里兜住通道层的重复投递）。
  static const Duration _dedupeWindow = Duration(milliseconds: 1200);

  void Function(String query)? _onQuery;

  String? _lastQuery;
  DateTime? _lastHandledAt;

  /// 去重用的时钟。测试可注入，避免真实等待 1.2s。
  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  /// 挂接 query 回调，并立刻拉取一次原生侧待处理的 query。
  ///
  /// 幂等：重复调用只更新回调（并顺手再拉一次，重复内容由去重窗口吃掉）。
  void init({required void Function(String query) onQuery}) {
    _onQuery = onQuery;
    _channel.setMethodCallHandler(_handlePlatformCall);
    unawaited(takePending());
  }

  /// 主动取走原生暂存的 query（取走即清空）。
  ///
  /// 冷启动时 Flutter 引擎可能还没 attach、通道未注册，此时 [init] 里的那次
  /// 会抛 MissingPluginException——不是错误，回前台/重建后补取即可，所以
  /// 异常只记日志不外抛。
  Future<void> takePending() async {
    final String? query;
    try {
      query = await _channel.invokeMethod<String?>('takePending');
    } catch (error) {
      debugPrint('[shiyin][voice] takePending 失败（忽略）: $error');
      return;
    }
    if (query == null || query.trim().isEmpty) {
      return;
    }
    _dispatch(query.trim());
  }

  /// 摘除原生回调并清空状态（控制器销毁后原生再推来的 query 直接丢弃）。
  void dispose() {
    _onQuery = null;
    _lastQuery = null;
    _lastHandledAt = null;
    _channel.setMethodCallHandler(null);
  }

  /// 语音点歌的用户反馈：Android 走原生 Toast，其余回落应用内 Toast。
  ///
  /// 车机/锁屏是语音点歌的主场景，那时 Flutter 的应用内 Toast 不可见（见
  /// toast.dart 的 navigatorKey 判空），只有原生 Toast 能被看到。
  Future<void> notifyUser(String message) async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await _channel.invokeMethod<void>('showToast', {'message': message});
        return;
      } catch (error) {
        debugPrint('[shiyin][voice] 原生 Toast 失败，回落应用内: $error');
      }
    }
    Toast.info(message);
  }

  Future<dynamic> _handlePlatformCall(MethodCall call) async {
    if (call.method != 'onVoiceSearch') {
      return null;
    }
    final args = call.arguments;
    final query = args is Map ? args['query'] : null;
    if (query is! String || query.trim().isEmpty) {
      return null;
    }
    _dispatch(query.trim());
    // 原生是「先存后推」（见 MainActivity.handleVoiceSearchIntent）：推过来的
    // 同时 pending 里还留着一份，这里顺手取走清空，避免回前台 takePending 把
    // 同一句再执行一次；取回的同一条内容由 [_dispatch] 的去重窗口吃掉。
    unawaited(takePending());
    return null;
  }

  void _dispatch(String query) {
    final callback = _onQuery;
    if (callback == null) {
      return;
    }
    final now = clock();
    final lastAt = _lastHandledAt;
    if (_lastQuery == query &&
        lastAt != null &&
        now.difference(lastAt) < _dedupeWindow) {
      debugPrint('[shiyin][voice] 丢弃窗口内重复 query: $query');
      return;
    }
    _lastQuery = query;
    _lastHandledAt = now;
    debugPrint('[shiyin][voice] 收到语音点歌: $query');
    callback(query);
  }
}
