import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_button.dart';
import 'flux_button_style.dart';
import 'flux_glyph.dart';
import 'flux_menu.dart';
import 'flux_motion.dart';
import 'flux_popup_menu.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 主操作和它的附加菜单。主按钮与箭头独立激活，不共享选中状态。
class FluxSplitButton<T> extends StatefulWidget {
  const FluxSplitButton({
    super.key,
    required this.child,
    required this.onPressed,
    required this.menuLabel,
    required this.itemBuilder,
    required this.onSelected,
    this.icon,
    this.arrow = const FluxGlyph(FluxGlyphKind.chevronDown),
  });

  final Widget child;
  final Widget? icon;
  final VoidCallback? onPressed;
  final String menuLabel;
  final Widget arrow;
  final FluxMenuBuilder<T> itemBuilder;
  final ValueChanged<T>? onSelected;

  @override
  State<FluxSplitButton<T>> createState() => _FluxSplitButtonState<T>();
}

class _FluxSplitButtonState<T> extends State<FluxSplitButton<T>> {
  bool _open = false;

  void _setOpen(bool value) {
    if (_open != value) setState(() => _open = value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final compact = theme.density == FluxDensity.compact;
    final height = math.max(
      compact ? 36.0 : 40.0,
      MediaQuery.textScalerOf(context).scale(theme.text.label.fontSize ?? 14) *
              1.5 +
          12,
    );
    final size = math.max(height, theme.density.minTarget);
    final reduce = isReducedMotionEnabled(context);
    final outer = theme.shapes.radius(height / 2);
    final direction = Directionality.of(context);
    WidgetStateProperty<OutlinedBorder> shape(bool trailing) =>
        WidgetStateProperty.resolveWith((states) {
          final corner = trailing && _open
              ? outer
              : theme.shapes.radius(
                  states.contains(WidgetState.pressed) ? 4 : 8,
                );
          return RoundedSuperellipseBorder(
            borderRadius: BorderRadiusDirectional.horizontal(
              start: trailing ? corner : outer,
              end: trailing ? outer : corner,
            ).resolve(direction),
          );
        });

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: FluxButton(
            onPressed: widget.onPressed,
            icon: widget.icon,
            style: FluxButtonStyle.fixed(
              minimumSize: Size(0, height),
              padding: const EdgeInsetsDirectional.only(
                start: 18,
                end: 16,
                top: 6,
                bottom: 6,
              ),
            ).copyWith(shape: shape(false)),
            child: widget.child,
          ),
        ),
        const SizedBox(width: 2),
        FluxMenuButton<T>(
          tooltip: widget.menuLabel,
          requestFocus: true,
          iconColor: colors.onAccent,
          enabled: widget.onSelected != null,
          itemBuilder: widget.itemBuilder,
          position: FluxMenuPosition.under,
          offset: const Offset(0, 4),
          onOpened: () => _setOpen(true),
          onCanceled: () => _setOpen(false),
          onSelected: (value) {
            _setOpen(false);
            widget.onSelected?.call(value);
          },
          padding: EdgeInsets.zero,
          iconSize: 22,
          style: FluxButtonStyle.fixed(
            backgroundColor: colors.accent,
            foregroundColor: colors.onAccent,
            disabledBackgroundColor: colors.foreground.withValues(alpha: .12),
            disabledForegroundColor: colors.disabled,
            fixedSize: Size(size, height),
            minimumSize: Size.zero,
          ).copyWith(shape: shape(true)),
          icon: AnimatedRotation(
            turns: _open ? .5 : 0,
            duration: reduce ? Duration.zero : FluxMotion.controlDuration,
            curve: FluxMotion.controlCurve,
            child: widget.arrow,
          ),
        ),
      ],
    );
  }
}
