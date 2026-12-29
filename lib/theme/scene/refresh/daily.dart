part of 'theme_refresh_painter.dart';

extension _DailyScenes on _RefreshFrame {
  Color get blue => painter.colors.blue;
  Color get lilac => painter.colors.purple;
  Color get hot => dark
      ? _mix(scheme.onSurface, FluxSwatches.white, .76)
      : _mix(scheme.primary, scheme.onSurface, .31);
  Color get pale =>
      dark ? _mix(hot, scheme.primary, .41) : _mix(lilac, scheme.primary, .53);

  static double _twinkle(double t) => math.sin(_tau * t);
  static double _seed(int i) {
    final k = math.sin(839 + i * 3.7398) * 76349;
    return k - k.floor();
  }

  static final _flare = Path()
    ..moveTo(0, -1)
    ..cubicTo(.075, -.16, .1, -.095, .86, 0)
    ..cubicTo(.1, .095, .075, .16, 0, 1)
    ..cubicTo(-.075, .16, -.1, .095, -.86, 0)
    ..cubicTo(-.1, -.095, -.075, -.16, 0, -1);

  void glow(
    double x,
    double y,
    double rx,
    double ry,
    Color color,
    double a, {
    double slant = 0,
  }) {
    if (a <= .001 || rx <= 0 || ry <= 0) return;
    canvas.save();
    canvas.translate(x, y);
    if (slant != 0) canvas.rotate(slant);
    canvas.scale(rx, ry);
    canvas.drawCircle(
      Offset.zero,
      1,
      _fill
        ..color = FluxSwatches.white
        ..shader = ui.Gradient.radial(
          Offset.zero,
          1,
          [
            for (final f in [1.0, .62, .21, .04, 0.0])
              color.withValues(alpha: _clamp(a * f)),
          ],
          const [0, .21, .48, .77, 1],
        ),
    );
    canvas.restore();
  }

  void glint(double x, double y, double r, double a, {double lean = 0}) {
    if (a < .001 || r < .02) return;
    final haze = _mix(blue, scheme.primary, .63);
    glow(x, y, 2.3 * r, 2.3 * r, haze, (dark ? .35 : .15) * a);
    glow(x, y, 1.1 * r, 1.1 * r, pale, (dark ? .47 : .26) * a);
    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(lean);
    canvas.scale(r);
    canvas.drawPath(
      _flare,
      _fill
        ..shader = null
        ..color = hot.withValues(alpha: _clamp(a)),
    );
    canvas.restore();
    dot(x, y, r * .181, hot, a);
  }

  double get span => compact ? .63 : 1.0;
  // 星点位置固定。明暗有相位差，不随整体旋转。
  static const marks = [
    (-31.4, 1.3, .75),
    (-27.7, -14.6, .87),
    (-21.0, 15.7, .59),
    (-14.3, -.2, .54),
    (-9.6, -17.9, .72),
    (-3.1, -9.5, .69),
    (13.7, -16.6, .78),
    (10.2, 8.9, .73),
    (15.3, 17.1, .51),
    (26.2, 9.35, .8),
    (32.1, -.8, .62),
    (-30.2, 12.3, .45),
    (-6.5, 18.4, .95),
    (2.8, -19.95, .48),
    (8.45, 4.55, .43),
    (31.4, -9.6, .47),
    (20.25, 11.0, .51),
    (-21.8, -9.6, .51),
    (-4.65, 14.01, .41),
  ];
  static final _starSeeds = List.generate(marks.length, _seed);
  static final _dust = List.generate(
    21,
    (i) => (_seed(i + 3), _seed(i + 760) - .51, .28 + _seed(i * 2) * .38),
  );

  void field(double a) {
    for (int i = 0; i < (compact ? 11 : marks.length); i++) {
      final (x, y, r) = marks[i];
      final q = .59 + .24 * wave(_starSeeds[i], 1 + (i % 2).toDouble());
      dot(
        x * span,
        y,
        r * (compact ? 1.22 : 1),
        i % 3 == 0
            ? blue
            : i % 3 == 1
            ? pale
            : hot,
        q * a,
      );
    }
  }

