part of 'gallery.dart';

enum _Mark {
  bold,
  italic,
  underline;

  String label(Translations l) => switch (this) {
    bold => l.toolPanel_bold,
    italic => l.toolPanel_italic,
    underline => l.editor_shortcutUnderline,
  };
  Object get icon => switch (this) {
    bold => AppIcons.bold,
    italic => AppIcons.italic,
    underline => AppIcons.underline,
  };
  LogicalKeyboardKey get shortcut => switch (this) {
    bold => LogicalKeyboardKey.keyB,
    italic => LogicalKeyboardKey.keyI,
    underline => LogicalKeyboardKey.keyU,
  };
}

enum _SaveAction { preview, restore }

typedef _CardStyle = ({Set<_Mark> marks, bool centered, bool source});
const _originalCard = (marks: {_Mark.bold}, centered: false, source: true);

bool _sameCard(_CardStyle? a, _CardStyle b) =>
    a != null &&
    a.centered == b.centered &&
    a.source == b.source &&
    setEquals(a.marks, b.marks);

/// 操作范围仅限本次示例。保存留一份可恢复的快照，不触碰文件和阅读设置。
class GalleryExcerpt extends StatefulWidget {
  const GalleryExcerpt({super.key, this.enabled = true, this.loading = false});
  final bool enabled, loading;
  @override
  State<GalleryExcerpt> createState() => _GalleryExcerptState();
}

class _GalleryExcerptState extends State<GalleryExcerpt> {
  _CardStyle _value = _originalCard;
  _CardStyle? _saved;
  final _undo = <_CardStyle>[];
  final _redo = <_CardStyle>[];
  bool _preview = false;
  bool get _enabled => widget.enabled && !widget.loading && !_preview;

  void _change({Set<_Mark>? marks, bool? centered, bool? source}) {
    if (!_enabled) return;
    final next = (
      marks: marks ?? _value.marks,
      centered: centered ?? _value.centered,
      source: source ?? _value.source,
    );
    if (_sameCard(_value, next)) return;
    setState(() {
      _undo.add(_value);
      _redo.clear();
      _value = next;
    });
  }

  void _toggle(_Mark mark) {
    final marks = {..._value.marks};
    if (!marks.remove(mark)) marks.add(mark);
    _change(marks: marks);
  }

  void _step(List<_CardStyle> from, List<_CardStyle> to) {
    if (!_enabled || from.isEmpty) return;
    setState(() {
      to.add(_value);
      _value = from.removeLast();
    });
  }

  void _save({bool preview = false}) {
    if (!_enabled) return;
    setState(() {
      _saved = _value;
      _preview = preview;
    });
  }

  void _closePreview() => setState(() => _preview = false);

