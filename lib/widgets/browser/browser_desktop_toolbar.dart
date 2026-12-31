import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../services/browser_tabs.dart';
import '../../utils/responsive.dart';
import '../../utils/dialog_utils.dart';
import '../search/inline_search_bar.dart';
import 'browser_layout.dart';
import 'browser_menu.dart';
import 'browser_page_preview.dart';
import 'browser_site_row.dart';
import 'browser_toolbar.dart';

/// 桌面窗口的标签和导航各占一行，两行在编辑地址时都能继续操作。
class BrowserDesktopToolbar extends StatelessWidget
    implements PreferredSizeWidget {
  const BrowserDesktopToolbar({
    super.key,
    required this.layout,
    required this.vertical,
    required this.onLayoutChanged,
    required this.onRecentlyClosed,
    required this.closedPages,
    required this.onReopen,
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
  final BrowserTabLayout layout;
  final bool vertical;
  final VoidCallback onLayoutChanged, onRecentlyClosed;
  final List<BrowserTabSession> closedPages;
  final ValueChanged<BrowserTabSession> onReopen;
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

  static const _tabHeight = 44.0;

  @override
  Size get preferredSize => Size.fromHeight(52 + (vertical ? 0 : _tabHeight));

  String _label(BuildContext context, BrowserTabSession page) {
    final current = page == active;
    return browserTabLabel(
      context,
      startPage: current ? startPage : page.isStartPage,
      title: current ? title : page.title,
      url: current ? url : page.url,
    );
  }

  Widget _orientation(BuildContext context) => _button(
    vertical
        ? context.l10n.webview_horizontalTabs
        : context.l10n.webview_verticalTabs,
    vertical ? AppIcons.tabs : AppIcons.columns,
    () {
      layout.vertical = !vertical;
      onLayoutChanged();
    },
    key: const ValueKey('browser-tab-orientation'),
  );

  Widget _tabs(BuildContext context, {bool collapsed = false}) => _DesktopTabs(
    vertical: vertical,
    collapsed: collapsed,
    pages: pages,
    active: active,
    label: (tab) => _label(context, tab),
    activeIsStart: startPage,
    activeUrl: url,
    onSelect: onSwitch,
    onClose: onClose,
    onNew: onNew,
    onReorder: onReorder,
    onMenu: onTabMenu,
  );

  Widget _picker(BuildContext context) => SizedBox.square(
    dimension: FluxDensity.compact.minTarget,
    child: FluxMenuButton<BrowserTabSession>(
      key: const ValueKey('browser-tabs-button'),
      tooltip: context.l10n.webview_openPages,
      position: FluxMenuPosition.under,
      padding: EdgeInsets.zero,
      icon: AppIcon(AppIcons.chevronDown, size: 18),
      onOpened: editing ? onDismiss : null,
      onSelected: (tab) =>
          closedPages.contains(tab) ? onReopen(tab) : onSwitch(tab),
      itemBuilder: (_) => [
        FluxMenuItem<BrowserTabSession>(
          onTap: () => onMenuSelected('search_tabs'),
          child: Text(context.l10n.webview_searchTabs),
        ),
        const FluxMenuDivider(),
        for (final page in pages)
          FluxCheckedMenuItem(
            value: page,
            checked: page == active,
            child: Text(
              _label(context, page),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        if (closedPages.isNotEmpty) ...[
          const FluxMenuDivider(),
          FluxMenuItem<BrowserTabSession>(
            onTap: onRecentlyClosed,
            child: Text(context.l10n.webview_recentlyClosed),
          ),
          for (final page in closedPages.take(3))
            FluxMenuItem(
              value: page,
              child: Text(
                _label(context, page),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ],
    ),
  );

  static const _minSidebarWidth = 172.0;
  double _sidebarLimit(BuildContext context) =>
      math.min(360.0, MediaQuery.sizeOf(context).width - 420);
  bool _compactSidebar(BuildContext context) =>
      layout.collapsed || _sidebarLimit(context) < _minSidebarWidth;

  // 两种布局始终用相同的网页宿主。侧栏占用实际宽度，网页从直边开始，不叠加圆角蒙版。
  Widget frame(BuildContext context, Widget child) {
    final maxWidth = _sidebarLimit(context);
    final collapsed = _compactSidebar(context);
    final sidebarWidth = collapsed
        ? 54.0
        : layout.sidebarWidth.clamp(_minSidebarWidth, maxWidth);
    final colors = FluxTheme.of(context).colorScheme;
    final l10n = context.l10n;
    return Row(
      children: [
        if (!vertical)
          const SizedBox.shrink()
        else
          SizedBox(
            key: const ValueKey('browser-sidebar'),
            width: sidebarWidth,
            child: ColoredBox(
              color: colors.surfaceContainerLow,
              child: SafeArea(
                right: false,
                child: Stack(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 8,
                      ),
                      child: Column(
                        children: [
                          if (collapsed)
                            _orientation(context)
                          else
                            Row(
                              children: [
                                _orientation(context),
                                _picker(context),
                                const Spacer(),
                                _button(
                                  l10n.webview_collapseTabs,
                                  AppIcons.chevronLeft,
                                  () {
                                    layout.collapsed = true;
                                    onLayoutChanged();
                                  },
                                  key: const ValueKey(
                                    'browser-sidebar-collapse',
                                  ),
                                ),
                              ],
                            ),
                          const SizedBox(height: 8),
                          Expanded(child: _tabs(context, collapsed: collapsed)),
                          if (collapsed && maxWidth >= _minSidebarWidth)
                            _button(
                              l10n.webview_expandTabs,
                              AppIcons.chevronRight,
                              () {
                                layout.collapsed = false;
                                onLayoutChanged();
                              },
                              key: const ValueKey('browser-sidebar-collapse'),
                            ),
                          if (collapsed)
                            _button(
                              l10n.webview_recentlyClosed,
                              AppIcons.reopenTab,
                              onRecentlyClosed,
                            )
                          else
                            FluxListRow(
                              dense: true,
                              leading: AppIcon(AppIcons.reopenTab, size: 18),
                              title: Text(
                                l10n.webview_recentlyClosed,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: onRecentlyClosed,
                            ),
                        ],
                      ),
                    ),
                    if (!collapsed)
                      Positioned(
                        right: 0,
                        top: 0,
                        bottom: 0,
                        width: 6,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          child: GestureDetector(
                            key: const ValueKey('browser-sidebar-resize'),
                            behavior: HitTestBehavior.opaque,
                            onPanEnd: (_) => layout.saveWidth(),
                            onPanUpdate: (details) {
                              layout.sidebarWidth =
                                  (layout.sidebarWidth.clamp(
                                            _minSidebarWidth,
                                            maxWidth,
                                          ) +
                                          details.delta.dx)
                                      .clamp(_minSidebarWidth, maxWidth);
                              onLayoutChanged();
                            },
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        Expanded(child: child),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colorScheme;
    return FluxBarSurface(
      mode: FluxBarBackground.solid,
      key: const ValueKey('browser-desktop-toolbar'),
      color: colors.surface,
      child: SafeArea(
        bottom: false,
        child: FluxBarActions(
          child: Column(
            children: [
              if (!vertical)
                Container(
                  height: _tabHeight,
                  color: colors.surfaceContainerLow,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      children: [
                        const SizedBox(width: 6),
                        if (MediaQuery.sizeOf(context).width >=
                            browserSidebarMinWindowWidth)
                          _orientation(context),
                        _picker(context),
                        const SizedBox(width: 6),
                        Expanded(child: _tabs(context)),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: LayoutBuilder(builder: _navigation),
              ),
              SizedBox(
                height: 2,
                child: loading && !startPage
                    ? FluxLinearProgress(
                        value: progress.clamp(0.0, 1.0),
                        minHeight: 2,
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _navigation(BuildContext context, BoxConstraints bounds) {
    final l10n = context.l10n;
    final roomy = bounds.maxWidth >= Breakpoints.mobile;
    final showReturn =
        bounds.maxWidth >= 860 &&
        MediaQuery.textScalerOf(context).scale(14) < 21;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          _button(l10n.webview_goBack, AppIcons.back, onBack),
          if (bounds.maxWidth >= 384)
            _button(l10n.webview_goForward, AppIcons.forward, onForward),
          _button(
            loading ? l10n.webview_stopLoading : l10n.common_refresh,
            loading ? AppIcons.close : AppIcons.reload,
            startPage ? null : onReload,
          ),
          if (roomy)
            _button(
              l10n.webview_startPage,
              AppIcons.home,
              onHome,
              fill: startPage ? 1 : 0,
            ),
          const SizedBox(width: 6),
          Expanded(
            key: const ValueKey('browser-desktop-address-slot'),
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
              trailing: !roomy || startPage
                  ? null
                  : _button(
                      bookmarked
                          ? l10n.webview_removeBookmark
                          : l10n.webview_addBookmark,
                      AppIcons.star,
                      onBookmark,
                      fill: bookmarked ? 1 : 0,
                    ),
            ),
          ),
          const SizedBox(width: 6),
          if (roomy && !startPage)
            _button(
              l10n.webview_openExternal,
              AppIcons.openInNew,
              () => onMenuSelected('open_external'),
            ),
          if (vertical && _compactSidebar(context)) _picker(context),
          SizedBox.square(
            dimension: FluxDensity.compact.minTarget,
            child: FluxMenuButton<String>(
              key: const ValueKey('browser-menu'),
              tooltip: l10n.common_more,
              icon: AppIcon(AppIcons.moreVert, size: 19),
              padding: EdgeInsets.zero,
              position: FluxMenuPosition.under,
              onOpened: editing ? onDismiss : null,
              itemBuilder: (context) => browserToolMenuEntries(
                context,
                hasPage: !startPage,
                bookmarked: bookmarked,
                canReopen: canReopen,
                showForward: bounds.maxWidth < 384 && onForward != null,
              ),
              onSelected: onMenuSelected,
            ),
          ),
          if (showReturn)
            FluxButton(
              variant: FluxButtonVariant.plain,
              key: const ValueKey('browser-desktop-return'),
              onPressed: onReturn,
              icon: AppIcon(AppIcons.returnToSource, size: 18),
              child: Text(returnLabel),
            )
          else
            _button(
              returnLabel,
              AppIcons.returnToSource,
              onReturn,
              key: const ValueKey('browser-desktop-return'),
            ),
        ],
      ),
    );
  }

  static Widget _button(
    String label,
    AppIconSpec icon,
    VoidCallback? action, {
    Key? key,
    double? fill,
  }) => FluxIconButton(
    key: key,
    label: label,
    onPressed: action,
    constraints: BoxConstraints.tightFor(
      width: FluxDensity.compact.minTarget,
      height: FluxDensity.compact.minTarget,
    ),
    padding: EdgeInsets.zero,
    icon: AppIcon(icon, size: 19, fill: fill),
  );
}

class _DesktopTabs extends StatefulWidget {
  const _DesktopTabs({
    required this.vertical,
    required this.collapsed,
    required this.pages,
    required this.active,
    required this.label,
    required this.activeIsStart,
    required this.activeUrl,
    required this.onSelect,
    required this.onClose,
    required this.onNew,
    required this.onReorder,
    required this.onMenu,
  });
  final List<BrowserTabSession> pages;
  final BrowserTabSession active;
  final bool activeIsStart, vertical, collapsed;
  final String activeUrl;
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
  (double, double, double)? _layout;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal(double start, double end, double viewport) {
    final layout = (start, end, viewport);
    if (_layout == layout) return;
    _layout = layout;
    void reveal(Duration _) {
      if (!mounted || !_scroll.hasClients || layout != _layout) return;
      final position = _scroll.position;
      final offset = position.pixels.clamp(
        math.min(start, math.max(0.0, end - position.viewportDimension)),
        start,
      );
      final next = offset.clamp(0.0, position.maxScrollExtent).toDouble();
      if ((next - position.pixels).abs() < .01) return;
      _scroll.jumpTo(next);
      // 固定标签宽度不同，长列表首次布局只能估算总长。末项进入布局后再校准。
      if (next < offset) {
        WidgetsBinding.instance.addPostFrameCallback(reveal);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback(reveal);
  }

  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        !_scroll.hasClients ||
        HardwareKeyboard.instance.isControlPressed ||
        event.scrollDelta.dy.abs() <= event.scrollDelta.dx.abs()) {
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

  void _scrollTabs(int direction) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final target =
        (position.pixels + direction * position.viewportDimension * .8).clamp(
          0.0,
          position.maxScrollExtent,
        );
    if (isReducedMotionEnabled(context)) {
      _scroll.jumpTo(target);
    } else {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final colors = FluxTheme.of(context).colorScheme;
      final vertical = widget.vertical;
      final collapsed = widget.collapsed;
      final newExtent = vertical && collapsed
          ? FluxSpacing.touchTarget
          : FluxDensity.compact.minTarget;
      const arrows = 2 * FluxSpacing.touchTarget;
      final available = math.max(
        0.0,
        (vertical ? bounds.maxHeight : bounds.maxWidth) - newExtent,
      );
      // 起端预留外弧，末端外弧画进新建按钮的留白，不再重复占位。
      final lip = vertical ? 0.0 : context.shapes.resolve(10).clamp(0.0, 18.0);
      final count = widget.pages.length;
      final pinned = vertical
          ? 0
          : widget.pages.takeWhile((tab) => tab.pinned).length;
      const pinExtent = 44.0;
      final free = available - lip - pinned * pinExtent;
      final overflow =
          !vertical &&
          available >= arrows + 132 + lip &&
          free < (count - pinned) * 132;
      final viewport = overflow ? available - arrows : available;
      final extent = vertical
          ? 42.0
          : math.min(
              math.max(1.0, viewport - lip),
              (free / math.max(1, count - pinned)).clamp(132.0, 214.0),
            );
      double offset(int i) =>
          math.min(i, pinned) * pinExtent + math.max(0, i - pinned) * extent;
      final content = offset(count) + lip;
      final length = math.min(viewport, content);
      final active = widget.pages.indexOf(widget.active);
      if (active >= 0) {
        _reveal(
          offset(active),
          math.min(content, offset(active + 1) + 2 * lip),
          length,
        );
      }
      return Flex(
        direction: vertical ? Axis.vertical : Axis.horizontal,
        children: [
          SizedBox(
            width: vertical ? null : length,
            height: vertical ? length : null,
            child: _tabViewport(
              lip: lip,
              content: content,
              child: ReorderableList(
                key: PageStorageKey(
                  vertical
                      ? 'browser-desktop-tabs-vertical'
                      : 'browser-desktop-tab-strip',
                ),
                scrollDirection: vertical ? Axis.vertical : Axis.horizontal,
                controller: _scroll,
                padding: EdgeInsetsDirectional.only(start: lip),
                clipBehavior: vertical ? Clip.hardEdge : Clip.none,
                itemExtent: pinned == 0 ? extent : null,
                itemExtentBuilder: pinned == 0
                    ? null
                    : (i, _) => i >= count
                          ? null
                          : i < pinned
                          ? pinExtent
                          : extent,
                itemCount: widget.pages.length,
                onReorderItem: (from, to) =>
                    widget.onReorder(widget.pages[from], widget.pages[to]),
                itemBuilder: (context, index) {
                  final tab = widget.pages[index];
                  final current = tab == widget.active;
                  final start = current
                      ? widget.activeIsStart
                      : tab.isStartPage;
                  final rounded = context.shapes.borderRadius(11);
                  final narrow =
                      collapsed || index < pinned || (!vertical && extent < 96);
                  final url = current ? widget.activeUrl : tab.url;
                  final color = current
                      ? context.emphasis.selected
                      : colors.onSurfaceVariant;
                  final icon = narrow && !start
                      ? BrowserSiteMark(url: url, small: true)
                      : start || tab.pinned
                      ? AppIcon(
                          tab.pinned && !narrow
                              ? AppIcons.pin
                              : AppIcons.compass,
                          size: collapsed ? 20 : 16,
                          fill: tab.pinned ? 1 : 0,
                          color: color,
                        )
                      : BrowserSiteIcon(url: url, size: 16, color: color);
                  final title = widget.label(tab);
                  return Padding(
                    key: ObjectKey(tab),
                    padding: vertical
                        ? const EdgeInsets.symmetric(vertical: 2)
                        : EdgeInsets.zero,
                    child: Semantics(
                      selected: current,
                      child: _TabSurface(
                        vertical: vertical,
                        current: current,
                        lip: lip,
                        child: GestureDetector(
                          onTertiaryTapUp: (_) => widget.onClose(tab),
                          onSecondaryTapUp: (details) =>
                              widget.onMenu(tab, details.globalPosition),
                          child: Padding(
                            padding: vertical
                                ? EdgeInsets.zero
                                : const EdgeInsets.symmetric(
                                    horizontal: 2,
                                    vertical: 3,
                                  ),
                            child: FluxPressable(
                              borderRadius: rounded,
                              hoverColor: current
                                  ? FluxSwatches.transparent
                                  : null,
                              pressedColor: current
                                  ? FluxSwatches.transparent
                                  : null,
                              onTap: () => widget.onSelect(tab),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: ReorderableDragStartListener(
                                      index: index,
                                      child: _TabHover(
                                        page: tab,
                                        title: title,
                                        vertical: vertical,
                                        child: Center(
                                          child: narrow
                                              ? icon
                                              : Row(
                                                  children: [
                                                    const SizedBox(width: 12),
                                                    icon,
                                                    const SizedBox(width: 8),
                                                    Expanded(
                                                      child: Text(
                                                        title,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: FluxTheme.of(context)
                                                            .textTheme
                                                            .labelLarge
                                                            ?.copyWith(
                                                              color: current
                                                                  ? colors
                                                                        .onSurface
                                                                  : colors
                                                                        .onSurfaceVariant,
                                                              fontWeight:
                                                                  current
                                                                  ? FontWeight
                                                                        .w600
                                                                  : FontWeight
                                                                        .w400,
                                                            ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (!narrow)
                                    FluxIconButton(
                                      label: context.l10n
                                          .webview_closeNamedPage(title),
                                      onPressed: () => widget.onClose(tab),
                                      padding: EdgeInsets.zero,
                                      constraints:
                                          const BoxConstraints.tightFor(
                                            width: 30,
                                            height: 32,
                                          ),
                                      icon: AppIcon(AppIcons.close, size: 15),
                                    ),
                                  if (!vertical &&
                                      !current &&
                                      index + 1 < widget.pages.length &&
                                      widget.pages[index + 1] != widget.active)
                                    const FluxDivider.vertical(
                                      width: 1,
                                      indent: 11,
                                      endIndent: 11,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          if (vertical && !collapsed)
            SizedBox(
              height: newExtent,
              child: FluxListRow(
                key: const ValueKey('browser-desktop-new'),
                dense: true,
                leading: AppIcon(AppIcons.add, size: 18),
                title: Text(
                  context.l10n.webview_newPage,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
                onTap: widget.onNew,
              ),
            )
          else if (vertical)
            BrowserDesktopToolbar._button(
              context.l10n.webview_newPage,
              AppIcons.add,
              widget.onNew,
              key: const ValueKey('browser-desktop-new'),
            )
          else
            SizedBox(
              width: newExtent,
              child: FluxIconButton(
                key: const ValueKey('browser-desktop-new'),
                label: context.l10n.webview_newPage,
                onPressed: widget.onNew,
                constraints: const BoxConstraints.tightFor(
                  width: 28,
                  height: 28,
                ),
                padding: EdgeInsets.zero,
                icon: AppIcon(AppIcons.add, size: 16),
              ),
            ),
          if (overflow)
            ListenableBuilder(
              listenable: _scroll,
              builder: (context, _) {
                final pixels = _scroll.hasClients ? _scroll.offset : 0.0;
                return Row(
                  children: [
                    BrowserDesktopToolbar._button(
                      context.l10n.webview_scrollTabsLeft,
                      AppIcons.chevronLeft,
                      pixels > .5 ? () => _scrollTabs(-1) : null,
                      key: const ValueKey('browser-scroll-tabs-left'),
                    ),
                    BrowserDesktopToolbar._button(
                      context.l10n.webview_scrollTabsRight,
                      AppIcons.chevronRight,
                      pixels < content - length - .5
                          ? () => _scrollTabs(1)
                          : null,
                      key: const ValueKey('browser-scroll-tabs-right'),
                    ),
                  ],
                );
              },
            ),
        ],
      );
    },
  );

  Widget _tabViewport({
    required double lip,
    required double content,
    required Widget child,
  }) {
    if (widget.vertical) return child;
    return Listener(
      onPointerSignal: _onWheel,
      child: ClipRect(
        clipper: _TabStripClip(
          _scroll,
          content,
          lip,
          Directionality.of(context),
        ),
        child: child,
      ),
    );
  }
}

/// 只在滚到末尾时露出最后一枚标签的外弧，滚动过程中不让标签侵入新建按钮。
class _TabStripClip extends CustomClipper<Rect> {
  _TabStripClip(this.scroll, this.content, this.lip, this.direction)
    : super(reclip: scroll);

  final ScrollController scroll;
  final double content, lip;
  final TextDirection direction;

  @override
  Rect getClip(Size size) {
    final offset = scroll.hasClients ? scroll.offset : 0.0;
    final extra = content - offset <= size.width + .01 ? lip : 0.0;
    return Rect.fromLTWH(
      direction == TextDirection.rtl ? -extra : 0,
      0,
      size.width + extra,
      size.height,
    );
  }

  @override
  bool shouldReclip(_TabStripClip oldClipper) =>
      scroll != oldClipper.scroll ||
      content != oldClipper.content ||
      lip != oldClipper.lip ||
      direction != oldClipper.direction;
}

/// 横排标签的两段外弧只参与绘制，点击、拖排仍以各自标签的范围为准。
class _TabSurface extends StatelessWidget {
  const _TabSurface({
    required this.vertical,
    required this.current,
    required this.lip,
    required this.child,
  });

  final bool vertical, current;
  final double lip;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = FluxTheme.of(context).colorScheme.surface;
    if (vertical) {
      return FluxSurface(
        color: current
            ? color
            : FluxTheme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: context.shapes.borderRadius(11),
        child: child,
      );
    }
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        if (current)
          Positioned(
            left: -lip,
            right: -lip,
            top: 0,
            bottom: 0,
            child: IgnorePointer(
              child: CustomPaint(
                painter: _TabPainter(color, context.shapes.resolve(11), lip),
              ),
            ),
          ),
        child,
      ],
    );
  }
}

class _TabPainter extends CustomPainter {
  const _TabPainter(this.color, this.corner, this.lip);

  final Color color;
  final double corner, lip;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      browserTabOutline(size, corner: corner, lip: lip),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_TabPainter oldDelegate) =>
      color != oldDelegate.color ||
      corner != oldDelegate.corner ||
      lip != oldDelegate.lip;
}

/// 悬停时只读取已有预览，不要求后台网页重新挂载或截图。
class _TabHover extends StatelessWidget {
  const _TabHover({
    required this.page,
    required this.title,
    required this.child,
    required this.vertical,
  });
  final BrowserTabSession page;
  final String title;
  final Widget child;
  final bool vertical;
  @override
  Widget build(BuildContext context) {
    if (page.preview == null) return FluxTooltip(message: title, child: child);
    return RawTooltip(
      semanticsTooltip: title,
      hoverDelay: const Duration(milliseconds: 440),
      animationStyle: isReducedMotionEnabled(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(),
      positionDelegate: (position) => vertical
          ? Offset(
              position.target.dx + position.targetSize.width / 2 + 12,
              position.target.dy.clamp(
                0.0,
                math.max(
                  0.0,
                  position.overlaySize.height - position.tooltipSize.height - 8,
                ),
              ),
            )
          : positionDependentBox(
              size: position.overlaySize,
              childSize: position.tooltipSize,
              target: position.target,
              verticalOffset: position.targetSize.height / 2 + 6,
              preferBelow: true,
            ),
      tooltipBuilder: (_, animation) => FadeTransition(
        opacity: animation,
        child: IgnorePointer(
          child: FluxSurface(
            elevation: 4,
            borderRadius: context.shapes.borderRadius(14),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: 234,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FluxTheme.of(context).textTheme.labelLarge,
                    ),
                  ),
                  SizedBox(
                    width: 234,
                    height: 126,
                    child: BrowserPagePreview(session: page, showTitle: false),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      child: child,
    );
  }
}

class _DesktopAddress extends StatefulWidget {
  const _DesktopAddress({
    required this.trailing,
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
  final Widget? trailing;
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
    final theme = FluxTheme.of(context);
    const radius = 18.0;
    final content = Row(
      children: [
        if (widget.editing)
          Expanded(
            child: LayoutBuilder(
              builder: (_, bounds) => BrowserAddressInput(
                compact: true,
                searchIcon: bounds.maxWidth >= 132,
                controller: widget.controller,
                focus: widget.focus,
                onSubmit: widget.onSubmit,
                onTap: widget.onEdit,
              ),
            ),
          )
        else ...[
          const SizedBox(width: 12),
          AppIcon(
            widget.startPage
                ? AppIcons.magnifier
                : Uri.tryParse(widget.url)?.scheme == 'https'
                ? AppIcons.topicClosed
                : AppIcons.about,
            size: 16,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              widget.startPage ? context.l10n.webview_addressHint : widget.url,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium,
            ),
          ),
          const SizedBox(width: 12),
        ],
        ?widget.trailing,
      ],
    );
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
          // 竖排标签和窗口按钮会挤窄地址栏，建议面板向窗口内展开，留出行尾操作空间。
          final width = math.min(
            math.max(280.0, rect.width),
            info.overlaySize.width - 2 * browserAddressGutter,
          );
          final left = math.min(
            math.max(rect.left, browserAddressGutter),
            info.overlaySize.width - browserAddressGutter - width,
          );
          final top = rect.bottom + 5;
          final height = math.min(
            420.0,
            info.overlaySize.height -
                MediaQuery.viewInsetsOf(context).bottom -
                top -
                8,
          );
          if (height <= 0 || width <= 0) return const SizedBox.shrink();
          return Stack(
            children: [
              Positioned(
                left: left,
                top: top,
                width: width,
                child: TapRegion(
                  groupId: widget.focus,
                  child: TextFieldTapRegion(
                    child: FluxSurface(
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
        child: FluxInputShell(
          key: const ValueKey('browser-address-capsule'),
          height: 36,
          radius: radius,
          color: theme.colorScheme.surfaceContainerLow,
          child: widget.editing
              ? content
              : FluxPressable(
                  key: const ValueKey('browser-address-display'),
                  mouseCursor: SystemMouseCursors.text,
                  onTap: widget.onEdit,
                  borderRadius: context.shapes.borderRadius(radius),
                  child: content,
                ),
        ),
      ),
    );
  }
}

Future<BrowserTabSession?> showBrowserTabPicker(
  BuildContext context, {
  required List<BrowserTabSession> pages,
  required List<BrowserTabSession> closed,
  required bool recentlyClosed,
  required Future<bool> Function() onClearClosed,
}) {
  return showAppDialog<BrowserTabSession>(
    context: context,
    builder: (_) => _TabPicker(
      pages: pages,
      closed: closed,
      recentlyClosed: recentlyClosed,
      onClearClosed: onClearClosed,
    ),
  );
}

class _TabPicker extends StatefulWidget {
  const _TabPicker({
    required this.pages,
    required this.closed,
    required this.recentlyClosed,
    required this.onClearClosed,
  });
  final List<BrowserTabSession> pages, closed;
  final bool recentlyClosed;
  final Future<bool> Function() onClearClosed;

  @override
  State<_TabPicker> createState() => _TabPickerState();
}

class _TabPickerState extends State<_TabPicker> {
  final _input = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  final _selectedKey = GlobalKey();
  BrowserTabSession? _selected;
  var query = '';

  @override
  void dispose() {
    _input.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _move(List<BrowserTabSession> items, int delta) {
    final current = _selected;
    final index = current == null
        ? (delta > 0 ? -1 : 0)
        : items.indexOf(current);
    final next = (index + delta) % items.length;
    setState(() => _selected = items[next]);
    if (_scroll.hasClients && (next == 0 || next == items.length - 1)) {
      _scroll.jumpTo(next == 0 ? 0 : _scroll.position.maxScrollExtent);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _selectedKey.currentContext;
      if (row == null) return;
      Scrollable.ensureVisible(
        row,
        alignmentPolicy: delta > 0
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    bool matches(BrowserTabSession tab) =>
        tab.title.toLowerCase().contains(query) ||
        tab.url.toLowerCase().contains(query) ||
        (tab.isStartPage &&
            l10n.webview_startPage.toLowerCase().contains(query));
    final open = widget.recentlyClosed
        ? <BrowserTabSession>[]
        : widget.pages.where(matches).toList();
    final saved = widget.closed.where(matches).toList();
    final items = [...open, ...saved];
    void choose(BrowserTabSession page) => Navigator.of(context).pop(page);
    void submit() {
      if (items.isNotEmpty) choose(_selected ?? items.first);
    }

    return FluxDialog(
      constraints: const BoxConstraints(maxWidth: 460, maxHeight: 560),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Focus(
                    canRequestFocus: false,
                    onKeyEvent: (_, event) {
                      final keyboard = HardwareKeyboard.instance;
                      final composing = _input.value.composing;
                      if (event is KeyUpEvent ||
                          items.isEmpty ||
                          keyboard.isAltPressed ||
                          keyboard.isControlPressed ||
                          keyboard.isMetaPressed ||
                          keyboard.isShiftPressed ||
                          composing.isValid && !composing.isCollapsed) {
                        return KeyEventResult.ignored;
                      }
                      final key = event.logicalKey;
                      if (key == LogicalKeyboardKey.arrowUp ||
                          key == LogicalKeyboardKey.arrowDown) {
                        _move(
                          items,
                          key == LogicalKeyboardKey.arrowDown ? 1 : -1,
                        );
                      } else if (event is KeyDownEvent &&
                          (key == LogicalKeyboardKey.enter ||
                              key == LogicalKeyboardKey.numpadEnter)) {
                        submit();
                      } else {
                        return KeyEventResult.ignored;
                      }
                      return KeyEventResult.handled;
                    },
                    child: InlineSearchBar.field(
                      context,
                      key: const ValueKey('browser-tab-search'),
                      height: theme.density.minTarget,
                      controller: _input,
                      focusNode: _searchFocus,
                      autofocus:
                          !widget.recentlyClosed ||
                          FluxAdaptive.of(context).platform.isDesktopPlatform,
                      hintText: widget.recentlyClosed
                          ? l10n.webview_recentlyClosed
                          : l10n.webview_searchTabs,
                      onChanged: (value) => setState(() {
                        query = value.trim().toLowerCase();
                        _selected = null;
                        if (_scroll.hasClients) _scroll.jumpTo(0);
                      }),
                      onSubmitted: (_) => submit(),
                    ),
                  ),
                ),
                FluxIconButton(
                  label: l10n.common_close,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: AppIcon(AppIcons.close),
                ),
              ],
            ),
          ),
          const FluxDivider(height: 1),
          Flexible(
            child: ListView(
              controller: _scroll,
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              children: [
                if (open.isEmpty && saved.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      widget.recentlyClosed && query.isEmpty
                          ? l10n.webview_noClosedTabs
                          : l10n.webview_noTabsFound,
                      textAlign: TextAlign.center,
                    ),
                  ),
                for (final (heading, items) in [
                  (l10n.webview_openPages, open),
                  (l10n.webview_recentlyClosed, saved),
                ])
                  if (items.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 12, bottom: 6),
                      child: FluxSectionHeader(
                        title: heading,
                        trailing: items == saved && query.isEmpty
                            ? FluxIconButton(
                                label: l10n.webview_clearClosedTabs,
                                icon: AppIcon(AppIcons.clearList),
                                onPressed: () async {
                                  final cleared = await widget.onClearClosed();
                                  if (cleared && context.mounted) {
                                    Navigator.of(context).pop();
                                  }
                                },
                              )
                            : null,
                      ),
                    ),
                    for (final (index, tab) in items.indexed)
                      FluxListItem(
                        color: browserGroupColor(context),
                        key: ObjectKey(tab),
                        index: index,
                        count: items.length,
                        gap: FluxListGroup.defaultGap,
                        child: BrowserSiteRow(
                          key: tab == _selected ? _selectedKey : null,
                          selected: tab == _selected,
                          url: tab.isStartPage ? '' : tab.url,
                          title: tab.isStartPage
                              ? l10n.webview_startPage
                              : tab.title,
                          leading: tab.isStartPage
                              ? AppIcon(AppIcons.compass)
                              : null,
                          onTap: () => choose(tab),
                        ),
                      ),
                  ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
