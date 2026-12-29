import 'package:flutter/widgets.dart';

/// 复用播放器状态动画。两块图形分别插值，播放与暂停切换时始终保持轮廓中心。
class AppPlaybackIcon extends StatelessWidget {
  const AppPlaybackIcon({super.key, required this.progress});
  final Animation<double> progress;

  @override
  Widget build(BuildContext context) {
    final icon = IconTheme.of(context);
    final color = icon.color ?? DefaultTextStyle.of(context).style.color;
    return SizedBox.square(
      dimension: icon.size ?? 24,
      child: color == null
          ? null
          : CustomPaint(
              painter: _PlaybackPainter(
                progress,
                color.withValues(alpha: color.a * (icon.opacity ?? 1)),
              ),
            ),
    );
  }
}

class _PlaybackPainter extends CustomPainter {
  _PlaybackPainter(this.animation, this.color) : super(repaint: animation);
  final Animation<double> animation;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final t = Curves.easeInOutCubic.transform(animation.value.clamp(0.0, 1.0));
    final scale = size.shortestSide / 24;
    canvas.save();
    canvas.translate(
      (size.width - size.shortestSide) / 2,
      (size.height - size.shortestSide) / 2,
    );
    canvas.scale(scale, scale);
    final ink = Paint()..color = color;
    final x = 6 - t;
    final left = 13 - 3 * t;
    final right = 13 + t;
    final edge = 20 - t;
    final h = 4 + 4 * t;
    final a = Path()
      ..moveTo(x, 4)
      ..lineTo(left, 12 - h)
      ..lineTo(left, 12 + h)
      ..lineTo(x, 20)
      ..close();
    final b = Path()
      ..moveTo(right, 12 - h)
      ..lineTo(edge, 12 - 8 * t)
      ..lineTo(edge, 12 + 8 * t)
      ..lineTo(right, 12 + h)
      ..close();
    canvas.drawPath(a, ink);
    canvas.drawPath(b, ink);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PlaybackPainter oldDelegate) =>
      oldDelegate.animation != animation || oldDelegate.color != color;
}
