import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/services/player_frame_driver.dart';
import '../../models/music_models.dart';
import 'folia_lyrics_timing.dart';
import 'folia_stage_artwork.dart';
import 'folia_stage_painter.dart';
import 'folia_text_layout.dart';

/// Flutter 原生绘制的一版 Folia 风格歌词舞台。
///
/// 与现有 Apple 歌词组件平行的独立渲染器，只消费已解析的 [LyricLine]：
/// - 当前句大字居中，逐词/逐字点亮并带柔光；主歌词只缓存三层 TextPainter；
/// - 上下相邻句用作舞台提示，译文/音译跟随焦点；支持纵向浏览、点击跳播
///   与长按回调；
/// - 播放位置由外部 [currentPosition] 注入，内部只用共享 60fps 帧驱动把
///   两次进度回调补平滑；暂停、不可见、TickerMode 关闭或切后台即停表。
///
/// 车机/平台门控在页面层决定是否挂载本组件；本组件不读取设备或网络状态。
class FoliaLyricsView extends StatefulWidget {
  const FoliaLyricsView({
    super.key,
    required this.lines,
    required this.currentPosition,
    required this.isPlaying,
    required this.isPageVisible,
    required this.lyricScale,
    required this.paletteSeed,
    required this.onSeek,
    this.showTranslation = true,
    this.showRomanization = false,
    this.onLongPress,
  });

  final List<LyricLine> lines;

  /// 最近一次播放器上报的 `lyricPosition`（已含平滑与歌词偏移）。
  final Duration currentPosition;
  final bool isPlaying;
  final bool isPageVisible;
  final double lyricScale;

  /// 曲目稳定标识：同一首歌得到同一套星光色板。
  final String paletteSeed;
  final ValueChanged<Duration> onSeek;
  final bool showTranslation;
  final bool showRomanization;
  final VoidCallback? onLongPress;

  @override
  State<FoliaLyricsView> createState() => _FoliaLyricsViewState();
}

