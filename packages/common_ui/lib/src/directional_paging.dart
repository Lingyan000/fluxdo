import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'directional_horizontal_drag.dart';

/// 抬高横向分页的最小甩动翻页速度，避免轻微误拖松手时被默认 50px/s 速度带翻。
class _PagingFlingPhysics extends ScrollPhysics {
  const _PagingFlingPhysics({super.parent});

  /// 与全屏返回和分类抽屉对齐的最小甩动速度（逻辑像素/秒）。
  static const double minPagingFlingVelocity = 365.0;

  @override
  _PagingFlingPhysics applyTo(ScrollPhysics? ancestor) =>
      _PagingFlingPhysics(parent: buildParent(ancestor));

  @override
  bool get allowImplicitScrolling =>
      parent?.allowImplicitScrolling ?? super.allowImplicitScrolling;

  @override
  bool get allowUserScrolling =>
      parent?.allowUserScrolling ?? super.allowUserScrolling;

  @override
  double get minFlingVelocity =>
      math.max(minPagingFlingVelocity, super.minFlingVelocity);
}

ScrollPhysics _pagingPhysics(ScrollPhysics? parent) =>
    HorizontalDragScrollPhysics<DirectionalHorizontalDragGestureRecognizer>(
      DirectionalHorizontalDragGestureRecognizer.new,
      parent: _PagingFlingPhysics(parent: parent),
    );

/// 使用方向判定的横向分页，分页布局、吸附与语义仍由 [PageView] 处理。
class DirectionalPageView extends StatelessWidget {
  const DirectionalPageView({
    super.key,
    this.controller,
    this.physics,
    this.onPageChanged,
    this.reverse = false,
    required List<Widget> this.children,
  }) : itemBuilder = null,
       itemCount = null;

  const DirectionalPageView.builder({
    super.key,
    this.controller,
    this.physics,
    this.onPageChanged,
    this.reverse = false,
    required NullableIndexedWidgetBuilder this.itemBuilder,
    this.itemCount,
  }) : children = null;

  final PageController? controller;
  final ScrollPhysics? physics;
  final ValueChanged<int>? onPageChanged;
  final bool reverse;
  final List<Widget>? children;
  final NullableIndexedWidgetBuilder? itemBuilder;
  final int? itemCount;

  @override
  Widget build(BuildContext context) {
    final resolvedPhysics = _pagingPhysics(physics);
    if (itemBuilder != null) {
      return PageView.builder(
        controller: controller,
        physics: resolvedPhysics,
        onPageChanged: onPageChanged,
        reverse: reverse,
        itemCount: itemCount,
        itemBuilder: itemBuilder!,
      );
    }
    return PageView(
      controller: controller,
      physics: resolvedPhysics,
      onPageChanged: onPageChanged,
      reverse: reverse,
      children: children!,
    );
  }
}

/// 保留 [TabBarView] 与 TabController 的双向同步，只替换分页手势。
class DirectionalTabBarView extends StatelessWidget {
  const DirectionalTabBarView({
    super.key,
    this.controller,
    this.physics,
    required this.children,
  });

  final TabController? controller;
  final ScrollPhysics? physics;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => TabBarView(
    controller: controller,
    // TabBarView 只在未传 physics 时自动加入 ClampingScrollPhysics。
    physics: _pagingPhysics(physics ?? const ClampingScrollPhysics()),
    children: children,
  );
}
