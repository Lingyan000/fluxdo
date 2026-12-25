import 'package:flutter/widgets.dart';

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
    this.padding = const EdgeInsetsDirectional.only(
      start: FluxSpacing.medium,
      end: FluxSpacing.small,
    ),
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
  final Color? backgroundColor;

  /// 正文滚到顶栏下方时，在整条顶栏（含标签栏）底部绘制分隔线。
  final bool dividerOnScroll;

  @override
  Size get preferredSize =>
      Size.fromHeight(height + (bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final heading = DefaultTextStyle(
      style: theme.text.title.copyWith(color: colors.foreground),
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      child: title,
    );
    final toolbar = SizedBox(
      height: height,
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            ?leading,
            if (leading != null) const SizedBox(width: FluxSpacing.small),
            Expanded(
              child: titleIsHeader
                  ? Semantics(container: true, header: true, child: heading)
                  : heading,
            ),
            if (actions.isNotEmpty) const SizedBox(width: FluxSpacing.small),
            ...actions,
          ],
        ),
      ),
    );
    final bar = ColoredBox(
      color: backgroundColor ?? colors.surface,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          toolbar,
          if (bottom case final strip?)
            SizedBox(height: strip.preferredSize.height, child: strip),
        ],
      ),
    );
    return dividerOnScroll ? FluxScrollDivider(child: bar) : bar;
  }
}

/// 固定在列表上方的内容与列表共用本栏的 [ScrollNotificationObserver]。
/// 分隔线只覆盖底边，不改变高度或背景色。
class FluxScrollDivider extends StatefulWidget {
  const FluxScrollDivider({
    super.key,
    required this.child,
    this.enabled = true,
  });

  final Widget child;
  final bool enabled;

  @override
  State<FluxScrollDivider> createState() => _FluxScrollDividerState();
}

class _FluxScrollDividerState extends State<FluxScrollDivider> {
  ScrollNotificationObserverState? _observer;
  bool _scrolled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final observer = ScrollNotificationObserver.maybeOf(context);
    if (_observer == observer) return;
    _observer?.removeListener(_onScroll);
    _observer = observer;
    _observer?.addListener(_onScroll);
    _scrolled = false;
  }

  @override
  void didUpdateWidget(FluxScrollDivider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _scrolled = false;
  }

  void _onScroll(ScrollNotification notification) {
    if (!widget.enabled ||
        notification is! ScrollUpdateNotification ||
        notification.depth != 0) {
      return;
    }
    final metrics = notification.metrics;
    final scrolled = switch (metrics.axisDirection) {
      AxisDirection.down => metrics.extentBefore > 0,
      AxisDirection.up => metrics.extentAfter > 0,
      _ => null,
    };
    if (scrolled == null || _scrolled == scrolled) return;
    // 内嵌页面的通知也会冒泡。仅在跨越顶部时核实滚动区域归属。
    final source = notification.context;
    if (source != null &&
        source.findAncestorStateOfType<ScrollNotificationObserverState>() !=
            _observer) {
      return;
    }
    setState(() => _scrolled = scrolled);
  }

  @override
  void dispose() {
    _observer?.removeListener(_onScroll);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: _scrolled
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
