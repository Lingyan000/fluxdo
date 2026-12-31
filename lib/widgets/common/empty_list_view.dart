import 'package:flutter/widgets.dart';

/// 在提示栏下方的剩余空间居中，空列表也能下拉刷新。
class EmptyListView extends StatelessWidget {
  const EmptyListView({
    super.key,
    this.controller,
    this.physics = const AlwaysScrollableScrollPhysics(),
    this.padding = EdgeInsets.zero,
    required this.state,
    this.headers = const [],
  });

  final ScrollController? controller;
  final ScrollPhysics physics;
  final EdgeInsets padding;
  final Widget state;
  final List<Widget> headers;

  @override
  Widget build(BuildContext context) => CustomScrollView(
    controller: controller,
    physics: physics,
    slivers: [
      SliverToBoxAdapter(
        child: Padding(
          padding: padding.copyWith(bottom: 0),
          child: Column(children: headers),
        ),
      ),
      SliverFillRemaining(
        hasScrollBody: false,
        child: Padding(padding: padding.copyWith(top: 0), child: state),
      ),
    ],
  );
}
