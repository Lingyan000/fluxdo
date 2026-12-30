import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_motion.dart';
import 'flux_shapes.dart';
import 'flux_swatch.dart';
import 'flux_input_tracker.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 滑杆在逻辑坐标中的几何。起止坐标已经过方向换算，按压与焦点不改变命中区。
typedef FluxSliderGeometry = ({
  double start,
  double end,
  double thumb,
  double press,
  bool enabled,
  bool highlighted,
  int? divisions,
});

/// 受控滑杆。拖动实时请求变更，显示值始终由宿主回传。
/// [divisions] 是等分数，省略时连续调节。密集刻度只省略绘制。
/// [formatValue] 同时用于拖动提示和读屏，未提供时读出相对百分比。
class FluxSlider extends StatefulWidget {
  const FluxSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.onChangeStart,
    this.onChangeEnd,
    this.onChangeCancel,
    this.formatValue,
    this.swatch,
    this.semanticLabel,
    this.focusNode,
    this.painterBuilder,
    this.horizontalPadding = FluxSpacing.large,
    this.relativeExtent,
    this.dragTrack = false,
    this.showIndicator = true,
  }) : assert(min <= value && value <= max),
       assert(divisions == null || divisions > 0),
       assert(relativeExtent == null || relativeExtent > 0),
       assert(horizontalPadding >= 0);

  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeStart;

  /// 正常结束时报告最后请求的值。取消手势不会调用，也不会撤销已接受的值。
  final ValueChanged<double>? onChangeEnd;

  /// 已开始的拖动被打断时，宿主可以结束预览或撤销本次事务。
  final VoidCallback? onChangeCancel;
  final String Function(double)? formatValue;

  /// 颜色编辑器使用调用方绘制的渐变轨道，滑块显示当前采样色。
  final Color? swatch;
  final String? semanticLabel;
  final FocusNode? focusNode;

  /// 轨道两端留白。设置为零可与同一列的文字对齐，热区仍覆盖整行。
  final double horizontalPadding;

  /// 自绘刻度尺从当前值开始拖动，走完全量程所需的逻辑像素。
  /// 点按按距中心的偏移微调，提示居中。留空时按绝对位置取值。
  final double? relativeExtent;

  /// 指针固定时拖动刻度本身。点按仍直接选择所点刻度。
  final bool dragTrack;
  final bool showIndicator;

  /// 复用滑杆的手势、键盘和数值提示，只替换绘制。
  final CustomPainter Function(
    BuildContext context,
    FluxSliderGeometry geometry,
  )?
  painterBuilder;

  @override
  State<FluxSlider> createState() => _FluxSliderState();
}

class _FluxSliderState extends State<FluxSlider> {
  static const _duration = Duration(milliseconds: 120);
  static final _curve = FluxMotion.fastEffects.curveFor(_duration);
  final _indicator = OverlayPortalController();
  final _focus = FocusNode();
  bool _pressed = false;
  bool _focused = false;
  bool _hovered = false;
  double? _lastRequest;
  double _startX = 0;
  double _startFraction = 0;

