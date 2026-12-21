part of 'theme_scene.dart';

/// 所有坐标使用逻辑像素，以安全区下缘为 y = 0。主景只出现一次，
/// 窗口变宽时只在远处增加光斑和星点，不拉伸或平铺图案。
class _Sky {
  _Sky(this.canvas, this.width, this.dark, this.scene, this.split, this.leading)
    : palette = dark ? scene._dark : scene._light;

  final Canvas canvas;
  final double width;
  final bool dark;
  final ThemeScene scene;
  final double? split;
  final double leading;
  final _Palette palette;

  late final Color haze = Color(palette.haze);
  late final Color light = Color(palette.light);
  late final Color ink = Color(palette.ink);
  late final Color glow = tone(0xfffff7c8, 0xfffffefb);
  Color tone(int night, int day) => Color(dark ? night : day);

  // 首页左侧有导航轨，主景落在标题与操作按钮之间。居中标题的页面向右让开。
  double get anchor {
    final end = split;
    if (end == null) {
      final available = math.min(
        width * .69,
        math.max(width * .58, width - 118),
      );
      return math.min(available, 267 + math.max(0, width - 1144) * .08);
    }
    if (leading == 0) return end * .77;
    final pane = end - leading;
    return leading + math.min(pane * .68, 195 + (pane - 322) * .33);
  }

  double get span => width - (split ?? anchor);
  bool get wide => span > 355;
  double get far => width - 174;

  // 固定同一列的点位。窗口缩放、遮挡层重绘时，已有的星点不会跳动。
  int _seed = 7657801;
  double next() {
    _seed = (_seed * 1664525 + 1013904223) & 0xffffffff;
    return _seed / 4294967296;
  }

  bool _occupied(double x, double y) {
    if (y <= 12) return false;
    final end = split;
    if (x < 54 || x > width - 118) return true;
    if (end == null || leading > 0) {
      if (x > leading && x < leading + 130) return true;
    } else if ((x - end / 2).abs() < 64 || (x - (end + width) / 2).abs() < 52) {
      return true;
    }
    return end != null && (x - end).abs() < 48;
  }

