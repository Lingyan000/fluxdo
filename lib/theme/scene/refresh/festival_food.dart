part of 'theme_refresh_painter.dart';

extension _FestivalFood on _RefreshFrame {
  // 蒸汽沿曲线升起，在顶点之前消散。
  void steam(
    Color col, {
    double x = 0,
    double y = 0,
    double spread = 10,
    double height = 15,
    int count = 3,
  }) {
    for (var i = 0; i < count; i++) {
      final t = (phase + i * .355 + .1) % 1;
      final dx = x + (i - (count - 1) / 2) * spread;
      final h = height * (i.isOdd ? 1.18 : .9);
      final drift = 2.5 * wave(i * .29);
      final path = Path()
        ..moveTo(dx, y)
        ..cubicTo(
          dx - 6 + drift,
          y - h * .36,
          dx + 6 + drift,
          y - h * .54,
          dx + drift,
          y - h,
        );
      final f = math.sin(math.pi * t) * pull;
      final curve = path.computeMetrics().first;
      section(curve, t * .95 - .15, t + .32, col, 1.26, f * .74);
      if (!compact) section(curve, t * .95 - .18, t + .25, col, 2.65, f * .11);
    }
  }

  void ripples(double y, double radius, Color col) {
    for (var i = 0; i < 2; i++) {
      final t = (phase + i * .5 + .08) % 1;
      final a = pull * math.sin(math.pi * t);
      final w = radius * (.47 + .53 * t);
      final r = Rect.fromCenter(
        center: Offset(0, y),
        width: 2 * w,
        height: 4.7 + t * 5,
      );
      canvas.drawArc(r, .15, 2.85, false, nib(col, .85, .68 * a));
      canvas.drawArc(r, 3.34, 2.73, false, nib(col, .7, .35 * a));
    }
  }

  // 面皮弯成月牙，背脊有一条不对称的手捏褶边。
  static final _dumpling = Path()
    ..moveTo(-20, 3.7)
    ..quadraticBezierTo(-18.2, 1.6, -15.9, -3.1)
    ..quadraticBezierTo(-14.9, -5.2, -12.9, -5.1)
    ..quadraticBezierTo(-11.8, -8.5, -8.8, -8.1)
    ..quadraticBezierTo(-6.9, -11.3, -3.6, -10.2)
    ..quadraticBezierTo(-.6, -12.9, 2.1, -10.5)
    ..quadraticBezierTo(5.1, -11.6, 7.7, -8.7)
    ..quadraticBezierTo(11.3, -8.9, 12.5, -5.7)
    ..quadraticBezierTo(15.8, -5.2, 16.8, -1.6)
    ..quadraticBezierTo(18.4, 1, 20.9, 2.1)
    ..cubicTo(18, 7.3, 10.3, 10, 2, 10.7)
    ..cubicTo(-7.8, 11, -18.2, 8.7, -20, 3.7)
    ..close();

  static final _belly = Path()
    ..moveTo(-16.3, 4.6)
    ..cubicTo(-11, 5, -11, -3.8, -.1, -4.7)
    ..cubicTo(10, -5.6, 12, 3.3, 17.8, 3.7)
    ..cubicTo(11.7, 10, -10.7, 11.5, -16.3, 4.6);

  // 两只饺子和不同帧共用褶边路径，只改变各自的位移、角度和颜色。
  static final _pleats = [
    for (final (x, y, x2, y2) in [
      (-13.0, -4.9, -13.6, 2.2),
      (-8.7, -7.9, -9.6, .6),
      (-3.5, -10.1, -5.6, -2.2),
      (2.1, -10.4, -.5, -3.5),
      (7.7, -8.6, 4.3, -2.8),
      (12.5, -5.6, 9.6, -.9),
      (16.6, -1.6, 14.3, 2.8),
    ])
      (
        Path()
          ..moveTo(x, y)
          ..quadraticBezierTo(x + 1.8, y + 3.1, x2, y2)
          ..quadraticBezierTo(x - .8, y + 2.4, x, y),
        Path()
          ..moveTo(x + 1, y + .2)
          ..quadraticBezierTo(x + 2.6, y + 2.7, x2 + .76, y2 - .85),
      ),
  ];

