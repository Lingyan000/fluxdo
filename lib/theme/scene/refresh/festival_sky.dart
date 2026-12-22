part of 'theme_refresh_painter.dart';

extension _FestivalSky on _RefreshFrame {
  void lantern() {
    final ember = tone(0xffab281a, 0xffe0421f);
    final gold = tone(0xffac7629, 0xffffd391);
    const rim = Color(0xff80210f), paperLight = Color(0xffffa344);
    if (!compact) {
      for (var i = 0; i < 5; i++) {
        final t = (phase + i * .178) % 1;
        final a = math.sin(t * math.pi) * pull;
        final x =
            (i.isOdd ? -1 : 1) * (20.5 + noise(i + 17) * 12) + 2 * wave(i * .4);
        final y = 19 - 42 * t;
        halo(x, y, 4, 6, paperLight, a * .32);
        oval(x, y, 1.9, 2.6, gold, a * .65);
        dot(x, y + .6, .83, paperLight, a * .89);
      }
    }
    final k = .52 + .48 * pull;
    final a = wave() * .125 - .16 * (1 - pull);
    final flicker = .84 + .11 * wave(.11, 2) + .05 * wave(.8, 5);
    at(0, -24, () {
      line(0, -1, 0, 21 - 11 * k, gold, 1, .9);
      dot(0, 4.9, 1.31, ember);
      canvas.translate(0, 21);
      halo(
        0,
        0,
        compact ? 22 : 31,
        23,
        paperLight,
        flicker * (dark ? .27 : .21) * pull,
      );
      final silk = Path()
        ..moveTo(-6.2, -11)
        ..cubicTo(-21, -9.3, -21.2, 9.2, -6.2, 11)
        ..quadraticBezierTo(0, 11.7, 6.2, 11)
        ..cubicTo(21.2, 9.2, 21, -9.3, 6.2, -11)
        ..close();
      at(0, 0, () {
        wash(silk, -11, 11, [rim, ember, const Color(0xfff45d22), ember, rim]);
        canvas.save();
        canvas.clipPath(silk);
        halo(2 * wave(.04), .1, 17, 12, paperLight, flicker * pull);
        halo(
          2 * wave(.04),
          1,
          9,
          10,
          const Color(0xfffff4a6),
          flicker * .84 * pull,
        );
        for (var j = -6; j <= 6; j++) {
          final y = j * 1.44;
          stroke(
            Path()
              ..moveTo(-17, y * .8)
              ..quadraticBezierTo(0, y * 1.27, 17, y * .8),
            rim,
            .39,
            .32,
          );
        }
        for (final i in [-1.0, 1.0]) {
          for (final w in [5.4, 10.2, 14.7]) {
            final spine = Path()
              ..moveTo(i * w * .37, -11)
              ..cubicTo(i * w * 1.24, -9, i * w * 1.24, 9, i * w * .37, 11);
            stroke(spine, rim, .85, .48);
            stroke(
              spine.shift(const Offset(.68, 0)),
              const Color(0xffffda82),
              .45,
              .65,
            );
          }
        }
        canvas.restore();
        stroke(silk, ember, .85);
      }, sy: k);
      for (final i in [-1, 1]) {
        line(-5, i * 11.3 * k, 5, i * 11.3 * k, rim, 3.45);
        line(-5, i * 11.3 * k, 5, i * 11.3 * k, gold, 1.52);
      }
      at(0, 11.3 * k + 1, () {
        dot(0, 1.6, 1.6, ember);
        for (int i = -2; i <= 2; i++) {
          final x = i * 1.05;
          stroke(
            Path()
              ..moveTo(x * .25, 2.2)
              ..quadraticBezierTo(
                x,
                6,
                x + wave(.39) * 1.3,
                11.2 - i.abs() * .39,
              ),
            i == 0 ? gold : ember,
            .95,
          );
        }
        line(-1, 4, 1, 4, gold, 1.05);
      }, angle: .27 * wave(-.18));
    }, angle: a);
  }

  void bird(
    double x,
    double y,
    double size,
    Color col,
    double flap, {
    bool longTail = false,
    double opacity = 1,
  }) {
    at(
      x,
      y,
      () {
        final h = 2.36 + flap * 2.14;
        final wings = Path()
          ..moveTo(-5.2, -h)
          ..quadraticBezierTo(-1.8, -h * .85, .1, .1)
          ..quadraticBezierTo(2.7, -h * 1.20, 5.5, -h * .9)
          ..quadraticBezierTo(1.9, -h * .32, .34, 1.42)
          ..quadraticBezierTo(-2.8, -h * .77, -5.2, -h)
          ..close();
        fill(wings, col, opacity);
        if (longTail) {
          fill(
            Path()
              ..moveTo(.9, .82)
              ..lineTo(-2.6, 5.7)
              ..lineTo(-1.8, 1)
              ..lineTo(-.5, -.2)
              ..close(),
            col,
            opacity,
          );
          dot(.63, .2, .65, col, opacity);
        }
      },
      scale: size,
      angle: -.12,
    );
  }

