import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'flux_theme_extension.dart';
import 'motion.dart';

/// 圆角、描边和绘制方式随同一个形状在两端之间插值。
class FluxShapeTween extends Tween<ShapeBorder?> {
  FluxShapeTween({super.begin, super.end});

  @override
  ShapeBorder? lerp(double t) => ShapeBorder.lerp(begin, end, t);
}

enum FluxSurfaceKind { solid, clear, card, panel }

/// 同一高度只绘制一次投影。层级改变扩散范围，避免高浮层下沿变成黑边。
class FluxShadow {
  FluxShadow._(double reach, double drop)
    : offset = Offset(0, drop),
      _sigma = reach * .425,
      _blur = MaskFilter.blur(BlurStyle.normal, reach * .425);

  static const panelElevation = 3.0;
  static final floating = FluxShadow._(8, 0);
  static final low = FluxShadow._(44 / 3, 0);
  static final regular = FluxShadow._(64 / 3, 2 / 3);
  static final high = FluxShadow._(80 / 3, 4 / 3);

  static FluxShadow forElevation(double elevation) => elevation < panelElevation
      ? low
      : elevation > panelElevation
      ? high
      : regular;

  final Offset offset;
  final double _sigma;
  final MaskFilter _blur;
  double get outset => 3 * _sigma + offset.dy;

  // 用一次轮廓模糊近似二次衰减，半程约剩四分之一。边缘处蒙版覆盖约一半。
  static Color _color(Color color, double opacity) =>
      color.withValues(alpha: color.a * .10 * opacity.clamp(0.0, 1.0));

  BoxShadow decoration(Color color, {double opacity = 1}) => BoxShadow(
    color: _color(color, opacity),
    offset: offset,
    // BoxShadow 使用模糊半径，画布使用标准差，二者沿用相同的衰减。
    blurRadius: (_sigma - .5) / .57735,
  );

  void paint(
    Canvas canvas,
    Rect bounds, {
    required ShapeBorder shape,
    required TextDirection? direction,
    required Color color,
    double opacity = 1,
  }) {
    if (opacity <= 0 || color.a == 0 || bounds.isEmpty) return;
    final shadow = Paint()
      ..color = _color(color, opacity)
      ..maskFilter = _blur;
    // 普通圆角和连续圆角直接绘制几何体，避免每帧将轮廓转为任意路径。
    final rect = bounds.shift(offset);
    if (shape.preferPaintInterior) {
      shape.paintInterior(canvas, rect, shadow, textDirection: direction);
    } else {
      canvas.drawPath(
        shape.getOuterPath(rect, textDirection: direction),
        shadow,
      );
    }
  }
}

/// 容器的默认外观。平面主题可以显式消除投影，描边随形状一起切换。
@immutable
class FluxCardStyle extends FluxThemeExtension<FluxCardStyle> {
  const FluxCardStyle({
    this.color,
    this.shape,
    this.margin,
    this.elevation,
    this.surfaceTintColor,
  });

  final Color? color;
  final ShapeBorder? shape;
  final EdgeInsetsGeometry? margin;
  final double? elevation;
  final Color? surfaceTintColor;

  @override
  FluxCardStyle copyWith({
    Color? color,
    ShapeBorder? shape,
    EdgeInsetsGeometry? margin,
    double? elevation,
    Color? surfaceTintColor,
  }) => FluxCardStyle(
    color: color ?? this.color,
    shape: shape ?? this.shape,
    margin: margin ?? this.margin,
    elevation: elevation ?? this.elevation,
    surfaceTintColor: surfaceTintColor ?? this.surfaceTintColor,
  );

