part of 'theme_scene.dart';

/// 手机普通页面的背景只跟随画布与安全区变化。图案一直延伸到两侧，
/// 不根据按钮位置留空，以免切换搜索或操作入口时出现缺口。
extension _Panorama on _Sky {
  void paintPanorama(Color surface, double top) {
    void panorama(void Function(double) draw) {
      final sky = Color(palette.sky);
      _wash(
        -top,
        [
          Color.lerp(sky, haze, dark ? .22 : .30)!,
          sky,
          Color.lerp(surface, sky, dark ? .50 : .46)!,
          surface,
        ],
        const [0, .39, .67, 1],
      );
      halo(width * .5, -top * .31, width * .92, 72, haze, .44, -8);
      _seed = 781230;

      // 龙舟、飞鹊等主景延伸至安全区下沿以上。横屏隐藏状态栏时，
      // 将构图原点移入工具栏，保留上半幅，渐隐仍与页面对齐。
      final horizon = math.max(top, FluxPageBar.standardHeight / 2);
      canvas.save();
      canvas.translate(0, horizon - top);
      draw(horizon);
      canvas.restore();

      // 只按高度调整对比度，使状态栏与工具栏都能读清，正文上方回到原底色。
      if (top > 0) {
        _wash(
          -top,
          [
            surface.withValues(alpha: dark ? .35 : .16),
            surface.withValues(alpha: dark ? .33 : .17),
            surface.withValues(alpha: 0),
          ],
          const [0, .46, 1],
          end: 4,
        );
      }
      _wash(
        -3,
        [
          for (final a in const [0.0, .21, .67, .89, 1.0, 1.0])
            surface.withValues(alpha: a),
        ],
        const [0, .186, .39, .55, .77, 1],
      );
    }

    switch (scene) {
      case ThemeScene.galaxy:
        panorama(_milkyWay);
      case ThemeScene.cumulus:
        panorama(_daybreak);
      case ThemeScene.spring:
        panorama(_festiveSky);
      case ThemeScene.lantern:
        panorama(_lanternStreet);
      case ThemeScene.dragonboat:
        panorama(_river);
      case ThemeScene.qixi:
        panorama(_magpies);
      case ThemeScene.midautumn:
        panorama(_harvest);
      case ThemeScene.chongyang:
        panorama(_ridges);
      case ThemeScene.laba:
        panorama(_porridge);
      case ThemeScene.winter:
        // 冬至的霜花与细雪使用独立的天光和渐隐曲线。
        _snowfall(surface, top);
    }
  }

