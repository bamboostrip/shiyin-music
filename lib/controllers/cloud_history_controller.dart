import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/music_models.dart';
import '../services/cloud_history_cache.dart';
import '../services/cloud_history_replay.dart';
import '../services/music_api.dart';
import 'auth_controller.dart';

/// 删除一条云端播放记录的结果。
enum CloudHistoryDeleteStatus { deleted, rejected, failed, skipped }

class CloudHistoryDeleteOutcome {
  const CloudHistoryDeleteOutcome._(this.status, {this.message, this.error});

  const CloudHistoryDeleteOutcome.deleted()
    : this._(CloudHistoryDeleteStatus.deleted);

  const CloudHistoryDeleteOutcome.skipped()
    : this._(CloudHistoryDeleteStatus.skipped);

  const CloudHistoryDeleteOutcome.rejected(String message)
    : this._(CloudHistoryDeleteStatus.rejected, message: message);

  const CloudHistoryDeleteOutcome.failed(Object error)
    : this._(CloudHistoryDeleteStatus.failed, error: error);

  final CloudHistoryDeleteStatus status;
  final String? message;
  final Object? error;

  bool get deleted => status == CloudHistoryDeleteStatus.deleted;
}

/// 云端播放记录（概念版 `/youth/playhistory`）的同步状态机。
///
/// 从 `CloudHistoryPage` 抽出的纯逻辑层：缓存恢复、按 `bp` 游标增量分页、
/// 墓碑/删除水位重放、节流落盘与删除记录。页面只负责渲染与交互，两个页面
/// （独立云端记录页、全部/本机/云端统一历史页）共用同一份实现。
///
/// - 进页先展示本地缓存，再从断点游标往后拉增量；
/// - 首次/换端后的全量同步会持续保存断点，中断后可续传；
/// - 单次同步最多连续拉取 [_maxSyncPagesPerRun] 页，超出时保留「继续同步」；
/// - 登录/切号后重新加载并丢弃旧响应。
class CloudHistoryController extends ChangeNotifier {
  CloudHistoryController({
    required this.api,
    required this.auth,
    CloudHistoryCache? cache,
    this.onTransientError,
  }) : cache = cache ?? MemoryCloudHistoryCache() {
    _lastLoggedIn = _authIsLoggedIn();
    _lastUserId = _authUserId();
    _lastRevision = _authIdentityRevision();
    auth.addListener(_onAuthChanged);
  }

  final MusicApi api;
  final AuthController auth;

  /// 同步快照缓存。生产入口注入共享文件缓存，测试可注入内存缓存。
  final CloudHistoryCache cache;

  /// 已有列表/缓存时，本次同步失败只提示不中断页面；页面通过该回调弹 Toast。
  final void Function(Object error)? onTransientError;

  static const int _deviceType = 1;
  static const int _maxSyncPagesPerRun = 200;
  // 首次全量同步时整份快照会随记录数增大，节流过密会放大编码/写盘开销；
  // 3 秒一次在“中途退出可续传”与“写放大”之间取平衡（最多重拉几页）。
  static const Duration _persistInterval = Duration(seconds: 3);

  final List<CloudPlayHistoryItem> _items = <CloudPlayHistoryItem>[];
  final Set<String> _deletingKeys = <String>{};
  CloudHistoryReplay _replay = CloudHistoryReplay();

  /// 跨刷新保留的本地删除水位（按账号隔离，切号时清空）。
  Map<int, int> _deletedWatermarks = <int, int>{};

  bool _initialLoading = false;
  bool _refreshing = false;
  bool _syncing = false;
  Object? _initialError;
  String? _cursor;
  bool _hasMore = false;

  /// 当前列表是否已同步到云端日志末尾；false 表示只拿到了较早的部分记录。
  bool _historyComplete = false;
  bool _loadingMore = false;
  Object? _loadMoreError;

  /// 请求代次：刷新/登录态变化后递增，旧响应返回时直接丢弃。
  int _requestSerial = 0;

  /// 账号身份代次：仅切号/登出时递增，用来丢弃旧账号迟到的删除结果。
  int _identityEpoch = 0;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;
  DateTime _lastPersistAt = DateTime.fromMillisecondsSinceEpoch(0);
  // 最近一次已排入写盘的状态（重放变更计数 / 游标 / 是否到末尾），用于跳过
  // 内容未变的整份快照编码与写盘。
  int _persistedRevision = 0;
  String? _persistedCursor;
  bool _persistedComplete = false;

