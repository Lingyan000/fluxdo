import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'share_image_style.dart';

/// 在统一的纸面坐标里等比绘制。票根随标题增高，山岚和星轨只占品牌行。
class ShareCoverPainter extends CustomPainter {
  const ShareCoverPainter(this.colors, {this.miniature = false});
  final SharePosterColors colors;
  final bool miniature;
  static const width = 375.0;
  static const mastheadHeight = 84.0;
  static const _masthead = Rect.fromLTWH(0, 0, width, mastheadHeight);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final scale = size.width / width;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.scale(scale);
    switch (colors.layout) {
      case ShareImageLayout.mountain:
      case ShareImageLayout.orbit:
        if (colors.layout == ShareImageLayout.mountain) {
          _mountains(canvas);
        } else {
          _orbit(canvas);
        }
        // 云雾和星晕在接近标题处融入纸色，浅色底上也没有横向切边。
        canvas.drawRect(
          _masthead,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [colors.paper.withValues(alpha: 0), colors.paper],
              stops: [
                colors.layout == ShareImageLayout.mountain ? .62 : .78,
                1,
              ],
            ).createShader(_masthead),
        );
      case ShareImageLayout.ticket:
        _ticket(canvas, size.height / scale);
      default:
        break;
    }
    canvas.restore();
  }

  void _mountains(Canvas canvas) {
    final c = colors;
    final sun = c.dark ? const Color(0xffffbd84) : const Color(0xffef905e);
    const center = Offset(289, 32);
    canvas.drawRect(
      _masthead,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(.54, -.24),
          radius: 1.1,
          colors: [sun.withValues(alpha: .33), sun.withValues(alpha: 0)],
        ).createShader(_masthead),
    );
    canvas.drawCircle(center, 17, Paint()..color = sun);
    canvas.drawCircle(
      center,
      21,
      Paint()
        ..color = sun.withValues(alpha: .4)
        ..style = PaintingStyle.stroke
        ..strokeWidth = .7,
    );

    // 远山留白，山脊由左下向右上展开，左侧给标识和日期留出空间。
    final random = math.Random(84);
    void ridge(
      double left,
      List<double> peaks,
      double strength, {
      bool forest = false,
    }) {
      final paint = Paint()..color = c.mix(c.paper, c.accent, strength);
      final path = Path()..moveTo(left, mastheadHeight);
      for (var x = left; x <= width; x += miniature ? 3 : 1) {
        final t = (x - left) / (width - left) * (peaks.length - 1);
        final i = math.min(t.floor(), peaks.length - 2);
        final y =
            peaks[i] +
            (peaks[i + 1] - peaks[i]) * (t - i) +
            math.sin(x / 4) * 1.1 +
            random.nextDouble() * 1.4;
        path.lineTo(x, y);
        if (forest && !miniature && (x - left) % 3 == 0) {
          _pine(canvas, Offset(x, y + 2), 4 + random.nextDouble() * 8, paint);
        }
      }
      canvas.drawPath(
        path
          ..lineTo(width, mastheadHeight)
          ..close(),
        paint,
      );
    }

    ridge(121, [
      78,
      66,
      58,
      61,
      52,
      46,
      36,
      44,
      33,
      41,
      49,
      37,
      28,
      34,
      24,
    ], .22);
    ridge(157, [80, 65, 54, 47, 51, 59, 48, 46, 42, 35, 38, 24, 18], .41);
    ridge(190, [82, 66, 61, 53, 58, 63, 59, 53, 48, 43, 32], .61);
    ridge(243, [84, 76, 68, 60, 61, 54, 46, 43], .85, forest: true);
    if (!miniature) {
      final front = Paint()..color = c.accent;
      for (final (x, h) in [
        (314.0, 12.0),
        (332.0, 17.0),
        (343.0, 25.0),
        (359.0, 31.0),
        (371.0, 39.0),
      ]) {
        _pine(canvas, Offset(x, 69), h, front);
      }
      final bird = Paint()
        ..color = c.accent
        ..strokeWidth = 1.1
        ..style = PaintingStyle.stroke;
      for (final (x, y, r) in [
        (193.0, 32.0, 5.0),
        (207.0, 23.0, 3.8),
        (219.0, 29.0, 2.8),
      ]) {
        canvas.drawPath(
          Path()
            ..moveTo(x - r, y - r * .55)
            ..quadraticBezierTo(x - r * .4, y - r * .55, x, y)
            ..quadraticBezierTo(x + r * .24, y - r * .7, x + r, y - r * .9),
          bird,
        );
      }
    }
  }

  void _pine(Canvas canvas, Offset base, double h, Paint paint) {
    final path = Path()..moveTo(base.dx, base.dy - h);
    for (var i = 1; i <= 5; i++) {
      final w = h * (.035 + i * .024);
      final y = base.dy - h + (i + 1) * h / 6;
      path.lineTo(base.dx + w, y);
      path.lineTo(base.dx + w * .40, y - h * .025);
    }
    for (var i = 5; i >= 1; i--) {
      final w = h * (.035 + i * .024);
      final y = base.dy - h + (i + 1) * h / 6;
      path.lineTo(base.dx - w * .40, y - h * .025);
      path.lineTo(base.dx - w, y);
    }
    canvas.drawPath(path..close(), paint);
  }

  void _orbit(Canvas canvas) {
    final c = colors;
    final violet = c.dark ? const Color(0xff675de2) : const Color(0xff9580e9);
    canvas.drawRect(
      _masthead,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(.54, -.24),
          radius: 1.35,
          colors: [
            violet.withValues(alpha: c.dark ? .72 : .38),
            violet.withValues(alpha: 0),
          ],
        ).createShader(_masthead),
    );

    final star = Paint();
    final random = math.Random(39);
    for (var i = 0; i < (miniature ? 14 : 48); i++) {
      star.color = c.accent.withValues(alpha: .16 + random.nextDouble() * .44);
      canvas.drawCircle(
        Offset(153 + random.nextDouble() * 222, random.nextDouble() * 77),
        .35 + random.nextDouble() * .5,
        star,
      );
    }
    for (final (x, y, r) in [
      (179.0, 43.0, 2.8),
      (232.0, 18.0, 4.0),
      (344.0, 60.0, 3.4),
      (359.0, 13.0, 2.6),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(x, y - r)
          ..quadraticBezierTo(x, y, x + r, y)
          ..quadraticBezierTo(x, y, x, y + r)
          ..quadraticBezierTo(x, y, x - r, y)
          ..quadraticBezierTo(x, y, x, y - r),
        star..color = c.accent,
      );
    }

    canvas.save();
    canvas.translate(287, 39);
    canvas.rotate(-.30);
    const gold = Color(0xffffbc83);
    const lavender = Color(0xffd6c6ff);
    final stroke = Paint()..style = PaintingStyle.stroke;
    Rect ring(double r) =>
        Rect.fromCenter(center: Offset.zero, width: r * 2, height: r * .48);
    for (final r in [67.0, 96.0, 133.0]) {
      canvas.drawOval(
        ring(r),
        stroke
          ..strokeWidth = .72
          ..color = c.accent.withValues(alpha: c.dark ? .43 : .27),
      );
    }
    canvas.drawCircle(const Offset(-96, 0), 4, Paint()..color = gold);
    canvas.drawCircle(const Offset(61, 6.6), 2.8, Paint()..color = c.accent);

    // 先画背面的环，行星遮住远端，前弧再绕回球面。
    void rings(double start) {
      for (final r in [39.0, 42.0, 46.0]) {
        canvas.drawArc(
          ring(r),
          start,
          math.pi,
          false,
          stroke
            ..strokeWidth = r == 42 ? 2.6 : .9
            ..color = r == 42 ? gold : lavender,
        );
      }
    }

    rings(math.pi);
    const planet = Rect.fromLTWH(-26, -26, 52, 52);
    canvas.drawOval(
      planet,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-.63, -.76),
          radius: 1.04,
          colors: [
            Color(0xffffedc5),
            Color(0xfff89c95),
            Color(0xff9b72cf),
            Color(0xff433686),
            Color(0xff252052),
          ],
          stops: [0, .31, .60, .86, 1],
        ).createShader(planet),
    );
    rings(0);
    canvas.restore();
  }

  void _ticket(Canvas canvas, double height) {
    // 直接用底色调出印花色，避免细线交叠处累积透明度，盖住标题和编号。
    final line = Paint()
      ..color = colors.mix(colors.accent, colors.paper, miniature ? .36 : .15)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    // 长标题只移动花纹的圆心，不改变印花的水平和垂直比例。
    canvas.translate(width - 44, height / 2);
    const count = 42;
    for (var i = 0; i < count; i++) {
      canvas.rotate(math.pi / count);
      canvas.drawOval(const Rect.fromLTRB(-87, -36, 87, 36), line);
    }
  }

  @override
  bool shouldRepaint(ShareCoverPainter old) =>
      old.colors.layout != colors.layout ||
      old.colors.palette != colors.palette ||
      old.miniature != miniature;
}

