import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 底栏编辑用原入口直接排序，固定的首页不参与拖动或让位。
class NavigationPreviewSlots extends StatefulWidget {
  const NavigationPreviewSlots({
    super.key,
    required this.ids,
    required this.children,
    required this.scrollable,
    required this.onDragChanged,
    required this.onReorder,
  }) : assert(ids.length == children.length);

  final List<String> ids;
  final List<Widget> children;
  final bool scrollable;
  final ValueChanged<String?> onDragChanged;
  final ReorderCallback onReorder;

  @override
  State<NavigationPreviewSlots> createState() => _NavigationPreviewSlotsState();
}

class _NavigationPreviewSlotsState extends State<NavigationPreviewSlots> {
  _SlotDrag? _drag;
  int _gap = 0;
  final _position = ValueNotifier<double>(0);

  // 切换悬浮布局或增删入口可能先卸载手势识别器，收不到指针取消事件。
  void _interrupt() {
    if (_drag == null) return;
    _drag!.stopScrolling();
    _drag = null;
    final notify = widget.onDragChanged;
    WidgetsBinding.instance.addPostFrameCallback((_) => notify(null));
  }

  @override
  void didUpdateWidget(NavigationPreviewSlots oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_drag != null && !listEquals(widget.ids, oldWidget.ids)) _interrupt();
  }

  @override
  void dispose() {
    _interrupt();
    _position.dispose();
    super.dispose();
  }

  Drag? _begin(int index, double step, Offset origin) {
    if (_drag != null || step == 0) return null;
    final drag = _SlotDrag(this, index, step, origin);
    setState(() {
      _drag = drag;
      _gap = index;
      _position.value = index.toDouble();
    });
    HapticFeedback.lightImpact();
    widget.onDragChanged(widget.ids[index]);
    return drag;
  }

  void _move(_SlotDrag drag, double position) {
    if (_drag != drag) return;
    final next = position.clamp(1.0, widget.ids.length - 1.0);
    // 逐帧只更新手指下的入口，经过分界时其他入口才需要参与。
    _position.value = next;
    // 给相邻入口的分界留一点余量，防止手指微颤时反复让位和振动。
    final gap = (next - _gap).abs() > .56 ? next.round() : _gap;
    if (_gap == gap) return;
    HapticFeedback.selectionClick();
    setState(() => _gap = gap);
  }

  void _finish(_SlotDrag drag, {required bool canceled}) {
    if (_drag != drag) return;
    drag.stopScrolling();
    setState(() => _drag = null);
    if (canceled) {
      widget.onDragChanged(null);
    } else {
      widget.onReorder(drag.from, _gap);
    }
  }

  double _slot(int index) {
    final from = _drag?.from;
    if (from == null) return index.toDouble();
    if (from < index && index <= _gap) return index - 1.0;
    if (_gap <= index && index < from) return index + 1.0;
    return index.toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final reduced = isReducedMotionEnabled(context);
    final active = _drag?.from;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth / widget.ids.length;
        final step = rtl ? -width : width;
        // 被提起的入口最后绘制。以入口 id 保持原有的图标、文字和手势状态。
        return Stack(
          alignment: AlignmentDirectional.centerStart,
          clipBehavior: Clip.none,
          children: [
            for (final i in [
              for (var i = 0; i < widget.ids.length; i++)
                if (i != active) i,
              ?active,
            ])
              ValueListenableBuilder<double>(
                key: ValueKey(widget.ids[i]),
                valueListenable: i == active
                    ? _position
                    : AlwaysStoppedAnimation(_slot(i)),
                builder: (context, slot, child) => AnimatedSlide(
                  offset: Offset(rtl ? -slot : slot, 0),
                  duration: reduced || active == i
                      ? Duration.zero
                      : FluxMotion.controlDuration,
                  curve: FluxMotion.controlCurve,
                  child: child,
                ),
                child: SizedBox(
                  key: ValueKey('preview-${widget.ids[i]}'),
                  width: width,
                  height: constraints.maxHeight,
                  child: i == 0
                      ? widget.children[i]
                      : _movable(context, i, step, active == i, reduced),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _movable(
    BuildContext context,
    int index,
    double step,
    bool lifted,
    bool reduced,
  ) {
    final settings = MediaQuery.gestureSettingsOf(context);
    void configure(MultiDragGestureRecognizer recognizer) {
      recognizer
        ..gestureSettings = settings
        ..onStart = (origin) => _begin(index, step, origin);
    }

    final strings = WidgetsLocalizations.of(context);
    final before = step > 0
        ? strings.reorderItemLeft
        : strings.reorderItemRight;
    final after = step > 0 ? strings.reorderItemRight : strings.reorderItemLeft;
    final last = widget.ids.length - 1;
    final theme = FluxTheme.of(context);
    return Semantics(
      customSemanticsActions: {
        if (index > 1 && _drag == null) ...{
          CustomSemanticsAction(label: strings.reorderItemToStart): () =>
              widget.onReorder(index, 1),
          CustomSemanticsAction(label: before): () =>
              widget.onReorder(index, index - 1),
        },
        if (index < last && _drag == null) ...{
          CustomSemanticsAction(label: after): () =>
              widget.onReorder(index, index + 1),
          CustomSemanticsAction(label: strings.reorderItemToEnd): () =>
              widget.onReorder(index, last),
        },
      },
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        gestures: {
          // 入口溢出时将直接横拖留给滚动，按住仍能排序。
          if (!widget.scrollable)
            HorizontalMultiDragGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  HorizontalMultiDragGestureRecognizer
                >(
                  () => HorizontalMultiDragGestureRecognizer(debugOwner: this),
                  configure,
                ),
          DelayedMultiDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                DelayedMultiDragGestureRecognizer
              >(
                () => DelayedMultiDragGestureRecognizer(
                  delay: const Duration(milliseconds: 250),
                  debugOwner: this,
                ),
                configure,
              ),
        },
        child: TweenAnimationBuilder<double>(
          duration: reduced ? Duration.zero : FluxMotion.controlDuration,
          curve: FluxMotion.controlCurve,
          tween: Tween(end: lifted ? 1 : 0),
          child: widget.children[index],
          builder: (context, value, child) {
            final t = reduced ? 0.0 : value;
            return Transform.translate(
              offset: Offset(0, -12 * t),
              child: Transform.scale(
                scale: 1 + .06 * t,
                child: FluxSurface(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: value,
                  ),
                  elevation: 6 * t,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: theme.shapes.borderRadius(
                      FluxShapes.fullThreshold,
                    ),
                  ),
                  child: child,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 累计从按下开始的位移，保留手指与图标中心的偏移以及越过触摸阈值前的位移。
class _SlotDrag extends Drag {
  _SlotDrag(this.owner, this.from, this.step, this.origin) {
    if (!owner.widget.scrollable) return;
    final scroll = Scrollable.of(owner.context, axis: Axis.horizontal);
    _scroller = EdgeDraggingAutoScroller(scroll, velocityScalar: 40);
    _initialScroll = scroll.position.pixels;
    scroll.position.addListener(_follow);
  }

  final _NavigationPreviewSlotsState owner;
  final int from;
  final double step;
  final Offset origin;
  EdgeDraggingAutoScroller? _scroller;
  double _initialScroll = 0;
  double _dx = 0;

  void stopScrolling() {
    _scroller?.stopAutoScroll();
    _scroller?.scrollable.position.removeListener(_follow);
    _scroller = null;
  }

  // 窄窗横滚时手指可保持不动，入口仍跟着滚动偏移穿过其余槽位。
  void _follow() {
    if (!owner.mounted) return;
    final scroller = _scroller;
    final scroll = (scroller?.scrollable.position.pixels ?? 0) - _initialScroll;
    owner._move(this, from + _dx / step + scroll / step.abs());
    scroller?.startAutoScrollIfNecessary(
      Rect.fromCenter(
        center: origin.translate(_dx, 0),
        width: step.abs(),
        height: 1,
      ),
    );
  }

  @override
  void update(DragUpdateDetails details) {
    _dx += details.delta.dx;
    _follow();
  }

  @override
  void end(DragEndDetails details) {
    if (owner.mounted) owner._finish(this, canceled: false);
  }

  @override
  void cancel() {
    if (owner.mounted) owner._finish(this, canceled: true);
  }
}
