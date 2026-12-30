import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import 'document.dart';
import 'geometry.dart';
import 'look.dart';
import 'renderer.dart';
import 'toolbar.dart';

enum PhotoCropTool { aspect, rotate, horizontal, vertical, distort, free }

enum _Group { tone, color, effect }

extension on PhotoTune {
  _Group get group => switch (this) {
    PhotoTune.brightness ||
    PhotoTune.exposure ||
    PhotoTune.contrast ||
    PhotoTune.fade => _Group.tone,
    PhotoTune.hue ||
    PhotoTune.saturation ||
    PhotoTune.temperature => _Group.color,
  };
}

extension on PhotoFilter {
  bool get stylized => switch (this) {
    PhotoFilter.none ||
    PhotoFilter.warm ||
    PhotoFilter.cool ||
    PhotoFilter.vivid ||
    PhotoFilter.muted => false,
    PhotoFilter.cinema ||
    PhotoFilter.negative ||
    PhotoFilter.sepia ||
    PhotoFilter.mono => true,
  };
}

class PhotoAdjustments extends StatefulWidget {
  const PhotoAdjustments({
    super.key,
    required this.history,
    required this.source,
    required this.mode,
    required this.side,
    required this.cropTool,
    required this.setCropTool,
    required this.dragging,
    required this.setDragging,
    required this.ratio,
    required this.setRatio,
  });
  final PhotoHistory history;
  final PhotoSource source;
  final PhotoTool mode;
  final bool side;
  final PhotoCropTool cropTool;
  final ValueChanged<PhotoCropTool> setCropTool;
  final bool dragging;
  final ValueChanged<bool> setDragging;
  final double? ratio;
  final ValueChanged<double?> setRatio;

  @override
  State<PhotoAdjustments> createState() => _PhotoAdjustmentsState();
}

class _PhotoAdjustmentsState extends State<PhotoAdjustments> {
  PhotoTune? _tune = PhotoTune.brightness;
  late bool _stylized = history.current.look.filter.stylized;
  PhotoHistory get history => widget.history;
  AppLocalizations get s => context.l10n;
  bool get side => widget.side;
  bool get desktop =>
      side && FluxAdaptive.of(context).platform.isDesktopPlatform;

  @override
  void didUpdateWidget(PhotoAdjustments oldWidget) {
    super.didUpdateWidget(oldWidget);
    final filter = history.current.look.filter;
    if (filter != PhotoFilter.none && filter != _lastFilter) {
      _stylized = filter.stylized;
    }
    _lastFilter = filter;
  }

  PhotoFilter? _lastFilter;

  void _changeFrame(PhotoFrame frame) =>
      history.commit(history.current.copyWith(frame: frame));

