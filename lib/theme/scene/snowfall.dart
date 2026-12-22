part of 'theme_scene.dart';

/// 冬至话题页的雪景以整页为坐标系。状态栏下沿为纵向原点，
/// 与首页共用主题表面色，单独绘制延伸到屏幕边缘的霜花。
extension _Snowfall on _Sky {
  void _snowfall(Color surface, double top) {
    _wash(
      -top,
      [
        tone(0xff172e49, 0xffb0cee8),
        tone(0xff1d3855, 0xffc7dff1),
        tone(0xff14283e, 0xffdeebf7),
        surface,
      ],
      [0, .36, .68, 1],
    );
    _mist(
      width * .26,
      -top * .42,
      175,
      78,
      tone(0xff356188, 0xff83afd9),
      .54,
      -.24,
    );
    _mist(
      width * .8,
      -top * .72,
      184,
      64,
      tone(0xff204169, 0xff91bce5),
      .64,
      -.21,
    );
    _mist(
      width * .38,
      15,
      180,
      56,
      tone(0xff72a3c3, 0xfffff9ef),
      dark ? .22 : .48,
      -.19,
    );
    _mist(
      width * .56,
      3,
      180,
      13,
      tone(0xffc6dff5, 0xfffffcf6),
      dark ? .06 : .33,
      -.19,
    );
    _mist(
      width * .90,
      -top * .53,
      138,
      19,
      tone(0xffa7cfe6, 0xfffffbfa),
      dark ? .05 : .29,
      -.16,
    );
    _mist(width * .9, 38, 115, 37, tone(0xff143754, 0xffa0c8e3), .48, -.14);

    final frost = tone(0xffd7eaff, 0xfffffeff);
    _snowDust(top, frost);
    _crystal(3, -top * .63, 31, .21, frost, dark ? .28 : .60);
    _crystal(width * .71, -top - 1, 26, .59, frost, dark ? .24 : .49);
    _crystal(width * .42, -top * .19, 8.1, .41, frost, dark ? .56 : .90);
    _crystal(width * .235, 12, 4.2, .1, frost, dark ? .47 : .91);
    _crystal(width - 8, 1.5, 12, -.20, frost, dark ? .38 : .73);
    _crystal(width * .815, 8.8, 3.35, .25, frost, dark ? .40 : .83);
    _crystal(-6, 46, 25, .3, frost, dark ? .25 : .61);

    // 整幅画按高度淡出，操作区不挖空。
    _wash(
      5,
      [
        for (final alpha in [0.0, .22, .74, 1.0])
          surface.withValues(alpha: alpha),
      ],
      [0, .37, .65, 1],
    );
  }

  void _mist(
    double x,
    double y,
    double rx,
    double ry,
    Color color,
    double alpha, [
    double tilt = 0,
  ]) {
    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(tilt);
    canvas.scale(rx, ry);
    canvas.drawCircle(
      Offset.zero,
      1,
      Paint()
        ..shader = ui.Gradient.radial(
          Offset.zero,
          1,
          [
            for (final a in [1.0, .65, .13, 0.0])
              color.withValues(alpha: alpha * a),
          ],
          const [0, .32, .73, 1],
        ),
    );
    canvas.restore();
  }

  void _snowDust(double top, Color frost) {
    _seed = 293481;
    final strength = dark ? .87 : 1.35;
    final count = (width * .265).round();
    for (var i = 0; i < count; i++) {
      final x = width * next(), y = -top + (top + 50) * next();
      final depth = next();
      final light = .4 + .6 * math.sin((y + top) * .052 + .018 * x).abs();
      final r = .24 + math.pow(depth, 4).toDouble() * 1.06;
      final alpha = (.33 + .6 * next()) * light * strength;
      if (depth > .9) _mist(x, y, 4.5 * r, 4.5 * r, frost, alpha * .36);
      dot(x, y, r, frost, alpha.clamp(0, 1));
    }
    for (var i = 0; i < 14; i++) {
      final x = width * next(), y = -top + (top + 43) * next();
      final r = 1.2 + next() * 3.6;
      _mist(x, y, 2 * r, 2 * r, frost, (.13 + .25 * next()) * strength);
    }
  }

  void _crystal(
    double x,
    double y,
    double r,
    double rotation,
    Color color,
    double alpha,
  ) {
    final brush = Paint()
      ..color = color.withValues(alpha: alpha)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = (.033 * r).clamp(.55, 1.5);
    final branch = Path()
      ..moveTo(0, -r * .07)
      ..lineTo(0, -r)
      ..moveTo(0, -r * .14)
      ..lineTo(.195 * r, -.34 * r)
      ..lineTo(.05 * r, -.31 * r);
    for (final sign in [-1, 1]) {
      void twig(double height, double length) {
        final y = -r * height;
        branch
          ..moveTo(0, y)
          ..lineTo(sign * length * r, y - length * r * .86);
      }

      twig(.40, .275);
      twig(.60, .215);
      twig(.79, .118);
      if (r > 13) {
        branch
          ..moveTo(.155 * sign * r, -.535 * r)
          ..lineTo(.16 * sign * r, -.64 * r)
          ..moveTo(.124 * sign * r, -.705 * r)
          ..lineTo(.238 * sign * r, -.709 * r);
        twig(.46, .119);
        twig(.82, .049);
      }
    }
    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(rotation);
    for (var i = 0; i < 6; i++) {
      canvas.drawPath(branch, brush);
      canvas.rotate(math.pi / 3);
    }
    canvas.restore();
  }
}
