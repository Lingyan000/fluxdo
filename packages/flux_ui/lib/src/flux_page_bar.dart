import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'adaptive_surface_colors.dart';
import 'bar_blur_host.dart';
import 'bar_search_transition.dart';
import 'bar_toolbar.dart';
import 'flux_app_bar.dart';
import 'flux_bar_actions.dart';
import 'flux_bar_transition.dart';
import 'flux_control_labels.dart';
import 'flux_divider.dart';
import 'flux_glyph.dart';
import 'flux_icon_button.dart';
import 'flux_bar_surface.dart';
import 'flux_search_bar.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'flux_bar_theme.dart';
import 'page_background.dart';

export 'bar_search_transition.dart'
    show FluxSearchAnchor, FluxSearchResultsTransition;
export 'bar_toolbar.dart' show FluxBarModeSwitcher;
export 'flux_bar_actions.dart';
export 'flux_bar_theme.dart';

export 'flux_bar_transition.dart'
    show FluxPageBarTransition, FluxPageBarRoute, FluxBarTabTransition;

/// 阅读页在正文标题可见时让导航与操作各自成组，滚动后并入固定顶栏。
enum FluxPageBarMode { standard, floating, pinned, search }

/// 桌面内容区的首层顶栏共用页面插画。作用域随页面树传递，弹窗不会继承。
class FluxPageBarScene extends InheritedWidget {
  const FluxPageBarScene({
    super.key,
    required this.enabled,
    required super.child,
  });

  final bool enabled;

  static FluxPageBarScene? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FluxPageBarScene>();

  static bool isActive(BuildContext context) =>
      maybeOf(context)?.enabled == true &&
      FluxBarTheme.isDesktop(context) &&
      !MediaQuery.highContrastOf(context) &&
      PageBackgroundScope.isActive(context);

  @override
  bool updateShouldNotify(FluxPageBarScene oldWidget) =>
      enabled != oldWidget.enabled;
}

class FluxPageBar extends StatelessWidget implements FluxBarWithBackground {
  const FluxPageBar({
    super.key,
    this.mode = FluxPageBarMode.standard,
    this.searchInPlace = false,
    this.title,
    this.leading,
    this.leadingOpacity,
    this.actions,
    this.actionsOpacity,
    this.bottom,
    this.automaticallyImplyLeading = true,
    this.primary = true,
    this.backgroundMode,
    this.highlightActions = false,
    this.backgroundColor,
    this.foregroundColor,
    this.surfaceTintColor,
    this.elevation = 0,
    this.shadowColor,
    this.scrolledUnderElevation,
    this.scrolledUnder,
    this.systemOverlayStyle,
    this.toolbarHeight,
    this.leadingWidth,
    this.titleSpacing,
    this.centerTitle,
    this.actionsPadding,
    this.groupActions = true,
    this.toolbarBuilder,
    this.clipBehavior = Clip.hardEdge,
  });

  static const double standardHeight = 56;
  static double searchFieldStart(BuildContext context) =>
      FluxBarActionGroup.inset +
      FluxTheme.of(context).density.minTarget +
      FluxSpacing.small;
  final FluxPageBarMode mode;

  /// 搜索只过滤原列表时，沿用列表和横向分页的滚动状态。
  final bool searchInPlace;
  final Widget? title;
  final Widget? leading;

  /// 页面转场时让导航图标和底色一起交接，保留原有布局位置。
  final Animation<double>? leadingOpacity;
  final List<Widget>? actions;

  /// 收起页内工具栏时同步显隐整个操作组，包括胶囊底色与可交互区域。
  final Animation<double>? actionsOpacity;
  final PreferredSizeWidget? bottom;
  final bool automaticallyImplyLeading;
  final bool primary;
  @override
  final FluxBarBackground? backgroundMode;

  /// 即使背景为实色，也保留操作组的边缘高光。
  final bool highlightActions;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final Color? surfaceTintColor;
  final Color? shadowColor;
  final double? elevation;
  final double? scrolledUnderElevation;

  /// 多份列表同时保活时，由页面指定当前可见列表是否已经滚入栏后。
  /// 未提供时按所在页面的滚动通知判断。
  final ValueListenable<bool>? scrolledUnder;
  final SystemUiOverlayStyle? systemOverlayStyle;
  final double? toolbarHeight;
  final double? leadingWidth;
  final double? titleSpacing;
  final bool? centerTitle;
  final EdgeInsetsGeometry? actionsPadding;

  /// 已自行布局整组背景与间距的工具栏（如文档编辑器）可直接交付整组控件。
  final bool groupActions;

  /// 在同一栏面内切换浏览、选择等工具行。高度、安全区和背景仍由外层持有。
  final Widget Function(BuildContext context, Widget toolbar)? toolbarBuilder;
  final Clip clipBehavior;

  @override
  Size get preferredSize => Size.fromHeight(
    (toolbarHeight ?? standardHeight) + (bottom?.preferredSize.height ?? 0),
  );

