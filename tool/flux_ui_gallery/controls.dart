part of 'gallery.dart';

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: theme.colors.accent,
                borderRadius: theme.shapes.borderRadius(11),
              ),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: AppIcon(
                  AppIcons.layers,
                  size: 20,
                  color: theme.colors.onAccent,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              'Flux UI',
              style: theme.text.title.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(width: 6),
            Text(
              'Gallery',
              style: theme.text.title.copyWith(color: theme.colors.secondary),
            ),
          ],
        ),
      ),
    );
  }
}

/// 工具栏不随预览中的字号、密度和禁用状态变化。
class _Selector<T> extends StatelessWidget {
  const _Selector({
    required this.value,
    required this.values,
    required this.label,
    required this.onChanged,
  });

  final T value;
  final List<T> values;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scheme = FluxTheme.of(context).colorScheme;
    final shape = theme.shapes.borderRadius(10);
    return FluxSurface(
      color: scheme.surfaceContainer,
      borderRadius: theme.shapes.borderRadius(13),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          children: [
            for (final option in values)
              Expanded(
                child: Semantics(
                  selected: option == value,
                  inMutuallyExclusiveGroup: true,
                  button: true,
                  child: FluxSurface(
                    color: option == value
                        ? theme.colors.selected
                        : scheme.surfaceContainer,
                    borderRadius: shape,
                    child: FluxPressable(
                      borderRadius: shape,
                      onTap: () => onChanged(option),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 38),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 6,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          label(option),
                          textAlign: TextAlign.center,
                          style: theme.text.label.copyWith(
                            fontWeight: FontWeight.w600,
                            color: option == value
                                ? theme.colors.onSelected
                                : theme.colors.secondary,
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
    );
  }
}

class _Catalog extends StatelessWidget {
  const _Catalog({required this.selected, required this.onChanged});
  final _Sample selected;
  final ValueChanged<_Sample> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = Translations.of(context);
    final theme = FluxTheme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 22, 12, 20),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 4, 14),
          child: Text(
            l.gallery_catalog,
            style: theme.text.label.copyWith(color: theme.colors.secondary),
          ),
        ),
        for (final sample in _Sample.values) ...[
          if (sample == _Sample.spring)
            const FluxDivider(height: 28, indent: 10, endIndent: 10),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Semantics(
              selected: selected == sample,
              button: true,
              child: FluxSurface(
                borderRadius: theme.shapes.borderRadius(14),
                color: selected == sample
                    ? theme.colors.tonal
                    : FluxTheme.of(context).colorScheme.surface,
                child: FluxPressable(
                  borderRadius: theme.shapes.borderRadius(14),
                  onTap: () => onChanged(sample),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    child: Row(
                      children: [
                        AppIcon(
                          sample.icon,
                          size: 20,
                          color: selected == sample
                              ? theme.colors.selected
                              : theme.colors.secondary,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            sample.label(l),
                            style: theme.text.body.copyWith(
                              color: selected == sample
                                  ? theme.colors.onTonal
                                  : theme.colors.foreground,
                              fontWeight: selected == sample
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _Inspector extends StatelessWidget {
  const _Inspector({
    required this.mode,
    required this.onMode,
    required this.corners,
    required this.onCorners,
    required this.density,
    required this.onDensity,
    required this.fontScale,
    required this.onScale,
    required this.reduced,
    required this.onReduced,
    required this.slowdown,
    required this.onSpeed,
  });
  final _Mode mode;
  final ValueChanged<_Mode> onMode;
  final _Corners corners;
  final ValueChanged<_Corners> onCorners;
  final FluxDensity? density;
  final ValueChanged<FluxDensity?> onDensity;
  final double fontScale;
  final ValueChanged<double> onScale;
  final bool reduced;
  final ValueChanged<bool> onReduced;
  final int slowdown;
  final ValueChanged<int> onSpeed;

  @override
  Widget build(BuildContext context) {
    final l = Translations.of(context);
    final theme = FluxTheme.of(context);
    Widget heading(Object icon, String text) => Row(
      children: [
        AppIcon(icon, size: 20, color: theme.colors.accent),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            text,
            style: theme.text.rowTitle.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
    Widget label(String text, {String? value}) => Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 8),
      child: Row(
        children: [
          Expanded(child: Text(text, style: theme.text.body)),
          if (value != null)
            Text(
              value,
              style: theme.text.label.copyWith(color: theme.colors.selected),
            ),
        ],
      ),
    );
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
      children: [
        heading(AppIcons.tune, l.gallery_preview),
        label(l.gallery_state),
        _Selector(
          value: mode,
          values: _Mode.values,
          label: (v) => switch (v) {
            _Mode.normal => l.gallery_normal,
            _Mode.disabled => l.gallery_disabled,
            _Mode.loading => l.gallery_loading,
          },
          onChanged: onMode,
        ),
        label(l.gallery_density),
        _Selector<FluxDensity?>(
          value: density,
          values: const [null, ...FluxDensity.values],
          label: (v) => switch (v) {
            null => l.gallery_auto,
            FluxDensity.touch => l.gallery_touch,
            FluxDensity.compact => l.gallery_compact,
          },
          onChanged: onDensity,
        ),
        label(l.gallery_fontScale, value: _percent(fontScale)),
        FluxSlider(
          value: fontScale,
          min: .8,
          max: 2,
          divisions: 12,
          horizontalPadding: 0,
          semanticLabel: l.gallery_fontScale,
          formatValue: _percent,
          onChanged: onScale,
        ),
        label(l.gallery_corners),
        _Selector(
          value: corners,
          values: _Corners.values,
          label: (v) => switch (v) {
            _Corners.standard => l.gallery_default,
            _Corners.small => l.gallery_small,
            _Corners.square => l.gallery_square,
          },
          onChanged: onCorners,
        ),
        const FluxDivider(height: 42),
        heading(AppIcons.motion, l.gallery_motion),
        label(l.gallery_speed),
        _Selector(
          value: slowdown,
          values: const [1, 2, 4],
          label: (v) => switch (v) {
            1 => '1×',
            2 => '0.5×',
            _ => '0.25×',
          },
          onChanged: onSpeed,
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(child: Text(l.gallery_reduce, style: theme.text.body)),
            FluxSwitch(
              value: reduced,
              onChanged: onReduced,
              semanticLabel: l.gallery_reduce,
            ),
          ],
        ),
      ],
    );
  }
}
