// 逐字卡拉OK行（issue #49）的对齐回归。
//
// 根因：Flutter 的 TextPainter 把「对齐」实现成
// `paintOffset.dx = alignment × (contentWidth − paragraph.width)`，
// 而 `contentWidth = clamp(最长行固有宽, minWidth, maxWidth)`。
// 我们原来没传 minWidth（缺省 0），于是短句的 contentWidth 收缩成文本固有宽，
// 偏移量变成负数，正好把段落内部的居中抵消掉，字形落回行首——
// 表现为「只有（较短）当前高亮行靠左，其余行走 Text 由 Column 居中」。
//
// 修复：整页歌词的多行路径把 minWidth 也撑到 maxWidth（contentWidth 不再收缩，
// 偏移恒为 0，对齐交给段落自己分配）；单行/跑马灯路径保持固有宽。
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/ui/player/karaoke_painter.dart';
import 'package:shiyin_music/ui/player/lyric_karaoke_text.dart';

/// 短句：固有宽远小于行宽，正是用户反馈里那种"短高亮句靠左"的形态。
const _shortText = 'Oh hey';
const _shortWords = ['Oh ', 'hey'];

/// 长句：超过行宽，必须按 maxWidth 换行（验证 minWidth 不会改变断行）。
const _longText = 'Oh uh hey ey hey we walked in fields of golden hay';
const _longWords = [
  'Oh uh ',
  'hey ey ',
  'hey we ',
  'walked in ',
  'fields ',
  'of ',
  'golden hay',
];

LyricLine _line(String text, List<String> pieces) {
  assert(pieces.join() == text, 'words 拼起来必须等于整行文本');
  return LyricLine(
    time: Duration.zero,
    text: text,
    words: [
      for (var i = 0; i < pieces.length; i++)
        LyricWord(
          time: Duration(milliseconds: i * 220),
          duration: const Duration(milliseconds: 220),
          text: pieces[i],
        ),
    ],
  );
}

LyricLine _shortLine() => _line(_shortText, _shortWords);

const _probeStyle = TextStyle(
  color: Colors.white,
  fontSize: 26,
  height: 1.28,
  fontWeight: FontWeight.w900,
);

KaraokeLinePainter _painter({
  TextAlign textAlign = TextAlign.center,
  TextDirection textDirection = TextDirection.ltr,
  int? maxLines,
  double maxWidth = 400,
  Duration position = const Duration(milliseconds: 300),
  LyricLine? line,
}) => KaraokeLinePainter(
  line: line ?? _shortLine(),
  position: position,
  style: _probeStyle,
  baseColor: const Color(0x57FFFFFF),
  activeColor: Colors.white,
  textDirection: textDirection,
  textAlign: textAlign,
  maxLines: maxLines,
  maxWidth: maxWidth,
);

/// 量一张图里墨迹的水平范围。
({int left, int right, int boxWidth}) _inkBounds(
  ui.Image image,
  ByteData data,
) {
  final bytes = data.buffer.asUint8List();
  final width = image.width;
  final height = image.height;
  var left = -1;
  var right = -1;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      final lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) / 3.0;
      if (lum > 40) {
        left = left < 0 ? x : math.min(left, x);
        right = right < 0 ? x : math.max(right, x);
      }
    }
  }
  return (left: left, right: right, boxWidth: width);
}

/// 直接画一张 KaraokeLinePainter 的图（不经过 widget 层），量墨迹位置。
Future<({int left, int right, int boxWidth})> _paintAndMeasure(
  WidgetTester tester,
  KaraokeLinePainter painter, {
  required int width,
  required int height,
}) async {
  late ({int left, int right, int boxWidth}) result;
  await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = Colors.black,
    );
    painter.paint(canvas, Size(width.toDouble(), height.toDouble()));
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    result = _inkBounds(image, data);
    image.dispose();
  });
  return result;
}

Future<({int left, int right, int boxWidth})> _measureTree(
  WidgetTester tester,
  GlobalKey boundaryKey,
) async {
  final boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  late ({int left, int right, int boxWidth}) result;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    result = _inkBounds(image, data);
    image.dispose();
  });
  return result;
}

Widget _boundaryBox(
  GlobalKey key,
  Widget child, {
  double width = 400,
  double height = 90,
}) => Align(
  alignment: Alignment.topLeft,
  child: RepaintBoundary(
    key: key,
    child: Container(
      width: width,
      height: height,
      color: Colors.black,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [child],
      ),
    ),
  ),
);

