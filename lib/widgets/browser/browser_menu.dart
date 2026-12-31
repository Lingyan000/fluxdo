import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import '../../utils/adaptive_menu.dart';
import '../../services/browser_navigation.dart';
import '../../services/browser_tabs.dart';
import '../../utils/dialog_utils.dart';
import 'browser_page_preview.dart';
import 'browser_site_row.dart';
import 'browser_toolbar.dart';

List<(AdaptiveMenuItem<String>, bool)> _browserTools(
  AppLocalizations l10n, {
  required bool hasPage,
  required bool bookmarked,
  bool compact = false,
}) {
  (AdaptiveMenuItem<String>, bool) tool(
    String id,
    AppIconSpec icon,
    String label, {
    bool enabled = true,
    double? fill,
  }) => (
    AdaptiveMenuItem(value: id, icon: icon, label: label, iconFill: fill),
    enabled,
  );

  return [
    tool(
      'toggle_bookmark',
      AppIcons.star,
      bookmarked ? l10n.webview_removeBookmark : l10n.webview_addBookmark,
      enabled: hasPage,
      fill: bookmarked ? 1 : 0,
    ),
    tool('bookmarks', AppIcons.bookmarks, l10n.myBrowser_bookmarks),
    tool('history', AppIcons.history, l10n.myBrowser_history),
    if (compact)
      tool('recent', AppIcons.reopenTab, l10n.webview_recentlyClosed),
    tool(
      'find',
      AppIcons.magnifier,
      compact ? l10n.webview_findInPageShort : l10n.webview_findInPage,
      enabled: hasPage,
    ),
    tool('new_tab', AppIcons.add, l10n.webview_newPage),
    tool('share', AppIcons.share, l10n.common_share, enabled: hasPage),
    tool('copy_url', AppIcons.copy, l10n.common_copyLink, enabled: hasPage),
    tool(
      'open_external',
      AppIcons.openInNew,
      compact ? l10n.webview_openExternalShort : l10n.webview_openExternal,
      enabled: hasPage,
    ),
  ];
}

List<FluxMenuEntry<String>> browserToolMenuEntries(
  BuildContext context, {
  required bool hasPage,
  required bool bookmarked,
  required bool canReopen,
  bool showForward = false,
  String? returnLabel,
}) {
  final l10n = context.l10n;
  return adaptivePopupMenuEntries<String>(context, [
    if (showForward)
      AdaptiveMenuItem(
        value: 'forward',
        icon: AppIcons.forward,
        label: l10n.webview_goForward,
      ),
    AdaptiveMenuItem(
      value: 'search_tabs',
      icon: AppIcons.searchList,
      label: l10n.webview_searchTabs,
    ),
    if (returnLabel != null)
      AdaptiveMenuItem(
        value: 'recent',
        icon: AppIcons.reopenTab,
        label: l10n.webview_recentlyClosed,
      ),
    if (hasPage)
      AdaptiveMenuItem(
        value: 'home',
        icon: AppIcons.home,
        label: l10n.webview_startPage,
      ),
    for (final (item, enabled) in _browserTools(
      l10n,
      hasPage: hasPage,
      bookmarked: bookmarked,
    ))
      if (enabled) item,
    if (canReopen && returnLabel == null)
      AdaptiveMenuItem(
        value: 'reopen',
        icon: AppIcons.reopenTab,
        label: l10n.webview_reopenTab,
      ),
    if (returnLabel != null)
      AdaptiveMenuItem(
        value: 'return',
        icon: AppIcons.returnToSource,
        label: returnLabel,
      ),
    AdaptiveMenuDivider<String>(),
    AdaptiveMenuItem(
      value: 'close_tab',
      icon: AppIcons.close,
      label: l10n.webview_closePage,
    ),
    AdaptiveMenuItem(
      value: 'close_all',
      icon: AppIcons.closeAll,
      label: l10n.webview_closeAll,
      destructive: true,
    ),
  ]);
}

