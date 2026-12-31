import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/web_bookmark.dart';
import '../../models/web_history_item.dart';
import '../../services/browser_navigation.dart';
import '../../services/browser_tabs.dart';
import 'browser_layout.dart';
import 'browser_site_row.dart';

/// 地址编辑时只匹配本地收藏和历史，不在输入期间发送网络请求。
class BrowserAddressPanel extends StatefulWidget {
  const BrowserAddressPanel({
    super.key,
    this.compact = false,
    this.shrinkWrap = false,
    required this.query,
    required this.currentUrl,
    required this.currentTitle,
    required this.engine,
    required this.bookmarks,
    required this.history,
    required this.onNavigate,
    required this.onEdit,
    required this.onEngineChanged,
    required this.onCopyCurrent,
    required this.onReturnToPage,
    required this.openPages,
    required this.onSwitch,
    required this.onExpand,
  });

  final String query;
  final bool compact, shrinkWrap;
  final String currentUrl;
  final String currentTitle;
  final BrowserSearchEngine engine;
  final List<WebBookmark> bookmarks;
  final List<WebHistoryItem> history;
  final ValueChanged<String> onNavigate;
  final ValueChanged<String> onEdit;
  final ValueChanged<BrowserSearchEngine> onEngineChanged;
  final VoidCallback onCopyCurrent;
  final VoidCallback onReturnToPage, onExpand;
  final Map<String, BrowserTabSession> openPages;
  final ValueChanged<BrowserTabSession> onSwitch;

  @override
  BrowserAddressPanelState createState() => BrowserAddressPanelState();
}

class BrowserAddressPanelState extends State<BrowserAddressPanel> {
  final _selectedKey = GlobalKey();
  Map<String, VoidCallback> _options = {};
  String? _selected;

