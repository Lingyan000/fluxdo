import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'flux_glyph.dart';
import 'flux_icon_button.dart';
import 'flux_menu.dart';
import 'flux_popup_menu.dart';
import 'flux_shapes.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';

/// 操作按调用方的优先级排列。菜单和工具栏始终读取同一项的状态和回调。
@immutable
class FluxToolbarAction {
  const FluxToolbarAction({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.selected,
    this.key,
  });
  final String label;
  final Widget icon;
  final VoidCallback? onPressed;
  final bool? selected;
  final Key? key;
}

/// 先保留省略按钮的热区，其余操作完整显示或移入菜单。
/// 所有项都能放下时，最后一格仍然显示实际操作。
class FluxOverflowActions extends StatelessWidget {
  const FluxOverflowActions({
    super.key,
    required this.actions,
    required this.moreLabel,
    this.moreIcon = const FluxGlyph(FluxGlyphKind.more),
  });
  final List<FluxToolbarAction> actions;
  final String moreLabel;
  final Widget moreIcon;

  @override
  Widget build(BuildContext context) {
    final extent = FluxTheme.of(context).density.minTarget;
    return LayoutBuilder(
      builder: (context, bounds) {
        final capacity = bounds.hasBoundedWidth
            ? (bounds.maxWidth / extent).floor()
            : actions.length;
        final visible = capacity >= actions.length
            ? actions.length
            : math.max(0, capacity - 1);
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final action in actions.take(visible))
              SizedBox.square(
                key: action.key,
                dimension: extent,
                child: FluxIconButton(
                  label: action.label,
                  selected: action.selected,
                  onPressed: action.onPressed,
                  icon: action.icon,
                  iconSize: 21,
                ),
              ),
            if (visible < actions.length)
              SizedBox(
                width: math.min(extent, bounds.maxWidth),
                height: extent,
                child: FluxMenuButton<FluxToolbarAction>(
                  tooltip: moreLabel,
                  requestFocus: true,
                  position: FluxMenuPosition.above,
                  offset: const Offset(0, -14),
                  icon: moreIcon,
                  iconSize: 22,
                  enabled: actions
                      .skip(visible)
                      .any((action) => action.onPressed != null),
                  itemBuilder: (_) {
                    final hidden = actions.skip(visible);
                    final hasChecks = hidden.any((a) => a.selected != null);
                    return [
                      for (final action in hidden) _entry(action, hasChecks),
                    ];
                  },
                  onSelected: (action) => action.onPressed?.call(),
                ),
              ),
          ],
        );
      },
    );
  }

  FluxMenuEntry<FluxToolbarAction> _entry(
    FluxToolbarAction action,
    bool hasChecks,
  ) {
    final content = Row(
      children: [
        if (hasChecks && action.selected == null) const SizedBox(width: 36),
        SizedBox.square(dimension: 20, child: action.icon),
        const SizedBox(width: 12),
        Flexible(child: Text(action.label)),
      ],
    );
    if (action.selected case final checked?) {
      return FluxCheckedMenuItem<FluxToolbarAction>(
        value: action,
        checked: checked,
        enabled: action.onPressed != null,
        child: content,
      );
    }
    return FluxMenuItem<FluxToolbarAction>(
      value: action,
      enabled: action.onPressed != null,
      child: content,
    );
  }
}

/// 单行的上下文工具栏。固定工具优先，剩余宽度由 [FluxOverflowActions] 分配。
/// 宿主负责放置和避开键盘、安全区。
class FluxFloatingToolbar extends StatelessWidget {
  const FluxFloatingToolbar({
    super.key,
    this.leading,
    required this.actions,
    required this.moreLabel,
    this.moreIcon = const FluxGlyph(FluxGlyphKind.more),
  });

  final Widget? leading;
  final List<FluxToolbarAction> actions;
  final String moreLabel;
  final Widget moreIcon;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final extent = theme.density.minTarget;
    final hasActions = actions.isNotEmpty;
    if (!hasActions && leading == null) return const SizedBox.shrink();
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: theme.shapes.borderRadius(FluxShapes.fullThreshold),
          border: Border.all(color: colors.border.withValues(alpha: .65)),
          boxShadow: theme.popupMenuTheme.panelElevation <= 0
              ? null
              : [
                  FluxShadow.regular.decoration(
                    theme.popupMenuTheme.shadowColor ?? colors.shadow,
                  ),
                ],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: LayoutBuilder(
            builder: (context, bounds) {
              final reserved = hasActions ? extent + 17 : 0.0;
              // 两个完整热区也放不下时，整条横向滚动，保留常驻工具与菜单入口。
              final scrollAll =
                  leading != null &&
                  hasActions &&
                  bounds.maxWidth < reserved + extent;
              final overflow = FluxOverflowActions(
                actions: actions,
                moreLabel: moreLabel,
                moreIcon: moreIcon,
              );
              final row = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (leading != null) ...[
                    if (scrollAll)
                      leading!
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: math.max(0, bounds.maxWidth - reserved),
                        ),
                        child: SingleChildScrollView(
                          primary: false,
                          scrollDirection: Axis.horizontal,
                          child: leading,
                        ),
                      ),
                    if (hasActions)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: ColoredBox(
                          color: colors.border,
                          child: const SizedBox(width: 1, height: 24),
                        ),
                      ),
                  ],
                  if (hasActions)
                    if (scrollAll)
                      SizedBox(width: extent, child: overflow)
                    else
                      Flexible(child: overflow),
                ],
              );
              return scrollAll
                  ? SingleChildScrollView(
                      primary: false,
                      scrollDirection: Axis.horizontal,
                      child: row,
                    )
                  : row;
            },
          ),
        ),
      ),
    );
  }
}
