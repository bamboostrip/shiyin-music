import 'package:flutter/material.dart';

import '../../models/music_models.dart';
import '../form_factor.dart';

/// 「歌词样式」瓦片副标题：字重 · 对齐 · 行距（issue #42）。
///
/// 抽成纯函数便于单测。
String lyricAppearanceSummary(LyricAppearance appearance) =>
    '${appearance.fontWeight.label} · '
    '${appearance.alignment.label} · '
    '行距${appearance.lineSpacing.label}';

/// 「歌词样式」弹层：字重 / 对齐 / 行距（issue #42）。
///
/// 车机用户反馈歌词只能吃死样式——字太粗、行距改不了、想居中也不行。三项
/// 做成互斥预设：点选只改本地值，点「完成」才把整份外观随 pop 返回，避免
/// 拖动/连点时把播放页歌词重排好几遍。
///
/// 移动端/车机走底部弹层，PC 走居中对话框（与「歌词动效」选择弹层同款）。
Future<LyricAppearance?> showLyricStyleSheet({
  required BuildContext context,
  required LyricAppearance selected,
}) {
  if (isDesktopFormFactor) {
    return showDialog<LyricAppearance>(
      context: context,
      builder: (dialogContext) {
        return Dialog(
          backgroundColor: Theme.of(dialogContext).colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
              child: _LyricStyleForm(
                selected: selected,
                onDone: (value) => Navigator.of(dialogContext).pop(value),
                onClose: () => Navigator.of(dialogContext).pop(),
              ),
            ),
          ),
        );
      },
    );
  }

  return showModalBottomSheet<LyricAppearance>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    builder: (sheetContext) {
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
          child: _LyricStyleForm(
            selected: selected,
            onDone: (value) => Navigator.of(sheetContext).pop(value),
            onClose: () => Navigator.of(sheetContext).pop(),
          ),
        ),
      );
    },
  );
}

class _LyricStyleForm extends StatefulWidget {
  const _LyricStyleForm({
    required this.selected,
    required this.onDone,
    required this.onClose,
  });

  final LyricAppearance selected;
  final ValueChanged<LyricAppearance> onDone;
  final VoidCallback onClose;

  @override
  State<_LyricStyleForm> createState() => _LyricStyleFormState();
}

class _LyricStyleFormState extends State<_LyricStyleForm> {
  late LyricAppearance _value = widget.selected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '歌词样式',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w900),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close_rounded),
              tooltip: '关闭',
              onPressed: widget.onClose,
            ),
          ],
        ),
        Text(
          // 标准 / 景深 / 灵动均消费同一份外观（issue #51：灵动样式此前
          // 不跟随这三项，导致「行距调到最小」在灵动下完全无效）。
          '播放页歌词的字重、对齐与行距；车机分栏与手机/车机歌词页均生效'
          '（灵动样式整页套用所选字重、对齐与行距）',
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 18),
        _StyleOptionRow<LyricFontWeight>(
          title: '字重',
          values: LyricFontWeight.values,
          selected: _value.fontWeight,
          labelOf: (weight) => weight.label,
          onSelect: (weight) =>
              setState(() => _value = _value.copyWith(fontWeight: weight)),
        ),
        const SizedBox(height: 16),
        _StyleOptionRow<LyricTextAlignment>(
          title: '对齐',
          // PC 分栏歌词的准星线与时间胶囊锚在左侧，只随字重/行距，不跟随对齐。
          hint: isDesktopFormFactor ? 'PC 分栏歌词固定左对齐' : null,
          values: LyricTextAlignment.values,
          selected: _value.alignment,
          labelOf: (alignment) => alignment.label,
          onSelect: (alignment) =>
              setState(() => _value = _value.copyWith(alignment: alignment)),
        ),
        const SizedBox(height: 16),
        _StyleOptionRow<LyricLineSpacing>(
          title: '行距',
          values: LyricLineSpacing.values,
          selected: _value.lineSpacing,
          labelOf: (spacing) => spacing.label,
          onSelect: (spacing) =>
              setState(() => _value = _value.copyWith(lineSpacing: spacing)),
        ),
        const SizedBox(height: 20),
        SizedBox(
          height: 46,
          child: FilledButton(
            onPressed: () => widget.onDone(_value),
            child: const Text('完成'),
          ),
        ),
      ],
    );
  }
}

/// 一行互斥预设（标题 + 若干等宽选项）。
class _StyleOptionRow<T> extends StatelessWidget {
  const _StyleOptionRow({
    required this.title,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelect,
    this.hint,
  });

  final String title;
  final String? hint;
  final List<T> values;
  final T selected;
  final String Function(T value) labelOf;
  final ValueChanged<T> onSelect;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              title,
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
            if (hint != null) ...[
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  hint!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (var i = 0; i < values.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: _StyleOptionChip(
                  label: labelOf(values[i]),
                  selected: values[i] == selected,
                  onTap: () => onSelect(values[i]),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _StyleOptionChip extends StatelessWidget {
  const _StyleOptionChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? colorScheme.primary.withValues(alpha: .16)
          : colorScheme.surfaceContainerHighest.withValues(alpha: .55),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? colorScheme.primary
                  : colorScheme.outlineVariant.withValues(alpha: .5),
              width: selected ? 1.4 : 1,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
              color: selected ? colorScheme.primary : colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}
