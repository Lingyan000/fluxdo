part of 'theme_scene.dart';

/// 节日共用同一层天光和安全区，主体在左栏留白处，右侧只保留远景。
extension _Festivals on _Sky {
  void _festival() {
    _seed = 79251;
    halo(anchor - 28, -4, 252, 100, haze, .51, -8);
    halo(anchor + 16, 12, 117, 46, light, dark ? .22 : .30, -18);
    if (wide) halo(far - 58, 1, 314, 82, haze, .26, -5);
    if (span > 1100) halo(width - span * .68, -20, 425, 117, haze, .33, -11);
    switch (scene) {
      case ThemeScene.spring:
        _spring();
      case ThemeScene.lantern:
        _lantern();
      case ThemeScene.dragonboat:
        _dragonBoat();
      case ThemeScene.qixi:
        _qixi();
      case ThemeScene.midautumn:
        _moon();
      case ThemeScene.chongyang:
        _mountains();
      case ThemeScene.laba:
        _laba();
      case ThemeScene.winter:
        _winter();
      case ThemeScene.galaxy || ThemeScene.cumulus:
        break;
    }
  }

  void _flecks(double step, double radius, Color color, double value) {
    for (var x = 5.0; x < width; x += step * (.35 + next() * 1.2)) {
      final y = 4 + 38 * math.pow(next(), 1.38).toDouble();
      final r = (.3 + .7 * next()) * radius;
      final alpha = (.30 + next() * .6) * value;
      if (_occupied(x, y)) continue;
      if (r > .86 && alpha > .42) halo(x, y, r * 5, r * 5, glow, .145);
      dot(x, y, r, color, alpha);
    }
    // 远处星点的数量会随窗口宽度变化，近景的形状保持不变。
    _seed = 79251;
  }

