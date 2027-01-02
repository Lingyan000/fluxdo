import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart' show AppEmptyIcon;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../l10n/s.dart';
import '../../../../services/toast_service.dart';
import '../providers/metaverse_plugin_providers.dart';

class MetaverseCardLayoutPage extends ConsumerStatefulWidget {
  const MetaverseCardLayoutPage({super.key});
  @override
  ConsumerState<MetaverseCardLayoutPage> createState() => _CardLayoutState();
}

class _CardLayoutState extends ConsumerState<MetaverseCardLayoutPage> {
  bool busy = false;
  Future<void> save(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ToastService.showError(context.l10n.metaverse_permissionSaveFailed);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final layout = ref.watch(metaverseCardLayoutProvider);
    final installed = {
      for (final p in ref.watch(metaversePluginsProvider)) p.id: p,
    };
    return FluxScaffold(
      appBar: FluxPageBar(title: Text(context.l10n.metaverse_arrangeCards)),
      scrollBody: (topInset) => layout.isEmpty
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: FluxEmptyState(
                icon: AppEmptyIcon(AppIcons.plugin),
                title: context.l10n.metaverse_marketEmpty,
              ),
            )
          : CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
                  sliver: SliverToBoxAdapter(
                    child: Text(context.l10n.metaverse_cardLayoutNote),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  sliver: SliverReorderableList(
                    itemCount: layout.length,
                    onReorderItem: (oldIndex, newIndex) => save(
                      () => ref
                          .read(metaverseCardLayoutProvider.notifier)
                          .reorder(oldIndex, newIndex),
                    ),
                    itemBuilder: (context, index) {
                      final item = layout[index], plugin = installed[item.id]!;
                      return FluxListItem(
                        key: ValueKey(item.id),
                        index: index,
                        count: layout.length,
                        gap: FluxListGroup.defaultGap,
                        color: PageBackgroundScope.contentColor(
                          context,
                          FluxTheme.of(context).colorScheme.surfaceContainerLow,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: FluxSwitchRow(
                                title: Text(
                                  plugin.manifest.localizedName(
                                    context.l10n.localeName,
                                  ),
                                ),
                                value: item.visible,
                                onChanged: busy
                                    ? null
                                    : (value) => save(
                                        () => ref
                                            .read(
                                              metaverseCardLayoutProvider
                                                  .notifier,
                                            )
                                            .setVisible(item.id, value),
                                      ),
                              ),
                            ),
                            ReorderableDragStartListener(
                              index: index,
                              enabled: !busy,
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: AppIcon(
                                  AppIcons.grabBar,
                                  semanticLabel:
                                      context.l10n.metaverse_arrangeCards,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
