import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../models/badge.dart';
import '../../theme/app_colors.dart';
import '../../utils/url_helper.dart';
import '../common/cached_image.dart';
import 'badge_ui_utils.dart';

/// 同一枚徽章的外圈、图案和次数标记共用一组主题色阶。
typedef BadgeMetal = ({
  Color shine,
  Color light,
  Color base,
  Color mid,
  Color deep,
  Color shade,
});

BadgeMetal badgeMetal(BuildContext context, BadgeType type) {
  final colors = context.appColors;
  final amber = colors.amber;
  final orange = colors.orange;
  final silver = colors.blueGrey;
  final copper = colors.deepOrange;
  final brown = colors.brown;
  return switch (type) {
    BadgeType.gold => (
      shine: amber.shade50,
      light: amber.shade100,
      base: amber.shade300,
      mid: Color.lerp(amber.shade600, orange.shade400, .56)!,
      deep: Color.lerp(orange.shade700, brown.shade500, .17)!,
      shade: Color.lerp(orange.shade900, brown.shade800, .4)!,
    ),
    BadgeType.silver => (
      shine: Color.lerp(silver.shade50, FluxSwatches.white, .65)!,
      light: Color.lerp(silver.shade50, silver.shade100, .38)!,
      base: silver.shade100,
      mid: silver.shade300,
      deep: Color.lerp(silver.shade500, colors.indigo.shade300, .10)!,
      shade: silver.shade800,
    ),
    BadgeType.bronze => (
      shine: Color.lerp(orange.shade50, copper.shade50, .5)!,
      light: Color.lerp(orange.shade100, copper.shade100, .55)!,
      base: Color.lerp(orange.shade200, copper.shade200, .48)!,
      mid: Color.lerp(copper.shade300, brown.shade300, .5)!,
      deep: Color.lerp(brown.shade500, copper.shade500, .37)!,
      shade: Color.lerp(brown.shade800, copper.shade700, .25)!,
    ),
  };
}

class BadgeTypeDot extends StatelessWidget {
  const BadgeTypeDot(this.metal, {super.key});

  final BadgeMetal metal;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [metal.base, metal.mid, metal.deep],
      ),
    ),
  );
}

class BadgeMedallion extends StatelessWidget {
  const BadgeMedallion({
    super.key,
    required this.badge,
    required this.size,
    this.ribbon = true,
    this.count = 1,
  });

  final Badge badge;
  final double size;
  final bool ribbon;
  final int count;

  @override
  Widget build(BuildContext context) {
    final metal = badgeMetal(context, badge.badgeType);
    final url = badge.imageUrl?.trim();
    final imageSize = size * .59;
    final pixels = (imageSize * MediaQuery.devicePixelRatioOf(context)).ceil();
    Widget glyph() => BadgeUIUtils.buildBadgeIcon(
      badge.icon,
      size: size * .395,
      color: metal.deep,
    );

    return SizedBox(
      width: size,
      height: ribbon ? size * 1.14 : size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: CustomPaint(painter: _MedalPainter(metal, ribbon)),
          ),
          Positioned(
            top: 0,
            left: 0,
            width: size,
            height: size,
            child: ExcludeSemantics(
              child: Center(
                child: url == null || url.isEmpty
                    ? glyph()
                    : CachedImage(
                        url: UrlHelper.resolveUrlWithCdn(url),
                        width: imageSize,
                        height: imageSize,
                        fit: BoxFit.contain,
                        memCacheWidth: pixels,
                        memCacheHeight: pixels,
                        errorBuilder: (_, _, _) => Center(child: glyph()),
                      ),
              ),
            ),
          ),
          if (count > 1)
            PositionedDirectional(
              bottom: size * .02,
              end: -size * .19,
              child: BadgeCount(count: count, metal: metal, outlined: true),
            ),
        ],
      ),
    );
  }
}

class BadgeCount extends StatelessWidget {
  const BadgeCount({
    super.key,
    required this.count,
    required this.metal,
    this.outlined = false,
  });

  final int count;
  final BadgeMetal metal;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final background = dark
        ? Color.lerp(metal.shade, theme.colors.surface, .24)
        : metal.shine;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: ShapeDecoration(
        color: outlined
            ? background
            : metal.mid.withValues(alpha: dark ? .2 : .17),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(outlined ? 9 : 6),
          side: outlined
              ? BorderSide(color: metal.mid, width: .9)
              : BorderSide.none,
        ),
      ),
      child: Text(
        '×$count',
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: 11.5,
          height: 1.2,
          fontWeight: FontWeight.w600,
          color: dark ? metal.shine : metal.shade,
        ),
      ),
    );
  }
}

/// 奖章在 100 格画布中绘制，绶带额外占下方 14 格。各尺寸复用同一组外圈路径。
class _MedalPainter extends CustomPainter {
  const _MedalPainter(this.metal, this.ribbon);
  final BadgeMetal metal;
  final bool ribbon;

  static final _tail = Path()
    ..moveTo(52, 79)
    ..lineTo(65, 111)
    ..quadraticBezierTo(66, 114, 68, 112)
    ..lineTo(78.5, 98.5)
    ..lineTo(94, 102)
    ..quadraticBezierTo(97, 103, 96, 100)
    ..lineTo(82, 66)
    ..close();

