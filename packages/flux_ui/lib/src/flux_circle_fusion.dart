import 'dart:math' as math;
import 'dart:ui';

/// 两圆靠近时先相互吸引，再连成一条闭合外轮廓，可直接填充和描边。
/// [smoothing] 是平滑距离，设为零时只保留两圆并集。
Path fluxCircleFusionPath({
  required Offset center,
  required double radius,
  required Offset satellite,
  required double satelliteRadius,
  required double smoothing,
}) {
  assert(radius >= 0 && satelliteRadius >= 0 && smoothing >= 0);
  final path = Path();
  final a = Rect.fromCircle(center: center, radius: radius);
  final b = Rect.fromCircle(center: satellite, radius: satelliteRadius);
  final delta = satellite - center;
  final distance = delta.distance;
  final protrusion = distance - (radius - satelliteRadius).abs();
  if (protrusion <= 0 || radius == 0 || satelliteRadius == 0) {
    if (radius > 0 || satelliteRadius > 0) {
      path.addOval(radius >= satelliteRadius ? a : b);
    }
    return path;
  }

  // 深度相交时限制平滑距离，避免扩张后的大圆完全包住小圆。
  final k = math.min(smoothing, protrusion / 2);
  final gap = distance - radius - satelliteRadius;
  if (gap >= k) {
    return path
      ..addOval(a)
      ..addOval(b);
  }
  final connected = gap * 2 <= k;
  final stop = connected ? .5 : .5 * (1 - math.sqrt(2 * gap / k - 1));
  final axis = delta / distance;

  // 平滑最小值的零等值线到两圆边缘的距离分别为 k·t² 和 k·(1−t)²。
  // 只采样扩张圆的交点，两侧未受影响的外弧保留为圆弧。
  double along(double u, double v) =>
      (distance * distance + u * u - v * v) / (2 * distance);

  void lobe(Rect circle, double r, double other, Offset dir, bool first) {
    final normal = Offset(-dir.dy, dir.dx);
    final angle = math.acos((along(r, other + k) / r).clamp(-1.0, 1.0));
    final steps = k == 0 ? 0 : 16;
    for (var i = -steps; i <= steps; i++) {
      final start = i == -steps && (first || !connected);
      if (i == 0) {
        path.arcTo(circle, dir.direction + angle, 2 * (math.pi - angle), start);
        continue;
      }
      // 在两段相接的细颈处加密采样。
      final f = 1 - i.abs() / steps;
      final t = stop * (1 - f * f);
      final u = r + k * t * t;
      final v = other + k * (1 - t) * (1 - t);
      final x = along(u, v);
      final y = math.sqrt(math.max(0.0, u * u - x * x));
      final point = circle.center + dir * x + normal * (i < 0 ? y : -y);
      if (start) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    if (!connected) path.close();
  }

  lobe(a, radius, satelliteRadius, axis, true);
  lobe(b, satelliteRadius, radius, -axis, false);
  if (connected) path.close();
  return path;
}

/// 保持主体的既有轮廓。主体应当从 [center] 到边界沿任意射线只相交一次。
/// 仅在来向的轮廓内侧取一个小圆作为连接点，连接完成后统一描边。
Path fluxShapeFusionPath({
  required Path shape,
  required Offset center,
  required Offset satellite,
  required double satelliteRadius,
  required double smoothing,
}) {
  assert(satelliteRadius >= 0 && smoothing >= 0);
  if (satelliteRadius <= 0) return shape;
  final bounds = shape.getBounds();
  final disk = Rect.fromCircle(center: satellite, radius: satelliteRadius);
  if (!bounds.inflate(smoothing).overlaps(disk)) {
    return Path.from(shape)..addOval(disk);
  }

  final delta = satellite - center;
  final distance = delta.distance;
  if (distance == 0 || smoothing == 0 || shape.contains(satellite)) {
    return Path.combine(PathOperation.union, shape, Path()..addOval(disk));
  }

  // 在头像和主体中心之间二分到亚像素精度，覆盖花瓣、凹口和切换中的轮廓。
  final direction = delta / distance;
  double inside = 0, outside = distance;
  for (var i = 0; i < 9; i++) {
    final mid = (inside + outside) * .5;
    if (shape.contains(center + direction * mid)) {
      inside = mid;
    } else {
      outside = mid;
    }
  }
  final anchor = math.min(inside * .35, satelliteRadius * .65);
  final lobe = fluxCircleFusionPath(
    center: center + direction * (inside - anchor * 1.22),
    radius: anchor,
    satellite: satellite,
    satelliteRadius: satelliteRadius,
    smoothing: smoothing,
  );
  return Path.combine(PathOperation.union, shape, lobe);
}
