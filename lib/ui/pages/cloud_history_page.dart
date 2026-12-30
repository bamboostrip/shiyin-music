import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/cloud_history_controller.dart';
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
import 'cloud_history_format.dart';
import 'login_page.dart';

/// 云端播放记录页：
/// 登录后按时间回顾酷狗账号云端播放历史（概念版 `/youth/playhistory`）。
///
/// 同步逻辑统一收敛到 [CloudHistoryController]；本页只负责渲染、登录引导、
/// 下拉刷新与删除确认。用户侧入口已并入「我的 → 最近」的「全部 / 本机 / 云端」
/// 统一历史页，本页保留为独立的云端记录视图（与统一页共用同一份逻辑与缓存）。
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
  late final CloudHistoryController _controller;

  @override
  void initState() {
    super.initState();
    _controller = CloudHistoryController(
      api: widget.api,
      auth: widget.auth,
      cache: widget.cache,
      onTransientError: (error) {
        if (mounted) Toast.error(friendlyServiceErrorMessage(error));
      },
    );
    _controller.addListener(_onControllerChanged);
    unawaited(_controller.start());
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    super.dispose();
  }

  Future<void> _goLogin() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) =>
            widget.loginPageBuilder?.call(context) ??
            LoginPage(auth: widget.auth, api: widget.api),
      ),
    );
    if (!mounted) return;
    // 登录成功时登录页会自动 pop(true)，auth 监听通常已触发切换处理；
    // 测试替身只改状态不 notify 时由控制器按当前登录态补一次。
    _controller.handleAuthChanged();
  }

  Future<void> _deleteItem(CloudPlayHistoryItem item) async {
    final identity = _controller.identityEpoch;
    final name = item.info?.name.trim();
    final confirmed = await showAppConfirmDialog(
      context,
      title: '删除播放记录',
      message: name != null && name.isNotEmpty
          ? '确定要删除「$name」的云端播放记录吗？删除后将不再出现在云端历史中。'
          : '确定要删除这条云端播放记录吗？删除后将不再出现在云端历史中。',
      confirmText: '删除',
    );
    if (!confirmed || !mounted || identity != _controller.identityEpoch) return;
    final outcome = await _controller.deleteRecord(item);
    if (!mounted) return;
    switch (outcome.status) {
      case CloudHistoryDeleteStatus.deleted:
        Toast.success('已删除播放记录');
      case CloudHistoryDeleteStatus.rejected:
        Toast.error(outcome.message ?? '删除失败，请稍后重试');
      case CloudHistoryDeleteStatus.failed:
        Toast.error(friendlyServiceErrorMessage(outcome.error!));
      case CloudHistoryDeleteStatus.skipped:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _controller.isLoggedIn;
    return Scaffold(
      appBar: AppBar(
        title: const Text('云端播放记录'),
        actions: [
          if (loggedIn)
            IconButton(
              tooltip: '刷新',
              onPressed:
                  _controller.initialLoading ||
                      _controller.refreshing ||
                      _controller.syncing
                  ? null
                  : () => unawaited(_controller.refresh()),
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
    final items = _controller.items;
    if (_controller.initialLoading ||
        (_controller.syncing &&
            items.isEmpty &&
            _controller.initialError == null)) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _controller.initialError;
    if (error != null) {
      return AppErrorView(
        message: friendlyServiceErrorMessage(error),
        onRetry: () => unawaited(_controller.retrySync()),
      );
    }
    if (items.isEmpty && !_controller.hasMore) {
      return RefreshIndicator(
        onRefresh: _controller.refresh,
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
                    onPressed: () => unawaited(_controller.refresh()),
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
      onRefresh: _controller.refresh,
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
    if (!_controller.syncing) return list;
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
            _controller.historyComplete
                ? '正在同步最新记录…'
                : '正在加载完整播放记录，当前显示的是较早记录，完成后会显示最新记录',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(child: list),
      ],
    );
  }

  List<Widget Function(BuildContext)> _buildListEntries() {
    final entries = <Widget Function(BuildContext)>[];
    String? lastDay;
    for (final item in _controller.items) {
      final day = cloudHistoryDayLabel(item.playedAtUnixSeconds);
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
      final key = CloudHistoryController.itemKey(item);
      entries.add((context) {
        final song = cloudHistoryPlayableSong(item);
        return _CloudHistoryRow(
          item: item,
          subtitle: cloudHistorySubtitle(item),
          playable: song != null,
          deleting: _controller.isDeleting(key),
          onTap: song == null ? null : () => _play(item, song),
          onDelete: CloudHistoryReplay.effectiveMixSongId(item) == null
              ? null
              : () => _deleteItem(item),
        );
      });
    }
    entries.add(_buildFooter);
    return entries;
  }

  Widget _buildFooter(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (_controller.loadingMore) {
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
    if (_controller.loadMoreError != null) {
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
              onPressed: () => unawaited(_controller.retrySync()),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_controller.syncing) {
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
    if (_controller.hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: OutlinedButton(
            onPressed: () => unawaited(_controller.loadMore()),
            child: const Text('继续同步更新记录'),
          ),
        ),
      );
    }
    if (_controller.items.isEmpty) return const SizedBox.shrink();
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
    for (final other in _controller.items) {
      final mapped = cloudHistoryPlayableSong(other);
      if (mapped != null) queue.add(mapped);
    }
    if (!queue.any((s) => s.hash == song.hash && s.id == song.id)) {
      queue.add(song);
    }
    unawaited(widget.player.playSong(song, queue: queue));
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