  void _stroke(Path path, Color color, double weight, double alpha) {
    canvas.drawPath(
      path,
      Paint()
        ..color = color.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = weight
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  void _oval(
    double x,
    double y,
    double rx,
    double ry,
    Color color,
    double alpha,
  ) {
    canvas.drawOval(
      Rect.fromCenter(center: Offset(x, y), width: 2 * rx, height: 2 * ry),
      Paint()..color = color.withValues(alpha: alpha),
    );
  }

  void _birds(double x, double y, double size) {
    final bird = Path()
      ..moveTo(-6, -2.5)
      ..quadraticBezierTo(-1.7, -2, .1, .2)
      ..quadraticBezierTo(3, -2.8, 6, -2)
      ..quadraticBezierTo(2.2, -1.3, .2, 1.4)
      ..quadraticBezierTo(-1, -1, -6, -2.5);
    at(
      x,
      y,
      () {
        for (final (dx, dy, s) in [
          (0.0, 0.0, 1.0),
          (10.0, -5.0, .68),
          (20.0, -7.0, .4),
        ]) {
          at(
            dx,
            dy,
            () => canvas.drawPath(
              bird,
              Paint()..color = ink.withValues(alpha: .3 + s * .45),
            ),
            scale: s,
          );
        }
      },
      scale: size,
      angle: -6,
    );
  }

  void _spring() {
    _flecks(33, .96, ink, .84);
    void burst(int count, double radius, Color color, double value) {
      halo(0, 0, radius * .82, radius * .82, light, value * .34);
      halo(0, 0, radius * .33, radius * .33, glow, value * .44);
      for (var i = 0; i < count; i++) {
        final angle = 2 * math.pi * (i + .4 * next()) / count;
        final length = radius * (i.isEven ? .94 : .64) * (.76 + next() * .35);
        final dx = length * math.sin(angle),
            dy = -length * math.cos(angle),
            drop = length * .17;
        final t = .17 + next() * .32;
        _stroke(
          Path()
            ..moveTo(dx * t, dy * t + drop * t * t)
            ..quadraticBezierTo(
              dx * (1 + t) / 2,
              dy * (1 + t) / 2 + drop * t,
              dx,
              dy + drop,
            ),
          color,
          .42 + next() * .46,
          (.36 + .4 * next()) * value,
        );
        dot(dx, dy + drop, .41 + .48 * next(), color, .94 * value);
        if (next() > .51) {
          dot(dx * 1.23, dy * 1.23 + drop * 1.52, .5, color, .67 * value);
        }
      }
    }

    at(anchor - 1, 19, () => burst(24, 18, ink, 1));
    at(
      anchor + 39,
      9,
      () => burst(16, 11, tone(0xffffb271, 0xffcc5c29), .84),
      angle: 6,
    );
    star(anchor - 40, 12, 2.4, ink, 1);
    star(anchor + 61, 23, 1.95, ink, .66);
    if (wide) {
      at(far - 30, 10, () => burst(19, 18, tone(0xffffbf81, 0xffd85c2f), .29));
    }
  }

  void _lantern() {
    _flecks(39, 1.21, tone(0xffffcf85, 0xffd8781b), .83);
    void lamp() {
      _stroke(
        Path()
          ..moveTo(0, -60)
          ..lineTo(0, -10),
        ink,
        .65,
        .56,
      );
      halo(0, 2, 31, 37, light, .65);
      canvas.drawOval(
        const Rect.fromLTRB(-11, -9, 11, 9),
        Paint()
          ..shader = ui.Gradient.radial(
            const Offset(0, 1),
            12,
            const [Color(0xffffe291), Color(0xffffa240), Color(0xffdb4825)],
            const [0, .44, 1],
          ),
      );
      final ribs = Path()
        ..moveTo(0, -9)
        ..lineTo(0, 9);
      for (final sign in [-1.0, 1.0]) {
        ribs
          ..moveTo(3 * sign, -8)
          ..cubicTo(10 * sign, -4, 10 * sign, 4, 3 * sign, 8)
          ..moveTo(5 * sign, -8)
          ..cubicTo(13 * sign, -4, 13 * sign, 4, 5 * sign, 8);
      }
      _stroke(ribs, const Color(0xffbf361e), .7, .59);
      _stroke(
        Path()
          ..moveTo(-4, -9)
          ..lineTo(4, -9)
          ..moveTo(-4, 9)
          ..lineTo(4, 9),
        tone(0xffffce78, 0xff8b4428),
        2,
        .92,
      );
      _stroke(
        Path()
          ..moveTo(0, 10)
          ..lineTo(0, 15),
        ink,
        .7,
        .89,
      );
      dot(0, 12, .96, ink, .98);
      canvas.drawPath(
        Path()
          ..moveTo(-.8, 14)
          ..quadraticBezierTo(0, 13, .8, 14)
          ..lineTo(1.35, 20)
          ..lineTo(-1.3, 20)
          ..close(),
        Paint()..color = tone(0xffffb35c, 0xffd35429),
      );
    }

    at(anchor - 13, 11, lamp, scale: .62);
    at(anchor + 11, 18, lamp, scale: .89);
    for (final (x, y, r) in [
      (-57.0, 17.0, 6.0),
      (58.0, 30.0, 5.0),
      (39.0, 10.0, 4.0),
      (-36.0, 35.0, 4.0),
      (73.0, 6.0, 2.0),
    ]) {
      halo(anchor + x, y, r * 1.7, r * 1.7, glow, .37);
      halo(anchor + x, y, r * .36, r * .48, light, .77);
    }
    if (wide) {
      for (var i = 0; i < 8; i++) {
        final r = 3 + next() * 7;
        halo(far - 120 + next() * 183, next() * 34, r, r, light, .37);
      }
    }
  }

  void _dragonBoat() {
    final reed = tone(0xff99dea2, 0xff37844a);
    final wave = tone(0xff8fe6d4, 0xff228573);
    void spray() {
      _stroke(
        Path()
          ..moveTo(-41, -8)
          ..quadraticBezierTo(-14, 0, 17, 14)
          ..moveTo(-14, 3)
          ..quadraticBezierTo(7, 3, 17, -3),
        reed,
        .79,
        .38,
      );
      final blade = Path()
        ..quadraticBezierTo(6, -6, 29, -2)
        ..quadraticBezierTo(10, 2, 0, 0);
      for (final (x, y, s, a, color) in [
        (-21.0, 1.0, 1.12, 63.0, reed),
        (-9.0, 6.0, 1.31, 29.0, reed),
        (-2.0, 7.0, .92, 61.0, ink),
        (7.0, 10.0, 1.04, 19.0, reed),
        (11.0, 2.0, 1.31, 11.0, ink),
      ]) {
        at(
          x,
          y,
          () {
            canvas.drawPath(
              blade,
              Paint()..color = color.withValues(alpha: .4),
            );
            _stroke(
              Path()
                ..moveTo(2, -.2)
                ..lineTo(23, -2),
              ink,
              .38,
              .4,
            );
          },
          scale: s,
          angle: a,
        );
      }
    }

    void water() {
      final path = Path()
        ..moveTo(-105, 31)
        ..quadraticBezierTo(-92, 21, -62, 29)
        ..quadraticBezierTo(-32, 37, -4, 30)
        ..quadraticBezierTo(24, 23, 49, 30)
        ..quadraticBezierTo(74, 37, 95, 26)
        ..moveTo(-97, 36)
        ..quadraticBezierTo(-66, 34, -60, 36)
        ..quadraticBezierTo(-54, 38, -13, 34)
        ..quadraticBezierTo(28, 30, 48, 35)
        ..quadraticBezierTo(68, 40, 90, 32)
        ..moveTo(-88, 42)
        ..quadraticBezierTo(-49, 36, 3, 42)
        ..quadraticBezierTo(55, 48, 106, 41);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .72
          ..shader = ui.Gradient.linear(
            const Offset(-105, 0),
            const Offset(106, 0),
            [
              wave.withValues(alpha: 0),
              wave.withValues(alpha: .51),
              ink.withValues(alpha: .67),
              ink.withValues(alpha: 0),
            ],
            const [0, .43, .61, 1],
          ),
      );
    }

    at(anchor, 0, water);
    at(anchor, 25, () {
      canvas.drawPath(
        Path()
          ..moveTo(-23, -5)
          ..quadraticBezierTo(-6, -.2, 17, -4)
          ..quadraticBezierTo(24, -5, 22, -13)
          ..quadraticBezierTo(27, -10, 28, -9)
          ..lineTo(31, -6)
          ..lineTo(26, -6)
          ..lineTo(23, -7)
          ..quadraticBezierTo(23, -2, 17, 1)
          ..quadraticBezierTo(2, 5, -17, 0)
          ..close(),
        Paint()..color = tone(0xffdcdf8a, 0xff408347),
      );
      _stroke(
        Path()
          ..moveTo(-21, -4)
          ..quadraticBezierTo(-5, 1, 17, -3)
          ..quadraticBezierTo(22, -5, 22, -9)
          ..moveTo(21, -13)
          ..lineTo(20, -15)
          ..moveTo(24, -10)
          ..lineTo(27, -14),
        tone(0xffffdd84, 0xffac6f31),
        1,
        .95,
      );
      dot(25, -9, .75, tone(0xff294b38, 0xfffff7bd), 1);
      for (var x = -12.0; x < 10; x += 7) {
        _stroke(
          Path()
            ..moveTo(x + 2, -7)
            ..lineTo(x - 3, 5),
          ink,
          .89,
          .88,
        );
        _stroke(
          Path()
            ..moveTo(x - 2, 3)
            ..lineTo(x - 3, 5),
          ink,
          2,
          .74,
        );
      }
    }, scale: .91);
    at(anchor - 61, -4, spray, scale: .74, angle: 6);
    halo(anchor, 36, 44, 3, light, .73);
    halo(anchor + 19, 40, 54, 1.2, glow, .39);
    if (wide) {
      at(far - 76, -3, spray, scale: 1.08, angle: -3);
      at(far - 90, -3, spray, scale: .7, angle: 21);
      at(far - 32, 2, water, scale: 1.14);
    }
  }

  void _qixi() {
    _flecks(20, .88, ink, .82);
    at(anchor, 0, () {
      halo(4, 18, 151, 24, glow, .27, -19);
      halo(0, 17, 113, 16, light, .39, -23);
      for (var i = 0; i < 63; i++) {
        final u = next() * 151 - 76, v = 22 - u * .35 + (next() - .5) * 19;
        dot(u, v, .18 + .41 * next(), ink, .34 + .55 * next());
      }
      void twinkle(double u, double v, double r, Color color) {
        halo(u, v, r * 4.4, r * 4.4, glow, .28);
        star(u, v, r, color, .98);
        dot(u, v, 1, color, .94);
      }

      twinkle(-23, 14, 5.05, tone(0xfffff3d6, 0xff713fa7));
      twinkle(24, 25, 4.2, tone(0xffc5eeff, 0xff6562af));
      _stroke(
        Path()
          ..moveTo(-37, 39)
          ..quadraticBezierTo(-10, 4, 39, 13),
        ink,
        .6,
        .49,
      );
      _stroke(
        Path()
          ..moveTo(-48, 44)
          ..quadraticBezierTo(-9, 5, 42, 15),
        ink,
        .46,
        .35,
      );
    });
    if (wide) {
      _birds(far - 47, 23, .97);
      star(far + 18, 12, 2.6, ink, .88);
    }
  }

  void _moon() {
    _flecks(42, .76, ink, .79);
    void cloud(double x, double y, double scale, double opacity) {
      at(x, y, () {
        halo(3, 0, 116, 7, glow, .26 * opacity, -2);
        halo(15, 6, 102, 9, haze, .75 * opacity, -1);
        canvas.drawPath(
          Path()
            ..moveTo(-95, 6)
            ..quadraticBezierTo(-75, 4, -58, 4)
            ..quadraticBezierTo(-46, 1, -25, 2)
            ..quadraticBezierTo(-16, -5, -7, -3)
            ..quadraticBezierTo(9, -11, 21, -4)
            ..quadraticBezierTo(30, -6, 38, 0)
            ..quadraticBezierTo(52, -2, 57, 2)
            ..quadraticBezierTo(68, 2, 88, 6)
            ..lineTo(-95, 9)
            ..close(),
          Paint()
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.55)
            ..shader = ui.Gradient.linear(
              const Offset(0, -8),
              const Offset(0, 9),
              [
                tone(0xfff9e7d1, 0xffffffff).withValues(alpha: .45 * opacity),
                haze.withValues(alpha: .04 * opacity),
              ],
            ),
        );
      }, scale: scale);
    }

    halo(anchor + 5, 19, 139, 46, light, .27, -6);
    halo(anchor, 20, 47, 41, glow, dark ? .49 : .84);
    canvas.drawCircle(
      Offset(anchor, 19),
      10.1,
      Paint()
        ..shader = ui.Gradient.radial(
          Offset(anchor - 2.6, 14.4),
          15.75,
          [
            tone(0xffffffea, 0xfffffdf3),
            tone(0xffffe8a8, 0xffffeaba),
            tone(0xffefbe71, 0xfffab55b),
          ],
          const [0, .69, 1],
        ),
    );
    at(anchor, 0, () {
      canvas.drawPath(
        Path()
          ..moveTo(-9, 13)
          ..quadraticBezierTo(-5, 12, -5, 15)
          ..quadraticBezierTo(-3, 13, -1, 17)
          ..quadraticBezierTo(-3, 22, -6, 20)
          ..quadraticBezierTo(-9, 19, -9, 13)
          ..moveTo(0, 22)
          ..quadraticBezierTo(4, 16, 8, 19)
          ..quadraticBezierTo(9, 29, 0, 26)
          ..close(),
        Paint()..color = const Color(0x16b27c54),
      );
    });
    cloud(anchor + 34, 29, 1.04, .85);
    cloud(anchor - 48, 34, .74, .74);
    halo(anchor - 44, 24, 42, .92, glow, .46);
    star(anchor - 44, 11, 2.25, ink, .86);
    star(anchor + 50, 16, 1.45, ink, .72);
    if (wide) {
      cloud(far - 90, 34, 1.46, .38);
      cloud(far - 181, 39, 1.08, .3);
      star(far - 75, 12, 2.1, ink, .88);
    }
  }

