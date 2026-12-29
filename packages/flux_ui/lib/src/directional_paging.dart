import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'directional_horizontal_drag.dart';

/// 横向分页与全屏返回、分类抽屉对齐的最小甩动速度（逻辑像素/秒）。
const double minPagingFlingVelocity = 365.0;

/// 抬高横向分页的最小甩动翻页速度，避免轻微误拖松手时被默认 50px/s 速度带翻。
class _PagingFlingPhysics extends ScrollPhysics {
  const _PagingFlingPhysics({super.parent});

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

/// 分页和宿主标签栏共用方向与甩动门槛，保留父级物理规则。
ScrollPhysics directionalPagingPhysics(ScrollPhysics? parent) =>
    directionalHorizontalScrollPhysics.applyTo(
      _PagingFlingPhysics(parent: parent),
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
    final resolvedPhysics = directionalPagingPhysics(physics);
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
