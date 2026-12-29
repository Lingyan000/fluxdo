import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_input_decoration.dart';
import 'flux_slider.dart';
import 'flux_text_field.dart';
import 'flux_theme.dart';

/// 受控 HSV 选择器。灰色和黑色仍保留用户的色相，便于随后恢复饱和度。
class FluxColorPicker extends StatefulWidget {
  const FluxColorPicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.preview,
    this.hueLabel = 'H',
    this.saturationLabel = 'S',
    this.brightnessLabel = 'B',
  });

  final HSVColor value;
  final ValueChanged<HSVColor> onChanged;
  final Widget? preview;
  final String hueLabel, saturationLabel, brightnessLabel;

  @override
  State<FluxColorPicker> createState() => _FluxColorPickerState();
}

class _FluxColorPickerState extends State<FluxColorPicker> {
  static final _spectrum = [
    for (var i = 0; i <= 6; i++) HSVColor.fromAHSV(1, i * 60, 1, 1).toColor(),
  ];
  static final _formatters = <TextInputFormatter>[
    FilteringTextInputFormatter.allow(RegExp('[0-9a-fA-F]')),
    LengthLimitingTextInputFormatter(6),
  ];

  String get _hex => widget.value
      .toColor()
      .toARGB32()
      .toRadixString(16)
      .padLeft(8, '0')
      .substring(2)
      .toUpperCase();
  late final _text = TextEditingController(text: _hex);
  late final _focus = FocusNode()..addListener(_syncOnBlur);

  void _syncOnBlur() {
    if (!_focus.hasFocus) _text.text = _hex;
  }

  void _read(String hex) {
    if (hex.length != 6) return;
    final rgb = int.tryParse(hex, radix: 16);
    if (rgb == null) return;
    final next = HSVColor.fromColor(
      Color(0xff000000 | rgb),
    ).withAlpha(widget.value.alpha);
    widget.onChanged(
      next.saturation == 0 ? next.withHue(widget.value.hue) : next,
    );
  }

  @override
  void didUpdateWidget(FluxColorPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value && _text.text.toUpperCase() != _hex) {
      _text.value = TextEditingValue(
        text: _hex,
        selection: const TextSelection.collapsed(offset: 6),
      );
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final hsv = widget.value;
    final solid = hsv.withAlpha(1);
    final hue = solid.withSaturation(1).withValue(1);
    final summary =
        'H ${hsv.hue.round()}°  S ${(hsv.saturation * 100).round()}%  B ${(hsv.value * 100).round()}%';

    Widget track(double height, List<Color> colors, FluxSlider slider) => Stack(
      alignment: Alignment.center,
      children: [
        SizedBox(
          height: height,
          width: double.infinity,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              gradient: LinearGradient(
                begin: AlignmentDirectional.centerStart,
                end: AlignmentDirectional.centerEnd,
                colors: colors,
              ),
              shape: RoundedSuperellipseBorder(
                borderRadius: theme.shapes.borderRadius(height / 2),
              ),
            ),
          ),
        ),
        slider,
      ],
    );

    Widget component(
      String short,
      String name,
      double value,
      Color thumb,
      List<Color> colors,
      ValueChanged<double> set,
    ) => Row(
      children: [
        SizedBox(
          width: 20,
          child: Text(
            short,
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w500,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: track(
            28,
            colors,
            FluxSlider(
              value: value,
              onChanged: set,
              semanticLabel: name,
              horizontalPadding: 14,
              swatch: thumb,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          '${(value * 100).round()}%',
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w500,
            color: theme.colorScheme.primary,
          ),
        ),
      ],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            widget.preview ??
                Container(
                  width: 60,
                  height: 60,
                  decoration: ShapeDecoration(
                    color: hsv.toColor(),
                    shape: RoundedSuperellipseBorder(
                      side: BorderSide(color: theme.colorScheme.outlineVariant),
                      borderRadius: theme.shapes.borderRadius(16),
                    ),
                  ),
                ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '#',
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: FluxTextField(
                          controller: _text,
                          focusNode: _focus,
                          autocorrect: false,
                          enableSuggestions: false,
                          inputFormatters: _formatters,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                            fontFamily: 'monospace',
                          ),
                          decoration: const FluxInputDecoration(
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                          ).withoutBorder(),
                          onChanged: _read,
                          onSubmitted: (_) => _syncOnBlur(),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    summary,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        track(
          36,
          _spectrum,
          FluxSlider(
            value: hsv.hue,
            max: 360,
            horizontalPadding: 18,
            swatch: hue.toColor(),
            semanticLabel: widget.hueLabel,
            formatValue: (v) => '${v.round()}°',
            onChanged: (v) => widget.onChanged(hsv.withHue(v)),
          ),
        ),
        component(
          'S',
          widget.saturationLabel,
          hsv.saturation,
          solid.withValue(1).toColor(),
          [
            solid.withSaturation(0).toColor(),
            solid.withSaturation(1).toColor(),
          ],
          (v) => widget.onChanged(hsv.withSaturation(v)),
        ),
        component('B', widget.brightnessLabel, hsv.value, solid.toColor(), [
          solid.withValue(0).toColor(),
          solid.withValue(1).toColor(),
        ], (v) => widget.onChanged(hsv.withValue(v))),
      ],
    );
  }
}
