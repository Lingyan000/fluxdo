import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../l10n/s.dart';
import '../../pages/bookmarks/bookmarks_models.dart';
import '../../utils/platform_utils.dart';

class BookmarksWorkspaceTabBar extends StatefulWidget
    implements PreferredSizeWidget {
  const BookmarksWorkspaceTabBar({
    super.key,
    required this.activeTabId,
    required this.topicTabs,
    required this.bookmarksLabel,
    this.onBack,
    this.onSearchTap,
    this.isSearchMode = false,
    this.bottom,
    required this.onBookmarksTap,
    required this.onTopicTap,
    required this.onTopicClose,
    this.trailing = const [],
  });

  final String activeTabId;
  final List<BookmarkWorkspaceTopicTab> topicTabs;
  final String bookmarksLabel;

  /// 退出书签工作区(pop 整个书签页路由)。桌面工作区模式下 AppBar 被
  /// 标签栏取代,没有它用户会被困在本页。null 时不显示返回按钮。
  final VoidCallback? onBack;
  final VoidCallback? onSearchTap;
  final bool isSearchMode;
  final PreferredSizeWidget? bottom;

  @override
  Size get preferredSize => Size.fromHeight(
    FluxPageBar.standardHeight + (bottom?.preferredSize.height ?? 0),
  );
  final VoidCallback onBookmarksTap;
  final ValueChanged<int> onTopicTap;
  final ValueChanged<int> onTopicClose;

  /// 注入到搜索按钮右侧的额外控件（如同步按钮）。搜索模式下隐藏。
  final List<Widget> trailing;

  @override
  State<BookmarksWorkspaceTabBar> createState() =>
      _BookmarksWorkspaceTabBarState();
}

class _BookmarksWorkspaceTabBarState extends State<BookmarksWorkspaceTabBar> {
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _tabKeys = <String, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ensureActiveTabVisible();
    });
  }

  @override
  void didUpdateWidget(covariant BookmarksWorkspaceTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeTabId != widget.activeTabId ||
        oldWidget.topicTabs.length != widget.topicTabs.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _ensureActiveTabVisible();
      });
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  GlobalKey _keyForTab(String tabId) {
    return _tabKeys.putIfAbsent(tabId, GlobalKey.new);
  }

  void _ensureActiveTabVisible() {
    final key = _tabKeys[widget.activeTabId];
    final tabContext = key?.currentContext;
    if (tabContext == null) {
      return;
    }
    Scrollable.ensureVisible(
      tabContext,
      alignment: 0.5,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (!PlatformUtils.isDesktop ||
        event is! PointerScrollEvent ||
        !_scrollController.hasClients) {
      return;
    }
    final delta = event.scrollDelta;
    final scrollDelta = delta.dy.abs() >= delta.dx.abs() ? delta.dy : delta.dx;
    if (scrollDelta == 0) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final target = (_scrollController.offset + scrollDelta).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.jumpTo(target);
    });
  }

  @override
  Widget build(BuildContext context) {
    return FluxPageBar(
      centerTitle: false,
      automaticallyImplyLeading: false,
      titleSpacing: 0,
      leading: widget.onBack == null
          ? null
          : FluxIconButton(
              key: const ValueKey('bookmark-workspace-back-button'),
              label: ControlLocalizations.of(context).backButtonTooltip,
              onPressed: widget.onBack,
              icon: AppIcon(AppIcons.back),
            ),
      title: SizedBox(
        height: 48,
        child: Listener(
          key: const ValueKey('bookmark-workspace-tabs-wheel-region'),
          behavior: HitTestBehavior.opaque,
          onPointerSignal: _handlePointerSignal,
          // 工作区最多十个话题。保留全部锚点，回到屏外标签时也能一次定位。
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (notification) {
              if (notification.depth == 0) _ensureActiveTabVisible();
              return false;
            },
            child: LayoutBuilder(builder: _buildTabs),
          ),
        ),
      ),
      actions: [
        if (!widget.isSearchMode && widget.onSearchTap != null)
          FluxIconButton(
            key: const ValueKey('bookmark-workspace-search-button'),
            label: context.l10n.common_search,
            onPressed: widget.onSearchTap,
            icon: AppIcon(AppIcons.magnifier),
          ),
        if (!widget.isSearchMode) ...widget.trailing,
      ],
      bottom: widget.bottom,
    );
  }

  Widget _buildTabs(BuildContext context, BoxConstraints constraints) {
    const inset = EdgeInsets.symmetric(horizontal: 8);
    // 书签入口按内容占宽，话题平分余量。空间不足时保留横向滚动，
    // 单个标签尽量不宽于视口，以便同时看到标题和关闭按钮。
    final available = math.max(96.0, constraints.maxWidth - inset.horizontal);
    const tabWidth = 288.0;
    final stripWidth = math.max(
      available,
      (widget.topicTabs.length + 1) * tabWidth,
    );
    return SingleChildScrollView(
      controller: _scrollController,
      scrollDirection: Axis.horizontal,
      padding: inset,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: stripWidth),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              key: _keyForTab(BookmarksWorkspaceState.bookmarksTabId),
              constraints: BoxConstraints(
                maxWidth: math.min(tabWidth, available),
              ),
              child: _WorkspaceTabButton(
                label: widget.bookmarksLabel,
                active:
                    widget.activeTabId ==
                    BookmarksWorkspaceState.bookmarksTabId,
                closable: false,
                onTap: widget.onBookmarksTap,
              ),
            ),
            for (final tab in widget.topicTabs)
              Flexible(
                child: ConstrainedBox(
                  key: _keyForTab(tab.tabId),
                  constraints: BoxConstraints(maxWidth: available),
                  child: _WorkspaceTabButton(
                    label: tab.title,
                    active: widget.activeTabId == tab.tabId,
                    closable: true,
                    onTap: () => widget.onTopicTap(tab.topicId),
                    onClose: () => widget.onTopicClose(tab.topicId),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _WorkspaceTabButton extends StatelessWidget {
  static const _height = 36.0;

  const _WorkspaceTabButton({
    required this.label,
    required this.active,
    required this.closable,
    required this.onTap,
    this.onClose,
  });

  final String label;
  final bool active;
  final bool closable;
  final VoidCallback onTap;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final colorScheme = FluxTheme.of(context).colorScheme;
    final backgroundColor = active
        ? colorScheme.secondaryContainer
        : colorScheme.surfaceContainerHighest.withValues(alpha: 0.6);
    final foregroundColor = active
        ? colorScheme.onSecondaryContainer
        : colorScheme.onSurfaceVariant;

    // 保留常规高度，放大字号时允许文字使用标签上下的空隙。
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 4),
      constraints: const BoxConstraints(minHeight: _height),
      child: FluxSurface(
        color: backgroundColor,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
        ),
        child: FluxPressable(
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(12),
          ),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsetsDirectional.only(
              start: 12,
              end: closable ? 4 : 12,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: foregroundColor,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (closable) ...[
                  const SizedBox(width: 4),
                  SizedBox(
                    height: _height,
                    child: FluxIconButton(
                      label: context.l10n.common_close,
                      density: FluxDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 28,
                        height: 28,
                      ),
                      iconSize: 16,
                      color: foregroundColor,
                      onPressed: onClose,
                      icon: AppIcon(AppIcons.close),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
