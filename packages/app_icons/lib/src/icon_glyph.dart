part of 'icon_painters.dart';

// 在 24 × 24 画布上只构造一次路径，选中态沿用相同的轮廓和视觉中心。
Path _disc(double x, double y, double radius) =>
    Path()..addOval(Rect.fromCircle(center: Offset(x, y), radius: radius));
Path _box(double l, double t, double r, double b, double radius) =>
    Path()..addRRect(RRect.fromLTRBXY(l, t, r, b, radius, radius));
Path _group(List<Path> paths) {
  final p = Path();
  for (final part in paths) {
    p.addPath(part, Offset.zero);
  }
  return p;
}

Path _diamond(double x, double y, double w, double h, double bend) => Path()
  ..moveTo(x - bend, y - h + bend * h / w)
  ..quadraticBezierTo(x, y - h, x + bend, y - h + bend * h / w)
  ..lineTo(x + w - bend, y - bend * h / w)
  ..quadraticBezierTo(x + w, y, x + w - bend, y + bend * h / w)
  ..lineTo(x + bend, y + h - bend * h / w)
  ..quadraticBezierTo(x, y + h, x - bend, y + h - bend * h / w)
  ..lineTo(x - w + bend, y + bend * h / w)
  ..quadraticBezierTo(x - w, y, x - w + bend, y - bend * h / w)
  ..close();

// clip 限定主体的可见区域。标记在裁剪之外绘制，间隙透出真实背景。
typedef _GlyphMark = ({Path clip, Path path, double? width});

/// 单色图标共用的轮廓、线条、内纹与镂空。业务按语义从 AppIcons 取用。
final class IconGlyph {
  IconGlyph._(
    this._shape, {
    double stroke = 1.62,
    Path? line,
    double? lineWeight,
    double? selectedLineWeight,
    Path? detail,
    double inside = 1.5,
    Path? reveal,
    Path? solid,
    _GlyphMark? mark,
  }) : _stroke = stroke,
       _line = line,
       _lineWeight = lineWeight ?? stroke,
       _selectedLineWeight = selectedLineWeight ?? (lineWeight ?? stroke) + .14,
       _detail = detail,
       _inside = inside,
       _reveal = reveal,
       _solid = solid,
       _mark = mark;

  /// 静态图标的路径只描边，圆点等实心细节单独填充。
  IconGlyph.outline(Path line, {double width = 1.68, Path? solid})
    : this._(
        null,
        line: line,
        lineWeight: width,
        selectedLineWeight: width,
        solid: solid,
      );

  static const _markGap = 1.1;
  static const _slashWidth = 1.5;
  // 沿对角线法线量取间隙，换算为画布边缘的截距。
  static const _cut = (_slashWidth / 2 + _markGap) * math.sqrt2;
  static final _slashSides = Path()
    ..moveTo(_cut, 0)
    ..lineTo(24, 0)
    ..lineTo(24, 24 - _cut)
    ..close()
    ..moveTo(0, _cut)
    ..lineTo(0, 24)
    ..lineTo(24 - _cut, 24)
    ..close();

  IconGlyph slashed({required double inset}) => _marked((
    clip: _slashSides,
    path: Path()
      ..moveTo(inset, inset)
      ..lineTo(24 - inset, 24 - inset),
    width: _slashWidth,
  ));

  IconGlyph withDot(Offset center, {required double radius}) => withBadge(
    _disc(center.dx, center.dy, radius),
    cutout: _disc(center.dx, center.dy, radius + _markGap),
  );

  // 只裁掉角标周围的主体，角标自身的孔洞和外侧间隙都透出底色。
  IconGlyph withBadge(Path badge, {required Path cutout, double? width}) =>
      _marked((
        clip: Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(const Rect.fromLTWH(0, 0, 24, 24))
          ..addPath(cutout, Offset.zero),
        path: badge,
        width: width,
      ));

  IconGlyph _marked(_GlyphMark mark) => IconGlyph._(
    _shape,
    stroke: _stroke,
    line: _line,
    lineWeight: _lineWeight,
    selectedLineWeight: _selectedLineWeight,
    detail: _detail,
    inside: _inside,
    reveal: _reveal,
    solid: _solid,
    mark: mark,
  );

  final Path? _shape, _line, _detail, _reveal, _solid;
  final _GlyphMark? _mark;
  final double _stroke, _lineWeight, _selectedLineWeight, _inside;

  CustomPainter painter({
    required Color color,
    required double fill,
    required double strokeWidth,
  }) => _GlyphPainter(this, color, fill, strokeWidth);
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph, this.color, this.fill, this.strokeWidth);

  final IconGlyph glyph;
  final Color color;
  final double fill;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 24;
    final weight = strokeWidth / 2;
    final t = fill.clamp(0.0, 1.0);
    // 话题统计常用半透明单路径，直接传透明度即可，无需为每个图标建层。
    final singleStroke =
        t == 0 &&
        glyph._detail == null &&
        glyph._solid == null &&
        ((glyph._shape == null) != (glyph._line == null));
    final ink = singleStroke ? color : color.withValues(alpha: 1);
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    void draw(
      Path path, {
      double? width,
      double opacity = 1,
      BlendMode blend = BlendMode.srcOver,
    }) {
      paint
        ..color = ink.withValues(alpha: opacity * ink.a)
        ..style = width == null ? PaintingStyle.fill : PaintingStyle.stroke
        ..strokeWidth = (width ?? 0) * weight
        ..blendMode = blend;
      canvas.drawPath(path, paint);
    }

    canvas.save();
    canvas.translate(
      (size.width - 24 * scale) / 2,
      (size.height - 24 * scale) / 2,
    );
    canvas.scale(scale);
    // 合并透明度或挖空时只隔离当前图标，避免擦掉底下的选中指示器。
    final isolate =
        (color.a < 1 && !singleStroke) ||
        (t > 0 && (glyph._detail != null || glyph._reveal != null));
    if (isolate) {
      canvas.saveLayer(
        const Rect.fromLTWH(0, 0, 24, 24),
        Paint()..color = color,
      );
    }
    final mark = glyph._mark;
    if (mark != null) {
      canvas.save();
      canvas.clipPath(mark.clip);
    }
    if (glyph._shape case final path?) {
      draw(path, width: glyph._stroke);
      if (t > 0) draw(path, opacity: t);
    }
    if (glyph._line case final path?) {
      draw(
        path,
        width:
            glyph._lineWeight +
            (glyph._selectedLineWeight - glyph._lineWeight) * t,
      );
    }
    if (glyph._solid case final path?) draw(path);
    if (glyph._detail case final path?) {
      // 内纹从实线过渡到透明，始终透出真实背景。
      draw(
        path,
        width: glyph._inside,
        opacity: 1 - t,
        blend: t == 0 ? BlendMode.srcOver : BlendMode.src,
      );
    }
    if (t > 0 && glyph._reveal != null) {
      canvas.save();
      canvas.clipPath(glyph._shape!);
      draw(
        glyph._reveal!,
        width: glyph._inside,
        opacity: t,
        blend: BlendMode.dstOut,
      );
      canvas.restore();
    }
    if (mark != null) {
      canvas.restore();
      draw(mark.path, width: mark.width);
    }
    if (isolate) canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlyphPainter oldDelegate) =>
      glyph != oldDelegate.glyph ||
      color != oldDelegate.color ||
      fill != oldDelegate.fill ||
      strokeWidth != oldDelegate.strokeWidth;
}
