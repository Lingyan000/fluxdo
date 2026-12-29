import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'blur_settings.dart';
import 'flux_edge_border.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';

/// 物理像素下的背景模糊和遮色。深色表面需要更多遮色保护浅色正文。
@immutable
class FluxBlurRecipe {
  const FluxBlurRecipe._(this.blurSigmaPx, this.tintAlpha, this.tintDarkAlpha);

  final double blurSigmaPx;
  final double tintAlpha;
  final double tintDarkAlpha;

  double tintAlphaFor(bool isDark) => isDark ? tintDarkAlpha : tintAlpha;

  static const navigation = FluxBlurRecipe._(14, .32, .32);
  static const toolbar = FluxBlurRecipe._(32, .56, .70);
  static const menu = FluxBlurRecipe._(48, .74, .80);
  static const sheet = FluxBlurRecipe._(64, .80, .86);

  /// 工具栏展开为面板时，原地调整单个滤镜的半径与遮色。
  static FluxBlurRecipe lerp(FluxBlurRecipe a, FluxBlurRecipe b, double t) {
    if (t <= 0) return a;
    if (t >= 1) return b;
    return FluxBlurRecipe._(
      ui.lerpDouble(a.blurSigmaPx, b.blurSigmaPx, t)!,
      ui.lerpDouble(a.tintAlpha, b.tintAlpha, t)!,
      ui.lerpDouble(a.tintDarkAlpha, b.tintDarkAlpha, t)!,
    );
  }
}

/// 局部模糊表面。滤镜和底色位于内容后面，开关切换不会重挂输入控件。
class FluxBlurSurface extends StatelessWidget {
  const FluxBlurSurface({
    super.key,
    required this.radius,
    required this.child,
    this.recipe = FluxBlurRecipe.navigation,
    this.enabled = true,
    this.tintColor,
    this.bottomFlat = false,
    this.drawBorder = true,
  }) : shape = null;

  /// 外层已按动画轮廓裁切并管理投影时，只绘制局部背景和可选描边。
  const FluxBlurSurface.shaped({
    super.key,
    required ShapeBorder this.shape,
    required this.child,
    this.recipe = FluxBlurRecipe.navigation,
    this.enabled = true,
    this.tintColor,
    this.drawBorder = true,
  }) : radius = 0,
       bottomFlat = false;

  final double radius;
  final ShapeBorder? shape;
  final Widget child;
  final FluxBlurRecipe recipe;
  final bool enabled;
  final Color? tintColor;
  final bool bottomFlat;
  final bool drawBorder;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final settings = BlurSettingsScope.of(context);
    final blur = settings.allowsBlur(
      highContrast: MediaQuery.highContrastOf(context),
      locallyEnabled: enabled,
    );
    final tint = tintColor ?? theme.colors.blurTint;
    final opacity = recipe.tintAlphaFor(theme.brightness == Brightness.dark);
    Widget background = ColoredBox(
      color: tint.withValues(alpha: blur ? opacity + .08 : 1),
    );
    if (blur) {
      final sigma = recipe.blurSigmaPx / MediaQuery.devicePixelRatioOf(context);
      background = BackdropFilter(
        filter: ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: ui.TileMode.clamp,
        ),
        child: background,
      );
    }
    final corner = Radius.circular(theme.shapes.resolve(radius));
    final borderRadius = bottomFlat
        ? BorderRadius.vertical(top: corner)
        : BorderRadius.all(corner);
    final outline =
        shape ?? RoundedSuperellipseBorder(borderRadius: borderRadius);
    Widget body = Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(child: background),
        child,
      ],
    );
    body = DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: drawBorder && outline is RoundedSuperellipseBorder
            ? FluxEdgeBorder.resolve(
                context,
                borderRadius: outline.borderRadius,
                surface: tint,
              )
            : outline,
      ),
      child: body,
    );
    if (shape != null) return body;
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: outline,
        shadows: settings.shadows
            ? [FluxShadow.low.decoration(theme.colors.shadow)]
            : null,
      ),
      child: ClipRSuperellipse(borderRadius: borderRadius, child: body),
    );
  }
}
