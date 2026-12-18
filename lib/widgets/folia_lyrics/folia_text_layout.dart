import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../models/music_models.dart';
import 'folia_lyrics_timing.dart';
import 'folia_stage_artwork.dart';

enum FoliaTextRole { hero, neighbor }

/// 舞台使用 Android 系统无衬线字族：不随主题切换成手写/衬线字，也避免
/// 为实验样式额外打包字体。实际字形与粗细回退由设备字体决定。
const String foliaStageFontFamily = 'sans-serif';

/// 当前视口/设置对应的排版规格。尺寸不随播放帧变化，变化时才清空排版缓存。
@immutable
class FoliaTypographySpec {
  const FoliaTypographySpec({
    required this.width,
    required this.height,
    required this.lyricScale,
    required this.showTranslation,
    required this.showRomanization,
    required this.palette,
    required this.textDirection,
  });

  final double width;
  final double height;
  final double lyricScale;
  final bool showTranslation;
  final bool showRomanization;
  final FoliaPalette palette;
  final TextDirection textDirection;

  double get heroFontSize {
    final base = (width * 0.094).clamp(31.0, 40.0).toDouble();
    return base * lyricScale;
  }

  double get neighborFontSize {
    final base = (width * 0.052).clamp(16.0, 22.0).toDouble();
    return base * math.sqrt(lyricScale).clamp(0.82, 1.25);
  }

  double get auxiliaryFontSize =>
      (heroFontSize * 0.43).clamp(14.0, 24.0).toDouble();

  double get maxTextWidth => math.max(120.0, width - 52.0);

  /// 主歌词允许占用的最大高度；超长句/大字号只缩主歌词，保证不出舞台。
  double get heroMaxHeight =>
      math.max(86.0, height * (height < 360 ? 0.50 : 0.45));

  bool showsTranslationFor(LyricLine line) =>
      showTranslation && (line.translation?.trim().isNotEmpty ?? false);

  String? auxiliaryTextFor(LyricLine line) {
    final translation = line.translation?.trim();
    if (showTranslation && translation != null && translation.isNotEmpty) {
      return translation;
    }
    final romanization = line.romanization?.trim();
    if (showRomanization && romanization != null && romanization.isNotEmpty) {
      return romanization;
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    return other is FoliaTypographySpec &&
        other.width == width &&
        other.height == height &&
        other.lyricScale == lyricScale &&
        other.showTranslation == showTranslation &&
        other.showRomanization == showRomanization &&
        other.palette == palette &&
        other.textDirection == textDirection;
  }

  @override
  int get hashCode => Object.hash(
    width,
    height,
    lyricScale,
    showTranslation,
    showRomanization,
    palette,
    textDirection,
  );
}

/// 一个可见 rune 已排好的包围盒，随行布局缓存；直到进度变化才用于裁剪。
@immutable
class FoliaGlyphBox {
  const FoliaGlyphBox({
    required this.startMs,
    required this.endMs,
    required this.rects,
  });

  final int startMs;
  final int endMs;
  final List<Rect> rects;
}

/// 一行的 TextPainter/字形盒缓存。
///
/// 主歌词三层共享同一排版参数：底层暗淡原文、柔光层、白亮层。每帧只改
/// 裁剪路径并复用 paragraph，不重新断行、测量或创建文本布局。
class FoliaLineArtwork {
  FoliaLineArtwork._({
    required this.index,
    required this.role,
    required this.line,
    required this.fontSize,
    required this.base,
    required this.glow,
    required this.bright,
    required this.auxiliary,
    required this.glyphs,
    required this.runes,
    required this.sweepMs,
    required this.auxiliaryGap,
  });

  final int index;
  final FoliaTextRole role;
  final LyricLine line;
  final double fontSize;
  final TextPainter base;
  final TextPainter? glow;
  final TextPainter? bright;
  final TextPainter? auxiliary;
  final List<FoliaGlyphBox> glyphs;
  final List<FoliaRuneTiming> runes;
  final int sweepMs;
  final double auxiliaryGap;

