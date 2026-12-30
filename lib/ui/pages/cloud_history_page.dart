import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../../services/cloud_history_cache.dart';
import '../../services/cloud_history_replay.dart';
import '../../services/music_api.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import '../player/song_tap_handler.dart';
import '../widgets/app_dialog.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_section.dart';
import '../widgets/artwork.dart';
import '../widgets/toast.dart';
import 'login_page.dart';

/// 云端播放记录 / 听歌时光机：
/// 登录后按时间回顾酷狗账号云端播放历史（概念版 `/youth/playhistory`）。
///
/// - 同步与日志重放：云端接口按 `ot` 从旧到新返回，且 `bp` 游标向“更新”方向
///   翻页；经 [CloudHistoryReplay] 处理 `op=0` 墓碑、跨页去重与旧快照防复活，
///   并按播放时间（`ot`）倒序展示。接口没有反向游标，想看到最新记录必须走到
///   日志末尾，因此页面把重放结果与断点游标按账号缓存到本地
///   （[CloudHistoryCache]）：再次打开先立即展示缓存，只从保存的游标往后拉
///   增量分页（通常一次请求以内）；首次/换端后的全量同步分页拉取并持续保存
///   进度，中断后可从断点续传；
/// - 单次同步最多连续拉取 [_maxSyncPagesPerRun] 页，超出时保留「继续同步更新
///   记录」入口，避免异常游标导致死循环；
/// - 支持下拉刷新与删除云端记录（删除前确认，成功后本地移除）；
/// - 未登录展示登录引导；登录/切号后重新加载并丢弃旧响应。
class CloudHistoryPage extends StatefulWidget {
  const CloudHistoryPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    this.loginPageBuilder,
    this.cache,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 本地同步缓存；不传时使用单实例内存缓存（测试/独立实例）。生产入口
  /// 注入共享文件缓存 [CloudHistoryCache.shared]，跨页面/重启保留同步结果。
  final CloudHistoryCache? cache;

  /// 自定义登录页构建（默认打开 [LoginPage]；测试可注入替身）。
  final WidgetBuilder? loginPageBuilder;

  @override
  State<CloudHistoryPage> createState() => _CloudHistoryPageState();
}

class _CloudHistoryPageState extends State<CloudHistoryPage> {
  static const int _deviceType = 1;
  static const int _maxSyncPagesPerRun = 200;
  // 首次全量同步时整份快照会随记录数增大，节流过密会放大编码/写盘开销；
  // 3 秒一次在“中途退出可续传”与“写放大”之间取平衡（最多重拉几页）。
  static const Duration _persistInterval = Duration(seconds: 3);

  final List<CloudPlayHistoryItem> _items = <CloudPlayHistoryItem>[];
  final Set<String> _deletingKeys = <String>{};
  CloudHistoryReplay _replay = CloudHistoryReplay();
  late final CloudHistoryCache _cache;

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

  @override
  void initState() {
    super.initState();
    _cache = widget.cache ?? MemoryCloudHistoryCache();
    _lastLoggedIn = _authIsLoggedIn();
    _lastUserId = _authUserId();
    _lastRevision = _authIdentityRevision();
    widget.auth.addListener(_onAuthChanged);
    if (_lastLoggedIn) {
      unawaited(_loadFirstPage());
    }
  }

  @override
  void dispose() {
    widget.auth.removeListener(_onAuthChanged);
    super.dispose();
  }

  /// 防御式读取登录态：部分测试 Fake 未实现 [AuthController.isLoggedIn]。
  bool _authIsLoggedIn() {
    try {
      return widget.auth.isLoggedIn;
    } catch (_) {
      return false;
    }
  }

  String? _authUserId() {
    try {
      return widget.auth.currentUserId;
    } catch (_) {
      return null;
    }
  }

  int? _authIdentityRevision() {
    try {
      return widget.auth.identityRevision;
    } catch (_) {
      return null;
    }
  }

  /// 本地缓存按账号隔离；拿不到稳定账号 ID 时退回单槽（与登录态守卫一致，
  /// 真实登录成功后 currentUserId 会立即可用）。
  String get _accountKey {
    final userId = _authUserId()?.trim();
    return userId == null || userId.isEmpty ? 'default' : userId;
  }