  void _mountains() {
    final distant = tone(0xffce8a3f, 0xffc18d54),
        near = tone(0xfff3b759, 0xffa3703b);
    void ranges(double opacity) {
      void ridge(List<(double, double)> points, Color color, double alpha) {
        final path = Path()..moveTo(-160, 65);
        for (final (x, y) in points) {
          path.lineTo(x, y);
        }
        path
          ..lineTo(168, 65)
          ..close();
        canvas.drawPath(
          path,
          Paint()
            ..shader = ui.Gradient.linear(
              const Offset(0, 16),
              const Offset(0, 65),
              [
                color.withValues(alpha: alpha * opacity),
                color.withValues(alpha: 0),
              ],
            ),
        );
      }

      ridge(
        const [
          (-160, 46),
          (-101, 35),
          (-70, 24),
          (-60, 26),
          (-38, 17),
          (-29, 20),
          (-13, 13),
          (-4, 17),
          (2, 17),
          (33, 27),
          (67, 21),
          (77, 24),
          (88, 18),
          (101, 26),
          (138, 39),
          (158, 51),
        ],
        distant,
        .39,
      );
      ridge(
        const [
          (-154, 54),
          (-88, 38),
          (-54, 26),
          (-25, 33),
          (13, 24),
          (33, 27),
          (53, 20),
          (62, 21),
          (84, 31),
          (104, 28),
          (168, 46),
        ],
        near,
        .31,
      );
      ridge(
        const [
          (-156, 59),
          (-100, 44),
          (-65, 40),
          (-14, 29),
          (-4, 32),
          (22, 38),
          (47, 31),
          (63, 36),
          (94, 28),
          (164, 54),
        ],
        near,
        .28,
      );
    }

    halo(anchor + 15, 17, 18, 18, glow, .62);
    dot(anchor + 15, 17, 7.9, tone(0xffffd581, 0xffed8e45), .93);
    at(anchor, 2, () => ranges(.79), scale: .92);
    halo(anchor + 9, 28, 103, 3.5, glow, .38, -2);
    halo(anchor + 24, 35, 88, 1.6, glow, .49, -1);
    _birds(anchor - 35, 12, .79);
    if (wide) {
      at(far - 94, 9, () => ranges(.39), scale: .91);
      _birds(far - 83, 17, .71);
    }
  }