  static final _outer = _rim(49.3).shift(const Offset(0, 1));
  static final _edge = _rim(48.2);
  static final _bevel = _rim(46.3);
  static final _inner = _rim(44.9);

  static Path _rim(double radius) {
    const lobes = 14;
    const step = math.pi / lobes;
    Offset point(double angle, double scale) =>
        Offset(math.sin(angle), -math.cos(angle)) * (radius * scale);
    final start = point(-step, .949);
    final path = Path()..moveTo(start.dx, start.dy);
    void curve(Offset a, Offset b, Offset c) =>
        path.cubicTo(a.dx, a.dy, b.dx, b.dy, c.dx, c.dy);
    for (var i = 0; i < lobes; i++) {
      final angle = step * 2 * i;
      curve(
        point(angle - step * .59, .967),
        point(angle - step * .5, 1),
        point(angle, 1),
      );
      curve(
        point(angle + step * .5, 1),
        point(angle + step * .59, .967),
        point(angle + step, .949),
      );
    }
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final m = metal;
    final paint = Paint();
    canvas.save();
    canvas.scale(size.width / 100);
    if (ribbon) {
      final band = Paint()
        ..shader = LinearGradient(
          begin: const Alignment(.4, .62),
          end: const Alignment(.52, 1.05),
          colors: [m.shade, m.deep, m.mid],
        ).createShader(const Rect.fromLTWH(0, 0, 100, 100));
      final stitch = Paint()
        ..color = m.shine.withValues(alpha: .56)
        ..strokeWidth = 2;
      for (final mirror in [false, true]) {
        canvas.save();
        if (mirror) {
          canvas.translate(100, 0);
          canvas.scale(-1, 1);
        }
        canvas.drawPath(_tail, band);
        canvas.drawLine(const Offset(83, 80), const Offset(90, 101), stitch);
        canvas.drawLine(const Offset(64, 89), const Offset(72, 107), stitch);
        canvas.restore();
      }
    }

    canvas.translate(50, 50);
    Paint gradient(List<Color> colors) => paint
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: colors,
      ).createShader(const Rect.fromLTWH(-50, -50, 100, 100));
    canvas.drawPath(_outer, gradient([m.base, m.mid, m.deep, m.mid, m.deep]));
    canvas.drawPath(_edge, gradient([m.base, m.light, m.mid, m.base, m.mid]));
    canvas.drawPath(
      _bevel,
      gradient([m.mid, m.shine, m.base, m.light, m.deep]),
    );
    canvas.drawPath(_inner, gradient([m.light, m.base, m.mid, m.base, m.mid]));
    canvas.drawCircle(
      Offset.zero,
      40,
      gradient([m.deep, m.mid, m.light, m.shine]),
    );
    canvas.drawCircle(
      Offset.zero,
      37.8,
      gradient([m.shine, m.shine, m.light, m.light, m.base]),
    );
    canvas.drawCircle(
      Offset.zero,
      35.4,
      paint
        ..shader = null
        ..color = m.shine
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MedalPainter oldDelegate) =>
      oldDelegate.metal != metal || oldDelegate.ribbon != ribbon;
}

/// 统计总数和详情主图两侧的月桂枝。
class BadgeLaurel extends CustomPainter {
  const BadgeLaurel(this.color);
  final Color color;
  static final _stem = Path()
    ..moveTo(32, 60)
    ..cubicTo(10, 54, 3, 33, 14, 13);
  static final _leaves = _buildLeaves();

  static Path _buildLeaves() {
    final leaves = Path()
      ..moveTo(13, 15)
      ..quadraticBezierTo(13, 8, 20, 4)
      ..quadraticBezierTo(20, 11, 13, 15);
    final stem = _stem.computeMetrics().first;
    for (var i = 0; i < 5; i++) {
      final tangent = stem.getTangentForOffset((.08 + i * .194) * stem.length)!;
      for (final sign in [-1, 1]) {
        final axis = Offset.fromDirection(
          tangent.angle + sign * (.89 - i * .075),
        );
        final normal = Offset(-axis.dy, axis.dx);
        final length = (sign < 0 ? 10 : 10.7) - i * .32;
        final tip = tangent.position + axis * length;
        final a = tangent.position + axis * (length * .31) - normal * 4.1;
        final b = tangent.position + axis * (length * .48) + normal * 4.6;
        leaves
          ..moveTo(tangent.position.dx, tangent.position.dy)
          ..quadraticBezierTo(a.dx, a.dy, tip.dx, tip.dy)
          ..quadraticBezierTo(
            b.dx,
            b.dy,
            tangent.position.dx,
            tangent.position.dy,
          );
      }
    }
    return leaves;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 100, size.height / 68);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round;
    for (final mirror in [false, true]) {
      if (mirror) {
        canvas.translate(100, 0);
        canvas.scale(-1, 1);
      }
      canvas.drawPath(_stem, paint..style = PaintingStyle.stroke);
      canvas.drawPath(_leaves, paint..style = PaintingStyle.fill);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(BadgeLaurel oldDelegate) => oldDelegate.color != color;
}
