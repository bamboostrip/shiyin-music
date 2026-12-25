import 'package:flutter/material.dart';

import '../../models/model_parsing.dart' show formatDuration;
import '../../models/youth_extras.dart';
import '../../services/music_api.dart';
import '../design_tokens.dart';
import 'app_feedback.dart';
import 'artwork.dart';

/// 需要登录的青春板块统一登录引导。
class YouthLoginGuide extends StatelessWidget {
  const YouthLoginGuide({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onLogin,
    this.loginLabel = '去登录',
    this.loginButtonKey = const ValueKey('youth_login_button'),
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onLogin;
  final String loginLabel;
  final Key loginButtonKey;

  @override
  Widget build(BuildContext context) {
    return AppEmptyState(
      icon: icon,
      title: title,
      subtitle: subtitle,
      action: FilledButton.tonalIcon(
        key: loginButtonKey,
        onPressed: onLogin,
        icon: const Icon(Icons.login_rounded),
        label: Text(loginLabel),
      ),
    );
  }
}

/// 青春频道订阅 / 取消订阅按钮。
///
/// - 未订阅：主题色 tonal 按钮「订阅」；已订阅：描边按钮「已订阅」；
/// - [busy] 为 true 时禁用（防重复点击）并在按钮内展示进度；
/// - 登录校验与失败回滚由调用方在回调内处理。
class YouthSubscribeButton extends StatelessWidget {
  const YouthSubscribeButton({
    super.key,
    required this.subscribed,
    required this.busy,
    required this.onPressed,
    this.compact = true,
  });

  final bool subscribed;
  final bool busy;
  final VoidCallback? onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final label = subscribed ? '已订阅' : '订阅';
    final style = ButtonStyle(
      visualDensity: VisualDensity.compact,
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: compact ? 12 : 20, vertical: 6),
      ),
      minimumSize: WidgetStatePropertyAll(
        Size(compact ? 64 : 96, compact ? 36 : 44),
      ),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final Widget child = busy
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: compact ? 12 : 14,
                height: compact ? 12 : 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: subscribed
                      ? colorScheme.primary
                      : colorScheme.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 6),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ],
          )
        : Text(label, maxLines: 1, overflow: TextOverflow.ellipsis);
    final VoidCallback? effectiveOnPressed = busy ? null : onPressed;
    if (subscribed) {
      return OutlinedButton(
        onPressed: effectiveOnPressed,
        style: style,
        child: child,
      );
    }
    return FilledButton.tonal(
      onPressed: effectiveOnPressed,
      style: style,
      child: child,
    );
  }
}

/// 青春频道卡片：封面 + 标题 + 描述 + 元信息 + 可选订阅按钮。
class YouthChannelCard extends StatelessWidget {
  const YouthChannelCard({
    super.key,
    required this.channel,
    this.busy = false,
    this.onTap,
    this.onSubscribeToggle,
    this.margin,
  });

