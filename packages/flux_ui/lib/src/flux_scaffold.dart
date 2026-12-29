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
    final material =
        (top is FluxPageBar ? top.backgroundMode : null) ??
        style?.backgroundMode ??
        FluxBarBackground.blur;
    final scrollsUnder = style != null && material.showsContentBehind(context);
    final underTop = (extendBodyBehindAppBar && top != null) || scrollsUnder;
    final underBottom = extendBody && bottom != null;
    final content = scroll != null || extendBodyBehindAppBar || extendBody
        ? LayoutBuilder(
            builder: (context, constraints) {
              final geometry = constraints as _BodyConstraints;
              return MediaQuery(
                data: bodyMedia.copyWith(
                  padding: bodyMedia.padding.copyWith(
                    top: extendBodyBehindAppBar && underTop
                        ? math.max(bodyMedia.padding.top, geometry.top)
                        : null,
                    bottom: underBottom
                        ? math.max(bodyMedia.padding.bottom, geometry.bottom)
                        : null,
                  ),
                ),
                child: FluxPlatformViewRegion(
                  insets: EdgeInsets.only(
                    top: underTop ? geometry.top : 0,
                    bottom: underBottom ? geometry.bottom : 0,
                  ),
                  child:
                      scroll?.call(scrollsUnder ? geometry.top : 0) ??
                      bodyContent,
                ),
              );
            },
          )
        : MediaQuery(
            data: bodyMedia,
            child: FluxPlatformViewRegion(child: bodyContent),
          );
    final layout = _PageLayout(
      topSize: topSize,
      keyboard: keyboard,
      // 内层页面的 padding 可能还含外层悬浮底栏，定位只计算系统遮挡。
      safe: data.viewPadding,
      direction: Directionality.of(context),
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
              LayoutId(id: _Slot.content, child: content),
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
            ],
          ),
        ),
      ),
    );
  }
}

enum _Slot { content, top, bottom, action }

/// 扩展正文时通过同一轮布局下发遮挡区，不额外调度一帧去量底栏高度。
class _BodyConstraints extends BoxConstraints {
  const _BodyConstraints({
    required double width,
    required double height,
    required this.top,
    required this.bottom,
  }) : super(maxWidth: width, maxHeight: height);
  final double top;
  final double bottom;

  @override
  bool operator ==(Object other) =>
      other is _BodyConstraints &&
      other.top == top &&
      other.bottom == bottom &&
      super == other;
  @override
  int get hashCode => Object.hash(super.hashCode, top, bottom);
}

class _PageLayout extends MultiChildLayoutDelegate {
  _PageLayout({
    required this.topSize,
    required this.keyboard,
    required this.safe,
    required this.direction,
    required this.underTop,
    required this.underBottom,
  });
  final double topSize;
  final double keyboard;
  final EdgeInsets safe;
  final TextDirection direction;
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
    final y = underTop ? 0.0 : top;
    final inset = underBottom && keyboard <= bottom
        ? 0.0
        : math.max(keyboard, bottom);
    final height = math.max(0.0, size.height - y - inset);
    layoutChild(
      _Slot.content,
      _BodyConstraints(
        width: size.width,
        height: height,
        top: top,
        bottom: keyboard > bottom ? 0 : bottom,
      ),
    );
    positionChild(_Slot.content, Offset(0, y));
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
      positionChild(_Slot.action, Offset(math.max(0, x), math.max(0, y)));
    }
  }

  @override
  bool shouldRelayout(_PageLayout oldDelegate) =>
      topSize != oldDelegate.topSize ||
      keyboard != oldDelegate.keyboard ||
      safe != oldDelegate.safe ||
      direction != oldDelegate.direction ||
      underTop != oldDelegate.underTop ||
      underBottom != oldDelegate.underBottom;
}
