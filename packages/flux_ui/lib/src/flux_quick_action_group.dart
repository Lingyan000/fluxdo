import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'action_group_outline.dart';
import 'control_press.dart';
import 'flux_list_group.dart';
import 'flux_list_item.dart';
import 'flux_menu.dart';
import 'flux_pressable.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 操作面板中的独立命令。图标从 [IconTheme] 继承大小和颜色。
@immutable
class FluxQuickAction {
  const FluxQuickAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.foregroundColor,
  });

  final Widget icon;
  final String label;
  final VoidCallback? onPressed;
  final Color? foregroundColor;
}

/// 和下方分组列表对齐的快捷操作。各格独立响应，无常驻选中态。
class FluxQuickActionGroup extends StatelessWidget {
  const FluxQuickActionGroup({super.key, required this.actions});

  final List<FluxQuickAction> actions;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();
    final theme = FluxTheme.of(context);
    final style = FluxMenuStyle.subtitle(theme, theme.colorScheme.onSurface);
    final fontSize = MediaQuery.textScalerOf(context).scale(style.fontSize!);
    const gap = FluxListGroup.defaultGap;
    return LayoutBuilder(
      builder: (context, constraints) {
        // 给四字标签和图标保留空间。四项放不下时分成两行，避免留下孤立的一格。
        final minWidth = math.max(72.0, fontSize * 4 + 16);
        final fit = ((constraints.maxWidth + gap) / (minWidth + gap))
            .floor()
            .clamp(1, 4);
        final rows = (actions.length / fit).ceil();
        final columns = (actions.length / rows).ceil();
        return Column(
          mainAxisSize: MainAxisSize.min,
          spacing: gap,
          children: [
            for (var start = 0; start < actions.length; start += columns)
              _QuickActionRow(
                key: ValueKey((start, columns, actions.length)),
                actions: actions.sublist(
                  start,
                  math.min(start + columns, actions.length),
                ),
                style: style,
                first: start == 0,
                last: start + columns >= actions.length,
              ),
          ],
        );
      },
    );
  }
}

class _QuickActionRow extends StatefulWidget {
  const _QuickActionRow({
    required super.key,
    required this.actions,
    required this.style,
    required this.first,
    required this.last,
  });

  final List<FluxQuickAction> actions;
  final TextStyle style;
  final bool first;
  final bool last;

  @override
  State<_QuickActionRow> createState() => _QuickActionRowState();
}

class _QuickActionRowState extends State<_QuickActionRow>
    with TickerProviderStateMixin {
  // 每行独立处理。快捷操作在滚动面板内，落指即反馈，点击仍由按钮仲裁。
  late final _presses = List.generate(
    widget.actions.length,
    (_) => ControlPress(this),
  );

  @override
  void didUpdateWidget(_QuickActionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    for (var i = 0; i < _presses.length; i++) {
      if (widget.actions[i].label != oldWidget.actions[i].label) {
        _presses[i].reset();
      }
    }
  }

  @override
  void dispose() {
    for (final press in _presses) {
      press.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final reduced =
        isReducedMotionEnabled(context) ||
        !TickerMode.valuesOf(context).enabled;
    for (final press in _presses) {
      press.reduced = reduced;
    }
    // 长译文允许自然换行，同一行的点击区域和分缝始终等高。
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: FluxListGroup.defaultGap,
        children: [
          for (var i = 0; i < _presses.length; i++)
            Expanded(
              key: ValueKey((i, widget.actions[i].label)),
              child: _cell(theme, i),
            ),
        ],
      ),
    );
  }

  // 快捷组自定行程，首尾向内 6dp，中间每侧 4dp，内角随按压增加 10dp。
  // 共用边取两格位移之差，同时按下或快速换手也不改变分缝宽度。
  double _travel(int i) =>
      _presses[i].motion.value * (i == 0 || i == _presses.length - 1 ? 6 : 4);

  OutlinedBorder _outline(FluxThemeData theme, int i, TextDirection direction) {
    final head = i == 0;
    final tail = i == _presses.length - 1;
    final outer = theme.shapes.radius(FluxListItemShapes.defaultOuterRadius);
    final inner = theme.shapes.radius(
      FluxListItemShapes.defaultInnerRadius + 10 * _presses[i].motion.value,
    );
    final base = RoundedSuperellipseBorder(
      borderRadius: BorderRadiusDirectional.only(
        topStart: widget.first && head ? outer : inner,
        topEnd: widget.first && tail ? outer : inner,
        bottomStart: widget.last && head ? outer : inner,
        bottomEnd: widget.last && tail ? outer : inner,
      ),
    );
    final start = head ? 0.0 : _travel(i) - _travel(i - 1);
    final end = tail ? 0.0 : _travel(i) - _travel(i + 1);
    if (start == 0 && end == 0) return base;
    final rtl = direction == TextDirection.rtl;
    return ActionGroupOutline(
      base,
      (r) => Rect.fromLTRB(
        r.left - (rtl ? end : start),
        r.top,
        r.right + (rtl ? start : end),
        r.bottom,
      ),
    );
  }

  Widget _cell(FluxThemeData theme, int i) {
    final action = widget.actions[i];
    final inline = _presses.length <= 2;
    final ink = action.onPressed == null
        ? theme.colors.disabled
        : action.foregroundColor ?? theme.colorScheme.onSurface;
    final icon = IconTheme.merge(
      data: IconThemeData(size: inline ? 21 : 24, color: ink),
      child: action.icon,
    );
    final label = Text(
      action.label,
      style: widget.style.copyWith(color: ink, fontSize: inline ? 14 : null),
      textAlign: TextAlign.center,
    );
    return _presses[i].listen(
      context,
      enabled: action.onPressed != null && _presses.length > 1,
      child: AnimatedBuilder(
        animation: Listenable.merge([
          if (i > 0) _presses[i - 1].motion,
          _presses[i].motion,
          if (i + 1 < _presses.length) _presses[i + 1].motion,
        ]),
        builder: (context, child) {
          final shape = _outline(theme, i, Directionality.of(context));
          return FluxPressable(
            onTap: action.onPressed,
            shape: shape,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: theme.colorScheme.surfaceContainer,
                shape: shape,
              ),
              child: child,
            ),
          );
        },
        child: Container(
          constraints: BoxConstraints(minHeight: inline ? 54 : 74),
          padding: const EdgeInsets.all(6),
          alignment: Alignment.center,
          child: inline
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 9,
                  children: [
                    icon,
                    Flexible(child: label),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [icon, label],
                ),
        ),
      ),
    );
  }
}
