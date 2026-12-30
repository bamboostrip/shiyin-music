import 'dart:async';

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
import '../adaptive_layout.dart';
import '../form_factor.dart';
import '../player/song_tap_handler.dart';
import '../widgets/app_dialog.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_section.dart';
import '../widgets/app_song_row.dart';
import '../widgets/artwork.dart';
import '../widgets/desktop_song_table_row.dart';
import '../widgets/desktop_anchored_menu.dart';
import '../widgets/home_collapsible_header.dart';
import '../widgets/mini_player.dart';
import '../widgets/song_action_sheets.dart';
import '../widgets/toast.dart';
import 'artist_detail_page.dart';
import 'cloud_history_format.dart';
import 'login_page.dart';

/// 播放历史 / 「我的 → 最近」统一页面。
///
/// - 「全部」：本机历史与云端播放记录按歌曲合并去重（同一首歌同时出现在两端
///   只展示一行，时间取较新的一次），按播放时间倒序排列，并标注来源；
/// - 「本机」：只保存在这台设备上的播放记录；可清空本机历史；
/// - 「云端」：酷狗账号的云端播放记录（[CloudHistoryController] 同步缓存、
///   断点增量、删除墓碑）；未登录展示登录引导；
/// - 默认停留在「全部」。本机历史始终记录；云端自动上传由
///   [PlaybackReportService] 的「同步播放记录」开关控制（默认关闭，入口在
///   设置 → 播放设置 → 内容与数据）。页面右上角提供上传图标，点击确认后
///   一次性上传本机历史中尚未同步的在线歌曲；勾选「下次不再提示」后直接上传。
class PlaybackHistoryPage extends StatefulWidget {
  const PlaybackHistoryPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    this.cloudCache,
    this.loginPageBuilder,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 云端同步缓存；不传时使用共享文件缓存（生产入口）。
  final CloudHistoryCache? cloudCache;

  /// 自定义登录页构建（默认打开 [LoginPage]；测试可注入替身）。
  final WidgetBuilder? loginPageBuilder;

  @override
  State<PlaybackHistoryPage> createState() => _PlaybackHistoryPageState();
}

class _PlaybackHistoryPageState extends State<PlaybackHistoryPage> {
  static const int _tabAll = 0;
  static const int _tabLocal = 1;
  static const int _tabCloud = 2;
  static const List<String> _tabs = <String>['全部', '本机', '云端'];

  late final CloudHistoryController _cloud;
  late final PageController _pageController;
  int _tab = _tabAll;

  List<PlaybackHistoryEntry> _localEntries = const <PlaybackHistoryEntry>[];
  bool _localLoading = true;
  Object? _localError;

