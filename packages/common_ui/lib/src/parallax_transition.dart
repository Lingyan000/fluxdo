part of 'app_page_transitions.dart';

const _parallaxDuration = Duration(milliseconds: 320);
final _parallaxCurve = _ParallaxSpring();

/// 临界阻尼让页面起步快、贴边时减速。把末端归一到路由时长，避免等待
/// 弹簧完全静止才触发 AnimationStatus.completed，延误正文首屏加载。
class _ParallaxSpring extends Curve {
  static final _spring = SpringSimulation(
    SpringDescription.withDurationAndBounce(
      duration: const Duration(milliseconds: 300),
    ),
    0,
    1,
    9,
  );
  static final _seconds = _parallaxDuration.inMilliseconds / 1000;
  static final _end = _spring.x(_seconds);

  @override
  double transformInternal(double t) => _spring.x(t * _seconds) / _end;
}

/// 子页滑动时上下两端都在面板内部。贴底面板的下角沿用同侧上角，
/// 末段随位移收回，静止时仅由面板外壳裁切。
BorderRadius _sheetPageRadius(BorderRadius panel, double progress) {
  if (progress <= 0 || progress >= 1) return BorderRadius.zero;
  const settleFraction = .1;
  final corners = panel.copyWith(
    bottomLeft: panel.bottomLeft == Radius.zero
        ? panel.topLeft
        : panel.bottomLeft,
    bottomRight: panel.bottomRight == Radius.zero
        ? panel.topRight
        : panel.bottomRight,
  );
  final remaining = (1 - progress) / settleFraction;
  return remaining >= 1
      ? corners
      : corners * Curves.easeOut.transform(remaining);
}

Widget _clipPage(BorderRadius radius, Widget child) => ClipRSuperellipse(
  borderRadius: radius,
  clipBehavior: radius == BorderRadius.zero ? Clip.none : Clip.antiAlias,
  child: child,
);

/// 在同一个坐标系中平移、裁切整页（含页面背景和顶栏），暗幕留在视口里。
class _ParallaxTransition extends StatelessWidget {
  const _ParallaxTransition({
    this.route,
    this.sheet,
    required this.primary,
    required this.secondary,
    required this.child,
  });

  // 下层路由只委派退让时保留自身的顶栏过渡。
  final PageRoute<dynamic>? route;
  final BorderRadius? sheet;
  final Animation<double> primary;
  final Animation<double> secondary;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final direction = rtl ? -1.0 : 1.0;
    final screen = MediaQuery.sizeOf(context);
    final displayRadii = MediaQuery.displayCornerRadiiOf(context);
    final fallback = context.shapes.borderRadius(28);
    final mobile =
        theme.platform == TargetPlatform.android ||
        theme.platform == TargetPlatform.iOS;
    return LayoutBuilder(
      builder: (context, constraints) {
        // 分栏内的 Navigator 不贴着屏幕边缘，不能套用屏幕圆角。
        final fullPage = mobile && constraints.biggest == screen;
        final barMotion = mobile && !isReducedMotionEnabled(context);
        Widget page(Widget content) => AnimatedBuilder(
          animation: Listenable.merge([primary, secondary]),
          child: content,
          builder: (context, inner) {
            final progress = primary.value.clamp(0.0, 1.0);
            final retreat = secondary.value.clamp(0.0, 1.0) / 3;
            final slide = 1 - progress;
            final distance = (slide - retreat).abs() * screen.width;
            var radii = BorderRadius.zero;
            if (sheet != null) {
              radii = _sheetPageRadius(sheet!, progress);
            } else if (fullPage && distance > 0 && progress > 0) {
              // 系统明确报告的直角和非对称圆角都要保留。未报告时，随页面
              // 离开屏幕边缘的距离展开主题圆角，归位前平滑收回。
              if (displayRadii != null) {
                radii = displayRadii;
              } else if (fallback.topLeft.x > 0) {
                final t = (distance / fallback.topLeft.x).clamp(0.0, 1.0);
                radii = fallback * Curves.easeOut.transform(t);
              }
            }
            return CustomPaint(
              painter: _ParallaxBackdrop(
                scheme: theme.colorScheme,
                progress: progress,
                retreating: retreat > 0,
                rtl: rtl,
              ),
              child: FractionalTranslation(
                translation: Offset(-direction * retreat, 0),
                // 退让仅改变绘制位置，返回途中底页已能按最终位置接收输入。
                transformHitTests: false,
                child: FractionalTranslation(
                  translation: Offset(direction * slide, 0),
                  child: _clipPage(radii, inner!),
                ),
              ),
            );
          },
        );
        if (!mobile || route == null) return page(child);
        // 操作组在页面裁切之外交接，标题与正文仍在各页自己的可见范围内。
        return FluxPageBarTransition(
          route: route!,
          fullPage: fullPage,
          primary: barMotion ? primary : kAlwaysCompleteAnimation,
          secondary: barMotion ? secondary : kAlwaysDismissedAnimation,
          pageTransition: page,
          child: child,
        );
      },
    );
  }
}

/// 在前景页面下方画暗幕和窄渐变，避免整页模糊或离屏透明度合成。
class _ParallaxBackdrop extends CustomPainter {
  const _ParallaxBackdrop({
    required this.scheme,
    required this.progress,
    required this.retreating,
    required this.rtl,
  });

  final FluxPalette scheme;
  final double progress;
  final bool retreating;
  final bool rtl;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    if (progress == 1 && retreating) {
      // 两页的圆角在屏幕边缘相错时，用主题底色兜住缝隙。
      canvas.drawRect(bounds, Paint()..color = scheme.surface);
    }
    if (progress <= 0 || progress >= 1) return;
    final dark = scheme.brightness == Brightness.dark;
    canvas.drawRect(
      bounds,
      Paint()
        ..color = scheme.scrim.withValues(
          alpha: (dark ? 0.20 : 0.10) * progress,
        ),
    );
    final edge = size.width * (rtl ? progress : 1 - progress);
    // 渐变跨过页面边线，在圆角露出的区域继续淡出，避免阴影被直线截断。
    const extent = 28.0;
    final strip = Rect.fromLTWH(edge - extent, 0, 2 * extent, size.height);
    final clear = scheme.shadow.withValues(alpha: 0);
    final shadow = LinearGradient(
      colors: [
        clear,
        scheme.shadow.withValues(alpha: (dark ? 0.10 : 0.06) * progress),
        clear,
      ],
    );
    canvas.drawRect(
      strip.intersect(bounds),
      Paint()..shader = shadow.createShader(strip),
    );
  }

  @override
  bool shouldRepaint(_ParallaxBackdrop oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.retreating != retreating ||
      oldDelegate.scheme != scheme ||
      oldDelegate.rtl != rtl;
}
