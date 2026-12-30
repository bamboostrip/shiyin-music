import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/cloud_history_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../../services/cloud_history_cache.dart';
import '../../services/cloud_history_replay.dart';
import '../../services/music_api.dart';
import '../../services/playback_history_service.dart';
import '../../services/playback_report_service.dart';
import '../../services/playback_stats_service.dart';
import '../player/song_tap_handler.dart';
import '../widgets/app_dialog.dart';
import '../widgets/app_feedback.dart';
import '../widgets/artwork.dart';
import '../widgets/cover_play_overlay.dart';
import '../widgets/desktop_anchored_menu.dart';
import '../widgets/song_action_sheets.dart';
import '../widgets/toast.dart';
import 'artist_detail_page.dart';
import 'cloud_history_format.dart';
import 'login_page.dart';

/// 时间范围筛选项。
enum _HistoryRange { week, month, year, all }

/// 来源筛选项。
enum _HistorySource { all, local, cloud }

/// 页面视图：播放记录 / 听歌统计。
enum _HistoryView { records, stats }

/// PC 端专属「播放历史」页。
///
/// 与移动端 [PlaybackHistoryPage] 不同：本页只在桌面 Shell 的侧栏入口出现，
/// 采用 PC 宽屏布局——顶部统计胶囊与操作按钮、播放记录/听歌统计切换、
/// 来源与时间筛选、统计条与按天分组的播放记录列表。
///
/// 数据复用与移动端相同的 [PlaybackHistoryService] / [CloudHistoryController]：
/// - 「全部」把本机历史与云端播放记录按歌曲合并去重，时间取较新的一次；
/// - 「本机」只显示保存在本机的记录；
/// - 「云端」显示酷狗账号的云端播放记录（未登录时给出登录引导）；
/// - 「同步本地到云端」只上传云端缺失或更旧的在线歌曲。
class DesktopPlaybackHistoryPage extends StatefulWidget {
  const DesktopPlaybackHistoryPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    this.cloudCache,
    this.loginPageBuilder,
    this.activationRevision,
    this.isActive,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 云端同步缓存；不传时使用共享文件缓存（生产入口）。
  final CloudHistoryCache? cloudCache;

  /// 自定义登录页构建（默认打开 [LoginPage]；测试可注入替身）。
  final WidgetBuilder? loginPageBuilder;

  /// 桌面保活栈（LazyIndexedStack）专用：分区切换的修订号通知。
  ///
  /// 页面被保活时 State 不会重建，切回本分区需要靠它重新读取本机历史/统计；
  /// 若已被 LRU 淘汰则重建走 initState 的加载路径。
  final ValueListenable<int>? activationRevision;

  /// 配合 [activationRevision]：修订号变化时返回 true 表示本页正成为当前分区。
  final bool Function()? isActive;

  @override
  State<DesktopPlaybackHistoryPage> createState() =>
      _DesktopPlaybackHistoryPageState();
}

