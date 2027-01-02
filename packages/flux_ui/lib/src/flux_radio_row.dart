import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'flux_glyph.dart';
import 'flux_list_item.dart';
import 'flux_list_row.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 同一 [RadioGroup] 中的一行。标记、标题和说明共用一个焦点和单选语义。
class FluxRadioRow<T> extends StatefulWidget {
  const FluxRadioRow({
    super.key,
    required this.value,
    required this.title,
    this.subtitle,
    this.enabled = true,
    this.secondary,
    this.mergeSemantics = true,
    this.controlPosition,
    this.contentPadding,
    this.highlightSelection = false,
  }) : _choice = false;

  /// 列表单选。末端为勾选标记预留固定位置，选中时整行沿分组轮廓着色。
  /// [secondary] 是放在勾选标记之后的独立操作，不参与单选。
  const FluxRadioRow.choice({
    super.key,
    required this.value,
    required this.title,
    this.subtitle,
    this.enabled = true,
    this.secondary,
    this.mergeSemantics = true,
    this.contentPadding,
  }) : _choice = true,
       controlPosition = FluxControlPosition.trailing,
       highlightSelection = true;

  final bool _choice;
  final T value;
  final Widget title;
  final Widget? subtitle;
  final bool enabled;
  final Widget? secondary;

  /// 标题或说明含独立操作时，保留其单独的读屏节点。
  final bool mergeSemantics;
  final FluxControlPosition? controlPosition;
  final EdgeInsetsGeometry? contentPadding;
  final bool highlightSelection;

  @override
  State<FluxRadioRow<T>> createState() => _FluxRadioRowState<T>();
}

class _FluxRadioRowState<T> extends State<FluxRadioRow<T>> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final group = RadioGroup.maybeOf<T>(context);
    assert(group != null, '请将 FluxRadioRow 放在同类型的 RadioGroup 中。');
    final reduced = isReducedMotionEnabled(context);
    final first =
        (widget.controlPosition ??
            FluxListStyle.maybeOf(context)?.controlPosition) !=
        FluxControlPosition.trailing;
    final radio = TickerMode(
      enabled: !reduced,
      child: RawRadio<T>(
        value: widget.value,
        enabled: widget.enabled,
        groupRegistry: widget.enabled
            ? group
            : _ReadOnlyGroup<T>(group?.groupValue),
        focusNode: _focus,
        autofocus: false,
        toggleable: false,
        mouseCursor: WidgetStateMouseCursor.clickable,
        builder: (context, state) {
          final states = state.states;
          if (state.downPosition != null) states.add(WidgetState.pressed);
          final position = reduced
              ? AlwaysStoppedAnimation<double>(
                  states.contains(WidgetState.selected) ? 1 : 0,
                )
              : state.position;
          final selected = states.contains(WidgetState.selected);
          if (widget._choice) {
            return FluxListFeedback(
              states: states,
              selection: widget.enabled ? position : null,
              child: _choiceContent(
                context,
                position: position,
                selected: selected,
                enabled: widget.enabled,
                title: widget.title,
                subtitle: widget.subtitle,
                secondary: widget.secondary,
                contentPadding: widget.contentPadding,
              ),
            );
          }
          final mark = SizedBox.square(
            dimension: 40,
            child: Center(
              child: AnimatedBuilder(
                animation: position,
                builder: (context, _) =>
                    _indicator(FluxTheme.of(context).colors, position.value),
              ),
            ),
          );
          return FluxListFeedback(
            states: states,
            child: FluxListRow(
              excludeStateSemantics: true,
              enabled: widget.enabled,
              selected: widget.highlightSelection && selected,
              title: widget.title,
              subtitle: widget.subtitle,
              contentPadding: widget.contentPadding,
              leading: first ? mark : widget.secondary,
              trailing: first ? widget.secondary : mark,
            ),
          );
        },
      ),
    );
    return widget.mergeSemantics && widget.secondary == null
        ? MergeSemantics(child: radio)
        : radio;
  }

  Widget _indicator(FluxColors colors, double t) {
    final ink = widget.enabled
        ? Color.lerp(colors.secondary, colors.selected, t)!
        : colors.disabled;
    return Container(
      width: 18,
      height: 18,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: ink, width: 2),
      ),
      child: SizedBox.square(
        dimension: 9 * t,
        child: DecoratedBox(
          decoration: BoxDecoration(shape: BoxShape.circle, color: ink),
        ),
      ),
    );
  }
}

