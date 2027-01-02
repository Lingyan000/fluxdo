part of 'gallery.dart';

String _percent(double value) => '${(value * 100).round()}%';

enum _Sample {
  overview(''),
  comparison('FluxActionButtonGroup'),
  excerpt('FluxMultiButtonGroup · FluxFloatingToolbar · FluxSplitButton'),
  selection('FluxPageBar · FluxCheckboxRow · FluxFloatingToolbar'),
  toggle('FluxSwitch', navigationItem: true),
  slider('FluxSlider', navigationItem: true),
  button('FluxButton · FluxIconButton'),
  group('FluxButtonGroup.connected', navigationItem: true),
  radio('FluxListGroup · FluxRadioRow'),
  fields('FluxTextField · FluxDropdown · FluxCheckboxRow'),
  progress('FluxLinearProgress · FluxCircularProgress · FluxSpinner'),
  spring('FluxSelectionMotion'),
  adaptive('FluxAdaptive');

  const _Sample(this.component, {this.navigationItem = false});
  final String component;
  final bool navigationItem;

  Object get icon => switch (this) {
    overview => AppIcons.grid,
    comparison => AppIcons.compare,
    excerpt => AppIcons.quoteCard,
    selection => AppIcons.checklist,
    toggle => AppIcons.notification,
    slider => AppIcons.tune,
    button => AppIcons.cursor,
    group => AppIcons.tabs,
    radio => AppIcons.radioButton,
    fields => AppIcons.keyboard,
    progress => AppIcons.speed,
    spring => AppIcons.motion,
    adaptive => AppIcons.devices,
  };

  String label(Translations l) => switch (this) {
    overview => l.gallery_overview,
    comparison => l.gallery_comparison,
    excerpt => l.gallery_excerpt,
    selection => l.common_multiSelect,
    toggle => l.gallery_switch,
    slider => l.gallery_slider,
    button => l.gallery_button,
    group => l.gallery_group,
    radio => l.gallery_radio,
    fields => l.gallery_fields,
    progress => l.gallery_progress,
    spring => l.gallery_spring,
    adaptive => l.gallery_adaptive,
  };
}

class _Examples extends StatefulWidget {
  const _Examples({
    required this.sample,
    required this.mode,
    required this.open,
  });
  final _Sample sample;
  final _Mode mode;
  final ValueChanged<_Sample> open;

  @override
  State<_Examples> createState() => _ExamplesState();
}

// 示例值与视口生命周期分开，切换设备、滚出屏幕和打开详情都能继续操作。
class _SampleValues {
  _Sample destination = _Sample.toggle;
  bool notifications = true;
  bool saved = false;
  bool bookmarked = false;
  double font = 1;
  double continuous = .5;
  int group = 0;
  int radio = 0;
  final query = TextEditingController();
  int order = 0;
  bool titleOnly = false;
  int target = 0;
  bool unknown = false;
  double fraction = 1;
  double damping = FluxMotion.defaultSpatial.dampingRatio;
  double stiffness = FluxMotion.defaultSpatial.stiffness;
}

class _ExamplesState extends State<_Examples> {
  final _values = _SampleValues();

