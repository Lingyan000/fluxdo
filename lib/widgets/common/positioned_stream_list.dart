import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderViewport, ScrollCacheExtent;
import 'package:positioned_sliver_list/positioned_sliver_list.dart';
// 0.2.5 的 ListController.jumpToIndex 会停止当前滚动活动。结构更新只需
// 请求引擎的同帧布局修正，使用这个固定版本的布局接口保留拖动和惯性。
// ignore: implementation_imports
import 'package:positioned_sliver_list/src/render_object.dart'
    show RenderSuperSliverList;

import '../../utils/idle_task.dart';
import 'sliver_item_background.dart';

/// 按稳定标识保留阅读位置，由列表引擎维护高度和索引定位。
class PositionedStreamList extends StatefulWidget {
  const PositionedStreamList({
    super.key,
    required this.scrollController,
    required this.listController,
    required this.itemKeys,
    required this.itemBuilder,
    required this.initialIndex,
    required this.positionKey,
    required this.cacheExtent,
    this.warmItem,
    this.fallbackAnchorKeys = const {},
    this.physics = const AlwaysScrollableScrollPhysics(
      parent: BouncingScrollPhysics(),
    ),
    this.addAutomaticKeepAlives = true,
    this.paintItemBackgrounds = false,
    this.leadingPaintExtent = 0,
    this.reverse = false,
    this.firstAnchorIndex = 0,
  });

  final ScrollController scrollController;
  final ListController listController;
  final List<String> itemKeys;
  final IndexedWidgetBuilder itemBuilder;
  final int? initialIndex;
  final Object positionKey;
  final double cacheExtent;

  /// 视口或其下方的缓存区附近有高成本条目时，空闲帧分批挂载附近的真实子树。
  final bool Function(int index)? warmItem;
  final Map<String, String> fallbackAnchorKeys;
  final ScrollPhysics physics;
  final bool addAutomaticKeepAlives;

  /// 将 [SliverItemBackground] 的底色统一画在所有列表项下方。
  final bool paintItemBackgrounds;

  /// 正向列表允许已缓存的内容绘制到顶栏后面，不扩大可见范围或改变索引定位。
  final double leadingPaintExtent;
  final bool reverse;

  /// 结构更新时从内容行保位，跳过加载提示等临时前缀。
  final int firstAnchorIndex;

  /// 子项内即将收起一段内容时调用（在改状态之前）。
  ///
  /// 引擎按视口上沿所在项的项内偏移保位：顶边已滚出视口的长项收起后，
  /// 项内偏移超出新高度，视口会直接越过其后若干项。这里改为下一趟布局
  /// 把该项底边留在当前屏幕位置，其后内容不动。顶边仍在视口内时不处理，
  /// 收起后其后内容自然上移。不在列表内（弹层等）时无操作。
  static void keepTrailingEdgeOnShrink(BuildContext context) {
    final element = context
        .getElementForInheritedWidgetOfExactType<_PositionedStreamItem>();
    final item = element?.widget as _PositionedStreamItem?;
    if (element == null || item == null) return;
    item.list._keepTrailingEdge(item.itemKey, element.findRenderObject());
  }

  /// 异步内容已滚出上沿，但所在楼层的尾部仍可见时，让尾部跟随原来的滚动轨迹。
  /// 在子项变更尺寸之前调用。整楼已滚出时列表本身会保住下一楼。
  static void keepPositionOnResizeAboveViewport(BuildContext context) {
    final item = context.getInheritedWidgetOfExactType<_PositionedStreamItem>();
    if (item == null) return;
    item.list._keepPositionOnResize(item.itemKey, context.findRenderObject());
  }

  @override
  State<PositionedStreamList> createState() => _PositionedStreamListState();
}

class _PositionedStreamListState extends State<PositionedStreamList> {
  GlobalKey _sliverKey = GlobalKey();
  late Map<String, int> _indices = _indexKeys();
  _ViewportWarmup? _warmup;

  @override
  void dispose() {
    _warmup?.dispose();
    super.dispose();
  }

  Map<String, int> _indexKeys() => {
    for (var i = 0; i < widget.itemKeys.length; i++) widget.itemKeys[i]: i,
  };

  @override
  void didUpdateWidget(PositionedStreamList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scrollController != oldWidget.scrollController ||
        widget.listController != oldWidget.listController ||
        widget.positionKey != oldWidget.positionKey) {
      _warmup?.dispose();
      _warmup = null;
    }
    _indices = _indexKeys();
    if (widget.positionKey != oldWidget.positionKey) {
      _sliverKey = GlobalKey();
      return;
    }
    if (widget.listController != oldWidget.listController ||
        !widget.listController.isAttached ||
        listEquals(widget.itemKeys, oldWidget.itemKeys)) {
      return;
    }

    // 反向消息流贴底时，索引 0 始终代表最新一侧，由原点自然保持贴底。
    if (widget.reverse && widget.listController.stickTarget?.isBottom == true) {
      return;
    }

