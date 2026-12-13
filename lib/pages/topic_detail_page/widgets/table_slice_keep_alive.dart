import 'package:flutter/widgets.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';

/// 多个分段共用一个窗口。只在可见索引变化时移动边界，避免每一帧
/// 都向所有保活分段分发位置。视口两侧合计仍最多保留 12 个索引。
class TableSliceWindow extends ChangeNotifier {
  static const _margin = 6;
  static const _ahead = 2;
  int _start = 0;
  int _end = -1;

  bool contains(int index) => index >= _start && index <= _end;

  void update(List<ItemPosition> visible, {required bool scrolling}) {
    var start = 0;
    var end = -1;
    if (visible.isNotEmpty) {
      final first = visible.first.index;
      final last = visible.last.index;
      // 连续滑动时尽量保留原窗口，直到新露出的一侧只剩两个位置
      // 再平移。反向时不会瞬间把另一侧刚用过的分段全部卸载。
      final contiguous = _end >= _start && first <= _end && last >= _start;
      final before = scrolling && contiguous
          ? (first - _start).clamp(_ahead, 2 * _margin - _ahead)
          : _margin;
      start = first - before;
      end = last + 2 * _margin - before;
    }
    if (start == _start && end == _end) return;
    _start = start;
    _end = end;
    notifyListeners();
  }
}

/// 只为已经被列表构建的表格分段延长寿命，不扩大整页的预加载范围。
/// 窗口由列表统一维护，所有表格共享同一份可见位置。
class TableSliceKeepAlive extends StatefulWidget {
  const TableSliceKeepAlive({
    super.key,
    required this.window,
    required this.index,
    required this.child,
  });

  final TableSliceWindow window;
  final int index;
  final Widget child;

  @override
  State<TableSliceKeepAlive> createState() => _TableSliceKeepAliveState();
}

class _TableSliceKeepAliveState extends State<TableSliceKeepAlive>
    with AutomaticKeepAliveClientMixin {
  bool _nearby = false;

  @override
  bool get wantKeepAlive => _nearby;

  bool get _inRange => widget.window.contains(widget.index);

  void _sync() {
    final next = _inRange;
    if (next == _nearby) return;
    _nearby = next;
    updateKeepAlive();
  }

  @override
  void initState() {
    super.initState();
    _nearby = _inRange;
    widget.window.addListener(_sync);
  }

  @override
  void didUpdateWidget(TableSliceKeepAlive oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.window != widget.window) {
      oldWidget.window.removeListener(_sync);
      widget.window.addListener(_sync);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.window.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
