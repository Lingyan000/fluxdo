import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_bar_surface.dart';
import 'flux_page_bar.dart';
import 'flux_pinned_header.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 可折叠顶栏。折叠时只移动背景和标题，紧凑顶栏保留原来的返回热区。
class FluxSliverBar extends StatelessWidget {
  const FluxSliverBar({
    super.key,
    this.title,
    this.pinned = false,
    this.backgroundMode,
    this.toolbarHeight = FluxPageBar.standardHeight,
    this.expandedHeight = 152,
    this.backgroundColor,
    this.elevation = 0,
    this.iconTheme,
    this.background,
    this.centerTitle,
  }) : large = false,
       expandedContent = null;

  const FluxSliverBar.large({
    super.key,
    this.title,
    this.expandedContent,
    this.pinned = true,
    this.backgroundMode,
    this.toolbarHeight = 64,
    this.expandedHeight = 152,
    this.backgroundColor,
    this.elevation = 0,
    this.iconTheme,
    this.background,
    this.centerTitle,
  }) : large = true;

  final bool large;
  final Widget? title;

  /// 替代默认大标题的摘要区。装饰背景与摘要分开，折叠时摘要不会经过按钮下方。
  final Widget? expandedContent;
  final bool pinned;
  final double toolbarHeight;
  final double expandedHeight;
  final FluxBarBackground? backgroundMode;
  final Color? backgroundColor;
  final double elevation;
  final IconThemeData? iconTheme;
  final Widget? background;
  final bool? centerTitle;

  @override
  Widget build(BuildContext context) {
    final header = SliverPersistentHeader(
      pinned: pinned,
      delegate: _BarDelegate(
        this,
        MediaQuery.paddingOf(context).top,
        isReducedMotionEnabled(context),
      ),
    );
    return pinned ? PinnedHeaderContent(sliver: header) : header;
  }
}

class _BarDelegate extends SliverPersistentHeaderDelegate {
  _BarDelegate(this.bar, this.top, this.reduced);
  final FluxSliverBar bar;
  final double top;
  final bool reduced;
  @override
  double get minExtent => bar.toolbarHeight + top;
  @override
  double get maxExtent => math.max(minExtent, bar.expandedHeight + top);
  @override
  bool shouldRebuild(_BarDelegate oldDelegate) =>
      bar != oldDelegate.bar ||
      top != oldDelegate.top ||
      reduced != oldDelegate.reduced;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final theme = FluxTheme.of(context);
    final open = math.max(0.0, maxExtent - minExtent - shrinkOffset);
    final custom = bar.expandedContent;
    final expanded = bar.large && open > (custom == null ? 40 : 0);
    final height = math.max(minExtent, maxExtent - shrinkOffset);
    return FluxBarSurface(
      mode: bar.backgroundMode ?? FluxBarBackground.solid,
      color: bar.backgroundColor ?? theme.colors.surface,
      elevation: bar.elevation,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (bar.background != null && open > 0)
            Positioned(
              left: 0,
              right: 0,
              top: reduced ? 0 : -(maxExtent - height) * .28,
              height: maxExtent,
              child: Opacity(
                opacity: reduced || open >= 48 ? 1 : open / 48,
                child: bar.background,
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: minExtent,
            child: FluxPageBar(
              toolbarHeight: bar.toolbarHeight,
              title: expanded ? null : bar.title,
              backgroundColor: FluxSwatches.transparent,
              foregroundColor: bar.iconTheme?.color,
              centerTitle: bar.centerTitle,
            ),
          ),
          if (expanded && custom != null)
            Positioned(
              top: minExtent,
              bottom: 0,
              left: 0,
              right: 0,
              child: ClipRect(
                child: OverflowBox(
                  minHeight: maxExtent - minExtent,
                  maxHeight: maxExtent - minExtent,
                  alignment: Alignment.bottomCenter,
                  child: custom,
                ),
              ),
            )
          else if (expanded && bar.title != null)
            PositionedDirectional(
              start: 16,
              end: 16,
              bottom: math.min(24, open - 40),
              child: Semantics(
                header: true,
                namesRoute: true,
                child: DefaultTextStyle(
                  style: theme.textTheme.headlineMedium ?? theme.text.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: bar.centerTitle == true
                      ? TextAlign.center
                      : TextAlign.start,
                  child: bar.title!,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
