import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

/// 所有对象工具条与菜单共享同一材质，统一跟随模糊、明暗与高对比度设置。
class ComposerObjectSurface extends StatelessWidget {
  const ComposerObjectSurface({
    super.key,
    required this.child,
    this.radius = 24,
    this.compact = false,
  });
  final Widget child;
  final double radius;
  final bool compact;
  @override
  Widget build(BuildContext context) => FluxBlurSurface(
    radius: radius,
    recipe: compact ? FluxBlurRecipe.toolbar : FluxBlurRecipe.menu,
    child: FluxSurface(color: FluxSwatches.transparent, child: child),
  );
}
