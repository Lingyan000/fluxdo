import 'package:flutter/widgets.dart';

import 'bar_toolbar.dart';
import 'flux_bar_surface.dart';
import 'flux_bar_theme.dart';
import 'flux_bar_transition.dart';
import 'flux_tab_controller.dart';
import 'flux_theme.dart';

/// 顶栏。宿主提供前导控件和操作，标题占用两者之间的剩余空间。
/// 组合标题可用 [Row]，其中的长文本应放进 [Flexible] 或 [Expanded]。
class FluxAppBar extends StatelessWidget implements PreferredSizeWidget {
  const FluxAppBar({
    super.key,
    required this.title,
    this.titleIsHeader = true,
    this.leading,
    this.actions = const <Widget>[],
    this.bottom,
    this.height = 56,
    this.padding = const EdgeInsets.symmetric(
      horizontal: FluxBarActionGroup.inset,
    ),
    this.backgroundMode,
    this.backgroundColor,
    this.dividerOnScroll = false,
  }) : assert(height > 0);

  final Widget title;

  /// 标题位置显示搜索框等交互控件时关闭标题语义。
  final bool titleIsHeader;
  final Widget? leading;
  final List<Widget> actions;

  /// 独占一行的内容，例如标签栏。使用完整宽度和自身声明的高度。
  final PreferredSizeWidget? bottom;

  /// 主操作行高度，不含 [bottom]。
  final double height;
  final EdgeInsetsGeometry padding;
  final FluxBarBackground? backgroundMode;
  final Color? backgroundColor;

  /// 正文滚到顶栏下方时，在整条顶栏（含标签栏）底部绘制分隔线。模糊时不叠线。
  final bool dividerOnScroll;

  @override
  Size get preferredSize =>
      Size.fromHeight(height + (bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final center =
        titleIsHeader && (FluxBarTheme.of(context).centerTitle ?? true);
    final heading = DefaultTextStyle(
      style: titleIsHeader
          ? FluxBarTheme.titleOf(context)
          : theme.text.title.copyWith(color: theme.colors.foreground),
      textAlign: center ? TextAlign.center : TextAlign.start,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      child: title,
    );
    final motion = FluxPageBarTransition.of(context);
    final toolbar = SizedBox(
      height: height,
      child: BarToolbar(
        padding: padding,
        leading: leading == null
            ? null
            : Center(
                widthFactor: 1,
                child: FluxBarActionGroup(
                  side: BarSide.leading,
                  child: leading!,
                ),
              ),
        middle: titleIsHeader
            ? Semantics(
                container: true,
                header: true,
                child: motion?.heading(heading) ?? heading,
              )
            : Padding(
                padding: EdgeInsetsDirectional.only(
                  start: leading == null ? 0 : FluxSpacing.small,
                  end: actions.isEmpty ? 0 : FluxSpacing.small,
                ),
                child: SizedBox(width: double.infinity, child: heading),
              ),
        trailing: actions.isEmpty
            ? null
            : FluxBarActionGroup.actions(actions, side: BarSide.trailing),
        centerMiddle: center,
        middleSpacing: titleIsHeader ? FluxSpacing.small : 0,
      ),
    );
    final mode =
        backgroundMode ??
        (backgroundColor?.a == 0
            ? null
            : FluxBarTheme.of(context).backgroundMode ??
                  FluxBarBackground.solid);
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        toolbar,
        if (bottom case final strip?)
          SizedBox(height: strip.preferredSize.height, child: strip),
      ],
    );
    final blur = mode?.usesBlur(context) ?? false;
    if (blur && backgroundMode == null) {
      return FluxScrollDivider(
        includePagedLists: true,
        builder: (context, scrolled, child) => FluxBarSurface(
          mode: scrolled ? mode : FluxBarBackground.solid,
          fadeBottom: true,
          color: backgroundColor,
          child: child,
        ),
        child: content,
      );
    }
    final bar = FluxBarSurface(
      mode: mode,
      fadeBottom: blur,
      color: backgroundColor,
      child: content,
    );
    final desktop =
        mode == FluxBarBackground.solid && FluxBarTheme.isDesktop(context);
    return dividerOnScroll || desktop
        ? FluxScrollDivider(
            enabled: !blur,
            includePagedLists: desktop || bottom != null,
            child: bar,
          )
        : bar;
  }
}

/// 固定在列表上方的内容与列表共用本栏的 [ScrollNotificationObserver]。
/// 分隔线只覆盖底边，不改变高度或背景色。
class FluxScrollDivider extends StatefulWidget {
  const FluxScrollDivider({
    super.key,
    required this.child,
    this.enabled = true,
    this.includePagedLists = false,
    this.searching = false,
    this.builder,
  });

