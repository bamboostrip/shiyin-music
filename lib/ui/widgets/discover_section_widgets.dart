import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/discover_extras.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import 'app_feedback.dart';
import 'app_section.dart';
import 'artwork.dart';

/// 发现页单个板块的展示状态（每个板块独立维护，互不影响）。
enum DiscoverSectionStatus {
  loading,
  ready,
  failed,
  empty,
  loginRequired,
  guide,
  unavailable,
}

/// 发现页板块外壳：统一分区标题 + 独立的加载占位 / 紧凑失败重试行 / 登录提示 /
/// 轻量引导；[DiscoverSectionStatus.empty] 时整块隐藏（返回 SizedBox.shrink）。
class DiscoverSection extends StatelessWidget {
  const DiscoverSection({
    super.key,
    required this.title,
    required this.status,
    this.child,
    this.errorMessage,
    this.hintText,
    this.onRetry,
    this.action,
    this.topPadding = 20,
  });

  final String title;
  final DiscoverSectionStatus status;
  final Widget? child;
  final String? errorMessage;

  /// 登录提示 / AI 引导文案（status 为 loginRequired / guide 时展示）。
  final String? hintText;
  final VoidCallback? onRetry;
  final Widget? action;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    if (status == DiscoverSectionStatus.empty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;

    final Widget body;
    switch (status) {
      case DiscoverSectionStatus.loading:
        body = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '加载中…',
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      case DiscoverSectionStatus.failed:
        body = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Container(
            padding: const EdgeInsets.only(left: 12, right: 4),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  size: 18,
                  color: colorScheme.error,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '加载失败，${friendlyServiceErrorMessage(errorMessage ?? '')}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: onRetry,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: colorScheme.primary,
                  ),
                  child: const Text('重试', maxLines: 1),
                ),
              ],
            ),
          ),
        );
      case DiscoverSectionStatus.loginRequired:
      case DiscoverSectionStatus.guide:
      case DiscoverSectionStatus.unavailable:
        final isLogin = status == DiscoverSectionStatus.loginRequired;
        final isGuide = status == DiscoverSectionStatus.guide;
        body = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.md,
            ),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Row(
              children: [
                Icon(
                  isLogin
                      ? Icons.lock_outline_rounded
                      : isGuide
                      ? Icons.tips_and_updates_outlined
                      : Icons.info_outline_rounded,
                  size: 18,
                  color: colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    hintText ??
                        (isLogin
                            ? '登录后可查看该板块'
                            : isGuide
                            ? '暂无个性化推荐内容'
                            : '该板块暂不可用'),
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      case DiscoverSectionStatus.ready:
        body = child ?? const SizedBox.shrink();
      case DiscoverSectionStatus.empty:
        body = const SizedBox.shrink();
    }

    return Padding(
      padding: EdgeInsets.only(top: topPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: AppSectionHeader(title: title, action: action),
          ),
          const SizedBox(height: AppSpacing.md),
          body,
        ],
      ),
    );
  }
}

/// 发现页通用封面卡片横轨：手机/竖屏为横向滑动卡片，宽屏（≥840）自动收敛为网格。
class DiscoverCoverRail<T> extends StatelessWidget {
  const DiscoverCoverRail({
    super.key,
    required this.items,
    required this.itemWidth,
    required this.titleOf,
    required this.subtitleOf,
    required this.coverOf,
    required this.onTapOf,
    this.playIcon = Icons.play_arrow_rounded,
    this.padding = const EdgeInsets.symmetric(horizontal: 18),
    this.separator = 12,
  });

  final List<T> items;
  final double itemWidth;
  final String Function(T item) titleOf;
  final String Function(T item) subtitleOf;
  final String? Function(T item) coverOf;

  /// 返回 null 表示该条目不可点击（不展示播放角标、不注册点击）。
  final VoidCallback? Function(T item) onTapOf;
  final IconData playIcon;
  final EdgeInsetsGeometry padding;
  final double separator;

  static double _cardHeight(double width, double textScale) {
    final factor = (textScale - 1).clamp(0.0, 4.0).toDouble();
    return width + 60 + factor * 52;
  }

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        if (AdaptiveLayout.isGridWidth(maxWidth)) {
          const horizontal = 18.0 * 2;
          final columns = AdaptiveLayout.gridColumnsForWidth(
            maxWidth,
            minItemWidth: itemWidth + 48,
            min: 2,
            max: 8,
          );
          final rawCellWidth =
              (maxWidth - horizontal - separator * (columns - 1)) / columns;
          final cellWidth = math.max(itemWidth, rawCellWidth);
          final height = _cardHeight(cellWidth, textScale);
          return GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 18),
            itemCount: items.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 16,
              crossAxisSpacing: separator,
              mainAxisExtent: height,
            ),
            itemBuilder: (context, index) =>
                _buildCard(items[index], cellWidth),
          );
        }
        final height = _cardHeight(itemWidth, textScale);
        return SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: padding,
            itemCount: items.length,
            separatorBuilder: (_, _) => SizedBox(width: separator),
            itemBuilder: (context, index) =>
                _buildCard(items[index], itemWidth),
          ),
        );
      },
    );
  }

  Widget _buildCard(T item, double width) {
    final title = titleOf(item).trim();
    final subtitle = subtitleOf(item).trim();
    return _DiscoverCoverCard(
      width: width,
      title: title.isEmpty ? '精选内容' : title,
      subtitle: subtitle,
      coverUrl: coverOf(item),
      onTap: onTapOf(item),
      playIcon: playIcon,
    );
  }
}

