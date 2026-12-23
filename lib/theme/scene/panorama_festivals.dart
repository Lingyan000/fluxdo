part of 'theme_scene.dart';

/// 普通页面的节日远景，沿用各自节日的色阶。
extension _PanoramaFestivals on _Sky {
  void _festiveSky(double top) {
    final gild = tone(0xffffd381, 0xffc74615);
    final gold = tone(0xffffedbb, 0xfffff8c4);
    halo(width * .21, -12, 205, 62, tone(0xffff3c3a, 0xffff7962), .44, -4);
    halo(width * .84, -17, 154, 74, light, .34, -12);
    _dust(top, gild, (width * .18).round(), radius: .81);
    // 焰火的尾迹按飞行距离自然下垂。
    void crown(double x, double y, double radius, int n, double alpha) {
      halo(x, y, radius * 1.25, radius * 1.36, light, .38 * alpha);
      halo(x, y, radius * .34, radius * .34, gold, .7 * alpha);
      for (var i = 0; i < n; i++) {
        final ang = (i + next() * .57) * math.pi * 2 / n;
        final length = radius * (.67 + .4 * next()) * (i % 3 == 1 ? .69 : 1);
        final dx = length * math.cos(ang), dy = length * math.sin(ang);
        final drop = length * (.18 + next() * .32);
        final tint = i.isEven ? gild : gold;
        Offset atT(double t) => Offset(x + dx * t, y + dy * t + drop * t * t);
        final low = .055 + .24 * next();
        final start = atT(low), end = atT(1);
        final path = Path()
          ..moveTo(start.dx, start.dy)
          ..quadraticBezierTo(
            x + dx * (1 + low) * .5,
            y + dy * (1 + low) * .5 + drop * low,
            end.dx,
            end.dy,
          );
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = .26 + .45 * next()
            ..shader = ui.Gradient.linear(
              start,
              end,
              [
                tint.withValues(alpha: alpha * .05),
                tint.withValues(alpha: alpha * (.36 + .52 * next())),
                tint.withValues(alpha: alpha * .26),
              ],
              const [0, .58, 1],
            ),
        );
        for (var j = 0; j < 3; j++) {
          final t = .49 + next() * .65;
          final q = atT(t);
          dot(
            q.dx,
            q.dy,
            .22 + next() * .52,
            tint,
            alpha * (.55 + .41 * next()),
          );
        }
        if (i % 5 == 2) halo(end.dx, end.dy, 3, 3, gold, .39 * alpha);
      }
    }

