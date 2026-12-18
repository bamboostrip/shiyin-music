import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart' show CustomPainter;

import '../../models/music_models.dart';
import 'folia_lyrics_timing.dart';
import 'folia_stage_artwork.dart';
import 'folia_text_layout.dart';

/// Folia「绘光」氛围的原生 Flutter 舞台画笔。
///
/// 视觉语言参考 Folia 的光束、浮尘与歌词 PV 排版，但这里是独立实现的 Canvas
/// 绘制，不包含 Folia/Pixi/WebGL 运行时代码。固定每帧成本：
/// - 背景：线性渐变 + 两团径向柔光 + 两束分层光束；
/// - 星尘：固定 34 颗，纯圆/短线，无逐粒子模糊与分配器；
/// - 歌词：当前行复用三份 TextPainter，只按逐字时间裁剪高亮；不逐帧排版。
class FoliaStagePainter extends CustomPainter {
  const FoliaStagePainter({
    required this.artwork,
    required this.lines,
    required this.focusIndex,
    required this.activeIndex,
    required this.window,
    required this.ambientSeconds,
    required this.cache,
    required this.isBrowsing,
  });

  final FoliaArtwork artwork;
  final List<LyricLine> lines;
  final int focusIndex;
  final int activeIndex;
  final FoliaLineWindow window;
  final double ambientSeconds;
  final FoliaTextLayoutCache cache;
  final bool isBrowsing;

  FoliaPalette get _palette => artwork.palette;

  @override
  void paint(ui.Canvas canvas, ui.Size size) {
    if (size.isEmpty || lines.isEmpty) return;
    final safeFocus = focusIndex.clamp(0, lines.length - 1);
    _paintBackdrop(canvas, size);

    final hero = cache.artworkFor(
      index: safeFocus,
      role: FoliaTextRole.hero,
      line: lines[safeFocus],
      lyrics: lines,
    );
    final heroTop = _heroTop(size, hero);
    final followingPlayback = safeFocus == activeIndex && activeIndex >= 0;
    final easedEntry = followingPlayback
        ? FoliaLyricsTiming.easeOutCubic(window.entry)
        : 1.0;
    final lift = (1 - easedEntry) * 7.0;
    final heroCenter = ui.Offset(
      size.width / 2,
      heroTop + hero.height / 2 + lift,
    );

    _paintHeroAura(
      canvas,
      size,
      heroCenter,
      heroHeight: hero.height,
      pulse: followingPlayback ? window.pulse : 0.35,
    );
    _paintNeighbors(canvas, size, hero, heroTop, safeFocus);
    _paintHero(
      canvas,
      size,
      hero,
      heroTop: heroTop,
      center: heroCenter,
      easedEntry: easedEntry,
      followingPlayback: followingPlayback,
    );
    _paintAuxiliary(canvas, size, hero, heroTop);
  }

  double _heroTop(ui.Size size, FoliaLineArtwork hero) {
    final centerY = size.height * (size.height < 360 ? 0.46 : 0.465);
    final desired = centerY - hero.height / 2;
    final maximum = math.max(10.0, size.height - hero.height - 10);
    return desired.clamp(10.0, maximum).toDouble();
  }

  void _paintBackdrop(ui.Canvas canvas, ui.Size size) {
    final palette = _palette;
    final width = size.width;
    final height = size.height;
    final rect = ui.Offset.zero & size;
    final t = ambientSeconds;
    final pulse = window.pulse;

    canvas.drawRect(
      rect,
      ui.Paint()
        ..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, [
          palette.backgroundTop,
          palette.backgroundBottom,
        ]),
    );