  void paint(Color surface, double top) {
    final festival = scene.isFestival;
    final sky = Color(palette.sky);
    const h = ThemeScenePainter.height;
    final area = Rect.fromLTRB(0, -top, width, h);
    canvas.drawRect(
      area,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, -top),
          const Offset(0, h),
          [
            sky.withValues(alpha: festival ? .78 : 1),
            sky.withValues(alpha: festival ? .55 : .65),
            surface.withValues(alpha: 0),
          ],
          [0, festival ? .3 : .38, 1],
        ),
    );
    if (festival) {
      _festival();
    } else if (scene == ThemeScene.galaxy) {
      _galaxy();
    } else {
      _clouds();
    }
    // 直接渐隐回主题表面，避免对整页使用离屏图层。
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width, h),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          const Offset(0, h),
          [
            for (final a in [0.0, .18, .63, .95, 1.0])
              surface.withValues(alpha: a),
          ],
          festival
              ? const [.31, .53, .69, .87, 1]
              : const [.29, .48, .65, .82, 1],
        ),
    );
  }

  void at(
    double x,
    double y,
    VoidCallback draw, {
    double scale = 1,
    double angle = 0,
  }) {
    canvas.save();
    canvas.translate(x, y);
    if (angle != 0) canvas.rotate(angle * math.pi / 180);
    if (scale != 1) canvas.scale(scale);
    draw();
    canvas.restore();
  }

  void halo(
    double x,
    double y,
    double rx,
    double ry,
    Color color,
    double alpha, [
    double angle = 0,
  ]) {
    at(x, y, () {
      canvas.scale(rx, ry);
      canvas.drawCircle(
        Offset.zero,
        1,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset.zero,
            1,
            [
              for (final a in [1.0, .74, .30, .06, 0.0])
                color.withValues(alpha: alpha * a),
            ],
            const [0, .22, .5, .78, 1],
          ),
      );
    }, angle: angle);
  }

  void dot(double x, double y, double radius, Color color, double opacity) =>
      canvas.drawCircle(
        Offset(x, y),
        radius,
        Paint()..color = color.withValues(alpha: opacity),
      );

  void star(double x, double y, double r, Color color, double alpha) {
    final ray = Path()
      ..moveTo(0, -r)
      ..quadraticBezierTo(.09 * r, -.1 * r, .84 * r, 0)
      ..quadraticBezierTo(.09 * r, .08 * r, 0, r)
      ..quadraticBezierTo(-.07 * r, .1 * r, -.84 * r, 0)
      ..quadraticBezierTo(-.07 * r, -.09 * r, 0, -r);
    canvas.drawPath(
      ray.shift(Offset(x, y)),
      Paint()..color = color.withValues(alpha: alpha),
    );
  }

  void _galaxy() {
    final violet = tone(0xff55529b, 0xffd6c4ff);
    final lilac = tone(0xffcfbfff, 0xff8677d2);
    final blue = tone(0xffcfdcff, 0xff5767c3);
    final x = anchor - 32;
    halo(x - 90, -3, 320, 126, haze, .78, -10);
    halo(x + 44, -3, 209, 107, violet, .63, -11);
    halo(x + 23, 7, 122, 54, light, dark ? .32 : .81, -21);
    if (dark) halo(x + 33, 5, 55, 28, ink, .106, -27);
    halo(x - 42, 25, 156, 31, lilac, dark ? .062 : .09, -16);

    final glints = [(anchor, 13.0, 3.4), (60.0, 12.0, 1.9)];
    final count = wide ? math.max(1, (span / 870).round()) : 0;
    for (var i = 0; i < count; i++) {
      final knot = width - span + span * (i + (i.isEven ? .45 : .61)) / count;
      final opacity = i.isEven ? .58 : .38;
      halo(knot - 108, -22, 404, 107, violet, opacity * .77, -5);
      halo(knot + 101, -17, 365, 132, haze, opacity * .87, -6);
      halo(knot + 102, -24, 221, 58, light, opacity * (dark ? .36 : .7), -13);
      glints.add(i.isEven ? (knot + 8, 17, 2.4) : (knot + 32, 9, 2.4));
    }
    for (var p = 10.0; p < width - 12; p += 10 + next() * 19) {
      final y = 5 + 32 * math.pow(next(), 1.64).toDouble();
      final value = next(), q = next(), hue = next(), extra = next();
      if (_occupied(p, y)) continue;
      var distance = double.infinity;
      for (final (cx, cy, _) in glints) {
        if ((p - cx).abs() < 10 && (y - cy).abs() < 10) {
          distance = 0;
          break;
        }
        distance = math.min(distance, (p - cx).abs());
      }
      if (distance == 0 || (distance > 245 && extra < .36)) continue;
      final alpha =
          (.32 + .63 * value) *
          (distance > 210 ? .84 : 1) *
          (y > 25 ? .75 : 1) *
          (dark ? 1 : .78);
      final r = .49 + .5 * math.pow(q, 1.35);
      if (r > .85 && alpha > .64) halo(p, y, 4.5, 4.5, ink, .12);
      dot(
        p,
        y,
        r,
        hue < .58
            ? ink
            : hue < .91
            ? blue
            : lilac,
        alpha,
      );
      if (extra < .24 && distance < 155 && !_occupied(p + 7, y + 6)) {
        dot(p + 6 + extra * 16, y + (q > .5 ? 7 : -4), .47, ink, alpha * .7);
      }
    }
    for (final (cx, cy, r) in glints) {
      if (_occupied(cx, cy)) continue;
      halo(cx, cy, r * 3.4, r * 3.4, ink, dark ? .20 : .08);
      star(cx, cy, r, ink, dark ? .92 : .89);
      dot(cx, cy, .72, ink, 1);
    }
  }

  void _clouds() {
    halo(anchor - 77, 12, 480, 147, haze, dark ? .83 : .86, -4);
    if (wide) {
      halo(
        width * .74,
        2,
        560,
        114,
        tone(0xff476fa5, 0xffcce5ff),
        dark ? .53 : .77,
        -2,
      );
    }
    final farCloud = Path()
      ..moveTo(-168, 32)
      ..quadraticBezierTo(-152, 20, -118, 22)
      ..quadraticBezierTo(-109, 9, -86, 12)
      ..quadraticBezierTo(-67, -15, -36, -8)
      ..quadraticBezierTo(-15, -35, 8, -25)
      ..quadraticBezierTo(33, -22, 37, -2)
      ..quadraticBezierTo(56, -8, 71, 9)
      ..quadraticBezierTo(99, 8, 116, 19)
      ..quadraticBezierTo(154, 19, 185, 34)
      ..lineTo(188, 75)
      ..lineTo(-170, 75)
      ..close();
    final nearCloud = Path()
      ..moveTo(-195, 27)
      ..quadraticBezierTo(-155, 19, -136, 20)
      ..quadraticBezierTo(-118, 14, -92, 16)
      ..quadraticBezierTo(-81, 6, -63, 10)
      ..cubicTo(-56, -1, -40, -6, -27, -2)
      ..cubicTo(-23, -10, -17, -11, -9, -10)
      ..cubicTo(4, -28, 38, -26, 46, -5)
      ..quadraticBezierTo(64, -6, 76, 8)
      ..quadraticBezierTo(86, 6, 101, 15)
      ..quadraticBezierTo(128, 13, 139, 21)
      ..quadraticBezierTo(155, 18, 175, 28)
      ..lineTo(178, 79)
      ..lineTo(-197, 79)
      ..close();

    void bank(double x, double y, double sx, double sy, double opacity) {
      at(x, y, () {
        canvas.scale(sx, sy);
        halo(-14, 5, 172, 48, light, .28 * opacity, -3);
        for (final (path, sigma, alpha) in [
          (farCloud, 6.2, .68 * opacity),
          (nearCloud, 2.6, opacity),
        ]) {
          final shadow = tone(0xff34527d, 0xffe1f1ff);
          canvas.drawPath(
            path,
            Paint()
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma)
              ..shader = ui.Gradient.linear(
                const Offset(0, -24),
                const Offset(0, 78),
                [
                  ink.withValues(alpha: alpha * (dark ? .62 : .99)),
                  tone(
                    0xff749dd2,
                    0xfff9fdff,
                  ).withValues(alpha: alpha * (dark ? .28 : .85)),
                  shadow.withValues(alpha: .04 * alpha),
                  shadow.withValues(alpha: 0),
                ],
                const [0, .26, .8, 1],
              ),
          );
        }
        halo(26, -15, 34, 12, ink, opacity * (dark ? .18 : .3), 11);
        halo(-48, 4, 36, 10, ink, opacity * (dark ? .14 : .32), -13);
        halo(102, 18, 58, 7, ink, opacity * (dark ? .18 : .32), 1);
      });
    }

    bank(anchor - 14, 36, .96, .88, dark ? .67 : .98);
    bank(46, 51, -1.15, .83, .46);
    if (wide) bank(width - 154, 45, -1.63, .78, dark ? .51 : .88);
    if (span > 1100) bank(width - span * .69, 42, 1.06, 1.06, .53);
    if (span > 1800) bank(width * .7, 48, 1.28, .72, .58);
  }
}
