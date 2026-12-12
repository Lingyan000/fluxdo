import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';

/// 只为已经被列表构建的表格分段延长寿命，不扩大整页的预加载范围。
/// 前后各两组足够覆盖一次短距离回滑，远离后交还列表回收。
class TableSliceKeepAlive extends StatefulWidget {
  const TableSliceKeepAlive({
    super.key,
    required this.positions,
    required this.index,
    required this.child,
  });

  final ValueListenable<List<ItemPosition>> positions;
  final int index;
  final Widget child;

  @override
  State<TableSliceKeepAlive> createState() => _TableSliceKeepAliveState();
}

class _TableSliceKeepAliveState extends State<TableSliceKeepAlive>
    with AutomaticKeepAliveClientMixin {
  static const _margin = 2;
  bool _nearby = false;

  @override
  bool get wantKeepAlive => _nearby;

  bool get _inRange {
    final visible = widget.positions.value;
    return visible.isNotEmpty &&
        widget.index >= visible.first.index - _margin &&
        widget.index <= visible.last.index + _margin;
  }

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
    widget.positions.addListener(_sync);
  }

  @override
  void didUpdateWidget(TableSliceKeepAlive oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.positions != widget.positions) {
      oldWidget.positions.removeListener(_sync);
      widget.positions.addListener(_sync);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.positions.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
