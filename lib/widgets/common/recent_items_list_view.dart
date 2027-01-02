import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 针对经常反向滚动的静态列表，只保留刚离开布局范围的条目。
/// 不改变视口和预加载距离。保留期间组件仍挂载，持续播放的内容应排除。
class RecentItemsListView extends ListView {
  RecentItemsListView({
    super.key,
    this.header,
    required super.controller,
    required super.padding,
    required super.itemCount,
    required IndexedWidgetBuilder itemBuilder,
    required this.canRetain,
    required this.capacity,
  }) : assert(capacity >= 0),
       super.builder(
         addAutomaticKeepAlives: false,
         itemBuilder: (context, index) {
           // 回滑时框架从保活区直接取回原条目，不调用 builder。只有列表
           // 重建时才会再次请求保活区的索引，此时直接卸载旧条目，避免
           // 分页、筛选后把已离屏的整批卡片重新构建一遍。
           final list = (context as SliverMultiBoxAdaptorElement).renderObject;
           if (list is _RenderRecentList && list._recent.containsKey(index)) {
             return null;
           }
           return itemBuilder(context, index);
         },
       );

  /// 列表内随内容滚动的头部，不占条目索引，也不参与保活。
  final Widget? header;
  final bool Function(int index) canRetain;
  final int capacity;

  @override
  List<Widget> buildSlivers(BuildContext context) => [
    if (header != null) SliverToBoxAdapter(child: header),
    ...super.buildSlivers(context),
  ];

  @override
  Widget buildChildLayout(BuildContext context) => _RecentSliverList(
    delegate: childrenDelegate,
    capacity: capacity,
    canRetain: canRetain,
  );
}

class _RecentSliverList extends SliverList {
  const _RecentSliverList({
    required super.delegate,
    required this.capacity,
    required this.canRetain,
  });

  final bool Function(int index) canRetain;
  final int capacity;

  @override
  _RenderRecentList createRenderObject(BuildContext context) =>
      _RenderRecentList(
        context as SliverMultiBoxAdaptorElement,
        capacity,
        canRetain,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderRecentList renderObject,
  ) {
    renderObject
      ..capacity = capacity
      ..canRetain = canRetain;
  }
}

class _RenderRecentList extends RenderSliverList with WidgetsBindingObserver {
  _RenderRecentList(
    RenderSliverBoxChildManager manager,
    this.capacity,
    this.canRetain,
  ) : super(childManager: manager);

  int capacity;
  bool Function(int index) canRetain;
  final _recent = <int, SliverMultiBoxAdaptorParentData>{};

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void detach() {
    WidgetsBinding.instance.removeObserver(this);
    super.detach();
  }

  @override
  void didHaveMemoryPressure() {
    if (_recent.isEmpty) return;
    for (final data in _recent.values) {
      data.keepAlive = false;
    }
    markNeedsLayout();
  }

  @override
  void insert(RenderBox child, {RenderBox? after}) {
    super.insert(child, after: after);
    final data = child.parentData! as SliverMultiBoxAdaptorParentData;
    if (_recent.remove(data.index) != null) data.keepAlive = false;
  }

  @override
  void remove(RenderBox child) {
    final data = child.parentData! as SliverMultiBoxAdaptorParentData;
    // 从布局区域转入保活区也会调用 remove，此时 keptAlive 还未置位。
    if (data.keptAlive) _recent.remove(data.index);
    super.remove(child);
  }

  void _retain(RenderBox child) {
    final data = child.parentData! as SliverMultiBoxAdaptorParentData;
    final index = indexOf(child);
    if (capacity == 0 || data.keepAlive || !canRetain(index)) return;
    data.keepAlive = true;
    _recent[index] = data;
    if (_recent.length > capacity) {
      _recent.remove(_recent.keys.first)!.keepAlive = false;
    }
  }

  // 仅在条目将要回收时介入。由框架原有的 keepAlive 机制摘下和放回
  // 子树，不给每张卡加滚动监听、定时器或额外的组件层。
  @override
  void collectGarbage(int leadingGarbage, int trailingGarbage) {
    var child = firstChild;
    for (var i = 0; i < leadingGarbage; i++) {
      _retain(child!);
      child = childAfter(child);
    }
    child = lastChild;
    for (var i = 0; i < trailingGarbage; i++) {
      _retain(child!);
      child = childBefore(child);
    }
    super.collectGarbage(leadingGarbage, trailingGarbage);
  }
}
