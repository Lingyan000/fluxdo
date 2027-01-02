import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'action_group_outline.dart';
import 'action_surface.dart';
import 'bar_menu_anchor.dart';
import 'button_group_width.dart';
import 'control_press.dart';
import 'control_target.dart';
import 'flux_bar_actions.dart';
import 'flux_button_style.dart';
import 'flux_motion.dart';
import 'flux_shapes.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';
import 'flux_tooltip.dart';
import 'motion.dart';
import 'press_feedback.dart';

part 'flux_action_button_group.dart';

enum FluxButtonVariant { filled, tonal, outlined, plain }

/// 主次操作共用一个语义入口。图形是可选的前导内容，文字可随系统字号换行。
class FluxButton extends StatelessWidget {
  const FluxButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.variant = FluxButtonVariant.filled,
    this.focusNode,
    this.autofocus = false,
    this.onLongPress,
    this.semanticLabel,
    this.style,
    this.clipBehavior = Clip.none,
  });

  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final Widget child;
  final Widget? icon;
  final FluxButtonVariant variant;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? semanticLabel;
  final FluxButtonStyle? style;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) => ButtonFrame(
    variant: variant,
    focusNode: focusNode,
    autofocus: autofocus,
    onPressed: onPressed,
    onLongPress: onLongPress,
    semanticLabel: semanticLabel,
    style: style,
    clipBehavior: clipBehavior,
    child: icon == null
        ? child
        : Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              icon!,
              const SizedBox(width: FluxSpacing.small),
              Flexible(child: child),
            ],
          ),
  );
}

/// 文字按钮和单图标操作共用的布局、状态与轮廓绘制。
class ButtonFrame extends StatelessWidget {
  const ButtonFrame({
    super.key,
    required this.variant,
    required this.onPressed,
    required this.child,
    this.focusNode,
    this.autofocus = false,
    this.onLongPress,
    this.semanticLabel,
    this.style,
    this.clipBehavior = Clip.none,
    this.iconOnly = false,
    this.tooltipTriggerMode = TooltipTriggerMode.longPress,
    this.selected,
    this.iconSize,
    this.color,
    this.density,
    this.constraints,
    this.padding,
  });

  final FluxButtonVariant variant;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final String? semanticLabel;
  final Widget child;
  final FocusNode? focusNode;
  final bool autofocus;
  final FluxButtonStyle? style;
  final Clip clipBehavior;
  final bool iconOnly;
  final TooltipTriggerMode tooltipTriggerMode;
  final bool? selected;
  final double? iconSize;
  final Color? color;
  final FluxDensity? density;
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? padding;

  FluxButtonStyle _style(BuildContext context, FluxButtonStyles defaults) {
    final local = FluxButtonTheme.maybeOf(context);
    final scope = iconOnly
        ? local?.icon
        : switch (variant) {
            FluxButtonVariant.filled => local?.filled,
            FluxButtonVariant.tonal => local?.tonal,
            FluxButtonVariant.outlined => local?.outlined,
            FluxButtonVariant.plain => local?.plain,
          };
    final global = iconOnly
        ? defaults.icon
        : switch (variant) {
            FluxButtonVariant.filled => defaults.filled,
            FluxButtonVariant.tonal => defaults.tonal,
            FluxButtonVariant.outlined => defaults.outlined,
            FluxButtonVariant.plain => defaults.plain,
          };
    final base = global?.merge(scope) ?? scope;
    return base == null ? style ?? const FluxButtonStyle() : base.merge(style);
  }

  BoxConstraints _bounds(
    FluxButtonStyle style,
    Set<WidgetState> states,
    double height,
  ) {
    if (constraints != null) return constraints!;
    final floor =
        style.minimumSize?.resolve(states) ??
        Size(iconOnly ? height : 64, height);
    final limit = style.maximumSize?.resolve(states) ?? Size.infinite;
    final box = BoxConstraints(
      minWidth: math.min(floor.width, limit.width),
      minHeight: math.min(floor.height, limit.height),
      maxWidth: limit.width,
      maxHeight: limit.height,
    );
    final fixed = style.fixedSize?.resolve(states);
    return fixed == null
        ? box
        : box.tighten(
            width: fixed.width.isFinite ? fixed.width : null,
            height: fixed.height.isFinite ? fixed.height : null,
          );
  }

  (Color?, Color) _paints(FluxColors colors, bool active) => switch (variant) {
    FluxButtonVariant.filled => (colors.accent, colors.onAccent),
    FluxButtonVariant.tonal => (colors.tonal, colors.onTonal),
    _ when active => (
      colors.selected.withValues(alpha: .12),
      colors.selectedForeground,
    ),
    _ => (null, iconOnly ? colors.secondary : colors.accentForeground),
  };

