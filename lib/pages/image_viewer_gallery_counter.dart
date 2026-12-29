part of 'image_viewer_page.dart';

enum _GalleryPanel { grid, strip }

/// 点按页码展开网格。长按或横拖沿用横向预览，拖动期间不切换大图。
class _GalleryCounter extends StatefulWidget {
  const _GalleryCounter({
    required this.index,
    required this.count,
    required this.chromeVisible,
    required this.onJump,
    required this.thumbnailBuilder,
  });

  final int index;
  final int count;
  final bool chromeVisible;
  final ValueChanged<int> onJump;
  final Widget Function(
    int index,
    bool selected,
    double size,
    VoidCallback onTap,
  )
  thumbnailBuilder;

  @override
  State<_GalleryCounter> createState() => _GalleryCounterState();
}

class _GalleryCounterState extends State<_GalleryCounter>
    with TickerProviderStateMixin {
  static const _extent = _ImageViewerPageState._thumbExtent;
  static const _inset = _ImageViewerPageState._thumbInset;
  final _listKey = GlobalKey();
  ScrollController? _scroll;
  _GalleryPanel? _panel;
  double? _preview;
  double _dx = 0;

  bool get _stripVisible => _panel == _GalleryPanel.strip || _preview != null;
  int get _index => _preview?.round() ?? widget.index;

  late final _gridReveal =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 340),
        reverseDuration: const Duration(milliseconds: 240),
      )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed) setState(() {});
      });
  late final _stripReveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    reverseDuration: const Duration(milliseconds: 160),
  )..addStatusListener(_onRevealStatus);
  late final _motion = CurvedAnimation(
    parent: _stripReveal,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final _slide = Tween<Offset>(
    begin: const Offset(0, -0.18),
    end: Offset.zero,
  ).animate(_motion);
  late final _scale = Tween<double>(begin: 0.94, end: 1).animate(_motion);

  @override
  void didUpdateWidget(_GalleryCounter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.chromeVisible || oldWidget.count != widget.count) {
      if (_panel != null || _preview != null) {
        _panel = null;
        _preview = null;
        _syncPanels();
      }
    } else if (oldWidget.index != widget.index) {
      _preview = null;
      _syncPanels();
      if (_stripVisible) _center(widget.index);
    }
  }

  @override
  void dispose() {
    _scroll?.dispose();
    _motion.dispose();
    _stripReveal.dispose();
    _gridReveal.dispose();
    super.dispose();
  }

  void _onRevealStatus(AnimationStatus status) {
    if (status != AnimationStatus.dismissed) return;
    // 退场结束再释放列表，中途点回可从原进度反向展开。
    _scroll?.dispose();
    _scroll = null;
    setState(() {});
  }

  void _syncPanels() {
    final reduced = isReducedMotionEnabled(context);
    void show(AnimationController controller, bool visible) {
      if (reduced) {
        controller.value = visible ? 1 : 0;
      } else if (controller.isForwardOrCompleted != visible) {
        visible ? controller.forward() : controller.reverse();
      }
    }

    show(_gridReveal, _panel == _GalleryPanel.grid);
    show(_stripReveal, _stripVisible);
  }

  void _toggle() {
    setState(() => _panel = _panel == null ? _GalleryPanel.grid : null);
    _syncPanels();
  }

  void _selectGridItem(int index) {
    if (_panel != _GalleryPanel.grid) return;
    setState(() => _panel = null);
    _syncPanels();
    widget.onJump(index);
  }

  void _center(num page, {bool animate = true}) {
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients) return;
    final position = scroll.position;
    final target = _ImageViewerPageState._thumbnailOffset(
      page,
      position.viewportDimension,
      position.maxScrollExtent,
    );
    if (target == position.pixels && !position.isScrollingNotifier.value) {
      return;
    }
    if (!animate || isReducedMotionEnabled(context)) {
      scroll.jumpTo(target);
    } else {
      scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _start() {
    _dx = 0;
    setState(() {
      if (_panel == _GalleryPanel.grid) _panel = null;
      _preview = widget.index.toDouble();
    });
    _syncPanels();
    _center(widget.index);
  }

  void _update(double dx) {
    if (_preview == null) return;
    final delta = Directionality.of(context) == TextDirection.rtl ? -dx : dx;
    final remaining = delta > 0
        ? widget.count - 1 - widget.index
        : widget.index;
    // 短相册逐张拖，长相册在半个屏宽内也能从当前页到达首尾。
    final travel = MediaQuery.sizeOf(context).width * 0.38;
    final step = remaining == 0 ? 40.0 : (travel / remaining).clamp(1.0, 40.0);
    final page = (widget.index + delta / step).clamp(0.0, widget.count - 1.0);
    // 位移保留小数，只有跨过缩略图中心分界才更新页码和高亮。
    final previous = _index;
    _preview = page;
    if (_index != previous) setState(() {});
    _center(page, animate: false);
  }

  // 按列表实际位置取图，首尾处当前项不一定在正中。坐标转换也涵盖展开中的缩放。
  int? _thumbnailAt(Offset globalPosition) {
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    final scroll = _scroll;
    if (box == null || !box.hasSize || scroll == null || !scroll.hasClients) {
      return null;
    }
    final local = box.globalToLocal(globalPosition);
    if (!box.size.contains(local)) return null;
    final x = Directionality.of(context) == TextDirection.rtl
        ? box.size.width - local.dx
        : local.dx;
    final index = ((scroll.offset + x - _inset) / _extent).floor();
    return index >= 0 && index < widget.count ? index : null;
  }

  void _moveLongPress(LongPressMoveUpdateDetails details) {
    if (_preview == null) return;
    final slop = MediaQuery.gestureSettingsOf(context).touchSlop ?? kTouchSlop;
    final offset = details.offsetFromOrigin;
    if (offset.distance <= slop && _index == widget.index) return;
    final index = _thumbnailAt(details.globalPosition);
    if (index != null) {
      if (index != _index) setState(() => _preview = index.toDouble());
    } else if (offset.dx.abs() > slop || _index != widget.index) {
      _update(offset.dx);
    }
  }

  void _finish({required bool commit, bool longPress = false}) {
    if (_preview == null) return;
    final target = _index;
    setState(() {
      _preview = null;
      // 只长按未改选时保留列表，抬手后可以滚动、点选。
      if (longPress && target == widget.index) _panel = _GalleryPanel.strip;
    });
    _syncPanels();
    if (_stripVisible && (!commit || target == widget.index)) {
      _center(widget.index);
    }
    if (commit && target != widget.index) widget.onJump(target);
  }

  Widget _buildCounter() {
    final pill = SizedBox(
      height: FluxSpacing.touchTarget,
      child: Center(
        widthFactor: 1,
        child: ImageViewerPill(
          radius: 20,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(
              '${_index + 1} / ${widget.count}',
              maxLines: 1,
              style: const TextStyle(
                color: FluxSwatches.white,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      expanded: _panel != null,
      onTap: _toggle,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerCancel: (_) => _finish(commit: false),
        child: RawGestureDetector(
          // 纵拖仍交给下层图片。点按在抬手时立即胜出，不等大图的双击缩放超时。
          behavior: HitTestBehavior.translucent,
          gestures: {
            SerialTapGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  SerialTapGestureRecognizer
                >(
                  () => SerialTapGestureRecognizer(
                    allowedButtonsFilter: (buttons) =>
                        buttons == kPrimaryButton,
                  ),
                  (recognizer) => recognizer
                    ..gestureSettings = MediaQuery.gestureSettingsOf(context)
                    ..onSerialTapUp = (_) => _toggle(),
                ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            dragStartBehavior: DragStartBehavior.down,
            onLongPressStart: (_) => _start(),
            onLongPressMoveUpdate: _moveLongPress,
            onLongPressEnd: (_) => _finish(commit: true, longPress: true),
            onHorizontalDragStart: (_) => _start(),
            onHorizontalDragUpdate: (details) =>
                _update(_dx += details.delta.dx),
            onHorizontalDragCancel: () => _finish(commit: false),
            onHorizontalDragEnd: (_) => _finish(commit: true),
            child: IgnorePointer(child: pill),
          ),
        ),
      ),
    );
  }

  Widget _buildList(BuildContext context, BoxConstraints constraints) {
    final viewport = constraints.maxWidth;
    final scroll = _scroll ??= ScrollController(
      keepScrollOffset: false,
      initialScrollOffset: _ImageViewerPageState._thumbnailOffset(
        _preview ?? widget.index,
        viewport,
        _stripWidth - viewport,
      ),
    );
    if (scroll.hasClients && scroll.position.viewportDimension != viewport) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _stripVisible) _center(_index, animate: false);
      });
    }
    // 自动居中时 Scrollable 暂停子项命中，在视口外接住这段时间的连续点选。
    return GestureDetector(
      excludeFromSemantics: true,
      onTapUp: (details) {
        final index = _thumbnailAt(details.globalPosition);
        if (index != null) widget.onJump(index);
      },
      child: FadingEdgeScrollView(
        fadeLeft: true,
        fadePixels: 32,
        child: ListView.builder(
          key: _listKey,
          controller: scroll,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: _inset, vertical: 6),
          itemExtent: _extent,
          // 没有独立缩略图时需要读取原图，首帧只在视口两侧各多准备两张。
          scrollCacheExtent: const ScrollCacheExtent.pixels(2 * _extent),
          itemCount: widget.count,
          itemBuilder: (context, i) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: _thumbnail(
              i,
              _ImageViewerPageState._thumbSize,
              widget.onJump,
            ),
          ),
        ),
      ),
    );
  }

  double get _stripWidth => widget.count * _extent + 2 * _inset;

  Widget _thumbnail(int i, double size, ValueChanged<int> select) => Semantics(
    key: ValueKey(i),
    button: true,
    selected: i == _index,
    label: '${i + 1} / ${widget.count}',
    child: widget.thumbnailBuilder(i, i == _index, size, () => select(i)),
  );

  Widget _buildGrid(BuildContext context, BoxConstraints constraints) {
    final screen = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final width = constraints.maxWidth.clamp(0.0, Breakpoints.maxContentWidth);
    final columns =
        screen.width < Breakpoints.mobile && screen.height >= screen.width
        ? 4
        : math.max(4, (width / 96).round());
    // 矮横屏也给顶部页码、底部操作栏和文件名留出空间。
    final height =
        (screen.height - padding.vertical - 3 * FluxSpacing.touchTarget - 12)
            .clamp(0.0, screen.height * 0.6);
    return _GalleryGrid(
      key: ValueKey((width, height, columns, widget.count)),
      maxSize: Size(width, height),
      columns: columns,
      index: widget.index,
      count: widget.count,
      reveal: _gridReveal,
      itemBuilder: (i, side) => _thumbnail(i, side, _selectGridItem),
    );
  }

  Widget _buildStrip() {
    const height = 60.0;
    return _GalleryPanelSurface(
      progress: _stripReveal,
      opacity: _stripReveal,
      rowHeight: height,
      radius: 14,
      child: SizedBox(
        key: const ValueKey('gallery-preview'),
        width: _stripWidth,
        height: height,
        child: LayoutBuilder(builder: _buildList),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Hero 飞行时工具栏会换到另一层 Overlay，让页码与列表共用稳定的语义父节点。
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildCounter(),
          if (!_gridReveal.isDismissed || !_stripReveal.isDismissed)
            RepaintBoundary(
              child: Stack(
                alignment: Alignment.topCenter,
                children: [
                  if (!_gridReveal.isDismissed)
                    IgnorePointer(
                      ignoring: _panel != _GalleryPanel.grid,
                      child: LayoutBuilder(builder: _buildGrid),
                    ),
                  if (!_stripReveal.isDismissed)
                    IgnorePointer(
                      key: const ValueKey('gallery-strip-transition'),
                      ignoring:
                          _panel != _GalleryPanel.strip || _preview != null,
                      child: SlideTransition(
                        position: _slide,
                        child: ScaleTransition(
                          scale: _scale,
                          alignment: Alignment.topCenter,
                          child: _buildStrip(),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