  bool _started = false;
  bool _disposed = false;

  // ---- 只读状态 ----

  List<CloudPlayHistoryItem> get items => List.unmodifiable(_items);
  bool get initialLoading => _initialLoading;
  bool get refreshing => _refreshing;
  bool get syncing => _syncing;
  Object? get initialError => _initialError;
  String? get cursor => _cursor;
  bool get hasMore => _hasMore;
  bool get historyComplete => _historyComplete;
  bool get loadingMore => _loadingMore;
  Object? get loadMoreError => _loadMoreError;
  bool get isLoggedIn => _authIsLoggedIn();
  String? get currentUserId => _authUserId();
  int? get identityRevision => _authIdentityRevision();

  /// 登录/切号/登出时递增的本地账号身份代次；页面用它丢弃旧账号的迟到结果。
  int get identityEpoch => _identityEpoch;
  Set<String> get deletingKeys => Set.unmodifiable(_deletingKeys);
  bool isDeleting(String key) => _deletingKeys.contains(key);

  /// 本地缓存按账号隔离；拿不到稳定账号 ID 时退回单槽（真实登录成功后
  /// currentUserId 会立即可用）。
  String get accountKey {
    final userId = _authUserId()?.trim();
    return userId == null || userId.isEmpty ? 'default' : userId;
  }

  /// 首次进入页面时调用：已登录则开始加载/同步，未登录保持空态等待登录。
  Future<void> start() async {
    if (_started) return;
    _started = true;
    if (_lastLoggedIn) {
      await _loadFirstPage();
    }
  }

  /// 登录页返回后兜底调用：若登录态已变化但 auth 监听尚未处理（测试替身
  /// 只改状态不 notify），这里按当前状态补一次切换处理。
  void handleAuthChanged() => _onAuthChanged();

