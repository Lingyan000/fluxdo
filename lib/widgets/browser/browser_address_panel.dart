import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/web_bookmark.dart';
import '../../models/web_history_item.dart';
import '../../services/browser_navigation.dart';
import 'browser_layout.dart';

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
  final VoidCallback onReturnToPage;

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
        .toList();
    final recent = history
        .where(
          (item) =>
              item.url != currentUrl &&
              matches(item.title, item.url) &&
              shownUrls.add(item.url),
        )
        .take(8)
        .toList();
    final target = BrowserNavigationTarget.parse(text, engine);
    if (compact) {
      _options = {
        if (hasQuery && target != null) 'input': () => onNavigate(text),
        if (showCurrent) 'current': onReturnToPage,
        for (final item in favorites) item.url: () => onNavigate(item.url),
        for (final item in recent) item.url: () => onNavigate(item.url),
      };
    }
    final firstHeading = showCurrent
        ? l10n.webview_currentPage
        : hasQuery
        ? l10n.common_search
        : favorites.isNotEmpty
        ? l10n.myBrowser_bookmarks
        : recent.isNotEmpty
        ? l10n.myBrowser_history
        : l10n.webview_browser;

    return FluxSurface(
      color: theme.colorScheme.surface,
      child: Align(
        alignment: Alignment.topCenter,
        heightFactor: compact || widget.shrinkWrap ? 1 : null,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: compact ? double.infinity : browserAddressMaxWidth,
          ),
          child: FluxListStyle(
            dense: compact ? true : null,
            child: ListView(
              key: const ValueKey('browser-address-suggestions'),
              primary: compact || widget.shrinkWrap ? false : null,
              shrinkWrap: compact || widget.shrinkWrap,
              padding: compact
                  ? const EdgeInsets.all(6)
                  : const EdgeInsets.fromLTRB(
                      browserAddressGutter,
                      4,
                      browserAddressGutter,
                      24,
                    ),
              keyboardDismissBehavior: compact
                  ? ScrollViewKeyboardDismissBehavior.manual
                  : ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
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
                          child: _engineMenu(context),
                        ),
                      ),
                    ],
                  ),
                ),
                if (hasQuery)
                  FluxCard(
                    color: FluxTheme.of(context).colors.panelHighest,
                    key: const ValueKey('browser-navigation-suggestion'),
                    margin: EdgeInsets.zero,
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
                      onTap: target == null ? null : () => onNavigate(text),
                    ),
                  ),
                if (showCurrent)
                  FluxCard(
                    color: FluxTheme.of(context).colors.panelHighest,
                    key: const ValueKey('browser-current-page'),
                    margin: EdgeInsets.zero,
                    child: FluxListRow(
                      key: _selected == 'current' ? _selectedKey : null,
                      selected: _selected == 'current',
                      selectedFill: _highlight(context),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                      ),
                      minLeadingWidth: 24,
                      gap: 12,
                      leading: AppIcon(
                        AppIcons.link,
                        fill: _selected == 'current' ? 1 : 0,
                      ),
                      onTap: onReturnToPage,
                      title: Text(
                        currentTitle.isEmpty
                            ? browserDisplayHost(currentUrl)
                            : currentTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        browserDisplayHost(currentUrl),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: FluxIconButton(
                        label: l10n.common_copyLink,
                        onPressed: onCopyCurrent,
                        icon: AppIcon(AppIcons.copy),
                      ),
                    ),
                  ),
                if (favorites.isNotEmpty) ...[
                  if (showCurrent || hasQuery)
                    _heading(context, l10n.myBrowser_bookmarks),
                  for (final item in favorites)
                    _suggestion(
                      context,
                      item.title,
                      item.url,
                      AppIcons.star,
                    ),
                ],
                if (recent.isNotEmpty) ...[
                  if (showCurrent || hasQuery || favorites.isNotEmpty)
                    _heading(context, l10n.myBrowser_history),
                  for (final item in recent)
                    _suggestion(
                      context,
                      item.title,
                      item.url,
                      AppIcons.history,
                    ),
                ],
                if (!compact &&
                    favorites.isEmpty &&
                    recent.isEmpty &&
                    text.isEmpty)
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
        ),
      ),
    );
  }

  Widget _engineMenu(BuildContext context) {
    final theme = FluxTheme.of(context);
    return FluxMenuButton<BrowserSearchEngine>(
      key: const ValueKey('browser-search-engine'),
      tooltip: context.l10n.webview_defaultSearchEngine,
      onSelected: widget.onEngineChanged,
      position: FluxMenuPosition.under,
      padding: EdgeInsets.zero,
      // 按钮在胶囊内绘制状态反馈，外层保留完整的触控热区。
      style: FluxButtonStyle.fixed(
        backgroundColor: theme.colorScheme.surfaceContainerLow,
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
            checked: item == widget.engine,
            child: Text(item.label),
          ),
      ],
      icon: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(AppIcons.magnifier, size: 16),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              widget.engine.label,
              style: theme.textTheme.labelLarge,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 4),
          AppIcon(AppIcons.unfold, size: 16),
        ],
      ),
    );
  }

  Widget _heading(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
    child: Text(
      title,
      style: FluxTheme.of(context).textTheme.labelLarge
          ?.copyWith(color: FluxTheme.of(context).colorScheme.primary),
    ),
  );

  Widget _suggestion(
    BuildContext context,
    String title,
    String url,
    AppIconSpec icon,
  ) => FluxListRow(
    key: _selected == url ? _selectedKey : null,
    selected: _selected == url,
    selectedFill: _highlight(context),
    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
    minLeadingWidth: 24,
    gap: 12,
    shape: RoundedRectangleBorder(
      borderRadius: context.shapes.borderRadius(16),
    ),
    leading: AppIcon(icon, size: 22, fill: _selected == url ? 1 : 0),
    title: Text(
      title.isEmpty ? browserDisplayHost(url) : title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    subtitle: Text(
      url.replaceFirst(RegExp(r'^https?://'), ''),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    trailing: FluxIconButton(
      label: context.l10n.webview_editAddress,
      icon: AppIcon(AppIcons.useSearchTerm, size: 20),
      onPressed: () => widget.onEdit(url),
    ),
    onTap: () => widget.onNavigate(url),
  );
}