  void winter() {
    final frost = _mix(ink, scheme.onSurface, .1);
    final seam = tone(0xff8b5733, 0xffac703a);
    final light = tone(0xfffffcf2, 0xfffff7db);
    final skin = tone(0xffefd2a3, 0xffefca94);
    final blue = tone(0xff346598, 0xff88b6d9);
    void dumpling() {
      wash(_dumpling, -11, 11, [light, skin, light, _mix(seam, skin, .63)]);
      stroke(_dumpling, seam, 1, dark ? .82 : .86);
      gradient(_belly, const Offset(-2, -4.5), const Offset(0, 10), [
        light,
        _mix(FluxSwatches.white, skin, .27),
        skin,
        _mix(seam, skin, .68),
      ]);
      final glow = _mix(light, FluxSwatches.white, .58);
      for (final (fold, edge) in _pleats) {
        fill(fold, seam, .71);
        stroke(edge, glow, 1.16, .96);
      }
      stroke(
        Path()
          ..moveTo(-9, 3)
          ..quadraticBezierTo(-5, 0, 0, -.1),
        glow,
        1.55,
        .8,
      );
      stroke(
        Path()
          ..moveTo(14.5, 5.1)
          ..quadraticBezierTo(7, 9.5, -5, 8.9),
        seam,
        .75,
        .41,
      );
    }

    for (var i = 0; i < (compact ? 4 : 10); i++) {
      final t = (phase + noise(i + 16)) % 1;
      final x = (noise(i + 80) - .5) * (compact ? 46 : 66) + wave(i * .421) * 2;
      dot(
        x,
        -23 + t * 35,
        .55 + noise(i) * .54,
        frost,
        pull * .77 * math.sin(t * math.pi),
      );
    }
    halo(0, 13, compact ? 21 : 32, 4.7, blue, .22);
    ripples(11.8, compact ? 23 : 34, blue);
    if (!compact) {
      at(
        11.4 + 3 * (1 - pull),
        .9 + wave(.3) * 1.5 - 7 * (1 - pull),
        dumpling,
        angle: .24 + .05 * wave(),
        scale: .82,
      );
    }
    at(
      compact ? 0 : -6.4,
      5 + wave() * .97 + 3 * (1 - pull),
      dumpling,
      angle: -.13 + .036 * wave(.23),
      scale: compact ? 1.04 : 1.06,
    );
    steam(
      frost,
      x: compact ? 0 : -2,
      y: -6,
      spread: 9,
      height: 15,
      count: compact ? 2 : 3,
    );
  }

  static final _cords = [
    Path()
      ..moveTo(-15, 4.6)
      ..quadraticBezierTo(0, 7, 17, 2.9),
    Path()
      ..moveTo(3, -15)
      ..quadraticBezierTo(-1, -6, -.4, 18.5),
  ].map((path) => (path, path.computeMetrics().first)).toList();

