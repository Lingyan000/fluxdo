import 'package:flutter/widgets.dart';
import 'package:app_icons/app_icons.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show AlternateLinkScope;

import '../../l10n/s.dart';
import '../../utils/platform_utils.dart';
import '../../utils/link_launcher.dart';
import '../../utils/adaptive_menu.dart';
import '../../utils/url_helper.dart';

enum BrowserEntry {
  app,
  topic,
  profile;

  String returnLabel(AppLocalizations l10n) => switch (this) {
    app => l10n.webview_returnToApp,
    topic => l10n.webview_returnToTopic,
    profile => l10n.webview_returnToProfile,
  };
}

/// 记录实际打开浏览器的界面，返回操作仍交给原来的 Navigator。
class BrowserEntryScope extends InheritedWidget {
  const BrowserEntryScope({
    super.key,
    required this.entry,
    required super.child,
  });
  factory BrowserEntryScope.topic({required Widget child}) => BrowserEntryScope(
    entry: BrowserEntry.topic,
    child: PlatformUtils.isDesktop
        ? AlternateLinkScope(
            onOpen: (context, url) =>
                launchContentLink(context, url, background: true),
            onMenu: _showLinkMenu,
            child: child,
          )
        : child,
  );
  final BrowserEntry entry;

  static Future<void> _showLinkMenu(
    BuildContext context,
    String href,
    Offset position,
  ) async {
    final url = UrlHelper.resolveUrl(href);
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) return;
    final choice = await showAdaptiveMenu<bool>(
      context: context,
      globalPosition: position,
      items: [
        AdaptiveMenuItem(
          value: false,
          icon: Symbols.open_in_new_rounded,
          label: context.l10n.webview_openNewTab,
        ),
        AdaptiveMenuItem(
          value: true,
          icon: Symbols.tab_rounded,
          label: context.l10n.webview_openBackgroundTab,
        ),
      ],
    );
    if (choice != null && context.mounted) {
      await launchExternalLink(
        context,
        url,
        mode: LinkOpenMode.inApp,
        background: choice,
      );
    }
  }

  static BrowserEntry read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<BrowserEntryScope>()?.entry ??
      BrowserEntry.app;

  @override
  bool updateShouldNotify(BrowserEntryScope oldWidget) =>
      entry != oldWidget.entry;
}
