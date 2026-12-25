// 自绘图标的画布与线宽见 docs/icon-guidelines.md §画法与尺寸。
// 画笔按实际尺寸缩放路径，strokeWidth 以 AppIcon 传入的默认值 2.0 为基准。
import 'dart:math' as math;
import 'dart:ui' as ui show PathOperation;

import 'package:material_ui/material_ui.dart';

part 'icon_glyph.dart';
part 'navigation_icon_painter.dart';
part 'settings_glyphs.dart';
part 'editor_glyphs.dart';
part 'content_glyphs.dart';
part 'interface_glyphs.dart';
part 'media_glyphs.dart';
part 'control_glyphs.dart';
part 'integration_glyphs.dart';
part 'community_glyphs.dart';
part 'editing_glyphs.dart';

/// 动态照片：同心圆与点状外环，实心圆心表示正在播放。
class LivePhotoPainter extends CustomPainter {
  const LivePhotoPainter({
    required this.color,
    required this.fill,
    required this.strokeWidth,
  });

  final Color color;
  final double fill;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 24;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth * .75;
    canvas.drawCircle(Offset.zero, 6.8, stroke);
    canvas.drawCircle(Offset.zero, 3, stroke);
    final dot = Paint()..color = color;
    for (var i = 0; i < 24; i++) {
      final angle = i * math.pi / 12;
      canvas.drawCircle(
        Offset(math.cos(angle), math.sin(angle)) * 10.2,
        strokeWidth * .4,
        dot,
      );
    }
    if (fill > 0) {
      canvas.drawCircle(Offset.zero, 2.4 * fill.clamp(0, 1), dot);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant LivePhotoPainter oldDelegate) =>
      color != oldDelegate.color ||
      fill != oldDelegate.fill ||
      strokeWidth != oldDelegate.strokeWidth;
}

/// 对称的摊开书本；中间书脊和左右书页使用同一套线宽。
class OpenBookPainter extends CustomPainter {
  const OpenBookPainter({required this.color, required this.strokeWidth});
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 24;
    canvas.save();
    canvas.translate(
      (size.width - 24 * scale) / 2,
      (size.height - 24 * scale) / 2,
    );
    canvas.scale(scale);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final pages = Path()
      ..moveTo(12, 7)
      ..cubicTo(12, 4.8, 10.2, 3, 8, 3)
      ..lineTo(3, 3)
      ..quadraticBezierTo(2, 3, 2, 4)
      ..lineTo(2, 17)
      ..quadraticBezierTo(2, 18, 3, 18)
      ..lineTo(8, 18)
      ..cubicTo(10.2, 18, 12, 19, 12, 21)
      ..cubicTo(12, 19, 13.8, 18, 16, 18)
      ..lineTo(21, 18)
      ..quadraticBezierTo(22, 18, 22, 17)
      ..lineTo(22, 4)
      ..quadraticBezierTo(22, 3, 21, 3)
      ..lineTo(16, 3)
      ..cubicTo(13.8, 3, 12, 4.8, 12, 7)
      ..lineTo(12, 21);
    canvas.drawPath(pages, stroke);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant OpenBookPainter oldDelegate) =>
      color != oldDelegate.color || strokeWidth != oldDelegate.strokeWidth;
}

/// 朝右上方的纸飞机；折线与飞行动画使用同一个方向。
class PaperPlanePainter extends CustomPainter {
  const PaperPlanePainter({required this.color, required this.strokeWidth});
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 24;
    canvas.save();
    canvas.translate(
      (size.width - 24 * scale) / 2,
      (size.height - 24 * scale) / 2,
    );
    canvas.scale(scale);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final plane = Path()
      ..moveTo(21, 3)
      ..lineTo(14, 21)
      ..lineTo(10.5, 13.5)
      ..lineTo(3, 10)
      ..close()
      ..moveTo(10.5, 13.5)
      ..lineTo(21, 3);
    canvas.drawPath(plane, stroke);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant PaperPlanePainter oldDelegate) =>
      color != oldDelegate.color || strokeWidth != oldDelegate.strokeWidth;
}

/// 文本框与省略号：文字内容的操作菜单，保持线框以匹配操作类图标。
class ContentActionsPainter extends CustomPainter {
  const ContentActionsPainter({required this.color, required this.strokeWidth});

  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 24;
    canvas.save();
    canvas.translate(
      (size.width - 24 * scale) / 2,
      (size.height - 24 * scale) / 2,
    );
    canvas.scale(scale);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()
      ..moveTo(8, 21)
      ..lineTo(6.5, 21)
      ..quadraticBezierTo(4, 21, 4, 18.5)
      ..lineTo(4, 5.5)
      ..quadraticBezierTo(4, 3, 6.5, 3)
      ..lineTo(17.5, 3)
      ..quadraticBezierTo(20, 3, 20, 5.5)
      ..lineTo(20, 12.5)
      ..moveTo(7.5, 8)
      ..lineTo(16.5, 8)
      ..moveTo(7.5, 12)
      ..lineTo(13.5, 12);
    canvas.drawPath(path, stroke);
    final dot = Paint()..color = color;
    for (final x in [11.5, 15.5, 19.5]) {
      canvas.drawCircle(Offset(x, 19.5), strokeWidth * .55, dot);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant ContentActionsPainter oldDelegate) =>
      color != oldDelegate.color || strokeWidth != oldDelegate.strokeWidth;
}

/// 表情标签复用工具栏笑脸，选中后圆内的五官透出标签底色。
class SmileyPainter extends _GlyphPainter {
  SmileyPainter({
    required Color color,
    required double fill,
    required double strokeWidth,
  }) : super(SettingsGlyph.smile, color, fill, strokeWidth);
}

/// 叠片和折角表示贴纸，五官直接画在前片上，给小尺寸留出空间。
class StickerPainter extends _GlyphPainter {
  StickerPainter({
    required Color color,
    required double fill,
    required double strokeWidth,
  }) : super(_sticker, color, fill, strokeWidth);

  static final _sticker = IconGlyph._(
    Path()
      ..moveTo(8.44, 5.48)
      ..lineTo(16.65, 5.48)
      ..quadraticBezierTo(17.36, 5.48, 17.96, 6.08)
      ..lineTo(21.12, 9.24)
      ..quadraticBezierTo(21.72, 9.84, 21.72, 10.55)
      ..lineTo(21.72, 18.78)
      ..quadraticBezierTo(21.72, 21.72, 18.78, 21.72)
      ..lineTo(8.44, 21.72)
      ..quadraticBezierTo(5.48, 21.72, 5.48, 18.78)
      ..lineTo(5.48, 8.44)
      ..quadraticBezierTo(5.48, 5.48, 8.44, 5.48)
      ..close(),
    stroke: 1.63,
    line: Path()
      ..moveTo(2.16, 15.61)
      ..lineTo(2.16, 5.16)
      ..quadraticBezierTo(2.16, 2.16, 5.16, 2.16)
      ..lineTo(14.37, 2.16),
    lineWeight: 1.6,
    selectedLineWeight: 1.6,
    detail: Path()
      ..moveTo(16.84, 5.7)
      ..lineTo(16.84, 8.57)
      ..quadraticBezierTo(16.84, 10.27, 18.55, 10.27)
      ..lineTo(21.4, 10.27)
      ..moveTo(10.6, 12.49)
      ..lineTo(10.6, 12.76)
      ..moveTo(15.9, 12.49)
      ..lineTo(15.9, 12.76)
      ..moveTo(10.23, 16.09)
      ..cubicTo(11.53, 18.45, 15.05, 18.45, 16.37, 16.09),
    inside: 1.58,
  );
}
