part of 'gallery.dart';

/// 使用示例的弹簧参数，展示从静止到目标的第一秒。慢放只影响播放速度。
class _ResponseChart extends StatelessWidget {
  const _ResponseChart({required this.damping, required this.stiffness});
  final double damping;
  final double stiffness;

  @override
  Widget build(BuildContext context) {
    final l = Translations.of(context);
    final theme = FluxTheme.of(context);
    final spring = FluxSpring(dampingRatio: damping, stiffness: stiffness);
    final simulation = SpringSimulation(
      spring.description,
      0,
      1,
      0,
      snapToEnd: true,
    );
    final points = [for (var i = 0; i <= 200; i++) simulation.x(i / 200)];
    final peak = points.reduce(math.max);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colors.panel,
        borderRadius: theme.shapes.borderRadius(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            children: [
              Text(l.gallery_response, style: theme.text.label),
              Text(
                '${l.gallery_peak}  ${(peak * 100).toStringAsFixed(1)}%',
                style: theme.text.label.copyWith(color: theme.colors.accent),
              ),
            ],
          ),
          const SizedBox(height: 8),
          RepaintBoundary(
            child: CustomPaint(
              size: const Size.fromHeight(112),
              painter: _ResponsePainter(
                points,
                damping,
                stiffness,
                theme.colors.accent,
                theme.colors.border,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final ms in [0, 500, 1000])
                Text(
                  '$ms ms',
                  style: theme.text.detail.copyWith(
                    color: theme.colors.secondary,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ResponsePainter extends CustomPainter {
  const _ResponsePainter(
    this.points,
    this.damping,
    this.stiffness,
    this.ink,
    this.grid,
  );
  final List<double> points;
  final double damping;
  final double stiffness;
  final Color ink;
  final Color grid;

  @override
  void paint(Canvas canvas, Size size) {
    // 各档使用同一坐标范围，给最小阻尼下的过冲留出空间。
    double y(double value) => (1 - value / 1.6) * size.height;
    final guide = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final value in [0.0, 1.0]) {
      canvas.drawLine(Offset(0, y(value)), Offset(size.width, y(value)), guide);
    }
    for (var i = 1; i < 4; i++) {
      final x = size.width * i / 4;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), guide);
    }
    final path = Path()..moveTo(0, size.height);
    for (var i = 1; i < points.length; i++) {
      path.lineTo(i * size.width / (points.length - 1), y(points[i]));
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..color = ink,
    );
    path
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = ink.withValues(alpha: .09));
  }

  @override
  bool shouldRepaint(_ResponsePainter old) =>
      old.damping != damping ||
      old.stiffness != stiffness ||
      old.ink != ink ||
      old.grid != grid;
}
