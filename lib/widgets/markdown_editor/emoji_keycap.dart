import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 顶部显示放大图和名称，窄端始终盖住按下的原格。边缘只平移宽端。
class EmojiKeycap extends StatelessWidget {
  const EmojiKeycap({
    super.key,
    required this.anchor,
    required this.overlaySize,
    required this.name,
    required this.image,
  });

  final Rect anchor;
  final Size overlaySize;
  final String name;
  final Widget image;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final safe = MediaQuery.paddingOf(context);
    final style = theme.text.detail.copyWith(
      color: colors.onSurfaceVariant,
      fontSize: 13,
      height: 1.2,
    );
    final measure = TextPainter(
      text: TextSpan(text: name, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final textWidth = measure.width;
    final textHeight = measure.height;
    measure.dispose();

    final available = overlaySize.width - safe.horizontal - 8;
    if (available < 60) return const SizedBox.shrink();
    final stem = anchor.width.clamp(32.0, 38.0);
    final width = math.min(available, (textWidth + 20).clamp(62.0, 102.0));
    final left = (anchor.center.dx - width / 2).clamp(
      safe.left + 4,
      overlaySize.width - safe.right - width - 4,
    );
    final center = (anchor.center.dx - left).clamp(stem / 2, width - stem / 2);
    final head = 52 + textHeight;
    const neck = 21.0;
    final height = head + neck + anchor.height;
    final below = anchor.top - head - neck < safe.top + 4;
    final top = below ? anchor.top : anchor.bottom - height;
    if (top < 0 || top + height > overlaySize.height) {
      return const SizedBox.shrink();
    }

    final body = CustomPaint(
      painter: _KeycapPainter(
        stemCenter: center,
        stemWidth: stem,
        shoulder: head,
        neck: neck,
        below: below,
        radius: context.shapes.radius(15).x,
        fill: theme.brightness == Brightness.dark
            ? colors.surfaceContainerHighest
            : colors.surfaceContainerLowest,
        border: colors.outlineVariant.withValues(alpha: .68),
        shadow: colors.shadow.withValues(alpha: .16),
      ),
      child: Align(
        alignment: below ? Alignment.bottomCenter : Alignment.topCenter,
        child: SizedBox(
          height: head,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox.square(dimension: 41, child: image),
              const SizedBox(height: 2),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  name,
                  style: style,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final pivot = Alignment(center / width * 2 - 1, below ? -1 : 1);
    return Positioned(
      left: left,
      top: top,
      width: width,
      height: height,
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: isReducedMotionEnabled(context)
              ? body
              : TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 105),
                  curve: Curves.easeOutCubic,
                  builder: (context, t, child) => Transform.scale(
                    alignment: pivot,
                    scale: .78 + .22 * t,
                    child: child,
                  ),
                  child: body,
                ),
        ),
      ),
    );
  }
}

/// 用连续曲线把两侧肩部收进按键，避免两个圆角矩形叠出接缝。
class _KeycapPainter extends CustomPainter {
  const _KeycapPainter({
    required this.stemCenter,
    required this.stemWidth,
    required this.shoulder,
    required this.neck,
    required this.below,
    required this.radius,
    required this.fill,
    required this.border,
    required this.shadow,
  });

  final double stemCenter, stemWidth, shoulder, neck, radius;
  final bool below;
  final Color fill, border, shadow;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final left = stemCenter - stemWidth / 2;
    final right = stemCenter + stemWidth / 2;
    final r = math.min(radius, math.min(w, shoulder) / 2);
    final b = math.min(radius * .42, stemWidth / 2);
    final y = shoulder + neck;
    final path = Path()
      ..moveTo(0, shoulder)
      ..lineTo(0, r)
      ..quadraticBezierTo(0, 0, r, 0)
      ..lineTo(w - r, 0)
      ..quadraticBezierTo(w, 0, w, r)
      ..lineTo(w, shoulder)
      ..cubicTo(w, shoulder + neck / 2, right, y - neck / 2, right, y)
      ..lineTo(right, h - b)
      ..quadraticBezierTo(right, h, right - b, h)
      ..lineTo(left + b, h)
      ..quadraticBezierTo(left, h, left, h - b)
      ..lineTo(left, y)
      ..cubicTo(left, y - neck / 2, 0, shoulder + neck / 2, 0, shoulder)
      ..close();
    canvas.save();
    if (below) {
      canvas.translate(0, h);
      canvas.scale(1, -1);
    }
    canvas.drawShadow(path, shadow, 3, false);
    canvas.drawPath(path, Paint()..color = fill);
    canvas.drawPath(
      path,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = .65,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_KeycapPainter old) =>
      old.stemCenter != stemCenter ||
      old.stemWidth != stemWidth ||
      old.shoulder != shoulder ||
      old.neck != neck ||
      old.below != below ||
      old.radius != radius ||
      old.fill != fill ||
      old.border != border ||
      old.shadow != shadow;
}