  void moveSelection(int direction) {
    if (_options.isEmpty) return;
    final ids = _options.keys.toList();
    final index = _selected == null
        ? (direction > 0 ? -1 : ids.length)
        : ids.indexOf(_selected!);
    setState(
      () => _selected = ids[(index + direction).clamp(0, ids.length - 1)],
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _selectedKey.currentContext;
      if (row != null) {
        Scrollable.ensureVisible(
          row,
          alignment: direction > 0 ? 1 : 0,
          alignmentPolicy: direction > 0
              ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
              : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        );
      }
    });
  }

  bool submitSelection() {
    final action = _options[_selected];
    if (action == null) return false;
    action();
    return true;
  }

  @override
  void didUpdateWidget(covariant BrowserAddressPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query) _selected = null;
  }

  Color _highlight(BuildContext context) =>
      FluxTheme.of(context).colorScheme.secondaryContainer;

  @override
  Widget build(BuildContext context) {
    final BrowserAddressPanel(
      :query,
      :currentUrl,
      :currentTitle,
      :engine,
      :bookmarks,
      :history,
      :compact,
      :onNavigate,
      :onReturnToPage,
      :onCopyCurrent,
    ) = widget;
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);
    final text = query.trim();
    final showCurrent = currentUrl.isNotEmpty && text == currentUrl;
    final hasQuery = text.isNotEmpty && !showCurrent;
    final filter = showCurrent ? '' : text.toLowerCase();
    bool matches(String title, String url) =>
        filter.isEmpty || '$title $url'.toLowerCase().contains(filter);
    final shownUrls = <String>{};
    final favorites = bookmarks
        .where(
          (item) =>
              !(showCurrent && item.url == currentUrl) &&
              matches(item.title, item.url) &&
              shownUrls.add(item.url),
        )
        .take(5)
        .map((item) => (item.title, item.url, l10n.myBrowser_bookmarks))
        .toList();
    final recent = history
        .where(
          (item) =>
              item.url != currentUrl &&
              matches(item.title, item.url) &&
              shownUrls.add(item.url),
        )
        .take(8)
        .map((item) => (item.title, item.url, l10n.myBrowser_history))
        .toList();
    final otherTabs = widget.openPages.values
        .where(
          (page) =>
              page.url != currentUrl &&
              !shownUrls.contains(page.url) &&
              matches(page.title, page.url),
        )
        .take(5)
        .map((page) => (page.title, page.url, l10n.webview_openPages))
        .toList();
    final target = BrowserNavigationTarget.parse(text, engine);
    // 键盘选中和指针点选必须落到同一个标签，包括命中收藏或历史的已打开页面。
    final groups = [
      favorites,
      recent,
      otherTabs,
    ].where((rows) => rows.isNotEmpty);
    final suggestions = groups.expand((rows) => rows).toList();
    if (compact) {
      _options = {
        if (hasQuery && target != null) 'input': () => onNavigate(text),
        if (showCurrent) 'current': onReturnToPage,
        for (final (_, url, _) in suggestions) url: () => _visit(url),
      };
    }
    final firstHeading = showCurrent
        ? l10n.webview_currentPage
        : hasQuery
        ? l10n.common_search
        : suggestions.firstOrNull?.$3 ?? l10n.webview_browser;

    final background = theme.colorScheme.surfaceContainerLow;
    return FluxSurface(
      color: background,
      child: Align(
        alignment: Alignment.topCenter,
        heightFactor: compact || widget.shrinkWrap ? 1 : null,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: compact ? double.infinity : browserAddressMaxWidth,
          ),
          child: FluxListStyle(
            dense: compact ? true : null,
            child: CustomScrollView(
              key: const ValueKey('browser-address-suggestions'),
              primary: compact || widget.shrinkWrap ? false : null,
              shrinkWrap: compact || widget.shrinkWrap,
              keyboardDismissBehavior: compact
                  ? ScrollViewKeyboardDismissBehavior.manual
                  : ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                // 滚动历史记录时仍可直接切换搜索引擎或进入全屏输入。
                if (!compact)
                  FluxPinnedHeader(
                    child: ColoredBox(
                      color: background,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          browserAddressGutter,
                          4,
                          browserAddressGutter,
                          6,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: BrowserEngineMenu(
                                engine: engine,
                                onChanged: widget.onEngineChanged,
                              ),
                            ),
                            Flexible(
                              child: FluxButton(
                                key: const ValueKey('browser-expand-address'),
                                variant: FluxButtonVariant.plain,
                                icon: AppIcon(AppIcons.expand, size: 18),
                                onPressed: widget.onExpand,
                                child: Text(
                                  l10n.webview_expandEditor,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                SliverPadding(
                  padding: compact
                      ? const EdgeInsets.all(6)
                      : const EdgeInsets.fromLTRB(
                          browserAddressGutter,
                          0,
                          browserAddressGutter,
                          24,
                        ),
                  sliver: SliverList.list(
                    children: [
                      if (compact)
                        Padding(
                          padding: const EdgeInsets.only(left: 12, bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  firstHeading,
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              Flexible(
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: BrowserEngineMenu(
                                    engine: engine,
                                    onChanged: widget.onEngineChanged,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (hasQuery)
                        FluxListItem(
                          color: browserGroupColor(context),
                          index: 0,
                          count: 1,
                          key: const ValueKey('browser-navigation-suggestion'),
                          child: FluxListRow(
                            key: _selected == 'input' ? _selectedKey : null,
                            selected: _selected == 'input',
                            selectedFill: _highlight(context),
                            leading: AppIcon(
                              target?.isSearch == true
                                  ? AppIcons.magnifier
                                  : AppIcons.network,
                              fill: _selected == 'input' ? 1 : 0,
                            ),
                            title: Text(
                              text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              target == null
                                  ? l10n.webview_invalidAddress
                                  : target.isSearch
                                  ? l10n.webview_searchWith(engine.label)
                                  : l10n.webview_go,
                            ),
                            trailing: AppIcon(AppIcons.forward),
                            onTap: target == null
                                ? null
                                : () => onNavigate(text),
                          ),
                        ),
                      if (showCurrent)
                        FluxListItem(
                          color: browserGroupColor(context),
                          index: 0,
                          count: 1,
                          key: const ValueKey('browser-current-page'),
                          child: BrowserSiteRow(
                            key: _selected == 'current' ? _selectedKey : null,
                            selected: _selected == 'current',
                            url: currentUrl,
                            title: currentTitle,
                            onTap: onReturnToPage,
                            trailing: FluxIconButton(
                              label: l10n.common_copyLink,
                              onPressed: onCopyCurrent,
                              icon: AppIcon(AppIcons.copy),
                            ),
                          ),
                        ),
                      if (compact) ...[
                        for (final rows in groups) ...[
                          if (rows.first.$3 != firstHeading)
                            _heading(rows.first.$3),
                          ..._suggestions(context, rows),
                        ],
                      ] else if (suggestions.isNotEmpty) ...[
                        _heading(
                          hasQuery
                              ? l10n.webview_searchSuggestions
                              : l10n.webview_bookmarksAndHistory,
                        ),
                        ..._suggestions(context, suggestions),
                      ],
                      if (!compact && suggestions.isEmpty && text.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 28,
                            vertical: 40,
                          ),
                          child: Column(
                            children: [
                              AppIcon(
                                AppIcons.compass,
                                size: 48,
                                color: context.emphasis.accent,
                              ),
                              const SizedBox(height: 20),
                              Text(
                                l10n.webview_addressHint,
                                style: theme.textTheme.titleMedium,
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                l10n.webview_searchWith(engine.label),
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 8),
    child: FluxSectionHeader(title: title),
  );

  void _visit(String url) {
    final page = widget.openPages[url];
    if (page == null) {
      widget.onNavigate(url);
    } else {
      widget.onSwitch(page);
    }
  }

  // 建议列表由外层 SliverList 按需构建。快速输入时直接替换候选，不保留退场行。
  Iterable<Widget> _suggestions(
    BuildContext context,
    List<(String, String, String)> rows,
  ) sync* {
    final fill = browserGroupColor(context);
    for (final (index, (title, url, source)) in rows.indexed) {
      yield FluxListItem(
        key: ValueKey(url),
        index: index,
        count: rows.length,
        gap: FluxListGroup.defaultGap,
        color: fill,
        child: BrowserSiteRow(
          key: _selected == url ? _selectedKey : null,
          selected: _selected == url,
          title: title,
          url: url,
          detail: url.replaceFirst(RegExp(r'^https?://'), ''),
          annotation: widget.openPages.containsKey(url)
              ? context.l10n.webview_tabOpen
              : widget.compact
              ? null
              : source,
          trailing: FluxIconButton(
            label: context.l10n.webview_editAddress,
            icon: AppIcon(AppIcons.useSearchTerm, size: 20),
            onPressed: () => widget.onEdit(url),
          ),
          onTap: () => _visit(url),
        ),
      );
    }
  }
}

class BrowserEngineMenu extends StatelessWidget {
  const BrowserEngineMenu({
    super.key,
    required this.engine,
    required this.onChanged,
    this.compact = false,
  });
  final BrowserSearchEngine engine;
  final ValueChanged<BrowserSearchEngine> onChanged;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return FluxMenuButton<BrowserSearchEngine>(
      key: ValueKey(compact ? 'browser-start-engine' : 'browser-search-engine'),
      tooltip: context.l10n.webview_defaultSearchEngine,
      onSelected: onChanged,
      position: FluxMenuPosition.under,
      padding: EdgeInsets.zero,
      // 按钮在胶囊内绘制状态反馈，外层保留完整的触控热区。
      style: FluxButtonStyle.fixed(
        backgroundColor: compact
            ? FluxSwatches.transparent
            : theme.colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: context.shapes.borderRadius(20),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        minimumSize: Size.zero,
        maximumSize: const Size(180, double.infinity),
        density: FluxDensity.touch,
        target: FluxDensity.touch,
      ),
      itemBuilder: (context) => [
        FluxMenuItem<BrowserSearchEngine>(
          enabled: false,
          child: Text(
            context.l10n.webview_defaultSearchEngine,
            style: theme.textTheme.labelMedium,
          ),
        ),
        for (final item in BrowserSearchEngine.values)
          FluxCheckedMenuItem(
            value: item,
            checked: item == engine,
            child: Text(item.label),
          ),
      ],
      icon: compact
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  engine.label.characters.first,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: context.emphasis.selected,
                  ),
                ),
                const SizedBox(width: 6),
                AppIcon(AppIcons.chevronDown, size: 14),
              ],
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  engine.label.characters.first,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: context.emphasis.selected,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    engine.label,
                    style: theme.textTheme.labelLarge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 4),
                AppIcon(AppIcons.chevronDown, size: 16),
              ],
            ),
    );
  }
}
