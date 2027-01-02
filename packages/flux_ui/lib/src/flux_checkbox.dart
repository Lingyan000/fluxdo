import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'control_press.dart';
import 'flux_list_item.dart';
import 'flux_list_row.dart';
import 'flux_motion.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'motion.dart';
import 'press_feedback.dart';
import 'selection_check.dart';

/// 受控复选框。仅在外层接受新值时更新标记。
class FluxCheckbox extends StatelessWidget {
  const FluxCheckbox({
    super.key,
    required this.value,
    this.mixed = false,
    required this.onChanged,
    this.semanticLabel,
    this.focusNode,
    this.density,
    this.shape,
    this.side,
    this.activeColor,
  });

  final bool value;

  /// 部分选中时显示横线，下一次激活请求全选。
  final bool mixed;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;
  final FocusNode? focusNode;
  final FluxDensity? density;
  final OutlinedBorder? shape;
  final BorderSide? side;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    final change = onChanged;
    final theme = FluxTheme.of(context);
    final resolved = density ?? theme.density;
    return _CheckboxAction(
      indicator: FluxCheckboxIndicator(
        value: value,
        mixed: mixed,
        enabled: change != null,
        size: _markSize(resolved),
        shape: shape,
        side: side,
        activeColor: activeColor,
      ),
      onChanged: change,
      semanticLabel: semanticLabel,
      focusNode: focusNode,
      feedbackBuilder: (states, _, content) => FluxStateLayer(
        shape: theme.shapes.circle() as OutlinedBorder,
        states: states,
        child: content,
      ),
      layout: (mark) => SizedBox.square(
        dimension: resolved.minTarget,
        child: Center(child: mark),
      ),
    );
  }
}

/// 整行和标记共用一个开关动作、一个焦点和一个复选语义节点。
class FluxCheckboxRow extends StatelessWidget {
  const FluxCheckboxRow({
    super.key,
    required this.value,
    this.mixed = false,
    required this.onChanged,
    required this.title,
    this.subtitle,
    this.secondary,
    this.contentPadding,
    this.dense,
    this.controlPosition,
    this.focusNode,
    this.shape,
    this.activeColor,
    this.side,
  });

  final bool value;

  /// 部分选中时显示横线，下一次激活请求全选。
  final bool mixed;
  final ValueChanged<bool>? onChanged;
  final Widget title;
  final Widget? subtitle;
  final Widget? secondary;
  final EdgeInsetsGeometry? contentPadding;
  final bool? dense;
  final FluxControlPosition? controlPosition;
  final FocusNode? focusNode;
  final OutlinedBorder? shape;
  final BorderSide? side;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    final change = onChanged;
    final first =
        (controlPosition ?? FluxListStyle.maybeOf(context)?.controlPosition) ==
        FluxControlPosition.leading;
    return _CheckboxAction(
      indicator: FluxCheckboxIndicator(
        value: value,
        mixed: mixed,
        enabled: change != null,
        size: _markSize(FluxTheme.of(context).density),
        shape: shape,
        activeColor: activeColor,
        side: side,
      ),
      onChanged: change,
      focusNode: focusNode,
      feedbackBuilder: (states, press, child) =>
          FluxListFeedback(states: states, press: press, child: child),
      layout: (indicator) {
        final mark = SizedBox.square(
          dimension: 40,
          child: Center(child: indicator),
        );
        return FluxListRow(
          excludeStateSemantics: true,
          enabled: change != null,
          title: title,
          subtitle: subtitle,
          contentPadding: contentPadding,
          dense: dense,
          leading: first ? mark : secondary,
          trailing: first ? secondary : mark,
        );
      },
    );
  }
}

double _markSize(FluxDensity density) =>
    density == FluxDensity.compact ? 20 : 26;

class _CheckboxAction extends StatefulWidget {
  const _CheckboxAction({
    required this.indicator,
    required this.onChanged,
    required this.layout,
    required this.feedbackBuilder,
    this.focusNode,
    this.semanticLabel,
  });

  final FluxCheckboxIndicator indicator;
  final ValueChanged<bool>? onChanged;
  final Widget Function(Widget) layout;
  final Widget Function(Set<WidgetState>, FluxPressController, Widget)
  feedbackBuilder;
  final FocusNode? focusNode;
  final String? semanticLabel;

  @override
  State<_CheckboxAction> createState() => _CheckboxActionState();
}

class _CheckboxActionState extends State<_CheckboxAction>
    with SingleTickerProviderStateMixin {
  // 按压与笔画时序来源见 docs/component-guidelines.md「HyperOS 风格参考」。
  late final _press = ControlPress(
    this,
    spring: const FluxSpring(dampingRatio: .99, stiffness: 986.96),
  );
  late final _scale = Tween(begin: 1.0, end: .85).animate(_press.motion);
  bool _requested = false;

  void _activate() {
    _requested = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _requested = false);
    widget.onChanged!(widget.indicator.mixed || !widget.indicator.value);
  }

  @override
  void didUpdateWidget(_CheckboxAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_requested && widget.indicator._frame != oldWidget.indicator._frame) {
      _requested = false;
      HapticFeedback.selectionClick();
    }
  }

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mark = widget.indicator;
    _press.reduced = isReducedMotionEnabled(context);
    return _press.listen(
      context,
      enabled: mark.enabled,
      child: FluxActionSurface(
        onTap: mark.enabled ? _activate : null,
        semanticLabel: widget.semanticLabel,
        focusNode: widget.focusNode,
        checked: !mark.mixed && mark.value,
        mixed: mark.mixed,
        pressBuilder: widget.feedbackBuilder,
        child: widget.layout(ScaleTransition(scale: _scale, child: mark)),
      ),
    );
  }
}

