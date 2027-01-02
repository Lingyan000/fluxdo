import 'package:flutter/widgets.dart';

import 'bar_blur_host.dart';
import 'bar_region.dart';
import 'flux_app_bar.dart';
import 'flux_bar_surface.dart';
import 'flux_divider.dart';
import 'flux_sheet_corners.dart';
import 'flux_sheet_header.dart';
import 'flux_sheet_surface.dart';
import 'flux_theme.dart';
import 'sheet_scroll_edge.dart';

/// 普通操作面板默认显示拖柄，固定表单默认隐藏。
enum FluxSheetVariant { edge, card }

/// 统一布局标题、操作区与正文。由父级控制高度时保留当前约束，
/// 否则为软键盘和系统安全区留出空间。
class FluxSheetScaffold extends StatelessWidget {
  const FluxSheetScaffold({
    super.key,
    this.style = FluxSheetVariant.edge,
    this.header,
    this.headerBackground = FluxBarBackground.blur,
    this.overlayHeader = false,
    this.title,
    this.titleWidget,
    this.actions = const [],
    this.showCloseButton = true,
    this.onClose,
    this.showDragHandle,
    this.showTitleDivider = false,
    this.contentPadding = const EdgeInsets.fromLTRB(16, 0, 16, 16),
    this.maxHeightFactor = 0.9,
    this.expandToFill = false,
    this.bottomSafeArea = true,
    this.borderRadius,
    this.backgroundColor,
    this.footer,
    this.pageHost,
    this.scrollBuilder,
    this.child,
  }) : assert(pageHost == null || expandToFill),
       assert((child == null) != (scrollBuilder == null)),
       assert(scrollBuilder == null || (header == null && !showTitleDivider));

  /// 面板交互类型。
  final FluxSheetVariant style;

  /// 完整的自定义顶栏，由它统一提供拖柄、标题与操作区。
  final Widget? header;
  final FluxBarBackground headerBackground;

  /// 宿主已在滚动内容开头预留标题高度，正文可在滚动时经过标题下方。
  final bool overlayHeader;

  /// 标题文字(为空且无 [titleWidget] 时不显示标题栏)
  final String? title;

  /// 自定义标题(优先于 [title])
  final Widget? titleWidget;

  /// 标题栏末端的操作按钮。
  final List<Widget> actions;

  /// 是否在标题栏起始侧显示关闭按钮。
  final bool showCloseButton;

  /// 关闭需要回传结果或先由内容确认时使用。默认遵守当前路由的退出保护。
  final VoidCallback? onClose;

  /// 是否显示拖柄。未指定时按 [style] 决定。
  final bool? showDragHandle;

  /// 是否在标题栏下方显示分隔线
  final bool showTitleDivider;

  /// 内容内边距
  final EdgeInsetsGeometry contentPadding;

  /// 普通模式下高度上限(占屏比);[expandToFill] 为 true 时忽略
  final double maxHeightFactor;

  /// 是否撑满给定高度。用于 [DraggableScrollableSheet] 等已经定高的场景:
  /// 此时内容用 [Expanded] 撑满,且不再叠加键盘内边距(交由内容自身处理)。
  final bool expandToFill;

  /// 内容自带贴底操作栏时可自行消费底部安全区，让背景延伸至屏幕边缘。
  final bool bottomSafeArea;

  /// 面板底色，默认使用主题的表面色。
  final Color? backgroundColor;

  /// 调整高度时外壳与内容沿用同一条裁切轮廓。
  final BorderRadiusGeometry? borderRadius;

  /// 固定在内容下方、不随内容滚动的底部区域(如确认/提交按钮)。
  /// 位于内容滚动区之外,自带内边距,处于底部安全区内。
  final Widget? footer;

  /// 承载完整页面。顶栏、正文与底部操作同进退，安全区和圆角留在外壳。
  final Widget Function(BuildContext, Widget)? pageHost;

  /// 固定正文与已自行处理遮挡的自定义视口。
  final Widget? child;

  /// 标准标题下的滚动内容。在视口内部预留 `topInset`，首项刚好避开标题。
  final Widget Function(BuildContext context, double topInset)? scrollBuilder;

