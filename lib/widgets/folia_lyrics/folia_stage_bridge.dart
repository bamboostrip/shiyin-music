import 'dart:convert';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../../models/folia_stage_style.dart';
import '../../models/song.dart';
import 'folia_stage_artwork.dart';

/// 一次「文档态」输入：结构变化（换歌、换样式、开关译文）才需要整包推给 WebView。
@immutable
class FoliaStageDocument {
  const FoliaStageDocument({
    required this.mode,
    required this.lines,
    required this.paletteSeed,
    required this.showTranslation,
    required this.showRomanization,
    required this.lyricScale,
    this.songTitle,
    this.songArtist,
    this.songAlbum,
    this.coverUrl,
    this.duration,
  });

  final FoliaStageStyle mode;

  /// 调用方必须保持同一份列表引用直到歌词真正变化；桥接层用 `identical` 判等。
  final List<LyricLine> lines;
  final String paletteSeed;
  final bool showTranslation;
  final bool showRomanization;
  final double lyricScale;
  final String? songTitle;
  final String? songArtist;
  final String? songAlbum;
  final String? coverUrl;
  final Duration? duration;

  bool sameAs(FoliaStageDocument other) {
    return mode == other.mode &&
        identical(lines, other.lines) &&
        paletteSeed == other.paletteSeed &&
        showTranslation == other.showTranslation &&
        showRomanization == other.showRomanization &&
        lyricScale == other.lyricScale &&
        songTitle == other.songTitle &&
        songArtist == other.songArtist &&
        songAlbum == other.songAlbum &&
        coverUrl == other.coverUrl &&
        duration == other.duration;
  }
}

/// 上游 WebLyricSource 的歌词行结构：秒为单位、`fullText` + `words` 逐词时间。
///
/// - 行结束时间优先用 `line.duration`，其次用逐词时间的最大结束点，再其次用
///   下一行开始时间，最后兜底 5 秒；
/// - 没有逐字时间的行保留空 `words`：上游会用 `buildLineGraphemeTimeline`
///   按行时长均匀推导，不在这里伪造逐字时间。
List<Map<String, dynamic>> buildFoliaBridgeLines(List<LyricLine> lines) {
  final result = <Map<String, dynamic>>[];
  for (var index = 0; index < lines.length; index++) {
    final line = lines[index];
    final startMs = line.time.inMilliseconds;
    final endMs = _resolveLineEndMs(lines, index);
    final words = <Map<String, dynamic>>[];
    for (final word in line.words) {
      final wordStartMs = word.time.inMilliseconds;
      var wordEndMs = wordStartMs + word.duration.inMilliseconds;
      if (wordEndMs <= wordStartMs) wordEndMs = wordStartMs + 1;
      words.add(<String, dynamic>{
        'text': word.text,
        'startTime': _seconds(wordStartMs),
        'endTime': _seconds(wordEndMs),
      });
    }
    final translation = line.translation?.trim();
    final romanization = line.romanization?.trim();
    result.add(<String, dynamic>{
      'id': 'line-$index',
      'startTime': _seconds(startMs),
      'endTime': _seconds(endMs),
      'fullText': line.text,
      if (translation != null && translation.isNotEmpty)
        'translation': line.translation,
      if (romanization != null && romanization.isNotEmpty)
        'romanization': line.romanization,
      'words': words,
    });
  }
  return result;
}

int _resolveLineEndMs(List<LyricLine> lines, int index) {
  final line = lines[index];
  final startMs = line.time.inMilliseconds;
  var maxWordEndMs = 0;
  for (final word in line.words) {
    final end = word.time.inMilliseconds + word.duration.inMilliseconds;
    if (end > maxWordEndMs) maxWordEndMs = end;
  }
  final declared = line.duration?.inMilliseconds ?? 0;
  if (declared > 0) {
    final end = startMs + declared;
    // 行时长为 0 或明显短于逐词末点时不截断逐词动画。
    return maxWordEndMs > end ? maxWordEndMs : end;
  }
  if (maxWordEndMs > startMs) return maxWordEndMs;
  if (index + 1 < lines.length) {
    final nextStart = lines[index + 1].time.inMilliseconds;
    if (nextStart > startMs) return nextStart;
  }
  return startMs + 5000;
}

/// 主题：沿用当前 Folia 的四套稳定色板，转成上游 `Theme` 字段。
///
/// 上游的视觉样式都以 `theme` 为唯一配色来源（背景、主字、强调、副色、关键词）。
Map<String, dynamic> buildFoliaBridgeTheme(String seed) {
  final palette = FoliaPalette.fromSeed(seed);
  return <String, dynamic>{
    'name': 'Folia ${palette.name}',
    'backgroundColor': _hex(palette.backgroundBottom),
    'primaryColor': _hex(palette.glowText),
    'accentColor': _hex(palette.accent),
    'secondaryColor': _hex(palette.beam),
    'fontStyle': 'sans',
    'animationIntensity': 'normal',
  };
}

