import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import '../../../utils/dialog_utils.dart';
import 'layers.dart';

Future<Color?> chooseMarkColor(BuildContext context, Color initial) {
  var color = HSVColor.fromColor(initial);
  return showAppDialog<Color>(
    context: context,
    builder: (dialog) {
      final s = dialog.l10n;
      return FluxAlertDialog(
        title: Text(s.imageEditor_color),
        scrollable: true,
        content: SizedBox(
          width: 344,
          child: StatefulBuilder(
            builder: (_, update) => FluxColorPicker(
              value: color,
              onChanged: (value) => update(() => color = value),
              hueLabel: s.imageEditor_hue,
              saturationLabel: s.imageEditor_saturation,
              brightnessLabel: s.imageEditor_luminance,
            ),
          ),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(dialog),
            child: Text(s.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(dialog, color.toColor()),
            child: Text(s.common_confirm),
          ),
        ],
      );
    },
  );
}

class MarkSwatch extends StatelessWidget {
  const MarkSwatch({super.key, required this.color, required this.onTap});
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FluxIconButton(
    label: context.l10n.imageEditor_color,
    icon: Container(
      width: 24,
      height: 24,
      decoration: ShapeDecoration(
        shape: FluxTheme.of(context).shapes.circle(
          side: BorderSide(color: FluxTheme.of(context).colorScheme.outline),
        ),
        color: color,
      ),
    ),
    onPressed: onTap,
  );
}

Future<PhotoLabel?> editPhotoLabel(
  BuildContext context,
  Size photoSize, [
  PhotoLabel? label,
]) => showAppDialog<PhotoLabel>(
  context: context,
  builder: (context) => _LabelEditor(size: photoSize, label: label),
);

class _LabelEditor extends StatefulWidget {
  const _LabelEditor({required this.size, this.label});
  final Size size;
  final PhotoLabel? label;

  @override
  State<_LabelEditor> createState() => _LabelEditorState();
}

class _LabelEditorState extends State<_LabelEditor> {
  late final _controller = TextEditingController(text: widget.label?.text);
  late var _align = widget.label?.align ?? TextAlign.center;
  late var _fill = widget.label?.fill ?? LabelFill.dark;
  late var _color = widget.label?.color ?? FluxSwatches.white;
  late final _unit = widget.label?.fontSizeBasis ?? widget.size.shortestSide;
  late final _initial = ((widget.label?.fontSize ?? _unit * .07) / _unit).clamp(
    .01,
    .25,
  );
  late var _size = _initial;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _chooseColor() async {
    final value = await chooseMarkColor(context, _color);
    if (value != null && mounted) setState(() => _color = value);
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    final font = FluxTheme.of(context).text.body;
    Navigator.pop(
      context,
      PhotoLabel(
        text: text,
        color: _color,
        fontSizeBasis: _unit,
        fontSize: _size == _initial && widget.label != null
            ? widget.label!.fontSize
            : _unit * _size,
        maxWidth: widget.label?.maxWidth ?? widget.size.width * .85,
        align: _align,
        fill: _fill,
        direction: Directionality.of(context),
        fontFamily: font.fontFamily,
        fontFamilyFallback: font.fontFamilyFallback,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final colors = FluxTheme.of(context).colorScheme;
    final foreground = _fill != LabelFill.ink
        ? _color
        : _color.computeLuminance() > .4
        ? FluxSwatches.black
        : FluxSwatches.white;
    final background = switch (_fill) {
      LabelFill.dark => FluxSwatches.black87,
      LabelFill.light => FluxSwatches.white,
      LabelFill.ink => _color,
      LabelFill.none =>
        _color.computeLuminance() > .4
            ? colors.inverseSurface
            : colors.surfaceContainerHigh,
    };
    return FluxAlertDialog(
      title: Text(s.imageEditor_text),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FluxTextField(
              controller: _controller,
              autofocus: true,
              minLines: 1,
              maxLines: 5,
              textAlign: _align,
              keyboardType: TextInputType.multiline,
              style: TextStyle(
                color: foreground,
                fontSize: 15 + _size * 100,
                fontWeight: FontWeight.w600,
              ),
              decoration: FluxInputDecoration(
                hintText: s.imageEditor_inputText,
                hintStyle: TextStyle(color: foreground.withValues(alpha: .6)),
                filled: true,
                fillColor: background,
              ),
            ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                MarkSwatch(color: _color, onTap: _chooseColor),
                FluxIconButton(
                  label: s.imageEditor_textAlign,
                  icon: AppIcon(switch (_align) {
                    TextAlign.left => AppIcons.alignLeft,
                    TextAlign.right => AppIcons.alignRight,
                    _ => AppIcons.alignCenter,
                  }),
                  onPressed: () => setState(
                    () => _align = switch (_align) {
                      TextAlign.center => TextAlign.right,
                      TextAlign.right => TextAlign.left,
                      _ => TextAlign.center,
                    },
                  ),
                ),
                FluxIconButton(
                  label: s.imageEditor_bgMode,
                  icon: AppIcon(AppIcons.palette),
                  selected: _fill != LabelFill.none,
                  onPressed: () => setState(
                    () => _fill = LabelFill
                        .values[(_fill.index + 1) % LabelFill.values.length],
                  ),
                ),
              ],
            ),
            FluxSlider(
              semanticLabel: s.imageEditor_fontSize,
              value: _size,
              min: .01,
              max: .25,
              divisions: 48,
              onChanged: (v) => setState(() => _size = v),
            ),
          ],
        ),
      ),
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => Navigator.pop(context),
          child: Text(s.common_cancel),
        ),
        ValueListenableBuilder(
          valueListenable: _controller,
          builder: (context, value, _) => FluxButton(
            onPressed: value.text.trim().isEmpty ? null : _submit,
            child: Text(s.common_confirm),
          ),
        ),
      ],
    );
  }
}