  void qixi() {
    final pearl = _mix(ink, scheme.onSurface, .57);
    final a = tone(0xff6646b6, 0xffbda6ff), b = tone(0xffce3973, 0xffffaece);
    final w = compact ? 19.5 : 31.0;
    final bridge = Path()
      ..moveTo(-w, 12)
      ..quadraticBezierTo(0, -11, w, 12);
    for (var j = 0; j < 4; j++) {
      stroke(bridge.shift(Offset(0, -j * 2.7)), a, 5 - j * .66, .08 * pull);
    }
    for (var i = 0; i < (compact ? 9 : 27); i++) {
      final x = w * (noise(2 * i) - .5) * 2;
      final y = -19 + noise(2 * i + 1) * 32;
      final col = i.isOdd ? ink : scheme.tertiary;
      dot(
        x,
        y,
        .29 + .66 * noise(i + 41),
        col,
        (.36 + .58 * beat(i * .45, 2)) * pull,
      );
    }
    // 弧线两边汇入，亮点沿同一条轨迹相遇。
    final amount = .06 + pull * .46;
    final arc = bridge.computeMetrics().first;
    section(arc, 0, amount, a, 1.13, .72);
    section(arc, 1 - amount, 1, b, 1.13, .76);
    for (final sign in [-1.0, 1.0]) {
      final col = sign < 0 ? a : b;
      final d = (phase + .62) % 1;
      final v0 = (1 - pull) * .65 + pull * (.83 - .64 * _ease(d / .66));
      final fade = .07 + .93 * _ease(d / .2) * (1 - _ease((d - .8) / .2));
      final dx = sign * w * v0;
      final dy = -10 + 7 * v0 * v0;
      for (var i = 0; i < 7; i++) {
        final v = v0 + i * .039;
        dot(
          sign * w * v,
          -10 + 7 * v * v,
          1.17 - i * .117,
          col,
          fade * (.47 - i * .06) * pull,
        );
      }
      halo(dx, dy, 9, 9, col, fade * .42);
      star(dx, dy, 4.4 + .58 * wave(.6, 3), col, fade);
      star(dx, dy, 1.9, pearl, fade);
    }
    final flash = math.pow(beat(.22), 4).toDouble() * pull;
    star(0, -11, 2.4, pearl, flash);
    final count = compact ? 3 : 5;
    for (var i = 0; i < count; i++) {
      final f = (i - (count - 1) / 2) * .36;
      bird(
        w * f,
        4.8 + 11.2 * f * f + wave(.1 * i) * .7,
        .95 - f.abs() * .33,
        pearl,
        wave(.27 * i, 3),
        longTail: true,
        opacity: _ease(pull * 1.6 - f.abs()),
      );
    }
  }