  double heightOf(BuildContext context) =>
      (toolbarHeight ??
          FluxBarTheme.of(context).toolbarHeight ??
          standardHeight) +
      (bottom?.preferredSize.height ?? 0);

  Widget _actionTransition(Widget group) {
    final opacity = actionsOpacity;
    if (opacity == null) return group;
    return ListenableBuilder(
      listenable: opacity,
      child: group,
      builder: (context, child) => Visibility(
        visible: opacity.value > 0,
        maintainSize: true,
        maintainAnimation: true,
        maintainState: true,
        child: Opacity(opacity: opacity.value, child: child),
      ),
    );
  }

  Widget? _leading(BuildContext context, FluxBarStyle style) {
    if (leading != null || !automaticallyImplyLeading) return leading;
    final route = ModalRoute.of(context);
    if (route == null || !route.impliesAppBarDismissal) return null;
    final close = route.fullscreenDialog;
    if (style.leadingBuilder case final builder?) {
      return builder(context, close);
    }
    final labels = FluxControlLabels.maybeOf(context);
    return FluxIconButton(
      label: close ? labels?.close : labels?.back,
      onPressed: () => Navigator.maybePop(context),
      icon: FluxGlyph(close ? FluxGlyphKind.close : FluxGlyphKind.back),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = FluxBarTheme.of(context);
    final barHeight = toolbarHeight ?? style.toolbarHeight ?? standardHeight;
    final desktopHost = FluxBarTheme.isDesktop(context);
    final bg =
        backgroundColor ??
        (desktopHost && style.backgroundColor?.a == 0
            ? theme.colors.surface
            : style.backgroundColor ?? theme.colors.surface);
    final material =
        backgroundMode ??
        (backgroundColor?.a == 0
            ? null
            : style.backgroundMode ??
                  (bg.a == 0 ? null : FluxBarBackground.solid));
    final foreground = foregroundColor ?? style.foregroundColor;
    final titleColor =
        style.titleTextStyle?.color ?? foreground ?? theme.colors.foreground;
    // 宿主提供成对的实色背景和前景时，操作区跟随它们，避免深底浅图标遇到浅色胶囊。
    final groupColor = backgroundColor?.a == 1 && foregroundColor != null
        ? Color.alphaBlend(foregroundColor!.withValues(alpha: .07), bg)
        : null;
    final iconData = (style.iconTheme ?? const IconThemeData()).copyWith(
      color: foregroundColor ?? style.iconTheme?.color ?? titleColor,
    );
    final actionData = (style.actionsIconTheme ?? iconData).copyWith(
      color: foregroundColor ?? style.actionsIconTheme?.color ?? iconData.color,
    );
    final reading = mode != FluxPageBarMode.standard;
    final motion =
        primary &&
            mode != FluxPageBarMode.search &&
            groupActions &&
            leadingOpacity == null
        ? FluxPageBarTransition.of(context)
        : null;
    Widget icons(IconThemeData data, Widget child) => IconTheme.merge(
      data: data,
      child: FluxBarActions(foregroundColor: data.color, child: child),
    );

    final start = _leading(context, style);
    final end = actions ?? const [];
    final pad = actionsPadding ?? style.actionsPadding;
    final input = mode == FluxPageBarMode.search;
    // 自带跨页转场的首页搜索和普通标题栏继续使用各自的布局。
    final localSearch =
        !desktopHost &&
        (input
            ? title is FluxSearchBar && start == null && end.length == 1
            : end.any((action) => action is FluxSearchAnchor));
    final center = !input && (centerTitle ?? style.centerTitle ?? true);
    final target = theme.density.minTarget;
    const inset = FluxBarActionGroup.inset;
    final label = title == null
        ? null
        : DefaultTextStyle(
            style: input
                ? style.titleTextStyle ??
                      (theme.textTheme.titleLarge ?? theme.text.title).copyWith(
                        color: titleColor,
                      )
                : FluxBarTheme.titleOf(context, foreground: titleColor),
            textAlign: center ? TextAlign.center : TextAlign.start,
            softWrap: false,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            child: input && localSearch
                ? SearchToolbarField(inset: inset, child: title!)
                : title!,
          );
    Widget navigation(Widget button) {
      final face = groupActions
          ? FluxBarActionGroup(
              color: groupColor,
              side: motion == null ? null : BarSide.leading,
              child: button,
            )
          : button;
      final opacity = leadingOpacity;
      return icons(
        iconData,
        Center(
          child: opacity == null
              ? face
              : FadeTransition(opacity: opacity, child: face),
        ),
      );
    }

    Widget trailing() {
      if (!groupActions) {
        return Row(mainAxisSize: MainAxisSize.min, children: end);
      }
      return FluxBarActionGroup.actions(
        end,
        color: groupColor,
        side: motion == null ? null : BarSide.trailing,
      );
    }

    final spacing =
        titleSpacing ??
        (center || start != null || reading
            ? FluxSpacing.small
            : FluxSpacing.medium);
    final line = BarToolbar(
      padding: EdgeInsetsDirectional.only(
        start: groupActions && (center || reading || start != null) ? inset : 0,
        end:
            groupActions && pad == null && (center || reading || end.isNotEmpty)
            ? inset
            : 0,
      ),
      leading: start == null
          ? null
          : SizedBox(width: leadingWidth ?? target, child: navigation(start)),
      middle: label == null
          ? null
          : input
          ? Padding(
              // 输入框只与实际存在的操作留间距，空侧与顶栏边缘对齐。
              padding: EdgeInsetsDirectional.only(
                start: start == null ? 0 : spacing,
                end: end.isEmpty ? 0 : spacing,
              ),
              child: label,
            )
          : Semantics(
              header: true,
              namesRoute: true,
              container: true,
              child: motion?.heading(label) ?? label,
            ),
      trailing: end.isEmpty && pad == null
          ? null
          : Padding(
              padding: pad ?? EdgeInsets.zero,
              child: end.isEmpty
                  ? const SizedBox.shrink()
                  : input && localSearch
                  ? SearchToolbarClose(child: icons(actionData, trailing()))
                  : _actionTransition(icons(actionData, trailing())),
            ),
      centerMiddle: center,
      middleSpacing: input ? 0 : spacing,
    );
    final foregroundLine = toolbarBuilder?.call(context, line) ?? line;
    final toolbar = localSearch
        ? SearchToolbarTransition(
            field: input ? title as FluxSearchBar : null,
            child: foregroundLine,
          )
        : foregroundLine;
    final content = SafeArea(
      top: primary,
      bottom: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SizedBox(
              height: barHeight,
              child: clipBehavior == Clip.none
                  ? toolbar
                  : ClipRect(clipBehavior: clipBehavior, child: toolbar),
            ),
          ),
          if (bottom != null)
            SizedBox(height: bottom!.preferredSize.height, child: bottom),
        ],
      ),
    );
    // 普通列表只有正文进入栏后才需要采样。阅读模式由页面管理吸顶状态。
    final edgeOnScroll =
        (input || (!reading && backgroundMode == null)) &&
        (material?.hasFadingEdge ?? false);
    final desktop = material == FluxBarBackground.solid && desktopHost;
    final illustrated =
        desktop &&
        primary &&
        backgroundColor == null &&
        FluxPageBarScene.isActive(context);
    final flat = material != FluxBarBackground.solid || reading || desktop;
    final base = flat ? 0.0 : elevation ?? 0;
    final raised = flat
        ? 0.0
        : scrolledUnderElevation ?? style.scrolledUnderElevation ?? 3;
    Widget surface(BuildContext context, bool scrolled, Widget child) {
      // 折叠栏与阅读页自行把正文画到栏后。只在实际取样时评估帧预算。
      final active = !edgeOnScroll || scrolled;
      final fading = active && (material?.usesFadingEdge(context) ?? false);
      // 渐变遮罩和模糊都自行衔接正文。高对比度等实色回退仍显示分隔线。
      final divider = desktop
          ? scrolled
          : mode == FluxPageBarMode.pinned && !fading;
      return BarBlurHost.wrap(
        context,
        // 回顶时停止采集帧耗时，已预热的滤镜仍可完成退场。
        enabled: primary && (material?.usesBlur(context) ?? false),
        measure: active,
        child: FluxBarSurface(
          mode: material,
          scrolledUnder: active,
          illustrated: illustrated,
          highlightActions: highlightActions,
          fadeBottom: !desktopHost,
          color: bg,
          elevation: scrolled ? raised : base,
          shadowColor: shadowColor ?? FluxSwatches.transparent,
          surfaceTintColor:
              surfaceTintColor ??
              style.surfaceTintColor ??
              (scrolled ? theme.colors.accent : null),
          child: reading || desktop || localSearch
              ? DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    border: divider
                        ? Border(bottom: FluxDivider.regionSideOf(context))
                        : null,
                  ),
                  child: child,
                )
              : child,
        ),
      );
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value:
          systemOverlayStyle ??
          style.systemOverlayStyle ??
          AdaptiveSurfaceColors.overlay(switch (material) {
            null => theme.colors.page,
            FluxBarBackground.blur => theme.colors.blurTint,
            FluxBarBackground.gradient ||
            FluxBarBackground.solid ||
            FluxBarBackground.translucent => Color.alphaBlend(
              bg,
              theme.colors.page,
            ),
          }, theme.colors.page),
      child: FluxScrollDivider(
        enabled:
            scrolledUnder == null &&
            (base != raised || edgeOnScroll || desktop),
        searching: input && !searchInPlace,
        includePagedLists:
            (edgeOnScroll || desktop) && (!input || searchInPlace),
        builder: scrolledUnder == null
            ? surface
            : (context, _, child) => ValueListenableBuilder<bool>(
                valueListenable: scrolledUnder!,
                child: child,
                builder: (context, scrolled, content) =>
                    surface(context, scrolled, content!),
              ),
        child: content,
      ),
    );
  }
}
