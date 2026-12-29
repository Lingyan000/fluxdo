import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'choice_drag.dart';
import 'flux_bar_surface.dart';
import 'flux_edge_border.dart';
import 'flux_motion.dart';
import 'flux_tab_controller.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 横拖只移动本地滑块。松手后以宿主回传的值为准，取消和拒绝都从
/// 最后一次跟手的位置收回。分页的切页动画从旧页出发，不能带着滑块倒退。
class _SegmentSlide extends StatefulWidget {
  const _SegmentSlide({
    required this.selectedIndex,
    required this.count,
    required this.preview,
    required this.reduced,
    required this.builder,
    this.tabs,
  });

  final int selectedIndex;
  final int count;
  final double? preview;
  final bool reduced;
  final FluxTabController? tabs;
  final Widget Function(Animation<double> position) builder;

  @override
  State<_SegmentSlide> createState() => _SegmentSlideState();
}

class _SegmentSlideState extends State<_SegmentSlide>
    with SingleTickerProviderStateMixin {
  late final _position = AnimationController.unbounded(
    vsync: this,
    value: widget.tabs?.animation?.value ?? widget.selectedIndex.toDouble(),
  );
  bool _waitingForPage = false;

  @override
  void initState() {
    super.initState();
    widget.tabs?.animation?.addListener(_followPage);
  }

  void _followPage() {
    final tabs = widget.tabs!;
    if (widget.preview != null || _waitingForPage && tabs.indexIsChanging) {
      return;
    }
    _position.value = tabs.animation!.value;
  }

  void _releasePage() {
    if (widget.tabs!.indexIsChanging) return;
    widget.tabs!.removeListener(_releasePage);
    setState(() => _waitingForPage = false);
  }

  @override
  void didUpdateWidget(_SegmentSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    final tabs = widget.tabs;
    if (oldWidget.tabs != tabs) {
      oldWidget.tabs?.animation?.removeListener(_followPage);
      oldWidget.tabs?.removeListener(_releasePage);
      _waitingForPage = false;
      tabs?.animation?.addListener(_followPage);
    }
    final target = widget.selectedIndex.toDouble();
    if (widget.preview case final preview?) {
      _position.value = preview;
    } else if (widget.count != oldWidget.count || oldWidget.tabs != tabs) {
      _position.value = tabs?.animation?.value ?? target;
    } else if (widget.reduced) {
      _position.value = target;
    } else if (oldWidget.preview != null ||
        (tabs == null || _waitingForPage) &&
            widget.selectedIndex != oldWidget.selectedIndex) {
      if (!_waitingForPage && tabs != null && tabs.indexIsChanging) {
        _waitingForPage = true;
        tabs.addListener(_releasePage);
      }
      _position.animateTo(
        target,
        duration: FluxMotion.controlDuration,
        curve: FluxMotion.controlCurve,
      );
    }
  }

  @override
  void dispose() {
    widget.tabs?.animation?.removeListener(_followPage);
    widget.tabs?.removeListener(_releasePage);
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _SegmentPreview(
    notifier: widget.preview != null || _waitingForPage ? _position : null,
    child: widget.builder(_position),
  );
}

/// 只在试选时覆盖标签的视觉进度，读屏和点击仍使用已提交的选中项。
class _SegmentPreview extends InheritedNotifier<Animation<double>> {
  const _SegmentPreview({required super.notifier, required super.child});
}

/// 分段选择和分页共用轨道与滑块。两者分别由已确认的值和分页位置驱动。
class SegmentTrack extends StatelessWidget {
  const SegmentTrack({
    super.key,
    required this.count,
    required this.position,
    required this.height,
    required this.radius,
    required this.selectedColor,
    required this.child,
    this.edges,
    this.viewport,
  });

  static const inset = EdgeInsets.symmetric(horizontal: 3, vertical: 7);
  final int count;
  final Animation<double> position;
  final double height;
  final BorderRadiusGeometry radius;
  final Color selectedColor;
  final Widget child;

  /// 非等宽分段沿阅读方向的边界，同时用于横拖和滑块插值。
  final List<double>? edges;

  /// 滚动时只移动滑块和内容，轨道始终占满可视区域。
  final Widget Function(Widget child)? viewport;

  static double? previewOf(BuildContext context, int index) {
    final preview = context
        .dependOnInheritedWidgetOfExactType<_SegmentPreview>();
    final value = preview?.notifier?.value;
    return value == null ? null : (1 - (value - index).abs()).clamp(0.0, 1.0);
  }

  static Widget draggable({
    required List<Object> values,
    required int selectedIndex,
    required ValueChanged<int>? onSelected,
    required double height,
    required BorderRadiusGeometry radius,
    required Color selectedColor,
    required Widget child,
    bool Function(int index)? enabled,
    FluxTabController? tabs,
    List<double>? edges,
  }) => ChoiceDrag(
    values: values,
    edges: edges,
    selectedIndex: selectedIndex,
    onSelected: onSelected,
    enabled: enabled,
    builder: (context, preview, child) => _SegmentSlide(
      selectedIndex: selectedIndex,
      count: values.length,
      preview: preview,
      reduced: isReducedMotionEnabled(context),
      tabs: tabs,
      builder: (position) => SegmentTrack(
        count: values.length,
        edges: edges,
        position: position,
        height: height,
        radius: radius,
        selectedColor: selectedColor,
        child: child,
      ),
    ),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    final content = CustomPaint(
      painter: SegmentIndicatorPainter(
        count: count,
        edges: edges,
        position: position,
        direction: Directionality.of(context),
        color: theme.brightness == Brightness.dark
            ? scheme.surfaceContainerHighest
            : scheme.surfaceContainerLowest,
        shape: RoundedSuperellipseBorder(
          borderRadius: radius,
          side: MediaQuery.highContrastOf(context)
              ? BorderSide(color: selectedColor)
              : BorderSide.none,
        ),
      ),
      child: child,
    );
    return SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            top: 4,
            bottom: 4,
            child: Builder(
              builder: (context) {
                final progress = FluxBarSurface.edgeProgressOf(context);
                return DecoratedBox(
                  decoration: ShapeDecoration(
                    color: scheme.surfaceContainer.withValues(
                      alpha: 1 - .22 * progress,
                    ),
                    shape: FluxEdgeBorder.resolve(
                      context,
                      borderRadius: radius,
                      intensity: progress,
                    ),
                  ),
                );
              },
            ),
          ),
          viewport?.call(content) ?? content,
        ],
      ),
    );
  }
}

