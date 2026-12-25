import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/s.dart';

/// 概览和拓扑共用状态标记，概览在圆点外加一圈淡色。
class NetworkStatusDot extends StatelessWidget {
  const NetworkStatusDot({super.key, required this.color, this.halo = false});

  final Color color;
  final bool halo;

  @override
  Widget build(BuildContext context) => Container(
    width: halo ? 9 : 7,
    height: halo ? 9 : 7,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: color,
      boxShadow: [
        if (halo)
          BoxShadow(color: color.withValues(alpha: .14), spreadRadius: 4),
      ],
    ),
  );
}

/// 整张卡片进入拓扑。运行状态和实际请求结果分开显示。
class NetworkStatusBanner extends StatelessWidget {
  const NetworkStatusBanner({
    super.key,
    required this.title,
    required this.summary,
    required this.dotColor,
    required this.connectivity,
    required this.failed,
    required this.onTap,
  });

  final String title;
  final String? summary;
  final Color dotColor;
  final String? connectivity;
  final bool failed;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = context.emphasis.accent;
    final dark = theme.brightness == Brightness.dark;
    final text = theme.textTheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final status = Semantics(
      liveRegion: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(width: 4),
              NetworkStatusDot(color: dotColor, halo: true),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: text.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (summary != null) ...[
            const SizedBox(height: 6),
            Text(
              summary!,
              style: text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ],
          if (connectivity != null) ...[
            const SizedBox(height: 4),
            Text(
              connectivity!,
              style: text.bodySmall?.copyWith(
                color: failed ? colors.error : colors.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
    return Material(
      color: colors.surface,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(20),
        side: BorderSide(color: accent.withValues(alpha: .14)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: AlignmentDirectional.centerStart,
            end: AlignmentDirectional.centerEnd,
            colors: [
              accent.withValues(alpha: dark ? .11 : .035),
              accent.withValues(alpha: dark ? .2 : .11),
            ],
          ),
        ),
        child: Tooltip(
          message: onTap == null ? '' : context.l10n.networkMap_showGraph,
          child: InkWell(
            onTap: onTap,
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 预留文字和箭头空间。极窄或大字号时先收起装饰，允许文字换行。
                final room = constraints.maxWidth - 48 - 146 * scale;
                final width = room < 96 ? 0.0 : math.min(148.0, room);
                return Stack(
                  children: [
                    if (width > 0)
                      PositionedDirectional(
                        end: 28,
                        bottom: 0,
                        width: width,
                        height: 90,
                        child: CustomPaint(painter: _GlobePainter(accent)),
                      ),
                    Container(
                      constraints: const BoxConstraints(minHeight: 90),
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        16,
                        14,
                        12,
                        14,
                      ),
                      child: Row(
                        children: [
                          Expanded(child: status),
                          SizedBox(width: width),
                          if (onTap != null)
                            AppIcon(
                              AppIcons.chevronRight,
                              size: 18,
                              color: accent,
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// 状态卡右侧的静态背景插画。经纬网与前景星轨共用倾角。
class _GlobePainter extends CustomPainter {
  const _GlobePainter(this.accent);
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 148;
    canvas.save();
    canvas.translate(0, size.height - 90 * scale);
    canvas.scale(scale);
    final grid = Paint()
      ..color = accent.withValues(alpha: .32)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .85;
    final orbit = Paint()
      ..color = accent.withValues(alpha: .75)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.2;
    final node = Paint()..color = accent;

    canvas.save();
    canvas.translate(83, 61);
    canvas.rotate(-.36);
    canvas.drawCircle(Offset.zero, 51, grid);
    canvas.drawLine(const Offset(0, -51), const Offset(0, 51), grid);
    for (final width in [42.0, 78.0]) {
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: width, height: 102),
        grid,
      );
    }
    for (final y in [-38.0, -24.0, -7.0, 11.0, 29.0, 43.0]) {
      final x = math.sqrt(51 * 51 - y * y);
      final path = Path()
        ..moveTo(-x, y)
        ..quadraticBezierTo(0, y + 13, x, y);
      canvas.drawPath(path, grid);
    }
    canvas.restore();

    // 远端路径断开，保留绕到球体背后的层次。
    final trail = Path()
      ..moveTo(7, 71)
      ..cubicTo(-9, 16, 64, 24, 144, 77);
    final metric = trail.computeMetrics().first;
    for (double d = 0; d < metric.length; d += 7) {
      canvas.drawPath(metric.extractPath(d, d + 2.5), grid);
    }
    final ring = Path()
      ..moveTo(24, 36)
      ..cubicTo(-24, 98, 144, 54, 134, 17)
      ..quadraticBezierTo(132, 6, 110, 12);
    canvas.drawPath(ring, orbit);
    canvas.drawCircle(const Offset(41, 61), 3.4, node);
    canvas.drawCircle(const Offset(74, 23), 2.4, node);
    canvas.drawCircle(const Offset(126, 35), 3.4, node);
    final star = Path()
      ..moveTo(13, 17)
      ..quadraticBezierTo(14, 22, 19, 23)
      ..quadraticBezierTo(14, 24, 13, 29)
      ..quadraticBezierTo(12, 24, 7, 23)
      ..quadraticBezierTo(12, 22, 13, 17);
    canvas.drawPath(star, node..color = accent.withValues(alpha: .55));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlobePainter oldDelegate) => oldDelegate.accent != accent;
}
