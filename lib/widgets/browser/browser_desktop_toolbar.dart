import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../services/browser_navigation.dart';
import '../../services/browser_tabs.dart';
import '../../utils/responsive.dart';
import 'browser_menu.dart';
import 'browser_toolbar.dart';

/// 桌面窗口的标签和导航各占一行，两行在编辑地址时都能继续操作。
class BrowserDesktopToolbar extends StatelessWidget
    implements PreferredSizeWidget {
  const BrowserDesktopToolbar({
    super.key,
    required this.pages,
    required this.active,
    required this.url,
    required this.title,
    required this.startPage,
    required this.loading,
    required this.progress,
    required this.bookmarked,
    required this.editing,
    required this.addressController,
    required this.addressFocus,
    required this.suggestions,
    required this.onEdit,
    required this.onDismiss,
    required this.onSubmit,
    required this.onReturn,
    required this.onNew,
    required this.onSwitch,
    required this.onClose,
    required this.onBack,
    required this.onForward,
    required this.onReload,
    required this.onHome,
    required this.onBookmark,
    required this.canReopen,
    required this.onMenuSelected,
    required this.returnLabel,
    required this.onReorder,
    required this.onTabMenu,
  });
  final List<BrowserTabSession> pages;
  final BrowserTabSession active;
  final String url, title;
  final bool startPage, loading, bookmarked, editing;
  final double progress;
  final TextEditingController addressController;
  final FocusNode addressFocus;
  final Widget? suggestions;
  final VoidCallback onEdit,
      onDismiss,
      onReturn,
      onNew,
      onHome,
      onReload,
      onBookmark;
  final VoidCallback? onBack, onForward;
  final ValueChanged<String> onSubmit;
  final ValueChanged<BrowserTabSession> onSwitch, onClose;
  final bool canReopen;
  final ValueChanged<String> onMenuSelected;
  final String returnLabel;
  final void Function(BrowserTabSession, BrowserTabSession) onReorder;
  final void Function(BrowserTabSession, Offset) onTabMenu;

  @override
  Size get preferredSize => const Size.fromHeight(94);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    String label(BrowserTabSession page) {
      final current = page == active;
      if (current ? startPage : page.isStartPage) return l10n.webview_startPage;
      final name = current ? title : page.title;
      final location = current ? url : page.url;
      if (name.isNotEmpty) return name;
      final host = browserDisplayHost(location);
      return host.isEmpty ? l10n.webview_newPage : host;
    }

    return Material(
      key: const ValueKey('browser-desktop-toolbar'),
      color: colors.surface,
      child: SafeArea(
        bottom: false,
        child: TopBarIconScope(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final roomy = bounds.maxWidth >= Breakpoints.mobile;
              return Column(
                children: [
                  ColoredBox(
                    color: colors.surfaceContainerLow,
                    child: SizedBox(
                      height: 42,
                      child: Row(
                        children: [
                          const SizedBox(width: 6),
                          if (roomy)
                            TextButton.icon(
                              key: const ValueKey('browser-desktop-return'),
                              onPressed: onReturn,
                              icon: const Icon(
                                Symbols.keyboard_backspace_rounded,
                                size: 18,
                              ),
                              label: Text(returnLabel),
                            )
                          else
                            _button(
                              returnLabel,
                              Symbols.keyboard_backspace_rounded,
                              onReturn,
                              key: const ValueKey('browser-desktop-return'),
                            ),
                          const SizedBox(width: 4),
                          VerticalDivider(
                            width: 1,
                            indent: 11,
                            endIndent: 11,
                            color: colors.outlineVariant,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: _DesktopTabs(
                              pages: pages,
                              active: active,
                              label: label,
                              activeIsStart: startPage,
                              onSelect: onSwitch,
                              onClose: onClose,
                              onNew: onNew,
                              onReorder: onReorder,
                              onMenu: onTabMenu,
                            ),
                          ),
                          SwipeDismissiblePopupMenuButton<BrowserTabSession>(
                            key: const ValueKey('browser-tabs-button'),
                            tooltip: l10n.webview_openPages,
                            position: PopupMenuPosition.under,
                            icon: const Icon(
                              Symbols.expand_more_rounded,
                              size: 20,
                            ),
                            onSelected: onSwitch,
                            itemBuilder: (_) => [
                              for (final page in pages)
                                CheckedPopupMenuItem(
                                  value: page,
                                  checked: page == active,
                                  child: Text(
                                    label(page),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: [
                          _button(
                            l10n.webview_goBack,
                            Symbols.arrow_back_rounded,
                            onBack,
                          ),
                          _button(
                            l10n.webview_goForward,
                            Symbols.arrow_forward_rounded,
                            onForward,
                          ),
                          _button(
                            loading
                                ? l10n.webview_stopLoading
                                : l10n.common_refresh,
                            loading
                                ? Symbols.close_rounded
                                : Symbols.refresh_rounded,
                            startPage ? null : onReload,
                          ),
                          if (roomy)
                            _button(
                              l10n.webview_startPage,
                              Symbols.home_rounded,
                              onHome,
                            ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: _DesktopAddress(
                              editing: editing,
                              startPage: startPage,
                              url: url,
                              controller: addressController,
                              focus: addressFocus,
                              suggestions: suggestions,
                              onEdit: onEdit,
                              onDismiss: onDismiss,
                              onSubmit: onSubmit,
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (roomy)
                            _button(
                              bookmarked
                                  ? l10n.webview_removeBookmark
                                  : l10n.webview_addBookmark,
                              bookmarked
                                  ? Symbols.star_rounded
                                  : Symbols.star_outline_rounded,
                              startPage ? null : onBookmark,
                            ),
                          SizedBox.square(
                            dimension: 36,
                            child: SwipeDismissiblePopupMenuButton<String>(
                              key: const ValueKey('browser-menu'),
                              tooltip: l10n.common_more,
                              icon: const Icon(
                                Symbols.more_horiz_rounded,
                                size: 19,
                              ),
                              padding: EdgeInsets.zero,
                              position: PopupMenuPosition.under,
                              onOpened: editing ? onDismiss : null,
                              itemBuilder: (context) => browserToolMenuEntries(
                                context,
                                hasPage: !startPage,
                                bookmarked: bookmarked,
                                canReopen: canReopen,
                              ),
                              onSelected: onMenuSelected,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 2,
                    child: loading && !startPage
                        ? LinearProgressIndicator(
                            value: progress.clamp(0.0, 1.0),
                            minHeight: 2,
                          )
                        : const Divider(height: 1, thickness: 1),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  static Widget _button(
    String label,
    IconData icon,
    VoidCallback? action, {
    Key? key,
  }) => IconButton(
    key: key,
    tooltip: label,
    onPressed: action,
    constraints: const BoxConstraints.tightFor(width: 36, height: 36),
    padding: EdgeInsets.zero,
    icon: Icon(icon, size: 19),
  );
}

class _DesktopTabs extends StatefulWidget {
  const _DesktopTabs({
    required this.pages,
    required this.active,
    required this.label,
    required this.activeIsStart,
    required this.onSelect,
    required this.onClose,
    required this.onNew,
    required this.onReorder,
    required this.onMenu,
  });
  final List<BrowserTabSession> pages;
  final BrowserTabSession active;
  final bool activeIsStart;
  final String Function(BrowserTabSession) label;
  final ValueChanged<BrowserTabSession> onSelect, onClose;
  final VoidCallback onNew;
  final void Function(BrowserTabSession, BrowserTabSession) onReorder;
  final void Function(BrowserTabSession, Offset) onMenu;

  @override
  State<_DesktopTabs> createState() => _DesktopTabsState();
}

class _DesktopTabsState extends State<_DesktopTabs> {
  final _scroll = ScrollController();
  (double, double, int)? _layout;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal(double extent, double width, int index) {
    final layout = (extent, width, index);
    if (_layout == layout || index < 0) return;
    _layout = layout;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || layout != _layout) return;
      final position = _scroll.position;
      final left = index * extent;
      final offset = position.pixels.clamp(
        math.max(0.0, left + extent - position.viewportDimension),
        left,
      );
      if (offset != position.pixels) {
        _scroll.jumpTo(offset.clamp(0.0, position.maxScrollExtent).toDouble());
      }
    });
  }

  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        !_scroll.hasClients ||
        event.scrollDelta.dy == 0) {
      return;
    }
    final offset = (_scroll.offset + event.scrollDelta.dy).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    if (offset == _scroll.offset) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (_) => _scroll.jumpTo(offset),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final colors = Theme.of(context).colorScheme;
      final viewport = math.max(0.0, bounds.maxWidth - 36);
      final extent = math.min(
        viewport,
        (viewport / math.max(1, widget.pages.length)).clamp(132.0, 214.0),
      );
      _reveal(extent, viewport, widget.pages.indexOf(widget.active));
      return Row(
        children: [
          SizedBox(
            width: math.min(viewport, extent * widget.pages.length),
            child: Listener(
              onPointerSignal: _onWheel,
              child: ReorderableListView.builder(
                key: const PageStorageKey('browser-desktop-tab-strip'),
                scrollDirection: Axis.horizontal,
                scrollController: _scroll,
                padding: EdgeInsets.zero,
                buildDefaultDragHandles: false,
                itemExtent: extent,
                itemCount: widget.pages.length,
                onReorderItem: (from, to) =>
                    widget.onReorder(widget.pages[from], widget.pages[to]),
                itemBuilder: (context, index) {
                  final tab = widget.pages[index];
                  return Padding(
                    key: ObjectKey(tab),
                    padding: const EdgeInsetsDirectional.only(end: 3, top: 3),
                    child: Semantics(
                      selected: tab == widget.active,
                      child: Material(
                        color: tab == widget.active
                            ? colors.surface
                            : colors.surfaceContainerLow,
                        borderRadius: context.shapes.borderRadius(9),
                        child: GestureDetector(
                          onTertiaryTapUp: (_) => widget.onClose(tab),
                          onSecondaryTapUp: (details) =>
                              widget.onMenu(tab, details.globalPosition),
                          child: Row(
                            children: [
                              Expanded(
                                child: ReorderableDragStartListener(
                                  index: index,
                                  child: InkWell(
                                    borderRadius: context.shapes.borderRadius(
                                      9,
                                    ),
                                    onTap: () => widget.onSelect(tab),
                                    child: Row(
                                      children: [
                                        const SizedBox(width: 10),
                                        Icon(
                                          (tab == widget.active
                                                  ? widget.activeIsStart
                                                  : tab.isStartPage)
                                              ? Symbols.explore_rounded
                                              : Symbols.language_rounded,
                                          size: 16,
                                          color: tab == widget.active
                                              ? context.emphasis.selected
                                              : colors.onSurfaceVariant,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Tooltip(
                                            message: widget.label(tab),
                                            child: Text(
                                              widget.label(tab),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .labelLarge,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: context.l10n.webview_closeNamedPage(
                                  widget.label(tab),
                                ),
                                onPressed: () => widget.onClose(tab),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                  width: 30,
                                  height: 32,
                                ),
                                icon: const Icon(
                                  Symbols.close_rounded,
                                  size: 15,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          BrowserDesktopToolbar._button(
            context.l10n.webview_newPage,
            Symbols.add_rounded,
            widget.onNew,
            key: const ValueKey('browser-desktop-new'),
          ),
        ],
      );
    },
  );
}

class _DesktopAddress extends StatefulWidget {
  const _DesktopAddress({
    required this.editing,
    required this.startPage,
    required this.url,
    required this.controller,
    required this.focus,
    required this.suggestions,
    required this.onEdit,
    required this.onDismiss,
    required this.onSubmit,
  });
  final bool editing, startPage;
  final String url;
  final TextEditingController controller;
  final FocusNode focus;
  final Widget? suggestions;
  final VoidCallback onEdit, onDismiss;
  final ValueChanged<String> onSubmit;
  @override
  State<_DesktopAddress> createState() => _DesktopAddressState();
}

class _DesktopAddressState extends State<_DesktopAddress> {
  final _overlay = OverlayPortalController();

  @override
  void initState() {
    super.initState();
    if (widget.suggestions != null) _overlay.show();
  }

  @override
  void didUpdateWidget(covariant _DesktopAddress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.suggestions == null) == (widget.suggestions == null)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.suggestions != null) {
        _overlay.show();
      } else {
        _overlay.hide();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TapRegion(
      groupId: widget.focus,
      onTapOutside: widget.editing ? (_) => widget.onDismiss() : null,
      child: OverlayPortal.overlayChildLayoutBuilder(
        controller: _overlay,
        overlayChildBuilder: (context, info) {
          final suggestions = widget.suggestions;
          if (suggestions == null ||
              info.childPaintTransform.determinant() == 0) {
            return const SizedBox.shrink();
          }
          final rect = MatrixUtils.transformRect(
            info.childPaintTransform,
            Offset.zero & info.childSize,
          );
          final top = rect.bottom + 5;
          final height = math.min(
            420.0,
            info.overlaySize.height -
                MediaQuery.viewInsetsOf(context).bottom -
                top -
                8,
          );
          if (height <= 0) return const SizedBox.shrink();
          return Stack(
            children: [
              Positioned(
                left: rect.left,
                top: top,
                width: rect.width,
                child: TapRegion(
                  groupId: widget.focus,
                  child: TextFieldTapRegion(
                    child: Material(
                      key: const ValueKey('browser-desktop-suggestions'),
                      elevation: 5,
                      borderRadius: context.shapes.borderRadius(12),
                      clipBehavior: Clip.antiAlias,
                      color: theme.colorScheme.surfaceContainerLow,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: height),
                        child: suggestions,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
        child: SizedBox(
          height: 36,
          child: InputFieldShell(
            key: const ValueKey('browser-address-capsule'),
            radius: 10,
            color: theme.colorScheme.surfaceContainerLow,
            child: widget.editing
                ? BrowserAddressInput(
                    compact: true,
                    controller: widget.controller,
                    focus: widget.focus,
                    onSubmit: widget.onSubmit,
                    onTap: widget.onEdit,
                  )
                : InkWell(
                    key: const ValueKey('browser-address-display'),
                    mouseCursor: SystemMouseCursors.text,
                    onTap: widget.onEdit,
                    borderRadius: context.shapes.borderRadius(10),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          Icon(
                            widget.startPage
                                ? Symbols.search_rounded
                                : Uri.tryParse(widget.url)?.scheme == 'https'
                                ? Symbols.lock_rounded
                                : Symbols.info_rounded,
                            size: 16,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              widget.startPage
                                  ? context.l10n.webview_addressHint
                                  : widget.url,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
