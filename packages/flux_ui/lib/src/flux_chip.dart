import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'control_press.dart';
import 'control_target.dart';
import 'flux_control_labels.dart';
import 'flux_motion.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'flux_theme_extension.dart';
import 'flux_tooltip.dart';
import 'motion.dart';
import 'selection_check.dart';

@immutable
class FluxChipStyle extends FluxThemeExtension<FluxChipStyle> {
  const FluxChipStyle({
    this.shape,
    this.backgroundColor,
    this.selectedColor,
    this.checkmarkColor,
    this.labelStyle,
    this.side,
  });

  final OutlinedBorder? shape;
  final Color? backgroundColor;
  final Color? selectedColor;
  final Color? checkmarkColor;
  final TextStyle? labelStyle;
  final BorderSide? side;

  @override
  FluxChipStyle copyWith({
    OutlinedBorder? shape,
    Color? backgroundColor,
    Color? selectedColor,
    Color? checkmarkColor,
    TextStyle? labelStyle,
    BorderSide? side,
  }) => FluxChipStyle(
    shape: shape ?? this.shape,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    selectedColor: selectedColor ?? this.selectedColor,
    checkmarkColor: checkmarkColor ?? this.checkmarkColor,
    labelStyle: labelStyle ?? this.labelStyle,
    side: side ?? this.side,
  );

  @override
  FluxChipStyle lerp(covariant FluxChipStyle? other, double t) {
    if (other == null) return this;
    return FluxChipStyle(
      shape: t < .5 ? shape : other.shape,
      backgroundColor: Color.lerp(backgroundColor, other.backgroundColor, t),
      selectedColor: Color.lerp(selectedColor, other.selectedColor, t),
      checkmarkColor: Color.lerp(checkmarkColor, other.checkmarkColor, t),
      labelStyle: t < .5 ? labelStyle : other.labelStyle,
      side: t < .5 ? side : other.side,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxChipStyle &&
          shape == other.shape &&
          backgroundColor == other.backgroundColor &&
          selectedColor == other.selectedColor &&
          checkmarkColor == other.checkmarkColor &&
          labelStyle == other.labelStyle &&
          side == other.side;

  @override
  int get hashCode => Object.hash(
    shape,
    backgroundColor,
    selectedColor,
    checkmarkColor,
    labelStyle,
    side,
  );
}

extension FluxChipDefaults on FluxThemeData {
  FluxChipStyle get chipTheme =>
      extension<FluxChipStyle>() ?? const FluxChipStyle();
}

/// 静态标签没有焦点。可选、可执行和可移除的标签共享排版和热区，分别提供对应的读屏动作。
class FluxChip extends StatelessWidget {
  const FluxChip({
    super.key,
    required this.label,
    this.avatar,
    this.density,
    this.tooltip,
    this.side,
    this.labelStyle,
    this.padding,
  });
  final Widget label;
  final Widget? avatar;
  final FluxDensity? density;
  final String? tooltip;
  final BorderSide? side;
  final TextStyle? labelStyle;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) => buildChip(context);

  @protected
  Widget buildChip(
    BuildContext context, {
    VoidCallback? onTap,
    bool interactive = false,
    bool? selected,
    bool? single,
    bool showCheckmark = false,
    Color? selectedColor,
    Color? disabledColor,
    Widget? trailing,
  }) {
    final theme = FluxTheme.of(context);
    final style = theme.chipTheme;
    final colors = theme.colors;
    final disabled = interactive && onTap == null;
    final active = selected == true;
    final states = <WidgetState>{
      if (active) WidgetState.selected,
      if (disabled) WidgetState.disabled,
    };
    final border =
        WidgetStateProperty.resolveAs<OutlinedBorder?>(style.shape, states) ??
        RoundedSuperellipseBorder(borderRadius: theme.shapes.borderRadius(8));
    final edge =
        side ??
        WidgetStateProperty.resolveAs<BorderSide?>(style.side, states) ??
        (active
            ? BorderSide.none
            : BorderSide(
                color: disabled
                    ? colors.foreground.withValues(alpha: .12)
                    : colors.border,
              ));
    final shape = border.copyWith(side: edge);
    final bg = disabled
        ? disabledColor ??
              (active
                  ? colors.foreground.withValues(alpha: .12)
                  : FluxSwatches.transparent)
        : active
        ? selectedColor ?? style.selectedColor ?? colors.tonal
        : style.backgroundColor ?? FluxSwatches.transparent;
    final color = disabled
        ? colors.disabled
        : WidgetStateProperty.resolveAs<Color?>(
                labelStyle?.color ?? style.labelStyle?.color,
                states,
              ) ??
              (active ? colors.onTonal : colors.secondary);
    final separateMark = showCheckmark && avatar == null;
    final lead = showCheckmark
        ? _SelectionMark(
            selected: active,
            color: style.checkmarkColor ?? color,
            avatar: avatar,
          )
        : avatar;
    final insets =
        padding ??
        EdgeInsetsDirectional.fromSTEB(
          avatar == null ? 12 : 8,
          0,
          trailing == null ? 12 : 2,
          0,
        );
    final compact = density == FluxDensity.compact;
    final labelWidget = DefaultTextStyle(
      style: theme.text.label
          .merge(style.labelStyle)
          .merge(labelStyle)
          .copyWith(color: color),
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      child: label,
    );
    Widget face = IconTheme.merge(
      data: IconThemeData(color: color, size: 18),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: compact ? 28 : 32),
        child: Padding(
          padding: insets,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: separateMark
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: [
              ?lead,
              if (avatar != null) const SizedBox(width: 8),
              Flexible(child: labelWidget),
              ?trailing,
            ],
          ),
        ),
      ),
    );
    final decoration = ShapeDecoration(color: bg, shape: shape);
    final min = (density ?? theme.density).minTarget;
    if (interactive) {
      face = _InteractiveChip(
        onTap: onTap,
        selected: selected,
        single: single,
        minimum: min,
        expandWidth: separateMark,
        decoration: decoration,
        child: face,
      );
    } else {
      face = DecoratedBox(decoration: decoration, child: face);
      if (trailing != null) {
        face = ControlTarget(minimum: min, expandWidth: false, child: face);
      }
    }
    if (tooltip case final message? when message.isNotEmpty) {
      face = FluxTooltip(message: message, child: face);
    }
    return face;
  }
}