  // 拖动只刷新画面、刻度和读数，整次手势提交一个历史记录。
  Widget _control(
    String label,
    double Function(PhotoDocument) read,
    PhotoDocument Function(PhotoDocument, double) update, {
    double min = 0,
    double max = 1,
    int divisions = 100,
    double reset = 0,
    String Function(double)? format,
    Widget? leading,
    Widget? center,
    Widget? trailing,
    Widget? categories,
  }) => ListenableBuilder(
    listenable: history,
    builder: (context, _) {
      final value = read(history.current);
      String display(double v) => format?.call(v) ?? '${(v * 100).round()}%';
      void change(double v) {
        final previous = read(history.current);
        if (!desktop &&
            history.previewing &&
            min < 0 &&
            previous != 0 &&
            (v == 0 || previous.sign != v.sign)) {
          HapticFeedback.selectionClick();
        }
        final next = update(history.current, v);
        if (history.previewing) {
          history.preview(next);
        } else {
          history.commit(next);
        }
      }

      if (desktop) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (categories != null)
              Row(
                children: [
                  ?leading,
                  Expanded(child: categories),
                  if (leading != null) const SizedBox(width: 44),
                ],
              ),
            PhotoValueSlider(
              key: ValueKey(label),
              label: label,
              value: value,
              min: min,
              max: max,
              divisions: divisions,
              format: display,
              onChanged: change,
              onStart: history.begin,
              onEnd: history.finish,
              onCancel: () => history.finish(cancel: true),
              onReset: () => change(reset),
            ),
          ],
        );
      }

      final ruler = PhotoRuler(
        key: ValueKey(label),
        label: label,
        min: min,
        max: max,
        divisions: divisions,
        ticks: min == -1 && max == 1 ? 40 : null,
        value: value,
        format: display,
        onStart: () {
          history.begin();
          widget.setDragging(true);
        },
        onChanged: change,
        onEnd: () {
          history.finish();
          widget.setDragging(false);
        },
        onCancel: () {
          history.finish(cancel: true);
          widget.setDragging(false);
        },
      );
      final number = FluxPressable(
        semanticLabel: '$label ${display(value)} ${s.common_reset}',
        onTap: () => change(reset),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 48),
          child: Center(
            widthFactor: 1,
            child: Text(
              display(value),
              style: FluxTheme.of(context).text.label,
            ),
          ),
        ),
      );
      final row = Row(
        children: [
          if (leading != null)
            leading
          else if (categories != null)
            const SizedBox(width: 48),
          Expanded(child: categories ?? Center(child: center ?? number)),
          if (categories != null) number,
          ?trailing,
        ],
      );
      final readout = Stack(
        alignment: Alignment.center,
        children: [
          PhotoChrome(hidden: widget.dragging, child: row),
          if (widget.dragging)
            DecoratedBox(
              decoration: ShapeDecoration(
                color: FluxTheme.of(context).colors.panelHigh,
                shape: RoundedSuperellipseBorder(
                  borderRadius: FluxTheme.of(context).shapes
                      .borderRadius(FluxShapes.fullThreshold),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: Text(
                  display(value),
                  style: FluxTheme.of(context).text.label,
                ),
              ),
            ),
        ],
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: categories == null ? [readout, ruler] : [ruler, readout],
      );
    },
  );

  Widget _crop() {
    final frame = history.current.frame;
    final edit = widget.cropTool;
    final correction = frame.correction;
    final reset = frame != history.initial.frame;
    final entries = <PhotoCropTool, (String, Widget, double)>{
      PhotoCropTool.aspect: (
        s.imageEditor_aspect,
        AppIcon(AppIcons.aspectRatio),
        0,
      ),
      PhotoCropTool.rotate: (
        s.imageEditor_rotate,
        AppIcon(AppIcons.straighten),
        frame.tilt * 180 / math.pi,
      ),
      PhotoCropTool.horizontal: (
        s.imageEditor_horizontal,
        AppIcon(AppIcons.perspective),
        correction.horizontal * 100,
      ),
      PhotoCropTool.vertical: (
        s.imageEditor_vertical,
        RotatedBox(quarterTurns: 1, child: AppIcon(AppIcons.perspective)),
        correction.vertical * 100,
      ),
      PhotoCropTool.distort: (
        s.imageEditor_distortion,
        AppIcon(AppIcons.distortion),
        correction.distortion * 100,
      ),
      PhotoCropTool.free: (
        s.imageEditor_freeTransform,
        AppIcon(AppIcons.freeTransform),
        0,
      ),
    };
    final mirror = FluxIconButton(
      label: s.imageEditor_flipHorizontal,
      icon: AppIcon(AppIcons.flipHorizontal),
      onPressed: () => _changeFrame(history.current.frame.flip()),
    );
    final rotate = FluxIconButton(
      label: s.imageEditor_quarterTurn,
      icon: AppIcon(AppIcons.rotateLeft),
      onPressed: () {
        _changeFrame(history.current.frame.rotateLeft());
        if (widget.ratio != null) widget.setRatio(1 / widget.ratio!);
      },
    );
    final restore = FluxButton(
      variant: FluxButtonVariant.plain,
      onPressed: !reset
          ? null
          : () {
              widget.setRatio(null);
              _changeFrame(history.initial.frame);
            },
      child: Text(s.common_reset),
    );
    final angle = edit == PhotoCropTool.rotate;
    final free = edit == PhotoCropTool.free;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (desktop)
          Row(
            spacing: 4,
            children: [
              mirror,
              rotate,
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: restore,
                ),
              ),
            ],
          ),
        if (edit == PhotoCropTool.aspect || free) ...[
          if (!desktop)
            Row(
              children: [
                mirror,
                Expanded(child: Center(child: restore)),
                rotate,
              ],
            ),
          if (free)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(child: Text(s.imageEditor_dragCorners)),
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () => widget.setCropTool(PhotoCropTool.rotate),
                  child: Text(s.common_confirm),
                ),
              ],
            )
          else
            PhotoStrip(
              side: side,
              children: [
                for (final e in <double?, String>{
                  null: s.imageEditor_freeRatio,
                  1: '1:1',
                  4 / 3: '4:3',
                  3 / 4: '3:4',
                  16 / 9: '16:9',
                  9 / 16: '9:16',
                  3 / 2: '3:2',
                  2 / 3: '2:3',
                }.entries)
                  PhotoCategory(e.value, widget.ratio == e.key, () {
                    widget.setRatio(e.key);
                    _changeFrame(frame.fitRatio(e.key));
                  }),
              ],
            ),
        ] else
          _control(
            angle ? s.imageEditor_straighten : entries[edit]!.$1,
            (d) => switch (edit) {
              PhotoCropTool.horizontal => d.frame.correction.horizontal,
              PhotoCropTool.vertical => d.frame.correction.vertical,
              PhotoCropTool.distort => d.frame.correction.distortion,
              _ => d.frame.tilt,
            },
            (d, v) {
              final f = d.frame;
              final c = f.correction;
              return d.copyWith(
                frame: switch (edit) {
                  PhotoCropTool.horizontal => f.correct(
                    c.copyWith(horizontal: v),
                  ),
                  PhotoCropTool.vertical => f.correct(c.copyWith(vertical: v)),
                  PhotoCropTool.distort => f.correct(c.copyWith(distortion: v)),
                  _ => f.straighten(v),
                },
              );
            },
            leading: mirror,
            center: restore,
            trailing: rotate,
            min: angle ? -math.pi / 4 : -1,
            max: angle ? math.pi / 4 : 1,
            divisions: angle ? 900 : 200,
            format: (v) => angle
                ? '${(v * 180 / math.pi).toStringAsFixed(1)}°'
                : '${(v * 100).round()}',
          ),
        PhotoChrome(
          hidden: widget.dragging,
          child: PhotoStrip(
            side: side,
            columns: desktop ? 3 : 4,
            minWidth: 84,
            spacing: 2,
            children: [
              for (final e in entries.entries)
                PhotoOption(
                  title: e.value.$1,
                  icon: e.value.$3 == 0
                      ? e.value.$2
                      : Text(
                          e.key == PhotoCropTool.rotate
                              ? '${e.value.$3.toStringAsFixed(1)}°'
                              : '${e.value.$3.round()}',
                          style: FluxTheme.of(context).text.label,
                        ),
                  active: edit == e.key,
                  onTap: () {
                    if (e.key != edit) {
                      widget.setCropTool(e.key);
                    } else if (e.value.$3 != 0) {
                      _changeFrame(switch (edit) {
                        PhotoCropTool.rotate => frame.straighten(0),
                        PhotoCropTool.horizontal => frame.correct(
                          correction.copyWith(horizontal: 0),
                        ),
                        PhotoCropTool.vertical => frame.correct(
                          correction.copyWith(vertical: 0),
                        ),
                        _ => frame.correct(correction.copyWith(distortion: 0)),
                      });
                    }
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _adjust() {
    final names = <PhotoTune?, (String, Object)>{
      PhotoTune.exposure: (s.imageEditor_exposure, AppIcons.exposure),
      PhotoTune.brightness: (s.imageEditor_brightness, AppIcons.brightness),
      PhotoTune.contrast: (s.imageEditor_contrast, AppIcons.contrast),
      PhotoTune.fade: (s.imageEditor_fade, AppIcons.fade),
      PhotoTune.temperature: (s.imageEditor_temperature, AppIcons.temperature),
      PhotoTune.saturation: (s.imageEditor_saturation, AppIcons.droplet),
      PhotoTune.hue: (s.imageEditor_hue, AppIcons.hue),
      null: (s.imageEditor_fullBlur, AppIcons.blur),
    };
    final tune = _tune;
    final group = tune?.group ?? _Group.effect;
    final options = names.entries.where(
      (e) => (e.key?.group ?? _Group.effect) == group,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _control(
          names[tune]!.$1,
          (d) => tune == null ? d.look.blur : d.look.tuning[tune] ?? 0,
          (d, v) => d.copyWith(
            look: tune == null
                ? d.look.copyWith(blur: v)
                : d.look.adjust(tune, v),
          ),
          min: tune == null || tune == PhotoTune.fade ? 0 : -1,
          divisions: tune == null || tune == PhotoTune.fade ? 100 : 200,
          categories: PhotoStrip(
            side: side,
            children: [
              for (final e in {
                _Group.tone: s.imageEditor_tones,
                _Group.color: s.imageEditor_colors,
                _Group.effect: s.imageEditor_effects,
              }.entries)
                PhotoCategory(e.value, e.key == group, () {
                  if (e.key != group) {
                    setState(
                      () => _tune = names.keys.firstWhere(
                        (key) => (key?.group ?? _Group.effect) == e.key,
                      ),
                    );
                  }
                }),
            ],
          ),
        ),
        PhotoChrome(
          hidden: widget.dragging,
          child: PhotoStrip(
            side: side,
            columns: math.max(3, options.length),
            spacing: 2,
            children: [
              for (final e in options)
                PhotoOption(
                  title: e.value.$1,
                  icon: AppIcon(e.value.$2),
                  active: e.key == tune,
                  onTap: () => setState(() => _tune = e.key),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _filters() {
    final doc = history.current;
    final selected = doc.look.filter;
    final options = {
      PhotoFilter.muted: s.imageEditor_muted,
      PhotoFilter.vivid: s.imageEditor_vivid,
      PhotoFilter.warm: s.imageEditor_warm,
      PhotoFilter.cool: s.imageEditor_cool,
      PhotoFilter.mono: s.imageEditor_mono,
      PhotoFilter.cinema: s.imageEditor_cinema,
      PhotoFilter.sepia: s.imageEditor_sepia,
      PhotoFilter.negative: s.imageEditor_negative,
    };
    final categories = PhotoStrip(
      side: side,
      children: [
        PhotoCategory(
          s.imageEditor_daily,
          !_stylized,
          () => setState(() => _stylized = false),
        ),
        PhotoCategory(
          s.imageEditor_styles,
          _stylized,
          () => setState(() => _stylized = true),
        ),
      ],
    );
    void apply(PhotoFilter filter) => history.commit(
      doc.copyWith(look: doc.look.copyWith(filter: filter, strength: 1)),
    );
    final remove = FluxIconButton(
      label: s.imageEditor_noFilter,
      icon: AppIcon(AppIcons.filterOff),
      onPressed: () => apply(PhotoFilter.none),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (selected == PhotoFilter.none) ...[
          if (!desktop)
            SizedBox(height: FluxTheme.of(context).density.minTarget),
          Row(
            children: [
              remove,
              Expanded(child: categories),
              const SizedBox(width: 48),
            ],
          ),
        ] else
          _control(
            s.imageEditor_filterIntensity,
            (d) => d.look.strength,
            (d, v) => d.copyWith(look: d.look.copyWith(strength: v)),
            reset: 1,
            leading: remove,
            categories: categories,
          ),
        PhotoChrome(
          hidden: widget.dragging,
          child: PhotoStrip(
            side: side,
            columns: 4,
            spacing: 2,
            children: [
              for (final e in options.entries)
                if (e.key.stylized == _stylized)
                  PhotoOption(
                    title: e.value,
                    active: selected == e.key,
                    onTap: () => apply(e.key),
                    sample: SizedBox(
                      height: 60,
                      width: double.infinity,
                      child: CustomPaint(
                        painter: _FilterPainter(widget.source, e.key),
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                FluxSwatches.transparent,
                                FluxSwatches.black87,
                              ],
                            ),
                          ),
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: Padding(
                              padding: const EdgeInsets.only(bottom: 7),
                              child: Text(
                                e.value,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: FluxTheme.of(context).text.label
                                    .copyWith(color: FluxSwatches.white),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => switch (widget.mode) {
    PhotoTool.crop => _crop(),
    PhotoTool.tune => _adjust(),
    PhotoTool.filter => _filters(),
    _ => throw StateError('当前工具没有图像调节面板'),
  };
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