  // 单颗流星，尾部渐细、渐隐，落点偏左。小尺寸去掉尾部的碎光。
  void meteor() {
    glow(0, 0, 32 * span, 12, blue, (dark ? .16 : .07) * pull, slant: -.49);
    field(.87 * pull);
    glint(-17 * span, -9, 2.5 + .58 * wave(.1), .85 * pull);
    glint(21 * span, 7.5, 2 + .56 * wave(-.2, 2), pull * .89);
    if (!compact) glint(-30.4, 10.9, 1.45 + .43 * wave(), .64 * pull);
    // 停在触发点时，流星头部位于中央稍偏左。
    void pass(
      double age,
      double size,
      double dx,
      double dy,
      double angle,
      double opacity,
    ) {
      final t = _clamp(age);
      final a = opacity * _ease(t * 5.8) * (1 - _ease((t - .74) / .26));
      if (a < .002) return;
      final scale = (compact ? .73 : 1.0) * size;
      final travel = (t * .79 + t * t * .21);
      final hx = (26 - 57 * travel) * scale;
      final len = math.min(39, 57 * travel + 4) * scale;
      canvas.save();
      canvas.translate(dx * span, dy);
      canvas.rotate(angle);
      canvas.translate(hx, 0);
      final main = compact ? 1.06 : 1.0;
      glow(len * .37, 0, len * .71, 5.0 * scale, lilac, a * (dark ? .34 : .24));
      glow(len * .32, 0, len * .5, 2.9 * scale, blue, a * (dark ? .63 : .49));
      final tail = Path()
        ..moveTo(-.17, 0)
        ..quadraticBezierTo(0, -1.03 * main, 3, -.91 * main)
        ..quadraticBezierTo(.36 * len, -.42 * main, len, 0)
        ..quadraticBezierTo(.34 * len, .62 * main, 3, .91 * main)
        ..quadraticBezierTo(0, 1.03 * main, -.17, 0)
        ..close();
      canvas.drawPath(
        tail,
        _fill
          ..color = FluxSwatches.white
          ..shader = ui.Gradient.linear(
            Offset.zero,
            Offset(len, 0),
            [
              hot.withValues(alpha: a),
              pale.withValues(alpha: a),
              blue.withValues(alpha: .75 * a),
              lilac.withValues(alpha: 0),
            ],
            const [0, .19, .52, 1],
          ),
      );
      if (!compact && size > .8) {
        for (int i = 0; i < _dust.length; i++) {
          final (offset, spread, radius) = _dust[i];
          final v = (t * 1.62 + offset) % 1;
          final y = spread * (.4 + 6 * v);
          dot(len * v, y, radius, i.isOdd ? blue : pale, a * (1 - v) * .84);
        }
      }
      glow(0, 0, 8 * scale, 7 * scale, blue, a * .67);
      glow(0, 0, 4 * scale, 4 * scale, pale, a * .54);
      dot(0, 0, 1.24 * size, hot, a);
      glint(0, 0, (3.9 + .35 * _twinkle(t)) * size, a, lean: -angle + .09);
      canvas.restore();
    }

    final age = (phase + .37 - .32 * (1 - pull)) % 1;
    pass(age / .66, 1.0, 0, 1, compact ? -.68 : -.49, 1);
    final second = (age + .48) % 1;
    if (pull > .98) {
      pass(
        second / .49,
        .74,
        3,
        -5,
        compact ? -.78 : -.57,
        .79 * _ease((pull - .98) / .02),
      );
    }
  }

  void cumulus() {
    final sun = tone(0xffe5a342, 0xffffcf8f);
    final top = tone(0xfffcfdff, 0xffeaf8ff);
    final mist = tone(0xffb4dbf5, 0xffa4cff3);
    final shade = tone(0xff6d9ace, 0xff6394ca);
    final h = -10 + 14 * (1 - pull);
    final x = 6.5 + wave(.13);
    halo(x, h, 13, 13, sun, .3);
    dot(x, h, 7.48, sun);
    dot(x - .38, h - .81, 6.78, _mix(sun, top, .29));
    for (var i = -2; i < 3; i++) {
      final a = -.1 + i * .77;
      final r = 10.3 + wave(.2 * i) * .62;
      line(
        x + r * math.sin(a),
        h - r * math.cos(a),
        x + (r + 1.86) * math.sin(a),
        h - (r + 1.86) * math.cos(a),
        sun,
        .95,
        pull * .88,
      );
    }
    void cloud(Color a, Color b, Color high) {
      final d = Path()
        ..moveTo(-22, 5)
        ..quadraticBezierTo(-20, 1, -15, 1)
        ..cubicTo(-14, -3, -11, -5, -7.3, -4.7)
        ..cubicTo(-3.1, -15.4, 11.2, -11.5, 10.2, -3.2)
        ..cubicTo(15.1, -4.5, 19, -1.3, 19.1, 2.3)
        ..quadraticBezierTo(22.4, 2.1, 24.4, 6.5)
        ..cubicTo(12.3, 9.4, -12.4, 8, -22, 5)
        ..close();
      wash(d, -10.9, 8, [high, a, b]);
      stroke(
        Path()
          ..moveTo(-15.2, 1)
          ..quadraticBezierTo(-13.8, -5.1, -7.3, -4.7)
          ..cubicTo(-3.1, -15.4, 11.2, -11.5, 10.2, -3.2)
          ..quadraticBezierTo(17.3, -4.5, 19, 2.2),
        dark ? high : shade,
        .8,
        .86,
      );
      final fold = Path()
        ..moveTo(-13, 4.6)
        ..quadraticBezierTo(-10, -1.2, -5, .1)
        ..cubicTo(-2, -4, 5, -3, 6, 2)
        ..quadraticBezierTo(10, -.1, 15.3, 5.6)
        ..close();
      wash(fold, -3.7, 5, [_alpha(high, .84), _alpha(a, 0)]);
    }

    final k = compact ? .68 : 1.0;
    at(
      (8.6 - 3.8 * wave() + (1 - pull) * 10) * k,
      -.65,
      () => cloud(_mix(mist, shade, .49), shade, mist),
      scale: .93 * k,
    );
    at(
      (-7 + 4.2 * wave() - (1 - pull) * 8) * k,
      5.7 + .81 * wave(.25),
      () => cloud(_mix(mist, top, .36), shade, top),
      scale: 1.09 * k,
    );
    for (var i = 0; i < 4; i++) {
      final t = (i * .24 + phase) % 1, mid = (t - .5) * 34 * k;
      final len = (9 + i * 2.84) * k * math.sin(t * math.pi);
      line(
        mid - len,
        14.4 + 1.9 * i,
        mid + len,
        14.4 + 1.9 * i,
        ink,
        .96,
        .54 * math.sin(t * math.pi) * pull,
      );
    }
  }
}
