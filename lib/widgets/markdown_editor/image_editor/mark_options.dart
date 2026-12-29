import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import 'canvas.dart';
import 'label_dialog.dart';
import 'layers.dart';
import 'toolbar.dart';

class MarkOptions extends StatefulWidget {
  const MarkOptions({
    super.key,
    required this.side,
    required this.value,
    required this.onChanged,
  });
  final bool side;
  final PenSettings value;
  final ValueChanged<PenSettings> onChanged;

  @override
  State<MarkOptions> createState() => _MarkOptionsState();
}

class _MarkOptionsState extends State<MarkOptions> {
  bool _opacity = false;
  void _set({
    MarkTool? tool,
    Color? color,
    double? width,
    bool? fill,
    ArrowTips? tips,
  }) {
    final pen = widget.value;
    widget.onChanged((
      tool: tool ?? pen.tool,
      color: color ?? pen.color,
      width: width ?? pen.width,
      fill: fill ?? pen.fill,
      tips: tips ?? pen.tips,
    ));
  }

  Future<void> _chooseColor() async {
    final color = await chooseMarkColor(context, widget.value.color);
    if (mounted && color != null) _set(color: color);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final pen = widget.value;
    final tool = pen.tool;
    final adjustingOpacity =
        _opacity || tool.masks || (tool.canFill && pen.fill);
    final tips = <ArrowTips, String>{
      ArrowTips.none: s.imageEditor_freeStyle,
      ArrowTips.end: s.imageEditor_arrowEnd,
      ArrowTips.start: s.imageEditor_arrowStart,
      ArrowTips.both: s.imageEditor_arrowBoth,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ToolOptions<MarkTool>(
          side: widget.side,
          value: tool,
          changed: (t) => _set(tool: t),
          values: {
            MarkTool.free: s.imageEditor_brush,
            MarkTool.arrow: s.imageEditor_arrow,
            MarkTool.rectangle: s.imageEditor_rectangle,
            MarkTool.circle: s.imageEditor_circle,
            MarkTool.pixelate: s.imageEditor_pixelate,
            MarkTool.blur: s.imageEditor_blur,
            MarkTool.eraser: s.imageEditor_eraser,
            MarkTool.line: s.imageEditor_line,
            MarkTool.dashed: s.imageEditor_dashLine,
            MarkTool.dashDot: s.imageEditor_dashDotLine,
            MarkTool.hexagon: s.imageEditor_hexagon,
            MarkTool.polygon: s.imageEditor_polygon,
          },
        ),
        if (tool != MarkTool.eraser)
          Row(
            children: [
              if (!tool.masks)
                MarkSwatch(color: pen.color, onTap: _chooseColor),
              if (tool.canFill)
                FluxIconButton(
                  label: s.imageEditor_toggleFill,
                  icon: AppIcon(AppIcons.palette),
                  selected: pen.fill,
                  onPressed: () => _set(fill: !pen.fill),
                ),
              if (tool == MarkTool.free)
                FluxIconButton(
                  label: tips[pen.tips],
                  icon: AppIcon(switch (pen.tips) {
                    ArrowTips.none => AppIcons.gesture,
                    ArrowTips.end => AppIcons.arrowOut,
                    ArrowTips.start => AppIcons.back,
                    ArrowTips.both => AppIcons.swap,
                  }),
                  selected: pen.tips != ArrowTips.none,
                  onPressed: () => _set(
                    tips: ArrowTips
                        .values[(pen.tips.index + 1) % ArrowTips.values.length],
                  ),
                ),
              if (!tool.masks && !(tool.canFill && pen.fill))
                FluxIconButton(
                  label: s.imageEditor_changeOpacity,
                  icon: AppIcon(AppIcons.droplet),
                  selected: _opacity,
                  onPressed: () => setState(() => _opacity = !_opacity),
                ),
              Expanded(
                child: adjustingOpacity
                    ? FluxSlider(
                        semanticLabel: s.imageEditor_opacity,
                        min: .05,
                        value: pen.color.a,
                        divisions: 19,
                        formatValue: (v) => '${(v * 100).round()}%',
                        onChanged: (v) =>
                            _set(color: pen.color.withValues(alpha: v)),
                      )
                    : FluxSlider(
                        semanticLabel: s.imageEditor_lineWidth,
                        value: pen.width,
                        min: 1,
                        max: 40,
                        divisions: 39,
                        formatValue: (v) => v.round().toString(),
                        onChanged: (v) => _set(width: v),
                      ),
              ),
            ],
          ),
      ],
    );
  }
}
