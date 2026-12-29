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

  /// 本地确认删除后的水位（`mixSongId` → 删除时间戳），防止分页中的旧快照复活。
  Map<int, int> get deletedWatermarks =>
      Map<int, int>.unmodifiable(_deletedWatermarks);

  /// 复制一份重放状态，供增量同步成功后再提交，避免中途失败污染现有状态。
  CloudHistoryReplay fork() {
    final copy = CloudHistoryReplay(deletedWatermarks: _deletedWatermarks);
    copy._working.addAll(_working);
    copy._tombstoneAt.addAll(_tombstoneAt);
    copy._sequence = _sequence;
    return copy;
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
          _working.remove(key);
        }
        if (playedAt > 0) {
          final prev = _tombstoneAt[key] ?? 0;
          if (playedAt > prev) _tombstoneAt[key] = playedAt;
        }
        final deletedAt = mixSongId == null
            ? null
            : _deletedWatermarks[mixSongId];
        // 只有时间不早于本地删除水位的服务端墓碑，才证明删除已落盘并释放水位。
        // 缺失 ot 的墓碑无法证明覆盖了本地删除，保留水位继续拦截旧快照。
        if (deletedAt != null && playedAt > 0 && playedAt >= deletedAt) {
          _deletedWatermarks.remove(mixSongId);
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
      }

      final tombAt = _tombstoneAt[key];
      if (tombAt != null) {
        // 墓碑时间 >= 播放时间：旧快照不得复活（同一秒也以墓碑为准；缺失 ot
        // 的记录无法证明比墓碑更新，按旧快照处理）。
        if (playedAt <= 0 || playedAt <= tombAt) continue;
        _tombstoneAt.remove(key);
      }

      final existing = _working[key];
      if (existing != null) {
        final existingAt = existing.item.playedAtUnixSeconds;
        if (existingAt > 0 && playedAt <= 0) continue;
        if (existingAt > 0 && playedAt > 0 && playedAt < existingAt) continue;
      }

      _working[key] = _SequencedCloudHistoryItem(entry, seq);
    }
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
    if (effectiveAt >= prev) _deletedWatermarks[mixSongId] = effectiveAt;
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
  }
}
