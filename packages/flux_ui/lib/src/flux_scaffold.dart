import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'bar_blur_host.dart';
import 'bar_region.dart';
import 'flux_bar_surface.dart';
import 'flux_page_bar.dart';
import 'flux_platform_view_clip.dart';
import 'flux_theme.dart';

/// 页面主体按实测栏高分配空间。键盘和底部安全区取较大值，嵌套页不重复避让。
class FluxScaffold extends StatelessWidget {
  const FluxScaffold({
    super.key,
    this.appBar,
    this.body,
    this.scrollBody,
    this.bottomNavigationBar,
    this.floatingActionButton,
    this.floatingToolbar,
    this.floatingToolbarAlignment = Alignment.bottomCenter,
    this.backgroundColor,
    this.resizeToAvoidBottomInset = true,
    this.extendBody = false,
    this.extendBodyBehindAppBar = false,
  }) : assert(body == null || scrollBody == null),
       assert(scrollBody == null || !extendBodyBehindAppBar);

  final PreferredSizeWidget? appBar;
  final Widget? body;

  /// 让可滚动内容从顶栏下面经过。参数是本轮布局测出的实际遮挡高度，
  /// 交给列表的顶部内边距和刷新指示器。固定工具、空态要在此高度以下排列。
  /// 与 [extendBodyBehindAppBar] 不同，子树无需再从 MediaQuery 取顶部占位。
  final Widget Function(double topInset)? scrollBody;
  final Widget? bottomNavigationBar;
  final Widget? floatingActionButton;

  /// 悬浮工具栏避开上下栏、安全区和键盘，不缩短正文视口。
  /// 底部对齐时，正文的 MediaQuery.padding.bottom 包含实测遮挡。
  /// 手动设置列表内边距时，在正文内读取这个值给末项留出空间。
  final Widget? floatingToolbar;

  /// 相对于可用区域对齐，使用 [AlignmentDirectional] 可跟随阅读方向。
  final AlignmentGeometry floatingToolbarAlignment;

