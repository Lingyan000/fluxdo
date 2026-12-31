import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/web_bookmark.dart';
import '../../models/web_history_item.dart';
import '../../services/browser_navigation.dart';
import '../../services/browser_tabs.dart';
import '../common/search_capsule.dart';
import 'browser_address_panel.dart';
import 'browser_layout.dart';
import 'browser_page_preview.dart';
import 'browser_site_row.dart';

class BrowserStartPage extends StatelessWidget {
  const BrowserStartPage({
    super.key,
    this.desktop = false,
    this.tablet = false,
    this.searchProgress,
    this.searchKey,
    this.pullProgress,
    required this.bookmarks,
    required this.history,
    required this.pages,
    required this.onSearch,
    required this.engine,
    required this.onEngineChanged,
    required this.onTabs,
    required this.onNavigate,
    required this.onResume,
    required this.onBookmarks,
    required this.onHistory,
    required this.onPull,
    required this.onPullEnd,
    required this.onPullCancel,
  });
  final bool desktop, tablet;
  final Key? searchKey;
  final BrowserSearchEngine engine;
  final ValueChanged<BrowserSearchEngine> onEngineChanged;
  final VoidCallback onTabs;
  final Animation<double>? searchProgress, pullProgress;
  final List<WebBookmark> bookmarks;
  final List<WebHistoryItem> history;
  final List<BrowserTabSession> pages;
  final VoidCallback onSearch, onBookmarks, onHistory, onPullEnd, onPullCancel;
  final double Function(double) onPull;
  final ValueChanged<String> onNavigate;
  final ValueChanged<BrowserTabSession> onResume;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    Widget shortcut(String label, Widget icon, VoidCallback onTap) =>
        FluxPressable(
          borderRadius: context.shapes.borderRadius(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                icon,
                const SizedBox(height: 7),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium,
                ),
              ],
            ),
          ),
        );
    final shortcuts = LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(12);
        final count = (constraints.maxWidth / (scale > 16 ? 98 : 66))
            .floor()
            .clamp(2, desktop || tablet ? 8 : 5);
        final links = bookmarks.take(count * (desktop ? 1 : 2) - 1).toList();
        // 第二行尽量与第一行等宽，收藏夹始终放在最后。
        final columns = !desktop && links.length >= count
            ? ((links.length + 1) / 2).ceil()
            : count;
        final shortcutWidth =
            (constraints.maxWidth / (links.length + 1).clamp(1, columns)).clamp(
              0.0,
              scale > 16 ? 128.0 : 96.0,
            );
        return Wrap(
          alignment: WrapAlignment.center,
          children: [
            for (final item in links)
              SizedBox(
                width: shortcutWidth,
                child: shortcut(
                  item.title.isEmpty
                      ? browserDisplayHost(item.url)
                      : item.title,
                  BrowserSiteMark(url: item.url),
                  () => onNavigate(item.url),
                ),
              ),
            SizedBox(
              width: shortcutWidth,
              child: shortcut(
                l10n.webview_bookmarks,
                const BrowserSiteMark(),
                onBookmarks,
              ),
            ),
          ],
        );
      },
    );
    Widget group(
      String title,
      String more,
      VoidCallback onTap,
      List<Widget> items,
    ) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FluxSectionHeader(
          title: title,
          trailing: FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: onTap,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    more,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                AppIcon(
                  AppIcons.chevronRight,
                  size: 14,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        FluxListGroup(color: browserGroupColor(context), children: items),
      ],
    );
    Widget row(
      String title,
      String url,
      VoidCallback action, {
      BrowserTabSession? tab,
    }) {
      return BrowserSiteRow(
        key: ValueKey(url),
        title: title,
        url: url,
        trailing: tab?.preview == null
            ? null
            : ClipRSuperellipse(
                borderRadius: context.shapes.borderRadius(10),
                child: SizedBox(
                  width: 68,
                  height: 44,
                  child: BrowserPagePreview(session: tab!, showTitle: false),
                ),
              ),
        onTap: action,
      );
    }

    final visiblePages = pages.take(desktop || tablet ? 4 : 2);
    final resume = pages.isEmpty
        ? null
        : group(
            l10n.webview_continueBrowsing,
            desktop ? l10n.webview_openPages : l10n.webview_allTabs,
            onTabs,
            [
              for (final page in visiblePages)
                row(page.title, page.url, () => onResume(page), tab: page),
            ],
          );
    final resumedUrls = visiblePages.map((page) => page.url).toSet();
    final recentItems = history
        .where((item) => !resumedUrls.contains(item.url))
        .take(4)
        .toList();
    final recent = group(
      l10n.webview_recentPages,
      l10n.webview_viewAll,
      onHistory,
      [
        if (recentItems.isEmpty)
          AppEmptyState.compact(
            icon: AppIcons.history,
            title: l10n.myBrowser_historyEmpty,
          ),
        for (final item in recentItems)
          row(item.title, item.url, () => onNavigate(item.url)),
      ],
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide =
            (desktop || tablet) &&
            resume != null &&
            recentItems.isNotEmpty &&
            bounds.maxWidth >= browserStartColumnsWidth &&
            MediaQuery.textScalerOf(context).scale(14) <= 22;
        final content = Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: wide ? 1000 : 644),
            child: ListView(
              key: const PageStorageKey('browser-start-scroll'),
              physics: desktop ? null : _StartPagePhysics(onPull: onPull),
              padding: EdgeInsets.fromLTRB(
                20,
                (bounds.maxHeight * (desktop || tablet ? .075 : .045)).clamp(
                  16.0,
                  64.0,
                ),
                20,
                desktop ? 32 : 24,
              ),
              children: [
                const BrowserStartMark(),
                const SizedBox(height: 20),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 604),
                    child: AnimatedBuilder(
                      animation: searchProgress ?? kAlwaysDismissedAnimation,
                      builder: (_, child) => Opacity(
                        // 移动中的输入框接替原框，保留原位布局和反向动画的命中区域。
                        opacity: (searchProgress?.value ?? 0) == 0 ? 1 : 0,
                        child: child,
                      ),
                      child: SizedBox(
                        key: searchKey,
                        height: SearchCapsule.editHeight,
                        child: _searchField(context),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 780),
                    child: shortcuts,
                  ),
                ),
                if (bookmarks.isEmpty)
                  Center(
                    child: Text(
                      l10n.webview_favoritesEmpty,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: resume),
                      const SizedBox(width: 24),
                      Expanded(child: recent),
                    ],
                  )
                else ...[
                  ?resume,
                  if (resume != null && recentItems.isNotEmpty)
                    const SizedBox(height: 16),
                  if (recentItems.isNotEmpty ||
                      (desktop || tablet) && resume == null)
                    recent,
                ],
              ],
            ),
          ),
        );
        return desktop
            ? content
            : Listener(
                onPointerUp: (_) => onPullEnd(),
                onPointerCancel: (_) => onPullCancel(),
                onPointerPanZoomEnd: (_) => onPullEnd(),
                child: AnimatedBuilder(
                  animation: pullProgress ?? kAlwaysDismissedAnimation,
                  child: content,
                  builder: (_, child) {
                    return Transform.translate(
                      key: const ValueKey('browser-start-pull-content'),
                      // 只有手指实际下拉才移动首页；点按搜索时内容留在原位。
                      offset: Offset(0, 40 * (pullProgress?.value ?? 0)),
                      child: child,
                    );
                  },
                ),
              );
      },
    );
  }

  Widget _searchField(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final hint = Text(
      context.l10n.webview_addressHint,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyLarge?.copyWith(
        color: desktop
            ? colors.onSurfaceVariant
            : theme.inputDecorationTheme.hintStyle?.color ??
                  theme.colors.secondary,
      ),
    );
    final field = Row(
      children: [
        Expanded(
          child: FluxPressable(
            key: const ValueKey('browser-start-search'),
            onTap: onSearch,
            quiet: !desktop && FluxSearchSurface.useFor(context),
            borderRadius: context.shapes.borderRadius(999),
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: desktop ? 16 : const SearchCapsule().textInset(1),
                end: 8,
              ),
              child: Row(
                children: [
                  if (desktop) ...[
                    AppIcon(
                      AppIcons.magnifier,
                      size: 20,
                      color: colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(child: hint),
                ],
              ),
            ),
          ),
        ),
        const FluxDivider.vertical(indent: 14, endIndent: 14, width: 1),
        const SizedBox(width: 4),
        BrowserEngineMenu(
          engine: engine,
          onChanged: onEngineChanged,
          compact: true,
        ),
        const SizedBox(width: 8),
      ],
    );
    // 手机和平板从原框飞入编辑栏，提示和光标从第一帧起共用同一条基线。
    if (!desktop) {
      return SearchCapsule(editProgress: 1, hintOpacity: 0, editor: field);
    }
    return FluxInputShell(
      radius: 999,
      color: colors.surface,
      surfaceBuilder: FluxSearchSurface.useFor(context)
          ? (_, child) =>
                FluxSearchSurface(backgroundColor: colors.surface, child: child)
          : null,
      child: field,
    );
  }
}

/// 先让列表滚回顶部。之后的下拉进入搜索，反拖先抵消已拉出的距离。
class _StartPagePhysics extends ClampingScrollPhysics {
  const _StartPagePhysics({
    required this.onPull,
    super.parent = const AlwaysScrollableScrollPhysics(),
  });
  final double Function(double) onPull;

  @override
  _StartPagePhysics applyTo(ScrollPhysics? ancestor) =>
      _StartPagePhysics(onPull: onPull, parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    final pull = offset > 0
        ? (offset - position.extentBefore).clamp(0.0, offset)
        : offset;
    return super.applyPhysicsToUserOffset(position, offset - onPull(pull));
  }
}
