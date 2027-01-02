import 'package:flutter/widgets.dart';

import 'flux_list_row.dart';
import 'flux_slider.dart';
import 'flux_theme.dart';

/// 标题、当前值和滑杆共用同一个值来源。说明可独立阅读，滑杆只宣读一次名称和数值。
class FluxSliderRow extends StatelessWidget {
  const FluxSliderRow({
    super.key,
    required this.title,
    required this.value,
    required this.formatValue,
    required this.onChanged,
    this.subtitle,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.onChangeEnd,
    this.focusNode,
  });

  final String title;
  final double value;
  final String Function(double) formatValue;
  final ValueChanged<double>? onChanged;
  final Widget? subtitle;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double>? onChangeEnd;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final enabled = onChanged != null && min < max;
    final text = theme.text;
    final colors = theme.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: FluxSpacing.medium,
        vertical: FluxSpacing.small,
      ),
      child: FluxRowContent(
        title: ExcludeSemantics(
          child: Text(
            title,
            style: enabled
                ? text.rowTitle
                : text.rowTitle.copyWith(color: colors.disabled),
          ),
        ),
        value: ExcludeSemantics(
          child: Text(
            formatValue(value),
            style: text.label.copyWith(
              color: enabled ? colors.selectedForeground : colors.disabled,
            ),
          ),
        ),
        subtitle: subtitle,
        control: SizedBox(
          height: FluxDensity.touch.minTarget,
          child: FluxSlider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            semanticLabel: title,
            formatValue: formatValue,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
            focusNode: focusNode,
          ),
        ),
      ),
    );
  }
}
