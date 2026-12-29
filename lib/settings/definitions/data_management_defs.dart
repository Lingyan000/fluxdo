import 'package:flutter/widgets.dart';
import 'package:app_icons/app_icons.dart';

import '../../l10n/s.dart';
import '../../providers/preferences_provider.dart';
import '../../pages/data_management_page.dart';
import '../settings_model.dart';

/// 数据管理设置数据声明
List<SettingsGroup> buildDataManagementGroups(BuildContext context) {
  final l10n = context.l10n;
  return [
    // Section 1 — 缓存管理
    SettingsGroup(
      title: l10n.dataManagement_cacheManagement,
      icon: AppIcons.clean,
      // 区块内部自带分段卡片
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'cacheManagement',
          title: l10n.dataManagement_cacheManagement,
          builder: (context, ref) => const CacheManagementSection(),
        ),
      ],
    ),

    // Section 2 — 自动管理
    SettingsGroup(
      title: '',
      footnote: l10n.dataManagement_clearOnExitDesc,
      icon: AppIcons.timer,
      items: [
        SwitchModel(
          id: 'clearOnExit',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.dataManagement_clearOnExit,
          subtitle: l10n.dataManagement_clearOnExitDesc,
          icon: AppIcons.timer,
          getValue: (ref) => ref.watch(preferencesProvider).clearCacheOnExit,
          onChanged: (ref, value) =>
              ref.read(preferencesProvider.notifier).setClearCacheOnExit(value),
        ),
      ],
    ),

    // Section 3 — 数据备份
    SettingsGroup(
      title: l10n.dataManagement_dataBackup,
      icon: AppIcons.backup,
      // 区块内部自带分段卡片
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'dataBackup',
          title: l10n.dataManagement_dataBackup,
          builder: (context, ref) => const DataBackupSection(),
        ),
      ],
    ),
  ];
}
