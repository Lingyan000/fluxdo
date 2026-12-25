import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../navigation/nav_action_bus.dart';
import '../../pages/appearance_page.dart';
import '../../providers/preferences_provider.dart';
import '../../utils/dialog_utils.dart';
import '../settings_model.dart';

/// 底栏设置数据声明
///
/// 只负责"手势"分组（两个动作选择）。布局编辑 UI 在
/// [BottomNavSettingsPage] 内手写，不走数据驱动渲染。
List<SettingsGroup> buildBottomNavGroups(BuildContext context) {
  final l10n = context.l10n;
  return [
    SettingsGroup(
      title: l10n.bottomNav_appearanceGroup,
      icon: AppIcons.palette,
      items: [
        SwitchModel(
          id: 'bottomNavLabelless',
          title: l10n.bottomNav_labelless,
          subtitle: l10n.bottomNav_labellessDesc,
          icon: AppIcons.tagUnset,
          getValue: (ref) =>
              ref.watch(preferencesProvider).bottomNavLabelless,
          onChanged: (ref, value) => ref
              .read(preferencesProvider.notifier)
              .setBottomNavLabelless(value),
        ),
        SwitchModel(
          id: 'bottomNavFloating',
          title: l10n.bottomNav_floating,
          subtitle: l10n.bottomNav_floatingDesc,
          icon: AppIcons.bottomBar,
          getValue: (ref) => ref.watch(preferencesProvider).bottomNavFloating,
          onChanged: (ref, value) => ref
              .read(preferencesProvider.notifier)
              .setBottomNavFloating(value),
        ),
        ActionModel(
          id: 'glassSettings',
          title: l10n.appearance_glass,
          subtitle: l10n.appearance_glassSettingsEntry,
          icon: AppIcons.blur,
          wrapSubtitle: true,
          onTap: (context, ref) => Navigator.push(
            context,
            InteractionPageRoute(
              builder: (_) => const AppearancePage(highlightId: 'glassEnabled'),
            ),
          ),
        ),
      ],
    ),
    SettingsGroup(
      title: l10n.bottomNav_gesturesGroup,
      icon: AppIcons.fingerTap,
      items: [
        ActionModel(
          id: 'bottomSingleTapAction',
          title: l10n.bottomNav_singleTapAction,
          subtitle: l10n.bottomNav_singleTapActionDesc,
          icon: AppIcons.radioButton,
          getDynamicSubtitle: (ref) =>
              ref.watch(preferencesProvider).bottomSingleTapAction.label,
          onTap: (ctx, ref) => _pickAction(
            ctx,
            ref,
            isDouble: false,
            current: ref.read(preferencesProvider).bottomSingleTapAction,
          ),
        ),
        ActionModel(
          id: 'bottomDoubleTapAction',
          title: l10n.bottomNav_doubleTapAction,
          subtitle: l10n.bottomNav_doubleTapActionDesc,
          icon: AppIcons.doubleRight,
          getDynamicSubtitle: (ref) =>
              ref.watch(preferencesProvider).bottomDoubleTapAction.label,
          onTap: (ctx, ref) => _pickAction(
            ctx,
            ref,
            isDouble: true,
            current: ref.read(preferencesProvider).bottomDoubleTapAction,
          ),
        ),
      ],
    ),
  ];
}

Future<void> _pickAction(
  BuildContext context,
  WidgetRef ref, {
  required bool isDouble,
  required NavTapAction current,
}) async {
  final chosen = await showAppDialog<NavTapAction>(
    context: context,
    builder: (dialogContext) => SimpleDialog(
      title: Text(dialogContext.l10n.bottomNav_actionPickerTitle),
      children: [
        for (final action in NavTapAction.values)
          _ActionOptionTile(
            action: action,
            selected: action == current,
            onTap: () => Navigator.pop(dialogContext, action),
          ),
      ],
    ),
  );
  if (chosen == null) return;
  final notifier = ref.read(preferencesProvider.notifier);
  if (isDouble) {
    await notifier.setBottomDoubleTapAction(chosen);
  } else {
    await notifier.setBottomSingleTapAction(chosen);
  }
}

class _ActionOptionTile extends StatelessWidget {
  const _ActionOptionTile({
    required this.action,
    required this.selected,
    required this.onTap,
  });

  final NavTapAction action;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final icon = action.icon;
    return ListTile(
      leading: icon != null
          ? AppIcon(
              icon,
              fill: selected ? 1 : 0,
              color: selected
                  ? context.emphasis.selected
                  : theme.colorScheme.onSurfaceVariant,
            )
          : AppIcon(
              AppIcons.block,
              fill: selected ? 1 : 0,
              color: theme.colorScheme.onSurfaceVariant,
            ),
      title: Text(action.label),
      trailing: selected
          ? AppIcon(
              AppIcons.check,
              color: context.emphasis.selected,
            )
          : null,
      onTap: onTap,
    );
  }
}
