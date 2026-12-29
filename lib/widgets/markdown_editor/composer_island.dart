import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'composer_tools_anchor.dart';

const double kComposerIslandRadius = 18;
const double kComposerIslandInset = 8;
const double kComposerIslandBottomGap = 10;

/// 只负责背景和裁切，覆盖正文的布局由 ComposerEditorLayout 提供。
/// FluxBlurSurface 统一处理全局模糊开关和高对比度下的实色回退。
class ComposerIsland extends StatelessWidget {
  const ComposerIsland({
    super.key,
    required this.child,
    this.toolsAnchor,
    this.padding,
    this.radius = kComposerIslandRadius,
    this.expansion = 0,
    this.docked = false,
    this.bottomSafeInset = 0,
    this.surfaceKey = const ValueKey('composer-island-surface'),
  });
  final Widget child;
  final ComposerToolsAnchor? toolsAnchor;
  final EdgeInsetsGeometry? padding;
  final double radius;

  /// 与浮岛几何共用 0–1 进度，保持展开与收起的材质连续。
  final double expansion;

  /// 贴合键盘或底部面板顶边：取消底缝与左右留白，仅保留顶部圆角。
  final bool docked;

  /// 贴底抽屉的背景延伸到底部安全区，避免主屏幕指示条处露出空隙。
  final double bottomSafeInset;

  /// 工具栏使用默认标识，其他浮岛可自定义以避免冲突。
  final Key? surfaceKey;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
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
    final borderColor = theme.colorScheme.outlineVariant.withValues(
      alpha: isDark ? 0.36 : 0.48,
    );
    final outlineShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(radius),
      side: BorderSide(color: borderColor, width: 0.6),
    );
    final innerPadding = docked && padding == null
        ? EdgeInsets.fromLTRB(
            kComposerIslandInset,
            0,
            kComposerIslandInset,
            bottomSafeInset,
          )
        : (bottomSafeInset > 0
              ? EdgeInsets.only(bottom: bottomSafeInset)
              : EdgeInsets.zero);
    return Padding(
      padding: effectivePadding,
      child: KeyedSubtree(
        key: toolsAnchor?.surfaceKey,
        child: CustomPaint(
          foregroundPainter: docked
              ? _TopRoundedBorderPainter(
                  radius: context.shapes.resolve(radius),
                  color: borderColor,
                  strokeWidth: 0.6,
                )
              : null,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: docked
                ? const BoxDecoration()
                : ShapeDecoration(shape: outlineShape),
            child: FluxBlurSurface(
              key: surfaceKey,
              radius: radius,
              bottomFlat: docked,
              drawBorder: false,
              recipe: FluxBlurRecipe.lerp(
                FluxBlurRecipe.toolbar,
                FluxBlurRecipe.sheet,
                expansion,
              ),
              child: FluxSurface(
                color: FluxSwatches.transparent,
                child: Padding(padding: innerPadding, child: child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 贴边抽屉态仅绘制顶边与顶部圆角细线，避免贴屏边缘与底边出现多余接缝线。
class _TopRoundedBorderPainter extends CustomPainter {
  const _TopRoundedBorderPainter({
    required this.radius,
    required this.color,
    required this.strokeWidth,
  });

  final double radius;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final inset = strokeWidth / 2;
    final r = math.min(radius, math.min(size.width / 2, size.height));
    final path = Path()
      ..moveTo(inset, r)
      ..arcToPoint(Offset(r, inset), radius: Radius.circular(r))
      ..lineTo(size.width - r, inset)
      ..arcToPoint(Offset(size.width - inset, r), radius: Radius.circular(r));
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth,
    );
  }

  @override
  bool shouldRepaint(_TopRoundedBorderPainter oldDelegate) =>
      radius != oldDelegate.radius ||
      color != oldDelegate.color ||
      strokeWidth != oldDelegate.strokeWidth;
}
