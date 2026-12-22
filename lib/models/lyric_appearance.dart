import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/widgets.dart'
    show CrossAxisAlignment, FontWeight, TextAlign;

/// 播放页歌词的字重档位（issue #42：歌词可自行设置粗细）。
///
/// 只给三档。默认档统一为 900/700（沿用移动端主歌词原值）：车机分栏的
/// 非当前行由改动前的 800 收敛到 700，译文/音译也跟随非当前行字重
/// （原先各自是 600/500）。往下两档更细：车机远看嫌糊的人常常是嫌重影，
/// 而不是嫌不够粗（当前行本来就已经是 w900 天花板）。
///
/// 每档同时决定当前播放行与其余行的字重，保持两者始终相差两档的层级关系。
///
/// 灵动（Apple Music）样式渲染器只有一个字重通道：标准沿用平台默认字重
/// （手机 600 / Pad 900），偏细、更细逐级变细，映射见 `apple_lyrics_adapter.dart`。
enum LyricFontWeight {
  standard(
    storageValue: 'standard',
    label: '标准',
    description: '当前句 900 / 其余行 700，默认观感',
    active: FontWeight.w900,
    inactive: FontWeight.w700,
  ),
  lighter(
    storageValue: 'lighter',
    label: '偏细',
    description: '当前句 800 / 其余行 600，画面更轻',
    active: FontWeight.w800,
    inactive: FontWeight.w600,
  ),
  lightest(
    storageValue: 'lightest',
    label: '更细',
    description: '当前句 700 / 其余行 500，最不抢画面',
    active: FontWeight.w700,
    inactive: FontWeight.w500,
  );

  const LyricFontWeight({
    required this.storageValue,
    required this.label,
    required this.description,
    required this.active,
    required this.inactive,
  });

  /// 持久化值：与 enum 名称解耦，改名不破坏老用户的设置。
  final String storageValue;
  final String label;
  final String description;

  /// 当前播放行字重。
  final FontWeight active;

  /// 非当前行字重。
  final FontWeight inactive;

  static LyricFontWeight fromStorageValue(String? value) {
    for (final weight in values) {
      if (weight.storageValue == value) return weight;
    }
    return LyricFontWeight.standard;
  }
}

/// 歌词对齐方向（issue #42：向左 / 居中 / 向右）。
enum LyricTextAlignment {
  left(
    storageValue: 'left',
    label: '向左',
    textAlign: TextAlign.left,
    crossAxisAlignment: CrossAxisAlignment.start,
  ),
  center(
    storageValue: 'center',
    label: '居中',
    textAlign: TextAlign.center,
    crossAxisAlignment: CrossAxisAlignment.center,
  ),
  right(
    storageValue: 'right',
    label: '向右',
    textAlign: TextAlign.right,
    crossAxisAlignment: CrossAxisAlignment.end,
  );

  const LyricTextAlignment({
    required this.storageValue,
    required this.label,
    required this.textAlign,
    required this.crossAxisAlignment,
  });

  final String storageValue;
  final String label;
  final TextAlign textAlign;
  final CrossAxisAlignment crossAxisAlignment;

  static LyricTextAlignment fromStorageValue(String? value) {
    for (final alignment in values) {
      if (alignment.storageValue == value) return alignment;
    }
    return LyricTextAlignment.left;
  }
}

/// 歌词行距档位（issue #42：行距可调）。
///
/// 作为各列表默认行距/行间距的倍数使用——不同列表的基准值不同（分栏
/// flutter_lyric 的 `lineGap` 是行间空白、移动端是 padding），乘同一系数
/// 才能让三端观感一致。
///
/// 灵动（Apple Music）样式按线性行高口径换算（基准倍率 × 系数，下限 1.1em），
/// 映射见 `apple_lyrics_adapter.dart` 的 `appleLineSpacingFor`。
enum LyricLineSpacing {
  compact(
    storageValue: 'compact',
    label: '紧凑',
    description: '同一屏放下更多歌词',
    factor: 0.78,
  ),
  standard(
    storageValue: 'standard',
    label: '标准',
    description: '默认间距',
    factor: 1.0,
  ),
  loose(
    storageValue: 'loose',
    label: '宽松',
    description: '行与行更舒展，远看不易跳行',
    factor: 1.32,
  );

  const LyricLineSpacing({
    required this.storageValue,
    required this.label,
    required this.description,
    required this.factor,
  });

  final String storageValue;
  final String label;
  final String description;

  /// 相对基准行距的倍数。
  final double factor;

  static LyricLineSpacing fromStorageValue(String? value) {
    for (final spacing in values) {
      if (spacing.storageValue == value) return spacing;
    }
    return LyricLineSpacing.standard;
  }
}

/// 播放页歌词外观设置：字重 + 对齐 + 行距（issue #42）。
///
/// 车机用户反馈歌词只能吃死样式：字太重、行距改不了、想居中也不行。
/// 三项一起做成可选预设，由 `PlayerController.lyricAppearance` 持有并落盘，
/// 车机/PC 分栏歌词面板与移动端歌词列表共同消费。
///
/// 持久化编码成单键 `字重|对齐|行距`：一个键避免三项分别升版时的半新半旧
/// 状态，读盘任何一段非法就整段回落默认。
@immutable
class LyricAppearance {
  const LyricAppearance({
    this.fontWeight = LyricFontWeight.standard,
    this.alignment = LyricTextAlignment.left,
    this.lineSpacing = LyricLineSpacing.standard,
  });

  final LyricFontWeight fontWeight;
  final LyricTextAlignment alignment;
  final LyricLineSpacing lineSpacing;

  /// 默认外观 = 标准档（900/700 / 左对齐 / 行距系数 1.0）。
  static const defaults = LyricAppearance();

  LyricAppearance copyWith({
    LyricFontWeight? fontWeight,
    LyricTextAlignment? alignment,
    LyricLineSpacing? lineSpacing,
  }) {
    return LyricAppearance(
      fontWeight: fontWeight ?? this.fontWeight,
      alignment: alignment ?? this.alignment,
      lineSpacing: lineSpacing ?? this.lineSpacing,
    );
  }

  /// 落盘编码，形如 `bold|left|standard`。
  String encode() =>
      '${fontWeight.storageValue}|${alignment.storageValue}|'
      '${lineSpacing.storageValue}';

  /// 读盘解码：空串/字段缺失/脏值一律按字段回落默认，不阻断启动。
  static LyricAppearance decode(String? raw) {
    if (raw == null || raw.isEmpty) return defaults;
    final parts = raw.split('|');
    return LyricAppearance(
      fontWeight: LyricFontWeight.fromStorageValue(
        parts.isNotEmpty ? parts[0] : null,
      ),
      alignment: LyricTextAlignment.fromStorageValue(
        parts.length > 1 ? parts[1] : null,
      ),
      lineSpacing: LyricLineSpacing.fromStorageValue(
        parts.length > 2 ? parts[2] : null,
      ),
    );
  }

  /// 基准行距 [base] 乘以行距档系数。
  double scaleLineGap(double base) => base * lineSpacing.factor;

  @override
  bool operator ==(Object other) =>
      other is LyricAppearance &&
      other.fontWeight == fontWeight &&
      other.alignment == alignment &&
      other.lineSpacing == lineSpacing;

  @override
  int get hashCode => Object.hash(fontWeight, alignment, lineSpacing);
}