  Future<void> _saveCacheQuietly(
    String accountKey,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _cache.save(accountKey, payload);
    } catch (error) {
      debugPrint('[时音][cloud-history] 保存同步缓存失败（忽略）: $error');
    }
  }

  Future<void> _clearCacheQuietly(String accountKey) async {
    try {
      await _cache.clear(accountKey);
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
    unawaited(_saveCacheQuietly(_accountKey, payload));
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
    if (!mounted) return;
    setState(() {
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
    });
    _lastPersistAt = DateTime.fromMillisecondsSinceEpoch(0);
    _persistedRevision = 0;
    _persistedCursor = null;
    _persistedComplete = false;
    if (loggedIn) {
      unawaited(_loadFirstPage());
    }
  }

  Future<void> _goLogin() async {
    final wasLoggedIn = _authIsLoggedIn();
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) =>
            widget.loginPageBuilder?.call(context) ??
            LoginPage(auth: widget.auth, api: widget.api),
      ),
    );
    if (!mounted) return;
    // 登录成功时登录页会自动 pop(true)，且登录态变化通常已由 auth 监听
    // 触发 _onAuthChanged → _loadFirstPage（同时会更新 _lastLoggedIn）。
    // 仅当返回后由未登录变为已登录、且监听尚未处理该变化（例如测试替身
    // 只改状态不 notify）时才补一次首屏加载，避免重复请求。
    if (_authIsLoggedIn() && !wasLoggedIn && !_lastLoggedIn) {
      _lastLoggedIn = true;
      _lastUserId = _authUserId();
      _lastRevision = _authIdentityRevision();
      unawaited(_loadFirstPage());
    }
  }

  Future<void> _refresh() async {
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
    final accountKey = _accountKey;
    setState(() {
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
    });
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
          snapshot = await _cache.load(accountKey);
        } catch (error) {
          debugPrint('[时音][cloud-history] 读取同步缓存失败（按无缓存处理）: $error');
          snapshot = null;
        }
        if (!mounted || serial != _requestSerial) return;
        if (snapshot != null) {
          final restored = snapshot.replay;
          final cachedItems = restored.buildSortedRecords();
          final cachedCursor = snapshot.cursor;
          final cachedComplete =
              snapshot.complete &&
              cachedCursor != null &&
              cachedCursor.isNotEmpty;
          setState(() {
            _replay = restored;
            _deletedWatermarks = restored.deletedWatermarks;
            _items
              ..clear()
              ..addAll(cachedItems);
            _cursor = cachedCursor;
            _historyComplete = cachedComplete;
            _initialLoading = false;
          });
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
              mounted &&
              serial == _requestSerial) {
            final preview = syncReplay.buildSortedRecords();
            if (preview.isNotEmpty) {
              previewShown = true;
              hasDisplayedData = true;
              setState(() {
                _replay = syncReplay;
                _deletedWatermarks = syncReplay.deletedWatermarks;
                _items
                  ..clear()
                  ..addAll(preview);
                _cursor = cursor;
                _historyComplete = false;
                _initialLoading = false;
              });
            }
          }
        },
      );
      if (!mounted || serial != _requestSerial || outcome == null) return;
      _mergeLocalDeletions(syncReplay, initialWatermarks);
      setState(() {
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
      });
      _persistSnapshot(
        syncReplay,
        outcome.cursor,
        force: true,
        complete: !outcome.hasMore,
      );
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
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
        setState(() {
          _initialLoading = false;
          _refreshing = false;
          _syncing = false;
          _loadMoreError = error;
        });
        // 已有缓存/列表时不清空内容，只提示本次同步失败并保留底部重试入口。
        Toast.error(friendlyServiceErrorMessage(error));
      } else {
        setState(() {
          _initialLoading = false;
          _refreshing = false;
          _syncing = false;
          _initialError = error;
        });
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
      final page = await widget.api.youthPlayHistory(
        bp: cursor,
        deviceType: _deviceType,
      );
      if (!mounted || serial != _requestSerial) return null;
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

  Future<void> _loadMore() async {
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
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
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
      if (!mounted || serial != _requestSerial || outcome == null) return;
      _mergeLocalDeletions(replay, initialWatermarks);
      setState(() {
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
      });
      _persistSnapshot(
        replay,
        outcome.cursor,
        force: true,
        complete: !outcome.hasMore,
      );
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      if (error is StateError) {
        _cursor = null;
        _hasMore = false;
        _historyComplete = false;
        _persistedRevision = 0;
        _persistedCursor = null;
        _persistedComplete = false;
        unawaited(_clearCacheQuietly(_accountKey));
      } else if (lastProgressCursor != null &&
          lastProgressCursor != cursor) {
        // 失败前已拉到的分页也落盘，避免进度退回上一个节流点。
        _mergeLocalDeletions(replay, initialWatermarks);
        _persistSnapshot(
          replay,
          lastProgressCursor,
          force: true,
          complete: false,
        );
      }
      setState(() {
        _loadingMore = false;
        _loadMoreError = error;
      });
    }
  }

  /// 底部「重试」统一入口：还能按游标继续就续拉分页，否则重新同步（有缓存
  /// 时仍会从断点增量开始，不会无故重拉全量）。
  Future<void> _retrySync() async {
    if (_hasMore && (_cursor?.isNotEmpty ?? false)) {
      await _loadMore();
      return;
    }
    await _loadFirstPage(fromRefresh: _items.isNotEmpty);
  }

  Future<void> _deleteItem(CloudPlayHistoryItem item) async {
    final mixSongId = item.mixSongId;
    if (mixSongId == null) return;
    final identity = _identityEpoch;
    final key = _itemKey(item);
    if (_deletingKeys.contains(key)) return;
    final name = item.info?.name.trim();
    final confirmed = await showAppConfirmDialog(
      context,
      title: '删除播放记录',
      message: name != null && name.isNotEmpty
          ? '确定要删除「$name」的云端播放记录吗？删除后将不再出现在云端历史中。'
          : '确定要删除这条云端播放记录吗？删除后将不再出现在云端历史中。',
      confirmText: '删除',
    );
    if (!confirmed || !mounted || identity != _identityEpoch) return;
    if (_deletingKeys.contains(key)) return;
    setState(() => _deletingKeys.add(key));
    // `ot` 是操作时间：删除墓碑取当前秒，而不是原记录的播放时间。服务端会把
    // 墓碑的 `ot` 原样存下，传旧时间会让墓碑排在此前已播放记录之前，也无法
    // 拦截删除前产生的旧快照。若记录时间比本机时钟还晚（设备时钟偏慢），则
    // 至少取记录时间，确保刚确认删除的本地行能立即移除。
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final operatedAt = item.playedAtUnixSeconds > nowSeconds
        ? item.playedAtUnixSeconds
        : nowSeconds;
    try {
      final result = await widget.api.removeYouthPlayHistory(
        '$mixSongId',
        operatedAt: operatedAt,
      );
      if (!mounted || identity != _identityEpoch) return;
      if (!result.accepted) {
        setState(() => _deletingKeys.remove(key));
        final message = result.errorMessage?.trim();
        Toast.error(
          message != null && message.isNotEmpty ? message : '删除失败，请稍后重试',
        );
        return;
      }
      setState(() {
        _deletingKeys.remove(key);
        _replay.applyLocalDeletion(mixSongId, operatedAt);
        _deletedWatermarks = _replay.deletedWatermarks;
        _items
          ..clear()
          ..addAll(_replay.buildSortedRecords());
      });
      _persistSnapshot(_replay, _cursor, force: true);
      Toast.success('已删除播放记录');
    } catch (error) {
      if (!mounted || identity != _identityEpoch) return;
      setState(() => _deletingKeys.remove(key));
      Toast.error(friendlyServiceErrorMessage(error));
    }
  }

  static String _itemKey(CloudPlayHistoryItem item) {
    final key = CloudHistoryReplay.recordKey(item);
    if (key.isNotEmpty) return key;
    return 'raw:${item.playedAtUnixSeconds}:${item.info?.name ?? ''}';
  }

  static DateTime? _playedAt(int raw) {
    if (raw <= 0) return null;
    final ms = raw > 100000000000 ? raw : raw * 1000;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  static String? _dayLabel(int raw) {
    final time = _playedAt(raw);
    if (time == null) return null;
    return '${time.year}年${time.month}月${time.day}日';
  }

  static String _subtitle(CloudPlayHistoryItem item) {
    final parts = <String>[];
    final singer = item.info?.singerText.trim();
    if (singer != null && singer.isNotEmpty) parts.add(singer);
    final time = _playedAt(item.playedAtUnixSeconds);
    if (time != null) {
      parts.add(
        '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}',
      );
    }
    final durationMs = item.info?.durationMs;
    if (durationMs != null && durationMs > 0) {
      final totalSeconds = durationMs ~/ 1000;
      final hours = totalSeconds ~/ 3600;
      final minutes = (totalSeconds % 3600) ~/ 60;
      final seconds = totalSeconds % 60;
      final mm = minutes.toString().padLeft(hours > 0 ? 2 : 1, '0');
      final ss = seconds.toString().padLeft(2, '0');
      parts.add(hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss');
    }
    if (item.playCount > 1) parts.add('播放${item.playCount}次');
    return parts.isEmpty ? '未知歌手' : parts.join(' · ');
  }

  /// 将云端记录映射为可播放的 [Song]；缺少 hash 或歌曲信息时不可播放。
  static Song? _songFor(CloudPlayHistoryItem item) {
    final info = item.info;
    if (info == null) return null;
    final hash = info.hash.trim();
    if (hash.isEmpty) return null;
    final mixSongId = info.mixSongId ?? item.mixSongId;
    final audioId = info.audioId?.trim();
    final id =
        mixSongId?.toString() ??
        (audioId != null && audioId.isNotEmpty ? audioId : hash);
    final artists = <ArtistRef>[
      for (final singer in info.singers)
        if (singer.name.trim().isNotEmpty)
          ArtistRef(
            id: singer.id,
            name: singer.name,
            avatarUrl: singer.singerPic,
          ),
    ];
    return Song(
      id: id,
      title: info.name,
      artist: info.singerText,
      hash: hash,
      albumId: info.albumId,
      albumAudioId:
          mixSongId?.toString() ??
          (audioId != null && audioId.isNotEmpty ? audioId : null),
      albumName: info.albumName,
      coverUrl: info.cover,
      duration: info.durationMs != null && info.durationMs! > 0
          ? Duration(milliseconds: info.durationMs!)
          : null,
      artists: artists,
    );
  }

  void _play(CloudPlayHistoryItem item, Song song) {
    if (openPlayerIfSameSong(
      context,
      player: widget.player,
      auth: widget.auth,
      song: song,
    )) {
      return;
    }
    final queue = <Song>[];
    for (final other in _items) {
      final mapped = _songFor(other);
      if (mapped != null) queue.add(mapped);
    }
    if (!queue.any((s) => s.hash == song.hash && s.id == song.id)) {
      queue.add(song);
    }
    unawaited(widget.player.playSong(song, queue: queue));
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _authIsLoggedIn();
    return Scaffold(
      appBar: AppBar(
        title: const Text('云端播放记录'),
        actions: [
          if (loggedIn)
            IconButton(
              tooltip: '刷新',
              onPressed: _initialLoading || _refreshing || _syncing
                  ? null
                  : _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: AdaptiveContentPadding(
        child: loggedIn
            ? _buildLoggedInBody(context)
            : _buildLoginGuide(context),
      ),
    );
  }

  Widget _buildLoginGuide(BuildContext context) {
    return AppEmptyState(
      icon: Icons.cloud_outlined,
      title: '登录后查看云端播放记录',
      subtitle: '登录酷狗账号后，可在这里按时间回顾云端同步的听歌足迹',
      action: FilledButton.tonalIcon(
        onPressed: _goLogin,
        icon: const Icon(Icons.login_rounded),
        label: const Text('去登录'),
      ),
    );
  }

  Widget _buildLoggedInBody(BuildContext context) {
    if (_initialLoading ||
        (_syncing && _items.isEmpty && _initialError == null)) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _initialError;
    if (error != null) {
      return AppErrorView(
        message: friendlyServiceErrorMessage(error),
        onRetry: _loadFirstPage,
      );
    }
    if (_items.isEmpty && !_hasMore) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: AppEmptyState(
                  icon: Icons.cloud_done_outlined,
                  title: '云端还没有听歌记录',
                  subtitle: '用同一酷狗账号听歌并开启「同步播放记录」后，这里会出现你的听歌足迹',
                  action: FilledButton.tonalIcon(
                    onPressed: () => unawaited(_refresh()),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('刷新'),
                  ),
                ),
              ),
            );
          },
        ),
      );
    }
    final entries = _buildListEntries();
    final list = RefreshIndicator(
      onRefresh: _refresh,
      // 全部分页同步完成后记录可能很多，用 builder 按需构建行，避免一次性
      // 创建所有子 Widget。
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.lg,
          AppSpacing.xl * 2 + MediaQuery.paddingOf(context).bottom,
        ),
        itemCount: entries.length,
        itemBuilder: (context, index) => entries[index](context),
      ),
    );
    if (!_syncing) return list;
    // 先展示缓存/已有列表，同步在后台进行时在顶部给出进度与语义提示：
    // 完整缓存只差最新记录时提示“正在同步最新记录”；首次全量同步或中断续传
    // 只显示到较早部分时必须明确告知，避免把最旧一页误当成全部历史。
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        const LinearProgressIndicator(minHeight: 2),
        Container(
          width: double.infinity,
          color: colorScheme.surfaceContainerHighest,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.sm,
          ),
          child: Text(
            _historyComplete
                ? '正在同步最新记录…'
                : '正在加载完整播放记录，当前显示的是较早记录，完成后会显示最新记录',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ),
        Expanded(child: list),
      ],
    );
  }

  List<Widget Function(BuildContext)> _buildListEntries() {
    final entries = <Widget Function(BuildContext)>[];
    String? lastDay;
    for (final item in _items) {
      final day = _dayLabel(item.playedAtUnixSeconds);
      if (day != null && day != lastDay) {
        if (entries.isNotEmpty) {
          entries.add((_) => const SizedBox(height: AppSpacing.lg));
        }
        entries.add(
          (_) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
            child: AppSectionHeader(title: day),
          ),
        );
        entries.add((_) => const SizedBox(height: AppSpacing.xs));
        lastDay = day;
      }
      final key = _itemKey(item);
      entries.add((context) {
        final song = _songFor(item);
        return _CloudHistoryRow(
          item: item,
          subtitle: _subtitle(item),
          playable: song != null,
          deleting: _deletingKeys.contains(key),
          onTap: song == null ? null : () => _play(item, song),
          onDelete: item.mixSongId == null ? null : () => _deleteItem(item),
        );
      });
    }
    entries.add(_buildFooter);
    return entries;
  }

  Widget _buildFooter(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '继续同步失败',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: () => unawaited(_retrySync()),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_syncing) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: Text(
            '正在同步中…',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: OutlinedButton(
            onPressed: _loadMore,
            child: const Text('继续同步更新记录'),
          ),
        ),
      );
    }
    if (_items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Center(
        child: Text(
          '没有更多记录了',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _CloudHistoryRow extends StatelessWidget {
  const _CloudHistoryRow({
    required this.item,
    required this.subtitle,
    required this.playable,
    required this.deleting,
    this.onTap,
    this.onDelete,
  });

  final CloudPlayHistoryItem item;
  final String subtitle;
  final bool playable;
  final bool deleting;
  final VoidCallback? onTap;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final info = item.info;
    final rawTitle = info?.name.trim();
    final title = rawTitle != null && rawTitle.isNotEmpty ? rawTitle : '未知歌曲';
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xs,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: [
              Opacity(
                opacity: playable ? 1 : 0.55,
                child: Artwork(
                  url: info?.cover,
                  size: 46,
                  borderRadius: AppRadius.sm,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              IconButton(
                tooltip: '删除记录',
                onPressed: onDelete == null || deleting ? null : onDelete,
                icon: deleting
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colorScheme.primary,
                        ),
                      )
                    : const Icon(Icons.delete_outline_rounded),
                color: colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
