part of 'theme_decor.dart';

/// 业务图标始终在中心，静态纹理留在两侧，分栏的图标稍大、颜色更柔和。
class ThemeEmptyIcon extends StatelessWidget {
  const ThemeEmptyIcon({
    super.key,
    required this.scene,
    required this.icon,
    required this.detail,
  });

  final ThemeScene scene;
  final Object icon;
  final bool detail;

  @override
  Widget build(BuildContext context) {
    final scheme = FluxTheme.of(context).colorScheme;
    // 保留字体图标的字形种子。自绘图标按场景和分栏位置固定星点分布。
    final seed = switch (icon) {
      IconData data => data.codePoint,
      AppFontIcon(:final data) => data.codePoint,
      _ => scene.index * 2 + (detail ? 1 : 0),
    };
    final accent = context.emphasis.accent;
    final ink = detail
        ? Color.lerp(scheme.onSurfaceVariant, accent, .48)!
        : Color.lerp(scheme.onSurface, accent, .8)!;
    final gradient = LinearGradient(
      begin: const Alignment(-.46, -1),
      end: const Alignment(.46, 1),
      colors: [
        scheme.onSurface,
        ink,
        Color.lerp(scheme.onSurfaceVariant, accent, .7)!,
      ],
    );
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox(
        width: detail ? 164 : 148,
        height: detail ? 88 : 78,
        child: CustomPaint(
          painter: _EmptyMotif(scene, accent, seed),
          child: Center(
            child: ShaderMask(
              blendMode: BlendMode.srcIn,
              shaderCallback: gradient.createShader,
              child: IconTheme.merge(
                data: const IconThemeData(weight: 300),
                child: AppIcon(icon, size: detail ? 60 : 52, color: ink),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyMotif extends CustomPainter {
  const _EmptyMotif(this.scene, this.color, this.seed);

  final ThemeScene scene;
  final Color color;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(size.width / 138);
    canvas.save();
    canvas.scale(1, .58);
    const glow = Rect.fromLTRB(-62, -62, 62, 62);
    canvas.drawOval(
      glow,
      Paint()
        ..shader = RadialGradient(
          colors: [color.withValues(alpha: .10), color.withValues(alpha: 0)],
        ).createShader(glow),
    );
    canvas.restore();

    final pen = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final fill = Paint();
    void line(Path path, double alpha, [double width = 1]) {
      canvas.drawPath(
        path,
        pen
          ..color = color.withValues(alpha: alpha)
          ..strokeWidth = width,
      );
    }

    void dot(double x, double y, double radius, double alpha) =>
        canvas.drawCircle(
          Offset(x, y),
          radius,
          fill..color = color.withValues(alpha: alpha),
        );
    void star(double x, double y, double radius, double alpha) => _drawStar(
      canvas,
      x,
      y,
      radius,
      fill..color = color.withValues(alpha: alpha),
    );

    void rays(double x, double y, double r, int count, {double maxY = 1}) {
      final center = Offset(x, y);
      for (var i = 0; i < count; i++) {
        final direction = Offset.fromDirection((i + .5) * 2 * math.pi / count);
        if (direction.dy > maxY) continue;
        canvas.drawLine(
          center + direction * (r * .36),
          center + direction * (i.isEven ? r : r * .78),
          pen
            ..strokeWidth = 1.1
            ..color = color.withValues(alpha: i.isEven ? .92 : .52),
        );
      }
    }

    switch (scene) {
      case ThemeScene.galaxy:
        // 重建或切换明暗时星点保持原位。
        canvas.rotate((seed % 9 - 4) * .025);
        if (seed.isEven) {
          line(
            Path()
              ..moveTo(-52, 12)
              ..quadraticBezierTo(-48, 6, -30, 1)
              ..moveTo(-45, 13)
              ..quadraticBezierTo(-40, 10, -36, 9),
            .26,
          );
        } else {
          line(
            Path()
              ..moveTo(-52, 4)
              ..quadraticBezierTo(-44, 8, -31, -2),
            .24,
          );
        }
        line(
          Path()
            ..moveTo(26, -11)
            ..quadraticBezierTo(38, -16, 50, -15),
          .31,
          .9,
        );
        star(31 + seed % 3 * 3.4, -14, 4.8, .99);
        star(-37, seed.isEven ? 12 : -8, 3.25, .86);
        dot(-31, -15, .94, .58);
        dot(-46, seed.isEven ? -7 : 11, 1.28, .72);
        dot(46, -5, .88, .62);
        dot(31, 10, 1.13, .6);
        dot(-24, 24, .76, .45);
        dot(54, -19, .7, .38);
      case ThemeScene.cumulus:
        line(
          Path()
            ..moveTo(-55, 12)
            ..cubicTo(-43, 13, -43, 1, -28, 7)
            ..moveTo(-50, 16)
            ..cubicTo(-39, 15, -39, 9, -31, 11)
            ..moveTo(28, -8)
            ..cubicTo(36, -6, 40, -17, 51, -13),
          .57,
          1.15,
        );
        line(
          Path()
            ..moveTo(29, -4)
            ..cubicTo(39, -1, 43, -14, 57, -8)
            ..moveTo(30, 13)
            ..quadraticBezierTo(39, 7, 45, 10),
          .33,
        );
        dot(-35, -11, 1.32, .63);
        dot(44, -20, .95, .78);
      case ThemeScene.spring:
        rays(37, -12, 9, 14, maxY: .72);
        rays(-36, 12, 5.7, 10);
        dot(-43, -10, 1.2, .48);
        dot(48, -20, .91, .8);
        dot(44, 7, 1, .53);
        dot(-27, 20, .8, .54);
      case ThemeScene.midautumn:
        const moon = Rect.fromLTRB(-33, -33, 33, 33);
        line(
          Path()
            ..addArc(moon, 2.48, 1.91)
            ..addArc(moon, -.92, 1.16)
            ..addArc(moon, .98, 1.29),
          .24,
        );
        line(
          Path()
            ..addArc(moon, 2.84, 1.2)
            ..addArc(moon, -.36, .69),
          .69,
          1.2,
        );
        line(
          Path()
            ..moveTo(-50, 13)
            ..quadraticBezierTo(-46, 11, -42, 13)
            ..quadraticBezierTo(-38, 15, -29, 13)
            ..moveTo(-44, 17)
            ..lineTo(-37, 17)
            ..moveTo(30, -7)
            ..lineTo(43, -7),
          .51,
        );
        star(28, -17, 3.8, .96);
        dot(-43, -9, 1.2, .7);
        dot(40, 6, 1.16, .74);
      case ThemeScene.qixi:
        star(36, -14, 5.7, 1);
        star(-37, 10, 4.7, .98);
        dot(46, -12, .9, .87);
        dot(-46, 3, .9, .67);
        line(
          Path()
            ..moveTo(-51, 9)
            ..quadraticBezierTo(-45, 15, -28, 18)
            ..moveTo(28, -19)
            ..quadraticBezierTo(44, -22, 52, -13),
          .36,
          .84,
        );
      case ThemeScene.winter:
        rays(37, -13, 7, 6);
        line(
          Path()
            ..moveTo(32, -18)
            ..lineTo(34, -17)
            ..lineTo(34, -20)
            ..moveTo(42, -18)
            ..lineTo(40, -17)
            ..lineTo(40, -20)
            ..moveTo(-47, 15)
            ..lineTo(-32, 15)
            ..moveTo(-38, 19)
            ..lineTo(-28, 19),
          .44,
        );
        dot(-35, 9, 1.63, .8);
        dot(-45, -10, 1.12, .5);
        dot(32, 13, 1.15, .55);
        dot(50, -6, 1, .63);
      case ThemeScene.dragonboat:
        line(
          Path()
            ..moveTo(30, -8)
            ..quadraticBezierTo(32, -19, 46, -20)
            ..quadraticBezierTo(41, -8, 30, -8)
            ..moveTo(29, -6)
            ..lineTo(38, -14),
          .78,
          1.1,
        );
        line(
          Path()
            ..moveTo(-51, 11)
            ..quadraticBezierTo(-47, 7, -43, 11)
            ..quadraticBezierTo(-39, 15, -35, 11)
            ..quadraticBezierTo(-31, 7, -27, 11)
            ..moveTo(-43, 16)
            ..quadraticBezierTo(-39, 12, -35, 16)
            ..quadraticBezierTo(-31, 20, -27, 16)
            ..moveTo(33, 13)
            ..quadraticBezierTo(37, 9, 41, 13)
            ..quadraticBezierTo(45, 17, 49, 13),
          .48,
        );
      case ThemeScene.lantern:
        line(
          Path()
            ..moveTo(38, -22)
            ..lineTo(38, -18)
            ..moveTo(35, -18)
            ..lineTo(41, -18)
            ..moveTo(35, -7)
            ..lineTo(41, -7)
            ..moveTo(38, -6)
            ..lineTo(38, -2)
            ..moveTo(35, -18)
            ..cubicTo(27, -16, 27, -8, 35, -7)
            ..moveTo(41, -18)
            ..cubicTo(49, -16, 49, -8, 41, -7)
            ..moveTo(36, -17)
            ..quadraticBezierTo(33, -12, 36, -8)
            ..moveTo(40, -17)
            ..quadraticBezierTo(43, -12, 40, -8),
          .8,
        );
        star(-38, 10, 4, .94);
        dot(-48, -5, 1.3, .66);
        dot(47, 8, 1, .64);
        line(
          Path()
            ..moveTo(-45, 16)
            ..lineTo(-32, 16),
          .36,
        );
      case ThemeScene.chongyang:
        line(
          Path()
            ..moveTo(-54, 12)
            ..lineTo(-45, 2)
            ..lineTo(-38, 10)
            ..lineTo(-32, 5)
            ..lineTo(-27, 11)
            ..moveTo(-45, 15)
            ..lineTo(-31, 15)
            ..moveTo(29, -4)
            ..lineTo(36, -12)
            ..lineTo(45, -4)
            ..lineTo(49, -9)
            ..lineTo(55, -4),
          .60,
          1.12,
        );
        dot(44, -16, 2.7, .68);
      case ThemeScene.laba:
        line(
          Path()
            ..moveTo(32, 0)
            ..cubicTo(40, -5, 27, -9, 36, -15)
            ..moveTo(41, -2)
            ..cubicTo(47, -6, 38, -9, 44, -13)
            ..moveTo(-49, 11)
            ..quadraticBezierTo(-39, 20, -29, 11)
            ..moveTo(-42, 17)
            ..lineTo(-36, 17),
          .65,
          1.05,
        );
        dot(47, 8, 1.3, .59);
        dot(-35, -6, 1, .6);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_EmptyMotif oldDelegate) =>
      oldDelegate.scene != scene ||
      oldDelegate.color != color ||
      oldDelegate.seed != seed;
}