/// 仅绘制复选标记。适用于已经由父级提供点击、焦点和复选语义的整行。
class FluxCheckboxIndicator extends StatelessWidget {
  const FluxCheckboxIndicator({
    super.key,
    required this.value,
    this.mixed = false,
    this.enabled = true,
    this.size = 26,
    this.activeColor,
    this.shape,
    this.side,
  }) : assert(size >= 0);

  final bool value;
  final bool mixed;
  final bool enabled;
  final double size;
  final Color? activeColor;
  final OutlinedBorder? shape;
  final BorderSide? side;

  _CheckFrame get _frame {
    final active = value || mixed ? 1.0 : 0.0;
    return (
      fill: active,
      opacity: active,
      end: active,
      mixed: mixed ? 1.0 : 0.0,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final fill = enabled ? activeColor ?? colors.selected : colors.disabled;
    final front = activeColor == null
        ? colors.onSelected
        : fill.computeLuminance() > .179
        ? FluxSwatches.black
        : FluxSwatches.white;
    final outline = shape ?? theme.shapes.circle() as OutlinedBorder;
    final edge =
        side ??
        (MediaQuery.highContrastOf(context)
            ? BorderSide(
                color: enabled ? colors.outline : colors.disabled,
                width: 1.6,
              )
            : outline.side);
    final off = colors.foreground.withValues(alpha: enabled ? .11 : .055);
    final reduced = isReducedMotionEnabled(context);
    return TweenAnimationBuilder<_CheckFrame>(
      key: ValueKey(reduced),
      duration: reduced ? Duration.zero : const Duration(milliseconds: 300),
      tween: _CheckTween(_frame),
      builder: (context, frame, _) => CustomPaint(
        size: Size.square(size),
        painter: _CheckPainter(
          frame,
          outline,
          edge,
          Color.lerp(off, fill, frame.fill)!,
          enabled ? front : colors.surface,
        ),
      ),
    );
  }
}

typedef _CheckFrame = ({double fill, double opacity, double end, double mixed});

/// 底色持续 300ms。前 200ms 画完勾，最后 100ms 笔尖回收。
/// 中途切换从当前笔画续接，全选和半选之间仅改变折点。
class _CheckTween extends Tween<_CheckFrame> {
  _CheckTween(_CheckFrame target) : super(end: target);

  @override
  _CheckFrame lerp(double t) {
    final a = begin!;
    final b = end!;
    double ease(double t) => Curves.fastOutSlowIn.transform(t.clamp(0.0, 1.0));
    final active = b.fill == 1;
    final peak = 1 + (1 - a.end).clamp(0.0, 1.0) * .06;
    final stroke = !active
        ? a.end * (1 - t)
        : t < 2 / 3
        ? lerpDouble(a.end, peak, t * 1.5)!
        : lerpDouble(peak, 1, ease(t * 3 - 2))!;
    return (
      fill: lerpDouble(a.fill, b.fill, ease(t))!,
      opacity: lerpDouble(a.opacity, b.opacity, ease(t * (active ? 30 : 2)))!,
      end: stroke,
      mixed: lerpDouble(a.mixed, b.mixed, ease(t * (b.mixed == 1 ? 1.5 : 2)))!,
    );
  }
}

class _CheckPainter extends CustomPainter {
  const _CheckPainter(
    this.frame,
    this.shape,
    this.edge,
    this.fill,
    this.foreground,
  );

  final _CheckFrame frame;
  final OutlinedBorder shape;
  final BorderSide edge;
  final Color fill;
  final Color foreground;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawPath(shape.getOuterPath(rect), Paint()..color = fill);
    if (edge.style != BorderStyle.none && frame.fill < 1) {
      shape
          .copyWith(side: BorderSide.lerp(edge, BorderSide.none, frame.fill))
          .paint(canvas, rect);
    }
    final extent = size.shortestSide * .74;
    paintSelectionCheck(
      canvas,
      Rect.fromCenter(center: rect.center, width: extent, height: extent),
      foreground.withValues(alpha: foreground.a * frame.opacity),
      end: frame.end,
      mixed: frame.mixed,
    );
  }

  @override
  bool shouldRepaint(_CheckPainter oldDelegate) =>
      frame != oldDelegate.frame ||
      fill != oldDelegate.fill ||
      foreground != oldDelegate.foreground ||
      edge != oldDelegate.edge ||
      shape != oldDelegate.shape;
}
