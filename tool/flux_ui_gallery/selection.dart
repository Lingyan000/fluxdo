part of 'gallery.dart';

/// 复制组件目录供批量操作演示，置顶、移除和恢复都只影响这份列表。
class GallerySelection extends StatefulWidget {
  const GallerySelection({
    super.key,
    this.enabled = true,
    this.loading = false,
  });
  final bool enabled;
  final bool loading;

  @override
  State<GallerySelection> createState() => _GallerySelectionState();
}

class _GallerySelectionState extends State<GallerySelection> {
  static final _catalog = _Sample.values.where(
    (item) => item.component.isNotEmpty,
  );
  final _items = _catalog.toSet();
  final _selected = {_Sample.excerpt, _Sample.selection};
  final _pinned = <_Sample>{};
  bool _blurred = false;

  bool get _enabled => widget.enabled && !widget.loading;

  void _togglePin() => setState(() {
    if (_selected.every(_pinned.contains)) {
      _pinned.removeAll(_selected);
    } else {
      _pinned.addAll(_selected);
    }
    _selected.clear();
  });

  void _remove() => setState(() {
    _items.removeAll(_selected);
    _pinned.removeAll(_selected);
    _selected.clear();
  });

  @override
  Widget build(BuildContext context) {
    final l = Translations.of(context);
    final selecting = !widget.loading && _selected.isNotEmpty;
    final all = _items.length == _selected.length;
    final unpin = selecting && _selected.every(_pinned.contains);
    return FluxBarTheme(
      data: FluxBarTheme.of(context).copyWith(
        backgroundMode: _blurred
            ? FluxBarBackground.blur
            : FluxBarBackground.gradient,
      ),
      child: FluxScaffold(
        appBar: FluxPageBar(
          automaticallyImplyLeading: false,
          leading: selecting
              ? FluxIconButton(
                  label: l.common_cancel,
                  icon: AppIcon(AppIcons.close),
                  onPressed: _enabled ? () => setState(_selected.clear) : null,
                )
              : null,
          title: Text(
            selecting
                ? l.forumPrefs_selectedCount(_selected.length)
                : l.common_multiSelect,
          ),
          actions: [
            FluxIconButton(
              label: l.appearance_bgBlur,
              icon: AppIcon(AppIcons.blur),
              selected: _blurred,
              onPressed: _enabled
                  ? () => setState(() => _blurred = !_blurred)
                  : null,
            ),
            if (_items.isNotEmpty)
              FluxIconButton(
                label: all ? l.webview_deselectAll : l.webview_selectAll,
                icon: AppIcon(all ? AppIcons.deselect : AppIcons.selectAll),
                onPressed: _enabled
                    ? () => setState(() {
                        if (all) {
                          _selected.clear();
                        } else {
                          _selected.addAll(_items);
                        }
                      })
                    : null,
              ),
          ],
        ),
        floatingToolbar: FluxFloatingToolbar(
          showLabels: true,
          blurred: true,
          visible: selecting,
          moreLabel: l.gallery_moreTools,
          actions: [
            FluxToolbarAction(
              label: unpin ? l.bookmarks_unpin : l.bookmarks_pin,
              icon: AppIcon(unpin ? AppIcons.unpin : AppIcons.pin),
              onPressed: _enabled ? _togglePin : null,
            ),
            FluxToolbarAction(
              label: l.common_remove,
              icon: AppIcon(AppIcons.trash),
              onPressed: _enabled ? _remove : null,
            ),
          ],
        ),
        scrollBody: (top) => Builder(
          builder: (context) {
            final bottom = MediaQuery.paddingOf(context).bottom;
            if (widget.loading || _items.isEmpty) {
              return Padding(
                padding: EdgeInsets.only(top: top, bottom: bottom),
                child: widget.loading
                    ? Center(
                        child: FluxSpinner(semanticLabel: l.common_loading),
                      )
                    : FluxEmptyState(
                        title: l.common_noData,
                        icon: AppIcon(AppIcons.checklist),
                        action: FluxButton(
                          onPressed: _enabled
                              ? () => setState(() => _items.addAll(_catalog))
                              : null,
                          child: Text(l.common_restore),
                        ),
                      ),
              );
            }
            return ListView(
              padding: EdgeInsets.fromLTRB(12, top, 12, bottom),
              children: [
                FluxListGroup(
                  children: [
                    for (final item in [
                      ..._pinned,
                      ..._items.where((item) => !_pinned.contains(item)),
                    ])
                      FluxCheckboxRow(
                        key: ValueKey(item),
                        title: Text(item.label(l)),
                        subtitle: Text(item.component),
                        secondary: AppIcon(
                          _pinned.contains(item) ? AppIcons.pin : item.icon,
                        ),
                        value: _selected.contains(item),
                        onChanged: _enabled
                            ? (checked) => setState(() {
                                if (checked) {
                                  _selected.add(item);
                                } else {
                                  _selected.remove(item);
                                }
                              })
                            : null,
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
