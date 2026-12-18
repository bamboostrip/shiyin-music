import 'dart:math' as math;
import 'package:flutter/foundation.dart' show immutable;

import '../../models/music_models.dart';

/// 单行歌词的视觉时间窗（毫秒，相对本行开始）。
@immutable
class FoliaLineWindow {
  const FoliaLineWindow({
    required this.startMs,
    required this.sweepMs,
    required this.elapsedMs,
    required this.progress,
    required this.entry,
    required this.pulse,
  });

  /// 本行开始时刻（歌曲绝对毫秒）。
  final int startMs;

  /// 从本行开始到逐字点亮走完的时长。
  final int sweepMs;

  /// 相对本行开始的播放时间，范围 `[0, sweepMs]`。
  final int elapsedMs;

  /// 整行点亮进度 `[0, 1]`。
  final double progress;

  /// 入场进度 `[0, 1]`（约 420ms）。
  final double entry;

  /// 由换行与点亮进度驱动的柔光包络 `[0, 1]`；不是音频能量分析。
  final double pulse;
}

/// Folia 舞台的时间轴。只消费已有歌词与 `lyricPosition`，不改播放进度，
/// 不扫描音频，也不在暂停时自行积分时间。
abstract final class FoliaLyricsTiming {
  static const int entryDurationMs = 420;
  static const int fallbackLineMs = 5000;
  static const int minimumSweepMs = 180;
  static const int maximumSweepMs = 36000;

  static int _clampInt(int value, int low, int high) {
    if (value < low) return low;
    if (value > high) return high;
    return value;
  }

  static double _clamp01(double value) {
    if (!value.isFinite || value <= 0) return 0;
    if (value >= 1) return 1;
    return value;
  }

