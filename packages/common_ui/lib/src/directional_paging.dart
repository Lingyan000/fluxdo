import 'package:material_ui/material_ui.dart';

import 'directional_horizontal_drag.dart';

ScrollPhysics _pagingPhysics(ScrollPhysics? parent) =>
    HorizontalDragScrollPhysics<DirectionalHorizontalDragGestureRecognizer>(
      DirectionalHorizontalDragGestureRecognizer.new,
      parent: parent,
    );

/// 使用方向判定的横向分页，分页布局、吸附与语义仍由 [PageView] 处理。
class DirectionalPageView extends StatelessWidget {
  const DirectionalPageView({
    super.key,
    this.controller,
    this.physics,
    this.onPageChanged,
    this.reverse = false,
    required this.children,
  });

  final PageController? controller;
  final ScrollPhysics? physics;
  final ValueChanged<int>? onPageChanged;
  final bool reverse;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => PageView(
    controller: controller,
    physics: _pagingPhysics(physics),
    onPageChanged: onPageChanged,
    reverse: reverse,
    children: children,
  );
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