    crown(width * .047, -top * .92, 58, 61, .67);
    crown(width * .62, -top * .91, 33, 38, .63);
    crown(width * .38, -top * .28, 28, 37, .96);
    crown(width * .972, -4, 44, 50, .85);
    for (final (x, y) in [
      (.227, 5.0),
      (.54, -4.0),
      (.694, 9.0),
      (.32, -39.0),
    ]) {
      _glint(width * x, y, 1.83, gold, .93);
    }
  }

  void _lanternStreet(double top) {
    final copper = tone(0xfff9bb78, 0xffbe4c28);
    final gold = tone(0xffffe1a3, 0xfffffae6);
    final flame = tone(0xffff992d, 0xfff76a25);
    halo(width * .45, -4, 220, 77, flame, .36, 6);
    halo(width * .23, -24, 135, 56, light, .38, -7);
    for (var i = 0; i < 28; i++) {
      final x = width * next(),
          y = -top + (top + 19) * next(),
          r = 1 + next() * 4;
      halo(x, y, r * 2.8, r * 3.3, gold, .45);
      dot(x, y, r, gold, .14);
    }
    _dust(top, copper, 37);
    // 提线和流苏随灯笼一起略微倾斜。
    void lamp(double x, double y, double k, double a, double angle) {
      at(
        x,
        y,
        () {
          final silk = Paint()
            ..shader = ui.Gradient.radial(
              const Offset(-2, 1),
              18,
              [
                gold.withValues(alpha: a),
                flame.withValues(alpha: .93 * a),
                const Color(0xffbc2319).withValues(alpha: .78 * a),
              ],
              [0, .33, .97],
            );
          _stroke(
            Path()
              ..moveTo(0, -150)
              ..lineTo(0, -11),
            copper,
            .66,
            .69 * a,
          );
          halo(0, 0, 36, 38, flame, a * .51);
          halo(0, 0, 21, 22, gold, a * .43);
          canvas.drawOval(const Rect.fromLTRB(-15, -11, 15, 11), silk);
          for (final x in [-15.0, -10.0, -5.0, 0.0, 5.0, 10.0, 15.0]) {
            _stroke(
              Path()
                ..moveTo(x * .31, -10.5)
                ..cubicTo(x * 1.22, -8, x * 1.22, 8, x * .31, 10.5),
              copper,
              .49,
              a * .74,
            );
          }
          for (final y in [-10.65, 10.65]) {
            _stroke(
              Path()
                ..moveTo(-5.2, y)
                ..lineTo(5.2, y),
              copper,
              2,
              a * .91,
            );
            _stroke(
              Path()
                ..moveTo(-4.6, y - .3)
                ..lineTo(4.6, y - .3),
              gold,
              .5,
              a * .85,
            );
          }
          dot(0, 13.9, 1.4, flame, .91 * a);
          for (final h in [-1.0, 0.0, 1.0]) {
            _stroke(
              Path()
                ..moveTo(0, 15)
                ..quadraticBezierTo(-h * .24, 20, h * 1.47, 24.5 - h.abs()),
              copper,
              .79,
              .67 * a,
            );
          }
        },
        scale: k,
        angle: angle,
      );
    }

    lamp(width * .224, -.57 * top, .63, .74, -4);
    lamp(width * .325, -.13 * top, 1.03, .95, 6);
    lamp(width * .474, -.74 * top, .49, .72, 2);
    lamp(width * .63, -.12 * top, .43, .55, 4);
    lamp(width * .946, -.83 * top, 1.66, .8, 5);
    lamp(-1, -.52 * top, 1.87, .81, -6);
  }

  void _river(double top) {
    final jade = tone(0xff91dac6, 0xff359578);
    final leaf = tone(0xffbddd95, 0xff478a4b);
    final glimmer = tone(0xffffefb2, 0xffffffff);
    halo(width * .45, -14, 159, 53, glimmer, .34, -9);
    halo(width * .84, -.8 * top, 147, 73, jade, .42, -11);
    for (var j = 0; j < 21; j++) {
      final x = next() * width, y = next() * 33 - 11;
      halo(x, y, 12 + next() * 69, .5 + 1.4 * next(), glimmer, .4);
    }
    for (var i = 0; i < 5; i++) {
      final path = Path();
      for (var j = 0; j <= 90; j++) {
        final x = width * j / 90;
        final y =
            2 +
            4.6 * i +
            4 * math.sin(.023 * x + i * .32) +
            1.9 * math.cos(.041 * x + i * .59);
        if (j == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      _stroke(path, i.isEven ? jade : glimmer, .73, .32);
    }
    _dust(top, glimmer, 39, strength: .84);
    // 两岸苇叶共用一支画笔，近岸稍大。
    void spray(double x, double y, double k, double a, bool left) {
      at(x, y, () {
        if (left) canvas.scale(-1, 1);
        _stroke(
          Path()
            ..moveTo(0, 0)
            ..quadraticBezierTo(24, 36, 106, 50),
          leaf,
          .78,
          a,
        );
        for (var i = 0; i < 8; i++) {
          final t = i * .097 + .24;
          final u = 48 * t + 58 * t * t, v = 72 * t - 22 * t * t;
          at(
            u,
            v,
            () {
              final p = Path()
                ..moveTo(0, 0)
                ..quadraticBezierTo(16, -11, 56, 2)
                ..quadraticBezierTo(17, -2, 0, 0);
              canvas.drawPath(
                p,
                Paint()
                  ..shader = ui.Gradient.linear(
                    Offset.zero,
                    const Offset(55, 0),
                    [
                      leaf.withValues(alpha: a),
                      jade.withValues(alpha: a * .79),
                    ],
                  ),
              );
              _stroke(
                Path()
                  ..moveTo(0, 0)
                  ..quadraticBezierTo(15, -6, 48, 0),
                glimmer,
                .41,
                .63 * a,
              );
            },
            angle: i.isEven ? (-19 + next() * 25) : (26 + next() * 48),
            scale: .6 + .6 * next(),
          );
        }
      }, scale: k);
    }

    spray(-13, -top - 4, 1.19, dark ? .32 : .29, false);
    spray(width + 24, -top - 4, 1.05, dark ? .32 : .29, true);
    at(width * .445, -8, () {
      final hull = tone(0xffffdf94, 0xff28776b);
      final p = Path()
        ..moveTo(-37, -4)
        ..quadraticBezierTo(-20, .4, 20, -2)
        ..quadraticBezierTo(28, -2, 27, -12)
        ..lineTo(30, -9)
        ..lineTo(36, -8)
        ..lineTo(34, -5)
        ..lineTo(30, -6)
        ..quadraticBezierTo(30, 3, 14, 3)
        ..lineTo(-24, 3)
        ..close();
      canvas.drawPath(p, Paint()..color = hull.withValues(alpha: .84));
      _stroke(
        Path()
          ..moveTo(29, -10)
          ..lineTo(25, -14)
          ..moveTo(31, -9)
          ..lineTo(34, -13),
        hull,
        1,
        .96,
      );
      dot(31, -8, 1, glimmer, 1);
      for (var i = 0; i < 7; i++) {
        final u = i * 6.2 - 21;
        dot(u + 1, -5.7 + .4 * math.sin(i * 1.1), 1.16, hull, .87);
        _stroke(
          Path()
            ..moveTo(u + 1, -4.1)
            ..lineTo(u - 1, -1.3)
            ..moveTo(u, -3.35)
            ..lineTo(u + 2.3, -2.9)
            ..moveTo(u + 2, -3.4)
            ..lineTo(u - 3.7, 6),
          hull,
          1,
          .86,
        );
        _stroke(
          Path()
            ..moveTo(u - 2.7, 4.8)
            ..lineTo(u - 4, 6.9),
          hull,
          1.9,
          .77,
        );
      }
      halo(0, 6, 58, 1.9, glimmer, .75);
      halo(-38, 5, 43, 2, hull, .31);
    }, scale: 1.07);
  }

  void _magpies(double top) {
    final blush = tone(0xffffa3de, 0xffcf8dda);
    final starA = tone(0xffffe3ba, 0xff974ca8),
        starB = tone(0xffaeebff, 0xff6b65bc);
    final white = tone(0xffffecfe, 0xfffffaff);
    halo(width * .17, -21, 206, 79, blush, .37, 12);
    halo(width * .69, -8, 169, 52, light, .39, -11);
    halo(width * .68, 0, 165, 37, tone(0xff6462ce, 0xffa9acfb), .54, -8);
    _dust(top, white, 92, strength: .89);
    // 星尘和飞鹊沿同一条弧线分布。
    double arc(double p) =>
        -13 + 103 * (p - .434) * (p - .434) + 4 * math.sin(7 * p - .21);
    for (var j = 0; j < 3; j++) {
      final path = Path();
      for (int i = 0; i <= 110; i++) {
        final t = i / 110;
        final y = arc(t) + j * (2.6 + math.cos(10 * t) * 2.2);
        if (i == 0) {
          path.moveTo(0, y);
        } else {
          path.lineTo(t * width, y);
        }
        if (j == 0 && i.isEven) halo(t * width, y, 23, 12, white, .068);
      }
      _stroke(
        path,
        j == 1 ? blush : white,
        j == 0 ? .89 : .54,
        j == 0 ? .7 : .5,
      );
    }
    for (int i = 0; i < 194; i++) {
      final p = next();
      final y = arc(p) + (next() + next() - 1) * 16;
      dot(
        p * width,
        y,
        .18 + next() * .73,
        i % 4 == 0 ? starA : white,
        .35 + .62 * next(),
      );
    }
    for (final (pos, scale, tilt) in [
      (.316, .58, -14.0),
      (.384, .92, -16.0),
      (.488, 1.14, 21.0),
      (.572, .66, 16.0),
    ]) {
      final c = tone(0xffffcced, 0xff7853a5);
      at(
        pos * width,
        arc(pos) + 3.3,
        () {
          if (pos > .46) canvas.scale(-1, 1);
          final wing = Path()
            ..moveTo(-8, 4)
            ..quadraticBezierTo(-5, 0, -2, 0)
            ..quadraticBezierTo(-6, -3, -7, -7)
            ..quadraticBezierTo(-1, -5, 1, -2)
            ..quadraticBezierTo(3, -6, 8, -6)
            ..quadraticBezierTo(6, -4, 4, -2)
            ..lineTo(6, -1.6)
            ..quadraticBezierTo(3, -1, 1, 1)
            ..lineTo(-9, 6)
            ..lineTo(-4, 2)
            ..close();
          canvas.drawPath(wing, Paint()..color = c.withValues(alpha: .85));
        },
        angle: tilt,
        scale: scale,
      );
    }
    _glint(.213 * width, -3, 4.4, starA, 1);
    _glint(.674 * width, 3, 4.0, starB, 1);
    _glint(.83 * width, -40, 2.2, white, .9);
    _glint(.107 * width, -39, 2.6, white, .94);
  }

  void _harvest(double top) {
    final cream = tone(0xffffeabe, 0xfffffce1);
    final gold = tone(0xffffc676, 0xffd88935);
    final ivory = tone(0xffd4defd, 0xffffffff);
    final x = width * .394, y = -top * .268;
    halo(x, y, 202, 66, tone(0xff7b8ad2, 0xffb0acf3), .55, -9);
    halo(x, y, 78, 55, cream, .54, -11);
    halo(x, y, 34, 33, cream, .67);
    _dust(top, ivory, 70, radius: .81);
    at(x, y, () {
      canvas.drawCircle(
        Offset.zero,
        18.4,
        Paint()
          ..shader = ui.Gradient.radial(
            const Offset(-4, -5),
            25.4,
            [const Color(0xfffffef6), cream, tone(0xffffd486, 0xffffce71)],
            [0, .68, 1],
          ),
      );
      for (var i = 0; i < 15; i++) {
        final a = .11 + next() * 5, r = 5 + next() * 9;
        halo(
          math.cos(a) * r,
          math.sin(a) * r,
          2 + next() * 6,
          3 + next() * 4,
          gold,
          .15,
          35,
        );
      }
    });
    for (final (tx, ty, rx) in [
      (0.0, 11.0, 131.0),
      (.34, 6.0, 123.0),
      (.57, 1.0, 109.0),
      (.79, 11.0, 115.0),
      (.12, -7.0, 115.0),
      (.94, -6.0, 102.0),
    ]) {
      halo(tx * width, ty, rx, 7, ivory, .33, -6);
      halo(tx * width + 7, ty + 2, rx * .86, 2, cream, .56, -5);
      halo(tx * width - 10, ty + 6, rx * .94, 4.5, haze, .54, -4);
    }
    final branch = tone(0xffe8c27d, 0xff987147);
    for (final (dx, dy, s) in [(1.03, -1.06, .96), (.98, -1.26, .56)]) {
      at(width * dx, top * dy, () {
        _stroke(
          Path()
            ..moveTo(0, 0)
            ..quadraticBezierTo(-34, 41, -105, 57)
            ..moveTo(-23, 21)
            ..lineTo(-75, 28),
          branch,
          1,
          .54,
        );
        for (var i = 0; i < 16; i++) {
          final t = next(), x = -68 * t - 37 * t * t, y = 82 * t - 25 * t * t;
          at(
            x,
            y,
            () {
              final leaf = Path()
                ..quadraticBezierTo(-6, -7, -24, -4)
                ..quadraticBezierTo(-17, 3, 0, 0);
              canvas.drawPath(
                leaf,
                Paint()..color = branch.withValues(alpha: .112 + next() * .134),
              );
            },
            angle: i.isEven ? (-88 + next() * 42) : next() * 22,
            scale: .64 + next() * .55,
          );
        }
      }, scale: s);
    }
    for (int i = 0; i < 18; i++) {
      final x = width * (.775 + .25 * next()), y = -top + next() * (top + 9);
      for (int j = 0; j < 4; j++) {
        final a = .29 + math.pi * j / 2;
        dot(x + 1.24 * math.cos(a), y + 1.24 * math.sin(a), 1.03, gold, .44);
      }
      dot(x, y, .72, cream, .65);
    }
    _glint(width * .16, -6, 1.85, cream, .93);
    _glint(width * .58, -29, 1.6, cream, .85);
  }

  void _ridges(double top) {
    final sun = tone(0xffffc878, 0xfff28a3d);
    final fog = tone(0xffffd294, 0xfffff3d8);
    halo(width * .625, -17, 208, 90, tone(0xfffb7850, 0xfffcaa5e), .6, 0);
    halo(width * .567, -.41 * top, 77, 51, fog, .63);
    dot(width * .544, -top * .53, 12.7, sun, .92);
    // 用不同频率叠出远近山脊，固定种子保留山形。
    void range(
      double y,
      double phase,
      double height,
      Color color,
      double alpha,
    ) {
      final path = Path()..moveTo(-4, 76);
      double drift = 0;
      for (int i = -1; i <= 122; i++) {
        final u = i / 120;
        final v =
            math.sin(u * 13 + phase) * .61 +
            math.sin(u * 26 - phase * .72) * .24 +
            .158 * math.cos(u * 45 + phase) +
            .079 * math.cos(95 * u - phase);
        drift = .55 * drift + (next() - .5) * .14;
        final elevation = (v + drift - .73 * math.pow(2 * u - 1, 2)) * height;
        path.lineTo(u * width, y + elevation);
      }
      path
        ..lineTo(width + 6, 76)
        ..close();
      canvas.drawPath(
        path,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(0, y - height),
            Offset(0, y + height + 23),
            [
              color.withValues(alpha: alpha),
              color.withValues(alpha: alpha * .41),
              color.withValues(alpha: 0),
            ],
            [0, .5, 1],
          ),
      );
    }

    range(-10, 2.7, 17, tone(0xff753645, 0xffbe7349), .35);
    halo(width * .50, -6, 127, 2, fog, .65, 0);
    range(0, 1.45, 16, tone(0xffa74f42, 0xffab5230), .61);
    halo(width * .61, 2, 139, 4, fog, .55, 1);
    range(12, -.45, 18, tone(0xff613340, 0xffa1512f), .69);
    halo(width * .27, 11, 130, 2.9, fog, .49, -1);
    range(23, -2.42, 18, tone(0xff4f2926, 0xff864825), .72);
    _flock(width * .337, -top * .294, tone(0xfffeeac6, 0xff864728), .91);
    for (int i = 0; i < 15; i++) {
      at(width * next(), -top + next() * (top + 25), () {
        _oval(0, 0, .75, 1.64, sun, .79);
      }, angle: next() * 99);
    }
  }

  void _porridge(double top) {
    final honey = tone(0xfff0c274, 0xffb6742b);
    final cream = tone(0xffffeacc, 0xfffffbef);
    halo(width * .56, -8, 186, 61, tone(0xffffab57, 0xfff9ab50), .39, 6);
    halo(width * .2, 6, 118, 40, tone(0xffd25c35, 0xffffb764), .41, -11);
    void grains(double x, double y, double k, bool left) {
      at(x, y, () {
        if (left) canvas.scale(-1, 1);
        for (final t in [-.23, .118, .33]) {
          canvas.save();
          canvas.rotate(t);
          _stroke(
            Path()
              ..moveTo(-36, -9)
              ..quadraticBezierTo(41, -3, 106, 36),
            honey,
            .75,
            .38,
          );
          for (int j = 0; j < 9; j++) {
            final p = j / 9;
            final x = 41 + 63 * p, y = 7 + 19 * p + 9 * p * p;
            for (final side in [-1.0, 1.0]) {
              at(
                x,
                y,
                () {
                  _oval(5, 0, 5, 1.6, honey, j.isEven ? .37 : .29);
                  _stroke(
                    Path()
                      ..moveTo(0, 0)
                      ..lineTo(17, 0),
                    honey,
                    .35,
                    .37,
                  );
                  _stroke(
                    Path()
                      ..moveTo(3, -.7)
                      ..lineTo(8, -.56),
                    cream,
                    .53,
                    .35,
                  );
                },
                angle: 20 + side * (31 - 11 * p) + p * 14,
                scale: 1 - p * .46,
              );
            }
          }
          canvas.restore();
        }
      }, scale: k);
    }

    grains(-30, -top * .73, 1.1, false);
    grains(width + 17, -top * .87, .88, true);
    _dust(top, cream, 44, strength: .78, radius: 1.06);
    halo(width * .466, 6, 69, 13, cream, .55);
    at(width * .465, -3, () {
      for (final (x, dy, k) in [
        (-8.0, 1.0, .92),
        (0.0, -2.0, 1.21),
        (8.0, 1.5, .72),
      ]) {
        at(x, dy, () {
          final path = Path()
            ..moveTo(0, -3)
            ..cubicTo(-12, -14, 11, -16, -2, -32);
          canvas.drawPath(
            path,
            Paint()
              ..shader = ui.Gradient.linear(
                const Offset(0, -5),
                const Offset(0, -32),
                [
                  cream.withValues(alpha: .4),
                  cream.withValues(alpha: .98),
                  cream.withValues(alpha: 0),
                ],
                const [0, .54, 1],
              )
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3.7
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.1),
          );
        }, scale: k);
      }
      final bowl = Path()
        ..moveTo(-22, 0)
        ..cubicTo(-18, 22, 18, 22, 22, 0)
        ..close();
      final clay = tone(0xffd2673f, 0xffb3532c);
      canvas.drawPath(
        bowl,
        Paint()
          ..shader = ui.Gradient.linear(
            const Offset(-21, 0),
            const Offset(22, 0),
            [clay, cream, cream, honey, clay],
            [0, .29, .54, .93, 1],
          ),
      );
      _oval(0, .1, 22, 5, cream, .97);
      _oval(0, .4, 20.1, 3.98, tone(0xff9b3933, 0xffaf442a), .97);
      for (int j = 0; j < 23; j++) {
        final x = next() * 33 - 16.5;
        at(x, (next() - .6) * 5 * (1 - x * x / 330), () {
          _oval(
            0,
            0,
            2.2,
            1.26,
            [honey, const Color(0xff8c3728), cream, const Color(0xffe6853f)][j %
                4],
            1,
          );
        }, angle: next() * 95);
      }
      _stroke(
        Path()
          ..moveTo(-19, 5.8)
          ..quadraticBezierTo(0, 13, 19, 5.8)
          ..moveTo(-17, 9)
          ..quadraticBezierTo(0, 14, 17, 9),
        clay,
        .8,
        .77,
      );
      _oval(0, 15, 8, 1.51, clay, .76);
      halo(0, 16, 45, 4, honey, .27);
    });
  }
}
