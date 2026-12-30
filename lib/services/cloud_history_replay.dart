import '../models/music_models.dart';

class _SequencedCloudHistoryItem {
  const _SequencedCloudHistoryItem(this.item, this.sequence);

  final CloudPlayHistoryItem item;
  final int sequence;
}

/// 概念版云端播放历史日志重放器。
///
/// 云端 `/playhistory/youth/v1/get_songs` 返回的是按 `bp` 向“更新”方向翻页的
/// 操作日志（`op=1` 新增/更新、`op=0` 删除墓碑），`ot` 为秒级操作时间，线上顺序
/// 为由旧到新。单页内顺序、跨页重复快照与迟到墓碑都不能直接信任，因此这里按记录
/// 键重放：每个键只保留最新（`ot` 最大；同 `ot` 取日志中靠后者）的一次操作，
/// 再按 `ot` 倒序输出。墓碑时间不早于某条记录时，该记录才算被删除。
class CloudHistoryReplay {
  CloudHistoryReplay({Map<int, int>? deletedWatermarks})
    : _deletedWatermarks = <int, int>{...?deletedWatermarks};

  final Map<String, _SequencedCloudHistoryItem> _working =
      <String, _SequencedCloudHistoryItem>{};
  final Map<int, int> _deletedWatermarks;

  /// 会话内见过的墓碑时间（按记录键），用于拦截乱序到达的更早快照。
  final Map<String, int> _tombstoneAt = <String, int>{};
  int _sequence = 0;

  /// 状态变更版本号：每次真正改动工作集/墓碑/删除水位时取一个进程内单调
  /// 递增的新值（fork 出来的副本在未改动前与原状态同版本）。页面据此判断
  /// 状态是否变化，从而跳过内容未变的整份快照编码与写盘。
  static int _revisionCounter = 0;
  int _revision = 0;
  int get revision => _revision;

  /// 本地确认删除后的水位（`mixSongId` → 删除时间戳），防止分页中的旧快照复活。
  Map<int, int> get deletedWatermarks =>
      Map<int, int>.unmodifiable(_deletedWatermarks);

  /// 复制一份重放状态，供增量同步成功后再提交，避免中途失败污染现有状态。
  CloudHistoryReplay fork() {
    final copy = CloudHistoryReplay(deletedWatermarks: _deletedWatermarks);
    copy._working.addAll(_working);
    copy._tombstoneAt.addAll(_tombstoneAt);
    copy._sequence = _sequence;
    copy._revision = _revision;
    return copy;
  }

  /// 序列化完整重放状态（工作集、墓碑时间、本地删除水位与日志序号），
  /// 供本地同步缓存落盘；恢复后可从保存的游标继续增量同步。
  Map<String, dynamic> toJson() {
    final entries = _working.entries.toList()
      ..sort((a, b) => a.value.sequence.compareTo(b.value.sequence));
    return <String, dynamic>{
      'sequence': _sequence,
      'items': <Map<String, dynamic>>[
        for (final entry in entries)
          <String, dynamic>{
            'key': entry.key,
            'sequence': entry.value.sequence,
            'item': entry.value.item.toCacheJson(),
          },
      ],
      'tombstones': <String, int>{..._tombstoneAt},
      'deletedWatermarks': <String, int>{
        for (final entry in _deletedWatermarks.entries)
          '${entry.key}': entry.value,
      },
    };
  }

  /// 还原 [toJson] 写出的重放状态；结构不合法或损坏时返回 null（调用方按
  /// 无缓存处理并重新全量同步），不让坏缓存阻塞页面。
  static CloudHistoryReplay? fromJson(Object? raw) {
    if (raw is! Map) return null;
    try {
      final json = Map<String, dynamic>.from(raw);
      final sequence = _cacheInt(json['sequence']);
      if (sequence == null || sequence < 0) return null;
      final replay = CloudHistoryReplay();
      replay._sequence = sequence;
      final rawItems = json['items'];
      if (rawItems is! List) return null;
      for (final entry in rawItems) {
        if (entry is! Map) return null;
        final item = entry['item'];
        final seq = _cacheInt(entry['sequence']);
        if (item is! Map || seq == null) return null;
        final parsed = CloudPlayHistoryItem.fromCacheJson(
          Map<String, dynamic>.from(item),
        );
        final key = recordKey(parsed);
        if (key.isEmpty) continue;
        replay._working[key] = _SequencedCloudHistoryItem(parsed, seq);
      }
      final tombstones = json['tombstones'];
      if (tombstones is Map) {
        for (final entry in tombstones.entries) {
          final at = _cacheInt(entry.value);
          final key = entry.key;
          if (key is String && at != null) replay._tombstoneAt[key] = at;
        }
      }
      final watermarks = json['deletedWatermarks'];
      if (watermarks is Map) {
        for (final entry in watermarks.entries) {
          final at = _cacheInt(entry.value);
          final id = int.tryParse('${entry.key}');
          if (id != null && at != null) replay._deletedWatermarks[id] = at;
        }
      }
      return replay;
    } catch (_) {
      return null;
    }
  }

