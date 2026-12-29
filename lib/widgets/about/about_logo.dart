part of 'about_header.dart';

/// 形状由点击控制，贡献者的入场有自己的时钟。两者都不重置对方的进度。
class _Logo extends StatelessWidget {
  const _Logo({
    required this.desktop,
    required this.motion,
    required this.index,
    required this.name,
    required this.shapeIndex,
    required this.onTap,
  });

  final bool desktop;
  final Animation<double> motion;
  final int index;
  final String? name;
  final int shapeIndex;
  final VoidCallback onTap;

  static const _shapes = [
    FluxShape.circle,
    FluxShape.square,
    FluxShape.clover4Leaf,
    FluxShape.gem,
    FluxShape.heart,
    FluxShape.sunny,
  ];

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final tone = theme.brightness == Brightness.dark
        ? theme.colors.foreground
        : theme.colorScheme.surfaceContainerLowest;
    final reduced = isReducedMotionEnabled(context);
    final avatar = name == null
        ? null
        : ContributorAvatar(name!, key: ValueKey(name));
    return LayoutBuilder(
      builder: (context, constraints) => TweenAnimationBuilder<double>(
        tween: Tween(end: shapeIndex.toDouble()),
        duration: reduced ? Duration.zero : const Duration(milliseconds: 440),
        curve: Curves.easeInOut,
        child: const SizedBox.square(
          dimension: 64,
          child: DecoratedBox(
            decoration: BoxDecoration(gradient: AboutSkyPalette.logo),
          ),
        ),
        builder: (context, value, logo) {
          // 所有预设都有圆形起点，经过同一轮廓即可连续切换。
          final nearest = value.round();
          final shape = _shapes[nearest % _shapes.length];
          final amount = 1 - (nearest - value).abs() * 2;
          return AnimatedBuilder(
            animation: motion,
            child: FluxPressable(
              semanticLabel: context.l10n.about_changeLogoShape,
              onTap: onTap,
              quiet: true,
              shape: const StadiumBorder(),
              child: SizedBox.square(
                dimension: 96,
                child: Center(
                  child: ClipPath(
                    clipper: _LogoClipper(shape, amount),
                    child: SizedBox.square(
                      dimension: 68,
                      child: ColoredBox(
                        color: AboutSkyPalette.logoRim,
                        child: Center(
                          child: ClipPath(
                            clipper: _LogoClipper(shape, amount),
                            child: logo,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            builder: (context, mark) {
              final t = motion.value;
              // 进入连接区后用固定行程，窄屏和宽屏的吸附时间相同。
              final start = desktop
                  ? 72.0
                  : (constraints.maxWidth * .37).clamp(86.0, 136.0);
              final approach = desktop ? 66.0 : 86.0;
              final distance = t < .44
                  ? ui.lerpDouble(
                      start,
                      approach,
                      Curves.easeInQuad.transform(t / .44),
                    )!
                  : ui.lerpDouble(
                      approach,
                      10,
                      const Interval(
                        .44,
                        .88,
                        curve: Cubic(.3, .3, .72, .88),
                      ).transform(t),
                    )!;
              final side = index.isEven ? 1.0 : -1.0;
              final angle =
                  (.17 + (index % 3) * .1) * (1 - t) +
                  .12 * math.sin(math.pi * t);
              // 横幅右侧紧邻字标，头像从标志的左上角和左下角交替融入。
              final delta = desktop
                  ? Offset(-.66, side * .75) * distance
                  : Offset(side * math.cos(angle), -math.sin(angle)) * distance;
              final enter = const Interval(
                0,
                .16,
                curve: Curves.easeOut,
              ).transform(t);
              final absorb = Curves.easeInOut.transform(
                ((64 - distance) / 45).clamp(0.0, 1.0),
              );
              final scale = enter * (1 - .32 * absorb);
              final pulse = avatar == null
                  ? 0.0
                  : math.sin(math.pi * const Interval(.56, .99).transform(t));
              return Stack(
                fit: StackFit.expand,
                children: [
                  CustomPaint(
                    painter: _FusionPainter(
                      color: tone,
                      delta: delta,
                      radius: avatar == null ? 0 : 21 * scale,
                      shape: shape == FluxShape.circle
                          ? FluxShape.cookie9Sided
                          : shape,
                      amount: amount,
                      pulse: pulse,
                    ),
                  ),
                  if (avatar != null && distance > 12)
                    Center(
                      child: Transform.translate(
                        offset: delta,
                        child: Transform.scale(scale: scale, child: avatar),
                      ),
                    ),
                  Center(key: const ValueKey('logo'), child: mark),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _LogoClipper extends CustomClipper<Path> {
  const _LogoClipper(this.shape, this.amount);
  final FluxShape shape;
  final double amount;

  @override
  Path getClip(Size size) => shape.path(
    Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: size.shortestSide / 2,
    ),
    progress: amount,
  );

  @override
  bool shouldReclip(_LogoClipper old) =>
      old.shape != shape || old.amount != amount;
}

class _FusionPainter extends CustomPainter {
  const _FusionPainter({
    required this.color,
    required this.delta,
    required this.radius,
    required this.shape,
    required this.amount,
    required this.pulse,
  });

  final Color color;
  final Offset delta;
  final double radius;
  final FluxShape shape;
  final double amount;
  final double pulse;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final rect = Rect.fromCircle(center: center, radius: 46);
    final badge = shape.path(rect, progress: amount);
    final outline = fluxShapeFusionPath(
      shape: badge,
      center: center,
      satellite: center + delta,
      satelliteRadius: radius,
      smoothing: 19,
    );
    canvas.drawPath(
      outline,
      Paint()..color = color.withValues(alpha: .2 + pulse * .1),
    );
    canvas.drawPath(
      outline,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .9
        ..shader = ui.Gradient.linear(
          rect.topLeft,
          rect.bottomRight,
          [
            color.withValues(alpha: .46),
            color.withValues(alpha: .09),
            color.withValues(alpha: .32),
          ],
          const [0, .5, 1],
        ),
    );
  }

  @override
  bool shouldRepaint(_FusionPainter old) =>
      old.color != color ||
      old.delta != delta ||
      old.radius != radius ||
      old.shape != shape ||
      old.amount != amount ||
      old.pulse != pulse;
}
