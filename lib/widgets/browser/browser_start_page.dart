import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/web_bookmark.dart';
import '../../models/web_history_item.dart';
import '../../services/browser_navigation.dart';
import '../../services/browser_tabs.dart';
import 'browser_layout.dart';

class BrowserStartPage extends StatelessWidget {
  const BrowserStartPage({
    super.key,
    this.desktop = false,
    this.searchProgress,
    this.pullProgress,
    required this.bookmarks,
    required this.history,
    required this.pages,
    required this.onSearch,
    required this.onNavigate,
    required this.onResume,
    required this.onBookmarks,
    required this.onHistory,
    required this.onPull,
    required this.onPullEnd,
    required this.onPullCancel,
  });
  final bool desktop;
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
    final header = Row(
      mainAxisSize: desktop ? MainAxisSize.min : MainAxisSize.max,
      children: [
        Container(
          width: 48,
          height: 48,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHigh,
            borderRadius: context.shapes.borderRadius(16),
          ),
          child: AppIcon(
            AppIcons.compass,
            size: 28,
            color: context.emphasis.accent,
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            l10n.webview_startPage,
            style: desktop
                ? theme.textTheme.headlineMedium
                : theme.textTheme.headlineSmall,
          ),
        ),
      ],
    );
    final search = AnimatedBuilder(
      animation: searchProgress ?? kAlwaysDismissedAnimation,
      builder: (_, child) => Opacity(
        opacity:
            1 -
            const Interval(
              0,
              .7,
              curve: Curves.easeInOut,
            ).transform(searchProgress?.value ?? 0),
        child: child,
      ),
      child: SizedBox(height: 56, child: BrowserStartSearch(onTap: onSearch)),
    );
    final favorites = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(context, l10n.webview_favorites, onBookmarks),
        if (bookmarks.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              l10n.webview_favoritesEmpty,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else if (desktop)
          for (final bookmark in bookmarks.take(6))
            FluxListRow(
              contentPadding: EdgeInsets.zero,
              leading: _SiteMark(url: bookmark.url),
              title: Text(
                bookmark.title.isEmpty
                    ? browserDisplayHost(bookmark.url)
                    : bookmark.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                browserDisplayHost(bookmark.url),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => onNavigate(bookmark.url),
            )
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final columns =
                  (constraints.maxWidth /
                          (MediaQuery.textScalerOf(context).scale(14) > 20
                              ? 120
                              : 82))
                      .floor()
                      .clamp(2, 6);
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final bookmark in bookmarks.take(columns * 2))
                    SizedBox(
                      width:
                          (constraints.maxWidth - (columns - 1) * 8) / columns,
                      child: FluxButton(
                        variant: FluxButtonVariant.plain,
                        onPressed: () => onNavigate(bookmark.url),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            children: [
                              _SiteMark(url: bookmark.url),
                              const SizedBox(height: 10),
                              Text(
                                bookmark.title.isEmpty
                                    ? browserDisplayHost(bookmark.url)
                                    : bookmark.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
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
      ],
    );
    final activity = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (pages.isNotEmpty) ...[
          if (!desktop) const SizedBox(height: 20),
          _heading(context, l10n.webview_continueBrowsing, null),
          for (final page in pages.reversed.take(2))
            FluxListRow(
              contentPadding: EdgeInsets.zero,
              leading: AppIcon(AppIcons.tab),
              title: Text(
                page.title.isEmpty ? browserDisplayHost(page.url) : page.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                browserDisplayHost(page.url),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: AppIcon(AppIcons.forward),
              onTap: () => onResume(page),
            ),
        ],
        if (pages.isNotEmpty || !desktop) const SizedBox(height: 20),
        _heading(context, l10n.webview_recentPages, onHistory),
        if (history.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              l10n.myBrowser_historyEmpty,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        for (final item in history.take(4))
          FluxListRow(
            contentPadding: EdgeInsets.zero,
            leading: AppIcon(AppIcons.history),
            title: Text(
              item.title.isEmpty ? browserDisplayHost(item.url) : item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              browserDisplayHost(item.url),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => onNavigate(item.url),
          ),
      ],
    );
    Widget section(Widget child) => FluxSurface(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: context.shapes.borderRadius(16),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: child,
      ),
    );
    return FluxSurface(
      color: PageBackgroundScope.contentColor(
        context,
        theme.colorScheme.surface,
      ),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final columns =
              desktop &&
              bounds.maxWidth >= browserWideToolbarWidth &&
              MediaQuery.textScalerOf(context).scale(14) <= 22;
          final content = Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: desktop ? 1000 : browserAddressMaxWidth + 48,
              ),
              child: ListView(
                key: const PageStorageKey('browser-start-scroll'),
                physics: desktop ? null : _StartPagePhysics(onPull: onPull),
                padding: EdgeInsets.fromLTRB(
                  columns ? 36 : 20,
                  desktop ? (bounds.maxHeight * .09).clamp(24.0, 72.0) : 24,
                  columns ? 36 : 20,
                  32,
                ),
                children: [
                  header,
                  if (!desktop) ...[const SizedBox(height: 24), search],
                  SizedBox(height: desktop ? 36 : 20),
                  if (columns)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: section(favorites)),
                        const SizedBox(width: 20),
                        Expanded(child: section(activity)),
                      ],
                    )
                  else ...[
                    favorites,
                    activity,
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
      ),
    );
  }

  Widget _heading(BuildContext context, String text, VoidCallback? action) =>
      Row(
        children: [
          Expanded(
            child: Text(text, style: FluxTheme.of(context).textTheme.titleSmall),
          ),
          if (action != null)
            FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: action,
              child: Text(context.l10n.webview_viewAll),
            ),
        ],
      );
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

class _SiteMark extends StatelessWidget {
  const _SiteMark({required this.url});
  final String url;

  @override
  Widget build(BuildContext context) {
    final host = browserDisplayHost(url);
    return Container(
      alignment: Alignment.center,
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: FluxTheme.of(context).colorScheme.surfaceContainerLow,
        border: Border.all(color: FluxTheme.of(context).colorScheme.outlineVariant),
        borderRadius: context.shapes.borderRadius(14),
      ),
      child: ExcludeSemantics(
        child: host.isEmpty
            ? AppIcon(AppIcons.network, color: context.emphasis.accent)
            : Text(
                host.characters.first.toUpperCase(),
                style: FluxTheme.of(context).textTheme.titleMedium
                    ?.copyWith(color: context.emphasis.accent),
              ),
      ),
    );
  }
}

/// 起始页搜索入口；真正的输入始终在顶栏编辑区完成。
class BrowserStartSearch extends StatelessWidget {
  const BrowserStartSearch({super.key, this.onTap});
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => FluxInputShell(
    radius: 24,
    color: FluxTheme.of(context).colorScheme.surfaceContainerHigh,
    child: Semantics(
      button: true,
      label: context.l10n.webview_addressHint,
      child: FluxPressable(
        key: onTap == null ? null : const ValueKey('browser-start-search'),
        onTap: onTap,
        borderRadius: context.shapes.borderRadius(24),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              AppIcon(
                AppIcons.magnifier,
                size: 22,
                color: FluxTheme.of(context).colorScheme.onSurface,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  context.l10n.webview_addressHint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FluxTheme.of(context).textTheme.bodyLarge?.copyWith(
                    color: FluxTheme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              AppIcon(AppIcons.forward, size: 20),
            ],
          ),
        ),
      ),
    ),
  );
}
