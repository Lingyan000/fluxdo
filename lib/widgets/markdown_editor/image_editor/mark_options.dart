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
    required this.onText,
    required this.onSticker,
    required this.onSignature,
    this.selected,
    this.actions,
  });
  final bool side;
  final PenSettings value;
  final Graphic? selected;
  final Widget? actions;
  final ValueChanged<PenSettings> onChanged;
  final VoidCallback onText, onSticker, onSignature;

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

  static const _primary = {
    MarkTool.free,
    MarkTool.arrow,
    MarkTool.rectangle,
    MarkTool.circle,
  };
  late bool _more = !_primary.contains(widget.value.tool);

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final pen = widget.value;
    final tool = pen.tool;
    final layer = widget.selected;
    final text = layer is PhotoLabel && !layer.emoji;
    final options = {
      MarkTool.free: (s.imageEditor_brush, AppIcons.pen),
      MarkTool.arrow: (s.imageEditor_arrow, AppIcons.arrowOut),
      MarkTool.rectangle: (s.imageEditor_rectangle, AppIcons.markRectangle),
      MarkTool.circle: (s.imageEditor_circle, AppIcons.markCircle),
      MarkTool.eraser: (s.imageEditor_eraser, AppIcons.eraser),
      MarkTool.line: (s.imageEditor_line, AppIcons.markLine),
      MarkTool.dashed: (s.imageEditor_dashLine, AppIcons.markDash),
      MarkTool.dashDot: (s.imageEditor_dashDotLine, AppIcons.markDashDot),
      MarkTool.hexagon: (s.imageEditor_hexagon, AppIcons.markHexagon),
      MarkTool.polygon: (s.imageEditor_polygon, AppIcons.markPolygon),
    };
    final opacityOnly = tool.canFill && pen.fill;
    final opacity = opacityOnly || _opacity;
    final tips = <ArrowTips, String>{
      ArrowTips.none: s.imageEditor_freeStyle,
      ArrowTips.end: s.imageEditor_arrowEnd,
      ArrowTips.start: s.imageEditor_arrowStart,
      ArrowTips.both: s.imageEditor_arrowBoth,
    };
    String percent(double v) => '${(v * 100).round()}%';
    PhotoOption option(MapEntry<MarkTool, (String, Object)> e) => PhotoOption(
      title: e.value.$1,
      icon: AppIcon(e.value.$2),
      active: layer == null && e.key == tool,
      onTap: () => _set(tool: e.key),
    );

    if (widget.side && FluxAdaptive.of(context).platform.isDesktopPlatform) {
      // 工具保持原位，切换画笔时只更新下方的参数。
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          PhotoStrip(
            side: true,
            columns: 5,
            minWidth: 56,
            spacing: 3,
            children: [for (final e in options.entries) option(e)],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: FluxButton(
                  variant: layer is PhotoSignature
                      ? FluxButtonVariant.tonal
                      : FluxButtonVariant.plain,
                  icon: AppIcon(AppIcons.gesture),
                  onPressed: widget.onSignature,
                  child: Text(s.imageEditor_signature),
                ),
              ),
              Expanded(
                child: FluxButton(
                  variant: layer?.isSticker == true
                      ? FluxButtonVariant.tonal
                      : FluxButtonVariant.plain,
                  icon: AppIcon(AppIcons.stickerOutline),
                  onPressed: widget.onSticker,
                  child: Text(s.imageEditor_sticker),
                ),
              ),
            ],
          ),
          if (layer != null || tool != MarkTool.eraser)
            const FluxDivider.group(height: 24, indent: 0, endIndent: 0),
          if (layer != null)
            ?widget.actions
          else if (tool != MarkTool.eraser) ...[
            if (tool == MarkTool.free) ...[
              FluxSegmentedControl<ArrowTips>(
                items: [
                  for (final tip in tips.entries)
                    FluxSegment(value: tip.key, label: tip.value),
                ],
                selected: pen.tips,
                onSelected: (value) => _set(tips: value),
                fallbackBuilder: (_) => FluxChoiceChipGroup<ArrowTips>(
                  values: ArrowTips.values,
                  label: (tip) => tips[tip]!,
                  selected: pen.tips,
                  onSelected: (tip) => _set(tips: tip),
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (tool.canFill)
              FluxSwitchRow(
                title: Text(s.imageEditor_fill),
                value: pen.fill,
                onChanged: (value) => _set(fill: value),
              ),
            PhotoColors(
              color: pen.color,
              onChanged: (color) => _set(color: color),
            ),
            if (!opacityOnly)
              PhotoValueSlider(
                label: s.imageEditor_strokeSize,
                min: 1,
                max: 40,
                divisions: 39,
                value: pen.width,
                format: (v) => v.round().toString(),
                onChanged: (v) => _set(width: v),
              ),
            PhotoValueSlider(
              label: s.imageEditor_opacity,
              min: .05,
              divisions: 19,
              value: pen.color.a,
              format: percent,
              onChanged: (v) => _set(color: pen.color.withValues(alpha: v)),
            ),
          ],
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (layer != null)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 88),
            child: Center(child: widget.actions),
          )
        else if (tool == MarkTool.eraser) ...[
          const SizedBox(height: 88),
        ] else ...[
          PhotoColors(
            color: pen.color,
            onChanged: (c) => _set(color: c),
          ),
          Row(
            children: [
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
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 72),
                child: Text(
                  opacity ? s.imageEditor_opacity : s.imageEditor_strokeSize,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FluxTheme.of(context).text.detail,
                ),
              ),
              Expanded(
                child: opacity
                    ? PhotoRuler(
                        label: s.imageEditor_opacity,
                        min: .05,
                        value: pen.color.a,
                        divisions: 19,
                        format: percent,
                        onChanged: (v) =>
                            _set(color: pen.color.withValues(alpha: v)),
                      )
                    : PhotoRuler(
                        label: s.imageEditor_lineWidth,
                        min: 1,
                        max: 40,
                        divisions: 39,
                        value: pen.width,
                        format: (v) => v.round().toString(),
                        onChanged: (v) => _set(width: v),
                      ),
              ),
              Text(
                opacity ? percent(pen.color.a) : pen.width.round().toString(),
                style: FluxTheme.of(context).text.detail,
              ),
              if (!opacityOnly)
                FluxIconButton(
                  label: s.imageEditor_changeOpacity,
                  icon: AppIcon(AppIcons.droplet),
                  selected: _opacity,
                  onPressed: () => setState(() => _opacity = !_opacity),
                ),
            ],
          ),
        ],
        PhotoStrip(
          key: ValueKey(_more),
          side: widget.side,
          columns: 5,
          spacing: 2,
          minWidth: 56,
          children: [
            if (_more)
              PhotoOption(
                title: s.common_back,
                icon: AppIcon(AppIcons.back),
                onTap: () => setState(() => _more = false),
              ),
            if (!_more) ...[
              PhotoOption(
                title: s.imageEditor_text,
                icon: AppIcon(AppIcons.textSize),
                active: text,
                onTap: widget.onText,
              ),
              PhotoOption(
                title: s.imageEditor_signature,
                icon: AppIcon(AppIcons.gesture),
                active: layer is PhotoSignature,
                onTap: widget.onSignature,
              ),
              PhotoOption(
                title: s.imageEditor_sticker,
                icon: AppIcon(AppIcons.stickerOutline),
                active: layer?.isSticker == true,
                onTap: widget.onSticker,
              ),
            ],
            for (final e in options.entries)
              if (_primary.contains(e.key) != _more) option(e),
            if (!_more)
              PhotoOption(
                title: s.common_more,
                icon: AppIcon(AppIcons.moreHoriz),
                active: layer == null && !_primary.contains(tool),
                onTap: () => setState(() => _more = true),
              ),
          ],
        ),
      ],
    );
  }
}
