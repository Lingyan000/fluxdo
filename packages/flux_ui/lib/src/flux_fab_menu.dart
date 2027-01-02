import 'dart:math' as math;
import 'dart:ui' show SemanticsRole;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'adaptive_surface_colors.dart';
import 'fab_press.dart';
import 'flux_edge_border.dart';
import 'flux_floating_button.dart';
import 'flux_menu.dart';
import 'flux_popup_menu.dart';
import 'flux_pressable.dart';
import 'flux_shapes.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';
import 'flux_tooltip.dart';
import 'motion.dart';

enum FluxIconAlignment { start, end }

class FluxFabMenuItem {
  const FluxFabMenuItem({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final Widget icon;
  final Widget label;
  final VoidCallback onPressed;
}

bool _animateMenu(BuildContext context) => !isReducedMotionEnabled(context);

/// 标准尺寸的菜单开关。可与 [FluxFabMenuItems] 分别放在锚点与浮层内。
class FluxFabMenuButton extends StatefulWidget {
  const FluxFabMenuButton({
    super.key,
    required this.expanded,
    required this.icon,
    required this.onPressed,
    required this.closeIcon,
    this.tooltip,
    this.focusNode,
  });

  final bool expanded;
  final Widget icon;
  final Widget closeIcon;
  final VoidCallback onPressed;
  final String? tooltip;
  final FocusNode? focusNode;

  @override
  State<FluxFabMenuButton> createState() => _FabMenuButtonState();
}

class _FabMenuButtonState extends State<FluxFabMenuButton>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController.unbounded(
    vsync: this,
    value: widget.expanded ? 1 : 0,
  );

  @override
  void didUpdateWidget(FluxFabMenuButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded != widget.expanded) {
      final target = widget.expanded ? 1.0 : 0.0;
      if (_animateMenu(context)) {
        FluxMenuPanel.revealSpring.animateTo(_progress, target);
      } else {
        _progress.value = target;
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_animateMenu(context)) _progress.value = widget.expanded ? 1 : 0;
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final fab = theme.floatingActionButtonTheme;
    final closedIcon = fab.foregroundColor ?? theme.colors.onAccent;
    final openIcon = theme.colors.foreground;
    final invertIcon =
        AdaptiveSurfaceColors.brightnessOf(closedIcon) !=
        AdaptiveSurfaceColors.brightnessOf(openIcon);
    final initialShape =
        fab.shape ??
        RoundedSuperellipseBorder(borderRadius: theme.shapes.borderRadius(16));
    final finalShape = FluxEdgeBorder.resolve(
      context,
      borderRadius: theme.shapes.borderRadius(FluxShapes.fullThreshold),
      surface: theme.colors.panelHigh,
    );
    final button = AnimatedBuilder(
      animation: _progress,
      builder: (context, _) {
        final progress = _progress.value;
        final tint = progress.clamp(0.0, 1.0);
        // 让关闭按钮退回中性色，轮廓和高光与图标共用展开进度。
        final background = Color.lerp(
          fab.backgroundColor ?? theme.colors.accent,
          theme.colors.panelHigh,
          tint,
        )!;
        // 深浅互换时直接选对比度高的一端，避免前景与底色在中途融为一色。
        final Color foreground;
        if (invertIcon && tint > 0 && tint < 1) {
          final closed = AdaptiveSurfaceColors.contrast(closedIcon, background);
          final open = AdaptiveSurfaceColors.contrast(openIcon, background);
          foreground = closed >= open ? closedIcon : openIcon;
        } else {
          foreground = Color.lerp(closedIcon, openIcon, tint)!;
        }
        final elevation = fab.elevation ?? 6.0;
        final shape = tint == 0
            ? initialShape
            : ShapeBorder.lerp(initialShape, finalShape, tint)!;
        return FluxSurface(
          shape: shape,
          color: background,
          elevation: elevation,
          clipBehavior: Clip.antiAlias,
          child: FluxPressable(
            quiet: _animateMenu(context),
            shape: shape,
            focusNode: widget.focusNode,
            onTap: widget.onPressed,
            child: SizedBox.square(
              dimension: 56,
              child: Center(
                child: Transform.rotate(
                  angle: progress * math.pi / 4,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      if (tint < 1)
                        Opacity(
                          opacity: math.min(1.0, (1 - tint) * 2),
                          child: IconTheme.merge(
                            data: IconThemeData(size: 24, color: foreground),
                            child: widget.icon,
                          ),
                        ),
                      if (tint > 0)
                        Opacity(
                          opacity: math.min(1.0, tint * 2),
                          child: Transform.rotate(
                            angle: -math.pi / 4,
                            child: IconTheme.merge(
                              data: IconThemeData(size: 20, color: foreground),
                              child: widget.closeIcon,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    final trigger = FabPress(child: button);
    return Semantics(
      button: true,
      expanded: widget.expanded,
      child: widget.tooltip == null
          ? trigger
          : FluxTooltip(message: widget.tooltip!, child: trigger),
    );
  }
}

/// 内容一次排版，整块面板从按钮所在的右下角向上揭开。
class FluxFabMenuItems extends StatefulWidget {
  const FluxFabMenuItems({
    super.key,
    required this.expanded,
    required this.items,
    this.onDismissed,
    this.iconAlignment = FluxIconAlignment.start,
    this.minWidth = FluxMenuStyle.minWidth,
  });

  final bool expanded;
  final List<FluxFabMenuItem> items;
  final VoidCallback? onDismissed;
  final FluxIconAlignment iconAlignment;
  final double minWidth;

  @override
  State<FluxFabMenuItems> createState() => _FabMenuItemsState();
}

class _FabMenuItemsState extends State<FluxFabMenuItems>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(
    vsync: this,
    duration: FluxMenuPanel.openDuration,
    reverseDuration: FluxMenuPanel.selectionCloseDuration,
  );
  bool? _reduceMotion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = isReducedMotionEnabled(context);
    if (_reduceMotion == reduce) return;
    _reduceMotion = reduce;
    _sync();
  }

  @override
  void didUpdateWidget(FluxFabMenuItems oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded != oldWidget.expanded) _sync();
  }

  void _sync() {
    if (_reduceMotion!) {
      _progress.value = widget.expanded ? 1 : 0;
    } else if (widget.expanded) {
      _progress.forward();
    } else {
      _progress.reverse().then<void>((_) => _dismiss());
      return;
    }
    if (!widget.expanded) _dismiss();
  }

  void _dismiss() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.expanded && _progress.isDismissed) {
        widget.onDismissed?.call();
      }
    });
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeFocus(
      excluding: !widget.expanded,
      child: ExcludeSemantics(
        excluding: !widget.expanded,
        child: AbsorbPointer(
          absorbing: !widget.expanded,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: widget.minWidth,
              maxWidth: FluxMenuStyle.maxWidth,
            ),
            child: IntrinsicWidth(
              child: FluxMenuPanel.fromCorner(
                origin: Alignment.bottomRight,
                animation: _progress,
                overList: true,
                child: SingleChildScrollView(
                  reverse: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: FluxMenuStyle.rowInset,
                    vertical: FluxMenuStyle.verticalInset,
                  ),
                  child: Semantics(
                    container: true,
                    explicitChildNodes: true,
                    role: SemanticsRole.menu,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final item in widget.items)
                          _FabMenuEntry(item, widget.iconAlignment),
                      ],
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

/// 沿用公共菜单的间距、按压和键盘交互，关闭由悬浮按钮所在的浮层负责。
class _FabMenuEntry extends FluxMenuItem<void> {
  _FabMenuEntry(FluxFabMenuItem item, FluxIconAlignment alignment)
    : super(
        onTap: item.onPressed,
        child: Row(
          spacing: 12,
          children: [
            if (alignment == FluxIconAlignment.start) item.icon,
            Expanded(child: item.label),
            if (alignment == FluxIconAlignment.end) item.icon,
          ],
        ),
      );

  @override
  void activate(BuildContext context) => onTap!();
}

class FluxFabMenu extends StatefulWidget {
  const FluxFabMenu({
    super.key,
    required this.icon,
    required this.items,
    required this.closeIcon,
    this.onPressed,
  });

  final Widget icon;
  final List<FluxFabMenuItem> items;
  final Widget closeIcon;
  final VoidCallback? onPressed;

  @override
  State<FluxFabMenu> createState() => FluxFabMenuState();
}

class FluxFabMenuState extends State<FluxFabMenu> {
  bool _open = false;
  bool _showItems = false;

  bool get isOpen => _open;

  void toggle() {
    setState(() {
      _open = !_open;
      if (_open) _showItems = true;
    });
    if (_open) {
      HapticFeedback.mediumImpact();
    } else {
      HapticFeedback.lightImpact();
    }
  }

  void close() {
    if (_open) toggle();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) {
      return FluxFloatingButton(
        onPressed: widget.onPressed,
        child: widget.icon,
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      spacing: 8,
      children: [
        if (_showItems)
          FluxFabMenuItems(
            expanded: _open,
            onDismissed: () => setState(() => _showItems = false),
            items: [
              for (final item in widget.items)
                FluxFabMenuItem(
                  icon: item.icon,
                  label: item.label,
                  onPressed: () {
                    close();
                    item.onPressed();
                  },
                ),
            ],
          ),
        FluxFabMenuButton(
          expanded: _open,
          icon: widget.icon,
          closeIcon: widget.closeIcon,
          onPressed: toggle,
        ),
      ],
    );
  }
}
