import 'dart:ui';

import 'package:flutter/foundation.dart';

/// 按顺时针排列的取样区域。归一化坐标不依赖屏幕缩放或导出分辨率。
@immutable
final class PhotoQuad {
  const PhotoQuad([
    this.a = Offset.zero,
    this.b = const Offset(1, 0),
    this.c = const Offset(1, 1),
    this.d = const Offset(0, 1),
  ]);
  final Offset a, b, c, d;

  List<Offset> get corners => [a, b, c, d];
  List<Offset> get handles => [
    a,
    (a + b) / 2,
    b,
    (b + c) / 2,
    c,
    (c + d) / 2,
    d,
    (d + a) / 2,
  ];

  PhotoQuad move(int index, Offset delta) {
    final points = corners;
    final first = index ~/ 2;
    final last = (first + index % 2) % 4;
    // 边中点平移整条边。四边形保持凸且不退化，避免投影穿过无穷远。
    var dx = delta.dx, dy = delta.dy;
    for (final i in {first, last}) {
      final p = points[i];
      dx = dx.clamp(-p.dx, 1 - p.dx);
      dy = dy.clamp(-p.dy, 1 - p.dy);
    }
    for (final i in {first, last}) {
      points[i] += Offset(dx, dy);
    }
    for (var i = 0; i < 4; i++) {
      final p = points[(i + 1) % 4] - points[i];
      final q = points[(i + 2) % 4] - points[(i + 1) % 4];
      if (p.dx * q.dy - p.dy * q.dx < .015) return this;
    }
    return PhotoQuad(points[0], points[1], points[2], points[3]);
  }

  PhotoQuad rotateLeft() {
    Offset turn(Offset p) => Offset(p.dy, 1 - p.dx);
    return PhotoQuad(turn(b), turn(c), turn(d), turn(a));
  }

  PhotoQuad flip() {
    Offset mirror(Offset p) => Offset(1 - p.dx, p.dy);
    return PhotoQuad(mirror(b), mirror(a), mirror(d), mirror(c));
  }

  /// 矩形到四边形的逆向采样投影，直线校正后仍为直线。
  Offset Function(double, double) projection() {
    final u = b - c, v = d - c, w = a - b + c - d;
    final det = u.dx * v.dy - v.dx * u.dy;
    final g = (w.dx * v.dy - v.dx * w.dy) / det;
    final h = (u.dx * w.dy - w.dx * u.dy) / det;
    final x = b * (1 + g) - a, y = d * (1 + h) - a;
    return (s, t) => (a + x * s + y * t) / (1 + g * s + h * t);
  }

  @override
  bool operator ==(Object other) =>
      other is PhotoQuad &&
      a == other.a &&
      b == other.b &&
      c == other.c &&
      d == other.d;

  @override
  int get hashCode => Object.hash(a, b, c, d);
}

/// 矫正发生在当前图片的坐标系，镜像和旋转时一并变换轴和控制点。
@immutable
final class PhotoCorrection {
  const PhotoCorrection({
    this.horizontal = 0,
    this.vertical = 0,
    this.distortion = 0,
    this.quad = const PhotoQuad(),
  });

  final double horizontal, vertical, distortion;
  final PhotoQuad quad;

  PhotoCorrection copyWith({
    double? horizontal,
    double? vertical,
    double? distortion,
    PhotoQuad? quad,
  }) => PhotoCorrection(
    horizontal: horizontal ?? this.horizontal,
    vertical: vertical ?? this.vertical,
    distortion: distortion ?? this.distortion,
    quad: quad ?? this.quad,
  );

  PhotoCorrection rotateLeft() => copyWith(
    horizontal: vertical,
    vertical: -horizontal,
    quad: quad.rotateLeft(),
  );

  PhotoCorrection flip() =>
      copyWith(horizontal: -horizontal, quad: quad.flip());

  /// 逆向取样避免放大产生空洞。透视分母的最小值为 1，边缘不会采到图外。
  Offset Function(double, double) sampler() {
    final project = quad == const PhotoQuad() ? null : quad.projection();
    final hx = horizontal * .32, vy = vertical * .32;
    final base = 1 + hx.abs() + vy.abs();
    final k = distortion * (distortion < 0 ? .85 : .46);
    return (s, t) {
      final p = project?.call(s, t) ?? Offset(s, t);
      final u = p.dx * 2 - 1, v = p.dy * 2 - 1;
      final perspective = base + hx * u + vy * v;
      final x = u / perspective, y = v / perspective;
      final radial =
          (1 + k * (1 - (x * x + y * y) / 2)) / (1 + (k > 0 ? k / 2 : 0));
      return Offset(.5 + .5 * x * radial, .5 + .5 * y * radial);
    };
  }

  @override
  bool operator ==(Object other) =>
      other is PhotoCorrection &&
      horizontal == other.horizontal &&
      vertical == other.vertical &&
      distortion == other.distortion &&
      quad == other.quad;

  @override
  int get hashCode => Object.hash(horizontal, vertical, distortion, quad);
}
