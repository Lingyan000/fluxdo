import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import '../../utils/adaptive_menu.dart';
import '../common/app_bottom_sheet.dart';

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
}) {
  final l10n = context.l10n;
  return adaptivePopupMenuEntries<String>(context, [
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
    if (canReopen)
      AdaptiveMenuItem(
        value: 'reopen',
        icon: AppIcons.reopenTab,
        label: l10n.webview_reopenTab,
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
                  for (final (item, enabled) in actions)
                    SizedBox(
                      width:
                          (constraints.maxWidth - 8 * (columns - 1)) / columns,
                      child: FluxButton(
                        variant: FluxButtonVariant.plain,
                        onPressed: enabled
                            ? () => Navigator.of(context).pop(item.value)
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Column(
                            children: [
                              item.buildIcon(),
                              const SizedBox(height: 8),
                              Text(item.label, textAlign: TextAlign.center),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          const FluxDivider(),
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FluxButton(
                    variant: FluxButtonVariant.plain,
                    onPressed: () => Navigator.of(context).pop('close_tab'),
                    icon: AppIcon(AppIcons.close),
                    child: Text(l10n.webview_closePage),
                  ),
                ),
              ),
              FluxIconButton(
                label: l10n.common_close,
                onPressed: () => Navigator.of(context).pop(),
                icon: AppIcon(AppIcons.chevronDown),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