/// 手势只负责请求变更，选中状态由宿主确认。热区、前景和轮廓共用同一次按压。
class _InteractiveChip extends StatefulWidget {
  const _InteractiveChip({
    required this.onTap,
    required this.selected,
    required this.single,
    required this.minimum,
    required this.expandWidth,
    required this.decoration,
    required this.child,
  });

  final VoidCallback? onTap;
  final bool? selected;
  final bool? single;
  final double minimum;
  final bool expandWidth;
  final ShapeDecoration decoration;
  final Widget child;

  @override
  State<_InteractiveChip> createState() => _InteractiveChipState();
}

class _InteractiveChipState extends State<_InteractiveChip>
    with SingleTickerProviderStateMixin {
  late final _press = ControlPress(this);
  bool _requested = false;

  void _activate() {
    if (widget.selected != null) {
      _requested = true;
      // 同一个选项可能被再次点击，也可能被宿主拒绝。后续外部回填不产生触感。
      WidgetsBinding.instance.addPostFrameCallback((_) => _requested = false);
    }
    widget.onTap?.call();
  }

  @override
  void didUpdateWidget(_InteractiveChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_requested && widget.selected != oldWidget.selected) {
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
    final reduced = isReducedMotionEnabled(context);
    _press.reduced = reduced;
    return _press.listen(
      context,
      enabled: widget.onTap != null,
      child: FluxActionSurface(
        onTap: widget.onTap == null ? null : _activate,
        selected: widget.single == true ? widget.selected : null,
        checked: widget.single == false ? widget.selected : null,
        feedbackBuilder: (states, child) => ControlTarget(
          minimum: widget.minimum,
          expandWidth: widget.expandWidth,
          child: TweenAnimationBuilder<Decoration?>(
            tween: DecorationTween(end: widget.decoration),
            duration: reduced ? Duration.zero : FluxMotion.controlDuration,
            curve: FluxMotion.controlCurve,
            child: child,
            builder: (context, value, content) => AnimatedBuilder(
              animation: _press.motion,
              child: content,
              builder: (context, label) =>
                  _surface(context, states, value! as ShapeDecoration, label!),
            ),
          ),
        ),
        child: widget.child,
      ),
    );
  }

  Widget _surface(
    BuildContext context,
    Set<WidgetState> states,
    ShapeDecoration decoration,
    Widget child,
  ) {
    final t = _press.motion.value.clamp(0.0, 1.0);
    var outline = decoration.shape;
    Color? overlay;
    if (t > 0) {
      // Flux 自定按压半径为 16，约为标准标签高度的一半，文字和热区保持原位。
      final theme = FluxTheme.of(context);
      if (outline is RoundedSuperellipseBorder) {
        outline = outline.copyWith(
          borderRadius: BorderRadiusGeometry.lerp(
            outline.borderRadius,
            theme.shapes.borderRadius(16),
            t,
          ),
        );
      }
      overlay = Color.lerp(
        FluxStateLayer.resolve(context, states).fill,
        FluxStateLayer.resolve(context, const {WidgetState.pressed}).fill,
        t,
      );
    }
    return FluxStateLayer(
      shape: outline is OutlinedBorder ? outline : null,
      states: states,
      overlay: overlay,
      child: DecoratedBox(
        decoration: identical(outline, decoration.shape)
            ? decoration
            : ShapeDecoration(color: decoration.color, shape: outline),
        child: child,
      ),
    );
  }
}