    // 显式跳楼优先，控制器会按新数据映射更新目标索引。
    final sliver = _sliverKey.currentContext?.findRenderObject();
    if (sliver is RenderSuperSliverList && sliver.hasPendingTarget) return;

    final anchor = widget.listController.anchor;
    if (anchor == null || anchor.index >= oldWidget.itemKeys.length) return;
    var anchorIndex = anchor.index;
    var anchorOffset = anchor.offsetInItem;
    while (anchorIndex < oldWidget.firstAnchorIndex &&
        anchorIndex + 1 < oldWidget.itemKeys.length) {
      anchorOffset -= widget.listController.extentForIndex(anchorIndex).$1;
      anchorIndex++;
    }
    final anchorKey = oldWidget.itemKeys[anchorIndex];
    final newIndex = _indices[anchorKey];
    if (newIndex != null) {
      // 增删数量相抵时索引可能不变，上方内容的排列和高度仍已变化。
      _restoreDuringLayout(newIndex, anchorOffset);
      return;
    }

    // 长帖分块被编辑或合并时，回到该帖仍存在的首段。
    final fallbackIndex = _indices[widget.fallbackAnchorKeys[anchorKey]];
    if (fallbackIndex != null) {
      _restoreDuringLayout(fallbackIndex, 0);
      return;
    }

    // 当前项被删除时保留其后最近的存活项，避免误锚到复用同索引的帖子。
    for (var i = anchorIndex + 1; i < oldWidget.itemKeys.length; i++) {
      final survivingIndex = _indices[oldWidget.itemKeys[i]];
      if (survivingIndex != null) {
        _restoreDuringLayout(survivingIndex, 0);
        return;
      }
    }
  }

  void _keepTrailingEdge(String itemKey, RenderObject? box) {
    final index = _indices[itemKey];
    final controller = widget.listController;
    if (widget.reverse ||
        index == null ||
        box is! RenderBox ||
        !box.hasSize ||
        !controller.isAttached) {
      return;
    }
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    if (top >= 0) return;
    unawaited(
      controller.jumpToIndex(
        index,
        offset: top + box.size.height,
        targetRectResolver: (_, child) =>
            Rect.fromLTWH(0, child.size.height, child.size.width, 0),
      ),
    );
  }

  void _keepPositionOnResize(String itemKey, RenderObject? box) {
    if (widget.reverse || box is! RenderBox || !box.attached || !box.hasSize) {
      return;
    }
    final sliver = _sliverKey.currentContext?.findRenderObject();
    if (sliver is! RenderSuperSliverList || sliver.hasPendingTarget) return;
    final anchor = sliver.currentAnchor;
    if (anchor == null || anchor.index != _indices[itemKey]) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport is! RenderViewport ||
        viewport != RenderAbstractViewport.maybeOf(sliver)) {
      return;
    }
    final bottom = box
        .localToGlobal(Offset(0, box.size.height), ancestor: viewport)
        .dy;
    if (!bottom.isFinite || bottom > 0) return;

    // 直接请求布局修正，保留手势和惯性。首次解析目标时才计入本帧滚动量，
    // 后续布局重试不能再把修正量当成用户滚动。
    final previousPixels = sliver.constraints.scrollOffset;
    late final delta = viewport.offset.pixels - previousPixels;
    unawaited(
      sliver.jumpToIndex(
        anchor.index,
        0,
        anchor.itemExtent - anchor.offsetInItem,
        targetRectResolver: (_, child) =>
            Rect.fromLTWH(0, child.size.height + delta, child.size.width, 0),
      ),
    );
  }

  void _restoreDuringLayout(int index, double offsetInItem) {
    final sliver = _sliverKey.currentContext?.findRenderObject();
    if (sliver is! RenderSuperSliverList ||
        !widget.scrollController.hasClients) {
      return;
    }
    // anchor 来自上一趟布局。惯性本帧可能已推进 pixels，把这段滚动
    // 一并保留；实际新增内容的高度和最终落点仍由列表引擎在布局期处理。
    final scrollDelta =
        widget.scrollController.position.pixels -
        sliver.constraints.scrollOffset;
    unawaited(sliver.jumpToIndex(index, 0, -offsetInItem - scrollDelta));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.warmItem == null) {
      _warmup?.dispose();
      _warmup = null;
    } else {
      (_warmup ??= _ViewportWarmup(this)).schedule();
    }
    final sliver = SuperSliverList.builder(
      key: _sliverKey,
      listController: widget.listController,
      initialIndex: widget.initialIndex,
      itemCount: widget.itemKeys.length,
      addAutomaticKeepAlives: widget.addAutomaticKeepAlives,
      findChildIndexCallback: (key) =>
          _indices[(key as ValueKey<String>).value],
      itemBuilder: (context, index) => KeyedSubtree(
        key: ValueKey(widget.itemKeys[index]),
        child: _PositionedStreamItem(
          list: this,
          itemKey: widget.itemKeys[index],
          child: widget.itemBuilder(context, index),
        ),
      ),
    );
    final overhang = widget.reverse ? 0.0 : widget.leadingPaintExtent;
    final viewport = CustomScrollView(
      clipBehavior: overhang == 0 ? Clip.hardEdge : Clip.none,
      controller: widget.scrollController,
      reverse: widget.reverse,
      scrollCacheExtent: ScrollCacheExtent.pixels(
        widget.cacheExtent + (_warmup?.extra ?? 0),
      ),
      physics: widget.physics,
      slivers: [
        if (widget.paintItemBackgrounds || overhang > 0)
          SliverItemBackgrounds(sliver: sliver, leadingPaintExtent: overhang)
        else
          sliver,
      ],
    );
    return ClipRect(
      clipBehavior: overhang == 0 ? Clip.none : Clip.hardEdge,
      clipper: _StreamClipper(overhang),
      child: viewport,
    );
  }
}

