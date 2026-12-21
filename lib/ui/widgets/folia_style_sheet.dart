import 'package:flutter/material.dart';

import '../../models/folia_stage_style.dart';

/// 选择开源 Folia 歌词样式（19 种 visualizer）。
///
/// 返回选中的样式；点遮罩/下滑取消返回 null。样式只在 `LyricMotionStyle.folia`
/// 生效期间展示，选择结果由调用方写入 `PlayerController.setFoliaStageStyle`。
Future<FoliaStageStyle?> showFoliaStyleSheet({
  required BuildContext context,
  required FoliaStageStyle selected,
}) {
  return showModalBottomSheet<FoliaStageStyle>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    builder: (sheetContext) {
      final colorScheme = Theme.of(sheetContext).colorScheme;
      final screenHeight = MediaQuery.sizeOf(sheetContext).height;
      return SafeArea(
        child: SizedBox(
          height: screenHeight * 0.72,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Folia 歌词样式',
                            style: Theme.of(sheetContext).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w900),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '开源 Folia 的 19 种整页歌词动画，点选立即切换',
                            style: Theme.of(sheetContext).textTheme.bodyMedium
                                ?.copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  itemCount: FoliaStageStyle.values.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final style = FoliaStageStyle.values[index];
                    final isSelected = style == selected;
                    return _FoliaStyleTile(
                      style: style,
                      selected: isSelected,
                      onTap: () => Navigator.of(sheetContext).pop(style),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _FoliaStyleTile extends StatelessWidget {
  const _FoliaStyleTile({
    required this.style,
    required this.selected,
    required this.onTap,
  });

  final FoliaStageStyle style;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final gradient = _gradientFor(style);
    return Material(
      color: selected
          ? colorScheme.primaryContainer.withValues(alpha: 0.55)
          : colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('folia_style_${style.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: gradient,
                  ),
                ),
                child: Icon(_iconFor(style), color: Colors.white, size: 23),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          style.label,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          style.upstreamName,
                          style: TextStyle(
                            color: colorScheme.onSurfaceVariant,
                            fontSize: 11,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      style.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 12.5,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Icon(
                    Icons.check_circle_rounded,
                    color: colorScheme.primary,
                    size: 22,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

const List<List<Color>> _tileGradients = <List<Color>>[
  <Color>[Color(0xFFFF8A80), Color(0xFFFFCA28)],
  <Color>[Color(0xFF7C4DFF), Color(0xFF448AFF)],
  <Color>[Color(0xFFFF6E9C), Color(0xFFFFB74D)],
  <Color>[Color(0xFF4FC3F7), Color(0xFFB388FF)],
  <Color>[Color(0xFFFF80AB), Color(0xFFEA80FC)],
  <Color>[Color(0xFF00BFA5), Color(0xFF2979FF)],
  <Color>[Color(0xFF546E7A), Color(0xFF90A4AE)],
  <Color>[Color(0xFF26C6DA), Color(0xFF5C6BC0)],
  <Color>[Color(0xFF5C6BC0), Color(0xFF9575CD)],
  <Color>[Color(0xFF26A69A), Color(0xFFAED581)],
  <Color>[Color(0xFFFFB74D), Color(0xFFF06292)],
  <Color>[Color(0xFF9575CD), Color(0xFF4DD0E1)],
  <Color>[Color(0xFFEC407A), Color(0xFFFFCA28)],
  <Color>[Color(0xFF00897B), Color(0xFF64B5F6)],
  <Color>[Color(0xFFAB47BC), Color(0xFFFF7043)],
  <Color>[Color(0xFFD4A017), Color(0xFF8D6E63)],
  <Color>[Color(0xFFFFA726), Color(0xFF66BB6A)],
  <Color>[Color(0xFF5E35B1), Color(0xFF29B6F6)],
  <Color>[Color(0xFF78909C), Color(0xFFB0BEC5)],
];

List<Color> _gradientFor(FoliaStageStyle style) =>
    _tileGradients[style.index % _tileGradients.length];

IconData _iconFor(FoliaStageStyle style) {
  return switch (style) {
    FoliaStageStyle.tune => Icons.videogame_asset_rounded,
    FoliaStageStyle.sonnet => Icons.movie_filter_rounded,
    FoliaStageStyle.tempera => Icons.auto_awesome_mosaic_rounded,
    FoliaStageStyle.lumiere => Icons.flare_rounded,
    FoliaStageStyle.hanabi => Icons.celebration_rounded,
    FoliaStageStyle.machi => Icons.storefront_rounded,
    FoliaStageStyle.metaphor => Icons.gesture_rounded,
    FoliaStageStyle.nebbia => Icons.water_drop_rounded,
    FoliaStageStyle.classic => Icons.text_fields_rounded,
    FoliaStageStyle.cadenza => Icons.scatter_plot_rounded,
    FoliaStageStyle.partita => Icons.view_stream_rounded,
    FoliaStageStyle.fume => Icons.notes_rounded,
    FoliaStageStyle.tilt => Icons.screen_rotation_alt_rounded,
    FoliaStageStyle.claddagh => Icons.all_inclusive_rounded,
    FoliaStageStyle.monet => Icons.palette_rounded,
    FoliaStageStyle.pendolo => Icons.watch_later_rounded,
    FoliaStageStyle.cappella => Icons.forum_rounded,
    FoliaStageStyle.diorama => Icons.view_in_ar_rounded,
    FoliaStageStyle.still => Icons.crop_portrait_rounded,
  };
}
