import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'composer_tools_anchor.dart';

const double kComposerIslandRadius = 18;
const double kComposerIslandInset = 12;
const double kComposerIslandBottomGap = 10;

/// 只负责玻璃与裁切；覆盖正文的布局由 ComposerEditorLayout 提供。
/// 材质遵循全局玻璃开关和档位，高对比度实色策略由 GlassSurface 统一处理。
class ComposerIsland extends StatelessWidget {
  const ComposerIsland({
    super.key,
    required this.child,
    this.toolsAnchor,
    this.padding,
    this.radius = kComposerIslandRadius,
    this.expansion = 0,
    this.docked = false,
  });
  final Widget child;
  final ComposerToolsAnchor? toolsAnchor;
  final EdgeInsetsGeometry? padding;
  final double radius;

  /// 与浮岛几何共用 0–1 进度，保持展开与收起的材质连续。
  final double expansion;

  /// 贴合键盘或底部面板顶边：取消底缝与左右留白，仅保留顶部圆角。
  final bool docked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final effectivePadding =
        padding ??
        (docked
            ? EdgeInsets.zero
            : const EdgeInsets.fromLTRB(
                kComposerIslandInset,
                0,
                kComposerIslandInset,
                kComposerIslandBottomGap,
              ));
    final borderSide = BorderSide(
      color: theme.colorScheme.outlineVariant.withValues(
        alpha: isDark ? 0.36 : 0.48,
      ),
      width: 0.6,
    );
    final outlineShape = RoundedSuperellipseBorder(
      borderRadius: docked
          ? BorderRadius.vertical(top: context.shapes.radius(radius))
          : context.shapes.borderRadius(radius),
      side: borderSide,
    );
    return Padding(
      padding: effectivePadding,
      child: KeyedSubtree(
        key: toolsAnchor?.surfaceKey,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(shape: outlineShape),
          child: GlassSurfaceFrame(
            key: const ValueKey('composer-island-surface'),
            radius: radius,
            bottomFlat: docked,
            recipe: GlassRecipe.lerp(
              GlassRecipe.toolbar,
              GlassRecipe.sheet,
              expansion,
            ),
            child: Material(
              color: Colors.transparent,
              child: docked && padding == null
                  // 贴合键盘时外壳铺满屏宽，内部补偿同宽水平边距，避免键盘开合时按钮横向跳动。
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: kComposerIslandInset,
                      ),
                      child: child,
                    )
                  : child,
            ),
          ),
        ),
      ),
    );
  }
}
