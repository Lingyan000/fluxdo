import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../l10n/s.dart';
import '../modules/metaverse/plugin/metaverse_plugin_store.dart';
import '../modules/metaverse/plugin/providers/metaverse_plugin_providers.dart';
import '../modules/metaverse/plugin/ui/metaverse_plugin_icon.dart';
import '../modules/metaverse/plugin/ui/metaverse_plugin_page.dart';
import 'nav_entry.dart';
import 'nav_entry_registry.dart';

/// 导航只消费已安装插件的静态清单，不启动运行时，也不执行插件代码。
final navEntriesProvider = Provider<List<NavEntry>>(
  (ref) => [
    ...NavEntryRegistry.buildAll(),
    ...pluginNavigationEntries(ref.watch(metaversePluginsProvider)),
  ],
);

List<NavEntry> pluginNavigationEntries(
  Iterable<InstalledMetaversePlugin> plugins,
) => [
  for (final plugin in plugins)
    for (final page in plugin.manifest.pages)
      if (page.navigation case final navigation?)
        NavEntry(
          id: pluginNavigationId(plugin.id, page.id),
          kind: NavEntryKind.page,
          icon: AppIcons.plugin,
          customIcon: _pluginIcon(plugin, navigation.icon),
          iconBuilder: (ref, _, icon) => _withBadge(ref, plugin, page.id, icon),
          label: (context) => plugin.manifest.text('pages.${page.id}.navigation.label', navigation.label, context.l10n.localeName),
          description: (context) =>
              plugin.enabled &&
                  plugin.suspendedReason == null &&
                  plugin.manifest.runtimeSupported
              ? plugin.manifest.localizedName(context.l10n.localeName)
              : '${plugin.manifest.localizedName(context.l10n.localeName)} · ${context.l10n.metaverse_navigationUnavailable}',
          available:
              plugin.enabled &&
              plugin.suspendedReason == null &&
              plugin.manifest.runtimeSupported,
          requiresLogin: plugin.manifest.accountScoped,
          lazy: true,
          pageBuilder: (_, active) => MetaversePluginPage(
            pluginId: plugin.id,
            page: page.id,
            workspace: true,
          ),
        ),
];

Widget? _pluginIcon(InstalledMetaversePlugin plugin, String? name) {
  final asset = plugin.shellIcons.resolve(name ?? plugin.manifest.icon);
  if (asset == null) return null;
  // SVG 只有两帧，取整组填充过渡的中点切换。悬浮底栏始终给 0。
  return Builder(
    builder: (context) => MetaversePluginIcon(
      asset: asset,
      filled: (IconTheme.of(context).fill ?? 0) >= .5,
    ),
  );
}

Widget _withBadge(
  WidgetRef ref,
  InstalledMetaversePlugin plugin,
  String page,
  Widget icon,
) {
  if (!plugin.manifest.requiredFeatures.contains('navigationBadge')) {
    return icon;
  }
  final driver = ref.watch(metaverseTaskDriverProvider);
  if (driver == null) return icon;
  return ValueListenableBuilder<Map<String, int>>(
    valueListenable: driver.badges,
    child: icon,
    builder: (_, counts, child) {
      final count = counts[pluginNavigationId(plugin.id, page)] ?? 0;
      return FluxBadge.count(count: count, isLabelVisible: count > 0, child: child);
    },
  );
}