  /// 最后一个不晚于 [position] 的行索引；早于首句返回 -1。
  ///
  /// 二分查找，避免每帧线性扫描长歌词。重复时间戳取最后一个，确保同一
  /// 时刻开始的新句能立即成为焦点。
  static int activeIndex(List<LyricLine> lines, Duration position) {
    if (lines.isEmpty) return -1;
    final positionMs = position.inMilliseconds;
    var low = 0;
    var high = lines.length - 1;
    var answer = -1;
    while (low <= high) {
      final mid = low + ((high - low) >> 1);
      if (lines[mid].time.inMilliseconds <= positionMs) {
        answer = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return answer;
  }

  /// 本行歌词应点亮多久。
  ///
  /// 优先使用真实逐词终点（最长 word.time + word.duration），其次显式
  /// line.duration、下一行时间差，最后才用 5 秒兜底。异常时长做温和夹取，
  /// 防止脏数据把扫光拉成几分钟或瞬间闪完。
  static int sweepDurationMs(List<LyricLine> lines, int index) {
    if (index < 0 || index >= lines.length) {
      return fallbackLineMs;
    }
    final line = lines[index];
    final startMs = line.time.inMilliseconds;
    var raw = 0;

    if (line.words.isNotEmpty) {
      var endMs = startMs;
      for (final word in line.words) {
        final wordEnd = word.time.inMilliseconds + word.duration.inMilliseconds;
        if (wordEnd > endMs) endMs = wordEnd;
      }
      raw = endMs - startMs;
    }

    if (raw <= 0) {
      raw = line.duration?.inMilliseconds ?? 0;
    }
    if (raw <= 0 && index + 1 < lines.length) {
      raw = lines[index + 1].time.inMilliseconds - startMs;
    }
    if (raw <= 0) raw = fallbackLineMs;
    return _clampInt(raw, minimumSweepMs, maximumSweepMs);
  }

  /// 计算当前行在给定播放位置的动画参数。
  static FoliaLineWindow windowAt(
    List<LyricLine> lines,
    Duration position,
    int activeIndex,
  ) {
    if (activeIndex < 0 || activeIndex >= lines.length) {
      return const FoliaLineWindow(
        startMs: 0,
        sweepMs: fallbackLineMs,
        elapsedMs: 0,
        progress: 0,
        entry: 0,
        pulse: 0.18,
      );
    }
    final startMs = lines[activeIndex].time.inMilliseconds;
    final sweepMs = sweepDurationMs(lines, activeIndex);
    final rawElapsed = position.inMilliseconds - startMs;
    final elapsedMs = _clampInt(rawElapsed, 0, sweepMs);
    final progress = _clamp01(elapsedMs / sweepMs);
    final entry = _clamp01(elapsedMs / entryDurationMs);
    // 入场时有一次柔光抬升，行内随点亮进度缓慢鼓起再回落；长间奏时
    // 保留一点底光，不让舞台完全熄灭。
    final entryArc = entry < 1 ? math.sin(entry * math.pi) : 0.0;
    final lineArc = math.sin(progress * math.pi);
    final pulse = _clamp01(0.18 + 0.62 * lineArc + 0.20 * entryArc);
    return FoliaLineWindow(
      startMs: startMs,
      sweepMs: sweepMs,
      elapsedMs: elapsedMs,
      progress: progress,
      entry: entry,
      pulse: pulse,
    );
  }

  /// 入场位移/缩放使用的缓出曲线。
  static double easeOutCubic(double value) {
    final t = 1 - _clamp01(value);
    return 1 - t * t * t;
  }
}

/// 单个可绘制字符簇（按 Unicode rune 切分）的时间计划。
@immutable
class FoliaRuneTiming {
  const FoliaRuneTiming({
    required this.startOffset,
    required this.endOffset,
    required this.startMs,
    required this.endMs,
    required this.visible,
  });

  /// UTF-16 起止偏移，直接用于 TextPainter.getBoxesForSelection。
  final int startOffset;
  final int endOffset;

  /// 相对本行开始毫秒。
  final int startMs;
  final int endMs;

  /// 空白不占可见字形，但仍保留在索引表里。
  final bool visible;
}

/// 歌词字形时间计划：优先逐词时间，文本对不上时退化为整行均分。
abstract final class FoliaRevealSchedule {
  static bool _isBlank(int rune) {
    if (rune == 0x20 || rune == 0x09 || rune == 0x0A || rune == 0x0D) {
      return true;
    }
    return String.fromCharCode(rune).trim().isEmpty;
  }

  static List<FoliaRuneTiming> build(LyricLine line, {required int sweepMs}) {
    final text = line.text;
    final visibleOffsets = <int>[];
    final all =
        <({int startOffset, int endOffset, int rune, int visibleIndex})>[];
    var offset = 0;
    for (final rune in text.runes) {
      final width = rune > 0xFFFF ? 2 : 1;
      final blank = _isBlank(rune);
      final visibleIndex = blank ? -1 : visibleOffsets.length;
      if (!blank) visibleOffsets.add(all.length);
      all.add((
        startOffset: offset,
        endOffset: offset + width,
        rune: rune,
        visibleIndex: visibleIndex,
      ));
      offset += width;
    }

    // 默认：所有可见字均匀铺满本行时长。
    final timedStarts = List<int>.filled(visibleOffsets.length, 0);
    final timedEnds = List<int>.filled(visibleOffsets.length, 0);
    if (visibleOffsets.isNotEmpty) {
      for (var i = 0; i < visibleOffsets.length; i++) {
        timedStarts[i] = (sweepMs * i / visibleOffsets.length).round();
        timedEnds[i] = (sweepMs * (i + 1) / visibleOffsets.length).round();
      }
    }

    // 逐词表：保留空格与标点作形状校验，但只给可见字分配时间。
    final wordRunes = <({int rune, int startMs, int endMs})>[];
    final lineStartMs = line.time.inMilliseconds;
    for (final word in line.words) {
      final runes = word.text.runes.toList(growable: false);
      if (runes.isEmpty) continue;
      final duration = math.max(0, word.duration.inMilliseconds);
      final relativeStart = word.time.inMilliseconds - lineStartMs;
      for (var i = 0; i < runes.length; i++) {
        final start = relativeStart + (duration * i / runes.length).round();
        final end = relativeStart + (duration * (i + 1) / runes.length).round();
        wordRunes.add((
          rune: runes[i],
          startMs: start,
          endMs: math.max(start, end),
        ));
      }
    }

    if (wordRunes.isNotEmpty) {
      // 对齐非空白 rune 序列；解析器给 text 与 words 加空格/标点的方式
      // 不完全一致时安全回退，不能把高亮错配到别的字。
      final rawVisible = <({int rune, int startMs, int endMs})>[
        for (final item in wordRunes)
          if (!_isBlank(item.rune)) item,
      ];
      var matches = rawVisible.length == visibleOffsets.length;
      if (matches) {
        for (var i = 0; i < visibleOffsets.length; i++) {
          if (all[visibleOffsets[i]].rune != rawVisible[i].rune) {
            matches = false;
            break;
          }
        }
      }
      if (matches) {
        for (var i = 0; i < visibleOffsets.length; i++) {
          final start = rawVisible[i].startMs.clamp(0, sweepMs);
          final end = rawVisible[i].endMs.clamp(start, sweepMs);
          timedStarts[i] = start;
          timedEnds[i] = end;
        }
      }
    }

    return List<FoliaRuneTiming>.generate(all.length, (index) {
      final rune = all[index];
      if (rune.visibleIndex < 0) {
        return FoliaRuneTiming(
          startOffset: rune.startOffset,
          endOffset: rune.endOffset,
          startMs: 0,
          endMs: 0,
          visible: false,
        );
      }
      return FoliaRuneTiming(
        startOffset: rune.startOffset,
        endOffset: rune.endOffset,
        startMs: timedStarts[rune.visibleIndex],
        endMs: timedEnds[rune.visibleIndex],
        visible: true,
      );
    }, growable: false);
  }
}

/// 单个字在当前行时刻的照亮比例 `[0, 1]`。
double foliaRuneReveal(FoliaRuneTiming timing, int elapsedMs) {
  if (!timing.visible) return 0;
  return foliaRevealFraction(
    startMs: timing.startMs,
    endMs: timing.endMs,
    elapsedMs: elapsedMs,
  );
}

/// 已排版字形盒与逐词时间表共用的进度函数。
double foliaRevealFraction({
  required int startMs,
  required int endMs,
  required int elapsedMs,
}) {
  if (elapsedMs < startMs) return 0;
  if (endMs <= startMs) return 1;
  final value = (elapsedMs - startMs) / (endMs - startMs);
  if (value <= 0) return 0;
  if (value >= 1) return 1;
  return value;
}
