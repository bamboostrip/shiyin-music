import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// FNV-1a 32 位哈希：不依赖 Dart 版本可能调整的 String.hashCode。
int foliaStableHash(String input) {
  var hash = 0x811C9DC5;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash;
}

/// Folia 流光舞台的配色。四套预设对应歌名稳定选择，不随帧变化。
@immutable
class FoliaPalette {
  const FoliaPalette({
    required this.name,
    required this.backgroundTop,
    required this.backgroundBottom,
    required this.accent,
    required this.beam,
    required this.warm,
    required this.glowText,
    required this.dimText,
  });

  final String name;
  final Color backgroundTop;
  final Color backgroundBottom;
  final Color accent;
  final Color beam;
  final Color warm;
  final Color glowText;
  final Color dimText;

  /// 半透明底色，让页面原有封面氛围只作为很淡的底纹透出来。
  static const presets = <FoliaPalette>[
    FoliaPalette(
      name: '星潮',
      backgroundTop: Color(0xF2071224),
      backgroundBottom: Color(0xF6111029),
      accent: Color(0xFFA78BFA),
      beam: Color(0xFF4FC3F7),
      warm: Color(0xFFFF9AD5),
      glowText: Color(0xFFF7F3FF),
      dimText: Color(0xFFD8D3EA),
    ),
    FoliaPalette(
      name: '琥珀',
      backgroundTop: Color(0xF2150B12),
      backgroundBottom: Color(0xF6230F1B),
      accent: Color(0xFFFFB86B),
      beam: Color(0xFFFF7A7A),
      warm: Color(0xFFFFD36E),
      glowText: Color(0xFFFFF3DE),
      dimText: Color(0xFFF1DAD1),
    ),
    FoliaPalette(
      name: '潮汐',
      backgroundTop: Color(0xF206151D),
      backgroundBottom: Color(0xF60D1728),
      accent: Color(0xFF5EEAD4),
      beam: Color(0xFF38BDF8),
      warm: Color(0xFFA7F3D0),
      glowText: Color(0xFFF0FFFC),
      dimText: Color(0xFFC4DEDE),
    ),
    FoliaPalette(
      name: '绯霞',
      backgroundTop: Color(0xF2180B1B),
      backgroundBottom: Color(0xF61E1028),
      accent: Color(0xFFF4A1C6),
      beam: Color(0xFFA78BFA),
      warm: Color(0xFFFFD1B8),
      glowText: Color(0xFFFFF2F8),
      dimText: Color(0xFFEAD6E0),
    ),
  ];

  /// 同一首歌始终得到同一套配色；未知/空 seed 也能稳定回退。
  static FoliaPalette fromSeed(String seed) {
    return presets[foliaStableHash(seed) % presets.length];
  }

  @override
  bool operator ==(Object other) => other is FoliaPalette && other.name == name;

  @override
  int get hashCode => name.hashCode;
}

/// 一颗星尘的确定性初始参数。
///
/// 位置用视口归一化坐标保存，旋转/缩放歌词区无需重新生成。每帧只由
/// 时间推算位置、闪烁与轻微横向摇摆，不保留跨帧可变状态。
@immutable
class FoliaMote {
  const FoliaMote({
    required this.x,
    required this.y,
    required this.radius,
    required this.alpha,
    required this.riseSpeed,
    required this.sway,
    required this.swaySpeed,
    required this.phase,
    required this.twinkleSpeed,
    required this.warmMix,
    required this.sparkle,
  });

  final double x;
  final double y;
  final double radius;
  final double alpha;
  final double riseSpeed;
  final double sway;
  final double swaySpeed;
  final double phase;
  final double twinkleSpeed;
  final double warmMix;
  final bool sparkle;
}

/// 一首歌的静态舞台美术：调色板 + 星尘种子。
@immutable
class FoliaArtwork {
  const FoliaArtwork({
    required this.seedHash,
    required this.palette,
    required this.motes,
  });

  final int seedHash;
  final FoliaPalette palette;
  final List<FoliaMote> motes;

  static const int moteCount = 34;

  factory FoliaArtwork.forSeed(String seed) {
    final hash = foliaStableHash(seed);
    final palette = FoliaPalette.presets[hash % FoliaPalette.presets.length];
    // 小型确定性 LCG：不依赖 Random 实现，也避免每帧分配随机数。
    var state = (hash ^ 0x9E3779B9) & 0xFFFFFFFF;
    double next() {
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      return state / 4294967296.0;
    }

    final motes = List<FoliaMote>.generate(moteCount, (index) {
      final sparkle = index % 6 == 0;
      return FoliaMote(
        x: next(),
        y: next(),
        radius: sparkle ? 1.15 + next() * 0.65 : 0.55 + next() * 1.15,
        alpha: 0.24 + next() * 0.42,
        riseSpeed: 0.008 + next() * 0.025,
        sway: 0.008 + next() * 0.032,
        swaySpeed: 0.25 + next() * 0.55,
        phase: next() * math.pi * 2,
        twinkleSpeed: 0.6 + next() * 1.8,
        warmMix: next(),
        sparkle: sparkle,
      );
    }, growable: false);

    return FoliaArtwork(seedHash: hash, palette: palette, motes: motes);
  }
}