  @override
  Widget build(BuildContext context) {
    if (context.dependOnInheritedWidgetOfExactType<BarButtonScope>() != null) {
      return _BarButtonPress(this);
    }
    return _build(context, null);
  }

  Widget _build(BuildContext context, Animation<double>? press) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final options = _style(context, theme.buttons);
    final active = selected == true;
    final compact = (density ?? options.density) == FluxDensity.compact;
    final height = compact ? 32.0 : 40.0;
    final enabled = onPressed != null || onLongPress != null;
    final (background, foreground) = _paints(colors, active);
    // 带底色的按钮保留自己的前景对比度，已激活的操作沿用选中色。
    final barColor = variant == FluxButtonVariant.plain && !active
        ? FluxBarActions.maybeForegroundOf(context)
        : null;
    final reduced = isReducedMotionEnabled(context);
    final duration = reduced
        ? Duration.zero
        : options.animationDuration ?? FluxMotion.controlDuration;
    final target = switch (options.target) {
      FluxDensity.compact => 0.0,
      FluxDensity.touch => FluxDensity.touch.minTarget,
      null => compact ? FluxDensity.compact.minTarget : theme.density.minTarget,
    };
    final slot = iconOnly
        ? null
        : context.dependOnInheritedWidgetOfExactType<_ActionSlot>();
    Widget buildFace(
      Set<WidgetState> states,
      Widget content, [
      FluxPressController? motion,
    ]) {
      final ink =
          (enabled ? color : null) ??
          options.foregroundColor?.resolve(states) ??
          (enabled ? barColor ?? foreground : colors.disabled);
      final fill =
          options.backgroundColor?.resolve(states) ??
          (enabled || background == null
              ? background
              : colors.foreground.withValues(alpha: .12));
      final size =
          iconSize ??
          options.iconSize?.resolve(states) ??
          (iconOnly ? 24.0 : 18.0);
      final bounds = _bounds(options, states, height);
      final insets =
          style?.padding?.resolve(states) ??
          padding ??
          options.padding?.resolve(states) ??
          (iconOnly
              ? EdgeInsets.all(math.max(0, (height - size) / 2))
              : EdgeInsets.symmetric(
                  horizontal: variant == FluxButtonVariant.plain
                      ? 12
                      : FluxSpacing.large,
                  vertical: compact ? 6 : 10,
                ));
      // 只改变可见形状，避免按下时影响排版或指针命中。
      final radius = theme.shapes
          .resolve(
            states.contains(WidgetState.pressed)
                ? 8
                : iconOnly && active
                ? 12
                : FluxShapes.fullThreshold,
          )
          .clamp(0.0, math.min(height, bounds.maxHeight) / 2);
      final border =
          options.side?.resolve(states) ??
          (variant == FluxButtonVariant.outlined
              ? BorderSide(color: enabled ? colors.outline : colors.border)
              : null);
      final base =
          options.shape?.resolve(states) ??
          RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(radius),
          );
      final shape = border == null ? base : base.copyWith(side: border);
      final elevation = options.elevation?.resolve(states) ?? 0;
      final text = theme.text.label.merge(options.textStyle?.resolve(states));
      Widget label = IconTheme.merge(
        data: IconThemeData(
          size: size,
          color: ink,
          fill: selected == null
              ? null
              : active
              ? 1
              : 0,
        ),
        child: content,
      );
      if (!iconOnly) {
        label = DefaultTextStyle(
          style: text.copyWith(color: ink),
          textAlign: TextAlign.center,
          child: label,
        );
      }
      if (options.pressedOpacity case final opacity?) {
        label = AnimatedOpacity(
          opacity: states.contains(WidgetState.pressed) ? opacity : 1,
          duration: duration,
          child: label,
        );
      } else if (iconOnly && press != null && options.overlayColor == null) {
        label = FadeTransition(
          opacity: Tween(
            begin: 1.0,
            end: FluxPressFeedback.iconOpacity,
          ).animate(press),
          child: label,
        );
      }
      if (slot != null) {
        slot.current.setInsets(insets.resolve(Directionality.of(context)));
      }
      Widget decorate(OutlinedBorder current, Widget? child) {
        Widget face = DecoratedBox(
          decoration: ButtonFaceDecoration(
            shape: current,
            color: fill,
            shadows: elevation <= 0
                ? null
                : [
                    FluxShadow.floating.decoration(
                      options.shadowColor?.resolve(states) ?? colors.shadow,
                      opacity: elevation,
                    ),
                  ],
          ),
          child: child,
        );
        if (clipBehavior != Clip.none) {
          face = ClipPath(
            clipper: ShapeBorderClipper(
              shape: current,
              textDirection: Directionality.of(context),
            ),
            clipBehavior: clipBehavior,
            child: face,
          );
        }
        if (press != null) {
          // 手势的按下通知可能晚于落指或拖离。透明度只跟随本次指针，
          // 保留悬停、焦点与按钮样式指定的两端颜色。
          final idle = states.contains(WidgetState.pressed)
              ? ({...states}..remove(WidgetState.pressed))
              : states;
          final rest = FluxStateLayer.resolve(context, idle, ink: ink);
          final overlay = options.overlayColor?.resolve(idle) ?? rest.fill;
          final down = {...states, WidgetState.pressed};
          final pressed =
              options.overlayColor?.resolve(down) ??
              FluxStateLayer.resolve(context, down, ink: ink).fill;
          final outline = current.copyWith(side: rest.side);
          return AnimatedBuilder(
            animation: press,
            builder: (_, child) => DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BarDecoration(
                shape: outline,
                color: Color.lerp(overlay, pressed, press.value),
              ),
              child: child,
            ),
            child: face,
          );
        }
        if (motion != null) {
          final idle = states.contains(WidgetState.pressed)
              ? ({...states}..remove(WidgetState.pressed))
              : states;
          final rest = FluxStateLayer.resolve(context, idle, ink: ink);
          return FluxPressFeedback(
            controller: motion,
            style: iconOnly ? FluxPressStyle.icon : FluxPressStyle.surface,
            shape: current.copyWith(side: rest.side),
            enabled: enabled,
            restColor: rest.fill,
            pressedColor: FluxPressFeedback.colorOf(context, ink: ink),
            child: face,
          );
        }
        return FluxStateLayer(
          shape: current,
          states: states,
          ink: ink,
          overlay: options.overlayColor?.resolve(states),
          child: face,
        );
      }

      final targetBox = ControlTarget(
        minimum: target,
        expandWidth: !iconOnly,
        child: TweenAnimationBuilder<OutlinedBorder>(
          key: ValueKey(reduced),
          duration: duration,
          curve: FluxMotion.controlCurve,
          tween: _OutlineTween(shape),
          builder: (context, current, child) {
            if (slot == null || reduced) return decorate(current, child);
            final direction = Directionality.of(context);
            return ListenableBuilder(
              listenable: slot.changes,
              builder: (_, content) =>
                  decorate(slot.outline(current, direction), content),
              child: child,
            );
          },
          child: ConstrainedBox(
            constraints: bounds,
            child: Padding(
              padding: insets,
              child: Align(
                widthFactor: 1,
                heightFactor: 1,
                alignment: options.alignment ?? Alignment.center,
                child: label,
              ),
            ),
          ),
        ),
      );
      if (!iconOnly || semanticLabel == null) return targetBox;
      // 名称由外层操作语义朗读。内部提示覆盖完整热区，避免重复读屏。
      return ExcludeSemantics(
        child: FluxTooltip(
          message: semanticLabel!,
          triggerMode: tooltipTriggerMode,
          child: targetBox,
        ),
      );
    }

    // 顶栏和自定义按钮已有独立的按压层，避免叠加反馈。
    final standard =
        press == null &&
        options.overlayColor == null &&
        options.pressedOpacity == null;
    return FluxActionSurface(
      statesController: slot?.current.states,
      onTap: onPressed,
      onLongPress: onLongPress,
      focusNode: focusNode,
      autofocus: autofocus,
      semanticLabel: semanticLabel,
      selected: selected,
      feedbackBuilder: standard ? null : buildFace,
      pressBuilder: standard
          ? (states, motion, child) => buildFace(states, child, motion)
          : null,
      child: child,
    );
  }
}

/// 在整个热区跟踪指针，点击和长按仍由原手势裁决。短点按即使在同一帧
/// 抬起，状态层也会从按下时的颜色开始淡出。
class _BarButtonPress extends StatefulWidget {
  const _BarButtonPress(this.button);
  final ButtonFrame button;

  @override
  State<_BarButtonPress> createState() => _BarButtonPressState();
}

class _BarButtonPressState extends State<_BarButtonPress>
    with SingleTickerProviderStateMixin {
  late final _press = ControlPress(
    this,
    spring: FluxMotion.fastEffects,
    instant: true,
  );

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final button = widget.button;
    _press.reduced = isReducedMotionEnabled(context);
    return _press.listen(
      context,
      enabled: button.onPressed != null || button.onLongPress != null,
      child: button._build(context, _press.motion),
    );
  }
}

class _OutlineTween extends Tween<OutlinedBorder> {
  _OutlineTween(OutlinedBorder shape) : super(end: shape);

  @override
  OutlinedBorder lerp(double t) => OutlinedBorder.lerp(begin, end, t)!;
}
