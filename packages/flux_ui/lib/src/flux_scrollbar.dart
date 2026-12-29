import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'flux_adaptive.dart';
import 'flux_theme.dart';

/// 采用主题配置的平台语义，桌面滚动条与内容内显式滚动条共享外观和输入能力。
class FluxScrollBehavior extends ScrollBehavior {
  const FluxScrollBehavior();

  // Scrollable 在依赖变化时会替换 ScrollPosition。这里只读取平台快照，
  // 颜色和输入密度由下游滚动条订阅，避免触摸后打断当前列表的惯性。
  @override
  TargetPlatform getPlatform(BuildContext context) =>
      context.getInheritedWidgetOfExactType<FluxTheme>()?.data.platform ??
      defaultTargetPlatform;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => getPlatform(context).isDesktopPlatform
      ? FluxScrollbar(controller: details.controller, child: child)
      : child;

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (getPlatform(context) != TargetPlatform.android) return child;
    return StretchingOverscrollIndicator(
      axisDirection: details.direction,
      clipBehavior: details.decorationClipBehavior ?? Clip.hardEdge,
      child: child,
    );
  }
}

/// 精确指针可以直接拖动滚动条。触屏默认只显示进度，避免与边缘手势竞争。
class FluxScrollbar extends StatelessWidget {
  const FluxScrollbar({
    super.key,
    required this.child,
    this.controller,
    this.thumbVisibility,
    this.thumbColor,
    this.thickness,
    this.radius,
    this.crossAxisMargin = 2,
    this.mainAxisMargin = 2,
  });
  final Widget child;
  final ScrollController? controller;
  final bool? thumbVisibility;
  final Color? thumbColor;
  final double? thickness;
  final Radius? radius;
  final double crossAxisMargin;
  final double mainAxisMargin;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final precise =
        FluxAdaptiveScope.maybeOf(context)?.input.pointer ??
        theme.platform.isDesktopPlatform;
    return RawScrollbar(
      controller: controller,
      interactive: precise,
      thumbVisibility: thumbVisibility,
      thickness: thickness ?? (precise ? 7 : 4),
      radius: radius ?? theme.shapes.radius(4),
      thumbColor:
          thumbColor ??
          theme.colors.secondary.withValues(alpha: precise ? .50 : .38),
      crossAxisMargin: crossAxisMargin,
      mainAxisMargin: mainAxisMargin,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: child,
      ),
    );
  }
}