  void dragonBoat() {
    final moss = tone(0xff376339, 0xff76af70);
    final leaf = tone(0xff6d984b, 0xff96c968);
    final fern = tone(0xff164c40, 0xff316750);
    final cord = tone(0xffffd381, 0xffffd589);
    void blade(double length, double w) {
      final d = Path()
        ..moveTo(0, 0)
        ..quadraticBezierTo(length * .42, -w * 2, length, 0)
        ..quadraticBezierTo(length * .54, -w * .21, 0, 0);
      gradient(d, Offset.zero, Offset(length, 0), [moss, leaf]);
      stroke(
        Path()
          ..moveTo(1, 0)
          ..quadraticBezierTo(length * .57, -w * 1.18, length, 0),
        ink,
        .52,
        .66,
      );
    }

    if (!compact) {
      at(-14, 12, () {
        for (var i = 0; i < 3; i++) {
          at(
            0,
            0,
            () => blade(19 + i * 3.1, 2.9 + i * .55),
            angle: -2.79 + i * .37 + wave(.07 * i) * .115,
          );
        }
      }, angle: (1 - pull) * .55);
      at(14, 9, () {
        at(0, 0, () => blade(21, 3.6), angle: -.5 + .16 * wave(.48));
        at(0, 0, () => blade(24, 3.2), angle: -1 + .11 * wave(.34));
      }, angle: -(1 - pull) * .46);
    }
    halo(0, 18, 21, 3, moss, .23);
    at(0, 0, () {
      final d = Path()
        ..moveTo(-16.6, 8.5)
        ..lineTo(-3.1, -14)
        ..quadraticBezierTo(-.26, -18.2, 2.8, -14.7)
        ..lineTo(16.7, 7)
        ..quadraticBezierTo(19.6, 12.2, 14, 14.1)
        ..quadraticBezierTo(2, 17, -13.8, 14.5)
        ..quadraticBezierTo(-20, 13.4, -16.6, 8.5)
        ..close();
      wash(d, -14, 15, [leaf, _mix(moss, fern, .74), fern]);
      stroke(d, _mix(moss, fern, .46), 1.05);
      canvas.save();
      canvas.clipPath(d);
      for (var i = 0; i < 9; i++) {
        line(-17 + i * 2.9, 2, -5 + i * 2.9, -16, leaf, .63, .7);
      }
      final flap = Path()
        ..moveTo(-18, -8)
        ..quadraticBezierTo(-3, -1, 13, 16)
        ..lineTo(-25, 18)
        ..close();
      gradient(flap, const Offset(-16, 1), const Offset(7, 13), [
        leaf,
        moss,
        fern,
      ]);
      final right = Path()
        ..moveTo(-18, 14)
        ..quadraticBezierTo(8, 2, 16, -9)
        ..lineTo(22, 18)
        ..lineTo(-17, 20)
        ..close();
      wash(right, -3, 18, [leaf, _mix(leaf, fern, .4), fern]);
      for (var j = 0; j < 9; j++) {
        final k = j * 2.1;
        stroke(
          Path()
            ..moveTo(-16, 1 + k)
            ..quadraticBezierTo(-1, 5 + k, 7, 15 + k),
          cord,
          .44,
          .27,
        );
      }
      for (var j = 0; j < 7; j++) {
        final k = j * 1.8;
        stroke(
          Path()
            ..moveTo(-16, 14 + k)
            ..quadraticBezierTo(9, 2 + k, 18, -5 + k),
          cord,
          j == 0 ? .95 : .48,
          j == 0 ? .66 : .37,
        );
      }
      for (final (path, metric) in _cords) {
        stroke(path, fern, 2.4, .46);
        section(metric, 0, .16 + .84 * pull, cord, 1.26, 1);
        final t = (phase + .15) % 1;
        section(
          metric,
          t - .14,
          t + .14,
          FluxSwatches.white,
          1.28,
          math.sin(math.pi * t),
        );
      }
      canvas.restore();
      at(
        -.8,
        5.7,
        () {
          stroke(
            Path()
              ..moveTo(0, 0)
              ..cubicTo(-8, -9, -11, -1.6, 0, 0)
              ..cubicTo(5, -8, 10, -4, 0, 0),
            cord,
            1.12,
          );
          stroke(
            Path()
              ..moveTo(0, 0)
              ..quadraticBezierTo(-3, 3, -4 + wave() * .76, 6.2)
              ..moveTo(0, 0)
              ..quadraticBezierTo(3, 2, 5.7, 4.5),
            cord,
            1,
          );
          dot(0, 0, 1.39, tone(0xffab402a, 0xffe2794e));
        },
        scale: .35 + pull * .65,
        angle: wave() * .085,
      );
    }, angle: -.09 + .044 * wave(.02));
  }