Map<String, dynamic> buildFoliaBridgePayload(
  FoliaStageDocument document, {
  required Duration position,
  required bool playing,
}) {
  final lines = buildFoliaBridgeLines(document.lines);
  var endMs = 0;
  for (final line in lines) {
    final end = ((line['endTime'] as num?) ?? 0).toDouble();
    if ((end * 1000).round() > endMs) endMs = (end * 1000).round();
  }
  final songMs = document.duration?.inMilliseconds ?? 0;
  final durationMs = songMs > endMs ? songMs : endMs;
  final scale = document.lyricScale.isFinite
      ? document.lyricScale.clamp(0.7, 1.5).toDouble()
      : 1.0;
  return <String, dynamic>{
    'mode': document.mode.id,
    'lines': lines,
    'positionSec': _seconds(
      (position < Duration.zero ? Duration.zero : position).inMilliseconds,
    ),
    'playing': playing,
    'durationSec': durationMs / 1000,
    'seed': document.paletteSeed,
    'theme': buildFoliaBridgeTheme(document.paletteSeed),
    'lyricsFontScale': scale,
    'subtitleFontScale': scale,
    'showTranslation': document.showTranslation,
    'showRomanization': document.showRomanization,
    'songTitle': document.songTitle ?? '',
    'songArtist': document.songArtist ?? '',
    'songAlbum': document.songAlbum ?? '',
    'coverUrl': _remoteCoverUrl(document.coverUrl),
  };
}

String? _remoteCoverUrl(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  return trimmed;
}

String _hex(Color color) {
  final rgb = color.toARGB32() & 0x00FFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0')}';
}

double _seconds(int milliseconds) => milliseconds / 1000;

/// 宿主 → 渲染器脚本的纯逻辑桥：
///
/// - 文档态变化时整包推送（`mode` / `lines` / `theme` …）；
/// - 进度只做「时钟锚点同步」：记录上次推送的播放位置、墙钟与播放态，
///   只有播放态变化或估算位置偏离超过 [driftTolerance]（暂停、seek、漂移）
///   才再推一条紧凑的 `{positionSec, playing}`；
/// - 渲染器收到锚点后自己用 `requestAnimationFrame` 外推，Flutter 不必每帧
///   跨桥发消息。
class FoliaStageBridge {
  FoliaStageBridge({this.driftTolerance = const Duration(milliseconds: 320)});

  final Duration driftTolerance;

  FoliaStageDocument? _document;
  Duration _anchorPosition = Duration.zero;
  DateTime? _anchorAt;
  bool _anchorPlaying = false;
  bool _sentSinceReset = false;

  /// WebView 重新加载 / 首次就绪时调用：下一次 [documentScript] 必定整包发送。
  void reset() {
    _document = null;
    _anchorPosition = Duration.zero;
    _anchorAt = null;
    _anchorPlaying = false;
    _sentSinceReset = false;
  }

  bool get hasSentDocument => _sentSinceReset;

  /// 文档变化（或 [force]）时返回要执行的 JS；否则返回 null。
  String? documentScript(
    FoliaStageDocument document, {
    required Duration position,
    required bool playing,
    required DateTime now,
    bool force = false,
  }) {
    if (!force && _sentSinceReset && _document != null) {
      if (_document!.sameAs(document)) return null;
    }
    _document = document;
    _sentSinceReset = true;
    _anchorTo(position, playing, now);
    return _receiveScript(
      buildFoliaBridgePayload(document, position: position, playing: playing),
    );
  }

  /// 进度同步：返回紧凑时钟脚本，或 null（无需发送）。
  String? clockScript({
    required Duration position,
    required bool playing,
    required DateTime now,
  }) {
    if (!_sentSinceReset || _anchorAt == null) return null;
    var expected = _anchorPosition;
    if (_anchorPlaying) expected += now.difference(_anchorAt!);
    final drift = position - expected;
    final playingChanged = playing != _anchorPlaying;
    if (!playingChanged && drift.abs() <= driftTolerance) return null;
    _anchorTo(position, playing, now);
    return _receiveScript(<String, dynamic>{
      'positionSec': _seconds(position.inMilliseconds),
      'playing': playing,
    });
  }

  void _anchorTo(Duration position, bool playing, DateTime now) {
    _anchorPosition = position < Duration.zero ? Duration.zero : position;
    _anchorAt = now;
    _anchorPlaying = playing;
  }

  String _receiveScript(Object payload) {
    return 'window.FoliaEmbed&&window.FoliaEmbed.receive(${jsonEncode(payload)});';
  }
}

/// 解析渲染器回传的消息：目前只有点击歌词行的 seek 请求。
/// 格式非法、负数或非有限值一律忽略（返回 null）。
Duration? decodeFoliaSeekMessage(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    if (decoded['type'] != 'seek') return null;
    final value = decoded['timeSec'];
    if (value is! num || !value.isFinite || value < 0) return null;
    return Duration(microseconds: (value * Duration.microsecondsPerSecond).round());
  } catch (_) {
    return null;
  }
}
