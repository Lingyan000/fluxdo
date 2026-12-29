import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:common_ui/common_ui.dart' show showInteractionDialog;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/s.dart';
import '../providers/shortcut_provider.dart';
import '../settings/definitions/shortcut_defs.dart';
import '../widgets/settings/settings_group_page.dart';
import '../widgets/settings/settings_presentation.dart';

class ShortcutSettingsPage extends ConsumerWidget {
  final String? highlightId;

  const ShortcutSettingsPage({super.key, this.highlightId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;

    Future<void> resetAll() async {
      final confirmed = await showInteractionDialog<bool>(
        context: context,
        builder: (ctx) => FluxAlertDialog(
          title: Text(l10n.shortcuts_resetAll),
          actions: [
            FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.common_cancel),
            ),
            FluxButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.common_confirm),
            ),
          ],
        ),
      );
      if (confirmed == true && context.mounted) {
        await ref.read(shortcutProvider.notifier).resetAll();
      }
    }

    return SettingsGroupPage(
      title: l10n.settings_shortcuts,
      groupsBuilder: buildShortcutGroups,
      highlightId: highlightId,
      maxContentWidth: 860,
      actions: [
        SettingsPresentation.restoreAction(
          context,
          label: l10n.shortcuts_resetAll,
          onPressed: resetAll,
          standaloneIcon: true,
        ),
      ],
    );
  }
}