  final Widget child;

  /// 暂停时隐藏滚动效果并忽略通知，恢复时沿用同一滚动区域的状态。
  final bool enabled;

  /// 横向分页内的纵向列表多经过一层视口。
  final bool includePagedLists;

  /// 搜索结果和保留在后台的原列表拥有不同的滚动状态。
  final bool searching;

  /// 可按是否有内容滚入顶栏下方来切换背景，滚动中不逐帧重建。
  final Widget Function(BuildContext context, bool scrolled, Widget child)?
  builder;

  @override
  State<FluxScrollDivider> createState() => _FluxScrollDividerState();
}

class _FluxScrollDividerState extends State<FluxScrollDivider> {
  ScrollNotificationObserverState? _observer;
  bool _scrolled = false;
  bool _beforeSearch = false;
  final _scrolledPages = <int>{};
  double? _page;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final observer = ScrollNotificationObserver.maybeOf(context);
    if (_observer == observer) return;
    if (widget.enabled) {
      _observer?.removeListener(_onScroll);
      observer?.addListener(_onScroll);
    }
    _observer = observer;
    _scrolledPages.clear();
    _page = null;
    _scrolled = false;
    _beforeSearch = false;
  }

  @override
  void didUpdateWidget(FluxScrollDivider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.searching != oldWidget.searching) {
      if (widget.searching) _beforeSearch = _scrolled;
      _scrolled = widget.searching ? false : _beforeSearch;
    }
    if (widget.searching && !widget.enabled) _scrolled = false;
    if (widget.enabled == oldWidget.enabled) return;
    if (widget.enabled) {
      _observer?.addListener(_onScroll);
    } else {
      _observer?.removeListener(_onScroll);
    }
  }

  void _onScroll(ScrollNotification notification) {
    if (!widget.enabled ||
        notification.depth > (widget.includePagedLists ? 1 : 0)) {
      return;
    }
    final metrics = notification.metrics;
    if (widget.includePagedLists &&
        notification.depth == 0 &&
        metrics is PageMetrics &&
        metrics.axis == Axis.horizontal) {
      if (notification is! ScrollUpdateNotification &&
          notification is! ScrollEndNotification) {
        return;
      }
      final page = metrics.page;
      if (page == null || !_owns(notification)) return;
      // 普通分页没有栏目索引。首轮布局中，列表的恢复通知会先于外层页码到达。
      if (_page == null && _scrolled && _scrolledPages.isEmpty) {
        _scrolledPages.add(page.round());
      }
      // jumpToPage 发出开始通知时已在目标页，不能据此反推离开页。
      // 横向通知只决定哪些页可见，纵向通知各自更新列表的遮挡状态。
      _page = page;
      _updateFromPages(page);
      return;
    }
    if (notification is! ScrollUpdateNotification) return;
    final scrolled = switch (metrics.axisDirection) {
      AxisDirection.down => metrics.extentBefore > 0,
      AxisDirection.up => metrics.extentAfter > 0,
      _ => null,
    };
    if (scrolled == null) return;
    if (notification.depth == 1) {
      final index =
          DirectionalTabBarView.maybePageIndexOf(notification.context) ??
          _page?.round();
      if (index != null) {
        if (_scrolledPages.contains(index) == scrolled ||
            !_owns(notification)) {
          return;
        }
        if (scrolled) {
          _scrolledPages.add(index);
        } else {
          _scrolledPages.remove(index);
        }
        _updateFromPages(_page ?? index.toDouble());
        return;
      }
    }
    // 内嵌页面的通知也会冒泡。仅在跨越顶部时核实滚动区域归属。
    if (_scrolled == scrolled || !_owns(notification)) return;
    setState(() => _scrolled = scrolled);
  }

  void _updateFromPages(double page) {
    final active =
        _scrolledPages.contains(page.floor()) ||
        _scrolledPages.contains(page.ceil());
    if (active != _scrolled) setState(() => _scrolled = active);
  }

  bool _owns(ScrollNotification notification) =>
      notification.context == null ||
      notification.context!
              .findAncestorStateOfType<ScrollNotificationObserverState>() ==
          _observer;

  @override
  void dispose() {
    if (widget.enabled) _observer?.removeListener(_onScroll);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scrolled = widget.enabled && _scrolled;
    final builder = widget.builder;
    if (builder != null) return builder(context, scrolled, widget.child);
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: scrolled
            ? Border(
                bottom: BorderSide(
                  color: FluxTheme.of(context).colors.border,
                  width: 0,
                ),
              )
            : null,
      ),
      child: widget.child,
    );
  }
}