  double get width => base.width;
  double get height => base.height;
  double get auxiliaryHeight => auxiliary?.height ?? 0;

  void dispose() {
    base.dispose();
    glow?.dispose();
    bright?.dispose();
    auxiliary?.dispose();
  }
}

TextPainter _layout(
  String text,
  TextStyle style, {
  required double maxWidth,
  required TextDirection textDirection,
  required TextAlign textAlign,
  int? maxLines,
  String? ellipsis,
}) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textAlign: textAlign,
    textDirection: textDirection,
    maxLines: maxLines,
    ellipsis: ellipsis,
  )..layout(maxWidth: maxWidth);
  return painter;
}

FoliaLineArtwork _buildArtwork({
  required int index,
  required FoliaTextRole role,
  required LyricLine line,
  required List<LyricLine> lyrics,
  required FoliaTypographySpec spec,
}) {
  final palette = spec.palette;
  final direction = spec.textDirection;
  final maxWidth = spec.maxTextWidth;

  if (role == FoliaTextRole.neighbor) {
    final style = TextStyle(
      fontFamily: foliaStageFontFamily,
      color: palette.dimText.withValues(alpha: 0.48),
      fontSize: spec.neighborFontSize,
      fontWeight: FontWeight.w600,
      height: 1.3,
      letterSpacing: 0.2,
      shadows: [
        Shadow(color: palette.accent.withValues(alpha: 0.20), blurRadius: 7),
      ],
    );
    final painter = _layout(
      line.text,
      style,
      maxWidth: maxWidth,
      textDirection: direction,
      textAlign: TextAlign.center,
      maxLines: 2,
      ellipsis: '…',
    );
    return FoliaLineArtwork._(
      index: index,
      role: role,
      line: line,
      fontSize: spec.neighborFontSize,
      base: painter,
      glow: null,
      bright: null,
      auxiliary: null,
      glyphs: const [],
      runes: const [],
      sweepMs: 0,
      auxiliaryGap: 0,
    );
  }

  // 超长句/大字号逐磅收缩，避免把译文和底栏挤出屏幕。通常首轮即命中。
  final requested = spec.heroFontSize;
  final minimum = math.min(requested, math.max(22.0, requested * 0.58));
  var actualSize = requested;
  late TextPainter base;
  late TextStyle baseStyle;
  while (true) {
    baseStyle = TextStyle(
      fontFamily: foliaStageFontFamily,
      color: palette.dimText.withValues(alpha: 0.54),
      fontSize: actualSize,
      fontWeight: FontWeight.w800,
      height: 1.24,
      letterSpacing: actualSize * 0.012,
    );
    base = _layout(
      line.text,
      baseStyle,
      maxWidth: maxWidth,
      textDirection: direction,
      textAlign: TextAlign.center,
    );
    if (base.height <= spec.heroMaxHeight || actualSize <= minimum + 0.001) {
      break;
    }
    base.dispose();
    actualSize = math.max(minimum, actualSize - 1.0);
  }

  final glowStyle = baseStyle.copyWith(
    color: palette.glowText.withValues(alpha: 0.94),
    shadows: [
      Shadow(
        color: palette.accent.withValues(alpha: 0.78),
        blurRadius: (actualSize * 0.48).clamp(10.0, 24.0),
      ),
      Shadow(
        color: palette.warm.withValues(alpha: 0.40),
        blurRadius: (actualSize * 0.72).clamp(14.0, 34.0),
      ),
    ],
  );
  final glow = _layout(
    line.text,
    glowStyle,
    maxWidth: maxWidth,
    textDirection: direction,
    textAlign: TextAlign.center,
  );
  final bright = _layout(
    line.text,
    baseStyle.copyWith(color: palette.glowText),
    maxWidth: maxWidth,
    textDirection: direction,
    textAlign: TextAlign.center,
  );

  // 字形裁剪的计时：逐词可用时按真实演唱时刻，不一致则整句均分。
  final sweepMs = FoliaLyricsTiming.sweepDurationMs(lyrics, index);
  final runes = FoliaRevealSchedule.build(line, sweepMs: sweepMs);
  final glyphBoxes = <FoliaGlyphBox>[];
  for (final rune in runes) {
    if (!rune.visible) continue;
    final boxes = bright.getBoxesForSelection(
      TextSelection(baseOffset: rune.startOffset, extentOffset: rune.endOffset),
      boxHeightStyle: ui.BoxHeightStyle.tight,
    );
    final rects = <Rect>[
      for (final box in boxes)
        if (box.right > box.left && box.bottom > box.top) box.toRect(),
    ];
    if (rects.isNotEmpty) {
      glyphBoxes.add(
        FoliaGlyphBox(
          startMs: rune.startMs,
          endMs: rune.endMs,
          rects: List<Rect>.unmodifiable(rects),
        ),
      );
    }
  }

  TextPainter? auxiliary;
  final auxiliaryText = spec.auxiliaryTextFor(line);
  if (auxiliaryText != null) {
    auxiliary = _layout(
      auxiliaryText,
      TextStyle(
        fontFamily: foliaStageFontFamily,
        color: palette.dimText.withValues(alpha: 0.88),
        fontSize: spec.auxiliaryFontSize,
        fontWeight: FontWeight.w500,
        height: 1.38,
        letterSpacing: 0.35,
      ),
      maxWidth: maxWidth,
      textDirection: direction,
      textAlign: TextAlign.center,
    );
  }

  return FoliaLineArtwork._(
    index: index,
    role: role,
    line: line,
    fontSize: actualSize,
    base: base,
    glow: glow,
    bright: bright,
    auxiliary: auxiliary,
    glyphs: List<FoliaGlyphBox>.unmodifiable(glyphBoxes),
    runes: runes,
    sweepMs: sweepMs,
    auxiliaryGap: math.max(11.0, actualSize * 0.36),
  );
}