  bool get _enabled => widget.onChanged != null && widget.min < widget.max;
  double get _range => widget.max - widget.min;
  double get _fraction =>
      _range == 0 ? 0 : (widget.value - widget.min) / _range;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(FluxSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_enabled) {
      _pressed = false;
      _lastRequest = null;
    }
  }

  double _valueAt(double fraction) {
    if (fraction <= 0) return widget.min;
    if (fraction >= 1) return widget.max;
    final count = widget.divisions;
    if (count == null) return widget.min + fraction * _range;
    final index = (fraction * count).round();
    if (index == count) return widget.max;
    return widget.min + index * _range / count;
  }

  String _format(double value) =>
      widget.formatValue?.call(value) ??
      '${_range == 0 ? 0 : ((value - widget.min) * 100 / _range).round()}%';

  void _start() {
    (widget.focusNode ?? _focus).requestFocus();
    _lastRequest = widget.value;
    widget.onChangeStart?.call(widget.value);
  }

  void _change(double value) {
    // 同一帧可收到多次移动。反向拖回原档时也要把最后一次请求交给宿主。
    if (value == _lastRequest) return;
    _lastRequest = value;
    widget.onChanged?.call(value);
  }

  void _finish({bool cancelled = false}) {
    final value = _lastRequest;
    _lastRequest = null;
    if (_pressed) setState(() => _pressed = false);
    if (_indicator.isShowing) _indicator.hide();
    if (value == null) return;
    if (cancelled) {
      widget.onChangeCancel?.call();
    } else {
      widget.onChangeEnd?.call(value);
    }
  }

  void _adjust(double value) {
    if (!_enabled || value == widget.value || _pressed) return;
    _start();
    _change(value);
    _finish();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final step = 1 / (widget.divisions ?? 20);
    final up = _valueAt(_fraction + step);
    final down = _valueAt(_fraction - step);
    final increase = _enabled && up > widget.value;
    final decrease = _enabled && down < widget.value;
    return Semantics(
      container: true,
      slider: true,
      label: widget.semanticLabel,
      enabled: _enabled,
      value: _format(widget.value),
      increasedValue: increase ? _format(up) : null,
      decreasedValue: decrease ? _format(down) : null,
      onIncrease: increase ? () => _adjust(up) : null,
      onDecrease: decrease ? () => _adjust(down) : null,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => _adjust(up),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
              _adjust(down),
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _adjust(rtl ? up : down),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _adjust(rtl ? down : up),
          const SingleActivator(LogicalKeyboardKey.home): () =>
              _adjust(widget.min),
          const SingleActivator(LogicalKeyboardKey.end): () =>
              _adjust(widget.max),
        },
        child: FocusableActionDetector(
          enabled: _enabled,
          focusNode: widget.focusNode ?? _focus,
          mouseCursor: _enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onShowFocusHighlight: (v) => setState(() => _focused = v),
          onShowHoverHighlight: (v) => setState(() => _hovered = v),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.hasBoundedWidth
                  ? constraints.maxWidth
                  : 192.0;
              final track = _Track(width, widget.horizontalPadding, rtl);
              final thumb = track.x(_fraction);
              final control = _control(context, theme, track, thumb);
              if (!_enabled ||
                  widget.formatValue == null ||
                  Overlay.maybeOf(context) == null) {
                return control;
              }
              return OverlayPortal.overlayChildLayoutBuilder(
                controller: _indicator,
                overlayChildBuilder: (_, layout) => _label(
                  theme,
                  layout,
                  widget.relativeExtent == null ? thumb : width / 2,
                ),
                child: control,
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _label(
    FluxThemeData theme,
    OverlayChildLayoutInfo layout,
    double thumb,
  ) {
    final anchor = MatrixUtils.transformPoint(
      layout.childPaintTransform,
      Offset(thumb, layout.childSize.height / 2),
    );
    return IgnorePointer(
      child: ExcludeSemantics(
        child: CustomSingleChildLayout(
          delegate: _LabelPosition(anchor),
          child: Container(
            decoration: BoxDecoration(
              color: theme.colors.inverseSurface,
              borderRadius: theme.shapes.borderRadius(FluxShapes.fullThreshold),
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: FluxSpacing.medium,
              vertical: FluxSpacing.small,
            ),
            child: Text(
              _format(widget.value),
              style: theme.text.label.copyWith(
                color: theme.colors.onInverseSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _control(
    BuildContext context,
    FluxThemeData theme,
    _Track track,
    double thumb,
  ) {
    final settings = MediaQuery.maybeGestureSettingsOf(context);
    final reduced = isReducedMotionEnabled(context);
    final highlighted =
        _enabled &&
        (_hovered || (_focused && FluxInputTracker.showFocusOf(context)));
    void move(Offset point, {bool tap = false}) {
      final extent = widget.relativeExtent;
      if (extent == null) {
        _change(_valueAt(track.fraction(point.dx)));
        return;
      }
      final distance = point.dx - (tap ? track.width / 2 : _startX);
      final delta =
          distance /
          extent *
          (track.rtl ? -1 : 1) *
          (!tap && widget.dragTrack ? -1 : 1);
      _change(_valueAt((tap ? _fraction : _startFraction) + delta));
    }

    Widget paint(double press) => CustomPaint(
      size: Size(track.width, theme.density.minTarget),
      painter:
          widget.painterBuilder?.call(context, (
            start: track.x(0),
            end: track.x(1),
            thumb: thumb,
            press: press,
            enabled: _enabled,
            highlighted: highlighted,
            divisions: widget.divisions,
          )) ??
          _SliderPainter(
            theme: theme,
            track: track,
            thumb: thumb,
            swatch: widget.swatch,
            divisions: widget.divisions,
            enabled: _enabled,
            highlighted: highlighted,
            press: press,
          ),
    );

    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      gestures: {
        if (_enabled)
          _SliderGesture: GestureRecognizerFactoryWithHandlers<_SliderGesture>(
            _SliderGesture.new,
            (r) => r
              ..gestureSettings = settings
              ..dragStartBehavior = DragStartBehavior.down
              ..onTapDown = (_) {
                setState(() => _pressed = true);
                if (widget.showIndicator) _indicator.show();
              }
              // 等待横拖或点按胜出，纵向滚动、长按说明均不写入。
              ..onTapUp = (e) {
                _start();
                move(e.localPosition, tap: true);
                _finish();
              }
              ..onDragStart = (e) {
                _startX = e.localPosition.dx;
                _startFraction = _fraction;
                _start();
              }
              ..onDragUpdate = (_) {
                move(r.position);
              }
              ..onDragEnd = (e) {
                move(e.localPosition);
                _finish();
              }
              ..onCancel = () => _finish(cancelled: true),
          ),
      },
      child: reduced
          ? paint(_pressed ? 1 : 0)
          : TweenAnimationBuilder<double>(
              duration: _duration,
              curve: _curve,
              tween: Tween(end: _pressed ? 1 : 0),
              builder: (_, press, _) => paint(press),
            ),
    );
  }
}

/// 识别器首帧的位置会用起点加最后一次增量重算，慢拖时会漏掉过阈值前
/// 的位移。直接使用当前指针的局部坐标，手势竞争和取消仍交给框架。
class _SliderGesture extends TapAndHorizontalDragGestureRecognizer {
  Offset position = Offset.zero;

  @override
  void handleEvent(PointerEvent event) {
    position = event.localPosition;
    super.handleEvent(event);
  }
}

/// 手柄中心、刻度与命中共用同一区间，窄栏优先为滑动留出空间。
class _Track {
  _Track(this.width, double padding, this.rtl)
    : inset = math.min(padding, math.max(0, width / 4 - height / 2));

  final double width;
  final double inset;
  final bool rtl;
  static const height = 16.0;
  double get start => math.min(inset + height / 2, width / 4);
  double get travel => width - 2 * start;

  double x(double fraction) => start + travel * (rtl ? 1 - fraction : fraction);
  double fraction(double x) {
    final t = travel > 0 ? (x - start) / travel : 0.0;
    return rtl ? 1 - t : t;
  }
}

class _SliderPainter extends CustomPainter {
  const _SliderPainter({
    required this.theme,
    required this.track,
    required this.thumb,
    required this.swatch,
    required this.divisions,
    required this.enabled,
    required this.highlighted,
    required this.press,
  });

  final FluxThemeData theme;
  final _Track track;
  final double thumb;
  final Color? swatch;
  final int? divisions;
  final bool enabled;
  final bool highlighted;
  final double press;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final colors = theme.colors;
    final shapes = theme.shapes;
    final center = Offset(thumb, size.height / 2);
    if (swatch case final sample?) {
      final radius = math.min(14.0, size.shortestSide / 2);
      final ink = Paint();
      if (highlighted || press > 0) {
        canvas.drawCircle(
          center,
          radius + 3,
          ink..color = colors.selected.withValues(alpha: .35),
        );
      }
      canvas.drawCircle(
        center + const Offset(0, 1),
        radius,
        ink..color = colors.shadow.withValues(alpha: .20),
      );
      canvas.drawCircle(center, radius, ink..color = FluxSwatches.white);
      canvas.drawCircle(center, math.max(0.0, radius - 3), ink..color = sample);
      return;
    }
    final active = enabled ? colors.selected : colors.disabled;
    final inactive = enabled
        ? colors.inactiveTrack
        : colors.foreground.withValues(alpha: .12);
    final radius = shapes.radius(FluxShapes.fullThreshold);
    final gap = 6 - press;
    final rect = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: size.width - 2 * track.inset,
      height: math.min(_Track.height, size.height),
    );
    final ink = Paint();
    void segment(double left, double right, Color color) {
      if (left >= right) return;
      final part = Rect.fromLTRB(left, rect.top, right, rect.bottom);
      canvas.drawRRect(
        RRect.fromRectAndRadius(part, shapes.radius(2)),
        ink..color = color,
      );
    }

    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rect, radius));
    if (thumb > track.start) {
      segment(rect.left, thumb - gap, track.rtl ? inactive : active);
    }
    if (thumb < size.width - track.start) {
      segment(thumb + gap, rect.right, track.rtl ? active : inactive);
    }
    // 先按可用间距判断，数万档的整数区间也不逐个遍历。
    final count = divisions;
    if (enabled && count == null && (track.x(1) - thumb).abs() > gap) {
      canvas.drawCircle(Offset(track.x(1), center.dy), 2, ink..color = active);
    } else if (enabled && count != null && track.travel >= count * 12) {
      for (var i = 0; i <= count; i++) {
        final x = track.x(i / count);
        if ((x - thumb).abs() <= gap) continue;
        final selected = track.rtl ? x > thumb : x < thumb;
        ink.color = selected ? colors.onSelected : colors.onTonal;
        canvas.drawCircle(Offset(x, center.dy), 2, ink);
      }
    }
    canvas.restore();

    if (highlighted || press > 0) {
      canvas.drawCircle(
        center,
        math.min(24, center.dy),
        ink..color = active.withValues(alpha: highlighted ? .1 : .1 * press),
      );
    }
    final handle = Rect.fromCenter(
      center: center,
      width: 4 - 2 * press,
      height: math.min(44, size.height),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(handle, radius),
      ink..color = active,
    );
  }

  @override
  bool shouldRepaint(_SliderPainter old) =>
      theme != old.theme ||
      thumb != old.thumb ||
      swatch != old.swatch ||
      divisions != old.divisions ||
      track.inset != old.track.inset ||
      track.rtl != old.track.rtl ||
      enabled != old.enabled ||
      highlighted != old.highlighted ||
      press != old.press;
}

class _LabelPosition extends SingleChildLayoutDelegate {
  const _LabelPosition(this.anchor);
  final Offset anchor;

  // 定位区域占满浮层，气泡只包住文字和内边距。
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) => positionDependentBox(
    size: size,
    childSize: childSize,
    target: anchor,
    verticalOffset: 32,
    preferBelow: false,
  );

  @override
  bool shouldRelayout(_LabelPosition oldDelegate) =>
      anchor != oldDelegate.anchor;
}
