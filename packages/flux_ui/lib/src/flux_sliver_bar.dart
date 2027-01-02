import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_bar_surface.dart';
import 'flux_page_bar.dart';
import 'flux_pinned_header.dart';
import 'flux_scroll_metrics.dart';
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

  /// 替代默认大标题的摘要区。滚入磨砂顶栏时只模糊经过栏后的部分。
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
    final remaining = math.max(0.0, maxExtent - shrinkOffset);
    final open = math.max(0.0, remaining - minExtent);
    final custom = bar.expandedContent;
    final expanded = bar.large && open > (custom == null ? 40 : 0);
    final height = math.max(minExtent, remaining);
    final mode = bar.backgroundMode ?? FluxBarBackground.solid;
    // 只让固定的工具行衔接正文，展开区保持清晰。短列表回弹和回顶时释放滤镜。
    final pinnedEdge = bar.pinned && mode.hasFadingEdge;
    final surfaceMode = pinnedEdge ? FluxBarBackground.solid : mode;
    final overlay =
        pinnedEdge &&
        shrinkOffset > 0 &&
        mode.showsContentBehind(context) &&
        _hasScrolledContent(context);
    // 紧凑标题出现后，摘要剩余部分仍在栏后连续滚出，避免滤镜的底图突然消失。
    final summaryHeight = overlay ? remaining : open;
    return FluxBarSurface(
      mode: overlay ? null : surfaceMode,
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
          if (custom != null && summaryHeight > 0)
            Positioned(
              top: overlay ? 0 : minExtent,
              height: summaryHeight,
              left: 0,
              right: 0,
              child: ClipRect(
                child: OverflowBox(
                  minHeight: maxExtent - minExtent,
                  maxHeight: maxExtent - minExtent,
                  alignment: Alignment.bottomCenter,
                  child: ExcludeSemantics(
                    excluding: !expanded,
                    child: IgnorePointer(ignoring: !expanded, child: custom),
                  ),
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
          // 工具行最后绘制，沿用页面顶栏的渐隐范围、着色器回退和命中区域。
          Positioned(
            key: const ValueKey('toolbar'),
            left: 0,
            right: 0,
            top: 0,
            height: minExtent,
            child: FluxPageBar(
              toolbarHeight: bar.toolbarHeight,
              title: expanded ? null : bar.title,
              backgroundMode: overlay ? mode : null,
              backgroundColor: overlay
                  ? bar.backgroundColor
                  : FluxSwatches.transparent,
              foregroundColor: bar.iconTheme?.color,
              centerTitle: bar.centerTitle,
            ),
          ),
        ],
      ),
    );
  }

  bool _hasScrolledContent(BuildContext context) {
    final position = Scrollable.of(context).position;
    // 恢复滚动位置的首轮布局已有折叠量，视口还没提交正文长度。
    return !position.hasContentDimensions || position.extentAboveViewport > 0;
  }
}
