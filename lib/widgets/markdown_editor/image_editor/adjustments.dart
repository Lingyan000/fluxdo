import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import 'document.dart';
import 'geometry.dart';
import 'look.dart';
import 'renderer.dart';
import 'toolbar.dart';

/// 预览只通知画布和当前操作的读数，工具栏无需逐帧刷新。
class PhotoAdjustments extends StatelessWidget {
  const PhotoAdjustments({
    super.key,
    required this.history,
    required this.source,
    required this.side,
    required this.mode,
    required this.tune,
    required this.setTune,
    required this.ratio,
    required this.setRatio,
  });
  final PhotoHistory history;
  final PhotoSource source;
  final PhotoTool mode;
  final bool side;
  final PhotoTune tune;
  final ValueChanged<PhotoTune> setTune;
  final double? ratio;
  final ValueChanged<double?> setRatio;

  void _changeFrame(PhotoFrame frame) =>
      history.commit(history.current.copyWith(frame: frame));

  Widget _control(
    String label,
    double Function(PhotoDocument doc) read,
    PhotoDocument Function(PhotoDocument doc, double v) update, {
    double min = 0,
    double max = 1,
    int divisions = 100,
    String Function(double)? format,
  }) => ListenableBuilder(
    listenable: history,
    builder: (context, _) {
      final text = FluxTheme.of(context).text;
      final value = read(history.current);
      String display(double v) => format?.call(v) ?? '${(v * 100).round()}%';
      return Row(
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.detail,
            ),
          ),
          Expanded(
            flex: 3,
            child: FluxSlider(
              key: ValueKey(label),
              value: value,
              min: min,
              max: max,
              divisions: divisions,
              formatValue: display,
              semanticLabel: label,
              onChangeStart: (_) => history.begin(),
              onChanged: (v) {
                final doc = update(history.current, v);
                if (history.previewing) {
                  history.preview(doc);
                } else {
                  history.commit(doc);
                }
              },
              onChangeEnd: (_) => history.finish(),
              onChangeCancel: () => history.finish(cancel: true),
            ),
          ),
          Text(display(value), style: text.label),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n, doc = history.current, frame = doc.frame;
    final settings = <PhotoTune, String>{
      PhotoTune.brightness: s.imageEditor_brightness,
      PhotoTune.contrast: s.imageEditor_contrast,
      PhotoTune.saturation: s.imageEditor_saturation,
      PhotoTune.exposure: s.imageEditor_exposure,
      PhotoTune.hue: s.imageEditor_hue,
      PhotoTune.temperature: s.imageEditor_temperature,
      PhotoTune.fade: s.imageEditor_fade,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (mode == PhotoTool.crop) ...[
          PhotoStrip(
            side: side,
            children: [
              FluxIconButton(
                label: s.imageEditor_rotate,
                icon: AppIcon(AppIcons.rotateLeft),
                onPressed: () {
                  _changeFrame(frame.rotateLeft());
                  if (ratio != null) setRatio(1 / ratio!);
                },
              ),
              FluxIconButton(
                label: s.imageEditor_flip,
                icon: AppIcon(AppIcons.swap),
                onPressed: () => _changeFrame(frame.flip()),
              ),
              FluxIconButton(
                label: s.common_reset,
                icon: AppIcon(AppIcons.reset),
                onPressed: () {
                  setRatio(null);
                  _changeFrame(history.initial.frame);
                },
              ),
              for (final entry in <double?, String>{
                null: s.imageEditor_freeRatio,
                1: '1:1',
                4 / 3: '4:3',
                3 / 4: '3:4',
                16 / 9: '16:9',
                9 / 16: '9:16',
                3 / 2: '3:2',
                2 / 3: '2:3',
              }.entries)
                FluxChoiceChip(
                  label: Text(entry.value),
                  showCheckmark: false,
                  selected: ratio == entry.key,
                  onSelected: (_) {
                    setRatio(entry.key);
                    _changeFrame(frame.fitRatio(entry.key));
                  },
                ),
            ],
          ),
          _control(
            s.imageEditor_straighten,
            (d) => d.frame.tilt,
            (d, v) => d.copyWith(frame: d.frame.straighten(v)),
            min: -math.pi / 4,
            max: math.pi / 4,
            divisions: 180,
            format: (v) => '${(v * 180 / math.pi).toStringAsFixed(1)}°',
          ),
        ],
        if (mode == PhotoTool.tune) ...[
          ToolOptions(
            side: side,
            values: settings,
            value: tune,
            changed: setTune,
          ),
          _control(
            settings[tune]!,
            (d) => d.look.tuning[tune] ?? 0,
            (d, v) => d.copyWith(look: d.look.adjust(tune, v)),
            min: tune == PhotoTune.fade ? 0 : -1,
            divisions: tune == PhotoTune.fade ? 100 : 200,
          ),
        ],
        if (mode == PhotoTool.blur)
          _control(
            s.imageEditor_blur,
            (d) => d.look.blur,
            (d, v) => d.copyWith(look: d.look.copyWith(blur: v)),
          ),
        if (mode == PhotoTool.filter) ...[
          PhotoStrip(
            side: side,
            spacing: 8,
            children: [
              for (final option in <PhotoFilter, String>{
                PhotoFilter.none: s.imageEditor_noFilter,
                PhotoFilter.mono: s.imageEditor_mono,
                PhotoFilter.warm: s.imageEditor_warm,
                PhotoFilter.cool: s.imageEditor_cool,
                PhotoFilter.vivid: s.imageEditor_vivid,
                PhotoFilter.muted: s.imageEditor_muted,
                PhotoFilter.sepia: s.imageEditor_sepia,
                PhotoFilter.cinema: s.imageEditor_cinema,
                PhotoFilter.negative: s.imageEditor_negative,
              }.entries)
                _FilterSample(
                  source: source,
                  filter: option.key,
                  name: option.value,
                  selected: doc.look.filter == option.key,
                  onTap: () => history.commit(
                    doc.copyWith(look: doc.look.copyWith(filter: option.key)),
                  ),
                ),
            ],
          ),
          if (doc.look.filter != PhotoFilter.none)
            _control(
              s.imageEditor_filterIntensity,
              (d) => d.look.strength,
              (d, v) => d.copyWith(look: d.look.copyWith(strength: v)),
            ),
        ],
      ],
    );
  }
}

