import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 详情栏尚未选择内容时，示意从列表中选择一行。说明文字由外层提供。
class AppSelectionGuide extends StatelessWidget {
  const AppSelectionGuide({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: CustomPaint(
        size: const Size(152, 106),
        painter: _SelectionGuidePainter(
          theme.colors,
          theme.shapes,
          Directionality.of(context),
        ),
      ),
    );
  }
}

class _SelectionGuidePainter extends CustomPainter {
  const _SelectionGuidePainter(this.colors, this.shapes, this.direction);

  final FluxColors colors;
  final FluxShapes shapes;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    final surface = colors.surface;
    Color ink(double t) => Color.lerp(surface, colors.secondary, t)!;
    Color accent(double t) => Color.lerp(surface, colors.accent, t)!;
    Paint fill(Color color) => Paint()..color = color;
    Paint stroke(Color color, double width) => fill(color)
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeJoin = StrokeJoin.round;

    void textLine(
      double x,
      double y,
      double width,
      double height,
      Color color,
    ) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, width, height),
          shapes.radius(height / 2),
        ),
        fill(color),
      );
    }

    canvas.save();
    if (direction == TextDirection.rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    final window = RRect.fromRectAndRadius(
      const Rect.fromLTWH(19, 9, 122, 85),
      shapes.radius(14),
    );
    canvas
      ..drawRRect(window, fill(ink(.058)))
      ..drawRRect(window, stroke(ink(.27), 1.7))
      ..drawLine(
        const Offset(74, 10),
        const Offset(74, 93),
        stroke(ink(.21), 1.45),
      );

    // 其余列表项和详情内容退到背景中。
    for (final (y, width) in const [(27.5, 21.0), (75.5, 16.0)]) {
      canvas.drawCircle(Offset(34, y), 4.3, fill(ink(.33)));
      textLine(43, y - 1.9, width, 3.8, ink(.29));
    }
    textLine(85, 23, 28, 5.3, ink(.33));
    for (final (i, width) in const [44.0, 36.0, 41.0, 26.0].indexed) {
      textLine(85, 37.0 + 10 * i, width, 3.8, ink(.19));
    }

    final row = RRect.fromRectAndRadius(
      const Rect.fromLTWH(8, 38.5, 64, 26),
      shapes.radius(8),
    );
    canvas
      ..drawRRect(row, stroke(surface, 5))
      ..drawRRect(row, fill(accent(.31)))
      ..drawRRect(row, stroke(accent(.78), 1.4))
      ..drawCircle(const Offset(20.5, 51.5), 5.1, fill(accent(.98)));
    textLine(31, 49.2, 28, 4.6, accent(.96));

    final cursor = Path()
      ..moveTo(0, 1)
      ..quadraticBezierTo(-.45, -1.5, 1.8, -.4)
      ..lineTo(22.2, 11.25)
      ..quadraticBezierTo(24, 12.65, 21.85, 13.4)
      ..lineTo(13.4, 15.3)
      ..lineTo(9.4, 23.65)
      ..quadraticBezierTo(8.2, 25.9, 7.1, 23.3)
      ..close();
    canvas
      ..translate(49, 55)
      ..rotate(-.09)
      ..drawPath(cursor, stroke(surface, 5.3))
      ..drawPath(cursor, fill(colors.accent))
      ..restore();
  }

  @override
  bool shouldRepaint(_SelectionGuidePainter oldDelegate) =>
      colors != oldDelegate.colors ||
      shapes != oldDelegate.shapes ||
      direction != oldDelegate.direction;
}
