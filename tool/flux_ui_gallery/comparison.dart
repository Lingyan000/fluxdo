part of 'gallery.dart';

enum _Design {
  current,
  standard,
  arc,
  marks;

  String label(Translations l) => switch (this) {
    current => l.gallery_current,
    standard => l.gallery_standardGroup,
    arc => l.gallery_arc,
    marks => l.gallery_scaleMarks,
  };
}

/// 对比面板共用已确认的排版，候选行距只在当前面板中生效。
/// 所有值均存在预览内存中，不读写阅读器偏好。
class GalleryComparison extends StatefulWidget {
  const GalleryComparison({
    super.key,
    this.enabled = true,
    this.loading = false,
  });
  final bool enabled;
  final bool loading;
  @override
  State<GalleryComparison> createState() => _GalleryComparisonState();
}

typedef _Reading = ({int spacing, double size, bool bold, bool indent});
const _initialReading = (spacing: 1, size: 18.0, bold: false, indent: true);

class _GalleryComparisonState extends State<GalleryComparison> {
  _Design _design = _Design.standard;
  _Reading _value = _initialReading;
  _Reading? _saved;

  void _update({int? spacing, double? size, bool? bold, bool? indent}) {
    final next = (
      spacing: spacing ?? _value.spacing,
      size: size ?? _value.size,
      bold: bold ?? _value.bold,
      indent: indent ?? _value.indent,
    );
    if (next != _value) setState(() => _value = next);
  }