  void laba() {
    final red = tone(0xffa2351b, 0xffd35432);
    final shadow = tone(0xff651f1d, 0xff892921);
    final gold = tone(0xfff5c076, 0xffffd49a);
    final paperWhite = tone(0xffffe5b2, 0xffffedc4);
    final porridge = tone(0xffbb5638, 0xffb04932);
    halo(0, 18, 23, 3.6, ink, .2);
    final rim = Path()
      ..addOval(
        Rect.fromCenter(center: const Offset(0, .8), width: 38, height: 10.7),
      );
    final shape = Path()
      ..moveTo(-19, 1)
      ..cubicTo(-18.8, 10.2, -11.7, 17, 0, 17)
      ..cubicTo(11.7, 17, 18.8, 10.2, 19, 1)
      ..close();
    line(-6.5, 16.9, 6.5, 16.9, shadow, 3.18);
    line(-6.8, 18, 6.8, 18, gold, .9);
    gradient(shape, const Offset(-17, 6), const Offset(16, 11), [
      shadow,
      red,
      _mix(red, gold, .51),
      red,
      shadow,
    ]);
    stroke(
      Path()
        ..moveTo(-17.5, 6.9)
        ..quadraticBezierTo(0, 14.2, 17.5, 6.9),
      gold,
      .85,
      .96,
    );
    for (var j = -2; j <= 2; j++) {
      final y = 13.49 - j * j * .42;
      final x = j * 4.45;
      dot(x, y, j == 0 ? 1.1 : .78, paperWhite, .86);
    }
    wash(rim, -5, 5, [gold, paperWhite]);
    oval(0, .8, 17.7, 4.27, porridge);
    final grains = [
      const Color(0xff73211b),
      paperWhite,
      red,
      gold,
      const Color(0xff73211b),
      const Color(0xffed914c),
    ];
    canvas.save();
    canvas.clipPath(rim);
    for (var i = 0; i < 26; i++) {
      final theta = noise(3 * i) * _tau;
      final dist = math.sqrt(noise(i * 3 + 1));
      final x = 15.7 * math.cos(theta) * dist + .53 * wave(i * .2);
      final y = .7 + 3.21 * math.sin(theta) * dist + .45 * wave(i * .16);
      at(
        x,
        y,
        () => oval(0, 0, 1.4 + noise(i) * .4, .98, grains[i % grains.length]),
        angle: theta * .29,
      );
    }
    for (var j = -1; j <= 1; j++) {
      final x = j * 10.3;
      final t = (phase + (j + 1) * .33) % 1;
      final k = math.sin(math.pi * t) * pull;
      oval(x, 1, k * 2.16, k * 1.5, _mix(red, gold, .52));
      oval(x - .42, .64 - k * .38, k * .95, k * .42, paperWhite, .78);
    }
    canvas.restore();
    stroke(
      Path()
        ..moveTo(-18.9, 1.6)
        ..cubicTo(-17, 7.7, 17, 7.7, 18.9, 1.6),
      gold,
      1.2,
    );
    at(
      10.1,
      1.66,
      () {
        final col = tone(0xff773c25, 0xffab6442);
        final handle = Path()
          ..moveTo(-1, 0)
          ..cubicTo(-.8, -5.8, -2.63, -12.6, -2.1, -18)
          ..quadraticBezierTo(.01, -21, 2.2, -18)
          ..quadraticBezierTo(2, -8, 1, 0)
          ..close();
        gradient(handle, const Offset(-1.9, 0), const Offset(1.9, 0), [
          col,
          _mix(col, gold, .51),
          col,
        ]);
        line(-1.49, -14, 1.49, -14, gold, .85);
        line(-1.32, -12, 1.32, -12, gold, .53);
      },
      angle: .52 + wave() * .083 + .39 * (1 - pull),
      scale: compact ? .84 : 1,
    );
    steam(
      _mix(ink, scheme.tertiary, .3),
      x: -2,
      y: -3,
      spread: 8.5,
      height: 17,
      count: compact ? 2 : 3,
    );
  }
}