  @override
  FluxCardStyle lerp(covariant FluxCardStyle? other, double t) {
    if (other == null) return this;
    return FluxCardStyle(
      color: Color.lerp(color, other.color, t),
      shape: ShapeBorder.lerp(shape, other.shape, t),
      margin: EdgeInsetsGeometry.lerp(margin, other.margin, t),
      elevation: Tween<double>(
        begin: elevation ?? 0,
        end: other.elevation ?? 0,
      ).transform(t),
      surfaceTintColor: Color.lerp(surfaceTintColor, other.surfaceTintColor, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxCardStyle &&
          color == other.color &&
          shape == other.shape &&
          margin == other.margin &&
          elevation == other.elevation &&
          surfaceTintColor == other.surfaceTintColor;

  @override
  int get hashCode =>
      Object.hash(color, shape, margin, elevation, surfaceTintColor);
}

extension FluxCardTheme on FluxThemeData {
  FluxCardStyle get cardTheme =>
      extension<FluxCardStyle>() ?? const FluxCardStyle();
}

/// 自带底色、边线和可选裁剪的静态表面。没有投影时不创建物理图层，
/// 只有显式要求过渡的局部表面才持有动画。
class FluxSurface extends StatelessWidget {
  const FluxSurface({
    super.key,
    required Widget? child,
    this.kind = FluxSurfaceKind.solid,
    this.color,
    this.shape,
    this.borderRadius,
    this.clipBehavior = Clip.none,
    this.borderOnForeground = true,
    this.elevation = 0,
    this.shadowColor,
    this.surfaceTintColor,
    this.animationDuration = Duration.zero,
  }) : child = child ?? const SizedBox.shrink(),
       assert(shape == null || borderRadius == null),
       assert(elevation >= 0);

  final Widget child;
  final FluxSurfaceKind kind;
  final Color? color;
  final ShapeBorder? shape;
  final BorderRadiusGeometry? borderRadius;
  final Clip clipBehavior;
  final bool borderOnForeground;
  final double elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final Duration animationDuration;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final base =
        color ??
        switch (kind) {
          FluxSurfaceKind.solid => colors.surface,
          FluxSurfaceKind.clear => FluxSwatches.transparent,
          FluxSurfaceKind.card => theme.cardTheme.color ?? colors.panel,
          FluxSurfaceKind.panel => colors.panel,
        };
    final tint = surfaceTintColor;
    final fill = tint == null || tint.a == 0 || elevation == 0
        ? base
        : Color.alphaBlend(
            tint.withValues(alpha: (.035 + .015 * elevation).clamp(0.0, .14)),
            base,
          );
    final outline =
        shape ??
        RoundedSuperellipseBorder(
          borderRadius: borderRadius ?? BorderRadius.zero,
        );
    // 表面只绘制背景和轮廓，保留标题栏、按钮等父级设置的文本样式。
    if (animationDuration != Duration.zero &&
        !isReducedMotionEnabled(context)) {
      return TweenAnimationBuilder<Color?>(
        duration: animationDuration,
        curve: Curves.easeOut,
        tween: ColorTween(end: fill),
        builder: (context, value, child) =>
            _paint(context, theme, value!, outline, child!),
        child: child,
      );
    }
    return _paint(context, theme, fill, outline, child);
  }

  Widget _paint(
    BuildContext context,
    FluxThemeData theme,
    Color fill,
    ShapeBorder outline,
    Widget content,
  ) {
    final direction = Directionality.maybeOf(context);
    if (clipBehavior != Clip.none) {
      content = switch (outline) {
        RoundedSuperellipseBorder(:final borderRadius) => ClipRSuperellipse(
          borderRadius: borderRadius.resolve(direction),
          clipBehavior: clipBehavior,
          child: content,
        ),
        RoundedRectangleBorder(:final borderRadius) => ClipRRect(
          borderRadius: borderRadius.resolve(direction),
          clipBehavior: clipBehavior,
          child: content,
        ),
        _ => ClipPath(
          clipper: ShapeBorderClipper(shape: outline, textDirection: direction),
          clipBehavior: clipBehavior,
          child: content,
        ),
      };
    }
    // 描边从无到有、投影升降都只更新绘制。切换包装节点会重建输入连接，
    // 还会使长按或拖动中的识别器退出手势竞争。
    final stroke =
        shape != null &&
        (outline is! OutlinedBorder || outline.side.style != BorderStyle.none);
    return _SurfacePaint(
      painter: _SurfacePainter(
        outline: outline,
        direction: direction,
        fill: fill,
        clear: kind == FluxSurfaceKind.clear && color == null,
        rectangle: shape == null && borderRadius == null,
        panel: kind == FluxSurfaceKind.panel,
        elevation: elevation,
        shadow: shadowColor ?? theme.colors.shadow,
        stroke: stroke && !borderOnForeground,
      ),
      foregroundPainter: stroke && borderOnForeground
          ? _SurfaceBorder(outline, direction)
          : null,
      child: content,
    );
  }
}

/// 命中检测发生在布局之后，此时绘制委托可能还没有收到新尺寸。
/// 直接使用当前布局边界，矩形不分配路径，异形表面与投影复用外轮廓。
class _SurfacePaint extends CustomPaint {
  const _SurfacePaint({
    required super.painter,
    super.foregroundPainter,
    required super.child,
  });

  @override
  RenderCustomPaint createRenderObject(BuildContext context) =>
      _RenderSurface(painter: painter, foregroundPainter: foregroundPainter);
}

class _RenderSurface extends RenderCustomPaint {
  _RenderSurface({super.painter, super.foregroundPainter});

  @override
  Rect get paintBounds {
    final layer = painter! as _SurfacePainter;
    return layer.elevation > 0 && layer.shadow.a != 0
        ? super.paintBounds.inflate(layer.profile.outset)
        : super.paintBounds;
  }

  @override
  bool hitTestSelf(Offset position) {
    final layer = painter! as _SurfacePainter;
    return !layer.clear &&
        (layer.rectangle || layer._outer(size).contains(position));
  }
}

class _SurfaceBorder extends CustomPainter {
  _SurfaceBorder(this.outline, this.direction);

  final ShapeBorder outline;
  final TextDirection? direction;

  @override
  void paint(Canvas canvas, Size size) {
    outline.paint(canvas, Offset.zero & size, textDirection: direction);
  }

  @override
  bool shouldRepaint(_SurfaceBorder oldDelegate) =>
      outline != oldDelegate.outline || direction != oldDelegate.direction;
}

class _SurfacePainter extends CustomPainter {
  _SurfacePainter({
    required this.outline,
    required this.direction,
    required this.fill,
    required this.clear,
    required this.rectangle,
    required this.panel,
    required this.elevation,
    required this.shadow,
    required this.stroke,
  });

  final ShapeBorder outline;
  final TextDirection? direction;
  final Color fill;
  final bool clear;
  final bool rectangle;
  final bool panel;
  FluxShadow get profile => FluxShadow.forElevation(elevation);
  final double elevation;
  final Color shadow;
  final bool stroke;

  Path? _path;
  Size? _size;

  Path _outer(Size size) {
    if (_path == null || _size != size) {
      _size = size;
      _path = outline.getOuterPath(
        Offset.zero & size,
        textDirection: direction,
      );
    }
    return _path!;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    if (elevation > 0 && shadow.a != 0) {
      profile.paint(
        canvas,
        rect,
        shape: outline,
        direction: direction,
        color: shadow,
        opacity: panel ? elevation / FluxShadow.panelElevation : elevation,
      );
    }
    if (fill.a != 0) {
      final paint = Paint()..color = fill;
      if (rectangle) {
        canvas.drawRect(rect, paint);
      } else if (outline.preferPaintInterior) {
        outline.paintInterior(canvas, rect, paint, textDirection: direction);
      } else {
        canvas.drawPath(_outer(size), paint);
      }
    }
    if (stroke) outline.paint(canvas, rect, textDirection: direction);
  }

  @override
  bool shouldRepaint(_SurfacePainter oldDelegate) =>
      outline != oldDelegate.outline ||
      direction != oldDelegate.direction ||
      fill != oldDelegate.fill ||
      rectangle != oldDelegate.rectangle ||
      panel != oldDelegate.panel ||
      elevation != oldDelegate.elevation ||
      shadow != oldDelegate.shadow ||
      stroke != oldDelegate.stroke;
}

class FluxCard extends StatelessWidget {
  const FluxCard({
    super.key,
    required this.child,
    this.color,
    this.shape,
    this.margin,
    this.clipBehavior,
    this.elevation,
    this.shadowColor,
  });

  final Widget child;
  final Color? color;
  final ShapeBorder? shape;
  final EdgeInsetsGeometry? margin;
  final Clip? clipBehavior;
  final double? elevation;
  final Color? shadowColor;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = theme.cardTheme;
    return Padding(
      padding: margin ?? style.margin ?? const EdgeInsets.all(4),
      child: FluxSurface(
        kind: FluxSurfaceKind.card,
        color: color,
        shape:
            shape ??
            style.shape ??
            RoundedSuperellipseBorder(
              borderRadius: theme.shapes.borderRadius(12),
            ),
        clipBehavior: clipBehavior ?? Clip.none,
        surfaceTintColor: style.surfaceTintColor,
        elevation: elevation ?? style.elevation ?? 0,
        shadowColor: shadowColor,
        child: child,
      ),
    );
  }
}
