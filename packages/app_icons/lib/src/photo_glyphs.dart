part of 'icon_painters.dart';

/// 图片编辑工具的独立轮廓，采用统一的 24 单位画布。
abstract final class PhotoGlyph {
  static Path _rays() {
    final path = Path();
    for (var i = 0; i < 8; i++) {
      final unit = Offset.fromDirection(math.pi * i / 4);
      final a = const Offset(12, 12) + unit * 8,
          b = const Offset(12, 12) + unit * 10.6;
      path
        ..moveTo(a.dx, a.dy)
        ..lineTo(b.dx, b.dy);
    }
    return path;
  }

  static final photoFilter = _filterGlyph();

  static IconGlyph _filterGlyph() {
    final circles = [
      _disc(12, 7.6, 5.4),
      _disc(7.6, 15.6, 5.4),
      _disc(16.4, 15.6, 5.4),
    ];
    // 填充后连同描边一起挖去两圆交集，避免小尺寸下三枚镜片粘成一块。
    return IconGlyph.figure(
      _group(circles),
      cutout: _group([
        for (var i = 0; i < circles.length; i++)
          for (var j = 0; j < i; j++)
            Path.combine(ui.PathOperation.intersect, circles[i], circles[j]),
      ]),
    );
  }

  static final crop = IconGlyph.outline(
    Path()
      ..moveTo(5, 2)
      ..lineTo(5, 16)
      ..quadraticBezierTo(5, 19, 8, 19)
      ..lineTo(22, 19)
      ..moveTo(2, 5)
      ..lineTo(16, 5)
      ..quadraticBezierTo(19, 5, 19, 8)
      ..lineTo(19, 22),
  );
  static final aspectRatio = IconGlyph.figure(
    _box(3, 3, 21, 21, 3),
    detail: Path()
      ..moveTo(3, 13)
      ..lineTo(9, 13)
      ..quadraticBezierTo(11, 13, 11, 15)
      ..lineTo(11, 21),
  );
  static final straighten = IconGlyph.outline(
    Path()
      ..moveTo(1.8, 12)
      ..lineTo(22.2, 12)
      ..moveTo(3.8, 8.7)
      ..cubicTo(6.4, 1.2, 17.6, 1.2, 20.2, 8.7)
      ..moveTo(3.8, 15.3)
      ..cubicTo(6.4, 22.8, 17.6, 22.8, 20.2, 15.3),
  );
  static final flipHorizontal = IconGlyph.symbol(
    Path()
      ..moveTo(12, 2)
      ..lineTo(12, 22)
      ..moveTo(8, 6)
      ..lineTo(2.6, 18)
      ..lineTo(8, 18)
      ..close()
      ..moveTo(16, 6)
      ..lineTo(21.4, 18)
      ..lineTo(16, 18)
      ..close(),
  );
  static final perspective = IconGlyph.figure(
    Path()
      ..moveTo(4, 6)
      ..lineTo(20, 3)
      ..lineTo(20, 21)
      ..lineTo(4, 18)
      ..close(),
    detail: Path()
      ..moveTo(4, 12)
      ..lineTo(20, 12),
  );
  static final distortion = IconGlyph.figure(
    Path()
      ..moveTo(3, 3)
      ..quadraticBezierTo(12, 7, 21, 3)
      ..quadraticBezierTo(17, 12, 21, 21)
      ..quadraticBezierTo(12, 17, 3, 21)
      ..quadraticBezierTo(7, 12, 3, 3)
      ..close(),
  );
  static final freeTransform = IconGlyph.outline(
    Path()
      ..moveTo(8, 4)
      ..lineTo(16, 4)
      ..moveTo(20, 8)
      ..lineTo(20, 16)
      ..moveTo(16, 20)
      ..lineTo(8, 20)
      ..moveTo(4, 16)
      ..lineTo(4, 8),
    solid: _group([
      for (final x in [4.0, 20.0])
        for (final y in [4.0, 20.0]) _disc(x, y, 2),
    ]),
  );
  static final exposure = IconGlyph.figure(
    _disc(12, 12, 9.3),
    detail: Path()
      ..moveTo(12, 6.3)
      ..lineTo(12, 11.3)
      ..moveTo(9.5, 8.8)
      ..lineTo(14.5, 8.8)
      ..moveTo(9.5, 16)
      ..lineTo(14.5, 16),
  );
  static final brightness = IconGlyph.figure(_disc(12, 12, 5), line: _rays());
  static final hue = IconGlyph.figure(
    _disc(12, 12, 9.4),
    detail: Path()
      ..moveTo(12, 2.6)
      ..lineTo(12, 12)
      ..lineTo(4, 17)
      ..moveTo(12, 12)
      ..lineTo(20, 17),
  );
  static final temperature = IconGlyph.figure(
    Path()
      ..moveTo(9, 13)
      ..lineTo(9, 5)
      ..cubicTo(9, 1, 15, 1, 15, 5)
      ..lineTo(15, 13)
      ..cubicTo(21, 18, 13, 25, 8.5, 20.2)
      ..quadraticBezierTo(5.3, 16.5, 9, 13)
      ..close(),
    detail: Path()
      ..moveTo(12, 9)
      ..lineTo(12, 18),
    line: Path()
      ..moveTo(18, 6)
      ..lineTo(20.5, 6)
      ..moveTo(18, 10)
      ..lineTo(20, 10),
  );
  static final fade = IconGlyph.outline(
    Path()
      ..moveTo(3, 6)
      ..lineTo(21, 6)
      ..moveTo(3, 10)
      ..lineTo(21, 10)
      ..moveTo(3, 14)
      ..lineTo(16, 14)
      ..moveTo(3, 18)
      ..lineTo(10, 18),
  );
  static final markRectangle = IconGlyph.figure(
    _box(2.8, 4.6, 21.2, 19.4, 2.4),
  );
  static final markCircle = IconGlyph.figure(_disc(12, 12, 9));
  static final markLine = IconGlyph.outline(
    Path()
      ..moveTo(4, 20)
      ..lineTo(20, 4),
  );
  static final markDash = IconGlyph.outline(
    Path()
      ..moveTo(3, 21)
      ..lineTo(7, 17)
      ..moveTo(10, 14)
      ..lineTo(14, 10)
      ..moveTo(17, 7)
      ..lineTo(21, 3),
  );
  static final markDashDot = IconGlyph.outline(
    Path()
      ..moveTo(3, 21)
      ..lineTo(8, 16)
      ..moveTo(16, 8)
      ..lineTo(21, 3),
    solid: _disc(12, 12, 1.3),
  );
  static final markHexagon = IconGlyph.figure(
    Path()
      ..moveTo(12, 2)
      ..lineTo(20.6, 7)
      ..lineTo(20.6, 17)
      ..lineTo(12, 22)
      ..lineTo(3.4, 17)
      ..lineTo(3.4, 7)
      ..close(),
  );
  static final markPolygon = IconGlyph.figure(
    Path()
      ..moveTo(3, 12)
      ..lineTo(14, 3)
      ..lineTo(21, 18)
      ..lineTo(10, 15)
      ..lineTo(5, 21)
      ..close(),
  );
  static final eraser = IconGlyph.figure(
    Path()
      ..moveTo(3.5, 13.7)
      ..lineTo(13.5, 3.7)
      ..quadraticBezierTo(14.7, 2.5, 15.9, 3.7)
      ..lineTo(20.5, 8.3)
      ..quadraticBezierTo(21.7, 9.5, 20.5, 10.7)
      ..lineTo(11, 20.2)
      ..lineTo(8.5, 20.2)
      ..lineTo(3.5, 15.9)
      ..quadraticBezierTo(2.3, 14.8, 3.5, 13.7)
      ..close(),
    detail: Path()
      ..moveTo(7.3, 10)
      ..lineTo(14.2, 17),
    line: Path()
      ..moveTo(11, 20.2)
      ..lineTo(21, 20.2),
  );
}