    // 两团缓慢呼吸的底色光晕：径向渐变自带软边，不用每帧 BlurFilter。
    final driftX = math.sin(t * 0.23) * width * 0.09;
    final driftY = math.cos(t * 0.19) * height * 0.06;
    _paintGlowOrb(
      canvas,
      ui.Offset(width * 0.12 + driftX, height * 0.22 + driftY),
      width * 0.86,
      palette.beam,
      0.20 * (0.82 + 0.18 * math.sin(t * 0.48)) * (0.80 + 0.20 * pulse),
    );
    _paintGlowOrb(
      canvas,
      ui.Offset(width * 0.94 - driftX * 0.7, height * 0.78 - driftY * 0.8),
      width * 0.78,
      palette.warm,
      0.15 * (0.80 + 0.20 * math.cos(t * 0.41 + 0.8)) * (0.78 + 0.22 * pulse),
    );

    // 两束斜落的体积光，每束用三层不同宽度的锥形渐变叠出软边。
    final leftBreath = 0.78 + 0.22 * math.sin(t * 0.56);
    _paintSoftBeam(
      canvas,
      size,
      origin: ui.Offset(width * 0.21, -height * 0.09),
      angle: 0.30 + math.sin(t * 0.19) * 0.035,
      color: palette.beam,
      intensity: leftBreath * (0.72 + 0.28 * pulse),
    );
    final rightBreath = 0.76 + 0.24 * math.sin(t * 0.50 + 1.3);
    _paintSoftBeam(
      canvas,
      size,
      origin: ui.Offset(width * 0.80, -height * 0.10),
      angle: -0.37 + math.sin(t * 0.16 + 1.1) * 0.035,
      color: ui.Color.lerp(palette.accent, palette.warm, 0.35)!,
      intensity: rightBreath * (0.70 + 0.30 * pulse),
    );

    _paintMotes(canvas, size);