  /// 等待当前在途同步（含首次全量/增量）结束；用于「同步本地到云端」上传前
  /// 先拿到云端现有记录做去重，以及上传后重新拉取增量。
  Future<void> waitForSyncIdle() async {
    while (!_disposed && _syncing) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  /// 外部（本机历史上传）写入云端后调用：等在途同步结束，再拉一次增量，
  /// 让新上传的记录出现在云端列表里。
  Future<void> refreshAfterExternalChange() async {
    if (!isLoggedIn) return;
    await waitForSyncIdle();
    if (!isLoggedIn || _disposed) return;
    await refresh();
  }

  // ---- 生命周期 ----

  @override
  void dispose() {
    _disposed = true;
    auth.removeListener(_onAuthChanged);
    _requestSerial++;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 防御式读取登录态：部分测试 Fake 未实现 [AuthController.isLoggedIn]。
  bool _authIsLoggedIn() {
    try {
      return auth.isLoggedIn;
    } catch (_) {
      return false;
    }
  }

  String? _authUserId() {
    try {
      return auth.currentUserId;
    } catch (_) {
      return null;
    }
  }

  int? _authIdentityRevision() {
    try {
      return auth.identityRevision;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveCacheQuietly(
    String accountKey,
    Map<String, dynamic> payload,
  ) async {
    try {
      await cache.save(accountKey, payload);
    } catch (error) {
      debugPrint('[时音][cloud-history] 保存同步缓存失败（忽略）: $error');
    }
  }

  Future<void> _clearCacheQuietly(String accountKey) async {
    try {
      await cache.clear(accountKey);
    } catch (error) {
      debugPrint('[时音][cloud-history] 清除同步缓存失败（忽略）: $error');
    }
  }

  /// 把当前重放状态与断点游标写入本地缓存。
  ///
  /// 同步过程中节流写盘，完成/失败/删除等关键节点强制写，这样即使中途退出
  /// 或应用被杀，下次也能从已保存的断点续传而不是重头拉。[complete] 表示
  /// 这份快照是否已覆盖到日志末尾，缺省沿用当前状态。
  void _persistSnapshot(
    CloudHistoryReplay replay,
    String? cursor, {
    bool force = false,
    bool? complete,
  }) {
    final isComplete = complete ?? _historyComplete;
    if (replay.revision == _persistedRevision &&
        cursor == _persistedCursor &&
        isComplete == _persistedComplete) {
      return;
    }
    final now = DateTime.now();
    if (!force && now.difference(_lastPersistAt) < _persistInterval) return;
    _lastPersistAt = now;
    _persistedRevision = replay.revision;
    _persistedCursor = cursor;
    _persistedComplete = isComplete;
    final payload = CloudHistorySnapshot(
      cursor: cursor,
      replay: replay,
      complete: isComplete,
    ).toJson();
    unawaited(_saveCacheQuietly(accountKey, payload));
  }

  void _onAuthChanged() {
    final loggedIn = _authIsLoggedIn();
    final userId = _authUserId();
    final revision = _authIdentityRevision();
    if (loggedIn == _lastLoggedIn &&
        userId == _lastUserId &&
        revision == _lastRevision) {
      return;
    }
    _lastLoggedIn = loggedIn;
    _lastUserId = userId;
    _lastRevision = revision;
    // 身份变化：作废在途请求与旧账号列表。
    _requestSerial++;
    _identityEpoch++;
    if (_disposed) return;
    _items.clear();
    _deletingKeys.clear();
    _replay = CloudHistoryReplay();
    _deletedWatermarks = <int, int>{};
    _cursor = null;
    _hasMore = false;
    _historyComplete = false;
    _initialLoading = false;
    _refreshing = false;
    _syncing = false;
    _initialError = null;
    _loadingMore = false;
    _loadMoreError = null;
    _lastPersistAt = DateTime.fromMillisecondsSinceEpoch(0);
    _persistedRevision = 0;
    _persistedCursor = null;
    _persistedComplete = false;
    _notify();
    if (loggedIn) {
      unawaited(_loadFirstPage());
    }
  }

  Future<void> refresh() async {
    if (!_authIsLoggedIn() || _refreshing || _syncing) return;
    await _loadFirstPage(fromRefresh: true);
  }

  /// 打开页面/切换账号/重试时的同步入口。
  ///
  /// 无缓存时做一次全量同步（逐页拉取并重放）；有缓存时先立即展示缓存，
  /// 再从保存的断点游标继续拉取增量分页。全量同步过程中也会周期性保存
  /// 已拉取的分页与断点，失败/退出后下次可从断点恢复。
  Future<void> _loadFirstPage({bool fromRefresh = false}) async {
    final serial = ++_requestSerial;
    final accountKey = this.accountKey;
    _refreshing = fromRefresh;
    _syncing = true;
    _initialError = null;
    _loadMoreError = null;
    _loadingMore = false;
    if (!fromRefresh) {
      _initialLoading = true;
      _items.clear();
      _deletingKeys.clear();
      _replay = CloudHistoryReplay();
      _deletedWatermarks = <int, int>{};
      _cursor = null;
      _hasMore = false;
      _historyComplete = false;
      _persistedRevision = 0;
      _persistedCursor = null;
      _persistedComplete = false;
    }
    _notify();
    final resumeCursor = fromRefresh && (_cursor?.isNotEmpty ?? false)
        ? _cursor
        : null;
    var syncReplay = resumeCursor != null
        ? _replay.fork()
        : CloudHistoryReplay(deletedWatermarks: _deletedWatermarks);
    var startCursor = resumeCursor;
    var hasDisplayedData = fromRefresh && _items.isNotEmpty;
    var previewShown = false;
    String? lastProgressCursor;
    try {
      if (!fromRefresh) {
        CloudHistorySnapshot? snapshot;
        try {
          snapshot = await cache.load(accountKey);
        } catch (error) {
          debugPrint('[时音][cloud-history] 读取同步缓存失败（按无缓存处理）: $error');
          snapshot = null;
        }
        if (_disposed || serial != _requestSerial) return;
        if (snapshot != null) {
          final restored = snapshot.replay;
          final cachedItems = restored.buildSortedRecords();
          final cachedCursor = snapshot.cursor;
          final cachedComplete =
              snapshot.complete &&
              cachedCursor != null &&
              cachedCursor.isNotEmpty;
          _replay = restored;
          _deletedWatermarks = restored.deletedWatermarks;
          _items
            ..clear()
            ..addAll(cachedItems);
          _cursor = cachedCursor;
          _historyComplete = cachedComplete;
          _initialLoading = false;
          _notify();
          hasDisplayedData = cachedItems.isNotEmpty;
          if (cachedCursor != null && cachedCursor.isNotEmpty) {
            // 有断点：只拉游标之后的增量分页，通常一页以内就能结束。
            syncReplay = restored.fork();
            startCursor = cachedCursor;
          } else {
            // 缓存没有可用断点（例如末页未返回 bp）：重新全量同步。
            // 基于已缓存的重放结果继续重放完整日志（重放按 ot/墓碑幂等），
            // 保留已有删除水位与墓碑信息，避免丢掉本地状态。
            syncReplay = restored.fork();
            startCursor = null;
          }
        }
      }
      // 非刷新路径下让 _replay 直接跟踪本次同步中的重放状态：同步中途失败后
      // 重试可从最后保存的游标续拉，而不会丢掉已拉取的分页（刷新路径仍基于
      // 已提交的 _replay 副本执行，失败时丢弃副本）。
      final syncTracksReplay = !fromRefresh;
      if (syncTracksReplay) _replay = syncReplay;
      final initialWatermarks = Map<int, int>.of(_deletedWatermarks);
      // 以本次同步的起点作为“已落盘基准”：无变化时跳过整份编码/写盘；
      // 若磁盘上残留上次失败尝试的更新进度，本次任何变化都会与基准不同而重写。
      _persistedRevision = syncReplay.revision;
      _persistedCursor = startCursor;
      _persistedComplete = _historyComplete;
      final outcome = await _syncPages(
        syncReplay,
        serial: serial,
        startCursor: startCursor,
        onProgress: (cursor, hasMore) {
          lastProgressCursor = cursor;
          if (syncTracksReplay) _cursor = cursor;
          // 同步期间发生的本地删除先并入再落盘，避免中途被杀后缓存回退到
          // 删除前的旧快照。
          _mergeLocalDeletions(syncReplay, initialWatermarks);
          _persistSnapshot(syncReplay, cursor, complete: !hasMore);
          // 无缓存首屏：第一页返回后先展示已同步部分，避免长历史整段同步
          // 期间页面一直空白（对齐上游 .NET 的冷启动第一页预览）。
          if (!previewShown &&
              !fromRefresh &&
              !hasDisplayedData &&
              !_disposed &&
              serial == _requestSerial) {
            final preview = syncReplay.buildSortedRecords();
            if (preview.isNotEmpty) {
              previewShown = true;
              hasDisplayedData = true;
              _replay = syncReplay;
              _deletedWatermarks = syncReplay.deletedWatermarks;
              _items
                ..clear()
                ..addAll(preview);
              _cursor = cursor;
              _historyComplete = false;
              _initialLoading = false;
              _notify();
            }
          }
        },
      );
      if (_disposed || serial != _requestSerial || outcome == null) return;
      _mergeLocalDeletions(syncReplay, initialWatermarks);
      _replay = syncReplay;
      _deletedWatermarks = syncReplay.deletedWatermarks;
      _initialLoading = false;
      _refreshing = false;
      _syncing = false;
      _initialError = null;
      _loadMoreError = null;
      _items
        ..clear()
        ..addAll(syncReplay.buildSortedRecords());
      _cursor = outcome.cursor;
      _hasMore = outcome.hasMore;
      _historyComplete = !outcome.hasMore;
      _notify();
      _persistSnapshot(
        syncReplay,
        outcome.cursor,
        force: true,
        complete: !outcome.hasMore,
      );
    } catch (error) {
      if (_disposed || serial != _requestSerial) return;
      if (error is StateError) {
        // 游标卡死/成环：本地断点不可再信，清掉缓存并把重试退化为全量同步。
        _cursor = null;
        _historyComplete = false;
        _persistedRevision = 0;
        _persistedCursor = null;
        _persistedComplete = false;
        unawaited(_clearCacheQuietly(accountKey));
      } else if (lastProgressCursor != null) {
        // 失败前已拉到的分页也强制落盘，避免这次失败把进度退回上一个节流点。
        _persistSnapshot(
          syncReplay,
          lastProgressCursor,
          force: true,
          complete: false,
        );
      }
      if (_items.isNotEmpty || hasDisplayedData) {
        _initialLoading = false;
        _refreshing = false;
        _syncing = false;
        _loadMoreError = error;
        _notify();
        // 已有缓存/列表时不清空内容，只提示本次同步失败并保留底部重试入口。
        onTransientError?.call(error);
      } else {
        _initialLoading = false;
        _refreshing = false;
        _syncing = false;
        _initialError = error;
        _notify();
      }
    }
  }

  /// 从 [startCursor] 起沿 `bp` 向更新方向连续拉取分页并重放。
  ///
  /// 返回同步后的游标与是否还有剩余分页；请求代次变化或组件卸载时返回 null。
  /// 游标不前进或成环时抛出错误（避免死循环，也避免把不完整历史当完整列表），
  /// 由调用方展示失败态/重试。
  Future<({String? cursor, bool hasMore})?> _syncPages(
    CloudHistoryReplay replay, {
    required int serial,
    required String? startCursor,
    void Function(String? cursor, bool hasMore)? onProgress,
  }) async {
    var cursor = startCursor;
    var lastNonNullCursor = startCursor != null && startCursor.isNotEmpty
        ? startCursor
        : null;
    final seenCursors = <String>{
      if (startCursor != null && startCursor.isNotEmpty) startCursor,
    };
    var fetched = 0;
    while (fetched < _maxSyncPagesPerRun) {
      final page = await api.youthPlayHistory(
        bp: cursor,
        deviceType: _deviceType,
      );
      if (_disposed || serial != _requestSerial) return null;
      replay.applyPage(page.items);
      fetched++;
      final next = page.cursor;
      final hasMore = page.hasMore && next != null && next.isNotEmpty;
      if (hasMore) {
        if (!seenCursors.add(next)) {
          // 游标不前进/成环时若静默当作“已到末尾”，会把不完整的历史伪装成
          // 完整列表；抛出错误交给页面展示失败态与重试。
          throw StateError('云端历史分页游标未前进');
        }
        lastNonNullCursor = next;
        cursor = next;
      } else if (next != null && next.isNotEmpty) {
        lastNonNullCursor = next;
      }
      // 保存可续传的断点：始终用最近一次非空游标，末页未返回 bp 时保留上一个
      // 游标（下次重拉末页，重放去重，不会漏数据也不会触发全量重拉）。
      onProgress?.call(lastNonNullCursor, hasMore);
      if (!hasMore) return (cursor: lastNonNullCursor, hasMore: false);
    }
    // 达到单次同步页数上限：保留游标，让用户可继续拉取剩余的（更新的）分页。
    return (cursor: lastNonNullCursor, hasMore: true);
  }

  /// 同步期间用户仍可能对旧列表执行删除。把新增或变新的本地删除水位合并进
  /// 本次重放结果，避免刚删除的记录被同步拉回的旧快照复活。
  void _mergeLocalDeletions(
    CloudHistoryReplay replay,
    Map<int, int> initialWatermarks,
  ) {
    for (final entry in _deletedWatermarks.entries) {
      if (initialWatermarks[entry.key] == entry.value) continue;
      replay.applyLocalDeletion(entry.key, entry.value);
    }
  }

  Future<void> loadMore() async {
    final cursor = _cursor;
    if (_initialLoading ||
        _refreshing ||
        _syncing ||
        _loadingMore ||
        !_hasMore ||
        cursor == null ||
        cursor.isEmpty) {
      return;
    }
    final serial = _requestSerial;
    final initialWatermarks = Map<int, int>.of(_deletedWatermarks);
    _loadingMore = true;
    _loadMoreError = null;
    _notify();
    // 增量同步基于副本执行，失败时丢弃，避免污染当前展示与重试状态。
    final replay = _replay.fork();
    _persistedRevision = replay.revision;
    _persistedCursor = cursor;
    _persistedComplete = _historyComplete;
    String? lastProgressCursor;
    try {
      final outcome = await _syncPages(
        replay,
        serial: serial,
        startCursor: cursor,
        onProgress: (nextCursor, hasMore) {
          lastProgressCursor = nextCursor;
          _mergeLocalDeletions(replay, initialWatermarks);
          _persistSnapshot(replay, nextCursor, complete: !hasMore);
        },
      );
      if (_disposed || serial != _requestSerial || outcome == null) return;
      _mergeLocalDeletions(replay, initialWatermarks);
      _replay = replay;
      _deletedWatermarks = replay.deletedWatermarks;
      _loadingMore = false;
      _loadMoreError = null;
      _items
        ..clear()
        ..addAll(replay.buildSortedRecords());
      _cursor = outcome.cursor;
      _hasMore = outcome.hasMore;
      _historyComplete = !outcome.hasMore;
      _notify();
      _persistSnapshot(
        replay,
        outcome.cursor,
        force: true,
        complete: !outcome.hasMore,
      );
    } catch (error) {
      if (_disposed || serial != _requestSerial) return;
      if (error is StateError) {
        _cursor = null;
        _hasMore = false;
        _historyComplete = false;
        _persistedRevision = 0;
        _persistedCursor = null;
        _persistedComplete = false;
        unawaited(_clearCacheQuietly(accountKey));
      } else if (lastProgressCursor != null && lastProgressCursor != cursor) {
        // 失败前已拉到的分页也落盘，避免进度退回上一个节流点。
        _mergeLocalDeletions(replay, initialWatermarks);
        _persistSnapshot(
          replay,
          lastProgressCursor,
          force: true,
          complete: false,
        );
      }
      _loadingMore = false;
      _loadMoreError = error;
      _notify();
    }
  }

  /// 底部「重试」统一入口：还能按游标继续就续拉分页，否则重新同步（有缓存
  /// 时仍会从断点增量开始，不会无故重拉全量）。
  Future<void> retrySync() async {
    if (_hasMore && (_cursor?.isNotEmpty ?? false)) {
      await loadMore();
      return;
    }
    await _loadFirstPage(fromRefresh: _items.isNotEmpty);
  }

  /// 删除前已由页面确认；这里只负责请求接口并更新本地状态。
  Future<CloudHistoryDeleteOutcome> deleteRecord(
    CloudPlayHistoryItem item,
  ) async {
    final mixSongId = CloudHistoryReplay.effectiveMixSongId(item);
    if (mixSongId == null) return const CloudHistoryDeleteOutcome.skipped();
    final identity = _identityEpoch;
    final key = itemKey(item);
    if (_deletingKeys.contains(key)) {
      return const CloudHistoryDeleteOutcome.skipped();
    }
    _deletingKeys.add(key);
    _notify();
    // `ot` 是操作时间：删除墓碑取当前秒，而不是原记录的播放时间。服务端会把
    // 墓碑的 `ot` 原样存下，传旧时间会让墓碑排在此前已播放记录之前，也无法
    // 拦截删除前产生的旧快照。若记录时间比本机时钟还晚（设备时钟偏慢），则
    // 至少取记录时间，确保刚确认删除的本地行能立即移除。
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final operatedAt = item.playedAtUnixSeconds > nowSeconds
        ? item.playedAtUnixSeconds
        : nowSeconds;
    try {
      final result = await api.removeYouthPlayHistory(
        '$mixSongId',
        operatedAt: operatedAt,
      );
      if (_disposed || identity != _identityEpoch) {
        return const CloudHistoryDeleteOutcome.skipped();
      }
      if (!result.accepted) {
        _deletingKeys.remove(key);
        _notify();
        final message = result.errorMessage?.trim();
        return CloudHistoryDeleteOutcome.rejected(
          message != null && message.isNotEmpty ? message : '删除失败，请稍后重试',
        );
      }
      _deletingKeys.remove(key);
      _replay.applyLocalDeletion(mixSongId, operatedAt);
      _deletedWatermarks = _replay.deletedWatermarks;
      _items
        ..clear()
        ..addAll(_replay.buildSortedRecords());
      _notify();
      _persistSnapshot(_replay, _cursor, force: true);
      return const CloudHistoryDeleteOutcome.deleted();
    } catch (error) {
      if (_disposed || identity != _identityEpoch) {
        return const CloudHistoryDeleteOutcome.skipped();
      }
      _deletingKeys.remove(key);
      _notify();
      return CloudHistoryDeleteOutcome.failed(error);
    }
  }

  static String itemKey(CloudPlayHistoryItem item) {
    final key = CloudHistoryReplay.recordKey(item);
    if (key.isNotEmpty) return key;
    return 'raw:${item.playedAtUnixSeconds}:${item.info?.name ?? ''}';
  }
}