class _FoliaLyricsViewState extends State<FoliaLyricsView>
    with WidgetsBindingObserver {
  static const double browseStep = 52;
  static const Duration autoReturnDelay = Duration(seconds: 4);

  final FoliaTextLayoutCache _layoutCache = FoliaTextLayoutCache();
  late FoliaArtwork _artwork;
  late Duration _framePosition;
  Duration _ambientElapsed = Duration.zero;

  bool _tickerModeEnabled = true;
  bool _lifecycleActive = true;
  bool _driverAttached = false;
  bool _browsing = false;
  bool _dragging = false;
  int? _previewIndex;
  int _browseOriginIndex = 0;
  double _dragTravel = 0;
  Timer? _autoReturnTimer;

  bool get _shouldAnimate =>
      widget.isPlaying &&
      widget.isPageVisible &&
      _tickerModeEnabled &&
      _lifecycleActive &&
      widget.lines.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _artwork = FoliaArtwork.forSeed(widget.paletteSeed);
    _framePosition = widget.currentPosition;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _lifecycleActive =
        lifecycle == null ||
        (lifecycle != AppLifecycleState.paused &&
            lifecycle != AppLifecycleState.hidden &&
            lifecycle != AppLifecycleState.detached);
    WidgetsBinding.instance.addObserver(this);
    _syncDriver();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled != _tickerModeEnabled) {
      _tickerModeEnabled = enabled;
      if (!enabled) {
        _framePosition = widget.currentPosition;
      }
      _syncDriver();
    }
  }

  @override
  void didUpdateWidget(covariant FoliaLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final lyricsChanged = !identical(oldWidget.lines, widget.lines);
    final seedChanged = oldWidget.paletteSeed != widget.paletteSeed;
    if (lyricsChanged || seedChanged) {
      _cancelAutoReturn();
      _browsing = false;
      _dragging = false;
      _previewIndex = null;
      _dragTravel = 0;
      _layoutCache.clear();
      _ambientElapsed = Duration.zero;
    }
    if (seedChanged) {
      _artwork = FoliaArtwork.forSeed(widget.paletteSeed);
    }
    if (lyricsChanged ||
        oldWidget.currentPosition != widget.currentPosition ||
        oldWidget.isPlaying != widget.isPlaying ||
        oldWidget.isPageVisible != widget.isPageVisible) {
      _framePosition = widget.currentPosition;
    }
    if (_browsing && _previewIndex != null && widget.lines.isNotEmpty) {
      _previewIndex = _previewIndex!.clamp(0, widget.lines.length - 1);
    }
    _syncDriver();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active =
        state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden &&
        state != AppLifecycleState.detached;
    if (active == _lifecycleActive) return;
    _lifecycleActive = active;
    if (active) _framePosition = widget.currentPosition;
    _syncDriver();
  }

  void _syncDriver() {
    final shouldRun = _shouldAnimate;
    if (shouldRun && !_driverAttached) {
      PlayerFrameDriver.instance.addListener(_onFrame);
      _driverAttached = true;
    } else if (!shouldRun && _driverAttached) {
      PlayerFrameDriver.instance.removeListener(_onFrame);
      _driverAttached = false;
    }
  }

  void _onFrame() {
    if (!mounted || !_shouldAnimate) return;
    setState(() {
      _framePosition += PlayerFrameDriver.step;
      _ambientElapsed += PlayerFrameDriver.step;
    });
  }

  @override
  void dispose() {
    _cancelAutoReturn();
    if (_driverAttached) {
      PlayerFrameDriver.instance.removeListener(_onFrame);
      _driverAttached = false;
    }
    WidgetsBinding.instance.removeObserver(this);
    _layoutCache.dispose();
    super.dispose();
  }

  void _cancelAutoReturn() {
    _autoReturnTimer?.cancel();
    _autoReturnTimer = null;
  }

  void _scheduleAutoReturn() {
    _cancelAutoReturn();
    _autoReturnTimer = Timer(autoReturnDelay, () {
      _autoReturnTimer = null;
      if (!mounted || !_browsing || _dragging) return;
      setState(_clearBrowseState);
    });
  }

  void _clearBrowseState() {
    _browsing = false;
    _dragging = false;
    _previewIndex = null;
    _dragTravel = 0;
  }

  void _resumeFollow() {
    _cancelAutoReturn();
    if (!_browsing && !_dragging) return;
    setState(_clearBrowseState);
  }

  int get _playbackFocus {
    final active = FoliaLyricsTiming.activeIndex(widget.lines, _framePosition);
    return active < 0 ? 0 : active;
  }

  void _onDragStart(DragStartDetails details) {
    if (widget.lines.isEmpty) return;
    _cancelAutoReturn();
    setState(() {
      _browsing = true;
      _dragging = true;
      _browseOriginIndex = _playbackFocus;
      _previewIndex = _browseOriginIndex;
      _dragTravel = 0;
    });
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_browsing || !_dragging || widget.lines.isEmpty) return;
    _dragTravel -= details.delta.dy;
    final steps = (_dragTravel / browseStep).round();
    final next = (_browseOriginIndex + steps).clamp(0, widget.lines.length - 1);
    if (next != _previewIndex) {
      setState(() => _previewIndex = next);
    }
  }

  void _finishDrag() {
    if (!_dragging) return;
    _dragging = false;
    _dragTravel = 0;
    if (!_browsing || _previewIndex == null) return;
    if (_previewIndex == _playbackFocus) {
      setState(_clearBrowseState);
    } else {
      setState(() {});
      _scheduleAutoReturn();
    }
  }

  void _seekPreview() {
    final preview = _previewIndex;
    if (preview == null || preview < 0 || preview >= widget.lines.length) {
      return;
    }
    _cancelAutoReturn();
    final target = widget.lines[preview].time;
    setState(_clearBrowseState);
    widget.onSeek(target);
  }

  void _handleTap() {
    if (!_browsing || _previewIndex == null) return;
    if (_previewIndex == _playbackFocus) {
      _resumeFollow();
    } else {
      _seekPreview();
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        if (!width.isFinite ||
            !height.isFinite ||
            width <= 0 ||
            height <= 0 ||
            widget.lines.isEmpty) {
          return const SizedBox.shrink();
        }
        final scale = widget.lyricScale.isFinite
            ? widget.lyricScale.clamp(0.7, 1.5).toDouble()
            : 1.0;
        final spec = FoliaTypographySpec(
          width: width,
          height: height,
          lyricScale: scale,
          showTranslation: widget.showTranslation,
          showRomanization: widget.showRomanization,
          palette: _artwork.palette,
          textDirection: Directionality.of(context),
        );
        _layoutCache.configure(spec);

        final position = _framePosition;
        final active = FoliaLyricsTiming.activeIndex(widget.lines, position);
        final playbackFocus = active < 0 ? 0 : active;
        final candidate = _previewIndex;
        final focus = _browsing && candidate != null
            ? candidate.clamp(0, widget.lines.length - 1)
            : playbackFocus;
        _layoutCache.retainAround(focus);
        final window = FoliaLyricsTiming.windowAt(
          widget.lines,
          position,
          active,
        );
        final painter = FoliaStagePainter(
          artwork: _artwork,
          lines: widget.lines,
          focusIndex: focus,
          activeIndex: active,
          window: window,
          ambientSeconds: _ambientElapsed.inMicroseconds / 1000000,
          cache: _layoutCache,
          isBrowsing: _browsing,
        );

        final focusedLine = widget.lines[focus];
        final semanticParts = <String>[
          focusedLine.text.trim(),
          ?spec.auxiliaryTextFor(focusedLine),
        ].where((part) => part.isNotEmpty);
        final showSeekPill =
            _browsing && candidate != null && candidate != playbackFocus;

        return RepaintBoundary(
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Semantics(
                  container: true,
                  label: semanticParts.join('\n'),
                  child: ExcludeSemantics(
                    child: GestureDetector(
                      key: const ValueKey('folia_stage_gesture'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _handleTap,
                      onLongPress: widget.onLongPress,
                      onVerticalDragStart: _onDragStart,
                      onVerticalDragUpdate: _onDragUpdate,
                      onVerticalDragEnd: (_) => _finishDrag(),
                      onVerticalDragCancel: _finishDrag,
                      child: CustomPaint(
                        key: const ValueKey('folia_stage_canvas'),
                        painter: painter,
                      ),
                    ),
                  ),
                ),
                if (showSeekPill)
                  Positioned(
                    right: 16,
                    top: 10,
                    child: _FoliaSeekPill(
                      key: const ValueKey('folia_lyric_seek_pointer_button'),
                      time: widget.lines[candidate].time,
                      onTap: _seekPreview,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @visibleForTesting
  int get activeIndexForTest =>
      FoliaLyricsTiming.activeIndex(widget.lines, _framePosition);

  @visibleForTesting
  Duration get displayedPositionForTest => _framePosition;

  @visibleForTesting
  bool get isAnimatingForTest => _driverAttached;

  @visibleForTesting
  bool get isBrowsingForTest => _browsing;

  @visibleForTesting
  int? get previewIndexForTest => _previewIndex;

  @visibleForTesting
  int get cachedArtworkCountForTest => _layoutCache.length;
}

class _FoliaSeekPill extends StatelessWidget {
  const _FoliaSeekPill({super.key, required this.time, required this.onTap});

  final Duration time;
  final VoidCallback onTap;

  String get _label {
    final totalSeconds = time.inSeconds;
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0x6610152A),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.38),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.24),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.play_arrow_rounded, size: 15, color: Colors.white),
            const SizedBox(width: 3),
            Text(
              _label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
                height: 1,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
