import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';

/// 分类、标签和话题共用的顶部订阅入口。
class NotificationLevelButton extends StatelessWidget {
  const NotificationLevelButton({
    super.key,
    required this.level,
    required this.label,
    this.onPressed,
    this.isLoading = false,
    this.errorTooltip,
  });

  final int? level;
  final String? label;
  final VoidCallback? onPressed;
  final bool isLoading;
  final String? errorTooltip;

  @override
  Widget build(BuildContext context) {
    final title = context.l10n.topic_notificationSettings;
    final subscribed = errorTooltip == null && (level ?? 1) >= 2;
    return FluxIconButton(
      label: errorTooltip ?? (label == null ? title : '$title: $label'),
      onPressed: isLoading ? null : onPressed,
      color: subscribed ? FluxTheme.of(context).colorScheme.primary : null,
      icon: isLoading
          ? const SizedBox.square(
              dimension: 20,
              child: FluxCircularProgress(size: 36, strokeWidth: 2),
            )
          : AppIcon(
              errorTooltip == null
                  ? notificationLevelIcon(level)
                  : AppIcons.syncError,
              fill: subscribed ? 1 : 0,
            ),
    );
  }
}

AppIconSpec notificationLevelIcon(int? level) => switch (level) {
  0 => AppIcons.notificationOff,
  2 => AppIcons.notificationTracking,
  3 => AppIcons.notificationWatching,
  4 => AppIcons.notificationNewTopic,
  _ => AppIcons.notification,
};

class NotificationLevelOption<T> {
  const NotificationLevelOption({
    required this.value,
    required this.icon,
    required this.label,
    required this.description,
  });

  final T value;
  final AppIconSpec icon;
  final String label;
  final String description;
}

/// 页面、侧栏和快捷手势共用的订阅选择面板。
void showNotificationLevelSelectionSheet<T>({
  required BuildContext context,
  required T currentLevel,
  required List<NotificationLevelOption<T>> options,
  required ValueChanged<T> onSelected,
}) {
  showAppBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: FluxSwatches.transparent,
    builder: (sheetContext) {
      final theme = FluxTheme.of(sheetContext);
      return FluxSheetScaffold(
        title: sheetContext.l10n.topic_notificationSettings,
        showCloseButton: false,
        contentPadding: EdgeInsets.zero,
        scrollBuilder: (_, topInset) => SingleChildScrollView(
          padding: EdgeInsets.only(top: topInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: options.map((option) {
              final isSelected = option.value == currentLevel;
              return FluxListRow(
                leading: AppIcon(
                  option.icon,
                  fill: isSelected ? 1 : 0,
                  color: isSelected ? context.emphasis.selected : null,
                ),
                title: Text(
                  option.label,
                  style: TextStyle(
                    fontWeight: isSelected
                        ? FontWeight.w600
                        : FontWeight.normal,
                    color: isSelected ? context.emphasis.selected : null,
                  ),
                ),
                subtitle: Text(
                  option.description,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                trailing: isSelected
                    ? AppIcon(AppIcons.check, color: context.emphasis.selected)
                    : null,
                onTap: () {
                  Navigator.pop(sheetContext);
                  if (option.value != currentLevel) onSelected(option.value);
                },
              );
            }).toList(),
          ),
        ),
      );
    },
  );
}
