import 'package:flutter/widgets.dart';

import 'flux_theme.dart';

part 'flux_shape_geometry.g.dart';

/// 适合独立徽记和装饰的固定轮廓。控件的主题圆角仍由 FluxShapes 管理。
enum FluxShape {
  circle(_circle),
  square(_square),
  slanted(_slanted),
  arch(_arch),
  semiCircle(_semiCircle),
  oval(_oval),
  pill(_pill),
  triangle(_triangle),
  arrow(_arrow),
  fan(_fan),
  diamond(_diamond),
  clamShell(_clamShell),
  pentagon(_pentagon),
  gem(_gem),
  sunny(_sunny),
  verySunny(_verySunny),
  cookie4Sided(_cookie4Sided),
  cookie6Sided(_cookie6Sided),
  cookie7Sided(_cookie7Sided),
  cookie9Sided(_cookie9Sided),
  cookie12Sided(_cookie12Sided),
  clover4Leaf(_clover4Leaf),
  clover8Leaf(_clover8Leaf),
  burst(_burst),
  softBurst(_softBurst),
  boom(_boom),
  softBoom(_softBoom),
  flower(_flower),
  puffy(_puffy),
  puffyDiamond(_puffyDiamond),
  ghostish(_ghostish),
  pixelCircle(_pixelCircle),
  pixelTriangle(_pixelTriangle),
  bun(_bun),
  heart(_heart);

  const FluxShape(this._contour);
  final _Contour _contour;

  static final _paths = <FluxShape, Path>{};

  Path _unitPath(double progress) {
    if (progress <= 0) return circle._unitPath(1);
    if (progress >= 1 || this == circle) {
      return _paths.putIfAbsent(this, () => _contour.build(1));
    }
    return _contour.build(progress);
  }

  /// 在 [rect] 的居中正方形内等比绘制。返回独立路径，供裁切或描边。
  /// [progress] 为 0 时是圆形，为 1 时是目标轮廓。
  Path path(Rect rect, {double progress = 1}) {
    assert(progress.isFinite);
    if (rect.isEmpty) return Path();
    final side = rect.shortestSide;
    final offset = rect.center - Offset(side / 2, side / 2);
    final transform = Matrix4.diagonal3Values(side, side, 1)
      ..setTranslationRaw(offset.dx, offset.dy, 0);
    return _unitPath(progress).transform(transform.storage);
  }
}

class _Contour {
  const _Contour(this.start, this.end);
  final List<int> start;
  final List<int> end;

  Path build(double t) {
    double at(int i) => (start[i] + (end[i] - start[i]) * t) / _units;
    final path = Path()..moveTo(at(0), at(1));
    for (var i = 2; i < end.length; i += 6) {
      path.cubicTo(
        at(i),
        at(i + 1),
        at(i + 2),
        at(i + 3),
        at(i + 4),
        at(i + 5),
      );
    }
    return path..close();
  }
}

/// 在居中的 [child] 背后绘制形状。只改变背景轮廓，不裁切或缩放子项。
/// [progress] 由调用方的动画或交互驱动，不自带计时器和进度语义。
class FluxShapeView extends StatelessWidget {
  const FluxShapeView({
    super.key,
    required this.shape,
    required this.size,
    this.progress = 1,
    this.color,
    this.child,
  }) : assert(size >= 0 && size < double.infinity),
       assert(progress >= 0 && progress <= 1);

  final FluxShape shape;
  final double size;
  final double progress;
  final Color? color;
  final Widget? child;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(
      painter: _ShapePainter(
        shape,
        progress,
        color ?? FluxTheme.of(context).colors.accent,
      ),
      child: child == null ? null : Center(child: child),
    ),
  );
}

class _ShapePainter extends CustomPainter {
  const _ShapePainter(this.shape, this.progress, this.color);
  final FluxShape shape;
  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final side = size.shortestSide;
    canvas
      ..save()
      ..translate((size.width - side) / 2, (size.height - side) / 2)
      ..scale(side)
      ..drawPath(shape._unitPath(progress), Paint()..color = color)
      ..restore();
  }

  @override
  bool shouldRepaint(_ShapePainter oldDelegate) =>
      shape != oldDelegate.shape ||
      progress != oldDelegate.progress ||
      color != oldDelegate.color;
}
