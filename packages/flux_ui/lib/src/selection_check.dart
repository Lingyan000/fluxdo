import 'package:flutter/painting.dart';

/// 共用的勾形。普通标记整体显现，复选框可独立控制笔画终点和半选横线。
void paintSelectionCheck(
  Canvas canvas,
  Rect rect,
  Color color, {
  double end = 1,
  double mixed = 0,
}) {
  if (end <= 0 || color.a == 0 || rect.isEmpty) return;
  final w = rect.width;
  final h = rect.height;
  Offset point(double x, double y) =>
      rect.topLeft + Offset(x * w, (.5 + (y - .5) * (1 - mixed)) * h);
  final start = point(.15, .51);
  final turn = point(.4 + .1 * mixed, .75);
  final last = point(.85, .23);
  final path = Path()..moveTo(start.dx, start.dy);
  if (end > 1 / 3) path.lineTo(turn.dx, turn.dy);
  final tip = end <= 1 / 3
      ? Offset.lerp(start, turn, end * 3)!
      : Offset.lerp(turn, last, (end * 3 - 1) / 2)!;
  canvas.drawPath(
    path..lineTo(tip.dx, tip.dy),
    Paint()
      ..color = color
      ..strokeWidth = w * .12
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke,
  );
}