/// 一次绘制整行撕口和虚线，避免每个楼层都布局一排短线组件。
class ShareTicketDividerPainter extends CustomPainter {
  const ShareTicketDividerPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final r = size.height / 2;
    for (final x in [0.0, size.width]) {
      canvas.drawArc(
        Rect.fromCircle(center: Offset(x, r), radius: r),
        x == 0 ? -math.pi / 2 : math.pi / 2,
        math.pi,
        true,
        paint,
      );
    }
    paint
      ..color = color.withValues(alpha: .55)
      ..strokeWidth = 1;
    for (var x = r + 5; x + 6 <= size.width - r; x += 11) {
      canvas.drawLine(Offset(x, r), Offset(x + 6, r), paint);
    }
  }

  @override
  bool shouldRepaint(ShareTicketDividerPainter old) => old.color != color;
}

/// 纸张底纹和胶片齿孔随实际内容高度延伸，不对正文做裁切。
class SharePaperPainter extends CustomPainter {
  const SharePaperPainter(this.colors);
  final SharePosterColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    final c = colors;
    final paint = Paint();
    final w = size.width;
    final h = size.height;
    if (c.layout == ShareImageLayout.notebook) {
      paint
        ..color = c.accent.withValues(alpha: .10)
        ..strokeWidth = .7;
      for (var x = 38.0; x < w; x += 18) {
        canvas.drawLine(Offset(x, 0), Offset(x, h), paint);
      }
      for (var y = 0.0; y < h; y += 18) {
        canvas.drawLine(Offset(27, y), Offset(w, y), paint);
      }
      canvas.drawLine(
        const Offset(38, 0),
        Offset(38, h),
        paint
          ..color = const Color(0x60cb5551)
          ..strokeWidth = 1,
      );
      for (var y = 20.0; y < h - 6; y += 32) {
        canvas.drawCircle(
          Offset(17, y),
          5.4,
          paint..color = c.ink.withValues(alpha: .66),
        );
        canvas.drawLine(
          Offset(0, y + 1),
          Offset(17, y),
          paint
            ..strokeWidth = 4.8
            ..color = c.muted
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawLine(
          Offset(0, y),
          Offset(17, y - 1),
          paint
            ..strokeWidth = 1.5
            ..color = c.paper.withValues(alpha: .8),
        );
      }
    } else if (c.layout == ShareImageLayout.film) {
      for (var y = 8.0; y < h - 8; y += 17) {
        for (final x in [5.0, w - 14]) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, y, 9, 6),
              UiShapes.current.radius(1.5),
            ),
            paint..color = c.ink.withValues(alpha: .72),
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(SharePaperPainter old) =>
      colors.layout != old.colors.layout ||
      colors.palette != old.colors.palette;
}
