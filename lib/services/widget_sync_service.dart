import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../config/app_config.dart';
import '../controllers/auth_controller.dart';
import '../controllers/player_controller.dart';
import '../models/music_models.dart';
import 'local_artwork_service.dart';

/// 桌面小部件状态同步。
///
/// 监听播放器与登录态变化，把「当前歌曲 / 播放态 / 进度 / 封面 / 收藏」
/// 经 `shiyin_music/widget` 通道推给原生，由原生写入 SharedPreferences 并刷新
/// 已添加的小部件。
///
/// 刷新节奏：状态变化即时推送（120ms 防抖），播放期间每 15 秒补一次进度，
/// 避免 RemoteViews 高频刷新耗电。
class WidgetSyncService {
  WidgetSyncService({
    required this.player,
    required this.auth,
    @visibleForTesting MethodChannel? channel,
    @visibleForTesting Future<String?> Function(Song song)? coverResolver,
  }) : _channel = channel ?? const MethodChannel(channelName),
       _coverResolver = coverResolver;

  /// 与原生 MainActivity.kt 注册的通道名必须完全一致，测试会校验两者。
  static const channelName = 'shiyin_music/widget';
  static const _progressInterval = Duration(seconds: 15);

  final PlayerController player;
  final AuthController auth;
  final MethodChannel _channel;
  final Future<String?> Function(Song song)? _coverResolver;

  Timer? _debounce;
  Timer? _progressTimer;
  bool _pushing = false;
  bool _pushQueued = false;
  bool _started = false;

  String? _coverSongKey;
  String? _coverPath;

  void start() {
    if (_started) return;
    _started = true;
    player.addListener(_schedulePush);
    auth.addListener(_schedulePush);
    _progressTimer = Timer.periodic(_progressInterval, (_) {
      if (player.isPlaying) _schedulePush();
    });
    _schedulePush();
  }

  void dispose() {
    player.removeListener(_schedulePush);
    auth.removeListener(_schedulePush);
    _debounce?.cancel();
    _progressTimer?.cancel();
  }

  void _schedulePush() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), _push);
  }

  /// 构造推给原生的状态表（纯函数，便于单测）。
  ///
  /// 进度夹取到 `[0, duration]`：引擎进度偶发越界（切歌瞬间或时长未知时）
  /// 会让小部件进度条/时间显示异常。
  @visibleForTesting
  static Map<String, dynamic> buildPayload({
    required Song? song,
    required bool isPlaying,
    required Duration position,
    required Duration duration,
    required String? coverPath,
    required bool liked,
    required bool loggedIn,
  }) {
    final durationMs = duration.inMilliseconds;
    // 先夹下界 0 再夹上界：直接 clamp(0, upper) 在 positionMs<0 且
    // duration<=0（此时 upper=positionMs<0）会因下界>上界抛 ArgumentError。
    var positionMs = position.inMilliseconds;
    if (positionMs < 0) positionMs = 0;
    if (durationMs > 0 && positionMs > durationMs) positionMs = durationMs;
    return {
      'hasSong': song != null,
      'title': song?.title ?? '',
      'artist': song?.artist ?? '',
      'album': song?.albumName ?? '',
      'playing': isPlaying,
      'positionMs': positionMs,
      'durationMs': durationMs,
      'coverPath': coverPath ?? '',
      'liked': liked,
      'loggedIn': loggedIn,
    };
  }

  Future<void> _push() async {
    // 切歌瞬间若上一首封面仍在下载，丢弃本次会造成小部件封面/标题停在上一首。
    // 排队标记保证当前完成后立即再推一次。
    if (_pushing) {
      _pushQueued = true;
      return;
    }
    _pushing = true;
    try {
      final song = player.currentSong;
      final coverPath = song == null ? null : await _ensureCover(song);
      await _channel.invokeMethod<void>(
        'update',
        buildPayload(
          song: song,
          isPlaying: player.isPlaying,
          position: player.position,
          duration: player.duration,
          coverPath: coverPath,
          liked: song != null && auth.isLiked(song),
          loggedIn: auth.isLoggedIn,
        ),
      );
    } catch (e) {
      debugPrint('[WidgetSync] push failed: $e');
    } finally {
      _pushing = false;
      if (_pushQueued) {
        _pushQueued = false;
        _schedulePush();
      }
    }
  }

  /// 封面下载到缓存（切歌时才重新下载）；失败时清空避免显示上一首封面。
  Future<String?> _ensureCover(Song song) async {
    final resolver = _coverResolver;
    if (resolver != null) {
      final key = _songKey(song);
      if (key == _coverSongKey) return _coverPath;
      final path = await resolver(song);
      _coverSongKey = key;
      _coverPath = path;
      return path;
    }
    final url = song.coverUrl;
    final key = _songKey(song);
    if (url == null || url.isEmpty) {
      _coverSongKey = key;
      _coverPath = null;
      return null;
    }
    if (key == _coverSongKey) return _coverPath;

    try {
      final dir = await getTemporaryDirectory();
      // 每首歌一个独立文件名：原生按「路径+尺寸+修改时间」缓存 Bitmap，复用
      // 同一路径会让切歌后仍显示上一首封面（4x4 大卡复现过）。
      final safeKey = key.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
      final file = File('${dir.path}/shiyin_widget_cover_$safeKey.img');
      final bytes = await _loadCoverBytes(url);
      if (bytes != null && bytes.isNotEmpty) {
        await file.writeAsBytes(bytes, flush: true);
        _deleteOldCover(except: file.path);
        _coverSongKey = key;
        _coverPath = file.path;
        return _coverPath;
      }
    } catch (_) {
      // 下载失败：本首歌不再重试，避免每次状态变化都发请求。
    }
    _coverSongKey = key;
    _coverPath = null;
    return null;
  }

  String _songKey(Song song) => song.hash.isNotEmpty ? song.hash : song.id;

  /// 取封面字节：本地歌曲走内嵌封面读取（伪 URL 无法直接下载），在线歌曲
  /// 走 HTTP 下载（封面 URL 在解析时已规范到 480px 档位）。
  Future<Uint8List?> _loadCoverBytes(String url) async {
    if (LocalArtworkService.isArtworkUrl(url)) {
      final target = LocalArtworkService.targetOf(url);
      if (target == null) return null;
      return LocalArtworkService.load(target);
    }
    final response = await http
        .get(
          Uri.parse(url),
          headers: const {'User-Agent': AppConfig.kugouUserAgent},
        )
        .timeout(const Duration(seconds: 8));
    if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
      return response.bodyBytes;
    }
    return null;
  }

  /// 清理上一首的封面文件，避免缓存目录无限增长。
  void _deleteOldCover({required String except}) {
    final old = _coverPath;
    if (old == null || old == except) return;
    try {
      final file = File(old);
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
  }
}