class _DiscoverCoverCard extends StatelessWidget {
  const _DiscoverCoverCard({
    required this.width,
    required this.title,
    required this.subtitle,
    this.coverUrl,
    this.onTap,
    this.playIcon = Icons.play_arrow_rounded,
  });

  final double width;
  final String title;
  final String subtitle;
  final String? coverUrl;
  final VoidCallback? onTap;
  final IconData playIcon;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final cover = Stack(
      children: [
        Artwork(
          url: coverUrl,
          size: width,
          borderRadius: AppRadius.md,
          icon: Icons.music_note_rounded,
        ),
        if (onTap != null)
          Positioned(
            right: 6,
            bottom: 6,
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: colorScheme.primary,
                shape: BoxShape.circle,
              ),
              child: Icon(playIcon, size: 18, color: colorScheme.onPrimary),
            ),
          ),
      ],
    );
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        cover,
        const SizedBox(height: 6),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  height: 1.25,
                  color: colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall?.copyWith(
                  fontSize: 11,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    final sized = SizedBox(width: width, child: body);
    if (onTap == null) return sized;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: sized,
      ),
    );
  }
}

/// 横幅轮播（悦库 Banner）：单张时静态展示，多张时横向翻页 + 圆点指示，
/// 卡片左下角以主题色半透明底展示标题/副标题，避免硬编码黑白渐变。
class DiscoverBannerCarousel extends StatefulWidget {
  const DiscoverBannerCarousel({
    super.key,
    required this.cards,
    required this.onTapOf,
    this.height = 148,
  });

  final List<DiscoverCardItem> cards;

  /// 返回 null 表示该横幅不可点击（无歌/无动作），不显示手型光标与点击态。
  final VoidCallback? Function(DiscoverCardItem card) onTapOf;
  final double height;

  @override
  State<DiscoverBannerCarousel> createState() => _DiscoverBannerCarouselState();
}

class _DiscoverBannerCarouselState extends State<DiscoverBannerCarousel> {
  final PageController _controller = PageController();
  int _index = 0;

  @override
  void didUpdateWidget(covariant DiscoverBannerCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_index >= widget.cards.length) {
      _index = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controller.hasClients) {
          _controller.jumpToPage(0);
        }
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cards = widget.cards;
    if (cards.isEmpty) return const SizedBox.shrink();
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      children: [
        SizedBox(
          height: widget.height,
          child: PageView.builder(
            controller: _controller,
            itemCount: cards.length,
            onPageChanged: (value) => setState(() => _index = value),
            itemBuilder: (context, index) {
              final card = cards[index];
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: _DiscoverBannerCard(
                  card: card,
                  onTap: widget.onTapOf(card),
                ),
              );
            },
          ),
        ),
        if (cards.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: cards.length <= 8
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var i = 0; i < cards.length; i++)
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          width: i == _index ? 16 : 6,
                          height: 6,
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          decoration: BoxDecoration(
                            color: i == _index
                                ? colorScheme.primary
                                : colorScheme.outlineVariant,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                    ],
                  )
                : Text(
                    '${_index + 1}/${cards.length}',
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
          ),
      ],
    );
  }
}

class _DiscoverBannerCard extends StatelessWidget {
  const _DiscoverBannerCard({required this.card, this.onTap});

  final DiscoverCardItem card;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final title = card.title.trim();
    final subtitle = card.subtitle?.trim() ?? '';
    final content = ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Artwork(
            url: card.coverUrl,
            size: double.infinity,
            borderRadius: AppRadius.lg,
            icon: Icons.explore_rounded,
          ),
          if (title.isNotEmpty || subtitle.isNotEmpty)
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: Align(
                alignment: Alignment.bottomLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.surface.withValues(alpha: 0.86),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (title.isNotEmpty)
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: colorScheme.onSurface,
                          ),
                        ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    final onTap = this.onTap;
    // 不可点击的横幅保持纯静态展示：不显示手型光标、无点击/hover 反馈。
    if (onTap == null) return content;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: content,
      ),
    );
  }
}