  bool get _hasTitle => header != null || title != null || titleWidget != null;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final cs = theme.colorScheme;
    final resolvedShowHandle = showDragHandle ?? style == FluxSheetVariant.edge;
    final color = backgroundColor ?? cs.surface;
    final buildScroll = scrollBuilder;
    final topInset = buildScroll == null
        ? 0.0
        : FluxSheetHeader.heightOf(
            context,
            showDragHandle: resolvedShowHandle,
            hasRow: _hasTitle || actions.isNotEmpty,
          );
    final overlay = overlayHeader || topInset > 0;
    // 标题只承接面板的两个上角，下边与正文相接。展开、收起和切页共用外壳的半径。
    final backdropRadius = overlay && headerBackground.hasFadingEdge
        ? (borderRadius ?? FluxSheetCorners.of(context).surface)
              .resolve(Directionality.of(context))
              .copyWith(bottomLeft: Radius.zero, bottomRight: Radius.zero)
        : null;
    final padded = Padding(
      padding: contentPadding,
      child: buildScroll == null
          ? child
          : Builder(builder: (context) => buildScroll(context, topInset)),
    );
    final body = overlay
        ? padded
        : SheetScrollEdge(
            mode: headerBackground,
            enabled: _hasTitle && !showTitleDivider,
            color: color,
            child: padded,
          );
    final content = expandToFill
        ? Expanded(child: body)
        : Flexible(child: body);

    final page = <Widget>[
      content,
      if (footer != null) SizedBox(width: double.infinity, child: footer),
    ];
    final heading =
        header ??
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: FluxBarActionGroup.inset,
          ),
          child: FluxSheetHeader(
            title: titleWidget ?? (title == null ? null : Text(title!)),
            actions: actions,
            showCloseButton: showCloseButton,
            onClose: onClose,
            showDragHandle: resolvedShowHandle,
          ),
        );
    final root = overlay
        ? _OverlayHeader(
            mode: headerBackground,
            backdropRadius: backdropRadius,
            color: color,
            heading: heading,
            child: SizedBox(
              width: double.infinity,
              child: Column(
                mainAxisSize: expandToFill
                    ? MainAxisSize.max
                    : MainAxisSize.min,
                children: page,
              ),
            ),
          )
        : Column(
            mainAxisSize: expandToFill ? MainAxisSize.max : MainAxisSize.min,
            children: [
              FluxBarSurface(
                // 非叠放时标题后方没有正文，滤镜只在实际滚动视口的上沿绘制。
                mode: headerBackground.hasFadingEdge
                    ? FluxBarBackground.solid
                    : headerBackground,
                color: color,
                child: heading,
              ),
              if (_hasTitle && showTitleDivider) const FluxDivider.region(),
              ...page,
            ],
          );
    final layout = SafeArea(
      top: false,
      bottom: bottomSafeArea,
      child: pageHost?.call(context, root) ?? root,
    );
    if (expandToFill) {
      return FluxSheetSurface(
        color: color,
        borderRadius: borderRadius,
        child: layout,
      );
    }

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FluxSheetSurface(
        color: color,
        maxHeightFactor: maxHeightFactor,
        child: layout,
      ),
    );
  }
}

/// 只有正文实际滑入标题区域后才启用采样。不随滚动距离调整模糊半径。
class _OverlayHeader extends StatelessWidget {
  const _OverlayHeader({
    required this.mode,
    required this.backdropRadius,
    required this.color,
    required this.heading,
    required this.child,
  });
  final FluxBarBackground mode;
  final BorderRadius? backdropRadius;
  final Color color;
  final Widget heading;
  final Widget child;

  @override
  Widget build(BuildContext context) => ScrollNotificationObserver(
    // 与页面顶栏共用分页状态，横滑期间覆盖两侧，停稳后跟随当前列表。
    child: FluxScrollDivider(
      includePagedLists: true,
      builder: (context, scrolled, body) => BarBlurHost.wrap(
        context,
        enabled: color.a == 1 && mode.usesBlur(context),
        measure: scrolled,
        child: BarSheetStack(
          color: color,
          children: [
            body,
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: FluxBarSurface(
                mode: mode,
                scrolledUnder: scrolled,
                backdropRadius: backdropRadius,
                fadeBottom: true,
                color: color,
                child: heading,
              ),
            ),
          ],
        ),
      ),
      child: child,
    ),
  );
}
