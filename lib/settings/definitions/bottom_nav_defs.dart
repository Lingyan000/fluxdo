import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../navigation/nav_action_bus.dart';
import '../../pages/appearance_page.dart';
import '../../providers/preferences_provider.dart';
import '../../widgets/settings/settings_tiles.dart';
import '../settings_model.dart';

CustomModel _segments<T extends Enum>({
  required String id,
  required String title,
  required List<T> values,
  required String Function(T) label,
  required T Function(AppPreferences) selected,
  required Future<void> Function(PreferencesNotifier, T) onSelected,
  List<String> searchTerms = const [],
}) {
  final items = [
    for (final value in values) FluxSegment(value: value, label: label(value)),
  ];
  return CustomModel(
    id: id,
    title: title,
    searchTerms: [...searchTerms, for (final item in items) item.label],
    builder: (context, ref) => FluxListRow(
      title: Text(title),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: FluxSpacing.medium,
      ),
      value: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: FluxSegmentedControl<T>(
          items: items,
          selected: ref.watch(preferencesProvider.select(selected)),
          onSelected: (value) =>
              onSelected(ref.read(preferencesProvider.notifier), value),
        ),
      ),
    ),
  );
}

/// 底栏设置数据声明
///
/// 外观和手势由设置模型渲染，入口布局由底栏编辑页单独管理。
List<SettingsGroup> buildBottomNavGroups(BuildContext context) {
  final l10n = context.l10n;
  return [
    SettingsGroup(
      title: l10n.bottomNav_appearanceGroup,
      icon: AppIcons.palette,
      items: [
        _segments<FluxNavigationLabelMode>(
          id: 'bottomNavLabelMode',
          title: l10n.bottomNav_labelMode,
          searchTerms: [l10n.bottomNav_labelSearch],
          values: FluxNavigationLabelMode.values,
          label: (mode) => switch (mode) {
            FluxNavigationLabelMode.always => l10n.bottomNav_labelAlways,
            FluxNavigationLabelMode.selected => l10n.bottomNav_labelSelected,
            FluxNavigationLabelMode.never => l10n.bottomNav_labelNever,
          },
          selected: (p) => p.bottomNavLabelMode,
          onSelected: (notifier, value) =>
              notifier.setBottomNavLabelMode(value),
        ),
        SwitchModel(
          id: 'bottomNavFloating',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.bottomNav_floating,
          subtitle: l10n.bottomNav_floatingDesc,
          icon: AppIcons.bottomBar,
          getValue: (ref) => ref.watch(preferencesProvider).bottomNavFloating,
          onChanged: (ref, value) => ref
              .read(preferencesProvider.notifier)
              .setBottomNavFloating(value),
        ),
        ActionModel(
          id: 'backgroundBlurSettings',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.appearance_bgBlur,
          subtitle: l10n.appearance_bgBlurDesc,
          icon: AppIcons.blur,
          onTap: (context, ref) => Navigator.push(
            context,
            InteractionPageRoute(
              builder: (_) =>
                  const AppearancePage(highlightId: 'backgroundBlurEnabled'),
            ),
          ),
        ),
      ],
    ),
    SettingsGroup(
      title: l10n.bottomNav_gesturesGroup,
      icon: AppIcons.fingerTap,
      trailing: SettingsHelpAction(
        title: l10n.bottomNav_gesturesGroup,
        data: (
          summary: null,
          items: [
            (
              icon: AppIcons.radioButton,
              title: l10n.bottomNav_singleTapAction,
              body: l10n.bottomNav_singleTapActionDesc,
              note: null,
            ),
            (
              icon: AppIcons.doubleRight,
              title: l10n.bottomNav_doubleTapAction,
              body: l10n.bottomNav_doubleTapActionDesc,
              note: null,
            ),
          ],
        ),
      ),
      items: [
        ChoiceModel<NavTapAction>(
          id: 'bottomSingleTapAction',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.bottomNav_singleTapAction,
          subtitle: l10n.bottomNav_singleTapActionDesc,
          icon: AppIcons.radioButton,
          options: {
            for (final action in NavTapAction.values)
              action: action.labelFor(l10n),
          },
          getValue: (ref) => ref.watch(
            preferencesProvider.select((p) => p.bottomSingleTapAction),
          ),
          onChanged: (ref, value) => ref
              .read(preferencesProvider.notifier)
              .setBottomSingleTapAction(value),
        ),
        ChoiceModel<NavTapAction>(
          id: 'bottomDoubleTapAction',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.bottomNav_doubleTapAction,
          subtitle: l10n.bottomNav_doubleTapActionDesc,
          icon: AppIcons.doubleRight,
          options: {
            for (final action in NavTapAction.values)
              action: action.labelFor(l10n),
          },
          getValue: (ref) => ref.watch(
            preferencesProvider.select((p) => p.bottomDoubleTapAction),
          ),
          onChanged: (ref, value) => ref
              .read(preferencesProvider.notifier)
              .setBottomDoubleTapAction(value),
        ),
      ],
    ),
  ];
}