  bool _uploading = false;
  bool _selectionMode = false;
  final Set<String> _selectedKeys = <String>{};
  bool _deleting = false;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _tab);
    _cloud = CloudHistoryController(
      api: widget.api,
      auth: widget.auth,
      cache: widget.cloudCache ?? CloudHistoryCache.shared,
      onTransientError: (error) {
        if (mounted) Toast.error(friendlyServiceErrorMessage(error));
      },
    );
    _cloud.addListener(_onCloudChanged);
    unawaited(_cloud.start());
    unawaited(_loadLocal());
  }

  @override
  void dispose() {
    _cloud.removeListener(_onCloudChanged);
    _cloud.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _onCloudChanged() {
    if (mounted) setState(() {});
  }

  void _exitSelection() {
    if (!_selectionMode && _selectedKeys.isEmpty) return;
    setState(() {
      _selectionMode = false;
      _selectedKeys.clear();
    });
  }

  void _enterSelection() {
    if (_selectionMode) return;
    setState(() {
      _selectionMode = true;
      _selectedKeys.clear();
    });
  }

  void _switchTab(int index) {
    if (!_pageController.hasClients) {
      _onPageChanged(index);
      return;
    }
    final currentPage = _pageController.page?.round() ?? _tab;
    if (currentPage == index) return;
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  void _onPageChanged(int index) {
    if (index == _tab) return;
    setState(() => _tab = index);
  }

  void _toggleSelected(_HistoryEntryView entry) {
    if (!_selectionMode) return;
    setState(() {
      if (!_selectedKeys.add(entry.mergeKey)) {
        _selectedKeys.remove(entry.mergeKey);
      }
    });
  }

  void _toggleSelectAll(List<_HistoryEntryView> entries) {
    final allKeys = <String>{for (final entry in entries) entry.mergeKey};
    final allSelected =
        allKeys.isNotEmpty && allKeys.every(_selectedKeys.contains);
    setState(() {
      if (allSelected) {
        _selectedKeys.removeAll(allKeys);
      } else {
        _selectedKeys.addAll(allKeys);
      }
    });
  }

  List<_HistoryEntryView> _selectedEntries(List<_HistoryEntryView> entries) {
    return <_HistoryEntryView>[
      for (final entry in entries)
        if (_selectedKeys.contains(entry.mergeKey)) entry,
    ];
  }

  Future<void> _loadLocal() async {
    setState(() {
      _localLoading = true;
      _localError = null;
    });
    try {
      final entries = await widget.player.getPlaybackHistoryEntries(limit: 500);
      if (!mounted) return;
      setState(() {
        _localEntries = entries;
        _localLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _localError = error;
        _localLoading = false;
      });
    }
  }

  Future<void> _refresh() async {
    await Future.wait(<Future<void>>[
      _loadLocal(),
      if (_cloud.isLoggedIn) _cloud.refresh(),
    ]);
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

  List<_HistoryEntryView> _localViews() {
    return <_HistoryEntryView>[
      for (var i = 0; i < _localEntries.length; i++)
        _HistoryEntryView(
          mergeKey: _localMergeKey(_localEntries[i].song, i),
          song: _localEntries[i].song,
          playedAt: _localEntries[i].playedAt,
          fromLocal: true,
          fromCloud: false,
        ),
    ];
  }

  List<_HistoryEntryView> _cloudViews() {
    final views = <_HistoryEntryView>[];
    for (final item in _cloud.items) {
      final song = cloudHistoryDisplaySong(item);
      if (song == null) continue;
      final mxid = CloudHistoryReplay.effectiveMixSongId(item);
      final hash = item.info?.hash.trim().toLowerCase() ?? '';
      final key = mxid != null
          ? 'mxid:$mxid'
          : hash.isNotEmpty
          ? 'hash:$hash'
          : 'cloud:${CloudHistoryController.itemKey(item)}';
      views.add(
        _HistoryEntryView(
          mergeKey: key,
          song: song,
          playedAt: cloudHistoryPlayedAt(item.playedAtUnixSeconds),
          fromLocal: false,
          fromCloud: true,
          cloudItem: item,
        ),
      );
    }
    return views;
  }

  List<_HistoryEntryView> _mergedViews() {
    final byKey = <String, _HistoryEntryView>{};
    final hashToKey = <String, String>{};
    final order = <String, int>{};
    var nextOrder = 0;

    for (final entry in _localEntries) {
      final key = _localMergeKey(entry.song, nextOrder);
      if (byKey.containsKey(key)) continue;
      byKey[key] = _HistoryEntryView(
        mergeKey: key,
        song: entry.song,
        playedAt: entry.playedAt,
        fromLocal: true,
        fromCloud: false,
      );
      order[key] = nextOrder++;
      final hash = entry.song.hash.trim().toLowerCase();
      if (hash.isNotEmpty) hashToKey.putIfAbsent(hash, () => key);
    }

    for (final item in _cloud.items) {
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
        byKey[key] = _HistoryEntryView(
          mergeKey: key,
          song: existing.song,
          playedAt: _later(existing.playedAt, time),
          fromLocal: existing.fromLocal,
          fromCloud: true,
          cloudItem: item,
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
        byKey[newKey] = _HistoryEntryView(
          mergeKey: newKey,
          song: existing.song,
          playedAt: _later(existing.playedAt, time),
          fromLocal: existing.fromLocal,
          fromCloud: true,
          cloudItem: item,
        );
        continue;
      }
      byKey[newKey] = _HistoryEntryView(
        mergeKey: newKey,
        song: song,
        playedAt: time,
        fromLocal: false,
        fromCloud: true,
        cloudItem: item,
      );
      order[newKey] = nextOrder++;
      if (hash.isNotEmpty) hashToKey.putIfAbsent(hash, () => newKey);
    }

    final list = byKey.values.toList();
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

  // ---- 交互 ----

  Future<void> _confirmClearLocal() async {
    final confirmed = await showAppConfirmDialog(
      context,
      title: '清空本机播放历史',
      message: '确定要清空这台设备上的全部播放历史吗？云端记录不受影响，此操作不可恢复。',
      confirmText: '清空',
    );
    if (!confirmed || !mounted) return;
    await widget.player.clearPlaybackHistory();
    if (!mounted) return;
    Toast.success('已清空本机播放历史');
    await _loadLocal();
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

  Future<void> _addSongToPlaylist(Song song) async {
    await showAddToPlaylistSheet(
      context: context,
      auth: widget.auth,
      song: song,
    );
  }

  void _play(_HistoryEntryView entry, List<_HistoryEntryView> all) {
    if (!entry.playable) return;
    if (openPlayerIfSameSong(
      context,
      player: widget.player,
      auth: widget.auth,
      song: entry.song,
    )) {
      return;
    }
    final queue = <Song>[
      for (final other in all)
        if (other.playable) other.song,
    ];
    if (!queue.any((s) => s.hash == entry.song.hash && s.id == entry.song.id)) {
      queue.add(entry.song);
    }
    unawaited(widget.player.playSong(entry.song, queue: queue));
  }

  void _playAll(List<_HistoryEntryView> all) {
    final playable = <_HistoryEntryView>[
      for (final entry in all)
        if (entry.playable) entry,
    ];
    if (playable.isEmpty) return;
    _play(playable.first, playable);
  }

  List<Song> _playableSongs(List<_HistoryEntryView> entries) {
    return <Song>[
      for (final entry in entries)
        if (entry.playable) entry.song,
    ];
  }

  Future<void> _queueSelected(List<_HistoryEntryView> selected) async {
    final songs = _playableSongs(selected);
    if (songs.isEmpty) {
      Toast.info('选中的歌曲不可播放');
      return;
    }
    try {
      final added = await widget.player.addSongsToQueue(songs);
      if (!mounted) return;
      Toast.show(added > 0 ? '已将 $added 首设为下一首播放' : '选中的歌曲已在播放队列中');
    } catch (error) {
      Toast.error('添加失败：$error');
    }
    if (mounted) _exitSelection();
  }

  Future<void> _downloadSelected(List<_HistoryEntryView> selected) async {
    final downloads = widget.player.downloadController;
    if (downloads == null) {
      Toast.error('下载功能不可用');
      return;
    }
    final songs = _playableSongs(selected);
    if (songs.isEmpty) {
      Toast.info('选中的歌曲不可播放');
      return;
    }
    try {
      final result = await downloads.enqueueBatch(
        songs,
        widget.player.audioQuality,
      );
      if (!mounted) return;
      final parts = <String>['已加入下载队列 ${result.enqueued} 首'];
      if (result.skipped > 0) parts.add('已跳过 ${result.skipped} 首（已下载/下载中）');
      if (result.failed > 0) parts.add('失败 ${result.failed} 首');
      Toast.success(parts.join('，'));
    } catch (_) {
      Toast.error('加入下载队列失败');
    }
    if (mounted) _exitSelection();
  }

  Future<void> _addSelected(List<_HistoryEntryView> selected) async {
    final songs = _playableSongs(selected);
    if (songs.isEmpty) {
      Toast.info('选中的歌曲不可播放');
      return;
    }
    await showAddSongsToPlaylistSheet(
      context: context,
      auth: widget.auth,
      songs: songs,
    );
    if (mounted) _exitSelection();
  }

  /// 多选删除：本机记录按 hash 从本地存储移除；云端记录走
  /// `removeYouthPlayHistory`（op=0 墓碑）。「全部」里同一首歌两边都有时
  /// 会一并删除，任一边失败会提示失败数量。
  Future<void> _deleteSelected(List<_HistoryEntryView> selected) async {
    if (selected.isEmpty || _deleting) return;
    final count = selected.length;
    final message = switch (_tab) {
      _tabLocal => '确定要删除选中的 $count 条本机播放记录吗？删除后无法恢复。',
      _tabCloud => '确定要删除选中的 $count 条云端播放记录吗？删除后将不再出现在云端历史中。',
      _ => '确定要删除选中的 $count 条播放记录吗？同时存在于本机和云端的记录会一并删除。',
    };
    final confirmed = await showAppConfirmDialog(
      context,
      title: '删除播放记录',
      message: message,
      confirmText: '删除',
    );
    if (!confirmed || !mounted) return;
    setState(() => _deleting = true);

    var localOk = true;
    final localHashes = <String>[
      for (final entry in selected)
        if (entry.fromLocal && entry.song.hash.trim().isNotEmpty)
          entry.song.hash,
    ];
    if (localHashes.isNotEmpty) {
      try {
        await widget.player.removePlaybackHistorySongs(localHashes);
        if (mounted) await _loadLocal();
      } catch (_) {
        localOk = false;
      }
    }

    final cloudOutcomes = <CloudHistoryDeleteOutcome?>[];
    for (final entry in selected) {
      final item = entry.cloudItem;
      if (item == null) {
        cloudOutcomes.add(null);
        continue;
      }
      cloudOutcomes.add(await _cloud.deleteRecord(item));
    }
    if (!mounted) return;

    var removed = 0;
    var failed = 0;
    for (var i = 0; i < selected.length; i++) {
      final entry = selected[i];
      final localFailed = entry.fromLocal && !localOk;
      final outcome = cloudOutcomes[i];
      final cloudFailed =
          entry.cloudItem != null && (outcome == null || !outcome.deleted);
      if (localFailed || cloudFailed) {
        failed++;
      } else {
        removed++;
      }
    }
    setState(() {
      _deleting = false;
      _selectionMode = false;
      _selectedKeys.clear();
    });
    if (failed == 0) {
      Toast.success('已删除 $removed 条播放记录');
    } else if (removed == 0) {
      Toast.error('删除失败，请稍后重试');
    } else {
      Toast.info('已删除 $removed 条，$failed 条删除失败');
    }
  }

  /// 右上角上传图标：默认先确认，勾选「下次不再提示」后直接上传。
  Future<void> _handleUploadPressed() async {
    if (_uploading) return;
    final skipPrompt = await PlaybackReportService.instance
        .isUploadPromptDisabled();
    if (!mounted) return;
    if (!skipPrompt) {
      final result = await showAppConfirmWithOptionDialog(
        context,
        title: '上传本机记录到云端？',
        message:
            '将把本机播放历史中尚未同步的在线歌曲上传到酷狗云端。\n\n'
            '此操作只上传现有记录；以后新播放是否自动上传，可在「设置 → 播放设置」中开启。',
        optionLabel: '下次不再提示',
        confirmText: '上传',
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
  ///
  /// 不改动「自动上传」开关：以后是否随播放自动上报由设置决定。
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
    setState(() {
      _uploading = true;
    });
    try {
      // 等首次/增量同步结束，拿到云端现有记录用于跳过已同步条目。
      await _cloud.waitForSyncIdle();
      if (!mounted) return;

      final cloudTimes = <String, int>{};
      for (final item in _cloud.items) {
        final id = CloudHistoryReplay.effectiveMixSongId(item);
        if (id == null) continue;
        final at = item.playedAtUnixSeconds;
        if (at > (cloudTimes['$id'] ?? 0)) cloudTimes['$id'] = at;
      }
      final now = DateTime.now();
      final pending = <_PendingUpload>[];
      var eligible = 0;
      for (var i = 0; i < _localEntries.length; i++) {
        final entry = _localEntries[i];
        final mxid = PlaybackReportService.mixSongIdOf(entry.song);
        if (mxid == null) continue;
        eligible++;
        // 升级前的旧记录没有播放时间：按本机顺序回推近似时间，避免全部落在
        // 同一秒；新版本记录都有真实 playedAt。
        final at =
            entry.playedAt?.millisecondsSinceEpoch ??
            now.subtract(Duration(minutes: i + 1)).millisecondsSinceEpoch;
        final seconds = at ~/ 1000;
        if ((cloudTimes[mxid] ?? 0) >= seconds) continue;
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
      const batchSize = 4;
      for (var i = 0; i < pending.length; i += batchSize) {
        final end = i + batchSize > pending.length
            ? pending.length
            : i + batchSize;
        final batch = pending.sublist(i, end);
        final results = await Future.wait<bool>([
          for (final upload in batch) _uploadOne(upload),
        ]);
        for (final ok in results) {
          if (ok) {
            accepted++;
          } else {
            failed++;
          }
        }
        if (!mounted) return;
      }
      if (!mounted) return;
      setState(() => _uploading = false);
      if (failed == 0) {
        Toast.success('已同步 $accepted 首到云端');
      } else if (accepted == 0) {
        Toast.error('同步失败，请稍后重试');
      } else {
        Toast.info('已同步 $accepted 首，$failed 首失败');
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

  Future<bool> _uploadOne(_PendingUpload upload) async {
    try {
      final result = await widget.api.uploadYouthPlayHistory(
        mixSongId: upload.mxid,
        operatedAt: upload.operatedAt,
        playCount: 1,
        operation: 1,
      );
      return result.accepted;
    } catch (_) {
      return false;
    }
  }

  // ---- 构建 ----

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final merged = _mergedViews();
    final local = _localViews();
    final cloud = _cloudViews();
    final current = switch (_tab) {
      _tabLocal => local,
      _tabCloud => cloud,
      _ => merged,
    };

    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) {
          _exitSelection();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text(
            '播放历史',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          actions: [
            if (!_selectionMode) ...[
              if (_tab == _tabLocal && local.isNotEmpty)
                IconButton(
                  tooltip: '清空本机记录',
                  onPressed: _confirmClearLocal,
                  icon: const Icon(Icons.delete_sweep_outlined),
                ),
              IconButton(
                tooltip: '上传本机记录到云端',
                onPressed: _uploading
                    ? null
                    : () => unawaited(_handleUploadPressed()),
                icon: _uploading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cloud_upload_outlined),
              ),
            ],
          ],
        ),
        body: AdaptiveContentPadding(
          child: Stack(
            children: [
              Column(
                children: [
                  const SizedBox(height: 4),
                  HomeCapsuleTabBar(
                    selectedIndex: _tab,
                    pageTracker: _pageController,
                    onTabSelected: _switchTab,
                    tabs: _tabs,
                    height: 40,
                  ),
                  const SizedBox(height: 4),
                  _buildListHeader(context, current, merged.length, _tab),
                  Expanded(
                    child: PageView(
                      key: const Key('playback_history_tabs_page_view'),
                      controller: _pageController,
                      physics: const PageScrollPhysics(),
                      onPageChanged: _onPageChanged,
                      children: [
                        _buildTabBody(context, _tabAll, merged, local, cloud),
                        _buildTabBody(context, _tabLocal, merged, local, cloud),
                        _buildTabBody(context, _tabCloud, merged, local, cloud),
                      ],
                    ),
                  ),
                ],
              ),
              if (_selectionMode)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: bottomInset > 0 ? bottomInset + 10 : 16,
                  child: _buildSelectionBar(context, current),
                )
              else
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: bottomInset + 10,
                  child: MiniPlayerSlot(
                    player: widget.player,
                    auth: widget.auth,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTabBody(
    BuildContext context,
    int tab,
    List<_HistoryEntryView> merged,
    List<_HistoryEntryView> local,
    List<_HistoryEntryView> cloud,
  ) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final slivers = <Widget>[
      if (tab == _tabAll) ..._buildAllSlivers(context, merged),
      if (tab == _tabLocal) ..._buildLocalSlivers(context, local),
      if (tab == _tabCloud) ..._buildCloudSlivers(context, cloud),
      SliverToBoxAdapter(
        child: SizedBox(height: bottomInset + (_selectionMode ? 130 : 110)),
      ),
    ];
    return RefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        key: PageStorageKey<String>('playback_history_tab_$tab'),
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: slivers,
      ),
    );
  }

  Widget _buildListHeader(
    BuildContext context,
    List<_HistoryEntryView> current,
    int mergedCount,
    int tab,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    if (_selectionMode) {
      final selectedCount = _selectedEntries(current).length;
      final allSelected = current.isNotEmpty && selectedCount == current.length;
      // 与歌单页多选头保持一致：圆形全选 + 已选计数 + 主题色「完成」胶囊。
      return Container(
        color: cs.surface,
        padding: const EdgeInsets.fromLTRB(12, 6, 16, 4),
        child: Row(
          children: [
            MusicCircleCheckbox(
              value: allSelected,
              onChanged: current.isEmpty
                  ? null
                  : (_) => _toggleSelectAll(current),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: current.isEmpty ? null : () => _toggleSelectAll(current),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  '全选',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '已选 $selectedCount 首',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Material(
              color: cs.primary.withValues(alpha: isDark ? .22 : .12),
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: _deleting ? null : _exitSelection,
                mouseCursor: SystemMouseCursors.click,
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  alignment: Alignment.center,
                  child: Text(
                    '完成',
                    style: TextStyle(
                      color: cs.primary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    final localCount = _localEntries.length;
    final cloudCount = _cloud.items.length;
    final duplicateCount = localCount + cloudCount - mergedCount;
    final subtitle = switch (tab) {
      _tabLocal => '只保存在这台设备上',
      _tabCloud => _cloud.isLoggedIn ? '来自酷狗账号的云端播放记录' : '登录酷狗账号后可查看云端记录',
      _ =>
        _cloud.isLoggedIn
            ? (duplicateCount > 0
                  ? '本机 $localCount · 云端 $cloudCount · 合并重复 $duplicateCount'
                  : '本机 $localCount 首 · 云端 $cloudCount 首')
            : '本机 $localCount 首 · 登录后还能看到云端足迹',
    };
    final canPlayAll = current.any((entry) => entry.playable);
    return Container(
      color: cs.surface,
      padding: const EdgeInsets.fromLTRB(18, 2, 8, 2),
      child: Row(
        children: [
          _CirclePlayButton(
            tooltip: '播放全部',
            onTap: canPlayAll ? () => _playAll(current) : null,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${current.length} 首歌曲',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11,
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '多选',
            onPressed: current.isEmpty ? null : _enterSelection,
            icon: const Icon(Icons.checklist_rounded),
          ),
        ],
      ),
    );
  }

  Widget _buildSelectionBar(
    BuildContext context,
    List<_HistoryEntryView> entries,
  ) {
    final selected = _selectedEntries(entries);
    final canAct = selected.isNotEmpty && !_deleting;
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: .12)
              : cs.outlineVariant.withValues(alpha: .5),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? .28 : .12),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: isDark ? const Color(0xFF1E2433) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: _SelectionActionButton(
                  icon: Icons.queue_music_rounded,
                  label: '下一首',
                  onTap: canAct
                      ? () => unawaited(_queueSelected(selected))
                      : null,
                ),
              ),
              Expanded(
                child: _SelectionActionButton(
                  icon: Icons.playlist_add_rounded,
                  label: '加歌单',
                  onTap: canAct
                      ? () => unawaited(_addSelected(selected))
                      : null,
                ),
              ),
              Expanded(
                child: _SelectionActionButton(
                  icon: Icons.download_rounded,
                  label: '下载',
                  onTap: canAct
                      ? () => unawaited(_downloadSelected(selected))
                      : null,
                ),
              ),
              Expanded(
                child: _SelectionActionButton(
                  icon: Icons.delete_outline_rounded,
                  label: _deleting ? '删除中…' : '删除',
                  danger: true,
                  busy: _deleting,
                  onTap: canAct
                      ? () => unawaited(_deleteSelected(selected))
                      : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- 各 Tab 的 slivers ----

  List<Widget> _buildAllSlivers(
    BuildContext context,
    List<_HistoryEntryView> entries,
  ) {
    if (_localLoading &&
        _localEntries.isEmpty &&
        _cloud.items.isEmpty &&
        _localError == null) {
      return const <Widget>[_LoadingSliver()];
    }
    if (_localError != null && _localEntries.isEmpty && _cloud.items.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: AppErrorView(
            message: friendlyServiceErrorMessage(_localError!),
            onRetry: () => unawaited(_loadLocal()),
          ),
        ),
      ];
    }
    final slivers = <Widget>[];
    if (_cloud.isLoggedIn &&
        _cloud.initialError != null &&
        _cloud.items.isEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: _CloudErrorBanner(
            message: '云端记录加载失败，当前仅显示本机记录',
            onRetry: () => unawaited(_cloud.retrySync()),
          ),
        ),
      );
    }
    if (entries.isEmpty) {
      slivers.add(
        const SliverToBoxAdapter(
          child: AppEmptyState(
            icon: Icons.history_rounded,
            title: '还没有播放记录',
            subtitle: '播放过的歌曲会显示在这里；登录后还能看到云端的听歌足迹',
          ),
        ),
      );
      return slivers;
    }
    slivers.add(_entriesSliver(entries));
    return slivers;
  }

  List<Widget> _buildLocalSlivers(
    BuildContext context,
    List<_HistoryEntryView> entries,
  ) {
    if (_localLoading && entries.isEmpty) {
      return const <Widget>[_LoadingSliver()];
    }
    if (_localError != null && entries.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: AppErrorView(
            message: friendlyServiceErrorMessage(_localError!),
            onRetry: () => unawaited(_loadLocal()),
          ),
        ),
      ];
    }
    if (entries.isEmpty) {
      return const <Widget>[
        SliverToBoxAdapter(
          child: AppEmptyState(
            icon: Icons.history_rounded,
            title: '还没有本机播放记录',
            subtitle: '在本机播放过的歌曲会显示在这里',
          ),
        ),
      ];
    }
    return <Widget>[_entriesSliver(entries, localStyle: true)];
  }

  List<Widget> _buildCloudSlivers(
    BuildContext context,
    List<_HistoryEntryView> entries,
  ) {
    if (!_cloud.isLoggedIn) {
      return <Widget>[
        SliverToBoxAdapter(
          child: AppEmptyState(
            icon: Icons.cloud_outlined,
            title: '登录后查看云端播放记录',
            subtitle: '登录酷狗账号后，可在这里查看云端同步的听歌足迹',
            action: FilledButton.tonalIcon(
              onPressed: () => unawaited(_goLogin()),
              icon: const Icon(Icons.login_rounded),
              label: const Text('去登录'),
            ),
          ),
        ),
      ];
    }
    if (_cloud.initialLoading ||
        (_cloud.syncing &&
            _cloud.items.isEmpty &&
            _cloud.initialError == null)) {
      return const <Widget>[_LoadingSliver()];
    }
    if (_cloud.initialError != null && _cloud.items.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: AppErrorView(
            message: friendlyServiceErrorMessage(_cloud.initialError!),
            onRetry: () => unawaited(_cloud.retrySync()),
          ),
        ),
      ];
    }
    if (entries.isEmpty && !_cloud.hasMore) {
      return <Widget>[
        SliverToBoxAdapter(
          child: AppEmptyState(
            icon: Icons.cloud_done_outlined,
            title: '云端还没有听歌记录',
            subtitle: '点击右上角的上传图标把本机记录同步到云端，或开启自动上传后用同一账号听歌',
          ),
        ),
      ];
    }
    final slivers = <Widget>[_entriesSliver(entries)];
    final footer = _buildCloudFooter(context);
    if (footer != null) {
      slivers.add(SliverToBoxAdapter(child: footer));
    }
    return slivers;
  }

  Widget _entriesSliver(
    List<_HistoryEntryView> entries, {
    bool localStyle = false,
  }) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
      sliver: SliverList.builder(
        itemCount: entries.length,
        itemBuilder: (context, index) {
          final entry = entries[index];
          // 移动端列表不展示日期分组与行内时间；PC / Mac 桌面端保留时间信息。
          final showTime = isDesktopFormFactor;
          final day = showTime ? _dayLabel(entry.playedAt) : null;
          final prevDay = showTime && index > 0
              ? _dayLabel(entries[index - 1].playedAt)
              : null;
          final selected =
              _selectionMode && _selectedKeys.contains(entry.mergeKey);
          final row = localStyle
              ? _buildLocalRow(entry, entries, selected: selected)
              : _HistoryRow(
                  song: entry.song,
                  subtitle: _entrySubtitle(entry),
                  playable: entry.playable,
                  highlighted: selected,
                  onTap: _selectionMode
                      ? () => _toggleSelected(entry)
                      : (entry.playable ? () => _play(entry, entries) : null),
                  leading: _selectionMode
                      ? _selectionCheckbox(entry, selected)
                      : null,
                  trailing: _selectionMode
                      ? null
                      : Builder(
                          builder: (menuContext) => AppSongRowMenuButton(
                            onPressed: () => _showRowMenu(menuContext, entry),
                          ),
                        ),
                );
          if (!showTime || day == prevDay) return row;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (index > 0) const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: AppSectionHeader(title: day ?? '更早'),
              ),
              const SizedBox(height: 2),
              row,
            ],
          );
        },
      ),
    );
  }

  Widget _selectionCheckbox(_HistoryEntryView entry, bool selected) {
    return MusicCircleCheckbox(
      value: selected,
      onChanged: (_) => _toggleSelected(entry),
    );
  }

  Widget _buildLocalRow(
    _HistoryEntryView entry,
    List<_HistoryEntryView> all, {
    required bool selected,
  }) {
    return AppSongRow(
      song: entry.song,
      player: widget.player,
      onTap: _selectionMode
          ? () => _toggleSelected(entry)
          : () => _play(entry, all),
      subtitle: _localSubtitle(entry),
      highlighted: _selectionMode && selected,
      leading: _selectionMode ? _selectionCheckbox(entry, selected) : null,
      trailing: _selectionMode
          ? const <Widget>[]
          : [
              Builder(
                builder: (moreButtonContext) {
                  return AppSongRowMenuButton(
                    onPressed: () => _showRowMenu(moreButtonContext, entry),
                  );
                },
              ),
            ],
    );
  }

  /// 行尾更多菜单：与歌单歌曲行一致，放下一首/加歌单/看歌手/下载/删除。
  void _showRowMenu(BuildContext anchorContext, _HistoryEntryView entry) {
    final song = entry.song;
    final downloads = widget.player.downloadController;
    unawaited(
      showSongActionSheet(
        context: anchorContext,
        anchor: anchorBelow(anchorContext),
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
              onTap: () => _addSongToPlaylist(song),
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
            onTap: () => unawaited(_deleteSelected([entry])),
          ),
        ],
      ),
    );
  }

  String _localSubtitle(_HistoryEntryView entry) {
    final parts = <String>[];
    if (entry.song.artist.trim().isNotEmpty) parts.add(entry.song.artist);
    final time = entry.playedAt;
    if (isDesktopFormFactor && time != null) {
      parts.add(
        '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}',
      );
    }
    return parts.isEmpty ? '未知歌手' : parts.join(' · ');
  }

  String _entrySubtitle(_HistoryEntryView entry) {
    final cloudItem = entry.cloudItem;
    if (cloudItem != null && entry.fromCloud) {
      // 合并视图可能采用更新的一次本机播放时间，副标题跟随合并后的时间。
      return cloudHistorySubtitle(
        cloudItem,
        playedAt: entry.playedAt,
        includeTime: isDesktopFormFactor,
        includeDuration: isDesktopFormFactor,
      );
    }
    return _localSubtitle(entry);
  }

  String? _dayLabel(DateTime? time) {
    if (time == null) return null;
    return '${time.year}年${time.month}月${time.day}日';
  }

  Widget? _buildCloudFooter(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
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
            Text(
              '继续同步失败',
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => unawaited(_cloud.retrySync()),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_cloud.syncing) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: Text(
            '正在同步中…',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
      );
    }
    if (_cloud.hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: OutlinedButton(
            onPressed: () => unawaited(_cloud.loadMore()),
            child: const Text('继续同步更新记录'),
          ),
        ),
      );
    }
    if (_cloud.items.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Center(
        child: Text(
          '没有更多记录了',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _HistoryEntryView {
  const _HistoryEntryView({
    required this.mergeKey,
    required this.song,
    this.playedAt,
    required this.fromLocal,
    required this.fromCloud,
    this.cloudItem,
  });

  final String mergeKey;
  final Song song;
  final DateTime? playedAt;
  final bool fromLocal;
  final bool fromCloud;
  final CloudPlayHistoryItem? cloudItem;

  bool get playable => song.hash.trim().isNotEmpty;
}

class _PendingUpload {
  const _PendingUpload({required this.mxid, required this.operatedAt});

  final String mxid;
  final int operatedAt;
}

class _LoadingSliver extends StatelessWidget {
  const _LoadingSliver();

  @override
  Widget build(BuildContext context) {
    return const SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: 60),
        child: Center(child: CircularProgressIndicator()),
      ),
    );
  }
}

class _CloudErrorBanner extends StatelessWidget {
  const _CloudErrorBanner({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(18, 10, 18, 0),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: cs.errorContainer.withValues(alpha: .35),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_rounded, size: 18, color: cs.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.song,
    required this.subtitle,
    required this.playable,
    this.highlighted = false,
    this.onTap,
    this.leading,
    this.trailing,
  });

  final Song song;
  final String subtitle;
  final bool playable;
  final bool highlighted;
  final VoidCallback? onTap;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          decoration: BoxDecoration(
            color: highlighted
                ? cs.primary.withValues(alpha: .10)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
          child: Row(
            children: [
              if (leading != null) ...[leading!, const SizedBox(width: 2)],
              Opacity(
                opacity: playable ? 1 : 0.55,
                child: Artwork(url: song.coverUrl, size: 46, borderRadius: 8),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: playable
                            ? cs.onSurface
                            : cs.onSurface.withValues(alpha: .55),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectionActionButton extends StatelessWidget {
  const _SelectionActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool danger;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isEnabled = onTap != null && !busy;
    final color = !isEnabled
        ? colorScheme.onSurface.withValues(alpha: isDark ? .28 : .32)
        : danger
        ? colorScheme.error
        : colorScheme.onSurface;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        mouseCursor: isEnabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        borderRadius: BorderRadius.circular(14),
        splashColor: (danger ? colorScheme.error : colorScheme.primary)
            .withValues(alpha: .12),
        highlightColor: (danger ? colorScheme.error : colorScheme.primary)
            .withValues(alpha: .06),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy)
                SizedBox.square(
                  dimension: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: color,
                  ),
                )
              else
                Icon(icon, color: color, size: 22),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: color,
                  fontWeight: isEnabled ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CirclePlayButton extends StatelessWidget {
  const _CirclePlayButton({required this.onTap, this.tooltip});

  final VoidCallback? onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final enabled = onTap != null;
    final button = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: enabled
            ? colorScheme.primary.withValues(alpha: isDark ? .18 : .12)
            : colorScheme.onSurface.withValues(alpha: .06),
        shape: BoxShape.circle,
      ),
      child: Icon(
        Icons.play_arrow_rounded,
        color: enabled
            ? colorScheme.primary
            : colorScheme.onSurface.withValues(alpha: .3),
        size: 22,
      ),
    );
    final ink = Material(
      color: Colors.transparent,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        mouseCursor: SystemMouseCursors.click,
        child: button,
      ),
    );
    if (tooltip == null) return ink;
    return Tooltip(message: tooltip!, child: ink);
  }
}
