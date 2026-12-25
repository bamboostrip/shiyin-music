import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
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
/// - 游标分页：以 `cursor`（bp）+ `hasMore` 驱动「加载更多」，失败可重试；
/// - 墓碑过滤：`op=0`（[CloudPlayHistoryItem.isTombstone]）不展示；
/// - 支持下拉刷新与删除云端记录（删除前确认，成功后本地移除）；
/// - 未登录展示登录引导；登录/切号后重新加载并丢弃旧响应。
class CloudHistoryPage extends StatefulWidget {
  const CloudHistoryPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    this.loginPageBuilder,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;

  /// 自定义登录页构建（默认打开 [LoginPage]；测试可注入替身）。
  final WidgetBuilder? loginPageBuilder;

  @override
  State<CloudHistoryPage> createState() => _CloudHistoryPageState();
}

class _CloudHistoryPageState extends State<CloudHistoryPage> {
  static const int _deviceType = 1;

  final List<CloudPlayHistoryItem> _items = <CloudPlayHistoryItem>[];
  final Set<String> _deletingKeys = <String>{};

  bool _initialLoading = false;
  Object? _initialError;
  String? _cursor;
  bool _hasMore = false;
  bool _loadingMore = false;
  Object? _loadMoreError;

  /// 请求代次：刷新/登录态变化后递增，旧响应返回时直接丢弃。
  int _requestSerial = 0;

  bool _lastLoggedIn = false;
  String? _lastUserId;
  int? _lastRevision;

  @override
  void initState() {
    super.initState();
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
    if (!mounted) return;
    setState(() {
      _items.clear();
      _deletingKeys.clear();
      _cursor = null;
      _hasMore = false;
      _initialLoading = false;
      _initialError = null;
      _loadingMore = false;
      _loadMoreError = null;
    });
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
    if (!_authIsLoggedIn()) return;
    await _loadFirstPage(fromRefresh: true);
  }

  Future<void> _loadFirstPage({bool fromRefresh = false}) async {
    final serial = ++_requestSerial;
    setState(() {
      _initialError = null;
      _loadMoreError = null;
      _loadingMore = false;
      if (!fromRefresh) {
        _initialLoading = true;
        _items.clear();
        _deletingKeys.clear();
        _cursor = null;
        _hasMore = false;
      }
    });
    try {
      final page = await widget.api.youthPlayHistory(deviceType: _deviceType);
      if (!mounted || serial != _requestSerial) return;
      final visible = _visibleItems(page.items);
      setState(() {
        _initialLoading = false;
        _initialError = null;
        _items
          ..clear()
          ..addAll(visible);
        _deletingKeys.clear();
        _cursor = page.cursor;
        _hasMore = page.hasMore && (page.cursor?.isNotEmpty ?? false);
      });
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      if (fromRefresh && _items.isNotEmpty) {
        setState(() => _initialLoading = false);
        Toast.error(friendlyServiceErrorMessage(error));
      } else {
        setState(() {
          _initialLoading = false;
          _initialError = error;
        });
      }
    }
  }

  Future<void> _loadMore() async {
    final cursor = _cursor;
    if (_initialLoading ||
        _loadingMore ||
        !_hasMore ||
        cursor == null ||
        cursor.isEmpty) {
      return;
    }
    final serial = _requestSerial;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final page = await widget.api.youthPlayHistory(
        bp: cursor,
        deviceType: _deviceType,
      );
      if (!mounted || serial != _requestSerial) return;
      final existingKeys = _items.map(_itemKey).toSet();
      final next = _visibleItems(
        page.items,
      ).where((item) => !existingKeys.contains(_itemKey(item)));
      setState(() {
        _loadingMore = false;
        _loadMoreError = null;
        _items.addAll(next);
        _cursor = page.cursor;
        _hasMore = page.hasMore && (page.cursor?.isNotEmpty ?? false);
      });
    } catch (error) {
      if (!mounted || serial != _requestSerial) return;
      setState(() {
        _loadingMore = false;
        _loadMoreError = error;
      });
    }
  }

  Future<void> _deleteItem(CloudPlayHistoryItem item) async {
    final mixSongId = item.mixSongId;
    if (mixSongId == null) return;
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
    if (!confirmed || !mounted) return;
    if (_deletingKeys.contains(key)) return;
    setState(() => _deletingKeys.add(key));
    try {
      final result = await widget.api.removeYouthPlayHistory(
        '$mixSongId',
        operatedAt: item.playedAtUnixSeconds > 0
            ? item.playedAtUnixSeconds
            : null,
      );
      if (!mounted) return;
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
        _items.removeWhere((it) => _itemKey(it) == key);
      });
      Toast.success('已删除播放记录');
    } catch (error) {
      if (!mounted) return;
      setState(() => _deletingKeys.remove(key));
      Toast.error(friendlyServiceErrorMessage(error));
    }
  }

  static List<CloudPlayHistoryItem> _visibleItems(
    List<CloudPlayHistoryItem> raw,
  ) {
    return raw.where((item) => !item.isTombstone).toList();
  }

  static String _itemKey(CloudPlayHistoryItem item) {
    final historyId = item.historyId?.trim();
    if (historyId != null && historyId.isNotEmpty) return 'h:$historyId';
    return 'm:${item.mixSongId ?? ''}:${item.playedAtUnixSeconds}:'
        '${item.info?.hash ?? ''}';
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
              onPressed: _initialLoading ? null : _refresh,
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
    if (_initialLoading) {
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
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.lg,
          AppSpacing.xl * 2 + MediaQuery.paddingOf(context).bottom,
        ),
        children: _buildListChildren(context),
      ),
    );
  }

  List<Widget> _buildListChildren(BuildContext context) {
    final children = <Widget>[];
    String? lastDay;
    for (final item in _items) {
      final day = _dayLabel(item.playedAtUnixSeconds);
      if (day != null && day != lastDay) {
        if (children.isNotEmpty) {
          children.add(const SizedBox(height: AppSpacing.lg));
        }
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
            child: AppSectionHeader(title: day),
          ),
        );
        children.add(const SizedBox(height: AppSpacing.xs));
        lastDay = day;
      }
      final key = _itemKey(item);
      final song = _songFor(item);
      children.add(
        _CloudHistoryRow(
          item: item,
          subtitle: _subtitle(item),
          playable: song != null,
          deleting: _deletingKeys.contains(key),
          onTap: song == null ? null : () => _play(item, song),
          onDelete: item.mixSongId == null ? null : () => _deleteItem(item),
        ),
      );
    }
    children.add(_buildFooter(context));
    return children;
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
              '加载更多失败',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: _loadMore,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: OutlinedButton(
            onPressed: _loadMore,
            child: const Text('加载更多'),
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
