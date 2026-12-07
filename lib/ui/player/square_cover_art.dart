import 'package:flutter/material.dart';

import '../widgets/artwork.dart';

/// 方形圆角播放页封面（issue #42）。
///
/// 车机两套版式（分栏 / 沉浸）都用它：圆角与阴影按边长等比取，不同车机
/// 分辨率（800x480、1280x720、1920x720）下切角观感一致，不会出现「小屏
/// 圆得像个球、大屏几乎是直角」。
///
/// 解码档：`highRes: true` 走播放页大图的 2x/600 档（见 [decodeSizeFor]），
/// 所以调用方把 [side] 钳在 600 以内最省内存也最清晰。
class SquareCoverArt extends StatelessWidget {
  const SquareCoverArt({
    super.key,
    required this.coverUrl,
    required this.side,
    this.shadowAlpha = .34,
  });

  final String? coverUrl;
  final double side;

  /// 投影浓度：沉浸版式压在模糊封面上要更重一点，分栏版式可以淡些。
  final double shadowAlpha;

  /// 圆角半径（边长比例），供需要自己算内边距的调用方复用。
  static double radiusFor(double side) => side * .032;

  @override
  Widget build(BuildContext context) {
    final radius = radiusFor(side);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: shadowAlpha),
            blurRadius: 28,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: Artwork(
        url: coverUrl,
        size: side,
        borderRadius: radius,
        // 播放页大图：任何形态都保持 2x/600 解码档。
        highRes: true,
      ),
    );
  }
}