class _DesktopPlaybackHistoryPageState
    extends State<DesktopPlaybackHistoryPage> {
  late final CloudHistoryController _cloud;
  final ScrollController _scrollController = ScrollController();

  List<PlaybackHistoryEntry> _localEntries = const <PlaybackHistoryEntry>[];
  bool _localLoading = true;
  Object? _localError;
  int _localLoadSerial = 0;
  PlaybackStats _stats = const PlaybackStats();
  Object? _statsError;
  Timer? _reloadDebounce;
  String? _lastPlayerSongKey;
  bool _lastPlayerPlaying = false;

  _HistoryView _view = _HistoryView.records;
  _HistorySource _source = _HistorySource.all;
  _HistoryRange _range = _HistoryRange.all;

  bool _uploading = false;
  bool _clearingLocal = false;
  String? _deletingKey;

  /// 键盘/鼠标单击选中的行（PC 列表惯例：单击选中、双击播放）。
  String? _selectedKey;
  DateTime? _cloudUpdatedAt;
  bool _wasCloudSyncing = false;
  bool _wasCloudLoadingMore = false;

  @override
  void initState() {
    super.initState();
    _cloud = CloudHistoryController(
      api: widget.api,
      auth: widget.auth,
      cache: widget.cloudCache ?? CloudHistoryCache.shared,
      onTransientError: (error) {
        if (mounted) Toast.error(friendlyServiceErrorMessage(error));
      },
    );
    _cloud.addListener(_onCloudChanged);
    _wasCloudSyncing = _cloud.syncing;
    unawaited(_cloud.start());
    unawaited(_loadLocal());
    unawaited(_loadStats());
    try {
      widget.player.addListener(_onPlayerChanged);
    } catch (_) {}
    _lastPlayerSongKey = _currentSongKey();
    _lastPlayerPlaying = widget.player.isPlaying;
    widget.activationRevision?.addListener(_onActivationRevision);
  }

  @override
  void didUpdateWidget(covariant DesktopPlaybackHistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activationRevision != widget.activationRevision) {
      oldWidget.activationRevision?.removeListener(_onActivationRevision);
      widget.activationRevision?.addListener(_onActivationRevision);
    }
  }

  @override
  void dispose() {
    widget.activationRevision?.removeListener(_onActivationRevision);
    _reloadDebounce?.cancel();
    try {
      widget.player.removeListener(_onPlayerChanged);
    } catch (_) {}
    _cloud.removeListener(_onCloudChanged);
    _cloud.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onCloudChanged() {
    final syncing = _cloud.syncing;
    final loadingMore = _cloud.loadingMore;
    final failed = _cloud.initialError != null || _cloud.loadMoreError != null;
    if (((_wasCloudSyncing && !syncing) ||
            (_wasCloudLoadingMore && !loadingMore)) &&
        !failed) {
      _cloudUpdatedAt = DateTime.now();
    }
    _wasCloudSyncing = syncing;
    _wasCloudLoadingMore = loadingMore;
    if (mounted) setState(() {});
  }

  String? _currentSongKey() {
    final song = widget.player.currentSong;
    if (song == null) return null;
    return song.hash.isNotEmpty ? 'h:${song.hash}' : 'i:${song.id}';
  }

  void _scheduleRefreshLocal() {
    _reloadDebounce?.cancel();
    _reloadDebounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      unawaited(_loadLocal());
      unawaited(_loadStats());
    });
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    final key = _currentSongKey();
    final playing = widget.player.isPlaying;
    // 起播成功/切歌后播放器才写入本机历史；等写入落盘后重新读取，避免
    // 页面保活时列表、统计与上传快照一直停留在进入页面那一刻。
    if (key != _lastPlayerSongKey || (playing && !_lastPlayerPlaying)) {
      _lastPlayerSongKey = key;
      _lastPlayerPlaying = playing;
      _scheduleRefreshLocal();
    } else {
      _lastPlayerPlaying = playing;
    }
    setState(() {});
  }

  void _onActivationRevision() {
    if (!(widget.isActive?.call() ?? false)) return;
    unawaited(_loadLocal());
    unawaited(_loadStats());
  }

  // ---- 数据加载 ----

  Future<void> _loadLocal() async {
    // 请求代次：切歌/清空/删除/切回分区可能同时触发多次读取，只采纳最新一次，
    // 避免较早的慢请求把新结果覆盖回去。
    final serial = ++_localLoadSerial;
    if (mounted) {
      setState(() {
        _localLoading = true;
        _localError = null;
      });
    }
    try {
      final entries = await widget.player.getPlaybackHistoryEntries(limit: 500);
      if (!mounted || serial != _localLoadSerial) return;
      setState(() {
        _localEntries = entries;
        _localLoading = false;
      });
    } catch (error) {
      if (!mounted || serial != _localLoadSerial) return;
      setState(() {
        _localError = error;
        _localLoading = false;
      });
    }
  }

  Future<void> _loadStats() async {
    try {
      final stats = await widget.player.getPlaybackStats();
      if (!mounted) return;
      setState(() {
        _stats = stats;
        _statsError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _statsError = error);
    }
  }

  Future<void> _refreshCloud() async {
    if (_cloud.refreshing || _cloud.syncing) return;
    if (!_cloud.isLoggedIn) {
      await _goLogin();
      return;
    }
    await _cloud.refresh();
  }

  Future<bool> _goLogin() async {
    final wasLoggedIn = _cloud.isLoggedIn;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) =>
            widget.loginPageBuilder?.call(context) ??
            LoginPage(auth: widget.auth, api: widget.api),
      ),
    );
    if (!mounted) return false;
    _cloud.handleAuthChanged();
    setState(() {});
    return !wasLoggedIn && _cloud.isLoggedIn;
  }

  // ---- 合并视图 ----

  String _localMergeKey(Song song, int index) {
    final mxid = PlaybackReportService.mixSongIdOf(song);
    if (mxid != null) return 'mxid:$mxid';
    final hash = song.hash.trim().toLowerCase();
    if (hash.isNotEmpty) return 'hash:$hash';
    return 'local:$index:${song.id}';
  }

  static DateTime? _later(DateTime? a, DateTime? b) {
    if (a == null) return b;
    if (b == null) return a;
    return b.isAfter(a) ? b : a;
  }

  static bool _isLater(DateTime? candidate, DateTime? current) {
    if (candidate == null) return false;
    if (current == null) return true;
    return candidate.isAfter(current);
  }

  List<_HistoryEntry> _sortHistoryEntries(
    List<_HistoryEntry> list,
    Map<String, int> order,
  ) {
    list.sort((a, b) {
      final aTime = a.playedAt;
      final bTime = b.playedAt;
      if (aTime != null && bTime != null) {
        final cmp = bTime.compareTo(aTime);
        if (cmp != 0) return cmp;
      } else if (aTime != null) {
        return -1;
      } else if (bTime != null) {
        return 1;
      }
      return (order[a.mergeKey] ?? 0).compareTo(order[b.mergeKey] ?? 0);
    });
    return list;
  }

  /// 云端列表里真正可展示的记录：重放层已经过滤墓碑，但缺少歌曲信息的记录
  /// 会被 `_cloudViews` 跳过。所有“云端 N 首”的计数都走这里，保证与列表
  /// 展示口径一致。
  List<CloudPlayHistoryItem> _cloudDisplayItems() {
    return <CloudPlayHistoryItem>[
      for (final item in _cloud.items)
        if (!item.isTombstone && cloudHistoryDisplaySong(item) != null) item,
    ];
  }

  /// 本机视图：同一首歌（同 mxid，或同 hash）的不同记录合并为一行，
  /// 但保留全部原始 hash 供删除——本机历史在切换音质等场景下可能留下
  /// 同曲不同 hash 的多条记录。
  List<_HistoryEntry> _localViews() {
    final byKey = <String, _HistoryEntry>{};
    final order = <String, int>{};
    for (var i = 0; i < _localEntries.length; i++) {
      final local = _localEntries[i];
      final key = _localMergeKey(local.song, i);
      final hash = local.song.hash.trim();
      final existing = byKey[key];
      if (existing == null) {
        byKey[key] = _HistoryEntry(
          mergeKey: key,
          song: local.song,
          playedAt: local.playedAt,
          fromLocal: true,
          fromCloud: false,
          localHashes: <String>{if (hash.isNotEmpty) hash},
        );
        order[key] = i;
        continue;
      }
      final newer = _isLater(local.playedAt, existing.playedAt);
      byKey[key] = _HistoryEntry(
        mergeKey: key,
        song: newer ? local.song : existing.song,
        playedAt: _later(existing.playedAt, local.playedAt),
        fromLocal: true,
        fromCloud: existing.fromCloud,
        localHashes: <String>{
          ...existing.localHashes,
          if (hash.isNotEmpty) hash,
        },
        cloudItems: existing.cloudItems,
      );
    }
    return _sortHistoryEntries(byKey.values.toList(), order);
  }

  List<_HistoryEntry> _cloudViews() {
    final byKey = <String, _HistoryEntry>{};
    final order = <String, int>{};
    for (final item in _cloudDisplayItems()) {
      final song = cloudHistoryDisplaySong(item)!;
      final mxid = CloudHistoryReplay.effectiveMixSongId(item);
      final hash = item.info?.hash.trim().toLowerCase() ?? '';
      final key = mxid != null
          ? 'mxid:$mxid'
          : hash.isNotEmpty
          ? 'hash:$hash'
          : 'cloud:${CloudHistoryController.itemKey(item)}';
      final time = cloudHistoryPlayedAt(item.playedAtUnixSeconds);
      final existing = byKey[key];
      if (existing == null) {
        byKey[key] = _HistoryEntry(
          mergeKey: key,
          song: song,
          playedAt: time,
          fromLocal: false,
          fromCloud: true,
          cloudItems: <CloudPlayHistoryItem>[item],
        );
        order[key] = order.length;
      } else {
        byKey[key] = _HistoryEntry(
          mergeKey: key,
          song: existing.song,
          playedAt: _later(existing.playedAt, time),
          fromLocal: false,
          fromCloud: true,
          cloudItems: <CloudPlayHistoryItem>[...existing.cloudItems, item],
        );
      }
    }
    return _sortHistoryEntries(byKey.values.toList(), order);
  }

  /// 「全部」：本机与云端按歌曲合并。同一首歌在本机/云端的所有记录都收集
  /// 在同一个条目里（localHashes / cloudItems），删除时一并处理，避免只删
  /// 其中一条、刷新后另一条又冒出来。
  List<_HistoryEntry> _mergedViews() {
    final byKey = <String, _HistoryEntry>{};
    final hashToKey = <String, String>{};
    final order = <String, int>{};
    var nextOrder = 0;

    for (final local in _localViews()) {
      byKey[local.mergeKey] = local;
      order[local.mergeKey] = nextOrder++;
      for (final hash in local.localHashes) {
        final normalized = hash.trim().toLowerCase();
        if (normalized.isNotEmpty) {
          hashToKey.putIfAbsent(normalized, () => local.mergeKey);
        }
      }
    }

    for (final item in _cloudDisplayItems()) {
      final mxid = CloudHistoryReplay.effectiveMixSongId(item);
      final hash = item.info?.hash.trim().toLowerCase() ?? '';
      String? key;
      if (mxid != null) {
        final mxKey = 'mxid:$mxid';
        if (byKey.containsKey(mxKey)) key = mxKey;
      }
      if (key == null && hash.isNotEmpty) {
        final hashKey = hashToKey[hash];
        if (hashKey != null && byKey.containsKey(hashKey)) key = hashKey;
      }
      final time = cloudHistoryPlayedAt(item.playedAtUnixSeconds);
      if (key != null) {
        final existing = byKey[key]!;
        byKey[key] = _HistoryEntry(
          mergeKey: key,
          song: existing.song,
          playedAt: _later(existing.playedAt, time),
          fromLocal: existing.fromLocal,
          fromCloud: true,
          localHashes: existing.localHashes,
          cloudItems: <CloudPlayHistoryItem>[...existing.cloudItems, item],
        );
        continue;
      }
      final song = cloudHistoryDisplaySong(item);
      if (song == null) continue;
      final newKey = mxid != null
          ? 'mxid:$mxid'
          : hash.isNotEmpty
          ? 'hash:$hash'
          : 'cloud:${CloudHistoryController.itemKey(item)}';
      final existing = byKey[newKey];
      if (existing != null) {
        byKey[newKey] = _HistoryEntry(
          mergeKey: newKey,
          song: existing.song,
          playedAt: _later(existing.playedAt, time),
          fromLocal: existing.fromLocal,
          fromCloud: true,
          localHashes: existing.localHashes,
          cloudItems: <CloudPlayHistoryItem>[...existing.cloudItems, item],
        );
        continue;
      }
      byKey[newKey] = _HistoryEntry(
        mergeKey: newKey,
        song: song,
        playedAt: time,
        fromLocal: false,
        fromCloud: true,
        cloudItems: <CloudPlayHistoryItem>[item],
      );
      order[newKey] = nextOrder++;
      if (hash.isNotEmpty) hashToKey.putIfAbsent(hash, () => newKey);
    }

    return _sortHistoryEntries(byKey.values.toList(), order);
  }

  List<_HistoryEntry> _applyRange(List<_HistoryEntry> entries) {
    final start = _rangeStart(_range);
    if (start == null) return entries;
    return <_HistoryEntry>[
      for (final entry in entries)
        if (entry.playedAt != null && !entry.playedAt!.isBefore(start)) entry,
    ];
  }

  DateTime? _rangeStart(_HistoryRange range) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return switch (range) {
      _HistoryRange.week => today.subtract(const Duration(days: 6)),
      _HistoryRange.month => today.subtract(const Duration(days: 29)),
      _HistoryRange.year => DateTime(now.year, 1, 1),
      _HistoryRange.all => null,
    };
  }

  List<_DayGroup> _groupByDay(List<_HistoryEntry> entries) {
    final groups = <_DayGroup>[];
    for (final entry in entries) {
      final time = entry.playedAt;
      final day = time == null
          ? null
          : DateTime(time.year, time.month, time.day);
      final last = groups.isEmpty ? null : groups.last;
      if (last == null || last.day != day) {
        groups.add(
          _DayGroup(
            label: _dayLabel(time),
            day: day,
            entries: <_HistoryEntry>[],
          ),
        );
      }
      groups.last.entries.add(entry);
    }
    return groups;
  }

  int _artistCount(List<_HistoryEntry> entries) {
    final names = <String>{};
    for (final entry in entries) {
      final name = entry.song.artist.trim();
      if (name.isNotEmpty) names.add(name);
    }
    return names.length;
  }

  List<MapEntry<String, int>> _rankedArtists(List<_HistoryEntry> entries) {
    final map = <String, int>{};
    for (final entry in entries) {
      final name = entry.song.artist.trim().isEmpty
          ? '未知歌手'
          : entry.song.artist.trim();
      // 本机历史只保留每首歌最近一次播放，没有真实逐次播放计数；这里按
      // 历史里收录的歌曲数统计，不把去重条目和云端 pc 混算成“播放次数”。
      map[name] = (map[name] ?? 0) + 1;
    }
    final list = map.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return list.take(10).toList();
  }

  List<MapEntry<String, int>> _rankedSongs(List<_HistoryEntry> entries) {
    final map = <String, int>{};
    for (final entry in entries) {
      final name = entry.song.title.trim().isEmpty
          ? '未知歌曲'
          : entry.song.title.trim();
      map[name] = (map[name] ?? 0) + 1;
    }
    final list = map.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return list.take(10).toList();
  }

  // ---- 交互 ----

  void _setView(_HistoryView view) {
    if (_view == view) return;
    setState(() => _view = view);
    if (view == _HistoryView.stats) unawaited(_loadStats());
  }

  void _resetFilters() {
    setState(() {
      _source = _HistorySource.all;
      _range = _HistoryRange.all;
      _selectedKey = null;
    });
  }

  void _setSource(_HistorySource source) {
    if (_source == source) return;
    setState(() {
      _source = source;
      _selectedKey = null;
    });
  }

  void _setRange(_HistoryRange range) {
    if (_range == range) return;
    setState(() {
      _range = range;
      _selectedKey = null;
    });
  }

  /// PC 列表起播语义（对齐歌单详情页）：显式播放一律以该条为队首重新起播，
  /// 不在这里把「点当前歌曲」偷换成暂停/继续——暂停由封面悬停按钮与行内
  /// 播放键走 [_toggleEntry]。
  void _playEntry(_HistoryEntry entry, List<_HistoryEntry> all) {
    if (!entry.playable) return;
    final queue = <Song>[
      for (final other in all)
        if (other.playable) other.song,
    ];
    if (!queue.any((s) => s.hash == entry.song.hash && s.id == entry.song.id)) {
      queue.add(entry.song);
    }
    unawaited(widget.player.playSong(entry.song, queue: queue));
  }

  void _toggleEntry(_HistoryEntry entry, List<_HistoryEntry> all) {
    if (isSameSong(widget.player.currentSong, entry.song)) {
      unawaited(widget.player.togglePlay());
      return;
    }
    _playEntry(entry, all);
  }

  void _playAll(List<_HistoryEntry> all) {
    final playable = <_HistoryEntry>[
      for (final entry in all)
        if (entry.playable) entry,
    ];
    if (playable.isEmpty) return;
    _playEntry(playable.first, playable);
  }

  Future<void> _confirmClearLocal() async {
    if (_clearingLocal || _deletingKey != null) return;
    final confirmed = await showAppConfirmDialog(
      context,
      title: '清空本机播放记录',
      message: '确定要清空这台设备上的全部播放记录吗？云端记录不受影响，此操作不可恢复。',
      confirmText: '清空',
    );
    if (!confirmed || !mounted) return;
    setState(() => _clearingLocal = true);
    try {
      await widget.player.clearPlaybackHistory();
      if (!mounted) return;
      Toast.success('已清空本机播放记录');
      await _loadLocal();
    } catch (error) {
      if (!mounted) return;
      Toast.error(friendlyServiceErrorMessage(error));
    } finally {
      if (mounted) setState(() => _clearingLocal = false);
    }
  }

  Future<void> _deleteEntry(_HistoryEntry entry) async {
    if (_deletingKey != null || _clearingLocal) return;
    final localHashes = <String>[
      for (final hash in entry.localHashes)
        if (hash.trim().isNotEmpty) hash,
    ];
    final cloudItems = entry.cloudItems;
    final hasLocal = localHashes.isNotEmpty;
    final hasCloud = cloudItems.isNotEmpty;
    if (!hasLocal && !hasCloud) return;
    final name = entry.song.title.trim();
    final subject = name.isEmpty ? '这条播放记录' : '「$name」的播放记录';
    // 删除范围与确认文案保持一致：同时命中本机与云端才说“一并删除”；
    // 仅本机/仅云端分别说明，避免从「云端」来源删除时误称会删本机。
    final message = switch ((hasLocal, hasCloud)) {
      (true, true) => '确定要删除$subject吗？本机与云端的同一条记录（如有多条会一并处理）会一并删除，删除后无法恢复。',
      (false, true) => '确定要删除$subject吗？云端记录会一并删除，本机记录不受影响，删除后无法恢复。',
      _ => '确定要删除$subject吗？此操作只影响本机记录，删除后无法恢复。',
    };
    final confirmed = await showAppConfirmDialog(
      context,
      title: '删除播放记录',
      message: message,
      confirmText: '删除',
    );
    if (!confirmed || !mounted) return;
    setState(() => _deletingKey = entry.mergeKey);

    // 1) 先删本机；本机删除失败就直接中止，不再去动云端，避免“只删一半”
    //    却只弹一句笼统失败。
    var localDeleted = false;
    if (hasLocal) {
      try {
        await widget.player.removePlaybackHistorySongs(localHashes);
        localDeleted = true;
        if (mounted) await _loadLocal();
      } catch (error) {
        if (!mounted) return;
        setState(() => _deletingKey = null);
        Toast.error('删除本机记录失败：${friendlyServiceErrorMessage(error)}');
        return;
      }
    }

    // 2) 再删该行合并的全部云端记录（同一首歌可能有多条云端记录）。
    var cloudDeleted = 0;
    var cloudUnsupported = false;
    final cloudErrors = <String>[];
    for (final item in cloudItems) {
      if (CloudHistoryReplay.effectiveMixSongId(item) == null) {
        // 删除云端记录走 `/youth/playhistory/upload`（需要混音 id）；仅带
        // hash/historyId 的残缺记录删不掉，明确提示而不是含糊报失败。
        cloudUnsupported = true;
        continue;
      }
      try {
        final outcome = await _cloud.deleteRecord(item);
        if (outcome.deleted) {
          cloudDeleted++;
          continue;
        }
        if (outcome.status == CloudHistoryDeleteStatus.skipped) {
          cloudErrors.add('记录状态已变化，请刷新后重试');
        } else if (outcome.message != null && outcome.message!.isNotEmpty) {
          cloudErrors.add(outcome.message!);
        } else if (outcome.error != null) {
          cloudErrors.add(friendlyServiceErrorMessage(outcome.error!));
        } else {
          cloudErrors.add('云端删除失败');
        }
      } catch (error) {
        cloudErrors.add(friendlyServiceErrorMessage(error));
      }
    }
    final cloudFailed = cloudErrors.length + (cloudUnsupported ? 1 : 0);
    if (!mounted) return;
    setState(() => _deletingKey = null);
    if (cloudFailed == 0) {
      Toast.success('已删除播放记录');
      return;
    }
    final reason = cloudErrors.isNotEmpty
        ? cloudErrors.first
        : (cloudUnsupported ? '云端记录缺少歌曲 ID，暂不支持删除' : '云端删除失败');
    if (localDeleted || cloudDeleted > 0) {
      final parts = <String>[
        if (localDeleted) '本机记录已删除',
        if (cloudDeleted > 0) '已删除 $cloudDeleted 条云端记录',
      ];
      Toast.info('${parts.join('，')}；$cloudFailed 条云端记录未删除：$reason');
    } else {
      Toast.error('删除失败：$reason');
    }
  }

  Future<void> _addSongToPlaylist(Song song) async {
    await showAddToPlaylistSheet(
      context: context,
      auth: widget.auth,
      song: song,
    );
  }

  void _openArtist(Song song) {
    final artist = song.artists.firstWhere(
      (a) => a.name.isNotEmpty,
      orElse: () => const ArtistRef(id: '', name: ''),
    );
    if (artist.name.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ArtistDetailPage(
          api: widget.api,
          auth: widget.auth,
          artist: artist,
          player: widget.player,
        ),
      ),
    );
  }

  /// 右上角「同步本地到云端」：默认先确认，勾选「下次不再提示」后直接上传。
  Future<void> _handleUploadPressed() async {
    if (_uploading) return;
    final skipPrompt = await PlaybackReportService.instance
        .isUploadPromptDisabled();
    if (!mounted) return;
    if (!skipPrompt) {
      final result = await showAppConfirmWithOptionDialog(
        context,
        title: '同步本机记录到云端？',
        message:
            '将把本机播放历史中尚未同步的在线歌曲上传到酷狗云端。\n\n'
            '此操作只上传现有记录；以后新播放是否自动上传，可在「设置 → 播放设置」中开启。',
        optionLabel: '下次不再提示',
        confirmText: '同步',
      );
      if (!mounted || !result.confirmed) return;
      if (result.optionChecked) {
        await PlaybackReportService.instance.setUploadPromptDisabled(true);
        if (!mounted) return;
      }
    }
    await _syncLocalToCloud();
  }

  /// 一次性把本机历史里尚未在云端（或云端时间更旧）的在线歌曲上传。
  Future<void> _syncLocalToCloud() async {
    if (_uploading) return;
    if (!_cloud.isLoggedIn) {
      final loggedIn = await _goLogin();
      if (!mounted) return;
      if (!loggedIn) {
        Toast.info('登录后才能同步到云端');
        return;
      }
    }
    setState(() => _uploading = true);
    try {
      // 等首次同步与「继续同步」分页都结束：loadMore 只置 loadingMore，
      // 不走 syncing，只听 waitForSyncIdle 会提前返回、拿残缺列表去重。
      await _cloud.waitForSyncIdle();
      while (mounted && _cloud.loadingMore) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (!mounted) return;
      if (_cloud.initialError != null || _cloud.loadMoreError != null) {
        setState(() => _uploading = false);
        Toast.error('云端历史加载失败，已取消同步，请先刷新云端');
        return;
      }
      if (_cloud.hasMore || !_cloud.historyComplete) {
        setState(() => _uploading = false);
        Toast.info('云端历史尚未同步完整，请先继续同步云端记录');
        return;
      }

      // 上传前重新读取本机历史：页面可能被 LazyIndexedStack 保活，
      // _localEntries 可能还是进入页面时的旧快照。
      final localEntries = await widget.player.getPlaybackHistoryEntries(
        limit: 500,
      );
      if (!mounted) return;
      setState(() {
        _localEntries = localEntries;
        _localLoading = false;
        _localError = null;
      });

      // 去重同时看 mxid 与 hash：云端记录可能只有 hash 没有 mxid，
      // 只看 mxid 会把同曲重复上传。
      final cloudTimes = <String, int>{};
      for (final item in _cloud.items) {
        final at = item.playedAtUnixSeconds;
        final id = CloudHistoryReplay.effectiveMixSongId(item);
        if (id != null) {
          final key = 'mxid:$id';
          if (at > (cloudTimes[key] ?? 0)) cloudTimes[key] = at;
        }
        final hash = item.info?.hash.trim().toLowerCase() ?? '';
        if (hash.isNotEmpty) {
          final key = 'hash:$hash';
          if (at > (cloudTimes[key] ?? 0)) cloudTimes[key] = at;
        }
      }
      final now = DateTime.now();
      final pending = <_PendingUpload>[];
      var eligible = 0;
      for (var i = 0; i < localEntries.length; i++) {
        final entry = localEntries[i];
        final mxid = PlaybackReportService.mixSongIdOf(entry.song);
        if (mxid == null) continue;
        eligible++;
        final at =
            entry.playedAt?.millisecondsSinceEpoch ??
            now.subtract(Duration(minutes: i + 1)).millisecondsSinceEpoch;
        final seconds = at ~/ 1000;
        final hash = entry.song.hash.trim().toLowerCase();
        final cloudAt = <int>[
          cloudTimes['mxid:$mxid'] ?? 0,
          if (hash.isNotEmpty) cloudTimes['hash:$hash'] ?? 0,
        ].reduce((a, b) => a > b ? a : b);
        if (cloudAt >= seconds) continue;
        pending.add(_PendingUpload(mxid: mxid, operatedAt: seconds));
      }
      if (!mounted) return;
      if (eligible == 0) {
        setState(() => _uploading = false);
        Toast.info('本机记录里没有可同步到云端的在线歌曲');
        return;
      }
      if (pending.isEmpty) {
        setState(() => _uploading = false);
        Toast.success('本机记录已全部在云端');
        return;
      }
      var accepted = 0;
      var failed = 0;
      String? firstError;
      const batchSize = 4;
      for (var i = 0; i < pending.length; i += batchSize) {
        final end = i + batchSize > pending.length
            ? pending.length
            : i + batchSize;
        final batch = pending.sublist(i, end);
        final results = await Future.wait<_UploadOutcome>([
          for (final upload in batch) _uploadOne(upload),
        ]);
        for (final result in results) {
          if (result.ok) {
            accepted++;
          } else {
            failed++;
            firstError ??= result.error;
          }
        }
        if (!mounted) return;
      }
      if (!mounted) return;
      setState(() => _uploading = false);
      if (failed > 0 && !_cloud.isLoggedIn) {
        firstError ??= '登录已失效，请重新登录';
      }
      if (failed == 0) {
        Toast.success('已同步 $accepted 首到云端');
      } else if (accepted == 0) {
        Toast.error(firstError == null ? '同步失败，请稍后重试' : '同步失败：$firstError');
      } else {
        Toast.info(
          '已同步 $accepted 首，$failed 首失败${firstError == null ? '' : '：$firstError'}',
        );
      }
      if (accepted > 0) {
        await _cloud.refreshAfterExternalChange();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _uploading = false);
      Toast.error(friendlyServiceErrorMessage(error));
    }
  }

  Future<_UploadOutcome> _uploadOne(_PendingUpload upload) async {
    try {
      final result = await widget.api.uploadYouthPlayHistory(
        mixSongId: upload.mxid,
        operatedAt: upload.operatedAt,
        playCount: 1,
        operation: 1,
      );
      if (result.accepted) return const _UploadOutcome(ok: true);
      final message = result.errorMessage?.trim();
      return _UploadOutcome(
        ok: false,
        error: message != null && message.isNotEmpty ? message : '云端接口拒绝',
      );
    } catch (error) {
      return _UploadOutcome(
        ok: false,
        error: friendlyServiceErrorMessage(error),
      );
    }
  }

  /// 行尾更多菜单：下一首播放/加歌单/看歌手/下载/删除。
  ///
  /// [anchor] 非空时用于 PC 右键菜单（以鼠标位置为锚点）；否则以
  /// `...` 按钮下方为锚点。
  void _showRowMenu(
    BuildContext anchorContext,
    _HistoryEntry entry, {
    Offset? anchor,
  }) {
    final song = entry.song;
    final downloads = widget.player.downloadController;
    unawaited(
      showSongActionSheet(
        context: anchorContext,
        anchor: anchor ?? anchorBelow(anchorContext),
        song: song,
        actions: [
          if (entry.playable)
            SongSheetAction(
              icon: Icons.queue_music_rounded,
              title: '下一首播放',
              onTap: () => addSongToQueueWithFeedback(
                context: anchorContext,
                player: widget.player,
                song: song,
              ),
            ),
          if (entry.playable)
            SongSheetAction(
              icon: Icons.playlist_add_rounded,
              title: '添加到歌单',
              onTap: () => unawaited(_addSongToPlaylist(song)),
            ),
          SongSheetAction(
            icon: Icons.person_rounded,
            title: '查看歌手',
            onTap: () => _openArtist(song),
          ),
          if (entry.playable && downloads != null)
            SongSheetAction(
              icon: downloads.isDownloaded(song)
                  ? Icons.download_done_rounded
                  : Icons.download_rounded,
              title: downloads.isDownloaded(song) ? '已下载' : '下载',
              onTap: () => downloads.download(song, widget.player.audioQuality),
            ),
          SongSheetAction(
            icon: Icons.delete_outline_rounded,
            title: '删除播放记录',
            danger: true,
            onTap: () => unawaited(_deleteEntry(entry)),
          ),
        ],
      ),
    );
  }

  // ---- 构建 ----

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final merged = _mergedViews();
        final local = _localViews();
        final cloud = _cloudViews();
        final base = switch (_source) {
          _HistorySource.local => local,
          _HistorySource.cloud => cloud,
          _HistorySource.all => merged,
        };
        final visible = _applyRange(base);
        final groups = _groupByDay(visible);
        return Scaffold(
          // 跟随全局主题：普通模式为 surface，开启自定义背景图时为透明，
          // 避免 PC 历史页整块盖住用户设置的背景。
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildHeader(context, width, visible),
                    const SizedBox(height: 12),
                    _buildControls(context, width),
                    if (_view == _HistoryView.records) ...[
                      const SizedBox(height: 10),
                      _buildSummaryBar(context, width, visible),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: _view == _HistoryView.records
                    ? _buildRecordList(context, width, visible, groups)
                    : _buildStatsView(context, width, visible),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildHeader(
    BuildContext context,
    double width,
    List<_HistoryEntry> visible,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final now = DateTime.now();
    final cloudItems = _cloudDisplayItems();
    // 与列表同口径：本机按去重后的歌曲数（同曲不同 hash 只算一首），
    // 云端只统计真正可展示的记录。
    final localYearSongs = _localViews()
        .where((entry) => entry.playedAt?.year == now.year)
        .length;
    final cloudYearCount = cloudItems.where((item) {
      final time = cloudHistoryPlayedAt(item.playedAtUnixSeconds);
      return time?.year == now.year;
    }).length;
    final titleBlock = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: [
        Text(
          '播放历史',
          style: theme.textTheme.headlineSmall?.copyWith(
            fontSize: 26,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.2,
          ),
        ),
        _InfoChip(text: '今年 · 本机 $localYearSongs 首 · 云端 $cloudYearCount 首'),
        // 只展示可直接从当前数据核实的口径：云端记录数与最早→最晚记录的
        // 时间跨度，不再用自造的等级/经验值误导用户。
        _InfoChip(
          text: '云端记录 ${cloudItems.length} 首 · 时间跨度 ${_cloudSpanDays()}',
          highlight: true,
        ),
      ],
    );

    final canPlayAll = visible.any((entry) => entry.playable);
    final cloudBusy =
        _cloud.isLoggedIn &&
        (_cloud.syncing || _cloud.refreshing || _cloud.initialLoading);
    final actions = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 6,
      children: [
        FilledButton.icon(
          key: const ValueKey('desktop-history-play-all'),
          onPressed: canPlayAll ? () => _playAll(visible) : null,
          style: FilledButton.styleFrom(
            // 主按钮走主题色（默认/换主题色/深色都由 FilledButton 主题令牌
            // 解析），不在页面里写死黑/白。
            padding: const EdgeInsets.symmetric(horizontal: 16),
            minimumSize: const Size(0, 34),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
            shape: const StadiumBorder(),
          ),
          icon: const Icon(Icons.play_arrow_rounded, size: 18),
          label: const Text('播放全部'),
        ),
        OutlinedButton.icon(
          key: const ValueKey('desktop-history-sync-local'),
          onPressed: _uploading
              ? null
              : () => unawaited(_handleUploadPressed()),
          style: OutlinedButton.styleFrom(
            foregroundColor: cs.onSurface,
            side: BorderSide(color: cs.outlineVariant),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            minimumSize: const Size(0, 34),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
            shape: const StadiumBorder(),
          ),
          icon: _uploading
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: cs.onSurface,
                  ),
                )
              : const Icon(Icons.cloud_upload_outlined, size: 16),
          label: Text(_uploading ? '正在同步…' : '同步本地到云端'),
        ),
        TextButton(
          key: const ValueKey('desktop-history-refresh-cloud'),
          onPressed: cloudBusy ? null : () => unawaited(_refreshCloud()),
          style: TextButton.styleFrom(
            foregroundColor: cs.onSurface,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: const Size(0, 34),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          child: const Text('刷新云端'),
        ),
        IconButton(
          key: const ValueKey('desktop-history-clear-local'),
          tooltip: '清空本机播放记录',
          onPressed:
              _localEntries.isEmpty || _clearingLocal || _deletingKey != null
              ? null
              : () => unawaited(_confirmClearLocal()),
          icon: const Icon(Icons.delete_outline_rounded),
          iconSize: 20,
          color: cs.onSurfaceVariant,
          visualDensity: VisualDensity.compact,
        ),
      ],
    );

    if (width >= 860) {
      return Row(
        children: [
          Expanded(child: titleBlock),
          const SizedBox(width: 12),
          actions,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [titleBlock, const SizedBox(height: 10), actions],
    );
  }

  Widget _buildControls(BuildContext context, double width) {
    final segmented = _buildViewSegmented(context);
    final filters = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 6,
      children: [
        _buildPillGroup<_HistorySource>(
          keyPrefix: 'source',
          values: _HistorySource.values,
          selected: _source,
          onSelect: _setSource,
          label: _sourceLabel,
        ),
        _buildPillGroup<_HistoryRange>(
          keyPrefix: 'range',
          values: _HistoryRange.values,
          selected: _range,
          onSelect: _setRange,
          label: _rangeLabel,
        ),
      ],
    );
    if (width >= 820) {
      return Row(children: [segmented, const Spacer(), filters]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [segmented, const SizedBox(height: 8), filters],
    );
  }

  Widget _buildViewSegmented(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget segment(_HistoryView view, String label) {
      final selected = _view == view;
      return Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _setView(view),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            decoration: BoxDecoration(
              color: selected ? cs.surfaceContainerHighest : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? cs.onSurface : cs.onSurfaceVariant,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cs.outlineVariant),
        color: cs.surface,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          segment(_HistoryView.records, '播放记录'),
          const SizedBox(width: 2),
          segment(_HistoryView.stats, '听歌统计'),
        ],
      ),
    );
  }

  Widget _buildPillGroup<T>({
    required String keyPrefix,
    required List<T> values,
    required T selected,
    required ValueChanged<T> onSelect,
    required String Function(T) label,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 2,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final value in values)
          Material(
            key: ValueKey('desktop-history-filter-$keyPrefix-${label(value)}'),
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => onSelect(value),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: value == selected
                      ? cs.surfaceContainerHighest
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  label(value),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: value == selected
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: value == selected
                        ? cs.onSurface
                        : cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildSummaryBar(
    BuildContext context,
    double width,
    List<_HistoryEntry> visible,
  ) {
    final cs = Theme.of(context).colorScheme;
    final artists = _artistCount(visible);
    final info = <Widget>[
      _summaryStat(
        context,
        '本机实听',
        _formatListenMinutes(_stats.totalListenTime),
      ),
      _summaryStat(context, '曲目', '${visible.length} 首'),
      _summaryStat(context, '歌手', '$artists 位'),
      _cloudSummaryText(context),
    ];
    final trailing = TextButton.icon(
      key: const ValueKey('desktop-history-open-stats'),
      onPressed: () => _setView(_HistoryView.stats),
      iconAlignment: IconAlignment.end,
      icon: const Icon(Icons.arrow_forward_rounded, size: 16),
      label: const Text('听歌统计'),
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 30),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
      ),
    );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant),
        color: cs.surface,
      ),
      child: width >= 760
          ? Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 18,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: info,
                  ),
                ),
                const SizedBox(width: 8),
                trailing,
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 18,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: info,
                ),
                Align(alignment: Alignment.centerRight, child: trailing),
              ],
            ),
    );
  }

  Widget _summaryStat(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final base = theme.textTheme.bodySmall?.copyWith(
      fontSize: 12.5,
      color: cs.onSurfaceVariant,
      fontWeight: FontWeight.w500,
    );
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '$label '),
          TextSpan(
            text: value,
            style: base?.copyWith(
              color: cs.onSurface,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
      style: base,
    );
  }

  Widget _cloudSummaryText(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final base = TextStyle(
      fontSize: 12.5,
      color: cs.onSurfaceVariant,
      fontWeight: FontWeight.w500,
    );
    String text;
    if (!_cloud.isLoggedIn) {
      text = '登录后可同步云端历史';
    } else if (_cloud.syncing || _cloud.refreshing || _cloud.initialLoading) {
      text = '正在同步云端历史…';
    } else if (_cloud.initialError != null || _cloud.loadMoreError != null) {
      text = '云端同步失败，请刷新云端重试';
    } else {
      text = '已同步 ${_cloudDisplayItems().length} 首云端历史';
      final updated = _cloudUpdatedAt;
      if (updated != null) {
        text +=
            ' · ${_twoDigits(updated.hour)}:${_twoDigits(updated.minute)} 更新';
      }
    }
    return Text(text, style: base);
  }

  Widget _buildRecordList(
    BuildContext context,
    double width,
    List<_HistoryEntry> visible,
    List<_DayGroup> groups,
  ) {
    if (_source == _HistorySource.cloud && !_cloud.isLoggedIn) {
      return _loginGuide(context);
    }
    final loadingLocal = _localLoading && _localEntries.isEmpty;
    final loadingCloud =
        _cloud.isLoggedIn &&
        (_cloud.initialLoading ||
            (_cloud.syncing &&
                _cloud.items.isEmpty &&
                _cloud.initialError == null));
    if ((_source == _HistorySource.local && loadingLocal) ||
        (_source == _HistorySource.cloud && loadingCloud) ||
        (_source == _HistorySource.all &&
            visible.isEmpty &&
            (loadingLocal || loadingCloud))) {
      return const Center(child: CircularProgressIndicator());
    }
    final displayCloudItems = _cloudDisplayItems();
    // 完全没有可展示数据时才用整页错误态；只要还有一边能看，就用顶部横幅
    // 提示失败的来源，另一个来源照常浏览（并各自提供重试入口）。
    if (_source != _HistorySource.cloud &&
        _localError != null &&
        _localEntries.isEmpty &&
        (_source == _HistorySource.local || displayCloudItems.isEmpty)) {
      return AppErrorView(
        message: friendlyServiceErrorMessage(_localError!),
        onRetry: () => unawaited(_loadLocal()),
      );
    }
    if (_source != _HistorySource.local &&
        _cloud.isLoggedIn &&
        _cloud.initialError != null &&
        displayCloudItems.isEmpty &&
        visible.isEmpty) {
      return AppErrorView(
        message: friendlyServiceErrorMessage(_cloud.initialError!),
        onRetry: () => unawaited(_cloud.retrySync()),
      );
    }
    final banners = <Widget>[
      if (_source != _HistorySource.cloud &&
          _localError != null &&
          _localEntries.isEmpty)
        _InlineErrorBanner(
          message: '本机播放历史加载失败：${friendlyServiceErrorMessage(_localError!)}',
          onRetry: () => unawaited(_loadLocal()),
        ),
      if (_source != _HistorySource.local &&
          _cloud.isLoggedIn &&
          (_cloud.initialError != null || _cloud.loadMoreError != null))
        _InlineErrorBanner(
          message:
              '云端播放历史加载失败：${friendlyServiceErrorMessage(_cloud.initialError ?? _cloud.loadMoreError!)}',
          onRetry: () => unawaited(_cloud.retrySync()),
        ),
    ];
    if (visible.isEmpty) {
      return Column(
        children: [
          if (banners.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 4),
              child: Column(children: banners),
            ),
          Expanded(child: _buildEmpty(context)),
        ],
      );
    }

    final flat = <_ListRow>[];
    for (final group in groups) {
      flat.add(_GroupRow(group));
      for (final entry in group.entries) {
        flat.add(_EntryRow(entry));
      }
    }
    final showAlbum = width >= 760;
    final showDuration = width >= 560;
    final footer = _buildCloudFooter(context);
    // 不显式包 Scrollbar：全局 AppScrollBehavior 已按平台给竖向 Scrollable
    // 套滚动条，再包一层会双层绘制。
    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        if (banners.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 4),
              child: Column(children: banners),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
          sliver: SliverList.builder(
            itemCount: flat.length,
            itemBuilder: (context, index) {
              final row = flat[index];
              if (row is _GroupRow) {
                return _DayGroupHeader(
                  key: ValueKey(
                    'desktop-history-day-${row.group.day?.toIso8601String() ?? 'older'}',
                  ),
                  group: row.group,
                );
              }
              final entry = (row as _EntryRow).entry;
              return _buildRow(
                context,
                entry,
                visible,
                showAlbum,
                showDuration,
              );
            },
          ),
        ),
        if (footer != null) SliverToBoxAdapter(child: footer),
        const SliverToBoxAdapter(child: SizedBox(height: 16)),
      ],
    );
  }

  Widget _loginGuide(BuildContext context) {
    return AppEmptyState(
      icon: Icons.cloud_outlined,
      title: '登录后查看云端播放记录',
      subtitle: '登录酷狗账号后，可在这里查看云端同步的听歌足迹',
      action: FilledButton.tonalIcon(
        onPressed: () => unawaited(_goLogin()),
        icon: const Icon(Icons.login_rounded),
        label: const Text('去登录'),
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final filtered = _range != _HistoryRange.all;
    if (_source == _HistorySource.cloud && _cloudDisplayItems().isEmpty) {
      return AppEmptyState(
        icon: Icons.cloud_done_outlined,
        title: '云端还没有听歌记录',
        subtitle: '点击「同步本地到云端」把本机播放记录上传到云端，或用同一账号听歌',
        action: OutlinedButton.icon(
          onPressed: _uploading
              ? null
              : () => unawaited(_handleUploadPressed()),
          icon: const Icon(Icons.cloud_upload_outlined, size: 18),
          label: const Text('同步本地到云端'),
        ),
      );
    }
    if (_source == _HistorySource.local && _localEntries.isEmpty) {
      return const AppEmptyState(
        icon: Icons.history_rounded,
        title: '还没有本机播放记录',
        subtitle: '在本机播放过的歌曲会显示在这里',
      );
    }
    if (filtered) {
      return AppEmptyState(
        icon: Icons.history_rounded,
        title: '当前时间范围内没有播放记录',
        subtitle: '试试切换时间范围',
        action: TextButton(
          onPressed: _resetFilters,
          child: const Text('查看全部时间'),
        ),
      );
    }
    return const AppEmptyState(
      icon: Icons.history_rounded,
      title: '还没有播放记录',
      subtitle: '播放过的歌曲会显示在这里',
    );
  }

  Widget? _buildCloudFooter(BuildContext context) {
    if (_source == _HistorySource.local || !_cloud.isLoggedIn) return null;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final small = theme.textTheme.bodySmall?.copyWith(
      color: cs.onSurfaceVariant,
    );
    if (_cloud.loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_cloud.loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('继续同步失败', style: small),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => unawaited(_cloud.retrySync()),
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_cloud.syncing && _cloud.items.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Center(child: Text('正在同步云端记录…', style: small)),
      );
    }
    if (_cloud.hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: OutlinedButton(
            onPressed: () => unawaited(_cloud.loadMore()),
            child: const Text('继续同步云端记录'),
          ),
        ),
      );
    }
    if (_cloud.items.isEmpty) return null;
    if (_source == _HistorySource.cloud) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Center(child: Text('没有更多记录了', style: small)),
      );
    }
    return null;
  }

  Widget _buildRow(
    BuildContext context,
    _HistoryEntry entry,
    List<_HistoryEntry> visible,
    bool showAlbum,
    bool showDuration,
  ) {
    final active = isSameSong(widget.player.currentSong, entry.song);
    final playing = active && widget.player.isPlaying;
    return _DesktopHistoryRow(
      key: ValueKey('desktop-history-row-${entry.mergeKey}'),
      entry: entry,
      active: active,
      playing: playing,
      selected: _selectedKey == entry.mergeKey,
      timeLabel: entry.playedAt == null
          ? '—'
          : '${_twoDigits(entry.playedAt!.hour)}:${_twoDigits(entry.playedAt!.minute)}',
      albumLabel: entry.album,
      durationLabel: _formatDuration(entry.duration),
      showAlbum: showAlbum,
      showDuration: showDuration,
      deleting: _deletingKey != null || _clearingLocal,
      onSelect: () => setState(() => _selectedKey = entry.mergeKey),
      onDoubleTap: () => _playEntry(entry, visible),
      onPlay: () => _playEntry(entry, visible),
      onToggle: () => _toggleEntry(entry, visible),
      onMore: (anchorContext) => _showRowMenu(anchorContext, entry),
      onSecondaryMore: (position) =>
          _showRowMenu(context, entry, anchor: position),
    );
  }

  Widget _buildStatsView(
    BuildContext context,
    double width,
    List<_HistoryEntry> visible,
  ) {
    final stats = _stats;
    final cards = <Widget>[
      _MetricCard(
        icon: Icons.play_circle_outline_rounded,
        label: '本机累计播放',
        value: '${stats.totalPlays} 次',
      ),
      _MetricCard(
        icon: Icons.timer_outlined,
        label: '本机累计听歌时长',
        value: stats.formattedListenTime,
      ),
      _MetricCard(
        icon: Icons.calendar_today_outlined,
        label: '首次播放（本机）',
        value: stats.firstPlayDate == null
            ? '—'
            : _formatDate(stats.firstPlayDate!),
      ),
      _MetricCard(
        icon: Icons.filter_alt_outlined,
        label: '当前筛选',
        value: '${visible.length} 首',
      ),
      _MetricCard(
        icon: Icons.cloud_outlined,
        label: '云端历史',
        value: '${_cloudDisplayItems().length} 首',
      ),
    ];
    final artistRanks = _rankedArtists(visible);
    final songRanks = _rankedSongs(visible);
    final rankWidgets = width >= 860
        ? <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _buildRankCard(context, '常听歌手', artistRanks)),
                const SizedBox(width: 16),
                Expanded(child: _buildRankCard(context, '常听歌曲', songRanks)),
              ],
            ),
          ]
        : <Widget>[
            _buildRankCard(context, '常听歌手', artistRanks),
            const SizedBox(height: 16),
            _buildRankCard(context, '常听歌曲', songRanks),
          ];
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_statsError != null) ...[
            _InlineErrorBanner(
              message:
                  '本机听歌统计加载失败：${friendlyServiceErrorMessage(_statsError!)}',
              onRetry: () => unawaited(_loadStats()),
            ),
            const SizedBox(height: 12),
          ],
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final card in cards) SizedBox(width: 190, child: card),
            ],
          ),
          const SizedBox(height: 20),
          ...rankWidgets,
        ],
      ),
    );
  }

  Widget _buildRankCard(
    BuildContext context,
    String title,
    List<MapEntry<String, int>> entries,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant),
        color: cs.surface,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          if (entries.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Text(
                '暂无数据',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
              ),
            ),
          for (var i = 0; i < entries.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 28,
                    child: Text(
                      '${i + 1}',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: i < 3 ? cs.primary : cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      entries[i].key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: cs.onSurface,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '${entries[i].value} 首',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _cloudSpanDays() {
    DateTime? min;
    DateTime? max;
    for (final item in _cloudDisplayItems()) {
      final time = cloudHistoryPlayedAt(item.playedAtUnixSeconds);
      if (time == null) continue;
      if (min == null || time.isBefore(min)) min = time;
      if (max == null || time.isAfter(max)) max = time;
    }
    if (min == null || max == null) return '0 天';
    final days = max.difference(min).inMinutes / (60 * 24);
    if (days <= 0) return '0 天';
    return '${days.toStringAsFixed(days >= 10 ? 0 : 1)} 天';
  }

  String _sourceLabel(_HistorySource source) {
    return switch (source) {
      _HistorySource.all => '全部',
      _HistorySource.local => '本机',
      _HistorySource.cloud => '云端',
    };
  }

  String _rangeLabel(_HistoryRange range) {
    return switch (range) {
      _HistoryRange.week => '近7天',
      _HistoryRange.month => '近30天',
      _HistoryRange.year => '今年',
      _HistoryRange.all => '全部',
    };
  }

  String _dayLabel(DateTime? time) {
    if (time == null) return '更早';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(time.year, time.month, time.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return '今天';
    if (diff == 1) return '昨天';
    const weekdays = <String>['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final date = '${time.month}月${time.day}日 ${weekdays[time.weekday - 1]}';
    return time.year == now.year ? date : '${time.year}年$date';
  }

  String _formatListenMinutes(Duration duration) {
    if (duration.inMinutes <= 0) return '0 分钟';
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    if (hours > 0) return '$hours 小时 $minutes 分钟';
    return '$minutes 分钟';
  }

  String _formatDuration(Duration? duration) {
    if (duration == null || duration <= Duration.zero) return '';
    final totalSeconds = duration.inSeconds;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final ss = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:$ss';
    }
    return '${minutes.toString().padLeft(2, '0')}:$ss';
  }

  String _formatDate(DateTime date) {
    return '${date.year}-${_twoDigits(date.month)}-${_twoDigits(date.day)}';
  }

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');
}

// ---- 视图模型 ----

class _HistoryEntry {
  const _HistoryEntry({
    required this.mergeKey,
    required this.song,
    this.playedAt,
    required this.fromLocal,
    required this.fromCloud,
    this.localHashes = const <String>{},
    this.cloudItems = const <CloudPlayHistoryItem>[],
  });

  final String mergeKey;
  final Song song;
  final DateTime? playedAt;
  final bool fromLocal;
  final bool fromCloud;

  /// 该条目合并的本机记录 hash 集合（可能因切换音质留下多条）。
  final Set<String> localHashes;

  /// 该条目合并的云端记录集合（「全部」视图可能把同曲的多条云端记录
  /// 并入同一行）。删除时必须全部下发，不能只删第一条。
  final List<CloudPlayHistoryItem> cloudItems;

  bool get playable =>
      song.hash.trim().isNotEmpty ||
      localHashes.any((hash) => hash.trim().isNotEmpty) ||
      cloudItems.any((item) => item.info?.hash.trim().isNotEmpty ?? false);

  CloudPlayHistoryItem? get cloudItem =>
      cloudItems.isEmpty ? null : cloudItems.first;

  /// 行内 `xN`：云端记录自带的 `pc` 之和；本机记录没有逐次计数，按 1 计。
  int get playCount {
    var total = 0;
    for (final item in cloudItems) {
      total += item.playCount > 1 ? item.playCount : 1;
    }
    return total > 1 ? total : 1;
  }

  String get album {
    final fromSong = song.albumName?.trim() ?? '';
    if (fromSong.isNotEmpty) return fromSong;
    return cloudItem?.info?.albumName?.trim() ?? '';
  }

  Duration? get duration {
    final fromSong = song.duration;
    if (fromSong != null && fromSong > Duration.zero) return fromSong;
    final ms = cloudItem?.info?.durationMs;
    if (ms != null && ms > 0) return Duration(milliseconds: ms);
    return null;
  }
}

class _DayGroup {
  _DayGroup({required this.label, required this.day, required this.entries});

  final String label;
  final DateTime? day;
  final List<_HistoryEntry> entries;
}

sealed class _ListRow {
  const _ListRow();
}

class _GroupRow extends _ListRow {
  const _GroupRow(this.group);
  final _DayGroup group;
}

class _EntryRow extends _ListRow {
  const _EntryRow(this.entry);
  final _HistoryEntry entry;
}

class _PendingUpload {
  const _PendingUpload({required this.mxid, required this.operatedAt});
  final String mxid;
  final int operatedAt;
}

class _UploadOutcome {
  const _UploadOutcome({required this.ok, this.error});

  final bool ok;
  final String? error;
}

// ---- 组件 ----

class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.text, this.highlight = false});

  final String text;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: highlight ? cs.primary.withValues(alpha: .08) : cs.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: highlight
              ? cs.primary.withValues(alpha: .25)
              : cs.outlineVariant,
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: highlight ? cs.primary : cs.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _InlineErrorBanner extends StatelessWidget {
  const _InlineErrorBanner({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: cs.errorContainer.withValues(alpha: .35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.error.withValues(alpha: .25)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: cs.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: cs.surfaceContainer,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: cs.primary),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: cs.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

class _DayGroupHeader extends StatelessWidget {
  const _DayGroupHeader({super.key, required this.group});

  final _DayGroup group;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 14, 6, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            group.label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${group.entries.length} 首',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _DesktopHistoryRow extends StatefulWidget {
  const _DesktopHistoryRow({
    super.key,
    required this.entry,
    required this.active,
    required this.playing,
    required this.selected,
    required this.timeLabel,
    required this.albumLabel,
    required this.durationLabel,
    required this.showAlbum,
    required this.showDuration,
    required this.deleting,
    required this.onSelect,
    required this.onDoubleTap,
    required this.onPlay,
    required this.onToggle,
    required this.onMore,
    required this.onSecondaryMore,
  });

  final _HistoryEntry entry;
  final bool active;
  final bool playing;
  final bool selected;
  final String timeLabel;
  final String albumLabel;
  final String durationLabel;
  final bool showAlbum;
  final bool showDuration;
  final bool deleting;
  final VoidCallback onSelect;
  final VoidCallback onDoubleTap;
  final VoidCallback onPlay;
  final VoidCallback onToggle;
  final void Function(BuildContext anchorContext) onMore;
  final void Function(Offset globalPosition) onSecondaryMore;

  @override
  State<_DesktopHistoryRow> createState() => _DesktopHistoryRowState();
}

class _DesktopHistoryRowState extends State<_DesktopHistoryRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final entry = widget.entry;
    final song = entry.song;
    final active = widget.active;
    final playable = entry.playable;

    // 选中/正在播放/悬停三种底色全部来自主题令牌：换主题色或切深色时
    // 自动跟随，不写死色值。
    final Color background;
    if (active) {
      background = cs.primary.withValues(alpha: .10);
    } else if (widget.selected) {
      background = cs.surfaceContainerHighest.withValues(
        alpha: isDark ? .9 : .85,
      );
    } else if (_hovering) {
      background = cs.surfaceContainerHighest.withValues(
        alpha: isDark ? .6 : .65,
      );
    } else {
      background = Colors.transparent;
    }
    final Color borderColor;
    if (active) {
      borderColor = cs.primary.withValues(alpha: .25);
    } else if (widget.selected) {
      borderColor = (isDark ? Colors.white : cs.outline).withValues(alpha: .18);
    } else {
      borderColor = Colors.transparent;
    }
    final titleColor = active
        ? cs.primary
        : (playable ? cs.onSurface : cs.onSurface.withValues(alpha: .55));
    // 行内播放键只在悬停或当前曲目时出现；其余时候用封面悬停蒙层起播
    // （PC 歌单页同款行为）。
    final showRowPlay = active || _hovering;
    // 非悬停/非当前曲目时让封面不参与命中测试：单击/双击封面仍然落到
    // 行背景上（选中/播放），悬停后才交给 CoverPlayOverlay 的播放按钮。
    final coverInteractive = (_hovering || active) && !widget.deleting;

    final timeColumn = SizedBox(
      width: 42,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.timeLabel,
            maxLines: 1,
            style: TextStyle(
              fontSize: 11.5,
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w400,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (entry.playCount > 1)
            Text(
              'x${entry.playCount}',
              maxLines: 1,
              style: TextStyle(
                fontSize: 10.5,
                color: cs.onSurfaceVariant.withValues(alpha: .85),
                fontWeight: FontWeight.w400,
              ),
            ),
        ],
      ),
    );

    final titleColumn = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          song.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            color: titleColor,
            // Windows 微软雅黑没有 w500，中间字重会被合成；与 PC 歌单行
            // 一致只在标题上使用 w400/w700 两档。
            fontWeight: active ? FontWeight.w700 : FontWeight.w400,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          song.artist.trim().isEmpty ? '未知歌手' : song.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            color: cs.onSurfaceVariant,
            fontWeight: FontWeight.w400,
          ),
        ),
      ],
    );

    final cover = SizedBox.square(
      dimension: 42,
      child: IgnorePointer(
        ignoring: !coverInteractive,
        child: CoverPlayOverlay(
          enabled: playable && !widget.deleting,
          isHovered: _hovering && !widget.deleting,
          isCurrent: active,
          isPlaying: widget.playing,
          onPause: widget.onToggle,
          onResume: widget.onToggle,
          onPlay: widget.onPlay,
          borderRadius: 6,
          buttonSize: 26,
          iconSize: 18,
          cover: Artwork(url: song.coverUrl, size: 42, borderRadius: 6),
        ),
      ),
    );

    final playButton = SizedBox(
      width: 32,
      height: 32,
      child: IgnorePointer(
        ignoring: !showRowPlay,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 120),
          opacity: showRowPlay ? 1 : 0,
          child: IconButton(
            tooltip: active ? (widget.playing ? '暂停' : '继续播放') : '播放',
            onPressed: active ? widget.onToggle : widget.onPlay,
            icon: Icon(
              widget.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 22,
              color: active ? cs.primary : cs.onSurface,
            ),
            style: IconButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(32, 32),
              fixedSize: const Size(32, 32),
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ),
      ),
    );

    final moreButton = Builder(
      builder: (anchorContext) => IconButton(
        tooltip: '更多操作',
        onPressed: widget.deleting ? null : () => widget.onMore(anchorContext),
        icon: const Icon(Icons.more_vert_rounded, size: 18),
        color: cs.onSurfaceVariant,
        style: IconButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: const Size(28, 32),
          fixedSize: const Size(28, 32),
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: SizedBox(
        height: 56,
        child: Stack(
          children: [
            // 背景交互层：只负责整行单击选中/双击播放/右键菜单与底色。
            // 作为 Stack 兄弟层而不是按钮的祖先，子按钮的单击不再被外层
            // onDoubleTap 的手势竞技场拖延 300ms，双击按钮也不会误触播放
            // （对齐 DesktopSongTableRow 的结构）。
            Positioned.fill(
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  mouseCursor: SystemMouseCursors.basic,
                  onTap: widget.onSelect,
                  onDoubleTap: widget.onDoubleTap,
                  onSecondaryTapDown: (details) =>
                      widget.onSecondaryMore(details.globalPosition),
                  hoverColor: Colors.transparent,
                  splashColor: Colors.transparent,
                  highlightColor: Colors.transparent,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    decoration: BoxDecoration(
                      color: background,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: borderColor, width: 1),
                    ),
                  ),
                ),
              ),
            ),
            // 内容层：非交互区域包在 IgnorePointer 里，让点击穿透到背景
            // 交互层；封面蒙层、播放键与更多键各自独立响应。
            Positioned.fill(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Row(
                  children: [
                    IgnorePointer(child: timeColumn),
                    const SizedBox(width: 6),
                    cover,
                    const SizedBox(width: 12),
                    Expanded(flex: 5, child: IgnorePointer(child: titleColumn)),
                    if (widget.showAlbum)
                      Expanded(
                        flex: 3,
                        child: IgnorePointer(
                          child: Padding(
                            padding: const EdgeInsets.only(left: 12),
                            child: Text(
                              widget.albumLabel.isEmpty
                                  ? '—'
                                  : widget.albumLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.onSurfaceVariant,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (widget.showDuration)
                      IgnorePointer(
                        child: SizedBox(
                          width: 54,
                          child: Text(
                            widget.durationLabel,
                            textAlign: TextAlign.right,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: active
                                  ? cs.primary.withValues(alpha: .8)
                                  : cs.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(width: 6),
                    playButton,
                    moreButton,
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
