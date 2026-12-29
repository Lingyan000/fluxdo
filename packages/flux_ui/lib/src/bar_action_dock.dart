import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// 操作组首格的占位。移动控件保留自己的命中区域，底色和高光交给整组绘制。
/// 作为顶栏操作组的首个元素使用。跨行时顶栏需允许绘制溢出。
class FluxBarActionDock extends SizedBox {
  FluxBarActionDock({super.key, super.child, required this.frame})
    : super.square(dimension: frame.value.extent);

  /// 滚动或路由直接驱动绘制，按钮本身无需按帧重建。
  final Animation<FluxBarDockFrame> frame;
}

/// [bounds] 是移动控件相对其最终格中心的矩形，使用实际屏幕方向。
/// [progress] 从分离的两个端帽变为一整块胶囊。
@immutable
class FluxBarDockFrame {
  FluxBarDockFrame({
    required this.extent,
    required this.bounds,
    required this.progress,
  }) : assert(progress >= 0 && progress <= 1),
       assert(extent > 0 && bounds.height > 0);

  final double extent;
  final Rect bounds;
  final double progress;

  Rect face(Rect group, TextDirection direction) {
    final inset = (extent - group.height) * progress / 2;
    final start = direction == TextDirection.rtl
        ? group.right - group.height / 2
        : group.left + group.height / 2;
    final rect = bounds.shift(Offset(start, group.center.dy)).deflate(inset);
    if (rect.width >= rect.height) return rect;
    return Rect.fromCenter(
      center: rect.center,
      width: rect.height,
      height: rect.height,
    );
  }

  // 只连接相邻的两个端帽。沿外轮廓连续走一周，避免半透明底色相叠、
  // 内侧重复描边，以及每帧执行路径布尔运算。
  Path outline(Rect group, TextDirection direction) {
    if (progress == 1) {
      return Path()..addRRect(
        RRect.fromRectAndRadius(group, Radius.circular(group.height / 2)),
      );
    }
    final rtl = direction == TextDirection.rtl;
    final moving = face(group, direction);
    final fixed = Rect.fromLTRB(
      group.left + (rtl ? 0 : extent),
      group.top,
      group.right - (rtl ? extent : 0),
      group.bottom,
    );
    final left = rtl ? fixed : moving;
    final right = rtl ? moving : fixed;
    final a = left.height / 2;
    final b = right.height / 2;
    final start = left.centerRight - Offset(a, 0);
    final end = right.centerLeft + Offset(b, 0);
    final delta = end - start;
    final distance = delta.distance;
    final gap = distance - a - b;
    // 在相邻圆端上取平滑最小值的零等值线。靠近时先相互吸引，
    // 间隙小于一半平滑半径才会连通，拉开时自然分裂为两个轮廓。
    final radius = math.min(a, b);
    final angle = delta.direction;
    final limit =
        math.sqrt(
          distance * distance + radius * radius - 2 * radius * delta.dy.abs(),
        ) -
        math.max(a, b);
    final k = math.min(limit, radius * math.sin(progress * math.pi / 2));
    if (k <= 0 || gap >= k || delta.dx <= 0) {
      return Path()
        ..addRRect(RRect.fromRectAndRadius(left, Radius.circular(a)))
        ..addRRect(RRect.fromRectAndRadius(right, Radius.circular(b)));
    }

    final normal = Offset(-delta.dy, delta.dx) / distance;
    final path = Path();
    final connected = 2 * gap <= k;
    final stop = connected ? .5 : .5 * (1 - math.sqrt(2 * gap / k - 1));
    // 归位时把连接处逐渐抚平为胶囊的上下直边。分离前先解除抚平。
    final flat =
        const Interval(.48, 1, curve: Curves.easeInOut).transform(progress) *
        ((k - 2 * gap) / (radius * .24)).clamp(0.0, 1.0);
    const half = math.pi / 2;
    final l = Rect.fromCircle(center: start, radius: a);
    final r = Rect.fromCircle(center: end, radius: b);

    // 平滑最小值为零时，到两圆边缘的距离分别为 k·t² 和 k·(1−t)²。
    // 直接求扩张圆的交点，只采样受影响的两小段弧，不做整块逐像素运算。
    double along(double u, double v) =>
        (distance * distance + u * u - v * v) / (2 * distance);
    final x0 = along(a, b + k);
    final x1 = along(a + k, b);
    final leftAngle = math.acos((x0 / a).clamp(-1.0, 1.0));
    final rightAngle = math.acos(((distance - x1) / b).clamp(-1.0, 1.0));
    final topLeft = (angle - leftAngle) * (1 - flat) - half * flat;
    final topRight = (angle + rightAngle) * (1 - flat) + half * flat;
    final bottomLeft = (angle + leftAngle) * (1 - flat) + half * flat;
    final bottomRight = (angle - rightAngle) * (1 - flat) - half * flat;

    final y0 = math.sqrt(math.max(0.0, a * a - x0 * x0));
    final y1 = math.sqrt(
      math.max(0.0, b * b - (distance - x1) * (distance - x1)),
    );
    void curve(bool fromLeft, double side, {bool reverse = false}) {
      final p =
          start + Offset.fromDirection(side < 0 ? topLeft : bottomLeft, a);
      final q =
          end - Offset.fromDirection(side < 0 ? topRight : bottomRight, b);
      const steps = 12;
      for (var i = 1; i <= steps; i++) {
        final f = reverse ? i / steps : 1 - i / steps;
        final h = stop * (1 - f * f);
        final t = fromLeft ? h : 1 - h;
        final u = a + k * t * t;
        final v = b + k * (1 - t) * (1 - t);
        final x = along(u, v);
        final y = math.sqrt(math.max(0.0, u * u - x * x));
        final fraction = (x - x0) / (x1 - x0);
        final depth = y - y0 - (y1 - y0) * fraction;
        // 两端并不总在同一高度，收尾时用水平切线接回按钮。
        final vertical =
            fraction + flat * fraction * (1 - fraction) * (2 * fraction - 1);
        final bend = side * depth * (1 - flat);
        path.lineTo(
          p.dx + (q.dx - p.dx) * fraction + normal.dx * bend,
          p.dy + (q.dy - p.dy) * vertical + normal.dy * bend,
        );
      }
    }

    path.arcTo(l, -half, half + topLeft, true);
    curve(true, -1);
    if (!connected) {
      curve(true, 1, reverse: true);
    } else {
      curve(false, -1, reverse: true);
    }
    void leftSide() {
      path
        ..arcTo(l, bottomLeft, half - bottomLeft, false)
        ..arcTo(l.shift(Offset(2 * a - left.width, 0)), half, math.pi, false)
        ..close();
    }

    if (!connected) leftSide();
    path
      ..arcTo(r, math.pi + topRight, half - topRight, !connected)
      ..arcTo(r.shift(Offset(right.width - 2 * b, 0)), -half, math.pi, false)
      ..arcTo(r, half, half + bottomRight, false);
    curve(false, 1);
    if (connected) {
      curve(true, 1, reverse: true);
      leftSide();
    } else {
      curve(false, -1, reverse: true);
      path.close();
    }
    return path;
  }
}
