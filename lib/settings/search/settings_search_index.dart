import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../l10n/s.dart';
import '../../pages/about_page.dart';
import '../../pages/appearance_page.dart';
import '../../pages/bottom_nav_settings_page.dart';
import '../../pages/cloud_bookmark_settings_page.dart';
import '../../pages/data_management_page.dart';
import '../../pages/network_settings_page/network_settings_page.dart';
import '../../pages/preferences_page.dart';
import '../../pages/reading_settings_page.dart';
import '../../pages/shortcut_settings_page.dart';
import '../../utils/platform_utils.dart';
import '../definitions/appearance_defs.dart';
import '../definitions/bottom_nav_defs.dart';
import '../definitions/data_management_defs.dart';
import '../definitions/network_defs.dart';
import '../definitions/preferences_defs.dart';
import '../definitions/reading_defs.dart';
import '../definitions/shortcut_defs.dart';
import '../settings_model.dart';
import '../../theme/app_colors.dart';

/// 目录显示顺序。分类身份不随语言和图标切换。
enum SettingsCategory {
  appearance,
  reading,
  network,
  preferences,
  bottomNav,
  dataManagement,
  bookmarks,
  shortcuts,
  about,
}

/// 目录和全局搜索共用同一份入口。只有执行搜索时才展开具体设置。
class SettingsDestination {
  const SettingsDestination({
    required this.category,
    required this.name,
    required this.icon,
    required this.color,
    required this.pageBuilder,
    this.compactName,
    this.groups,
  });

  final SettingsCategory category;
  final String name;
  final String? compactName;
  final AppIconSpec icon;
  final Color color;
  final Widget Function({String? highlightId}) pageBuilder;
  final List<SettingsGroup> Function(BuildContext context)? groups;

  /// 桌面目录与路径共用短标题，搜索结果仍显示完整分类名。
  String get displayName => compactName ?? name;
}

class SettingsSearchResult {
  const SettingsSearchResult({required this.model, required this.destination});

  final SettingsModel model;
  final SettingsDestination destination;
  String get categoryName => destination.name;
  AppIconSpec get categoryIcon => destination.icon;
  Color get categoryColor => destination.color;
  Widget pageBuilder({String? highlightId}) =>
      destination.pageBuilder(highlightId: highlightId);
}

List<SettingsSearchResult> buildSearchIndex(BuildContext context) => [
  for (final destination in buildSettingsDestinations(context))
    if (destination.groups case final groups?)
      for (final group in groups(context))
        for (final item in group.items)
          if (item is! PlatformConditionalModel || item.shouldShow)
            SettingsSearchResult(
              model: item is PlatformConditionalModel ? item.inner : item,
              destination: destination,
            ),
];

/// 声明顺序保留搜索结果原有的优先级。
List<SettingsDestination> buildSettingsDestinations(BuildContext context) {
  final l10n = context.l10n;
  return [
    SettingsDestination(
      category: SettingsCategory.reading,
      groups: buildReadingGroups,
      name: l10n.settings_reading,
      compactName: l10n.appearance_reading,
      icon: AppIcons.readingSettings,
      color: context.appColors.deepOrange,
      pageBuilder: ({highlightId}) =>
          ReadingSettingsPage(highlightId: highlightId),
    ),
    SettingsDestination(
      category: SettingsCategory.preferences,
      groups: buildPreferencesGroups,
      name: l10n.settings_preferences,
      compactName: l10n.settings_pathPreferences,
      icon: AppIcons.preferences,
      color: context.appColors.deepPurple,
      pageBuilder: ({highlightId}) => PreferencesPage(highlightId: highlightId),
    ),
    SettingsDestination(
      category: SettingsCategory.bottomNav,
      groups: buildBottomNavGroups,
      name: l10n.settings_bottomNav,
      compactName: l10n.bottomNav_title,
      icon: AppIcons.bottomBar,
      color: context.appColors.amber,
      pageBuilder: ({highlightId}) =>
          BottomNavSettingsPage(highlightId: highlightId),
    ),
    SettingsDestination(
      category: SettingsCategory.appearance,
      groups: buildAppearanceSearchGroups,
      name: l10n.settings_appearance,
      compactName: l10n.appearance_title,
      icon: AppIcons.palette,
      color: context.appColors.teal,
      pageBuilder: ({highlightId}) =>
          switch (appearanceSectionForSetting(highlightId)) {
            final section? => AppearanceSectionPage(
              section: section,
              highlightId: highlightId,
            ),
            null => AppearancePage(highlightId: highlightId),
          },
    ),
    SettingsDestination(
      category: SettingsCategory.network,
      groups: buildNetworkSearchGroups,
      name: l10n.settings_network,
      compactName: l10n.settings_pathNetwork,
      icon: AppIcons.network,
      color: context.appColors.blueGrey,
      pageBuilder: ({highlightId}) =>
          NetworkSettingsPage(highlightId: highlightId),
    ),
    SettingsDestination(
      category: SettingsCategory.dataManagement,
      groups: buildDataManagementGroups,
      name: l10n.settings_dataManagement,
      icon: AppIcons.storage,
      color: context.appColors.brown,
      pageBuilder: ({highlightId}) =>
          DataManagementPage(highlightId: highlightId),
    ),
    // 快捷键（仅桌面端）
    if (PlatformUtils.isDesktop)
      SettingsDestination(
        category: SettingsCategory.shortcuts,
        groups: buildShortcutGroups,
        name: l10n.settings_shortcuts,
        icon: AppIcons.keyboard,
        color: context.appColors.cyan,
        pageBuilder: ({highlightId}) =>
            ShortcutSettingsPage(highlightId: highlightId),
      ),
    SettingsDestination(
      category: SettingsCategory.bookmarks,
      name: l10n.bookmarkSync_settingsTitle,
      icon: AppIcons.bookmarkSync,
      color: context.appColors.deepPurple,
      pageBuilder: ({highlightId}) => const CloudBookmarkSettingsPage(),
    ),
    SettingsDestination(
      category: SettingsCategory.about,
      name: l10n.settings_about,
      icon: AppIcons.about,
      color: context.appColors.indigo,
      pageBuilder: ({highlightId}) => const AboutPage(),
    ),
  ];
}