/// 选中后立即提交的选项，重复点当前值也会调用 [onTap]，可用于关闭面板。
/// 页面内需要方向键在同组选项间移动时，使用 [FluxRadioRow.choice]。
class FluxChoiceRow extends StatelessWidget {
  const FluxChoiceRow({
    super.key,
    required this.selected,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.enabled = true,
    this.secondary,
    this.mergeSemantics = true,
    this.contentPadding,
  });

  final bool selected;
  final Widget title;
  final VoidCallback? onTap;
  final Widget? subtitle;
  final bool enabled;
  final Widget? secondary;
  final bool mergeSemantics;
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context) {
    final interactive = enabled && onTap != null;
    final position = selected
        ? kAlwaysCompleteAnimation
        : kAlwaysDismissedAnimation;
    final action = FluxActionSurface(
      onTap: interactive ? onTap : null,
      checked: selected,
      inMutuallyExclusiveGroup: true,
      pressBuilder: (states, press, child) => FluxListFeedback(
        press: press,
        states: selected ? {...states, WidgetState.selected} : states,
        selection: interactive ? position : null,
        child: child,
      ),
      child: _choiceContent(
        context,
        position: position,
        selected: selected,
        enabled: interactive,
        title: title,
        subtitle: subtitle,
        secondary: secondary,
        contentPadding: contentPadding,
      ),
    );
    return mergeSemantics && secondary == null
        ? MergeSemantics(child: action)
        : action;
  }
}

Widget _choiceContent(
  BuildContext context, {
  required Animation<double> position,
  required bool selected,
  required bool enabled,
  required Widget title,
  required Widget? subtitle,
  required Widget? secondary,
  required EdgeInsetsGeometry? contentPadding,
}) {
  final colors = FluxTheme.of(context).colors;
  final ink = enabled ? colors.selected : colors.disabled;
  // 在所有行中预留同宽的末端槽，勾的出现和消失不会挤动文字或辅助操作。
  final mark = SizedBox.square(
    dimension: 24,
    child: ExcludeSemantics(
      child: AnimatedBuilder(
        animation: position,
        builder: (context, _) {
          final t = position.value;
          if (t <= 0) return const SizedBox.shrink();
          return Transform.scale(
            scale: .75 + .25 * t,
            child: FluxGlyph(
              FluxGlyphKind.check,
              size: 24,
              color: ink.withValues(alpha: ink.a * t),
            ),
          );
        },
      ),
    ),
  );
  return FluxListRow(
    excludeStateSemantics: true,
    enabled: enabled,
    selected: selected,
    title: title,
    subtitle: subtitle != null && enabled
        ? DefaultTextStyle.merge(
            style: TextStyle(color: colors.secondary),
            child: subtitle,
          )
        : subtitle,
    contentPadding:
        contentPadding ??
        EdgeInsetsDirectional.only(start: 18, end: secondary == null ? 18 : 8),
    gap: secondary == null ? FluxSpacing.medium : FluxSpacing.small,
    trailing: secondary == null
        ? mark
        : Row(
            mainAxisSize: MainAxisSize.min,
            spacing: FluxSpacing.small,
            children: [mark, secondary],
          ),
  );
}

/// 已选项被禁用时，保留读屏状态，但不占用整组唯一的 Tab 入口。
class _ReadOnlyGroup<T> implements RadioGroupRegistry<T> {
  const _ReadOnlyGroup(this.groupValue);

  @override
  final T? groupValue;

  @override
  void registerClient(RadioClient<T> radio) {}

  @override
  void unregisterClient(RadioClient<T> radio) {}

  @override
  ValueChanged<T?> get onChanged => (_) {};
}
