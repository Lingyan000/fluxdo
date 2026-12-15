part of 'image_viewer_page.dart';

/// 按最终尺寸布局一次。视口或列数改变时由外层更换 key，直接从当前行开始布局。
class _GalleryGrid extends StatefulWidget {
  const _GalleryGrid({
    required super.key,
    required this.maxSize,
    required this.columns,
    required this.index,
    required this.count,
    required this.reveal,
    required this.itemBuilder,
  });

  final Size maxSize;
  final int columns;
  final int index;
  final int count;
  final Animation<double> reveal;
  final Widget Function(int index, double side) itemBuilder;

  @override
  State<_GalleryGrid> createState() => _GalleryGridState();
}

class _GalleryGridState extends State<_GalleryGrid> {
  static const _gap = 6.0;
  static const _inset = 8.0;
  static const _radius = 16.0;
  static const _margin = 2 * _inset - _gap;

  // 不足一行时保持单格尺寸，背景只包住实际图片。
  late final _stride = (widget.maxSize.width - _margin) / widget.columns;
  late final _side = _stride - _gap;
  late final _columns = math.min(widget.columns, widget.count);
  late final _singleRow = widget.count <= widget.columns;
  late final _width = _columns * _stride + _margin;
  late final _contentHeight =
      (widget.count / _columns).ceil() * _stride + _margin;
  late final _height = math.min(_contentHeight, widget.maxSize.height);
  late final _scroll = ScrollController(
    initialScrollOffset: _offsetFor(widget.index),
    keepScrollOffset: false,
  );

  double _offsetFor(int index) {
    final center = _inset + (index ~/ _columns) * _stride + _side / 2;
    return (center - _height / 2).clamp(0.0, _contentHeight - _height);
  }

  @override
  void didUpdateWidget(_GalleryGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 翻动大图时选中行跟随。点选网格正在退场时，保留手指刚才点到的位置。
    if (oldWidget.index == widget.index ||
        !widget.reveal.isForwardOrCompleted ||
        !_scroll.hasClients) {
      return;
    }
    final target = _offsetFor(widget.index);
    if (isReducedMotionEnabled(context)) {
      _scroll.jumpTo(target);
    } else {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Widget _buildCell(BuildContext context, int index) {
    // 按视口内的行位置错开进度，打开第几百张也和第一张同速。
    final top = (index ~/ _columns) * _stride - _scroll.offset;
    final rank = (top / math.max(_stride, _height - _stride)).clamp(0.0, 1.0);
    final interval = Interval(
      0.44 * rank,
      _singleRow ? 1 : 0.64 + 0.36 * rank,
      curve: Curves.easeOutCubic,
    );
    final scale = Tween<double>(
      begin: 0.48,
      end: 1,
    ).chain(CurveTween(curve: interval)).animate(widget.reveal);
    // 每格的缩放原点指向同一行的顶部中央，让图片从中间向两侧铺开。
    final column = index % _columns;
    final origin = (_columns - 1 - 2 * column) * _stride / _side;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return ScaleTransition(
      scale: scale,
      alignment: Alignment(rtl ? -origin : origin, -1),
      child: RepaintBoundary(child: widget.itemBuilder(index, _side)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_side <= 0 || _height <= 0) return const SizedBox.shrink();
    // 单行没有后续各排的错峰动效，透明度跟完整进度走，收起时立即响应。
    final opacity = _singleRow
        ? widget.reveal
        : widget.reveal.drive(
            CurveTween(curve: const Interval(0, 0.42, curve: Curves.easeOut)),
          );
    return _GalleryPanelSurface(
      progress: widget.reveal,
      opacity: opacity,
      radius: _radius,
      rowHeight: _stride + _margin,
      child: SizedBox(
        key: const ValueKey('gallery-grid'),
        width: _width,
        height: _height,
        child: FadingEdgeScrollView(
          scrollDirection: Axis.vertical,
          fadeLeft: true,
          fadePixels: 32,
          child: GridView.builder(
            controller: _scroll,
            padding: const EdgeInsets.all(_inset),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: _columns,
              crossAxisSpacing: _gap,
              mainAxisSpacing: _gap,
              mainAxisExtent: _side,
            ),
            scrollCacheExtent: ScrollCacheExtent.pixels(_stride),
            addRepaintBoundaries: false,
            itemCount: widget.count,
            itemBuilder: _buildCell,
          ),
        ),
      ),
    );
  }
}

/// 网格与横条都从页码下方展开。裁剪同时限制背景滤镜的可见范围。
class _GalleryPanelSurface extends StatelessWidget {
  const _GalleryPanelSurface({
    required this.progress,
    required this.opacity,
    required this.radius,
    required this.rowHeight,
    required this.child,
  });

  final Animation<double> progress;
  final Animation<double> opacity;
  final double radius;
  final double rowHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRSuperellipse(
      clipper: _GalleryRevealClipper(
        progress,
        rowHeight,
        context.shapes.borderRadius(radius),
      ),
      child: _ViewerGlassPill(radius: radius, reveal: opacity, child: child),
    );
  }
}

/// 裁剪只更新绘制，不在动画帧里重排网格或重建缩略图。退场沿同一进度倒放。
class _GalleryRevealClipper extends CustomClipper<ui.RSuperellipse> {
  _GalleryRevealClipper(this.reveal, this.rowHeight, this.radius)
    : super(reclip: reveal);

  final Animation<double> reveal;
  final double rowHeight;
  final BorderRadius radius;

  @override
  ui.RSuperellipse getClip(Size size) {
    final t = reveal.value;
    final spread = const Interval(
      0,
      0.62,
      curve: Curves.easeOutCubic,
    ).transform(t);
    final unfold = const Interval(
      0.05,
      0.92,
      curve: Curves.easeInOut,
    ).transform(t);
    final firstRow = math.min(size.height, rowHeight);
    final width = ui.lerpDouble(kMinInteractiveDimension, size.width, spread)!;
    final height = firstRow * spread + (size.height - firstRow) * unfold;
    // 末段露出玻璃边缘的阴影。
    final shadow =
        24 * const Interval(0.7, 1, curve: Curves.easeOut).transform(t);
    return radius.toRSuperellipse(
      Rect.fromLTWH((size.width - width) / 2, 0, width, height).inflate(shadow),
    );
  }

  @override
  bool shouldReclip(_GalleryRevealClipper oldClipper) =>
      reveal != oldClipper.reveal ||
      rowHeight != oldClipper.rowHeight ||
      radius != oldClipper.radius;
}
