import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../services/browser_navigation.dart';
import '../../services/browser_tabs.dart';
import 'browser_layout.dart';
import 'browser_page_preview.dart';
import 'browser_site_row.dart';
import 'browser_toolbar.dart';

/// 由浏览器路由统一处理系统返回，优先收起总览内当前打开的面板。
class BrowserOverviewController {
  final _panel = GlobalKey<_BrowserTabsPanelState>();

  bool popNested() => _panel.currentState?._popNested() ?? false;
}

class BrowserTabOverview extends StatelessWidget {
  const BrowserTabOverview({
    super.key,
    required this.visible,
    required this.tabs,
    required this.onDismiss,
    required this.onRestore,
    required this.onCloseTab,
    required this.onCloseAll,
    this.iconBuilder,
    this.subtitleBuilder,
    this.animation,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onDragCancel,
    this.activeTab,
    this.controller,
    this.layout,
    this.recentlyClosed = const [],
    this.onReopen,
    this.onClearClosed,
    this.onCloseSelected,
    this.onNewPage,
    this.newPageKey,
    this.previewKeyBuilder,
    this.hiddenPreview,
  });
  final bool visible;
  final List<BrowserTabSession> tabs;
  final VoidCallback onDismiss, onCloseAll;
  final ValueChanged<BrowserTabSession> onRestore, onCloseTab;
  final Widget Function(BuildContext, BrowserTabSession, double)? iconBuilder;
  final String Function(BuildContext, BrowserTabSession)? subtitleBuilder;
  final Animation<double>? animation;
  final GestureDragStartCallback? onDragStart;
  final GestureDragUpdateCallback? onDragUpdate;
  final GestureDragEndCallback? onDragEnd;
  final GestureDragCancelCallback? onDragCancel;
  final BrowserTabSession? activeTab;
  final BrowserOverviewController? controller;
  final BrowserTabLayout? layout;
  final List<BrowserTabSession> recentlyClosed;
  final ValueChanged<BrowserTabSession>? onReopen;
  final VoidCallback? onClearClosed;
  final ValueChanged<List<BrowserTabSession>>? onCloseSelected;
  final VoidCallback? onNewPage;
  final Key? newPageKey;
  final Key Function(BrowserTabSession)? previewKeyBuilder;
  final BrowserTabSession? hiddenPreview;

  static double dragExtentOf(BuildContext context) =>
      (MediaQuery.sizeOf(context).height * .30).clamp(160.0, 280.0);