Widget _app(GlobalKey key, Widget child) =>
    MaterialApp(home: Scaffold(body: _boundaryBox(key, child)));

Widget _tallApp(GlobalKey key, Widget child) =>
    MaterialApp(home: Scaffold(body: _boundaryBox(key, child, height: 260)));

void main() {
  group('KaraokeLinePainter 排版宽度', () {
    test('短句在多行路径：段宽撑满 maxWidth（contentWidth 不许收缩）', () {
      for (final align in [TextAlign.left, TextAlign.center, TextAlign.right]) {
        final painter = _painter(textAlign: align);
        addTearDown(painter.release);
        expect(
          painter.width,
          400,
          reason: '段宽必须等于 maxWidth，否则 paintOffset 会把居中抵消掉：$align',
        );
      }
    });

    test('长句：仍然按 maxWidth 换行，段宽同样撑满', () {
      final short = _painter();
      final long = _painter(line: _line(_longText, _longWords));
      addTearDown(short.release);
      addTearDown(long.release);

      expect(long.width, 400);
      expect(
        long.height,
        greaterThan(short.height * 1.5),
        reason: '长句必须换行（minWidth 不能把断行宽度也撑成一行放不下）',
      );
    });

    test('短句在单行路径（maxLines == 1）：保持文本固有宽', () {
      final intrinsic = _painter(maxLines: 1, maxWidth: 2000);
      addTearDown(intrinsic.release);
      expect(intrinsic.width, greaterThan(0));
      expect(
        intrinsic.width,
        lessThan(400),
        reason: '单行必须收缩到文本固有宽（否则 MarqueeSingleLine 不滚）',
      );

      final unbounded = _painter(maxWidth: double.infinity);
      addTearDown(unbounded.release);
      expect(unbounded.width, intrinsic.width, reason: '无界宽与单行同宽');
    });
  });

  group('KaraokeLinePainter 绘制位置', () {
    testWidgets('短句居中：墨迹左右留白相等（修复前会被拉到最左）', (tester) async {
      final painter = _painter(textAlign: TextAlign.center);
      addTearDown(painter.release);
      final bounds = await _paintAndMeasure(
        tester,
        painter,
        width: 400,
        height: 90,
      );
      final leftGap = bounds.left;
      final rightGap = bounds.boxWidth - 1 - bounds.right;
      expect(
        (leftGap - rightGap).abs(),
        lessThanOrEqualTo(4),
        reason: '居中时左右留白应相等（left=$leftGap right=$rightGap）',
      );
      expect(leftGap, greaterThan(20), reason: '居中时不能贴着左边');
    });

    testWidgets('短句靠右：墨迹贴右缘', (tester) async {
      final painter = _painter(textAlign: TextAlign.right);
      addTearDown(painter.release);
      final bounds = await _paintAndMeasure(
        tester,
        painter,
        width: 400,
        height: 90,
      );
      expect(bounds.boxWidth - 1 - bounds.right, lessThan(12));
      expect(bounds.left, greaterThan(100), reason: '靠右时不能贴左边');
    });

    testWidgets('短句靠左：墨迹贴左缘（左对齐不能被"修"坏）', (tester) async {
      final painter = _painter(textAlign: TextAlign.left);
      addTearDown(painter.release);
      final bounds = await _paintAndMeasure(
        tester,
        painter,
        width: 400,
        height: 90,
      );
      expect(bounds.left, lessThan(12));
    });
  });

  group('KaraokeLinePainter 重绘判定', () {
    test('textAlign 变更要重绘', () {
      final left = _painter(textAlign: TextAlign.left);
      final center = _painter(textAlign: TextAlign.center);
      addTearDown(left.release);
      addTearDown(center.release);
      expect(center.shouldRepaint(left), isTrue);
    });

    test('textDirection 变更要重绘', () {
      final ltr = _painter(textDirection: TextDirection.ltr);
      final rtl = _painter(textDirection: TextDirection.rtl);
      addTearDown(ltr.release);
      addTearDown(rtl.release);
      expect(rtl.shouldRepaint(ltr), isTrue);
    });

    test('同一对齐、仅位置推进：仍然要重绘（逐字扫色不能停）', () {
      final base = _painter();
      final moved = base.withPosition(const Duration(milliseconds: 900));
      addTearDown(moved.release);
      expect(moved.shouldRepaint(base), isTrue);
      expect(moved.textAlign, base.textAlign, reason: 'withPosition 必须带着对齐');
    });
  });

  group('LyricText 端到端', () {
    testWidgets('对齐从"靠左"切到"居中"：高亮行立刻跟着重绘', (tester) async {
      final boundaryKey = GlobalKey();
      const position = Duration(milliseconds: 300);

      await tester.pumpWidget(
        _app(
          boundaryKey,
          LyricText(
            line: _shortLine(),
            active: true,
            position: position,
            styleOverride: _probeStyle,
            textAlign: TextAlign.left,
          ),
        ),
      );
      await tester.pump();

      final leftAligned = await _measureTree(tester, boundaryKey);
      expect(
        leftAligned.left,
        lessThan(12),
        reason: '靠左时墨迹应贴近左缘（实际 ${leftAligned.left}）',
      );

      // 只改对齐、不推进播放位置。
      await tester.pumpWidget(
        _app(
          boundaryKey,
          LyricText(
            line: _shortLine(),
            active: true,
            position: position,
            styleOverride: _probeStyle,
            textAlign: TextAlign.center,
          ),
        ),
      );
      await tester.pump();

      final centered = await _measureTree(tester, boundaryKey);
      final leftGap = centered.left;
      final rightGap = centered.boxWidth - 1 - centered.right;
      expect(
        (leftGap - rightGap).abs(),
        lessThanOrEqualTo(4),
        reason: '居中后左右留白应相等（left=$leftGap right=$rightGap）',
      );
    });

    testWidgets('靠右对齐：高亮行墨迹贴右缘', (tester) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        _app(
          boundaryKey,
          LyricText(
            line: _shortLine(),
            active: true,
            position: const Duration(milliseconds: 300),
            styleOverride: _probeStyle,
            textAlign: TextAlign.right,
          ),
        ),
      );
      await tester.pump();

      final bounds = await _measureTree(tester, boundaryKey);
      expect(bounds.boxWidth - 1 - bounds.right, lessThan(12));
      expect(bounds.left, greaterThan(100));
    });

    // 护栏用例（不是 #49 的回归）：换行长句的固有宽本来就顶到 maxWidth，
    // 修复前后都居中。留着是为了防止有人把断行宽度一起改坏。
    testWidgets('长句居中：换行后整体仍居中（护栏）', (tester) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        _tallApp(
          boundaryKey,
          LyricText(
            line: _line(_longText, _longWords),
            active: true,
            position: const Duration(milliseconds: 300),
            styleOverride: _probeStyle,
            textAlign: TextAlign.center,
          ),
        ),
      );
      await tester.pump();

      final bounds = await _measureTree(tester, boundaryKey);
      final leftGap = bounds.left;
      final rightGap = bounds.boxWidth - 1 - bounds.right;
      expect(
        (leftGap - rightGap).abs(),
        lessThanOrEqualTo(6),
        reason: '长句换行后整体仍应居中（left=$leftGap right=$rightGap）',
      );
    });

    // 逐字裁剪切区（getBoxesForSelection）与绘制共用同一份排版参数，跑偏不会
    // 崩溃、只会让扫色错位，所以固化成断言：底图透明 + 进度拉满时，图上只剩
    // 「按切区重绘的高亮层」，它的墨迹必须和整行墨迹重合。
    testWidgets('逐字裁剪切区与字形重合（扫色不错位）', (tester) async {
      final base = KaraokeLinePainter(
        line: _shortLine(),
        position: Duration.zero,
        style: _probeStyle,
        baseColor: Colors.white,
        activeColor: Colors.white,
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
        maxLines: null,
        maxWidth: 400,
      );
      final highlightOnly = KaraokeLinePainter(
        line: _shortLine(),
        // 远大于整行时长 → 每个词的进度都是 1，切区覆盖整行。
        position: const Duration(minutes: 1),
        style: _probeStyle,
        baseColor: Colors.transparent,
        activeColor: Colors.white,
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
        maxLines: null,
        maxWidth: 400,
      );
      addTearDown(base.release);
      addTearDown(highlightOnly.release);

      final lineInk = await _paintAndMeasure(
        tester,
        base,
        width: 400,
        height: 90,
      );
      final clipInk = await _paintAndMeasure(
        tester,
        highlightOnly,
        width: 400,
        height: 90,
      );

      expect(
        (clipInk.left - lineInk.left).abs(),
        lessThanOrEqualTo(1),
        reason: '切区左缘应与字形重合（line=${lineInk.left} clip=${clipInk.left}）',
      );
      expect(
        (clipInk.right - lineInk.right).abs(),
        lessThanOrEqualTo(1),
        reason: '切区右缘应与字形重合（line=${lineInk.right} clip=${clipInk.right}）',
      );
    });
  });
}
