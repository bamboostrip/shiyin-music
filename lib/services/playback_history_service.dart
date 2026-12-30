import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_models.dart';

/// 一条本机播放历史：歌曲 + 播放时间。
///
/// [playedAt] 为 null 表示升级前写入的旧记录（当时没有记录时间），
/// 这类记录仍会保留展示，但只能排在带时间的记录之后。
class PlaybackHistoryEntry {
  const PlaybackHistoryEntry({required this.song, this.playedAt});

  final Song song;
  final DateTime? playedAt;
}

/// 播放历史记录服务。
///
/// 将最近播放过的歌曲按时间倒序持久化到 SharedPreferences（JSON 格式），
/// 同一首歌重复播放时会移动到列表头部，最多保留 [_maxRecords] 条。
/// 每条记录额外保存 `playedAt`（毫秒时间戳），供「全部 / 本机 / 云端」
/// 统一页与云端记录合并排序；旧记录缺少该字段时按无时间处理。
class PlaybackHistoryService {
  static const _key = 'playback_history';
  static const _maxRecords = 500;

  /// 读改写互斥链：快速连续切歌时多个 record 的 get→mutate→save 串行执行，
  /// 避免并发交错时后写覆盖前写丢历史。链上吞掉错误，保证后续任务不被卡死
  /// （与 PlaybackStatsService._mutationLock 同一机制）。
  Future<void> _mutationLock = Future.value();

  /// 记录一次播放：去重后插入到头部，超出上限时截断。
  Future<void> record(Song song, {DateTime? playedAt}) {
    if (song.hash.isEmpty) return Future.value();
    // 取调用时刻而非排队写盘时刻，连续切歌时各条播放时间才与真实起播一致。
    final recordedAt = playedAt ?? DateTime.now();
    final result = _mutationLock.then((_) => _recordNow(song, recordedAt));
    _mutationLock = result.catchError((Object _) {});
    return result;
  }

  Future<void> _recordNow(Song song, DateTime playedAt) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    List<dynamic> list = [];
    if (raw != null) {
      try {
        list = jsonDecode(raw) as List;
      } catch (_) {}
    }
    // 去重：移除同 hash 的旧记录
    list.removeWhere((item) {
      if (item is! Map) return false;
      return item['hash'] == song.hash;
    });
    // 插入到头部。Song.fromCache 会忽略额外的 playedAt 字段。
    final record = Map<String, dynamic>.from(song.toCache());
    record['playedAt'] = playedAt.millisecondsSinceEpoch;
    list.insert(0, record);
    // 限制数量
    if (list.length > _maxRecords) {
      list = list.sublist(0, _maxRecords);
    }
    await prefs.setString(_key, jsonEncode(list));
  }

  /// 按 hash 批量删除本机播放历史记录（多选删除用）。
  Future<void> removeHashes(Iterable<String> hashes) {
    final targets = <String>{
      for (final hash in hashes)
        if (hash.trim().isNotEmpty) hash.trim(),
    };
    if (targets.isEmpty) return Future.value();
    final result = _mutationLock.then((_) => _removeHashesNow(targets));
    _mutationLock = result.catchError((Object _) {});
    return result;
  }

  Future<void> _removeHashesNow(Set<String> hashes) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return;
    List<dynamic> list;
    try {
      list = jsonDecode(raw) as List;
    } catch (_) {
      return;
    }
    final before = list.length;
    list.removeWhere((item) => item is Map && hashes.contains(item['hash']));
    if (list.length == before) return;
    if (list.isEmpty) {
      await prefs.remove(_key);
    } else {
      await prefs.setString(_key, jsonEncode(list));
    }
  }

  /// 读取播放历史（含播放时间），最多返回 [limit] 条。
  Future<List<PlaybackHistoryEntry>> getEntries({int limit = 100}) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return const [];
    try {
      final list = jsonDecode(raw) as List;
      final entries = <PlaybackHistoryEntry>[];
      for (final item in list) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final song = Song.fromCache(map);
        if (song.hash.isEmpty) continue;
        final rawTime = map['playedAt'];
        final ms = rawTime is int
            ? rawTime
            : rawTime is num
            ? rawTime.toInt()
            : rawTime is String
            ? int.tryParse(rawTime.trim())
            : null;
        entries.add(
          PlaybackHistoryEntry(
            song: song,
            playedAt: ms != null && ms > 0
                ? DateTime.fromMillisecondsSinceEpoch(ms)
                : null,
          ),
        );
        if (entries.length >= limit) break;
      }
      return entries;
    } catch (_) {
      return const [];
    }
  }

  /// 读取播放历史，最多返回 [limit] 条。
  Future<List<Song>> getHistory({int limit = 100}) async {
    final entries = await getEntries(limit: limit);
    return [for (final entry in entries) entry.song];
  }

  /// 读取历史记录总数（仅解析 JSON 长度，不反序列化 Song 对象）。
  ///
  /// 用于 UI 上的计数展示，避免为了取 length 而反序列化全部 Song。
  /// 返回值受 [_maxRecords] 上限约束。
  Future<int> count() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return 0;
    try {
      return (jsonDecode(raw) as List).length;
    } catch (_) {
      return 0;
    }
  }

  /// 清空播放历史。
  ///
  /// 与 record/removeHashes 共用同一条写锁：否则并发起播写入与清空交错时，
  /// 写入方可能在清空后把旧列表整份写回，出现「已清空又冒出来」。
  Future<void> clear() {
    final result = _mutationLock.then((_) => _clearNow());
    _mutationLock = result.catchError((Object _) {});
    return result;
  }

  Future<void> _clearNow() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}