  final YouthChannel channel;
  final bool busy;
  final VoidCallback? onTap;
  final VoidCallback? onSubscribeToggle;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final description = channel.description?.trim();
    final creator = channel.creator?.trim();
    final metaParts = <String>[
      if (creator != null && creator.isNotEmpty) creator,
      if (channel.songCount != null && channel.songCount! > 0)
        '${channel.songCount} 首歌曲',
    ];
    return Padding(
      padding: margin ?? const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Material(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Artwork(
                  url: channel.coverUrl,
                  size: 64,
                  borderRadius: AppRadius.md,
                  icon: Icons.radio_rounded,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        channel.displayTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      if (description != null && description.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (metaParts.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          metaParts.join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (onSubscribeToggle != null) ...[
                  const SizedBox(width: AppSpacing.sm),
                  // 独立手势层：订阅按钮忙碌禁用时也要拦截点击，避免穿透到
                  // 卡片 InkWell 误触发进入频道详情；启用时按钮自身手势优先。
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onSubscribeToggle!(),
                    child: YouthSubscribeButton(
                      key: ValueKey('youth_subscribe_${channel.effectiveId}'),
                      subscribed: channel.subscribed == true,
                      busy: busy,
                      onPressed: onSubscribeToggle,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 分区级紧凑占位（加载中 / 失败重试）。
class YouthSectionPlaceholder extends StatelessWidget {
  const YouthSectionPlaceholder({
    super.key,
    this.loading = false,
    this.message,
    this.onRetry,
    this.retryKey,
    this.retryLabel = '重试',
  });

  final bool loading;
  final String? message;
  final VoidCallback? onRetry;
  final Key? retryKey;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.only(
        left: AppSpacing.md,
        right: AppSpacing.xs,
        top: AppSpacing.sm,
        bottom: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(
        children: [
          if (loading)
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colorScheme.primary,
              ),
            )
          else
            Icon(
              Icons.error_outline_rounded,
              size: 18,
              color: colorScheme.error,
            ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              loading ? (message ?? '加载中…') : (message ?? '加载失败'),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (!loading && onRetry != null)
            TextButton(
              key: retryKey,
              onPressed: onRetry,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(retryLabel, maxLines: 1),
            ),
        ],
      ),
    );
  }
}

/// 青春列表的统一分页页脚：加载更多中 / 加载更多失败重试 / 加载更多 /
/// 没有更多了。
class YouthLoadMoreFooter extends StatelessWidget {
  const YouthLoadMoreFooter({
    super.key,
    required this.loading,
    required this.hasError,
    required this.hasMore,
    required this.onLoadMore,
    this.endText = '没有更多了',
  });

  final bool loading;
  final bool hasError;
  final bool hasMore;
  final VoidCallback onLoadMore;
  final String endText;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (loading) {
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
    if (hasError) {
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
              key: const ValueKey('youth_load_more_retry'),
              onPressed: onLoadMore,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: OutlinedButton(
            key: const ValueKey('youth_load_more_button'),
            onPressed: onLoadMore,
            child: const Text('加载更多'),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Center(
        child: Text(
          endText,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// 青春频道歌曲详情底部弹层。
class YouthSongDetailSheet extends StatefulWidget {
  const YouthSongDetailSheet({
    super.key,
    required this.api,
    required this.globalCollectionId,
    required this.fileid,
    this.fallbackTitle,
  });

  final MusicApi api;
  final String globalCollectionId;
  final String fileid;
  final String? fallbackTitle;

  static Future<void> show(
    BuildContext context, {
    required MusicApi api,
    required String globalCollectionId,
    required String fileid,
    String? fallbackTitle,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (sheetContext) {
        final media = MediaQuery.of(sheetContext);
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: media.size.height * 0.82),
          child: YouthSongDetailSheet(
            api: api,
            globalCollectionId: globalCollectionId,
            fileid: fileid,
            fallbackTitle: fallbackTitle,
          ),
        );
      },
    );
  }

  @override
  State<YouthSongDetailSheet> createState() => _YouthSongDetailSheetState();
}

class _YouthSongDetailSheetState extends State<YouthSongDetailSheet> {
  bool _loading = true;
  Object? _error;
  YouthSongDetail? _detail;
  int _serial = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final serial = ++_serial;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final raw = await widget.api.youthChannelSongDetail(
        widget.globalCollectionId,
        widget.fileid,
      );
      if (!mounted || serial != _serial) return;
      final parsed = parseYouthSongDetailResponse(raw);
      if (!parsed.isSuccess) {
        setState(() {
          _loading = false;
          _detail = null;
          _error = YouthRequestException(parsed.errorMessage ?? '加载失败');
        });
        return;
      }
      setState(() {
        _loading = false;
        _error = null;
        _detail = parsed;
      });
    } catch (error) {
      if (!mounted || serial != _serial) return;
      setState(() {
        _loading = false;
        _detail = null;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.lg + bottomInset,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '歌曲详情',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Flexible(child: _buildBody(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final error = _error;
    if (error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 40, color: colorScheme.error),
            const SizedBox(height: AppSpacing.sm),
            Text(
              friendlyServiceErrorMessage(error),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            FilledButton.tonalIcon(
              key: const ValueKey('youth_song_detail_retry'),
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final detail = _detail;
    if (detail == null || detail.isEmpty) {
      return const AppEmptyState(
        icon: Icons.music_off_outlined,
        title: '暂无歌曲详情',
        subtitle: '这首歌暂时没有更多介绍',
        padding: EdgeInsets.symmetric(vertical: 20, horizontal: 12),
      );
    }
    final item = detail.item;
    final song = item?.song;
    final description = detail.description?.trim();
    final albumName = song?.albumName?.trim();
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (item != null && song != null) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Artwork(
                  url: song.coverUrl,
                  size: 64,
                  borderRadius: AppRadius.md,
                  icon: Icons.music_note_rounded,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        song.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        song.artist,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (albumName != null && albumName.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          '专辑：$albumName',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (song.duration != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          '时长：${formatDuration(song.duration)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ],
          if (description != null && description.isNotEmpty) ...[
            if (item != null) const SizedBox(height: AppSpacing.lg),
            Text(
              '音乐故事',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              description,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
        ],
      ),
    );
  }
}