class _SelectionMark extends StatelessWidget {
  const _SelectionMark({
    required this.selected,
    required this.color,
    required this.avatar,
  });

  final bool selected;
  final Color color;
  final Widget? avatar;

  @override
  Widget build(BuildContext context) {
    final reduced = isReducedMotionEnabled(context);
    return TweenAnimationBuilder<double>(
      key: ValueKey(reduced),
      duration: reduced ? Duration.zero : FluxMotion.controlDuration,
      curve: FluxMotion.controlCurve,
      tween: Tween(end: selected ? 1 : 0),
      child: avatar,
      builder: (context, t, icon) {
        // 让位、显现和相邻选项的位移由同一进度驱动。连续切换从当前宽度接续。
        if (icon == null) {
          if (t == 0) return const SizedBox(height: 16);
          return SizedBox(
            width: FluxChoiceChip.checkmarkExtent * t,
            height: 16,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: CustomPaint(
                size: Size.square(16 * t),
                painter: _ChipCheck(color, t),
              ),
            ),
          );
        }
        return Stack(
          alignment: Alignment.center,
          children: [
            Opacity(opacity: 1 - t, child: icon),
            if (t > 0)
              Positioned.fill(
                child: Center(
                  child: CustomPaint(
                    size: Size.square(16 * t),
                    painter: _ChipCheck(color, t),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _ChipCheck extends CustomPainter {
  const _ChipCheck(this.color, this.progress);

  final Color color;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    paintSelectionCheck(
      canvas,
      Offset.zero & size,
      color.withValues(alpha: color.a * progress),
    );
  }

  @override
  bool shouldRepaint(_ChipCheck oldDelegate) =>
      oldDelegate.color != color || oldDelegate.progress != progress;
}

class FluxChoiceChip extends FluxChip {
  /// 纯文字选项选中时增加的宽度，包含标记与文字之间的间距。
  static const checkmarkExtent = 16.0 + 4.0;

  const FluxChoiceChip({
    super.key,
    required super.label,
    super.avatar,
    super.density,
    super.tooltip,
    super.labelStyle,
    super.side,
    super.padding,
    required this.selected,
    this.onSelected,
    this.showCheckmark = true,
    this.selectedColor,
    this.disabledColor,
  });
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final bool showCheckmark;
  final Color? selectedColor;
  final Color? disabledColor;

  bool get _single => true;

  @override
  Widget build(BuildContext context) => buildChip(
    context,
    interactive: true,
    selected: selected,
    single: _single,
    selectedColor: selectedColor,
    disabledColor: disabledColor,
    showCheckmark: showCheckmark,
    onTap: onSelected == null ? null : () => onSelected!(!selected),
  );
}

/// 短文本单选组。每行只给一个勾留出伸展余量，选项本身保持自然宽度。
class FluxChoiceChipGroup<T> extends StatelessWidget {
  static final _lineBreak = RegExp(r'[\r\n\u2028\u2029]');

  const FluxChoiceChipGroup({
    super.key,
    required this.values,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final List<T> values;
  final String Function(T value) label;
  final T selected;
  final ValueChanged<T>? onSelected;

  @override
  Widget build(BuildContext context) {
    if (values.isEmpty) return const SizedBox.shrink();
    final theme = FluxTheme.of(context);
    const gap = FluxSpacing.small;
    const padding = EdgeInsets.symmetric(horizontal: 12, vertical: 8);
    final labels = [
      for (final item in values) label(item).replaceAll(_lineBreak, ' '),
    ];
    // 用同一次排版得到各标签的自然宽度。动效只更新所在行，不逐帧量字。
    final measure = TextPainter(
      text: TextSpan(
        text: labels.join('\n'),
        style: theme.text.label.merge(theme.chipTheme.labelStyle),
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    final lines = measure.computeLineMetrics();
    final target = theme.density.minTarget;
    final faceHeight = measure.height / values.length + padding.vertical;
    measure.dispose();
    final rowGap = (faceHeight + gap - target).clamp(0.0, gap);
    return LayoutBuilder(
      builder: (context, constraints) {
        final runs = <List<Widget>>[];
        var used = 0.0;
        for (final (i, value) in values.indexed) {
          final natural =
              (i < lines.length ? lines[i].width.ceilToDouble() : 0.0) +
              padding.horizontal;
          final width = natural < target ? target : natural;
          if (runs.isEmpty || used + gap + width > constraints.maxWidth) {
            runs.add([]);
            used = FluxChoiceChip.checkmarkExtent;
          } else {
            used += gap;
          }
          used += width;
          runs.last.add(
            FluxChoiceChip(
              key: ValueKey<T>(value),
              label: Text(labels[i]),
              padding: padding,
              selected: value == selected,
              onSelected: onSelected == null ? null : (_) => onSelected!(value),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          spacing: rowGap,
          children: [
            for (final run in runs)
              Wrap(spacing: gap, runSpacing: rowGap, children: run),
          ],
        );
      },
    );
  }
}

class FluxFilterChip extends FluxChoiceChip {
  const FluxFilterChip({
    super.key,
    required super.label,
    super.avatar,
    super.density,
    super.tooltip,
    super.labelStyle,
    super.side,
    super.padding,
    super.selected = false,
    super.onSelected,
    super.showCheckmark,
    super.selectedColor,
    super.disabledColor,
  });

  @override
  bool get _single => false;
}

class FluxActionChip extends FluxChip {
  const FluxActionChip({
    super.key,
    required super.label,
    super.avatar,
    super.density,
    super.tooltip,
    required this.onPressed,
  });
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) =>
      buildChip(context, interactive: true, onTap: onPressed);
}

/// 输入标签只在移除按钮上注册点击。删除键和退格键作用于当前焦点标签。
class FluxInputChip extends FluxChip {
  const FluxInputChip({
    super.key,
    required super.label,
    super.avatar,
    super.density,
    super.padding,
    this.deleteIcon,
    this.deleteLabel,
    required this.onDeleted,
  });

  final VoidCallback? onDeleted;
  final Widget? deleteIcon;
  final String? deleteLabel;

  @override
  Widget build(BuildContext context) {
    final remove = onDeleted;
    if (remove == null) return super.build(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.delete): remove,
        const SingleActivator(LogicalKeyboardKey.backspace): remove,
      },
      child: buildChip(
        context,
        trailing: FluxActionSurface(
          semanticLabel:
              deleteLabel ?? FluxControlLabels.maybeOf(context)?.delete,
          onTap: remove,
          feedbackBuilder: (states, child) => FluxStateLayer(
            shape: RoundedSuperellipseBorder(
              borderRadius: FluxTheme.of(context).shapes.borderRadius(6),
            ),
            states: states,
            child: child,
          ),
          child: SizedBox.square(
            dimension: density == FluxDensity.compact ? 28 : 32,
            child: Center(
              child:
                  deleteIcon ??
                  Builder(
                    builder: (context) => SizedBox.square(
                      dimension: 16,
                      child: CustomPaint(
                        painter: _RemoveMark(
                          IconTheme.of(context).color ??
                              FluxTheme.of(context).colors.secondary,
                        ),
                      ),
                    ),
                  ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RemoveMark extends CustomPainter {
  const _RemoveMark(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(w * .2, w * .2), Offset(w * .8, w * .8), p);
    canvas.drawLine(Offset(w * .8, w * .2), Offset(w * .2, w * .8), p);
  }

  @override
  bool shouldRepaint(_RemoveMark oldDelegate) => color != oldDelegate.color;
}
