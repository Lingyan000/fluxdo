import 'package:flutter/widgets.dart';

/// 基础控件的动作图形。应用可整体接入自己的图标，独立控件无需字体资源。
enum FluxGlyphKind {
  back,
  close,
  check,
  chevronDown,
  unfold,
  chevronLeft,
  chevronRight,
  more,
}

class FluxGlyphTheme extends InheritedTheme {
  const FluxGlyphTheme({
    super.key,
    required this.builder,
    required super.child,
  });

  /// 返回的图标从 [IconTheme] 读取尺寸、颜色和填充。
  final Widget Function(FluxGlyphKind kind) builder;

  @override
  bool updateShouldNotify(FluxGlyphTheme oldWidget) =>
      builder != oldWidget.builder;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      FluxGlyphTheme(builder: builder, child: child);
}

class FluxGlyph extends StatelessWidget {
  const FluxGlyph(this.kind, {super.key, this.size, this.color});

  final FluxGlyphKind kind;
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final host = context.dependOnInheritedWidgetOfExactType<FluxGlyphTheme>();
    if (host != null) {
      final glyph = host.builder(kind);
      if (size == null && color == null) return glyph;
      return IconTheme.merge(
        data: IconThemeData(size: size, color: color),
        child: glyph,
      );
    }
    final theme = IconTheme.of(context);
    final ink = color ?? theme.color!;
    return SizedBox.square(
      dimension: size ?? theme.size ?? 24,
      child: CustomPaint(
        painter: _GlyphPainter(
          kind,
          ink.withValues(alpha: ink.a * (theme.opacity ?? 1)),
          Directionality.of(context),
        ),
      ),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.kind, this.color, this.direction);
  final FluxGlyphKind kind;
  final Color color;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final unit = size.shortestSide / 24;
    canvas.save();
    canvas.translate(
      (size.width - unit * 24) / 2,
      (size.height - unit * 24) / 2,
    );
    canvas.scale(unit);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    void chevron(
      double x1,
      double y1,
      double x2,
      double y2,
      double x3,
      double y3,
    ) {
      canvas.drawPath(
        Path()
          ..moveTo(x1, y1)
          ..lineTo(x2, y2)
          ..lineTo(x3, y3),
        paint,
      );
    }

    switch (kind) {
      case FluxGlyphKind.close:
        canvas.drawLine(const Offset(6, 6), const Offset(18, 18), paint);
        canvas.drawLine(const Offset(6, 18), const Offset(18, 6), paint);
      case FluxGlyphKind.back:
        final x = direction == TextDirection.ltr ? 5.0 : 19.0;
        chevron(12, 5, x, 12, 12, 19);
        canvas.drawLine(Offset(x, 12), Offset(24 - x, 12), paint);
      case FluxGlyphKind.check:
        chevron(4, 12, 10, 18, 20, 6);
      case FluxGlyphKind.chevronDown:
        chevron(6, 9, 12, 15, 18, 9);
      case FluxGlyphKind.unfold:
        chevron(7, 9, 12, 4, 17, 9);
        chevron(7, 15, 12, 20, 17, 15);
      case FluxGlyphKind.chevronLeft:
        chevron(15, 6, 9, 12, 15, 18);
      case FluxGlyphKind.chevronRight:
        chevron(9, 6, 15, 12, 9, 18);
      case FluxGlyphKind.more:
        paint.style = PaintingStyle.fill;
        for (final y in const [5.0, 12.0, 19.0]) {
          canvas.drawCircle(Offset(12, y), 1.65, paint);
        }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlyphPainter oldDelegate) =>
      kind != oldDelegate.kind ||
      color != oldDelegate.color ||
      direction != oldDelegate.direction;
}