  final Color? backgroundColor;
  final bool resizeToAvoidBottomInset;
  final bool extendBody;
  final bool extendBodyBehindAppBar;

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    final top = appBar;
    final bottom = bottomNavigationBar;
    final topSize = switch (top) {
      null => 0.0,
      FluxPageBar bar =>
        bar.heightOf(context) + (bar.primary ? data.padding.top : 0),
      _ => top.preferredSize.height + data.padding.top,
    };
    final keyboard = resizeToAvoidBottomInset ? data.viewInsets.bottom : 0.0;
    final theme = FluxTheme.of(context);
    var bodyMedia = data.removePadding(
      removeTop: top != null,
      removeBottom: bottom != null,
    );
    if (resizeToAvoidBottomInset) {
      bodyMedia = bodyMedia.removeViewInsets(removeBottom: true);
    }
    final bodyContent = body ?? const SizedBox.shrink();
    final scroll = scrollBody;
    final style = scroll == null || top == null
        ? null
        : FluxBarTheme.of(context);
    final explicitMode = top is FluxBarWithBackground
        ? top.backgroundMode
        : null;
    final material =
        explicitMode ?? style?.backgroundMode ?? FluxBarBackground.blur;
    final scrollsUnder = style != null && material.showsContentBehind(context);
    final underTop = (extendBodyBehindAppBar && top != null) || scrollsUnder;
    final underBottom = extendBody && bottom != null;
    // 工具栏插入、移除时保持同一棵正文子树，避免丢失列表位置。
    final content = LayoutBuilder(
      builder: (context, constraints) {
        final geometry = constraints as _BodyConstraints;
        final covered = EdgeInsets.only(
          top: underTop ? geometry.top : 0,
          bottom: underBottom ? geometry.bottom : 0,
        );
        final padding = bodyMedia.padding;
        return MediaQuery(
          data: bodyMedia.copyWith(
            padding: padding.copyWith(
              top: extendBodyBehindAppBar
                  ? math.max(padding.top, covered.top)
                  : null,
              bottom: math.max(
                padding.bottom,
                math.max(covered.bottom, geometry.toolbarBottom),
              ),
            ),
          ),
          child: FluxPlatformViewRegion(
            insets: covered,
            child: scroll?.call(scrollsUnder ? geometry.top : 0) ?? bodyContent,
          ),
        );
      },
    );
    final direction = Directionality.of(context);
    // 工作区已显示标签栏时，正文中的详情顶栏不再重复绘制同一幅插画。
    final scene = FluxPageBarScene.maybeOf(context);
    final layout = _PageLayout(
      topSize: topSize,
      keyboard: keyboard,
      // 内层页面的 padding 可能还含外层悬浮底栏，定位只计算系统遮挡。
      safe: data.viewPadding,
      direction: direction,
      toolbarAlignment: floatingToolbarAlignment.resolve(direction),
      toolbarKeyboard: data.viewInsets.bottom,
      underTop: underTop,
      underBottom: underBottom,
    );
    final viewport =
        underTop &&
            BarBlurHost.supported(data.size) &&
            material == FluxBarBackground.blur &&
            material.showsContentBehind(context)
        ? (data.size, data.devicePixelRatio)
        : null;
    return ColoredBox(
      color: backgroundColor ?? theme.colors.page,
      child: DefaultTextStyle(
        style: theme.text.body,
        child: ScrollNotificationObserver(
          child: BarRegionLayout(
            color: backgroundColor ?? theme.colors.page,
            viewport: viewport,
            delegate: layout,
            children: [
              LayoutId(
                id: _Slot.content,
                child: scene == null
                    ? content
                    : FluxPageBarScene(
                        enabled: scene.enabled && top == null,
                        child: content,
                      ),
              ),
              if (top != null)
                LayoutId(
                  id: _Slot.top,
                  child: MediaQuery(
                    data: data.removePadding(removeBottom: true),
                    child: style == null
                        ? top
                        : FluxBarTheme(
                            data: style.copyWith(backgroundMode: material),
                            child: top,
                          ),
                  ),
                ),
              if (bottom != null)
                LayoutId(
                  id: _Slot.bottom,
                  child: MediaQuery(
                    data: data.removePadding(removeTop: true),
                    child: bottom,
                  ),
                ),
              if (floatingActionButton case final button?)
                LayoutId(
                  id: _Slot.action,
                  child: MediaQuery(
                    data: data.removePadding(
                      removeBottom: true,
                      removeTop: true,
                    ),
                    child: button,
                  ),
                ),
              if (floatingToolbar case final toolbar?)
                LayoutId(
                  id: _Slot.toolbar,
                  child: MediaQuery(
                    data: data
                        .removeViewInsets(removeBottom: true)
                        .removePadding(
                          removeLeft: true,
                          removeTop: true,
                          removeRight: true,
                          removeBottom: true,
                        ),
                    child: toolbar,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _Slot { content, top, bottom, action, toolbar }

/// 扩展正文时通过同一轮布局下发遮挡区，不额外调度一帧去量底栏高度。
class _BodyConstraints extends BoxConstraints {
  const _BodyConstraints({
    required double width,
    required double height,
    required this.top,
    required this.bottom,
    required this.toolbarBottom,
  }) : super(maxWidth: width, maxHeight: height);
  final double top;
  final double bottom;
  final double toolbarBottom;

  @override
  bool operator ==(Object other) =>
      other is _BodyConstraints &&
      other.top == top &&
      other.bottom == bottom &&
      other.toolbarBottom == toolbarBottom &&
      super == other;
  @override
  int get hashCode => Object.hash(super.hashCode, top, bottom, toolbarBottom);
}

class _PageLayout extends MultiChildLayoutDelegate {
  _PageLayout({
    required this.topSize,
    required this.keyboard,
    required this.safe,
    required this.direction,
    required this.toolbarAlignment,
    required this.toolbarKeyboard,
    required this.underTop,
    required this.underBottom,
  });
  final double topSize;
  final double keyboard;
  final EdgeInsets safe;
  final TextDirection direction;
  final Alignment toolbarAlignment;
  final double toolbarKeyboard;
  final bool underTop, underBottom;

  @override
  void performLayout(Size size) {
    final full = BoxConstraints(
      minWidth: size.width,
      maxWidth: size.width,
      maxHeight: size.height,
    );
    double top = 0;
    double bottom = 0;
    if (hasChild(_Slot.top)) {
      top = layoutChild(
        _Slot.top,
        full.copyWith(maxHeight: math.min(topSize, size.height)),
      ).height;
      positionChild(_Slot.top, Offset.zero);
    }
    if (hasChild(_Slot.bottom)) {
      bottom = layoutChild(
        _Slot.bottom,
        full.copyWith(maxHeight: math.max(0, size.height - top)),
      ).height;
      positionChild(_Slot.bottom, Offset(0, size.height - bottom));
    }
    Rect? actionRect;
    if (hasChild(_Slot.action)) {
      final action = layoutChild(_Slot.action, BoxConstraints.loose(size));
      final x = direction == TextDirection.ltr
          ? size.width - safe.right - 16 - action.width
          : safe.left + 16;
      final y =
          size.height -
          math.max(safe.bottom, math.max(keyboard, bottom)) -
          16 -
          action.height;
      actionRect = Offset(math.max(0, x), math.max(0, y)) & action;
      positionChild(_Slot.action, actionRect.topLeft);
    }
    final y = underTop ? 0.0 : top;
    final inset = underBottom && keyboard <= bottom
        ? 0.0
        : math.max(keyboard, bottom);
    final height = math.max(0.0, size.height - y - inset);
    var toolbarBottom = 0.0;
    if (hasChild(_Slot.toolbar)) {
      final rect = _layoutToolbar(size, top, bottom, actionRect);
      if (!rect.isEmpty && toolbarAlignment.y >= 1) {
        // 相对正文底边计算，已缩短的键盘和底栏空间不再重复预留。
        toolbarBottom = y + height - rect.top;
      }
    }
    layoutChild(
      _Slot.content,
      _BodyConstraints(
        width: size.width,
        height: height,
        top: top,
        bottom: keyboard > bottom ? 0 : bottom,
        toolbarBottom: toolbarBottom,
      ),
    );
    positionChild(_Slot.content, Offset(0, y));
  }

  Rect _layoutToolbar(Size size, double top, double bottom, Rect? action) {
    final start = math.max(safe.top, top);
    final end = math.max(safe.bottom, math.max(toolbarKeyboard, bottom));
    final width = math.max(0.0, size.width - safe.horizontal);
    final height = math.max(0.0, size.height - start - end);
    // 窄窗先让出外边距，保留工具栏自己的内边距与操作热区。
    const minimum = FluxSpacing.touchTarget + 2 * FluxSpacing.small;
    final margin = ((math.min(width, height) - minimum) / 2).clamp(
      0.0,
      FluxSpacing.medium,
    );
    final obstacle = action == null || action.isEmpty
        ? null
        : action.inflate(FluxSpacing.small);
    // 单独悬浮时贴近底部安全区。与悬浮按钮并排时仍对齐下沿。
    final bottomMargin = toolbarAlignment.y >= 1 && obstacle == null
        ? math.min(margin, FluxSpacing.small)
        : margin;
    var area = EdgeInsets.fromLTRB(
      margin,
      margin,
      margin,
      bottomMargin,
    ).deflateRect(Rect.fromLTWH(safe.left, start, width, height));
    var maxHeight = area.height;
    if (obstacle != null && obstacle.overlaps(area)) {
      // 可并排时保持居中，发生碰撞才上移。横屏高度不足时给按钮让出一侧。
      final above = obstacle.top - area.top;
      if (above >= minimum) {
        maxHeight = above;
      } else {
        final reserved = direction == TextDirection.ltr
            ? area.right - obstacle.left
            : obstacle.right - area.left;
        area = EdgeInsetsDirectional.only(
          end: reserved.clamp(0.0, area.width),
        ).resolve(direction).deflateRect(area);
      }
    }
    final toolbar = layoutChild(
      _Slot.toolbar,
      BoxConstraints(maxWidth: area.width, maxHeight: maxHeight),
    );
    var rect = toolbarAlignment.inscribe(toolbar, area);
    if (obstacle != null && obstacle.overlaps(rect)) {
      rect = rect.translate(0, obstacle.top - rect.bottom);
    }
    positionChild(_Slot.toolbar, rect.topLeft);
    return rect;
  }

  @override
  bool shouldRelayout(_PageLayout oldDelegate) =>
      topSize != oldDelegate.topSize ||
      keyboard != oldDelegate.keyboard ||
      safe != oldDelegate.safe ||
      direction != oldDelegate.direction ||
      toolbarAlignment != oldDelegate.toolbarAlignment ||
      toolbarKeyboard != oldDelegate.toolbarKeyboard ||
      underTop != oldDelegate.underTop ||
      underBottom != oldDelegate.underBottom;
}