  @override
  Widget build(BuildContext context) {
    final l = Translations.of(context);
    final theme = FluxTheme.of(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide = bounds.maxWidth >= 740;
        final candidate = wide && _design == _Design.current
            ? _Design.standard
            : _design;
        final scaler = MediaQuery.textScalerOf(context);
        final enabled = widget.enabled && !widget.loading;
        final stacked = scaler.scale(14) > 20;
        final hint = switch (candidate) {
          _Design.current => null,
          _Design.standard =>
            stacked || isReducedMotionEnabled(context)
                ? null
                : l.gallery_actionHint,
          _ => l.gallery_compareHint,
        };
        Widget panel(_Design design) => RepaintBoundary(
          key: ValueKey('comparison-${design.name}'),
          child: _ReadingPanel(
            design: design,
            value: _value,
            heading: wide,
            stacked: stacked,
            enabled: enabled,
            update: _update,
            reset: () => setState(() {
              _value = _initialReading;
              _saved = null;
            }),
            save: () => setState(() => _saved = _value),
            saved: _saved == _value,
            loading: widget.loading,
          ),
        );
        return SingleChildScrollView(
          primary: false,
          padding: EdgeInsets.all(wide ? 18 : 10),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 912 : 456),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 456),
                      child: FluxButtonGroup<_Design>.connected(
                        selected: candidate,
                        scrollable:
                            !wide &&
                            (scaler.scale(13) > 16 || bounds.maxWidth < 360),
                        itemPadding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 9,
                        ),
                        onSelected: (value) => setState(() => _design = value),
                        items: [
                          for (final design in _Design.values)
                            if (!wide || design != _Design.current)
                              FluxButtonGroupItem(
                                value: design,
                                label: Text(design.label(l)),
                              ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (wide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 16,
                      children: [
                        Expanded(child: panel(_Design.current)),
                        Expanded(child: panel(candidate)),
                      ],
                    )
                  else
                    panel(_design),
                  if (enabled && hint != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 16, 10, 8),
                      child: Text(
                        hint,
                        textAlign: TextAlign.center,
                        style: theme.text.detail.copyWith(
                          color: theme.colors.secondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ReadingPanel extends StatefulWidget {
  const _ReadingPanel({
    required this.design,
    required this.value,
    required this.heading,
    required this.stacked,
    required this.enabled,
    required this.update,
    required this.reset,
    required this.save,
    required this.saved,
    required this.loading,
  });
  final _Design design;
  final _Reading value;
  final bool heading, enabled, saved, loading, stacked;
  final void Function({int? spacing, double? size, bool? bold, bool? indent})
  update;
  final VoidCallback reset, save;

  @override
  State<_ReadingPanel> createState() => _ReadingPanelState();
}

class _ReadingPanelState extends State<_ReadingPanel> {
  final _preview = ValueNotifier<int?>(null);
  bool get _arc => widget.design == _Design.arc;
  bool get _marks => widget.design == _Design.marks;
  bool get _current => widget.design == _Design.current;
  bool get _originalControls => _current || _standard;
  bool get _standard => widget.design == _Design.standard;
  _Reading get value => widget.value;

  @override
  void dispose() {
    _preview.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final l = Translations.of(context);
    final labels = [
      l.reader_spacingCompact,
      l.reader_spacingNormal,
      l.reader_spacingRelaxed,
    ];
    final shapes = theme.shapes;
    final scaled = MediaQuery.textScalerOf(context).scale(13);
    final compact = theme.density == FluxDensity.compact;
    Widget caption(String label, Widget trailing) => Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(3, 0, 3, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.text.rowTitle.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          trailing,
        ],
      ),
    );
    final enabled = widget.enabled;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.border.withValues(alpha: .68)),
        borderRadius: shapes.borderRadius(24),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.heading) ...[
              Text(
                widget.design.label(l),
                style: theme.text.title.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 14),
            ],
            _sample(theme, l),
            const SizedBox(height: 18),
            caption(
              l.reader_lineSpacing,
              ValueListenableBuilder(
                valueListenable: _preview,
                builder: (context, index, _) => Text(
                  labels[index ?? value.spacing],
                  style: theme.text.label.copyWith(
                    color: index == null ? colors.secondary : colors.selected,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            ValueListenableBuilder(
              valueListenable: _preview,
              builder: (context, candidate, _) =>
                  FluxButtonGroup<int>.connected(
                    key: const ValueKey('line-spacing'),
                    itemPadding: EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: compact ? 8 : 11,
                    ),
                    selected: value.spacing,
                    onSelected: enabled
                        ? (index) => widget.update(spacing: index)
                        : null,
                    onPreview: enabled && !_originalControls
                        ? (index) => _preview.value = index
                        : null,
                    decorationBuilder: _originalControls
                        ? null
                        : (index, radius, fill, focus) => _SegmentDecoration(
                            focus: focus,
                            index: index,
                            active: value.spacing,
                            candidate: candidate,
                            count: labels.length,
                            design: widget.design,
                            fill: fill,
                            radius: radius,
                            theme: theme,
                            rtl:
                                Directionality.of(context) == TextDirection.rtl,
                          ),
                    items: [
                      for (final (index, label) in labels.indexed)
                        FluxButtonGroupItem(
                          value: index,
                          label: Text(label),
                          icon: _originalControls || scaled > 16
                              ? null
                              : _LineSymbol(index: index),
                        ),
                    ],
                  ),
            ),
            const SizedBox(height: 16),
            caption(
              l.reader_fontSize,
              Text(
                value.size.round().toString(),
                style: theme.text.rowTitle.copyWith(
                  color: colors.selected,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 4),
            RepaintBoundary(
              child: FluxSlider(
                min: 14,
                max: 22,
                divisions: 8,
                value: value.size,
                horizontalPadding: 8,
                semanticLabel: l.reader_fontSize,
                formatValue: (v) => v.round().toString(),
                painterBuilder: _originalControls
                    ? null
                    : (_, geometry) =>
                          _ScalePainter(theme, geometry, widget.design),
                onChanged: enabled ? (v) => widget.update(size: v) : null,
              ),
            ),
            const SizedBox(height: 12),
            _list(theme, l),
            const SizedBox(height: 20),
            _actions(theme, l),
          ],
        ),
      ),
    );
  }

  Widget _sample(FluxThemeData theme, Translations l) {
    final font = MediaQuery.textScalerOf(context).scale(22);
    // 大字窄栏改用较短的完整句子，预览仍然覆盖两行。
    final text = font > 28 ? l.gallery_readingShort : l.gallery_readingSample;
    final colors = theme.colors;
    final sample = value.indent ? '　$text' : text;
    final style = theme.text.body.copyWith(
      fontSize: value.size,
      fontWeight: value.bold ? FontWeight.w700 : FontWeight.w400,
      color: colors.foreground,
    );
    const heights = [1.24, 1.58, 1.96];
    // 用最宽松的档位预留两行及换行空间，拖动中下方的控件不会游移。
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.panel,
        borderRadius: theme.shapes.borderRadius(16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        child: Stack(
          alignment: AlignmentDirectional.centerStart,
          children: [
            ExcludeSemantics(
              child: Opacity(
                opacity: 0,
                child: Text(
                  '　$text',
                  style: style.copyWith(
                    height: heights.last,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            ValueListenableBuilder(
              valueListenable: _preview,
              builder: (context, index, _) => Text(
                sample,
                key: const ValueKey('sample'),
                style: style.copyWith(height: heights[index ?? value.spacing]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _list(FluxThemeData theme, Translations l) {
    final colors = theme.colors;
    final toggleStyle = _originalControls
        ? null
        : FluxSwitchStyle(
            indicatorBuilder: (context, position, press) => CustomPaint(
              painter: _TogglePainter(
                theme,
                widget.design,
                position,
                press,
                Directionality.of(context) == TextDirection.rtl,
              ),
            ),
          );
    Widget row(
      Object icon,
      String label,
      bool checked,
      ValueChanged<bool> onChange,
    ) {
      final mark = AppIcon(
        icon,
        size: 19,
        color: !widget.enabled
            ? colors.disabled
            : checked && !_originalControls
            ? colors.selected
            : colors.secondary,
      );
      return FluxSwitchRow(
        title: Text(label),
        value: checked,
        onChanged: widget.enabled ? onChange : null,
        switchStyle: toggleStyle,
        leading: MediaQuery.textScalerOf(context).scale(16) > 24
            ? null
            : _arc
            ? DecoratedBox(
                decoration: BoxDecoration(
                  color: checked ? colors.tonal : colors.surface,
                  borderRadius: theme.shapes.borderRadius(11),
                ),
                child: Padding(padding: const EdgeInsets.all(6), child: mark),
              )
            : mark,
        contentPadding: const EdgeInsetsDirectional.only(start: 14, end: 10),
      );
    }

    return FluxListGroupStyleScope(
      style: FluxListGroupStyle(
        mode: _marks ? FluxListMode.outlined : FluxListMode.segmented,
      ),
      child: FluxListGroup(
        animateChanges: false,
        outerRadius: _arc
            ? 26
            : _marks
            ? 12
            : 20,
        innerRadius: _arc ? 10 : 5,
        gap: _arc ? 4 : 3,
        color: _arc ? colors.panel : null,
        children: [
          row(
            AppIcons.indent,
            l.gallery_indent,
            value.indent,
            (v) => widget.update(indent: v),
          ),
          row(
            AppIcons.bold,
            l.gallery_bold,
            value.bold,
            (v) => widget.update(bold: v),
          ),
        ],
      ),
    );
  }

  Widget _actions(FluxThemeData theme, Translations l) {
    final shapes = theme.shapes;
    final colors = theme.colors;
    final enabled = widget.enabled;
    final large = widget.stacked;
    FluxButtonStyle? style(bool primary) {
      if (_originalControls) return null;
      return FluxButtonStyle(
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        ),
        minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
        shape: WidgetStateProperty.resolveWith((states) {
          final pressed = states.contains(WidgetState.pressed);
          final radius = _marks || large
              ? shapes.borderRadius(pressed ? 6 : 12)
              : BorderRadiusDirectional.horizontal(
                  start: shapes.radius(primary ? (pressed ? 5 : 10) : 24),
                  end: shapes.radius(primary ? 24 : (pressed ? 5 : 10)),
                ).resolve(Directionality.of(context));
          return RoundedSuperellipseBorder(borderRadius: radius);
        }),
      );
    }

    final reset = FluxButton(
      onPressed: enabled ? widget.reset : null,
      variant: _marks ? FluxButtonVariant.outlined : FluxButtonVariant.tonal,
      style: style(false),
      icon: _current ? null : AppIcon(AppIcons.reset, size: 18),
      child: Text(l.common_reset),
    );
    final save = FluxButton(
      semanticLabel: widget.saved ? l.gallery_saved : l.gallery_previewSave,
      onPressed: enabled ? widget.save : null,
      style: style(true),
      icon: widget.loading
          ? FluxCircularProgress(size: 16, color: colors.onAccent)
          : widget.saved || !_current
          ? AppIcon(
              widget.saved || _standard ? AppIcons.check : AppIcons.saveFile,
              size: 18,
            )
          : null,
      child: Text(widget.saved ? l.gallery_saved : l.common_save),
    );
    if (large) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [reset, save],
      );
    }
    if (_standard) return FluxActionButtonGroup(children: [reset, save]);
    return Row(
      spacing: _arc ? 4 : 10,
      children: [
        Expanded(flex: 2, child: reset),
        Expanded(flex: 3, child: save),
      ],
    );
  }
}
