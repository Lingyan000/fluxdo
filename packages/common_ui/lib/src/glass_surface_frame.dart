import 'package:material_ui/material_ui.dart';
import 'glass_settings.dart';
import 'glass_surface.dart';
import 'ui_shapes.dart';

export 'glass_edge_painter.dart';

/// 05294df6 导航玻璃的共用外壳：双层柔影、局部裁切和降级方向性边缘光。
/// 导航与编辑器只传尺寸，不各自维护一套阴影或描边参数。
class GlassSurfaceFrame extends StatelessWidget {
  const GlassSurfaceFrame({
    super.key,
    required this.radius,
    required this.child,
    this.enabled = true,
    this.recipe = GlassRecipe.navigation,
    this.bottomFlat = false,
  });

  /// Design radius; converted once for the clip, shader and fallback border.
  final double radius;
  final Widget child;
  final bool enabled;
  final GlassRecipe recipe;

  /// 底边平贴键盘或面板时仅保留顶部圆角，避免底部露出缝隙。
  final bool bottomFlat;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final resolvedRadius = context.shapes.resolve(radius);
    final borderRadius = bottomFlat
        ? BorderRadius.vertical(top: Radius.circular(resolvedRadius))
        : BorderRadius.circular(resolvedRadius);
    final shape = RoundedSuperellipseBorder(borderRadius: borderRadius);
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        // 主题关闭阴影时只靠边缘光勾出轮廓
        shadows: GlassSettingsScope.of(context).shadows
            ? [
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: isDark ? 0.052 : 0.068,
                  ),
                  blurRadius: isDark ? 7 : 8,
                  spreadRadius: -0.75,
                  offset: bottomFlat ? const Offset(0, -1) : Offset.zero,
                ),
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: isDark ? 0.010 : 0.014,
                  ),
                  blurRadius: isDark ? 3 : 3.5,
                  spreadRadius: -0.75,
                ),
              ]
            : null,
      ),
      child: ClipRSuperellipse(
        borderRadius: borderRadius,
        child: GlassSurface(
          recipe: recipe,
          shape: shape,
          enabled: enabled,
          drawFallbackBorder: false,
          fallbackBorderRadius: bottomFlat ? null : resolvedRadius,
          child: child,
        ),
      ),
    );
  }
}
