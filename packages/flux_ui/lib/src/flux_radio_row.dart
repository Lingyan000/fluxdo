import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'flux_list_row.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 同一 [RadioGroup] 中的一行。前置圆环、标题和说明共用一个焦点和单选语义。
class FluxRadioRow<T> extends StatefulWidget {
  const FluxRadioRow({
    super.key,
    required this.value,
    required this.title,
    this.subtitle,
    this.enabled = true,
  });

  final T value;
  final Widget title;
  final Widget? subtitle;
  final bool enabled;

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
    return MergeSemantics(
      child: TickerMode(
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
            return FluxStateLayer(
              states: states,
              child: FluxListRow(
                enabled: widget.enabled,
                title: widget.title,
                subtitle: widget.subtitle,
                leading: SizedBox.square(
                  dimension: 40,
                  child: Center(
                    child: AnimatedBuilder(
                      animation: position,
                      builder: (context, _) => _indicator(
                        FluxTheme.of(context).colors,
                        position.value,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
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