class _FilterSample extends StatelessWidget {
  const _FilterSample({
    required this.source,
    required this.filter,
    required this.name,
    required this.selected,
    required this.onTap,
  });
  final PhotoSource source;
  final PhotoFilter filter;
  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final radius = theme.shapes.borderRadius(12);
    final color = selected
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurfaceVariant;
    return Semantics(
      selected: selected,
      child: FluxPressable(
        onTap: onTap,
        borderRadius: radius,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                border: Border.all(
                  color: selected ? color : color.withValues(alpha: 0),
                  width: 2,
                ),
                borderRadius: radius,
              ),
              child: ClipRRect(
                borderRadius: theme.shapes.borderRadius(9),
                child: CustomPaint(
                  size: const Size(62, 42),
                  painter: _FilterPainter(source, filter),
                ),
              ),
            ),
            Text(name, style: theme.text.detail.copyWith(color: color)),
          ],
        ),
      ),
    );
  }
}

class _FilterPainter extends CustomPainter {
  const _FilterPainter(this.source, this.filter);
  final PhotoSource source;
  final PhotoFilter filter;

  @override
  void paint(Canvas canvas, Size size) {
    final fit = applyBoxFit(BoxFit.cover, source.size, size);
    canvas.drawImageRect(
      source.image,
      Alignment.center.inscribe(fit.source, Offset.zero & source.size),
      Offset.zero & size,
      Paint()
        ..filterQuality = FilterQuality.low
        ..colorFilter = PhotoLook(filter: filter).buildFilter(),
    );
  }

  @override
  bool shouldRepaint(_FilterPainter oldDelegate) =>
      filter != oldDelegate.filter || source != oldDelegate.source;
}