  void _laba() {
    final honey = tone(0xfff0b26c, 0xffa36628);
    void steam() {
      canvas.drawPath(
        Path()
          ..moveTo(2, 0)
          ..cubicTo(-10, -7, 10, -10, -1, -22),
        Paint()
          ..color = ink.withValues(alpha: .83)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, .75),
      );
    }

    at(anchor, 0, () {
      halo(3, 34, 58, 7, light, .49);
      at(0, 24, steam);
      at(8, 23, steam, scale: .73, angle: 4);
      at(-9, 25, steam, scale: .7, angle: -7);
      canvas.drawPath(
        Path()
          ..moveTo(-17, 24)
          ..quadraticBezierTo(-15, 39, 0, 39)
          ..quadraticBezierTo(15, 39, 17, 24)
          ..close(),
        Paint()
          ..shader = ui.Gradient.linear(
            const Offset(0, 24),
            const Offset(0, 39),
            [tone(0xffffe6b4, 0xffd67048), tone(0xffa83728, 0xff9d3220)],
          ),
      );
      _oval(0, 24, 17, 4.4, tone(0xfffce7b6, 0xffbf5941), 1);
      _oval(0, 24, 15.4, 3.6, tone(0xffa04428, 0xfff8d59a), 1);
      final grains = [
        tone(0xffe87657, 0xffb94227),
        const Color(0xfffff2c1),
        honey,
        const Color(0xff8c3224),
      ];
      for (var i = 0; i < 16; i++) {
        at(
          25 * next() - 12.5,
          23.6 + (next() - .5) * 3.9,
          () => _oval(0, 0, 1.73, 1.16, grains[i % 4], 1),
          angle: next() * 105,
        );
      }
      _stroke(
        Path()
          ..moveTo(-13, 31)
          ..quadraticBezierTo(0, 35, 13, 31),
        tone(0xfffff1ca, 0xffffe7ac),
        .66,
        .91,
      );
      _stroke(
        Path()
          ..moveTo(-5, 39)
          ..lineTo(5, 39),
        honey,
        1.67,
        .87,
      );
      at(-31, 26, () => _oval(0, 0, 3.1, 1.5, ink, .74), angle: -24);
      at(-37, 28, () => _oval(0, 0, 1.9, 1.1, honey, .82), angle: -62);
      at(29, 29, () => _oval(0, 0, 2.7, 1.3, ink, .62), angle: 42);
    });
    void branch() {
      _stroke(
        Path()
          ..moveTo(-56, 0)
          ..quadraticBezierTo(-33, 28, 0, 34),
        honey,
        .79,
        .52,
      );
      for (var i = 0; i < 7; i++) {
        final u = -40 + 5.5 * i, v = 12 + 4.6 * i - i * i * .26;
        at(u, v - 3.9, () => _oval(0, 0, 3.2, 1.27, ink, .46), angle: 63);
        at(
          u - 3,
          v + 2.5,
          () => _oval(0, 0, 3.67, 1.38, honey, .52),
          angle: 11,
        );
      }
    }

