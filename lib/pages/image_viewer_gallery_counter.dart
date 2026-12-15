part of 'image_viewer_page.dart';

/// 在页码上左右划动预览整组，松手才让画廊换页。单击、纵向拖动穿透给图片。
class _GalleryCounter extends StatefulWidget {
  const _GalleryCounter({
    required this.index,
    required this.count,
    required this.onJump,
    required this.thumbnailBuilder,
  });

  final int index;
  final int count;
  final ValueChanged<int> onJump;
  final Widget Function(int index, bool selected) thumbnailBuilder;

  @override
  State<_GalleryCounter> createState() => _GalleryCounterState();
}

class _GalleryCounterState extends State<_GalleryCounter> {
  int? _preview;
  double _dx = 0;

  @override
  void didUpdateWidget(_GalleryCounter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index || oldWidget.count != widget.count) {
      _preview = null;
    }
  }

  void _update(DragUpdateDetails details) {
    if (_preview == null) return;
    _dx += details.delta.dx;
    final direction = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    final delta = _dx * direction;
    final remaining = delta > 0
        ? widget.count - 1 - widget.index
        : widget.index;
    // 短相册逐张拖，长相册在半个屏宽内也能从当前页到达首尾。
    final travel = MediaQuery.sizeOf(context).width * 0.38;
    final step = remaining == 0 ? 40.0 : (travel / remaining).clamp(1.0, 40.0);
    final next = (widget.index + (delta / step).round()).clamp(
      0,
      widget.count - 1,
    );
    if (next != _preview) setState(() => _preview = next);
  }

  void _finish({required bool commit}) {
    final target = _preview;
    if (target == null) return;
    setState(() => _preview = null);
    if (commit && widget.index != target) widget.onJump(target);
  }

  @override
  Widget build(BuildContext context) {
    final index = _preview ?? widget.index;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Listener(
          behavior: HitTestBehavior.translucent,
          onPointerCancel: (_) => _finish(commit: false),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            dragStartBehavior: DragStartBehavior.down,
            onHorizontalDragStart: (_) {
              _dx = 0;
              setState(() => _preview = widget.index);
            },
            onHorizontalDragUpdate: _update,
            onHorizontalDragCancel: () => _finish(commit: false),
            onHorizontalDragEnd: (_) => _finish(commit: true),
            child: IgnorePointer(
              child: SizedBox(
                height: kMinInteractiveDimension,
                child: Center(
                  widthFactor: 1,
                  child: _ViewerGlassPill(
                    radius: 20,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Text(
                        '${index + 1} / ${widget.count}',
                        maxLines: 1,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_preview != null)
          IgnorePointer(
            child: _ViewerGlassPill(
              key: const ValueKey('gallery-preview'),
              radius: 14,
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final count =
                        (constraints.maxWidth /
                                _ImageViewerPageState._thumbExtent)
                            .floor()
                            .clamp(1, widget.count.clamp(1, 7));
                    final start = (index - count ~/ 2).clamp(
                      0,
                      widget.count - count,
                    );
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = start; i < start + count; i++)
                          Padding(
                            key: ValueKey(i),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: widget.thumbnailBuilder(i, i == index),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
      ],
    );
  }
}