  @override
  Widget build(BuildContext context) {
    final l = Translations.of(context);
    final theme = FluxTheme.of(context);
    final adaptive = FluxAdaptive.of(context);
    final meta = adaptive.usesMetaKey;
    SingleActivator shortcut(LogicalKeyboardKey key, {bool shift = false}) =>
        SingleActivator(
          key,
          control: !meta,
          meta: meta,
          shift: shift,
          includeRepeats: false,
        );
    return CallbackShortcuts(
      bindings: {
        if (_preview)
          const SingleActivator(LogicalKeyboardKey.escape): _closePreview,
        if (_enabled) ...{
          for (final mark in _Mark.values)
            shortcut(mark.shortcut): () => _toggle(mark),
          shortcut(LogicalKeyboardKey.keyZ): () => _step(_undo, _redo),
          shortcut(LogicalKeyboardKey.keyZ, shift: true): () =>
              _step(_redo, _undo),
          if (!meta)
            shortcut(LogicalKeyboardKey.keyY): () => _step(_redo, _undo),
          shortcut(LogicalKeyboardKey.keyS): _save,
        },
      },
      child: Focus(
        autofocus: true,
        child: ColoredBox(
          color: theme.colors.page,
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, area) {
                final compact = area.maxWidth < 560;
                final toolbarHeight = theme.density.minTarget + 12;
                final top = compact ? 12.0 : 20.0;
                return Stack(
                  children: [
                    Positioned.fill(
                      child: SingleChildScrollView(
                        primary: false,
                        padding: EdgeInsets.fromLTRB(
                          compact ? 16 : 28,
                          top,
                          compact ? 16 : 28,
                          0,
                        ),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: 800,
                              minHeight: math.max(0, area.maxHeight - top),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _header(context, l, theme),
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: math.max(
                                      0,
                                      area.maxHeight -
                                          top -
                                          56 -
                                          toolbarHeight -
                                          36,
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 20,
                                    ),
                                    child: Center(
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 608,
                                        ),
                                        child: _ExcerptCard(style: _value),
                                      ),
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  height: _preview ? 16 : toolbarHeight + 28,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (!_preview)
                      Positioned(
                        left: 12,
                        right: 12,
                        bottom: compact ? 18 : 24,
                        child: Center(child: _toolbar(context, l, adaptive)),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, Translations l, FluxThemeData theme) {
    final saved = _sameCard(_saved, _value);
    final title = Text(
      l.gallery_excerpt,
      style: theme.text.title.copyWith(
        fontSize: 20,
        fontWeight: FontWeight.w700,
      ),
    );
    final save = _preview
        ? FluxButton(
            variant: FluxButtonVariant.tonal,
            onPressed: _closePreview,
            icon: AppIcon(AppIcons.compose, size: 18),
            child: Text(l.gallery_resumeDesign),
          )
        : FluxSplitButton<_SaveAction>(
            onPressed: _enabled ? _save : null,
            menuLabel: l.gallery_saveOptions,
            arrow: AppIcon(AppIcons.chevronDown, size: 20),
            icon: widget.loading
                ? FluxCircularProgress(size: 16, color: theme.colors.disabled)
                : AppIcon(saved ? AppIcons.check : AppIcons.saveFile, size: 18),
            itemBuilder: (_) => [
              FluxMenuItem(
                value: _SaveAction.preview,
                child: _menuLabel(AppIcons.preview, l.gallery_saveAndPreview),
              ),
              FluxMenuItem(
                value: _SaveAction.restore,
                enabled: _saved != null && !saved,
                child: _menuLabel(AppIcons.history, l.gallery_revertSaved),
              ),
            ],
            onSelected: !_enabled
                ? null
                : (action) {
                    if (action == _SaveAction.preview) {
                      _save(preview: true);
                    } else if (_saved case final old?) {
                      _change(
                        marks: old.marks,
                        centered: old.centered,
                        source: old.source,
                      );
                    }
                  },
            child: Text(saved ? l.gallery_saved : l.common_save),
          );
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [title, save],
    );
  }

  Widget _menuLabel(Object icon, String label) => Row(
    children: [
      AppIcon(icon, size: 20),
      const SizedBox(width: 12),
      Flexible(child: Text(label)),
    ],
  );

  Widget _toolbar(BuildContext context, Translations l, FluxAdaptive adaptive) {
    final extent = adaptive.density.minTarget;
    final keyboard = adaptive.input.keyboard;
    final meta = adaptive.usesMetaKey;
    String tip(_Mark mark) => keyboard
        ? '${mark.label(l)}   ${meta ? '⌘' : 'Ctrl+'}${mark.shortcut.keyLabel.toUpperCase()}'
        : mark.label(l);
    final centered = _value.centered;
    return FluxFloatingToolbar(
      moreLabel: l.gallery_moreTools,
      moreIcon: AppIcon(AppIcons.moreHoriz),
      leading: SizedBox(
        width:
            (extent + 2) * _Mark.values.length + 3 * (_Mark.values.length - 1),
        child: FluxMultiButtonGroup<_Mark>(
          selected: _value.marks,
          onChanged: _enabled ? (marks) => _change(marks: marks) : null,
          items: [
            for (final mark in _Mark.values)
              FluxButtonGroupItem(
                value: mark,
                label: FluxTooltip(
                  message: tip(mark),
                  excludeFromSemantics: true,
                  child: Semantics(
                    label: mark.label(l),
                    child: AppIcon(
                      mark.icon,
                      key: ValueKey('mark-${mark.name}'),
                      size: 21,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        FluxToolbarAction(
          label: l.common_undo,
          icon: AppIcon(AppIcons.undoAction),
          onPressed: _enabled && _undo.isNotEmpty
              ? () => _step(_undo, _redo)
              : null,
        ),
        FluxToolbarAction(
          label: l.common_redo,
          icon: AppIcon(AppIcons.redoAction),
          onPressed: _enabled && _redo.isNotEmpty
              ? () => _step(_redo, _undo)
              : null,
        ),
        FluxToolbarAction(
          label: l.table_align_center,
          icon: AppIcon(AppIcons.alignCenter),
          selected: centered,
          onPressed: _enabled ? () => _change(centered: !centered) : null,
        ),
        FluxToolbarAction(
          label: l.gallery_sourceVisible,
          icon: AppIcon(AppIcons.quote),
          selected: _value.source,
          onPressed: _enabled ? () => _change(source: !_value.source) : null,
        ),
        FluxToolbarAction(
          label: l.toolbar_clearFormatting,
          icon: AppIcon(AppIcons.clearFormat),
          onPressed: _enabled && (_value.marks.isNotEmpty || centered)
              ? () => _change(marks: const {}, centered: false)
              : null,
        ),
      ],
    );
  }
}