  void _wash(
    double start,
    List<Color> colors,
    List<double> stops, {
    double end = ThemeScenePainter.height,
  }) {
    canvas.drawRect(
      Rect.fromLTRB(0, start, width, end),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, start),
          Offset(0, end),
          colors,
          stops,
        ),
    );
  }

  void _dust(
    double top,
    Color tint,
    int count, {
    double strength = .7,
    double radius = .84,
  }) {
    for (var i = 0; i < count; i++) {
      final x = width * next(),
          y = -top + next() * (top + 44),
          z = .2 + radius * math.pow(next(), 3);
      final a = (.17 + .83 * next()) * strength;
      if (z > .88) halo(x, y, 5 * z, 5 * z, tint, .33 * a);
      dot(x, y, z, tint, a);
    }
  }

  void _glint(double x, double y, double r, Color tint, double a) {
    halo(x, y, r * 4, r * 3, tint, .35 * a);
    star(x, y, r, tint, .91 * a);
    dot(x, y, r * .21, tint, a);
  }

  void _milkyWay(double top) {
    final lilac = tone(0xff9180ff, 0xffa398ff),
        blue = tone(0xff7fc8ff, 0xff85c6f5);
    final bright = tone(0xfffcfbff, 0xffffffff);
    halo(width * .14, -top * .74, 235, 80, lilac, .52, -20);
    halo(width * .81, 2, 217, 63, blue, .48, -10);
    halo(width * .50, -7, 239, 46, lilac, .61, -17);
    halo(width * .54, -12, 176, 27, blue, .37, -17);
    halo(width * .55, -14, 138, 13, light, dark ? .35 : .67, -17);
    halo(width * .45, 7, 156, 8, lilac, .6, -15);
    halo(width * .73, -34, 132, 10, bright, .28, -13);
    _dust(
      top,
      dark ? ink : bright,
      (width * .28).round(),
      radius: .83,
      strength: .92,
    );
    // 星带单独取点，避免外围星尘数量随宽度变化时影响星带。
    _seed = 235;
    for (var i = 0; i < 125; i++) {
      final p = (next() + next()) / 2;
      final x = width * p;
      final y = -9 - (x - width * .48) * .28 + (next() + next() - 1) * 27;
      dot(x, y, .12 + next() * .57, bright, .25 + .68 * next());
    }
    void streak(double x, double y, double r, double alpha) {
      final tail = Offset(x + r, y - r * .415), head = Offset(x, y);
      canvas.drawLine(
        head,
        tail,
        Paint()
          ..strokeWidth = .95
          ..shader = ui.Gradient.linear(head, tail, [
            bright.withValues(alpha: alpha),
            bright.withValues(alpha: 0),
          ]),
      );
      halo(x, y, 6, 6, bright, .46);
      dot(x, y, 1.1, bright, .98);
    }

    streak(width * .39, 3, 78, .98);

    _glint(width * .52, -23, 3.3, bright, 1);
    _glint(width * .22, 8, 1.9, bright, .85);
    _glint(width * .90, -4, 2.45, bright, 1);
    _glint(width * .30, -38, 1.75, bright, 1);
  }

  void _daybreak(double top) {
    final rim = tone(0xffc2dcff, 0xfffffefa),
        blush = tone(0xffd0bcfe, 0xffffd4bf);
    halo(width * .47, -17, 255, 69, tone(0xff3473ba, 0xff51b3ef), .59, -4);
    halo(width * .12, 0, 190, 55, blush, .42, -8);
    halo(width * .35, 16, 177, 40, rim, dark ? .28 : .81, -6);
    void cloud(double x, double y, double k, double sy, double a) {
      at(x, y, () {
        canvas.scale(k, sy);
        final p = Path()
          ..moveTo(-144, 21)
          ..cubicTo(-126, 16, -124, 17, -108, 17)
          ..quadraticBezierTo(-98, 8, -85, 10)
          ..quadraticBezierTo(-77, 2, -63, 3)
          ..cubicTo(-62, -7, -51, -10, -42, -8)
          ..cubicTo(-40, -16, -31, -21, -21, -20)
          ..cubicTo(-12, -34, 13, -34, 25, -19)
          ..cubicTo(38, -22, 58, -12, 60, 1)
          ..quadraticBezierTo(67, -2, 80, 4)
          ..quadraticBezierTo(98, 1, 103, 8)
          ..quadraticBezierTo(130, 9, 156, 21)
          ..relativeLineTo(0, 50)
          ..lineTo(-144, 71)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, .64)
            ..shader = ui.Gradient.linear(
              const Offset(0, -30),
              const Offset(0, 39),
              [
                rim.withValues(alpha: a),
                tone(0xff83abdf, 0xfff8fcff).withValues(alpha: a * .8),
                tone(0xff6d8cc7, 0xffedfbff).withValues(alpha: a * .38),
                rim.withValues(alpha: 0),
              ],
              [0, .19, .62, 1],
            ),
        );
        halo(-15, -15, 58, 10, blush, dark ? .18 : .34, -13);
        halo(23, 0, 83, 13, tone(0xff335593, 0xff92bee5), .21, 7);
        halo(12, 10, 91, 8, rim, .18, -2);
      });
    }

    cloud(3, -13, .95, .95, dark ? .38 : .76);
    cloud(width * .22, 15, .89, .68, dark ? .38 : .86);
    cloud(width * .75, 0, 1.2, 1.21, dark ? .52 : .86);
    cloud(width * .99, 18, 1.22, .88, dark ? .47 : .97);
    cloud(width * .58, 28, .74, .74, dark ? .25 : .76);
    for (final (dx, dy, r) in [
      (.36, -18.0, 48.0),
      (.51, -24.0, 79.0),
      (.49, 6.5, 126.0),
      (.23, 14.0, 159.0),
      (.8, -5.0, 110.0),
    ]) {
      halo(dx * width, dy, r, 2.6, rim, dark ? .23 : .68, -4);
    }
    _flock(width * .402, -.19 * top, tone(0xffd6ebff, 0xff5077a5), .69);
  }

  void _flock(double x, double y, Color tint, double a) {
    for (final (dx, dy, s, tilt) in [
      (0.0, 0.0, 1.0, 16.0),
      (25.0, -10.0, .8, -14.0),
      (44.0, -13.0, .51, -9.0),
      (-18.0, 5.0, .44, -19.0),
    ]) {
      at(
        x + dx,
        y + dy,
        () {
          final bird = Path()
            ..moveTo(-7, -3.3)
            ..quadraticBezierTo(-2.3, -3, .1, 0)
            ..quadraticBezierTo(2, -3.6, 7.5, -2.8)
            ..quadraticBezierTo(2, -1.4, .3, 1.5)
            ..quadraticBezierTo(-2.3, -1.1, -7, -3.3);
          canvas.drawPath(bird, Paint()..color = tint.withValues(alpha: a));
        },
        scale: s,
        angle: tilt,
      );
    }
  }
}
