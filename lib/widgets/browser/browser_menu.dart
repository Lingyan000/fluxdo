import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../utils/adaptive_menu.dart';
import '../common/app_bottom_sheet.dart';

List<(String, IconData, String, bool)> _browserTools(
  AppLocalizations l10n, {
  required bool hasPage,
  required bool bookmarked,
  bool compact = false,
}) => [
  (
    'toggle_bookmark',
    Symbols.star_rounded,
    bookmarked ? l10n.webview_removeBookmark : l10n.webview_addBookmark,
    hasPage,
  ),
  ('bookmarks', Symbols.bookmarks_rounded, l10n.myBrowser_bookmarks, true),
  ('history', Symbols.history_rounded, l10n.myBrowser_history, true),
  (
    'find',
    Symbols.search_rounded,
    compact ? l10n.webview_findInPageShort : l10n.webview_findInPage,
    hasPage,
  ),
  ('new_tab', Symbols.add_rounded, l10n.webview_newPage, true),
  ('share', Symbols.share_rounded, l10n.common_share, hasPage),
  ('copy_url', Symbols.content_copy_rounded, l10n.common_copyLink, hasPage),
  (
    'open_external',
    Symbols.open_in_browser_rounded,
    compact ? l10n.webview_openExternalShort : l10n.webview_openExternal,
    hasPage,
  ),
];

List<PopupMenuEntry<String>> browserToolMenuEntries(
  BuildContext context, {
  required bool hasPage,
  required bool bookmarked,
  required bool canReopen,
}) {
  final l10n = context.l10n;
  return adaptivePopupMenuEntries<String>(context, [
    if (hasPage)
      AdaptiveMenuItem(
        value: 'home',
        icon: Symbols.home_rounded,
        label: l10n.webview_startPage,
      ),
    for (final (id, icon, label, enabled) in _browserTools(
      l10n,
      hasPage: hasPage,
      bookmarked: bookmarked,
    ))
      if (enabled) AdaptiveMenuItem(value: id, icon: icon, label: label),
    if (canReopen)
      AdaptiveMenuItem(
        value: 'reopen',
        icon: Symbols.history_rounded,
        label: l10n.webview_reopenTab,
      ),
    const AdaptiveMenuDivider<String>(),
    AdaptiveMenuItem(
      value: 'close_tab',
      icon: Symbols.close_rounded,
      label: l10n.webview_closePage,
    ),
    AdaptiveMenuItem(
      value: 'close_all',
      icon: Symbols.close_fullscreen_rounded,
      label: l10n.webview_closeAll,
      destructive: true,
    ),
  ]);
}

Future<String?> showBrowserMenu(
  BuildContext context, {
  required bool hasPage,
  required bool bookmarked,
}) {
  final l10n = context.l10n;
  final actions = _browserTools(
    l10n,
    hasPage: hasPage,
    bookmarked: bookmarked,
    compact: true,
  );
  return AppBottomSheet.show<String>(
    context: context,
    title: l10n.webview_tools,
    blur: false,
    builder: (context) => SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final minWidth = MediaQuery.textScalerOf(context).scale(14) > 20
                  ? 132
                  : 76;
              final columns = ((constraints.maxWidth + 8) / (minWidth + 8))
                  .floor()
                  .clamp(2, 4);
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (id, icon, label, enabled) in actions)
                    SizedBox(
                      width:
                          (constraints.maxWidth - 8 * (columns - 1)) / columns,
                      child: TextButton(
                        onPressed: enabled
                            ? () => Navigator.of(context).pop(id)
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Column(
                            children: [
                              Icon(icon),
                              const SizedBox(height: 8),
                              Text(label, textAlign: TextAlign.center),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          const Divider(),
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: () => Navigator.of(context).pop('close_tab'),
                    icon: const Icon(Symbols.close_rounded),
                    label: Text(l10n.webview_closePage),
                  ),
                ),
              ),
              IconButton(
                tooltip: l10n.common_close,
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Symbols.keyboard_arrow_down_rounded),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