  void midAutumn() {
    final moon = tone(0xffe29d24, 0xffffcf67);
    final cloud = _mix(scheme.tertiary, scheme.onSurface, .12);
    final light = tone(0xffffefaf, 0xfffff1bb);
    final y = 6.9 - 12.4 * pull + wave(.41) * .87;
    final x = compact ? 1.2 : 3.7;
    final r = compact ? 13.2 : 13.7;
    halo(x, y, r * 1.65, r * 1.65, moon, .26 + .12 * beat());
    final face = Path()
      ..addOval(Rect.fromCircle(center: Offset(x, y), radius: r));
    gradient(face, Offset(x - 6, y - r), Offset(x + 5, y + r), [
      light,
      _mix(moon, light, .49),
      moon,
    ]);
    stroke(face, _mix(moon, ink, .47), .79, .8);
    for (var i = 1; i < 12; i++) {
      final a = noise(i) * _tau, rad = 2 + noise(17 + i) * 8;
      dot(
        x + math.cos(a) * rad,
        y + math.sin(a) * rad,
        .7 + 2.2 * noise(i + 8),
        ink,
        .083,
      );
    }
    for (var i = 0; i < 2; i++) {
      final sign = i == 0 ? 1.0 : -1.0;
      final dx =
          sign * ((compact ? 9.4 : 17) + wave(.42 * i) * (compact ? 3.5 : 4.6));
      final yy = i == 0 ? 5.1 : 9.8;
      at(dx, yy, () {
        if (i == 1) canvas.scale(-1, 1);
        final curl = Path()
          ..moveTo(-16, 0)
          ..lineTo(-8, 0)
          ..cubicTo(-6, -4, -1, -4, 1, -3)
          ..cubicTo(4, -9, 13, -5.5, 11, -1.5)
          ..quadraticBezierTo(15, -2.3, 17, 0)
          ..close();
        wash(curl, -6, 0, [_mix(cloud, paper, .26), _mix(cloud, paper, .63)]);
        stroke(
          Path()
            ..moveTo(-15.5, 0)
            ..lineTo(13, 0),
          cloud,
          1.07,
          .88,
        );
        stroke(
          Path()
            ..moveTo(-9, 2.55)
            ..lineTo(4, 2.55),
          cloud,
          .78,
          .69,
        );
        stroke(
          Path()
            ..moveTo(8, 2.55)
            ..lineTo(10.7, 2.55),
          cloud,
          .83,
          .91,
        );
        stroke(
          Path()
            ..moveTo(-2.4, -1.3)
            ..lineTo(5.4, -1.3)
            ..cubicTo(10, -1.3, 7, -5.6, 5.4, -3.4),
          paper,
          .7,
          .84,
        );
      }, scale: compact ? .72 : 1);
    }
    for (int j = 0; j < 5; j++) {
      final f = (j * .20 + phase) % 1, dx = 2 + 2 * wave(j * .31);
      final len = 10.3 - 6 * f + 2 * wave(j * .61);
      final y = 10 + 12 * f;
      line(
        dx - len,
        y,
        dx + len,
        y,
        ink,
        1.39 - f * .58,
        math.sin(math.pi * f) * pull,
      );
    }
    if (!compact) star(-19, -11, 2.26, ink, .49 + .46 * beat(.08, 2));
  }

  void chongyang() {
    final sun = tone(0xffd5582c, 0xffff9762);
    final amber = tone(0xffbe8126, 0xffefaf45);
    final umber = tone(0xff7a3a1a, 0xffad5c2d);
    final wide = compact ? .69 : 1.0;
    final rise = 1 - pull;
    final x = 8 * wide, y = -10.6 + 15.2 * rise - .87 * wave(.86);
    halo(x, y, 15, 15, sun, .24);
    dot(x, y, 7.1, sun);
    const mountains = [
      [
        (-31.0, 8.0),
        (-24.0, 2.5),
        (-15.0, -6.7),
        (-12.0, -5.2),
        (-6.0, -9.4),
        (4.0, -1.7),
        (10.0, -3.5),
        (18.0, 3.2),
        (25.0, .4),
        (33.0, 9.0),
      ],
      [
        (-31.0, 8.0),
        (-23.0, 4.0),
        (-19.0, 2.8),
        (-8.0, 9.0),
        (5.0, 1.3),
        (9.0, 2.0),
        (17.0, -4.7),
        (25.0, 3.8),
        (33.0, 9.2),
      ],
      [
        (-33.0, 13.1),
        (-26.0, 9.4),
        (-18.0, 1.5),
        (-15.0, 4.1),
        (-9.0, 4.8),
        (-3.0, 8.5),
        (4.0, 11.3),
        (14.0, 7.6),
        (21.0, 5.6),
        (29.0, 11.4),
        (32.0, 13.2),
      ],
    ];
    final shades = [_mix(amber, paper, .25), amber, umber];
    for (var i = 0; i < mountains.length; i++) {
      final shift = wave(i * .22) * 2.1;
      final path = Path()..moveTo(-32 * wide, 17);
      for (final (x, y) in mountains[i]) {
        path.lineTo(x * wide, y);
      }
      path.lineTo(32 * wide, 17);
      final col = shades[i];
      at(shift, (2 - i) * rise * 5, () {
        wash(path, -6, 18, [
          _alpha(col, .99),
          _alpha(col, .93),
          _alpha(col, 0),
        ]);
      });
    }
    for (var i = 0; i < 3; i++) {
      final x = -11 * wide + 8 * wave(.94) + i * 7 * wide;
      bird(
        x,
        -14.1 - i * 2.79 + .77 * wave(.4 * i),
        .84 - .135 * i,
        _mix(scheme.onSurface, scheme.tertiary, .4),
        wave(-.12 * i, 2),
        opacity: pull,
      );
    }
    for (var i = 0; i < 3; i++) {
      final x = i * 15.8 - 19.6 + 4 * wave(.37 * i);
      line(
        (x - 7) * wide,
        12 + 3.1 * i,
        (x + 9) * wide,
        12 + 3.1 * i,
        ink,
        .91,
        .6 * pull,
      );
    }
  }
}
