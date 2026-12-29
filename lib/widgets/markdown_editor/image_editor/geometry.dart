import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Alignment;

/// 按当前方向表达裁框。笔迹、文字始终锚定原图坐标，撤销和旋转无需拷贝像素。
@immutable
final class PhotoFrame {
  factory PhotoFrame(Size sourceSize) =>
      PhotoFrame._(sourceSize, 0, false, 0, Offset.zero & sourceSize);

  const PhotoFrame._(
    this.sourceSize,
    this.turns,
    this.flipped,
    this.tilt,
    this.crop,
  );

  final Size sourceSize;
  final int turns;
  final bool flipped;
  final double tilt;
  final Rect crop;
  Size get size => turns.isOdd ? sourceSize.flipped : sourceSize;
  Rect get bounds => Offset.zero & size;
  double get direction => flipped ? -1 : 1;
  double get angle => turns * math.pi / 2 + direction * tilt;

  // 校正倾斜时向外补足原图，使裁框四角不出现透明缝隙。
  double get scale {
    if (tilt == 0) return 1;
    return math.cos(tilt) +
        math.sin(tilt).abs() * size.longestSide / size.shortestSide;
  }

  PhotoFrame rotateLeft() => PhotoFrame._(
    sourceSize,
    (turns - (flipped ? -1 : 1)) % 4,
    flipped,
    tilt,
    Rect.fromLTRB(
      crop.top,
      size.width - crop.right,
      crop.bottom,
      size.width - crop.left,
    ),
  );

  PhotoFrame flip() => PhotoFrame._(
    sourceSize,
    turns,
    !flipped,
    -tilt,
    Rect.fromLTRB(
      size.width - crop.right,
      crop.top,
      size.width - crop.left,
      crop.bottom,
    ),
  );

  PhotoFrame straighten(double value) => PhotoFrame._(
    sourceSize,
    turns,
    flipped,
    value.clamp(-math.pi / 4, math.pi / 4),
    crop,
  );

  PhotoFrame withCrop(Rect value) {
    final next = value.intersect(bounds);
    if (next.isEmpty || next == crop) return this;
    return PhotoFrame._(sourceSize, turns, flipped, tilt, next);
  }

  PhotoFrame fitRatio(double? ratio) {
    if (ratio == null || ratio <= 0) return this;
    final w = math.min(size.width, size.height * ratio);
    return withCrop(
      _inside(
        Rect.fromCenter(center: crop.center, width: w, height: w / ratio),
      ),
    );
  }

  Rect _inside(Rect value) => Rect.fromLTWH(
    value.left.clamp(0.0, math.max(0.0, size.width - value.width)),
    value.top.clamp(0.0, math.max(0.0, size.height - value.height)),
    value.width,
    value.height,
  );

  /// [edge] 为中心时平移裁框。边角拖拽始终保留对侧锚点。
  PhotoFrame resize(
    Alignment edge,
    Offset delta, {
    required double minExtent,
    double? ratio,
  }) {
    if (edge == Alignment.center) return withCrop(_inside(crop.shift(delta)));
    final anchor = (-edge).withinRect(crop);
    final target = edge.withinRect(crop) + delta;
    final maxW = edge.x == 0
        ? 2.0 * math.min(anchor.dx, size.width - anchor.dx)
        : edge.x > 0
        ? size.width - anchor.dx
        : anchor.dx;
    final maxH = edge.y == 0
        ? 2.0 * math.min(anchor.dy, size.height - anchor.dy)
        : edge.y > 0
        ? size.height - anchor.dy
        : anchor.dy;
    double w = edge.x == 0
        ? crop.width
        : ((target.dx - anchor.dx) * edge.x).clamp(
            math.min(minExtent, maxW),
            maxW,
          );
    double h = edge.y == 0
        ? crop.height
        : ((target.dy - anchor.dy) * edge.y).clamp(
            math.min(minExtent, maxH),
            maxH,
          );
    if (ratio != null && ratio > 0) {
      final limit = math.min(maxW, maxH * ratio);
      final useWidth =
          edge.y == 0 ||
          (edge.x != 0 &&
              (w - crop.width).abs() >= (h - crop.height).abs() * ratio);
      w = (useWidth ? w : h * ratio).clamp(
        math.min(limit, minExtent * math.max(1.0, ratio)),
        limit,
      );
      h = w / ratio;
    }
    return withCrop(
      Rect.fromCenter(
        center: anchor + Offset(edge.x * w / 2, edge.y * h / 2),
        width: w,
        height: h,
      ),
    );
  }

  void apply(Canvas canvas) {
    final s = scale;
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(direction * s, s);
    canvas.rotate(angle);
    canvas.translate(-sourceSize.width / 2, -sourceSize.height / 2);
  }

  Offset toFrame(Offset source) {
    final p = rotatePoint(source - sourceSize.center(Offset.zero), angle);
    return size.center(Offset.zero) + Offset(p.dx * direction, p.dy) * scale;
  }

  Offset toSource(Offset frame) {
    final p = (frame - size.center(Offset.zero)) / scale;
    return sourceSize.center(Offset.zero) +
        rotatePoint(Offset(p.dx * direction, p.dy), -angle);
  }

  @override
  bool operator ==(Object other) =>
      other is PhotoFrame &&
      sourceSize == other.sourceSize &&
      turns == other.turns &&
      flipped == other.flipped &&
      tilt == other.tilt &&
      crop == other.crop;

  @override
  int get hashCode => Object.hash(sourceSize, turns, flipped, tilt, crop);
}

Offset rotatePoint(Offset point, double angle) {
  if (angle == 0) return point;
  final c = math.cos(angle), s = math.sin(angle);
  return Offset(c * point.dx - s * point.dy, s * point.dx + c * point.dy);
}

/// 当前裁框映射到可用画布。缩放只影响预览，输出始终取实际裁框。
@immutable
class PhotoViewport {
  PhotoViewport({
    required this.bounds,
    required this.box,
    this.zoom = 1,
    this.pan = Offset.zero,
  });
  final Rect bounds;
  final Size box;
  final double zoom;
  final Offset pan;
  late final double fit = math.min(
    box.width / bounds.width,
    box.height / bounds.height,
  );
  late final double scale = fit * zoom;
  late final Offset center = box.center(Offset.zero) + pan;
  Offset local(Offset p) => center + (p - bounds.center) * scale;
  Offset frame(Offset p) => bounds.center + (p - center) / scale;
  Rect project(Rect rect) =>
      Rect.fromPoints(local(rect.topLeft), local(rect.bottomRight));

  PhotoViewport zoomAt(
    Offset origin,
    double factor, {
    Offset delta = Offset.zero,
  }) {
    final next = (zoom * factor).clamp(1.0, 12.0);
    final offset =
        origin +
        delta -
        box.center(Offset.zero) -
        (origin - center) * (next / zoom);
    final limit = Offset(
      math.max(0, (bounds.width * fit * next - box.width) / 2),
      math.max(0, (bounds.height * fit * next - box.height) / 2),
    );
    return PhotoViewport(
      bounds: bounds,
      box: box,
      zoom: next,
      pan: Offset(
        offset.dx.clamp(-limit.dx, limit.dx),
        offset.dy.clamp(-limit.dy, limit.dy),
      ),
    );
  }

  void apply(Canvas canvas) {
    canvas.translate(center.dx, center.dy);
    canvas.scale(scale);
    canvas.translate(-bounds.center.dx, -bounds.center.dy);
  }
}