/// 从工具栏向网页方向展开，历史记录按与当前页的距离排列。
Future<WebViewHistoryEntry?> showBrowserNavigationHistory(
  BuildContext anchor,
  List<WebViewHistoryEntry> entries,
) async {
  final overlay = Navigator.of(anchor).overlay?.context.findRenderObject();
  final button = anchor.findRenderObject();
  if (overlay is! RenderBox || button is! RenderBox || entries.isEmpty) {
    return null;
  }
  final rect =
      button.localToGlobal(Offset.zero, ancestor: overlay) & button.size;
  final theme = FluxTheme.of(anchor);
  return showFluxMenu<WebViewHistoryEntry>(
    context: anchor,
    placement: rect.center.dy < overlay.size.height / 2
        ? FluxMenuPosition.under
        : FluxMenuPosition.above,
    position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
    animationAnchorRect: rect,
    semanticLabel: entries.first.offset < 0
        ? anchor.l10n.webview_goBack
        : anchor.l10n.webview_goForward,
    constraints: BoxConstraints(
      maxWidth: 286,
      maxHeight: MediaQuery.sizeOf(anchor).height * .58,
    ),
    items: [
      for (final entry in entries)
        FluxMenuItem(
          value: entry,
          height: 60,
          child: Row(
            children: [
              BrowserSiteMark(url: entry.url, small: true),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title.isEmpty
                          ? browserDisplayHost(entry.url)
                          : entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (entry.title.isNotEmpty)
                      Text(
                        browserDisplayHost(entry.url),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

Future<String?> showBrowserMenu(
  BuildContext context, {
  required bool hasPage,
  required bool bookmarked,
  required BrowserTabSession page,
  required int bookmarkCount,
  required int tabCount,
  required bool canGoBack,
  required bool canGoForward,
}) {
  final reduced = isReducedMotionEnabled(context);
  return showAppGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: context.l10n.common_close,
    barrierColor: FluxTheme.of(context).modalScrim,
    transitionDuration: reduced
        ? Duration.zero
        : const Duration(milliseconds: 240),
    reverseTransitionDuration: reduced
        ? Duration.zero
        : const Duration(milliseconds: 185),
    transitionBuilder: (_, _, _, child) => child,
    pageBuilder: (context, animation, _) => _BrowserMenu(
      animation: animation,
      hasPage: hasPage,
      bookmarked: bookmarked,
      page: page,
      bookmarkCount: bookmarkCount,
      tabCount: tabCount,
      canGoBack: canGoBack,
      canGoForward: canGoForward,
    ),
  );
}

class _BrowserMenu extends StatelessWidget {
  const _BrowserMenu({
    required this.animation,
    required this.hasPage,
    required this.bookmarked,
    required this.page,
    required this.tabCount,
    required this.bookmarkCount,
    required this.canGoBack,
    required this.canGoForward,
  });
  final Animation<double> animation;
  final BrowserTabSession page;
  final int tabCount, bookmarkCount;
  final bool hasPage, bookmarked, canGoBack, canGoForward;

  @override
  Widget build(BuildContext context) {
    void close([String? id]) => Navigator.of(context).pop(id);
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final l10n = context.l10n;
    final tools = {
      for (final (item, enabled) in _browserTools(
        l10n,
        hasPage: hasPage,
        bookmarked: bookmarked,
        compact: true,
      ))
        if (enabled) item.value: item,
    };
    final star = tools['toggle_bookmark'];
    final quick = [
      for (final key in ['copy_url', 'share', 'find', 'open_external'])
        ?tools[key],
    ];
    return Align(
      alignment: Alignment.bottomCenter,
      child: SafeArea(
        left: false,
        right: false,
        bottom: false,
        child: BrowserBottomToolbar(
          actions: BrowserNavigationActions(
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            startPage: !hasPage,
            tabCount: tabCount,
            onBack: () => close('back'),
            onForward: () => close('forward'),
            onHome: () => close('home'),
            onTabs: () => close('tabs'),
          ),
          onMenu: close,
          menu: BrowserPullDownPanel(
            animation: animation,
            handleKey: const ValueKey('browser-menu-handle'),
            onDismiss: close,
            header: star != null && MediaQuery.sizeOf(context).height > 380
                ? BrowserSiteRow(
                    title: page.title,
                    url: page.url,
                    leading: ClipRSuperellipse(
                      borderRadius: context.shapes.borderRadius(12),
                      child: SizedBox.square(
                        dimension: 46,
                        child: BrowserPagePreview(
                          session: page,
                          showTitle: false,
                        ),
                      ),
                    ),
                    trailing: FluxIconButton(
                      label: star.label,
                      variant: FluxButtonVariant.tonal,
                      onPressed: () => close(star.value),
                      icon: star.buildIcon(size: 20),
                    ),
                  )
                : null,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (quick.isNotEmpty) ...[
                    FluxListItem(
                      color: browserGroupColor(context),
                      index: 0,
                      count: 1,
                      child: LayoutBuilder(
                        builder: (context, bounds) {
                          final cols =
                              bounds.maxWidth < 276 ||
                                  MediaQuery.textScalerOf(context).scale(12) >
                                      16
                              ? 2
                              : 4;
                          return Wrap(
                            children: [
                              for (final item in quick)
                                SizedBox(
                                  width: bounds.maxWidth / cols,
                                  child: FluxPressable(
                                    borderRadius: context.shapes.borderRadius(
                                      16,
                                    ),
                                    onTap: () => close(item.value),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 12,
                                        horizontal: 2,
                                      ),
                                      child: Column(
                                        children: [
                                          item.buildIcon(size: 22),
                                          const SizedBox(height: 6),
                                          Text(
                                            item.label,
                                            style: theme.textTheme.labelMedium,
                                            textAlign: TextAlign.center,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  FluxListGroup(
                    color: browserGroupColor(context),
                    children: [
                      for (final key in [
                        if (MediaQuery.sizeOf(context).height <= 380)
                          'toggle_bookmark',
                        'new_tab',
                        'bookmarks',
                        'history',
                        'recent',
                      ])
                        if (tools[key] case final item?)
                          FluxListRow(
                            key: ValueKey(key),
                            gap: 12,
                            leading: item.buildIcon(size: 21),
                            title: Text(item.label),
                            trailing:
                                key == 'bookmarks' ||
                                    key == 'history' ||
                                    key == 'recent'
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (key == 'bookmarks')
                                        Text(
                                          bookmarkCount.toString(),
                                          style: theme.textTheme.labelMedium,
                                        ),
                                      const FluxListChevron(),
                                    ],
                                  )
                                : null,
                            onTap: () => close(key),
                          ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  FluxListItem(
                    color: browserGroupColor(context),
                    index: 0,
                    count: 1,
                    child: FluxListRow(
                      gap: 12,
                      leading: AppIcon(
                        AppIcons.close,
                        size: 21,
                        color: colors.error,
                      ),
                      title: Text(
                        l10n.webview_closePage,
                        style: TextStyle(color: colors.error),
                      ),
                      onTap: () => close('close_tab'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
