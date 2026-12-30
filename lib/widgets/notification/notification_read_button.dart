import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../providers/message_bus/notification_providers.dart';
import '../../providers/recent_notifications_provider.dart';
import '../../services/toast_service.dart';

extension NotificationPanelTabLabel on NotificationPanelTab {
  String label(BuildContext context) => switch (this) {
    NotificationPanelTab.all => context.l10n.common_all,
    NotificationPanelTab.replies => context.l10n.notification_tabReplies,
    NotificationPanelTab.likes => context.l10n.notification_tabLikes,
    NotificationPanelTab.messages =>
      context.l10n.notification_typePrivateMessage,
    NotificationPanelTab.bookmarks => context.l10n.notification_tabBookmarks,
    NotificationPanelTab.other => context.l10n.notification_tabOther,
  };
}

class NotificationReadButton extends ConsumerWidget {
  const NotificationReadButton({
    super.key,
    required this.tab,
    required this.enabled,
    this.iconSize,
  });

  final NotificationPanelTab tab;
  final bool enabled;
  final double? iconSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final busy = ref.watch(notificationReadProvider);
    final l10n = context.l10n;
    return FluxIconButton(
      icon: busy
          ? const FluxSpinner(size: 18)
          : AppIcon(AppIcons.checkAll, size: iconSize),
      label: busy
          ? l10n.notification_markingRead
          : tab == NotificationPanelTab.all
          ? l10n.notification_markAllRead
          : l10n.notification_markCategoryRead(tab.label(context)),
      onPressed: !enabled || busy
          ? null
          : () async {
              try {
                await ref.read(notificationReadProvider.notifier).markRead(tab);
              } catch (_) {
                if (context.mounted) {
                  ToastService.showError(l10n.notification_markReadFailed);
                }
              }
            },
    );
  }
}
