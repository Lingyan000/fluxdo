import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'action_surface.dart';
import 'choice_drag.dart';
import 'floating_bar_metrics.dart';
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
    required this.dragging,
    required this.reduced,
    required this.builder,
    this.tabs,
  });

  final int selectedIndex;
  final int count;
  final double? preview;
  final bool dragging;
  final bool reduced;
  final FluxTabController? tabs;
  final Widget Function(
    Animation<double> position,
    Animation<double> press,
    Animation<double> squeeze,
  )
  builder;

  @override
  State<_SegmentSlide> createState() => _SegmentSlideState();
}

class _SegmentSlideState extends State<_SegmentSlide>
    with TickerProviderStateMixin {
  late final _position = AnimationController.unbounded(
    vsync: this,
    value: widget.tabs?.animation?.value ?? widget.selectedIndex.toDouble(),
  );
  bool _waitingForPage = false;
  late final _press = AnimationController(vsync: this);
  late final _squeeze = AnimationController(vsync: this);
  static const _down = FluxSpring(dampingRatio: .99, stiffness: 1754.6);
  static const _up = FluxSpring(dampingRatio: .99, stiffness: 438.65);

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
    final pressed = widget.preview != null;
    if (widget.reduced) {
      _press.value = pressed ? 1 : 0;
      _squeeze.value = 0;
    } else if (pressed != (oldWidget.preview != null) || oldWidget.reduced) {
      (pressed ? FloatingBarMetrics.pressEnter : FloatingBarMetrics.pressExit)
          .animateTo(_press, pressed ? 1 : 0);
      (pressed ? _down : _up).animateTo(_squeeze, pressed ? 1 : 0);
    }
    if (widget.preview case final preview?) {
      if (widget.reduced || widget.dragging) {
        _position.value = preview;
      } else if (oldWidget.preview != preview) {
        _position.animateTo(
          preview,
          duration: FluxMotion.controlDuration,
          curve: FluxMotion.controlCurve,
        );
      }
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
    _press.dispose();
    _squeeze.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _SegmentPreview(
    notifier: widget.preview != null || _waitingForPage ? _position : null,
    child: widget.builder(_position, _press, _squeeze),
  );
}

/// 只在试选时覆盖标签的视觉进度，读屏和点击仍使用已提交的选中项。
class _SegmentPreview extends InheritedNotifier<Animation<double>> {
  const _SegmentPreview({required super.notifier, required super.child});
}

/// 按下、横拖时只让命中的项变淡，选择语义仍以宿主为准。
class _SegmentPress extends InheritedWidget {
  const _SegmentPress({required this.index, required super.child});
  final int? index;
  @override
  bool updateShouldNotify(_SegmentPress oldWidget) => index != oldWidget.index;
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
    this.indicator,
    this.edges,
    this.viewport,
    this.press,
    this.squeeze,
  });

  static const inset = EdgeInsets.symmetric(horizontal: 3, vertical: 7);
  final int count;
  final Animation<double> position;
  final double height;
  final BorderRadiusGeometry radius;
  final Color selectedColor;

  /// 分页导航可使用主题标记。表单里的分段选择仍用普通滑块。
  final ShapeDecoration? indicator;
  final Widget child;
  final Animation<double>? press;
  final Animation<double>? squeeze;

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

  static Widget pressContent(BuildContext context, int index, Widget child) {
    final press = context.dependOnInheritedWidgetOfExactType<_SegmentPress>();
    if (press == null) return child;
    return AnimatedOpacity(
      opacity: press.index == index ? FloatingBarMetrics.pressedOpacity : 1,
      duration: isReducedMotionEnabled(context)
          ? Duration.zero
          : FloatingBarMetrics.contentDuration,
      curve: FloatingBarMetrics.contentCurve,
      child: child,
    );
  }

  // 可横滚的分段没有试选滑块，仍由各项自己画按压底色。
  static Widget feedback(
    Set<WidgetState> states,
    BorderRadiusGeometry radius,
    Widget child,
  ) => Padding(
    padding: inset,
    child: Builder(
      builder: (context) {
        final press = context
            .dependOnInheritedWidgetOfExactType<_SegmentPress>();
        return FluxStateLayer(
          shape: RoundedSuperellipseBorder(borderRadius: radius),
          states: press?.index != null && states.contains(WidgetState.pressed)
              ? states.difference(const {WidgetState.pressed})
              : states,
          child: child,
        );
      },
    ),
  );

  static Widget draggable({
    required List<Object> values,
    required int selectedIndex,
    required ValueChanged<int>? onSelected,
    required double height,
    required BorderRadiusGeometry radius,
    required Color selectedColor,
    required Widget child,
    ShapeDecoration? indicator,
    bool Function(int index)? enabled,
    FluxTabController? tabs,
    List<double>? edges,
  }) => ChoiceDrag(
    values: values,
    edges: edges,
    selectedIndex: selectedIndex,
    onSelected: onSelected,
    enabled: enabled,
    builder: (context, preview, index, dragging, child) => _SegmentSlide(
      selectedIndex: selectedIndex,
      count: values.length,
      preview: preview,
      dragging: dragging,
      reduced: isReducedMotionEnabled(context),
      tabs: tabs,
      builder: (position, press, squeeze) => SegmentTrack(
        count: values.length,
        indicator: indicator,
        edges: edges,
        position: position,
        press: press,
        squeeze: squeeze,
        height: height,
        radius: radius,
        selectedColor: selectedColor,
        child: _SegmentPress(index: index, child: child),
      ),
    ),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    final highContrast = MediaQuery.highContrastOf(context);
    final marker = highContrast ? null : indicator;
    final content = CustomPaint(
      painter: SegmentIndicatorPainter(
        count: count,
        edges: edges,
        position: position,
        press: press,
        squeeze: squeeze,
        pressedColor: scheme.onSurface.withValues(
          alpha: theme.brightness == Brightness.dark ? .26 : .14,
        ),
        direction: Directionality.of(context),
        color:
            marker?.color ??
            (theme.brightness == Brightness.dark
                ? scheme.surfaceContainerHighest
                : scheme.surfaceContainerLowest),
        shape:
            marker?.shape ??
            RoundedSuperellipseBorder(
              borderRadius: radius,
              side: highContrast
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
    this.press,
    this.squeeze,
    this.pressedColor,
    this.inset = SegmentTrack.inset,
  }) : super(repaint: Listenable.merge([position, press, squeeze]));

  final int count;
  final List<double>? edges;
  final Animation<double> position;
  final TextDirection direction;
  final Color color;
  final ShapeBorder shape;
  final EdgeInsets inset;
  final Animation<double>? press;
  final Animation<double>? squeeze;
  final Color? pressedColor;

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
    final slot = inset.deflateRect(
      Rect.fromLTWH(left, 0, end - start, size.height),
    );
    if (slot.isEmpty) return;
    final scale = 1 - .1 * (squeeze?.value ?? 0);
    final rect = Rect.fromCenter(
      center: slot.center,
      width: slot.width * scale,
      height: slot.height * scale,
    );
    final tint = pressedColor;
    final fill = tint == null
        ? color
        : Color.alphaBlend(
            tint.withValues(alpha: tint.a * (press?.value ?? 0)),
            color,
          );
    final paint = Paint()..color = fill;
    if (shape.preferPaintInterior) {
      shape.paintInterior(canvas, rect, paint, textDirection: direction);
    } else {
      canvas.drawPath(
        shape.getOuterPath(rect, textDirection: direction),
        paint,
      );
    }
    shape.paint(canvas, rect, textDirection: direction);
  }

  @override
  bool shouldRepaint(SegmentIndicatorPainter old) =>
      inset != old.inset ||
      position != old.position ||
      press != old.press ||
      squeeze != old.squeeze ||
      pressedColor != old.pressedColor ||
      !listEquals(edges, old.edges) ||
      count != old.count ||
      color != old.color ||
      shape != old.shape ||
      direction != old.direction;
}