  double _panelTravel(BuildContext context) {
    if (activeTab == null) {
      return animation == null ? 28 : MediaQuery.sizeOf(context).height - 100;
    }
    // 有截图时由网页缩入卡片；截图尚未就绪时，面板自己跟手滑入。
    if (activeTab!.transitionPreview != null ||
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context)) {
      return 0;
    }
    return dragExtentOf(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scrim = theme.modalScrim;
    final travel = _panelTravel(context);
    final panel = activeTab == null
        ? _dockPanel(context)
        : _BrowserTabsPanel(key: controller?._panel, overview: this);
    Widget frame(BuildContext context, double value, Widget? child) =>
        value == 0 && !visible
        ? const SizedBox.shrink()
        : IgnorePointer(
            ignoring: !visible,
            child: ExcludeSemantics(
              excluding: !visible,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    onTap: onDismiss,
                    child: ColoredBox(
                      color: scrim.withValues(alpha: scrim.a * value),
                    ),
                  ),
                  Opacity(
                    opacity: value,
                    child: Transform.translate(
                      offset: Offset(0, travel * (1 - value)),
                      child: activeTab != null
                          ? child
                          : SafeArea(
                              minimum: const EdgeInsets.all(16),
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 960,
                                    maxHeight: 800,
                                  ),
                                  child: child,
                                ),
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          );
    if (animation case final progress?) {
      return AnimatedBuilder(
        animation: progress,
        builder: (context, child) => frame(context, progress.value, child),
        child: panel,
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(end: visible ? 1 : 0),
      duration:
          (MediaQuery.disableAnimationsOf(context) ||
              MediaQuery.reduceMotionOf(context))
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      builder: frame,
      child: panel,
    );
  }

  Widget _dockPanel(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    return FluxSurface(
      key: const ValueKey('browser-overview-panel'),
      color: colors.surface,
      borderRadius: context.shapes.borderRadius(28),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          GestureDetector(
            key: const ValueKey('browser-overview-drag-area'),
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onVerticalDragStart: onDragStart,
            onVerticalDragUpdate: onDragUpdate,
            onVerticalDragEnd: onDragEnd,
            onVerticalDragCancel: onDragCancel,
            child: Stack(
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    onDragStart == null ? 8 : 16,
                    8,
                    0,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          context.l10n.webview_minimizedPages,
                          style: FluxTheme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      FluxIconButton(
                        label: context.l10n.common_close,
                        onPressed: onDismiss,
                        icon: AppIcon(AppIcons.close),
                      ),
                    ],
                  ),
                ),
                if (onDragStart != null)
                  Positioned(
                    top: 6,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Container(
                        width: 32,
                        height: 4,
                        decoration: BoxDecoration(
                          color: colors.onSurfaceVariant.withValues(alpha: .42),
                          borderRadius: context.shapes.borderRadius(2),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    context.l10n.webview_minimizedCount(tabs.length),
                    style: FluxTheme.of(context).textTheme.bodySmall
                        ?.copyWith(color: colors.onSurfaceVariant),
                  ),
                ),
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: tabs.isEmpty ? null : onCloseAll,
                  child: Text(context.l10n.webview_closeAll),
                ),
              ],
            ),
          ),
          Expanded(
            child: _OverviewGrid(
              count: tabs.length,
              activeIndex: 0,
              buildCard: (context, index, height) =>
                  _card(context, tabs[tabs.length - 1 - index], height),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(
    BuildContext context,
    BrowserTabSession tab,
    double previewHeight,
  ) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final host = browserDisplayHost(tab.url);
    final start = tab.isStartPage;
    final subtitle = start ? '' : subtitleBuilder?.call(context, tab) ?? host;
    final title = start
        ? context.l10n.webview_startPage
        : tab.title.isNotEmpty
        ? tab.title
        : host.isNotEmpty
        ? host
        : context.l10n.webview_browser;
    return Dismissible(
      key: ObjectKey(tab),
      direction: DismissDirection.horizontal,
      onDismissed: (_) => onCloseTab(tab),
      child: FluxSurface(
        key: ValueKey(tab),
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: context.shapes.borderRadius(18),
          side: BorderSide(
            color: tab == activeTab
                ? context.emphasis.selected
                : colors.outlineVariant.withValues(alpha: .55),
            width: tab == activeTab ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          selected: activeTab == null ? null : tab == activeTab,
          child: FluxPressable(
            onTap: () => onRestore(tab),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  key: previewKeyBuilder?.call(tab),
                  height: previewHeight,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ExcludeSemantics(
                        child: Opacity(
                          opacity: tab == hiddenPreview ? 0 : 1,
                          child: BrowserPagePreview(
                            session: tab,
                            showTitle: false,
                          ),
                        ),
                      ),
                      Positioned(
                        top: 4,
                        right: 4,
                        child: FluxIconButton(
                          variant: FluxButtonVariant.tonal,
                          label: context.l10n.common_close,
                          style: FluxButtonStyle.fixed(
                            backgroundColor: colors.surface.withValues(
                              alpha: .94,
                            ),
                          ),
                          onPressed: () => onCloseTab(tab),
                          icon: AppIcon(AppIcons.close, size: 20),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        iconBuilder?.call(context, tab, 22) ??
                            (tab == activeTab || start
                                ? AppIcon(
                                    tab == activeTab
                                        ? AppIcons.checkCircle
                                        : AppIcons.compass,
                                    size: 22,
                                    color: context.emphasis.accent,
                                  )
                                : BrowserSiteIcon(
                                    url: tab.url,
                                    size: 22,
                                    color: context.emphasis.accent,
                                  )),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge,
                              ),
                              if (subtitle.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 浏览器内的总览铺满当前路由，和从停靠栏打开的多任务面板共用预览和定位逻辑。
class _BrowserTabsPanel extends StatefulWidget {
  const _BrowserTabsPanel({super.key, required this.overview});
  final BrowserTabOverview overview;
  @override
  State<_BrowserTabsPanel> createState() => _BrowserTabsPanelState();
}

class _BrowserTabsPanelState extends State<_BrowserTabsPanel>
    with TickerProviderStateMixin {
  BrowserTabOverview get view => widget.overview;
  final _selected = <BrowserTabSession>{};
  bool _selecting = false;
  bool _recent = false;
  late final _recentMotion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 210),
    reverseDuration: const Duration(milliseconds: 170),
  );
  late bool _list = view.layout?.list ?? false;
  final _gridKey = GlobalKey();
  late final _reflow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 230),
    value: 1,
  );
  late final _labels = _reflow.drive(
    CurveTween(curve: const Interval(.60, 1, curve: Curves.easeOut)),
  );
  Map<BrowserTabSession, Rect> _from = const {}, _to = const {};
  Size? _window;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final window = MediaQuery.sizeOf(context);
    // 转屏或分屏后，旧网格的飞行坐标已经失效。首帧直接使用新布局。
    if (window != _window && _from.isNotEmpty) {
      _from = _to = const {};
      _reflow.value = 1;
    }
    _window = window;
  }

  @override
  void dispose() {
    _reflow.dispose();
    _recentMotion.dispose();
    super.dispose();
  }

  // 只取可见卡片的缩略图位置。切换布局时只挂载一次列表，避免重复挂载预览键。
  Map<BrowserTabSession, Rect> _visibleRects() {
    final grid = _gridKey.currentContext?.findRenderObject();
    final key = view.previewKeyBuilder;
    if (grid is! RenderBox || key == null || !grid.hasSize) return const {};
    final visible = Offset.zero & grid.size;
    final rects = <BrowserTabSession, Rect>{};
    for (final tab in view.tabs) {
      final preview = key(tab);
      if (preview is! GlobalKey) continue;
      final box = preview.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final rect = box.localToGlobal(Offset.zero, ancestor: grid) & box.size;
      if (rect.overlaps(visible)) rects[tab] = rect;
    }
    return rects;
  }

  Rect _movingRect(BrowserTabSession tab, Rect start) {
    final end = _to[tab];
    if (end == null) return start;
    // 网格收成列表时先缩小并纵向错开，再横向对齐。展开时先分列再放大。
    final progress = _reflow.value;
    final spread = Rect.lerp(
      start,
      end,
      const Interval(0, .85, curve: Curves.easeOutCubic).transform(progress),
    )!;
    final align = Rect.lerp(
      start,
      end,
      Curves.easeInOutCubic.transform(progress),
    )!;
    return _list
        ? Offset(align.left, spread.top) & spread.size
        : Offset(spread.left, align.top) & align.size;
  }

  void _toggleLayout() {
    final origins = isReducedMotionEnabled(context)
        ? const <BrowserTabSession, Rect>{}
        : _from.isEmpty
        ? _visibleRects()
        : _from.map((tab, rect) => MapEntry(tab, _movingRect(tab, rect)));
    setState(() {
      _list = !_list;
      view.layout?.list = _list;
      _from = origins;
      _to = const {};
      _reflow.value = origins.isEmpty ? 1 : 0;
    });
    if (origins.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || origins != _from) return;
      _to = _visibleRects();
      _reflow.forward().then((_) {
        if (mounted) setState(() => _from = _to = const {});
      });
    });
  }

  Widget _buildGrid() => ClipRect(
    key: _gridKey,
    child: Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          ignoring: _from.isNotEmpty,
          child: FadeTransition(
            opacity: _labels,
            child: _OverviewGrid(
              browser: true,
              list: _list,
              count: view.tabs.length,
              activeIndex: view.tabs.indexOf(view.activeTab!),
              buildCard: (context, index, height) =>
                  _card(context, index, height),
            ),
          ),
        ),
        if (_from.isNotEmpty)
          IgnorePointer(
            key: const ValueKey('browser-moving-previews'),
            child: ExcludeSemantics(
              child: FadeTransition(
                opacity: ReverseAnimation(_labels),
                child: Stack(
                  children: [
                    for (final entry in _from.entries)
                      AnimatedBuilder(
                        animation: _reflow,
                        child: _preview(context, entry.key),
                        builder: (context, child) => Positioned.fromRect(
                          rect: _movingRect(entry.key, entry.value),
                          child: child!,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );

  bool _popNested() {
    if (_selecting) {
      _endSelection();
    } else if (_recent) {
      _setRecent(false);
    } else {
      return false;
    }
    return true;
  }

  void _setRecent(bool open) {
    if (isReducedMotionEnabled(context)) {
      _recentMotion.value = open ? 1 : 0;
      setState(() => _recent = open);
    } else if (open) {
      setState(() => _recent = true);
      _recentMotion.forward();
    } else {
      _recentMotion.reverse().then((_) {
        if (mounted) setState(() => _recent = false);
      });
    }
  }

  @override
  void didUpdateWidget(_BrowserTabsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _selected.retainAll(view.tabs);
  }

  void _toggle(BrowserTabSession tab) => setState(() {
    _selecting = true;
    if (!_selected.remove(tab)) _selected.add(tab);
  });

  void _endSelection() => setState(() {
    _selected.clear();
    _selecting = false;
  });

  void _closeSelected() {
    final selected = _selected.toList();
    _endSelection();
    if (selected.length == 1) {
      view.onCloseTab(selected.single);
    } else if (selected.length == view.tabs.length) {
      view.onCloseAll();
    } else {
      view.onCloseSelected?.call(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final l10n = context.l10n;
    final all = _selected.length == view.tabs.length;
    final layoutToggle = FluxIconButton(
      label: _list ? l10n.webview_tabGrid : l10n.webview_tabList,
      key: const ValueKey('browser-toggle-list'),
      onPressed: _toggleLayout,
      icon: AppIcon(_list ? AppIcons.grid : AppIcons.listView, size: 20),
    );
    final short =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(14) > 19;
    return FluxSurface(
      key: const ValueKey('browser-overview-panel'),
      color: colors.surfaceContainerLow,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Column(
              children: [
                SafeArea(
                  bottom: false,
                  child: GestureDetector(
                    key: const ValueKey('browser-overview-drag-area'),
                    behavior: HitTestBehavior.opaque,
                    dragStartBehavior: DragStartBehavior.down,
                    onVerticalDragStart: _selecting ? null : view.onDragStart,
                    onVerticalDragUpdate: view.onDragUpdate,
                    onVerticalDragEnd: view.onDragEnd,
                    onVerticalDragCancel: view.onDragCancel,
                    child: FluxPageBar(
                      primary: false,
                      automaticallyImplyLeading: false,
                      groupActions: false,
                      centerTitle: true,
                      backgroundMode: FluxBarBackground.solid,
                      backgroundColor: colors.surfaceContainerLow,
                      leading: _selecting
                          ? FluxIconButton(
                              key: const ValueKey('browser-cancel-selection'),
                              label: l10n.common_cancel,
                              icon: AppIcon(AppIcons.close),
                              onPressed: _endSelection,
                            )
                          : layoutToggle,
                      title: _selecting
                          ? Text(
                              l10n.webview_selectedTabs(_selected.length),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    l10n.webview_tabTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  view.tabs.length.toString(),
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                      actions: [
                        if (_selecting) layoutToggle,
                        if (view.onCloseSelected != null)
                          FluxButton(
                            variant: FluxButtonVariant.plain,
                            key: const ValueKey('browser-select-tabs'),
                            onPressed: () => setState(() {
                              if (!_selecting) {
                                _selecting = true;
                                _recent = false;
                              } else if (all) {
                                _selected.clear();
                              } else {
                                _selected.addAll(view.tabs);
                              }
                            }),
                            child: Text(
                              !_selecting
                                  ? l10n.webview_selectTabs
                                  : all
                                  ? l10n.webview_deselectAll
                                  : l10n.webview_selectAll,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: SafeArea(
                    top: false,
                    bottom: false,
                    child: _buildGrid(),
                  ),
                ),
                // 最近关闭只覆盖网格，不改变列表视口和定位中的缩略图。
                SizedBox(
                  height:
                      browserMobileBarHeight +
                      MediaQuery.viewPaddingOf(context).bottom,
                ),
              ],
            ),
          ),
          if (_recent)
            Positioned.fill(
              child: FadeTransition(
                opacity: _recentMotion,
                child: ModalBarrier(
                  color: theme.modalScrim,
                  semanticsLabel: l10n.common_close,
                  onDismiss: () => _setRecent(false),
                ),
              ),
            ),
          if (_selecting)
            SafeArea(
              top: false,
              maintainBottomViewPadding: true,
              child: Padding(
                padding: const EdgeInsets.only(bottom: FluxSpacing.small),
                child: FluxFloatingToolbar(
                  showLabels: true,
                  blurred: true,
                  moreLabel: l10n.common_more,
                  actions: [
                    FluxToolbarAction(
                      key: const ValueKey('browser-close-selected'),
                      icon: AppIcon(AppIcons.closeAll),
                      label: all && _selected.length > 1
                          ? l10n.webview_closeAll
                          : l10n.common_close,
                      onPressed: _selected.isEmpty ? null : _closeSelected,
                    ),
                  ],
                ),
              ),
            )
          else
            BrowserActionBar(
              panel: !_recent
                  ? null
                  : BrowserPullDownPanel(
                      animation: _recentMotion,
                      handleKey: const ValueKey('browser-recent-handle'),
                      onDismiss: () => _setRecent(false),
                      header:
                          view.recentlyClosed.isEmpty ||
                              view.onClearClosed == null
                          ? null
                          : Padding(
                              padding: const EdgeInsetsDirectional.only(
                                end: 12,
                              ),
                              child: FluxSectionHeader(
                                title: l10n.webview_recentlyClosed,
                                trailing: FluxIconButton(
                                  label: l10n.webview_clearClosedTabs,
                                  icon: AppIcon(AppIcons.clearList),
                                  onPressed: view.onClearClosed,
                                ),
                              ),
                            ),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: MediaQuery.sizeOf(context).height * .36,
                        ),
                        child: ListView(
                          key: const ValueKey('browser-recent-list'),
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                          shrinkWrap: true,
                          children: [
                            if (view.recentlyClosed.isEmpty)
                              Padding(
                                padding: const EdgeInsets.all(16),
                                child: Text(
                                  l10n.webview_noClosedTabs,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium,
                                ),
                              ),
                            for (final (index, page)
                                in view.recentlyClosed.indexed)
                              FluxListItem(
                                color: browserGroupColor(context),
                                index: index,
                                count: view.recentlyClosed.length,
                                gap: FluxListGroup.defaultGap,
                                child: BrowserSiteRow(
                                  url: page.isStartPage ? '' : page.url,
                                  title: _label(context, page),
                                  leading: page.isStartPage
                                      ? AppIcon(AppIcons.compass)
                                      : null,
                                  trailing: AppIcon(
                                    AppIcons.reopenTab,
                                    size: 20,
                                  ),
                                  onTap: () => view.onReopen?.call(page),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
              children: [
                Center(
                  child: FluxIconButton(
                    key: view.newPageKey,
                    variant: FluxButtonVariant.filled,
                    label: l10n.webview_newPage,
                    onPressed: view.onNewPage,
                    icon: AppIcon(AppIcons.add),
                  ),
                ),
                Expanded(
                  child: FluxButton(
                    key: const ValueKey('browser-recent-tabs'),
                    variant: FluxButtonVariant.plain,
                    onPressed: () => _setRecent(!_recent),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!short) ...[
                          AppIcon(AppIcons.reopenTab, size: 18),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text(
                            l10n.webview_recentlyClosed,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        AppIcon(
                          _recent ? AppIcons.chevronDown : AppIcons.chevronUp,
                          size: 16,
                        ),
                      ],
                    ),
                  ),
                ),
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: view.onDismiss,
                  child: Text(l10n.common_done),
                ),
              ],
            ),
        ],
      ),
    );
  }

  String _label(BuildContext context, BrowserTabSession tab) {
    if (tab.isStartPage) return context.l10n.webview_startPage;
    if (tab.title.isNotEmpty) return tab.title;
    final host = browserDisplayHost(tab.url);
    return host.isEmpty ? context.l10n.webview_browser : host;
  }

  bool _isSelected(BrowserTabSession tab) =>
      _selecting ? _selected.contains(tab) : tab == view.activeTab;

  Widget _preview(BuildContext context, BrowserTabSession tab, {Key? key}) =>
      ClipRSuperellipse(
        // 保持飞行动画测量的是网页区域，标题和关闭按钮不计入预览尺寸。
        key: key,
        borderRadius: _list
            ? context.shapes.borderRadius(10)
            : context.shapes
                  .borderRadius(18)
                  .copyWith(bottomLeft: Radius.zero, bottomRight: Radius.zero),
        child: ExcludeSemantics(
          child: Opacity(
            opacity: tab == view.hiddenPreview ? 0 : 1,
            child: BrowserPagePreview(session: tab, showTitle: false),
          ),
        ),
      );

  Widget _card(BuildContext context, int index, double height) {
    final tab = view.tabs[index];
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final selected = _isSelected(tab);
    final radius = context.shapes.borderRadius(18);
    final title = _label(context, tab);
    final preview = _preview(
      context,
      tab,
      key: view.previewKeyBuilder?.call(tab),
    );
    final action = _selecting
        ? IgnorePointer(
            child: SizedBox.square(
              dimension: FluxSpacing.touchTarget,
              child: Center(
                child: AppIcon(
                  AppIcons.checkCircle,
                  fill: selected ? 1 : 0,
                  color: selected
                      ? context.emphasis.selected
                      : colors.onSurfaceVariant,
                ),
              ),
            ),
          )
        : FluxIconButton(
            label: context.l10n.webview_closeNamedPage(title),
            onPressed: () => view.onCloseTab(tab),
            padding: EdgeInsets.zero,
            icon: AppIcon(AppIcons.close, size: 18),
          );
    final label = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelLarge?.copyWith(
        color: selected ? context.emphasis.selected : colors.onSurface,
      ),
    );
    void activate() => _selecting ? _toggle(tab) : view.onRestore(tab);
    final longPress = view.onCloseSelected == null ? null : () => _toggle(tab);
    return _SwipeToCloseTab(
      key: ObjectKey(tab),
      enabled: !_selecting,
      onClose: () => view.onCloseTab(tab),
      child: _list
          ? FluxListItem(
              color: browserGroupColor(context),
              key: ValueKey(tab),
              index: index,
              count: view.tabs.length,
              selected: selected,
              child: BrowserSiteRow(
                url: tab.isStartPage ? '' : tab.url,
                title: title,
                leading: SizedBox(width: 76, height: height, child: preview),
                trailing: action,
                selected: selected,
                onTap: activate,
                onLongPress: longPress,
              ),
            )
          : Semantics(
              key: ValueKey(tab),
              selected: selected,
              child: FluxPressable(
                cardPress: true,
                borderRadius: radius,
                onTap: activate,
                onLongPress: longPress,
                child: FluxSurface(
                  color: colors.surface,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: radius,
                    side: BorderSide(
                      width: selected ? 2 : 1,
                      color: selected
                          ? context.emphasis.selected
                          : colors.outlineVariant,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      SizedBox(height: height, child: preview),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(start: 12),
                          child: Row(
                            children: [
                              if (tab.isStartPage)
                                AppIcon(
                                  AppIcons.compass,
                                  size: 16,
                                  color: selected
                                      ? context.emphasis.selected
                                      : colors.onSurfaceVariant,
                                )
                              else
                                BrowserSiteIcon(
                                  url: tab.url,
                                  size: 16,
                                  color: selected
                                      ? context.emphasis.selected
                                      : colors.onSurfaceVariant,
                                ),
                              const SizedBox(width: 6),
                              Expanded(child: label),
                              action,
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// 先确定横向意图，竖向滚动或系统取消不能触发关闭。
class _SwipeToCloseTab extends StatefulWidget {
  const _SwipeToCloseTab({
    super.key,
    required this.enabled,
    required this.onClose,
    required this.child,
  });

  final bool enabled;
  final VoidCallback onClose;
  final Widget child;

  @override
  State<_SwipeToCloseTab> createState() => _SwipeToCloseTabState();
}

class _SwipeToCloseTabState extends State<_SwipeToCloseTab>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    lowerBound: -1,
    value: 0,
  );
  bool _dragging = false;
  Size? _window;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final window = MediaQuery.sizeOf(context);
    if (_dragging && _window != window) {
      _dragging = false;
      _motion.value = 0;
    }
    _window = window;
  }

  @override
  void didUpdateWidget(_SwipeToCloseTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled) {
      _dragging = false;
      _motion.value = 0;
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  void _settle([DragEndDetails? details]) {
    if (!_dragging) return;
    _dragging = false;
    final v = details?.primaryVelocity ?? 0;
    final dx = _motion.value;
    final close =
        details != null &&
        (v.abs() >= BrowserSwipeRegion.flingSpeed
            ? v.sign == dx.sign && dx.abs() * context.size!.width > 20
            : dx.abs() >= .4);
    final end = close ? dx.sign : 0.0;
    _motion
        .animateTo(
          end,
          duration: isReducedMotionEnabled(context)
              ? Duration.zero
              : Duration(milliseconds: (65 + 135 * (end - dx).abs()).round()),
          curve: Curves.easeOutCubic,
        )
        .then((_) {
          if (mounted && widget.enabled && close) widget.onClose();
        });
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerCancel: (_) => _settle(),
      child: BrowserSwipeRegion(
        enabled: widget.enabled,
        onHorizontalDragStart: (_) {
          _motion.stop();
          _dragging = true;
        },
        onHorizontalDragUpdate: (d) {
          if (_dragging) _motion.value += d.delta.dx / context.size!.width;
        },
        onHorizontalDragEnd: _settle,
        onHorizontalDragCancel: _settle,
        child: AnimatedBuilder(
          animation: _motion,
          child: RepaintBoundary(child: widget.child),
          builder: (context, child) => FractionalTranslation(
            translation: Offset(_motion.value, 0),
            child: Opacity(opacity: 1 - _motion.value.abs(), child: child),
          ),
        ),
      ),
    );
  }
}

class _OverviewGrid extends StatefulWidget {
  const _OverviewGrid({
    required this.count,
    required this.activeIndex,
    this.list = false,
    this.browser = false,
    required this.buildCard,
  });
  final int count, activeIndex;
  final bool list, browser;
  final Widget Function(BuildContext, int, double) buildCard;
  @override
  State<_OverviewGrid> createState() => _OverviewGridState();
}

class _OverviewGridState extends State<_OverviewGrid> {
  ScrollController? _scroll;
  ({int columns, double step})? _layout;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final textSize = MediaQuery.textScalerOf(context).scale(14);
      final columns = widget.list
          ? 1
          : constraints.maxWidth >= 840
          ? 3
          : constraints.maxWidth >= 340 && textSize <= 18
          ? 2
          : 1;
      final width = (constraints.maxWidth - 32 - 12 * (columns - 1)) / columns;
      final previewHeight = widget.list
          ? 64.0
          : widget.browser
          ? (width * 1.29).clamp(144.0, 284.0)
          : (width * .82).clamp(120.0, 210.0);
      final extent = widget.list
          ? (textSize * 2.7 + 32).clamp(84.0, 160.0)
          : widget.browser
          ? previewHeight +
                (textSize * 1.5 + 12).clamp(
                  FluxSpacing.touchTarget,
                  double.infinity,
                )
          : previewHeight + textSize * 2.5 + 28;
      final gap = widget.list
          ? FluxListItem.gapOf(context, FluxListGroup.defaultGap)
          : 12.0;
      final rowStep = extent + gap;
      final visibleHeight = constraints.maxHeight;
      final maxOffset =
          ((widget.count / columns).ceil() * rowStep + 16 - gap - visibleHeight)
              .clamp(0.0, double.infinity);
      final initialOffset =
          ((widget.activeIndex ~/ columns) * rowStep -
                  (visibleHeight - extent) / 2)
              .clamp(0.0, maxOffset);
      _scroll ??= ScrollController(
        initialScrollOffset: initialOffset,
        keepScrollOffset: false,
      );
      // 在本轮布局里修正滚动位置，换列后首个可见标签仍留在原来的行内位置。
      final previous = _layout;
      _layout = (columns: columns, step: rowStep);
      if (widget.browser &&
          previous != null &&
          previous != _layout &&
          _scroll!.hasClients) {
        final position = _scroll!.position;
        final row = (position.pixels / previous.step).clamp(
          0.0,
          double.infinity,
        );
        final first = row.floor() * previous.columns;
        final fraction = row - row.floor();
        final offset = ((first ~/ columns + fraction) * rowStep).clamp(
          0.0,
          maxOffset,
        );
        if (offset != position.pixels) {
          position.correctBy(offset - position.pixels);
        }
      }
      return GridView.builder(
        key: const ValueKey('browser-overview-grid'),
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 12,
          mainAxisSpacing: gap,
          mainAxisExtent: extent,
        ),
        itemCount: widget.count,
        itemBuilder: (context, index) =>
            widget.buildCard(context, index, previewHeight),
      );
    },
  );
}