class _StreamClipper extends CustomClipper<Rect> {
  const _StreamClipper(this.extent);
  final double extent;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, -extent, size.width, size.height);

  @override
  bool shouldReclip(_StreamClipper oldClipper) => oldClipper.extent != extent;
}

/// 空闲时向两侧最多多准备一屏。滚动时按已移动距离消耗预留范围，
/// 不让扩大后的窗口一直跟着手指构建远端条目，也不在起手帧集中回收。
class _ViewportWarmup with WidgetsBindingObserver {
  _ViewportWarmup(this.list) {
    WidgetsBinding.instance.addObserver(this);
  }

  final _PositionedStreamListState list;
  ScrollPosition? _position;
  IdleTaskHandle? _task;
  double extra = 0;
  double _lastPixels = 0;
  bool _disposed = false;

  void schedule() {
    if (_disposed || _task != null) return;
    _task = scheduleIdleTask(() {
      _task = null;
      final widget = list.widget;
      final positions = widget.listController.itemPositions.value;
      if (positions.isEmpty || !widget.scrollController.hasClients) return;
      final position = widget.scrollController.position;
      if (_position != position) {
        _detach();
        _position = position;
        position.addListener(_consume);
        position.isScrollingNotifier.addListener(_onActivity);
        _lastPixels = position.pixels;
      }
      if (position.isScrollingNotifier.value ||
          !position.hasViewportDimension) {
        return;
      }
      final limit = position.viewportDimension.clamp(0.0, 960.0);
      if (extra >= limit) return;
      // 折叠标题、分隔线等短项可能在缓存区内排下很多个。检查实际已布局
      // 范围及下一项，避免表格刚好在缓存边缘，首次拖动才集中挂载。
      var end = positions.last.index + 2;
      final sliver = list._sliverKey.currentContext?.findRenderObject();
      if (sliver is RenderSuperSliverList && sliver.lastChild != null) {
        final next = sliver.indexOf(sliver.lastChild!) + 1;
        if (next > end) end = next;
      }
      for (
        int i = positions.first.index;
        i <= end && i < widget.itemKeys.length;
        i++
      ) {
        if (!widget.warmItem!(i)) continue;
        if (_setExtra((extra + 80).clamp(0.0, limit)) && extra < limit) {
          WidgetsBinding.instance.addPostFrameCallback((_) => schedule());
        }
        break;
      }
    });
  }

  void _onActivity() {
    if (!_position!.isScrollingNotifier.value) schedule();
  }

  void _consume() {
    final pixels = _position!.pixels;
    if (extra > 0) {
      _setExtra((extra - (pixels - _lastPixels).abs()).clamp(0.0, extra));
    }
    _lastPixels = pixels;
  }

  bool _setExtra(double value) {
    final sliver = list._sliverKey.currentContext?.findRenderObject();
    if (sliver == null || !sliver.attached) return false;
    final viewport = RenderAbstractViewport.maybeOf(sliver);
    if (viewport is! RenderViewport) return false;
    extra = value;
    viewport.scrollCacheExtent = ScrollCacheExtent.pixels(
      list.widget.cacheExtent + extra,
    );
    return true;
  }

  @override
  void didHaveMemoryPressure() {
    _task?.cancel();
    _task = null;
    _setExtra(0);
  }

  void _detach() {
    _position?.removeListener(_consume);
    _position?.isScrollingNotifier.removeListener(_onActivity);
  }

  void dispose() {
    _disposed = true;
    _task?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _detach();
  }
}

/// 子项所在列表与稳定标识；索引在调用时按标识现查，结构更新后不会过期。
class _PositionedStreamItem extends InheritedWidget {
  const _PositionedStreamItem({
    required this.list,
    required this.itemKey,
    required super.child,
  });

  final _PositionedStreamListState list;
  final String itemKey;

  @override
  bool updateShouldNotify(_PositionedStreamItem oldWidget) => false;
}
