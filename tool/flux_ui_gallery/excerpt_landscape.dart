part of 'gallery.dart';

class _ExcerptCard extends StatelessWidget {
  const _ExcerptCard({required this.style});
  final _CardStyle style;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final l = Translations.of(context);
    final dark = theme.brightness == Brightness.dark;
    final paper = Color.lerp(colors.surface, colors.tonal, dark ? .32 : .25)!;
    final radius = theme.shapes.borderRadius(30);
    final marks = style.marks;
    return RepaintBoundary(
      child: Container(
        decoration: ShapeDecoration(
          color: paper,
          shape: RoundedSuperellipseBorder(borderRadius: radius),
        ),
        foregroundDecoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: radius,
            side: BorderSide(color: colors.border.withValues(alpha: .55)),
          ),
        ),
        child: ClipRSuperellipse(
          borderRadius: radius,
          child: LayoutBuilder(
            builder: (context, area) {
              final width = area.maxWidth;
              final pad = (width * .088).clamp(22.0, 48.0);
              final textSize = (width * .075).clamp(21.0, 34.0);
              final centered = style.centered;
              final align = centered
                  ? AlignmentDirectional.center
                  : AlignmentDirectional.centerStart;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(pad, pad, pad, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: align,
                          child: RotatedBox(
                            quarterTurns: 2,
                            child: AppIcon(
                              AppIcons.quote,
                              fill: 1,
                              color: colors.accent,
                              size: textSize * 1.5,
                            ),
                          ),
                        ),
                        SizedBox(height: pad * .4),
                        Text(
                          l.gallery_excerptText,
                          key: const ValueKey('excerpt-text'),
                          textAlign: centered
                              ? TextAlign.center
                              : TextAlign.start,
                          style: theme.text.title.copyWith(
                            color: colors.foreground,
                            fontSize: textSize,
                            height: 1.53,
                            letterSpacing: .35,
                            fontWeight: marks.contains(_Mark.bold)
                                ? FontWeight.w700
                                : FontWeight.w400,
                            fontStyle: marks.contains(_Mark.italic)
                                ? FontStyle.italic
                                : FontStyle.normal,
                            decoration: marks.contains(_Mark.underline)
                                ? TextDecoration.underline
                                : TextDecoration.none,
                            decorationColor: colors.accent,
                            decorationThickness: 1.1,
                          ),
                        ),
                        SizedBox(height: pad * .6),
                        Visibility(
                          visible: style.source,
                          maintainSize: true,
                          maintainState: true,
                          maintainAnimation: true,
                          child: Row(
                            mainAxisAlignment: centered
                                ? MainAxisAlignment.center
                                : MainAxisAlignment.start,
                            children: [
                              ColoredBox(
                                color: colors.secondary,
                                child: const SizedBox(height: 1.25, width: 21),
                              ),
                              const SizedBox(width: 10),
                              Flexible(
                                child: Text(
                                  l.gallery_excerptSource,
                                  style: theme.text.body.copyWith(
                                    color: colors.secondary,
                                    fontSize: 15,
                                    letterSpacing: 1.2,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  RepaintBoundary(
                    child: CustomPaint(
                      size: Size(width, (width * .69).clamp(172.0, 256.0)),
                      painter: _LakeScene(theme.colorScheme, paper),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 卡片下半部的独立插图。排版变化只移动整幅插图，画笔按配色和尺寸更新。
class _LakeScene extends CustomPainter {
  const _LakeScene(this.scheme, this.sky);
  final FluxPalette scheme;
  final Color sky;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    if (size.isEmpty) return;
    final brush = Paint();
    final dark = scheme.brightness == Brightness.dark;
    final ink = dark ? scheme.primary : scheme.onPrimaryFixed;
    final green = dark ? scheme.onPrimaryFixed : scheme.primary;
    final horizon = Color.lerp(sky, scheme.primaryContainer, dark ? .36 : .54)!;
    final sun = Color.lerp(
      FluxSwatches.orange.shade300,
      sky,
      dark ? .14 : .21,
    )!;
    final disk = Offset(w * .744, h * .213);
    final skyRect = Rect.fromLTWH(0, 0, w, h * .65);
    canvas.drawRect(
      skyRect,
      brush
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [sky, horizon],
        ).createShader(skyRect),
    );
    brush.shader = null;
    canvas.drawCircle(disk, h * .117, brush..color = sun);
    // 每层山脊在同一条水线上倒映，细节在远处随空气透视减弱。
    final ridges = [
      Path()
        ..moveTo(0, .405)
        ..cubicTo(.08, .456, .152, .245, .24, .303)
        ..cubicTo(.31, .34, .326, .206, .395, .236)
        ..cubicTo(.463, .249, .487, .414, .565, .347)
        ..cubicTo(.623, .317, .69, .223, .752, .297)
        ..cubicTo(.82, .349, .884, .163, 1, .2),
      Path()
        ..moveTo(0, .18)
        ..cubicTo(.06, .186, .123, .37, .204, .383)
        ..cubicTo(.29, .386, .304, .465, .39, .441)
        ..cubicTo(.464, .42, .495, .525, .566, .46)
        ..cubicTo(.66, .402, .71, .44, .815, .332)
        ..cubicTo(.894, .247, .92, .285, 1, .244),
      Path()
        ..moveTo(0, .307)
        ..cubicTo(.12, .373, .102, .476, .253, .501)
        ..cubicTo(.38, .527, .426, .625, .594, .564)
        ..cubicTo(.664, .534, .688, .501, .772, .489)
        ..cubicTo(.86, .462, .872, .38, 1, .338),
    ];
    const line = .614;
    for (final (i, path) in ridges.indexed) {
      path
        ..lineTo(1, line)
        ..lineTo(0, line)
        ..close();
      brush.color = dark
          ? Color.lerp(horizon, ink, [.44, .28, .13][i])!
          : Color.lerp(horizon, green, [.18, .38, .65][i])!;
      canvas.save();
      canvas.scale(w, h);
      canvas.drawPath(path, brush);
      canvas.restore();
    }
    final water = Rect.fromLTRB(0, h * line - .5, w, h);
    canvas.drawRect(
      water,
      brush
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.lerp(horizon, sky, .6)!,
            Color.lerp(horizon, dark ? ink : green, dark ? .21 : .39)!,
          ],
        ).createShader(water),
    );
    brush.shader = null;
    canvas.save();
    canvas.translate(0, h * line * 1.72);
    canvas.scale(w, -h * .72);
    for (final (i, path) in ridges.indexed) {
      canvas.drawPath(
        path,
        brush..color = green.withValues(alpha: .08 + i * .061),
      );
    }
    canvas.restore();
    // 两岸松林用一个路径绘制，枝尖与岸线分别按画布高度和宽度缩放。
    final grove = Path();
    for (final reverse in [false, true]) {
      final shore = reverse ? .25 : .41;
      final end = reverse ? .706 : .662;
      double x(double u) => w * (reverse ? 1 - u : u);
      grove.moveTo(x(0), h * end);
      final count = math.max(10, (w * shore / 3.5).round());
      final dx = (x(shore) - x(0)) / count;
      for (int i = 0; i < count; i++) {
        final t = i / count;
        final base =
            h *
            (end -
                (1 - t) * ((reverse ? .204 : .18) + .022 * math.sin(t * 11)));
        final tree =
            h *
            (1 - t) *
            (.014 + .068 * math.pow(math.sin(i * 41.64 + shore * 3), 4));
        final left = x(shore * t);
        grove
          ..lineTo(left, base)
          ..lineTo(left + dx * .29, base - tree * .45)
          ..lineTo(left + dx * .21, base - tree * .43)
          ..lineTo(left + dx * .5, base - tree)
          ..lineTo(left + dx * .79, base - tree * .43)
          ..lineTo(left + dx * .71, base - tree * .45)
          ..lineTo(left + dx, base);
      }
      grove
        ..lineTo(x(shore), h * end)
        ..close();
    }
    canvas.drawPath(
      grove,
      brush
        ..color = dark
            ? Color.lerp(green, scheme.shadow, .52)!
            : Color.lerp(ink, green, .37)!,
    );
    brush.strokeCap = StrokeCap.round;
    for (int i = 0; i < 19; i++) {
      final v = i / 19;
      final x = disk.dx + math.sin(i * 11.4) * w * .03;
      final y = h * (.625 + .288 * v);
      final r = h * (.046 + .026 * math.cos(i)) * (1 - v * .64);
      canvas.drawLine(
        Offset(x - r, y),
        Offset(x + r, y),
        brush
          ..strokeWidth = 1.3
          ..color = Color.lerp(
            sun,
            dark ? ink : scheme.onPrimary,
            dark ? .06 : .36,
          )!.withValues(alpha: .68 - .35 * v),
      );
    }
    for (int i = 0; i < 23; i++) {
      final x = w * (.04 + .9 * (.5 + .5 * math.sin(i * 6.92)));
      final y = h * (.734 + .24 * (.5 + .5 * math.cos(i * 3.73)));
      canvas.drawLine(
        Offset(x, y),
        Offset(x + w * (.019 + i % 4 * .013), y),
        brush
          ..strokeWidth = 1
          ..color = (dark ? ink : sky).withValues(alpha: dark ? .3 : .62),
      );
    }
    for (final (x, y, k) in [
      (.474, .18, 1.0),
      (.52, .122, .7),
      (.566, .16, .48),
    ]) {
      final r = h * k * .035;
      final p = Offset(x * w, y * h);
      canvas.drawPath(
        Path()
          ..moveTo(p.dx - r, p.dy - r * .37)
          ..quadraticBezierTo(
            p.dx - r * .32,
            p.dy - r * .4,
            p.dx,
            p.dy + r * .18,
          )
          ..quadraticBezierTo(
            p.dx + r * .2,
            p.dy - r * .47,
            p.dx + r,
            p.dy - r * .65,
          ),
        brush
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3 * k
          ..color = ink.withValues(alpha: .8),
      );
    }
  }

  @override
  bool shouldRepaint(_LakeScene old) => scheme != old.scheme || sky != old.sky;
}