    // 底部压暗，保证下一句提示与底部操作区有安静的背景。
    canvas.drawRect(
      rect,
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(width / 2, height * 0.58),
          ui.Offset(width / 2, height),
          [const ui.Color(0x00000000), const ui.Color(0x34000000)],
        ),
    );
  }

  void _paintGlowOrb(
    ui.Canvas canvas,
    ui.Offset center,
    double radius,
    ui.Color color,
    double alpha,
  ) {
    if (radius <= 0 || alpha <= 0) return;
    final shader = ui.Gradient.radial(
      center,
      radius,
      [
        color.withValues(alpha: alpha.clamp(0.0, 1.0)),
        color.withValues(alpha: (alpha * 0.34).clamp(0.0, 1.0)),
        color.withValues(alpha: 0),
      ],
      const [0, 0.42, 1],
    );
    canvas.drawCircle(
      center,
      radius,
      ui.Paint()
        ..shader = shader
        ..blendMode = ui.BlendMode.plus,
    );
  }

  void _paintSoftBeam(
    ui.Canvas canvas,
    ui.Size size, {
    required ui.Offset origin,
    required double angle,
    required ui.Color color,
    required double intensity,
  }) {
    final width = size.width;
    final length = math.sqrt(
      size.width * size.width + size.height * size.height,
    );
    final direction = ui.Offset(math.sin(angle), math.cos(angle));
    final end = origin + direction * (length * 1.08);
    final normal = ui.Offset(direction.dy, -direction.dx);

    // 外圈宽且淡、内芯窄而稍亮；不做真实高斯模糊，避免整屏离屏纹理。
    for (final layer in const [
      (widthFactor: 0.30, alpha: 0.038),
      (widthFactor: 0.185, alpha: 0.052),
      (widthFactor: 0.078, alpha: 0.070),
    ]) {
      final bottomHalf = width * layer.widthFactor;
      final topHalf = bottomHalf * 0.055;
      final path = ui.Path()
        ..moveTo(
          origin.dx + normal.dx * topHalf,
          origin.dy + normal.dy * topHalf,
        )
        ..lineTo(
          origin.dx - normal.dx * topHalf,
          origin.dy - normal.dy * topHalf,
        )
        ..lineTo(
          end.dx - normal.dx * bottomHalf,
          end.dy - normal.dy * bottomHalf,
        )
        ..lineTo(
          end.dx + normal.dx * bottomHalf,
          end.dy + normal.dy * bottomHalf,
        )
        ..close();
      final a = (intensity * layer.alpha).clamp(0.0, 1.0);
      final paint = ui.Paint()
        ..blendMode = ui.BlendMode.plus
        ..shader = ui.Gradient.linear(
          origin,
          end,
          [
            color.withValues(alpha: a),
            color.withValues(alpha: a * 0.78),
            color.withValues(alpha: a * 0.40),
            color.withValues(alpha: 0),
          ],
          const [0, 0.28, 0.70, 1],
        );
      canvas.drawPath(path, paint);
    }
  }

  void _paintMotes(ui.Canvas canvas, ui.Size size) {
    final palette = _palette;
    final t = ambientSeconds;
    final pulse = window.pulse;
    final dotPaint = ui.Paint();
    final rayPaint = ui.Paint()
      ..strokeWidth = 0.85
      ..strokeCap = ui.StrokeCap.round;

    for (final mote in artwork.motes) {
      var normalizedY = mote.y - t * mote.riseSpeed;
      normalizedY -= normalizedY.floorToDouble();
      var normalizedX =
          mote.x +
          math.sin(t * mote.swaySpeed + mote.phase) * mote.sway +
          math.sin(t * 0.11 + mote.phase * 0.7) * 0.008;
      normalizedX -= normalizedX.floorToDouble();
      final center = ui.Offset(
        normalizedX * size.width,
        normalizedY * size.height,
      );
      final twinkle =
          0.55 + 0.45 * math.sin(t * mote.twinkleSpeed + mote.phase);
      final alpha = (mote.alpha * twinkle * (0.74 + 0.26 * pulse))
          .clamp(0.03, 0.92)
          .toDouble();
      final color = ui.Color.lerp(
        palette.warm,
        palette.glowText,
        mote.warmMix,
      )!;
      if (mote.sparkle) {
        final arm = mote.radius * (2.9 + 1.5 * twinkle) * (1 + pulse * 0.10);
        rayPaint.color = color.withValues(alpha: alpha * 0.68);
        canvas.drawLine(
          center.translate(-arm, 0),
          center.translate(arm, 0),
          rayPaint,
        );
        canvas.drawLine(
          center.translate(0, -arm * 0.56),
          center.translate(0, arm * 0.56),
          rayPaint,
        );
      }
      dotPaint.color = color.withValues(alpha: alpha);
      final radius = mote.radius * (0.84 + 0.16 * twinkle) * (1 + pulse * 0.08);
      canvas.drawCircle(center, radius, dotPaint);
    }
  }

  void _paintHeroAura(
    ui.Canvas canvas,
    ui.Size size,
    ui.Offset center, {
    required double heroHeight,
    required double pulse,
  }) {
    final palette = _palette;
    final radiusX = size.width * 0.68;
    final radiusY = math.max(90.0, heroHeight * 0.94 + 62.0);
    final alpha = (0.095 + 0.105 * pulse).clamp(0.0, 1.0);
    final shader = ui.Gradient.radial(
      ui.Offset.zero,
      radiusX,
      [
        palette.accent.withValues(alpha: alpha),
        palette.beam.withValues(alpha: alpha * 0.46),
        palette.accent.withValues(alpha: 0),
      ],
      const [0, 0.44, 1],
    );
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(1, radiusY / radiusX);
    canvas.drawCircle(
      ui.Offset.zero,
      radiusX,
      ui.Paint()
        ..shader = shader
        ..blendMode = ui.BlendMode.plus,
    );
    canvas.restore();
  }

  void _paintNeighbors(
    ui.Canvas canvas,
    ui.Size size,
    FoliaLineArtwork hero,
    double heroTop,
    int safeFocus,
  ) {
    if (size.height < 150) return;
    final right = safeFocus + 1;
    if (right < lines.length) {
      final next = cache.artworkFor(
        index: right,
        role: FoliaTextRole.neighbor,
        line: lines[right],
        lyrics: lines,
      );
      final auxTop =
          heroTop +
          hero.height +
          (hero.auxiliary != null
              ? hero.auxiliaryGap + hero.auxiliaryHeight
              : 0);
      final nextTop = auxTop + 19;
      if (nextTop + next.height <= size.height - 8) {
        next.base.paint(
          canvas,
          ui.Offset((size.width - next.width) / 2, nextTop),
        );
      }
    }
    final left = safeFocus - 1;
    if (left >= 0) {
      final previous = cache.artworkFor(
        index: left,
        role: FoliaTextRole.neighbor,
        line: lines[left],
        lyrics: lines,
      );
      final previousTop = heroTop - 17 - previous.height;
      if (previousTop >= 8) {
        previous.base.paint(
          canvas,
          ui.Offset((size.width - previous.width) / 2, previousTop),
        );
      }
    }
  }

  void _paintHero(
    ui.Canvas canvas,
    ui.Size size,
    FoliaLineArtwork hero, {
    required double heroTop,
    required ui.Offset center,
    required double easedEntry,
    required bool followingPlayback,
  }) {
    final scale = 0.972 + 0.028 * easedEntry;
    final topLeft = ui.Offset((size.width - hero.width) / 2, heroTop);
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(scale, scale);
    canvas.translate(-center.dx, -center.dy);
    // 字形盒坐标相对 TextPainter 左上角：把画布原点移到同一点，裁剪路径
    // 与绘制文字就处于同一坐标系（外层入场位移/缩放仍整体生效）。
    canvas.translate(topLeft.dx, topLeft.dy);

    hero.base.paint(canvas, ui.Offset.zero);
    final progress = followingPlayback ? window.progress : 0.0;
    if (followingPlayback && progress > 0) {
      final brightPath = ui.Path();
      final glowPath = ui.Path();
      final elapsedMs = window.elapsedMs;
      final haloPad = (hero.fontSize * 0.62).clamp(12.0, 32.0);
      var hasBright = false;
      var hasGlow = false;
      for (final glyph in hero.glyphs) {
        final fraction = foliaRevealFraction(
          startMs: glyph.startMs,
          endMs: glyph.endMs,
          elapsedMs: elapsedMs,
        );
        if (fraction <= 0) continue;
        for (final rect in glyph.rects) {
          glowPath.addRect(rect.inflate(haloPad));
          hasGlow = true;
          if (fraction >= 1) {
            brightPath.addRect(rect);
          } else {
            brightPath.addRect(
              ui.Rect.fromLTWH(
                rect.left,
                rect.top,
                rect.width * fraction,
                rect.height,
              ),
            );
          }
          hasBright = true;
        }
      }
      if (hasGlow) {
        canvas.save();
        canvas.clipPath(glowPath, doAntiAlias: true);
        hero.glow?.paint(canvas, ui.Offset.zero);
        canvas.restore();
      }
      if (hasBright) {
        canvas.save();
        canvas.clipPath(brightPath, doAntiAlias: true);
        hero.bright?.paint(canvas, ui.Offset.zero);
        canvas.restore();
      }
    }
    canvas.restore();
  }

  void _paintAuxiliary(
    ui.Canvas canvas,
    ui.Size size,
    FoliaLineArtwork hero,
    double heroTop,
  ) {
    final aux = hero.auxiliary;
    if (aux == null) return;
    final top = heroTop + hero.height + hero.auxiliaryGap;
    if (top + aux.height > size.height - 8) return;
    aux.paint(canvas, ui.Offset((size.width - aux.width) / 2, top));
  }

  @override
  bool shouldRepaint(covariant FoliaStagePainter oldDelegate) {
    // 父 State 只在帧推进或输入/设置变化时 build；译文/音译开关变化本身
    // 不改变 size/position，却必须重新绘制（仅语义更新不够）。新画笔很轻，
    // 直接重绘比漏掉某个视觉输入更安全；真正昂贵的是有缓存的 TextPainter。
    return true;
  }
}
