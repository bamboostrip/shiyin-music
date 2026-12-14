import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../services/status_bar_lyrics_service.dart';
import '../settings/settings_widgets.dart';
import '../widgets/toast.dart';

/// 状态栏悬浮歌词设置页（issue #45）。
///
/// 对应 QQ 音乐「状态栏歌词」设置：总开关、点击播放暂停、暂停时显示、
/// 显示内容、对齐、位置/宽度/透明度/字号与颜色。所有改动即时下发到原生
/// 悬浮层并落盘。
class StatusBarLyricsSettingsPage extends StatefulWidget {
  const StatusBarLyricsSettingsPage({super.key, required this.player});

  final PlayerController player;

  @override
  State<StatusBarLyricsSettingsPage> createState() =>
      _StatusBarLyricsSettingsPageState();
}

class _StatusBarLyricsSettingsPageState
    extends State<StatusBarLyricsSettingsPage> {
  late StatusBarLyricsSettings _settings;

  @override
  void initState() {
    super.initState();
    _settings = widget.player.statusBarLyricsSettings;
  }

  void _update(StatusBarLyricsSettings next) {
    setState(() => _settings = next);
    unawaited(widget.player.updateStatusBarLyricsSettings(next));
  }

  Future<void> _setEnabled(bool enabled) async {
    if (enabled &&
        !await widget.player.hasStatusBarLyricsOverlayPermission()) {
      if (!mounted) return;
      Toast.show('需要「显示在其他应用上层」权限才能在状态栏显示歌词');
      await widget.player.requestStatusBarLyricsOverlayPermission();
    }
    if (!mounted) return;
    _update(_settings.copyWith(enabled: enabled));
  }

  void _resetAppearance() {
    _update(
      const StatusBarLyricsSettings().copyWith(enabled: _settings.enabled),
    );
    Toast.show('已恢复默认参数', type: ToastType.success);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final enabled = _settings.enabled;

    return Scaffold(
      appBar: AppBar(title: const Text('状态栏歌词')),
      // 底部留白之外再给系统导航栏让位（窗口在系统栏下面时，issue #48）。
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          40 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          Text(
            '将在歌曲播放时展示歌词',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          SettingsCard(
            children: [
              SettingsSwitchTile(
                icon: Icons.lyrics_rounded,
                iconColor: const Color(0xFF00B0FF),
                title: '开启状态栏歌词',
                subtitle: '在屏幕顶部悬浮显示当前歌词',
                value: enabled,
                onChanged: _setEnabled,
              ),
              const SettingsDivider(),
              SettingsSwitchTile(
                icon: Icons.touch_app_rounded,
                title: '点击播放暂停',
                subtitle: '点击歌词切换播放/暂停（开启后歌词区域会接收点击）',
                value: _settings.tapToToggle,
                onChanged: enabled
                    ? (v) => _update(_settings.copyWith(tapToToggle: v))
                    : null,
              ),
              const SettingsDivider(),
              SettingsSwitchTile(
                icon: Icons.pause_circle_outline_rounded,
                title: '暂停时显示歌词/歌名',
                subtitle: '关闭后暂停即收起状态栏歌词',
                value: _settings.showWhenPaused,
                onChanged: enabled
                    ? (v) => _update(_settings.copyWith(showWhenPaused: v))
                    : null,
              ),
              const SettingsDivider(),
              _SegmentRow<StatusBarLyricsContentMode>(
                icon: Icons.text_fields_rounded,
                title: '显示内容',
                value: _settings.contentMode,
                options: StatusBarLyricsContentMode.values,
                labelOf: (mode) => mode.label,
                onChanged: enabled
                    ? (v) => _update(_settings.copyWith(contentMode: v))
                    : null,
              ),
              const SettingsDivider(),
              _SegmentRow<StatusBarLyricsAlignment>(
                icon: Icons.format_align_center_rounded,
                title: '对齐方式',
                value: _settings.alignment,
                options: StatusBarLyricsAlignment.values,
                labelOf: (alignment) => alignment.label,
                onChanged: enabled
                    ? (v) => _update(_settings.copyWith(alignment: v))
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 16),
          SettingsCard(
            children: [
              _SliderRow(
                title: '左右',
                value: _settings.offsetX,
                min: StatusBarLyricsSettings.offsetXMin,
                max: StatusBarLyricsSettings.offsetXMax,
                label: '${_settings.offsetX.round()} dp',
                onChanged: enabled
                    ? (v) => _update(_settings.copyWith(offsetX: v))
                    : null,
              ),
              const SettingsDivider(),
              _SliderRow(
                title: '上下',
                value: _settings.offsetY,
                min: StatusBarLyricsSettings.offsetYMin,
                max: StatusBarLyricsSettings.offsetYMax,
                label: '${_settings.offsetY.round()} dp',
                onChanged: enabled
                    ? (v) => _update(_settings.copyWith(offsetY: v))
                    : null,
              ),
              const SettingsDivider(),
              _SliderRow(
                title: '宽度',
                value: _settings.width,
                min: StatusBarLyricsSettings.widthMin,
                max: StatusBarLyricsSettings.widthMax,
                label: '${_settings.width.round()} dp',
                onChanged: enabled
                    ? (v) => _update(_settings.copyWith(width: v))
                    : null,
              ),
              const SettingsDivider(),
              _SliderRow(
                title: '透明度',
                value: _settings.textOpacity,
                min: StatusBarLyricsSettings.textOpacityMin,
                max: StatusBarLyricsSettings.textOpacityMax,
                label: '${(_settings.textOpacity * 100).round()}%',
                onChanged: enabled
                    ? (v) => _update(_settings.copyWith(textOpacity: v))
                    : null,
              ),
              const SettingsDivider(),
              _SliderRow(
                title: '字号',
                value: _settings.fontSize,
                min: StatusBarLyricsSettings.fontSizeMin,
                max: StatusBarLyricsSettings.fontSizeMax,
                label: '${_settings.fontSize.round()} sp',
                onChanged: enabled
                    ? (v) => _update(_settings.copyWith(fontSize: v))
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 16),
          _ColorCard(
            selected: _settings.textColor,
            onChanged:
                enabled ? (color) => _update(_settings.copyWith(textColor: color)) : null,
          ),
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: enabled ? _resetAppearance : null,
              child: const Text('重置所有参数'),
            ),
          ),
          const SizedBox(height: 8),
          _TipCard(
            onOpenPermission: () =>
                widget.player.requestStatusBarLyricsOverlayPermission(),
          ),
        ],
      ),
    );
  }
}

/// 分段选择行：标题 + 整行 SegmentedButton（窄屏也不挤）。
class _SegmentRow<T> extends StatelessWidget {
  const _SegmentRow({
    required this.icon,
    required this.title,
    required this.value,
    required this.options,
    required this.labelOf,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final T value;
  final List<T> options;
  final String Function(T value) labelOf;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: onChanged == null
                    ? colorScheme.outline
                    : colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Text(
                title,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<T>(
              segments: [
                for (final option in options)
                  ButtonSegment<T>(
                    value: option,
                    label: Text(labelOf(option)),
                  ),
              ],
              selected: {value},
              showSelectedIcon: false,
              onSelectionChanged: onChanged == null
                  ? null
                  : (selection) => onChanged!(selection.first),
            ),
          ),
        ],
      ),
    );
  }
}

