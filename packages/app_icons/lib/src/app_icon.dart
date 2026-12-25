// AppIcon —— 统一图标渲染 widget。
//
// 用法：
//   AppIcon(AppIcons.close)                          // 自绘图标
//   AppIcon(AppIcons.bookmark, fill: 1)              // 自绘图标 + fill 切换
//   AppIcon(AppIcons.favorite, fill: 1)              // 兼容字体图标
//
// 字体和自绘共用尺寸、颜色与填充参数。见 docs/icon-guidelines.md §状态与主题。
import 'package:material_ui/material_ui.dart';

import 'app_icons.dart';

class AppIcon extends StatelessWidget {
  /// 接受 [IconData]（字体图标）或 [AppIconSpec]（含自绘）。
  final Object icon;

  /// 0..1。null 时跟随 [IconTheme]（默认 0）。
  final double? fill;

  /// null 时跟随 [IconTheme]（默认 24）。
  final double? size;

  /// null 时跟随 [IconTheme]。
  final Color? color;

  /// 自绘 painter 的笔画粗细。仅自绘图标生效。
  final double strokeWidth;

  /// 独立图标的读屏名称。已有文字或按钮提示时无需重复设置。
  final String? semanticLabel;

  const AppIcon(
    this.icon, {
    super.key,
    this.fill,
    this.size,
    this.color,
    this.strokeWidth = 2.0,
    this.semanticLabel,
  }) : assert(
         icon is IconData || icon is AppIconSpec,
         'AppIcon.icon must be IconData or AppIconSpec',
       );

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final effectiveSize = size ?? theme.size ?? 24;
    final effectiveColor = color ?? theme.color ?? Colors.black;
    final opacity = theme.opacity ?? 1.0;
    final effectiveFill = fill ?? theme.fill ?? 0;

    final spec = icon is IconData
        ? AppFontIcon(icon as IconData)
        : icon as AppIconSpec;

    final child = switch (spec) {
      AppFontIcon(:final data) => Icon(
        data,
        size: effectiveSize,
        color: effectiveColor,
        fill: effectiveFill,
        semanticLabel: semanticLabel,
      ),
      // 搜索前缀和按钮可以有更大的点击区域，画布仍按图标本身的尺寸居中。
      AppCustomIcon(:final painterBuilder, :final designSize) => Center(
        widthFactor: 1,
        heightFactor: 1,
        child: CustomPaint(
          painter: painterBuilder(
            // 字体分支由 Icon 自行应用主题透明度，自绘只在这里合成一次。
            color: opacity == 1
                ? effectiveColor
                : effectiveColor.withValues(alpha: effectiveColor.a * opacity),
            fill: effectiveFill,
            strokeWidth: strokeWidth,
          ),
          size: Size(
            effectiveSize,
            effectiveSize * designSize.height / designSize.width,
          ),
        ),
      ),
    };
    if (spec is! AppCustomIcon) return child;
    final oriented =
        spec.matchTextDirection &&
            Directionality.maybeOf(context) == TextDirection.rtl
        ? Transform.flip(flipX: true, child: child)
        : child;
    return semanticLabel == null
        ? oriented
        : Semantics(label: semanticLabel, child: oriented);
  }
}