class SegmentIndicatorPainter extends CustomPainter {
  SegmentIndicatorPainter({
    required this.count,
    required this.edges,
    required this.position,
    required this.direction,
    required this.color,
    required this.shape,
    this.inset = SegmentTrack.inset,
  }) : super(repaint: position);

  final int count;
  final List<double>? edges;
  final Animation<double> position;
  final TextDirection direction;
  final Color color;
  final RoundedSuperellipseBorder shape;
  final EdgeInsets inset;

  @override
  void paint(Canvas canvas, Size size) {
    if (count == 0 || size.isEmpty) return;
    final page = position.value.clamp(0.0, count - 1.0);
    final stops = edges;
    double edge(int offset) {
      if (stops == null) return (page + offset) * size.width / count;
      final a = stops[page.floor() + offset];
      final b = stops[page.ceil() + offset];
      return a + (b - a) * (page - page.floor());
    }

    final start = edge(0);
    final end = edge(1);
    final left = direction == TextDirection.ltr ? start : size.width - end;
    final rect = inset.deflateRect(
      Rect.fromLTWH(left, 0, end - start, size.height),
    );
    if (rect.isEmpty) return;
    shape.paintInterior(
      canvas,
      rect,
      Paint()..color = color,
      textDirection: direction,
    );
    shape.paint(canvas, rect, textDirection: direction);
  }

  @override
  bool shouldRepaint(SegmentIndicatorPainter old) =>
      inset != old.inset ||
      position != old.position ||
      !listEquals(edges, old.edges) ||
      count != old.count ||
      color != old.color ||
      shape != old.shape ||
      direction != old.direction;
}