/// 滑杆行：标题 + 当前值 + 全宽 Slider。
class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.label,
    required this.onChanged,
  });

  final String title;
  final double value;
  final double min;
  final double max;
  final String label;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final clamped = value.clamp(min, max);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Column(
        children: [
          Row(
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
              ),
              const Spacer(),
              Text(
                label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ],
          ),
          Slider(
            value: clamped,
            min: min,
            max: max,
            label: label,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

/// 颜色预设：色块 + 选中描边。
class _ColorCard extends StatelessWidget {
  const _ColorCard({required this.selected, required this.onChanged});

  final int selected;
  final ValueChanged<int>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SettingsCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Row(
            children: [
              Icon(
                Icons.palette_rounded,
                size: 20,
                color:
                    onChanged == null ? colorScheme.outline : colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Text(
                '颜色',
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final color in statusBarLyricColorPresets)
                _ColorSwatch(
                  color: color,
                  selected: color == selected,
                  onTap: onChanged == null ? null : () => onChanged!(color),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final int color;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final resolved = Color(color);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: resolved,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? colorScheme.primary
                : colorScheme.outlineVariant.withValues(alpha: .5),
            width: selected ? 2.4 : 1,
          ),
        ),
        child: selected
            ? Icon(
                Icons.check_rounded,
                size: 20,
                color: resolved.computeLuminance() > .55
                    ? Colors.black
                    : Colors.white,
              )
            : null,
      ),
    );
  }
}

/// 底部说明卡：悬浮窗权限 / 点击行为 / 显示层级的限制。
class _TipCard extends StatelessWidget {
  const _TipCard({required this.onOpenPermission});

  final Future<bool> Function() onOpenPermission;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: .5),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: .2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 18,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '如果歌词没有显示：请确认已授予「显示在其他应用上层」权限。'
                  '开启「点击播放暂停」后，点击歌词可控制播放，'
                  '此时歌词区域也会拦截触摸。',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        height: 1.4,
                      ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => unawaited(onOpenPermission()),
              child: const Text('打开悬浮窗权限设置'),
            ),
          ),
        ],
      ),
    );
  }
}