/// 有界缓存：只保留焦点主歌词、上一句与下一句邻行提示。
///
/// 每首歌的歌词可达数百行；绝不把整首歌词的 TextPainter 常驻。配置变化、
/// 切歌、卸载时显式释放 TextPainter 持有的原生 Paragraph。
class FoliaTextLayoutCache {
  FoliaTypographySpec? _spec;
  final Map<int, FoliaLineArtwork> _entries = <int, FoliaLineArtwork>{};

  int get length => _entries.length;

  FoliaTypographySpec? get spec => _spec;

  void configure(FoliaTypographySpec spec) {
    if (_spec == spec) return;
    clear();
    _spec = spec;
  }

  FoliaLineArtwork artworkFor({
    required int index,
    required FoliaTextRole role,
    required LyricLine line,
    required List<LyricLine> lyrics,
  }) {
    final spec = _spec;
    if (spec == null) {
      throw StateError('configure() must run before artworkFor()');
    }
    final key = index * 2 + role.index;
    final existing = _entries[key];
    if (existing != null && existing.line == line) return existing;
    existing?.dispose();
    final artwork = _buildArtwork(
      index: index,
      role: role,
      line: line,
      lyrics: lyrics,
      spec: spec,
    );
    _entries[key] = artwork;
    return artwork;
  }

  void retainAround(int focusIndex) {
    _entries.removeWhere((key, artwork) {
      final keep = artwork.role == FoliaTextRole.hero
          ? artwork.index == focusIndex
          : (artwork.index - focusIndex).abs() == 1;
      if (!keep) artwork.dispose();
      return !keep;
    });
  }

  void clear() {
    for (final artwork in _entries.values) {
      artwork.dispose();
    }
    _entries.clear();
  }

  void dispose() {
    clear();
    _spec = null;
  }
}