    if (wide) {
      at(far - 37, 1, branch, angle: -9);
      at(far - 54, -1, branch, scale: .83, angle: 9);
    }
    _flecks(62, .95, ink, .58);
  }

  void _winter() {
    _flecks(23, 1.51, tone(0xffe8f6ff, 0xff5082b2), .80);
    final frost = tone(0xffdcf5ff, 0xff517da6);
    final arm = Path()
      ..lineTo(0, -9)
      ..moveTo(-3, -7)
      ..lineTo(0, -4)
      ..lineTo(3, -7)
      ..moveTo(-2, -2)
      ..lineTo(0, -1)
      ..lineTo(2, -2);
    void crystal(
      double x,
      double y,
      double size,
      double angle,
      double opacity,
    ) {
      at(
        x,
        y,
        () {
          for (var i = 0; i < 6; i++) {
            _stroke(arm, frost, .76, .96 * opacity);
            canvas.rotate(math.pi / 3);
          }
        },
        scale: size,
        angle: angle,
      );
    }

    halo(anchor + 7, 36, 112, 9, haze, .28);
    crystal(anchor + 9, 19, 1.14, 17, .93);
    crystal(anchor - 32, 12, .57, -13, .78);
    crystal(anchor + 47, 29, .45, -11, .74);
    halo(anchor - 38, 44, 136, 8, glow, .18);
    if (wide) {
      halo(far, 38, 146, 12, haze, .26);
      crystal(far + 16, 12, .64, 13, .71);
    }
  }
}