  @override
  void dispose() {
    _values.query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, area) {
      if (widget.sample == _Sample.selection) {
        return GallerySelection(
          enabled: widget.mode == _Mode.normal,
          loading: widget.mode == _Mode.loading,
        );
      }
      if (widget.sample == _Sample.excerpt) {
        return GalleryExcerpt(
          enabled: widget.mode == _Mode.normal,
          loading: widget.mode == _Mode.loading,
        );
      }
      if (widget.sample == _Sample.comparison) {
        return GalleryComparison(
          enabled: widget.mode == _Mode.normal,
          loading: widget.mode == _Mode.loading,
        );
      }
      if (widget.sample == _Sample.adaptive) {
        return _AdaptiveLayout(mode: widget.mode, values: _values);
      }
      final overview = widget.sample == _Sample.overview;
      final items = overview
          ? _Sample.values
                .where(
                  (s) =>
                      s != _Sample.overview &&
                      s != _Sample.comparison &&
                      s != _Sample.selection &&
                      s != _Sample.excerpt,
                )
                .toList()
          : [widget.sample];
      final padding = area.maxWidth < 500 ? 12.0 : 20.0;
      final available = area.maxWidth - 2 * padding;
      final columns = overview
          ? ((available + 14) / 342).floor().clamp(1, 3)
          : 1;
      return ListView.builder(
        key: PageStorageKey(widget.sample),
        primary: false,
        // 加载态会持续播放动画，离开视口的行无需继续调度。
        scrollCacheExtent: const ScrollCacheExtent.pixels(0),
        padding: EdgeInsets.fromLTRB(padding, 10, padding, 10),
        itemCount: (items.length / columns).ceil(),
        itemBuilder: (context, row) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 14,
            children: [
              for (var column = 0; column < columns; column++)
                Expanded(
                  child: switch (items.elementAtOrNull(
                    row * columns + column,
                  )) {
                    final item? => _Demo(
                      key: ValueKey(item),
                      sample: item,
                      values: _values,
                      mode: widget.mode,
                      expand: overview ? () => widget.open(item) : null,
                    ),
                    null => const SizedBox.shrink(),
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// 交互只刷新当前示例，不重建邻项、检查面板或采样栏。
class _Demo extends StatefulWidget {
  const _Demo({
    super.key,
    required this.sample,
    required this.values,
    required this.mode,
    required this.expand,
  });
  final _Sample sample;
  final _Mode mode;
  final _SampleValues values;
  final VoidCallback? expand;

  @override
  State<_Demo> createState() => _DemoState();
}

class _DemoState extends State<_Demo> {
  _SampleValues get data => widget.values;

  bool get _enabled => widget.mode == _Mode.normal;
  bool get _detail => widget.expand == null;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l = Translations.of(context);
    final item = widget.sample;
    final loading = widget.mode == _Mode.loading;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colors.surface,
        borderRadius: theme.shapes.borderRadius(20),
        border: Border.all(color: theme.colors.border.withValues(alpha: .6)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 12, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 5),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (!_detail)
                          Text(
                            item.label(l),
                            style: theme.text.rowTitle.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        Text(
                          item.component,
                          style: theme.text.detail.copyWith(
                            color: theme.colors.secondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!_detail)
                    FluxIconButton(
                      label: '${l.gallery_showDetails} · ${item.label(l)}',
                      onPressed: widget.expand,
                      icon: AppIcon(AppIcons.arrowOut, size: 18),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: _detail ? 204 : 108),
              child: Center(
                child: FluxLoadingSwitcher(
                  loading: loading,
                  identity: loading,
                  delay: Duration.zero,
                  loadingBuilder: (_) => FluxCircularProgress(
                    size: 36,
                    semanticLabel: l.common_loading,
                  ),
                  child: _content(context, l, theme),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _content(BuildContext context, Translations l, FluxThemeData theme) {
    switch (widget.sample) {
      case _Sample.selection:
      case _Sample.excerpt:
      case _Sample.comparison:
      case _Sample.overview:
        throw StateError('总览不作为单个组件展示');
      case _Sample.adaptive:
        return _AdaptiveExample(enabled: _enabled, detail: _detail);
      case _Sample.toggle:
        void update(bool v) => setState(() => data.notifications = v);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FluxSwitchRow(
              title: Text(l.gallery_notifications),
              subtitle: Text(l.gallery_notifyDetail),
              value: data.notifications,
              onChanged: _enabled ? update : null,
            ),
            if (_detail)
              FluxSwitch(
                value: data.notifications,
                onChanged: _enabled ? update : null,
                semanticLabel: l.gallery_notifications,
              ),
          ],
        );
      case _Sample.slider:
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l.appearance_contentFontSize,
                      style: theme.text.body,
                    ),
                  ),
                  Text(
                    _percent(data.font),
                    style: theme.text.label.copyWith(
                      color: theme.colors.selected,
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 64,
                    height: 48,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        'Aa',
                        style: theme.text.title.copyWith(
                          fontSize: 26 * data.font,
                          color: theme.colors.accent,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              FluxSlider(
                value: data.font,
                min: .8,
                max: 1.4,
                divisions: 12,
                formatValue: _percent,
                horizontalPadding: 0,
                semanticLabel: l.appearance_contentFontSize,
                onChanged: _enabled
                    ? (v) => setState(() => data.font = v)
                    : null,
              ),
              if (_detail)
                FluxSliderRow(
                  title: l.gallery_continuous,
                  value: data.continuous,
                  formatValue: _percent,
                  onChanged: _enabled
                      ? (v) => setState(() => data.continuous = v)
                      : null,
                ),
            ],
          ),
        );
      case _Sample.button:
        return Wrap(
          spacing: 8,
          runSpacing: 10,
          alignment: WrapAlignment.center,
          children: [
            FluxButton(
              onPressed: _enabled
                  ? () => setState(() => data.saved = !data.saved)
                  : null,
              child: Text(data.saved ? l.gallery_saved : l.common_save),
            ),
            FluxButton(
              variant: FluxButtonVariant.tonal,
              onPressed: _enabled
                  ? () => setState(() => data.saved = false)
                  : null,
              child: Text(l.common_reset),
            ),
            FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: _enabled
                  ? () => setState(() => data.saved = !data.saved)
                  : null,
              child: Text(l.gallery_toggle),
            ),
            FluxIconButton(
              label: l.nav_bookmarks,
              icon: AppIcon(AppIcons.bookmark),
              selected: data.bookmarked,
              onPressed: _enabled
                  ? () => setState(() => data.bookmarked = !data.bookmarked)
                  : null,
            ),
            if (data.saved)
              Semantics(
                label: l.common_success,
                child: const FluxSuccessIndicator(size: 32),
              ),
          ],
        );
      case _Sample.group:
        final labels = [l.gallery_latest, l.gallery_popular, l.gallery_unread];
        return FluxButtonGroup<int>.connected(
          items: [
            for (final (i, label) in labels.indexed)
              FluxButtonGroupItem(value: i, label: Text(label)),
          ],
          selected: data.group,
          scrollable: true,
          onSelected: _enabled ? (v) => setState(() => data.group = v) : null,
        );
      case _Sample.radio:
        final labels = [
          l.gallery_system,
          l.appearance_modeLight,
          l.appearance_modeDark,
        ];
        return RadioGroup<int>(
          groupValue: data.radio,
          onChanged: (v) {
            if (v != null && _enabled) setState(() => data.radio = v);
          },
          child: FluxListGroup(
            children: [
              for (final (i, title) in labels.indexed)
                FluxRadioRow<int>.choice(
                  value: i,
                  title: Text(title),
                  enabled: _enabled,
                ),
            ],
          ),
        );
      case _Sample.fields:
        final labels = [
          l.search_sortRelevance,
          l.search_sortLatestTopic,
          l.search_sortLikes,
          l.search_sortViews,
        ];
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            FluxTextField(
              controller: data.query,
              enabled: _enabled,
              decoration: FluxInputDecoration(
                labelText: l.search_searchTopics,
                hintText: l.search_emptyHint,
                prefixIcon: AppIcon(AppIcons.search, size: 20),
              ),
            ),
            FluxDropdown<int>(
              isExpanded: true,
              value: data.order,
              items: [
                for (final (i, label) in labels.indexed)
                  FluxDropdownItem(value: i, label: label),
              ],
              enabled: _enabled,
              onChanged: _enabled
                  ? (v) {
                      if (v != null) setState(() => data.order = v);
                    }
                  : null,
            ),
            FluxCheckboxRow(
              value: data.titleOnly,
              title: Text(l.search_titleOnly),
              onChanged: _enabled
                  ? (v) => setState(() => data.titleOnly = v)
                  : null,
            ),
          ],
        );
      case _Sample.progress:
        final progress = data.unknown ? null : data.fraction;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  FluxSpinner(
                    size: 30,
                    progress: progress,
                    semanticLabel: l.gallery_progress,
                  ),
                  const SizedBox(width: 18),
                  FluxCircularProgress(value: progress),
                  const SizedBox(width: 18),
                  Expanded(child: FluxLinearProgress(value: progress)),
                ],
              ),
            ),
            FluxSwitchRow(
              title: Text(l.gallery_indeterminate),
              value: data.unknown,
              onChanged: _enabled
                  ? (v) => setState(() => data.unknown = v)
                  : null,
            ),
            if (_detail)
              FluxSliderRow(
                title: l.gallery_progress,
                value: data.fraction,
                formatValue: _percent,
                onChanged: _enabled && !data.unknown
                    ? (v) => setState(() => data.fraction = v)
                    : null,
              ),
          ],
        );
      case _Sample.spring:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
              child: FluxSelectionMotion(
                index: data.target,
                spring: FluxSpring(
                  dampingRatio: data.damping,
                  stiffness: data.stiffness,
                ).description,
                builder: (_, position, velocity) => Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(height: 4, color: theme.colors.inactiveTrack),
                    Align(
                      alignment: Alignment((position * 2 - 1) * .46, 0),
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          shape: theme.shapes.circle(),
                          color: theme.colors.accent,
                        ),
                        child: const SizedBox.square(dimension: 30),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            FluxButton(
              onPressed: _enabled
                  ? () => setState(() => data.target = 1 - data.target)
                  : null,
              child: Text(l.gallery_replay),
            ),
            if (_detail) ...[
              _ResponseChart(damping: data.damping, stiffness: data.stiffness),
              FluxSliderRow(
                title: l.gallery_damping,
                min: .2,
                max: 1,
                divisions: 16,
                value: data.damping,
                formatValue: (v) => v.toStringAsFixed(2),
                onChanged: _enabled
                    ? (v) => setState(() => data.damping = v)
                    : null,
              ),
              FluxSliderRow(
                title: l.gallery_stiffness,
                min: 100,
                max: 1200,
                divisions: 55,
                value: data.stiffness,
                formatValue: (v) => v.round().toString(),
                onChanged: _enabled
                    ? (v) => setState(() => data.stiffness = v)
                    : null,
              ),
            ],
          ],
        );
    }
  }
}