  /// 记录键：优先 `mxid`，其次 `hash`，最后 `historyId`。
  static String recordKey(CloudPlayHistoryItem item) {
    final mixSongId = effectiveMixSongId(item);
    if (mixSongId != null && mixSongId > 0) return 'mxid:$mixSongId';
    final hash = item.info?.hash.trim();
    if (hash != null && hash.isNotEmpty) {
      return 'hash:${hash.toLowerCase()}';
    }
    final historyId = item.historyId?.trim();
    if (historyId != null && historyId.isNotEmpty) return 'id:$historyId';
    return '';
  }

  static int? effectiveMixSongId(CloudPlayHistoryItem item) {
    final root = item.mixSongId;
    if (root != null && root > 0) return root;
    final info = item.info?.mixSongId;
    if (info != null && info > 0) return info;
    return null;
  }

  /// 按日志顺序重放一页记录。
  void applyPage(List<CloudPlayHistoryItem> items) {
    var changed = false;
    for (final entry in items) {
      final key = recordKey(entry);
      if (key.isEmpty) continue;
      final seq = ++_sequence;
      final mixSongId = effectiveMixSongId(entry);
      final playedAt = entry.playedAtUnixSeconds > 0
          ? entry.playedAtUnixSeconds
          : 0;

      if (entry.isTombstone) {
        final existing = _working[key];
        final existingAt = existing?.item.playedAtUnixSeconds ?? 0;
        // 墓碑只删除不晚于它的记录：工作集里已有更新的播放记录时，迟到的旧墓碑
        // 不能把它删掉（乱序页/同页倒序时可能出现）。
        if (playedAt <= 0 ||
            existing == null ||
            existingAt <= 0 ||
            existingAt <= playedAt) {
          if (_working.remove(key) != null) changed = true;
        }
        if (playedAt > 0) {
          final prev = _tombstoneAt[key] ?? 0;
          if (playedAt > prev) {
            _tombstoneAt[key] = playedAt;
            changed = true;
          }
        }
        final deletedAt = mixSongId == null
            ? null
            : _deletedWatermarks[mixSongId];
        // 只有时间不早于本地删除水位的服务端墓碑，才证明删除已落盘并释放水位。
        // 缺失 ot 的墓碑无法证明覆盖了本地删除，保留水位继续拦截旧快照。
        if (deletedAt != null && playedAt > 0 && playedAt >= deletedAt) {
          _deletedWatermarks.remove(mixSongId);
          changed = true;
        }
        continue;
      }

      final deletedAt = mixSongId == null
          ? null
          : _deletedWatermarks[mixSongId];
      if (deletedAt != null) {
        // 早于等于删除时间的过期快照不得复活；缺失 ot 的快照同样不可信。
        if (deletedAt <= 0 || playedAt <= 0 || playedAt <= deletedAt) {
          continue;
        }
        _deletedWatermarks.remove(mixSongId);
        changed = true;
      }

      final tombAt = _tombstoneAt[key];
      if (tombAt != null) {
        // 墓碑时间 >= 播放时间：旧快照不得复活（同一秒也以墓碑为准；缺失 ot
        // 的记录无法证明比墓碑更新，按旧快照处理）。
        if (playedAt <= 0 || playedAt <= tombAt) continue;
        _tombstoneAt.remove(key);
        changed = true;
      }

      final existing = _working[key];
      if (existing != null) {
        final existingAt = existing.item.playedAtUnixSeconds;
        if (existingAt > 0 && playedAt <= 0) continue;
        if (existingAt > 0 && playedAt > 0 && playedAt < existingAt) continue;
      }

      _working[key] = _SequencedCloudHistoryItem(entry, seq);
      changed = true;
    }
    if (changed) _revision = ++_revisionCounter;
  }

  /// 输出按播放时间倒序排列的记录（同时间按日志顺序倒序，最后按 key 稳定排序）。
  List<CloudPlayHistoryItem> buildSortedRecords() {
    final list = _working.values.toList();
    list.sort((a, b) {
      final timeCmp = b.item.playedAtUnixSeconds.compareTo(
        a.item.playedAtUnixSeconds,
      );
      if (timeCmp != 0) return timeCmp;
      final seqCmp = b.sequence.compareTo(a.sequence);
      if (seqCmp != 0) return seqCmp;
      return recordKey(a.item).compareTo(recordKey(b.item));
    });
    return list.map((entry) => entry.item).toList();
  }

  /// 本地删除确认后登记水位并移除当前工作集，防止已加载/后续分页旧快照复活。
  void applyLocalDeletion(int mixSongId, int operatedAt) {
    if (mixSongId <= 0) return;
    final effectiveAt = operatedAt > 0 ? operatedAt : 0;
    final prev = _deletedWatermarks[mixSongId] ?? 0;
    var changed = false;
    if (effectiveAt >= prev) {
      _deletedWatermarks[mixSongId] = effectiveAt;
      changed = true;
    }
    final before = _working.length;
    _working.removeWhere((_, entry) {
      final item = entry.item;
      if (effectiveMixSongId(item) != mixSongId) return false;
      final playedAt = item.playedAtUnixSeconds;
      // 已有比本次删除更新的播放记录时保留（同步期间可能刚拉到重播）。
      if (effectiveAt > 0 && playedAt > 0 && playedAt > effectiveAt) {
        return false;
      }
      return true;
    });
    if (_working.length != before) changed = true;
    if (changed) _revision = ++_revisionCounter;
  }
}

int? _cacheInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}
