import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart'
    show InteractionPageRoute, UiEmphasisContext, UiShapesContext;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/s.dart';
import '../providers/cloud_bookmark_providers.dart';
import '../providers/notion_config_provider.dart';
import '../services/bookmarks/bookmark_export_import_service.dart';
import '../services/toast_service.dart';
import '../theme/app_colors.dart';
import 'bookmarks/bookmark_migration_page.dart';
import 'notion_settings_page.dart';
import 'webdav_bookmark_settings_page.dart';

/// 书签与同步统一设置页：
/// - 论坛书签自动收录开关（默认关闭）
/// - 可选同步（WebDAV / Notion）
/// - 数据导出与导入（从论坛导入 / JSON / Markdown）
class CloudBookmarkSettingsPage extends ConsumerStatefulWidget {
  const CloudBookmarkSettingsPage({super.key});

  @override
  ConsumerState<CloudBookmarkSettingsPage> createState() =>
      _CloudBookmarkSettingsPageState();
}

class _CloudBookmarkSettingsPageState
    extends ConsumerState<CloudBookmarkSettingsPage> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      await Future.wait([
        ref.read(notionConfigProvider.notifier).ensureLoaded(),
        ref.read(webDavConfigProvider.notifier).ensureLoaded(),
      ]);
    });
  }

  Future<void> _exportJson() async {
    if (_busy) return;
    final items = ref.read(cloudBookmarksProvider).items;
    if (items.isEmpty) {
      ToastService.showInfo(S.current.bookmarkSync_exportEmpty);
      return;
    }
    setState(() => _busy = true);
    try {
      final outcome = await BookmarkExportImportService.exportJsonToFile(items);
      if (mounted && outcome.shared) {
        ToastService.showSuccess(
          S.current.export_savedAs(outcome.displayName ?? 'bookmarks.json'),
        );
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(S.current.export_failed('$e'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportMarkdown() async {
    if (_busy) return;
    final items = ref.read(cloudBookmarksProvider).items;
    if (items.isEmpty) {
      ToastService.showInfo(S.current.bookmarkSync_exportEmpty);
      return;
    }
    setState(() => _busy = true);
    try {
      final outcome = await BookmarkExportImportService.exportMarkdownToFile(
        items,
        documentTitle: S.current.bookmarkSync_localTab,
        unsetCategoryLabel: S.current.cloudBookmark_filterUnsetCategory,
      );
      if (mounted && outcome.shared) {
        ToastService.showSuccess(
          S.current.export_savedAs(outcome.displayName ?? 'bookmarks.md'),
        );
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(S.current.export_failed('$e'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importJson() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final decoded =
          await BookmarkExportImportService.pickAndDecodeJsonFile();
      if (decoded == null || !mounted) return;
      final total = await ref
          .read(cloudBookmarksProvider.notifier)
          .importFromJsonItems(decoded);
      if (mounted) {
        ToastService.showSuccess(
          S.current.bookmarkSync_importJsonSuccess(decoded.length, total),
        );
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(
          S.current.bookmarkSync_importJsonFailed(e.toString()),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncWebDav() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final report = await ref
          .read(cloudBookmarksProvider.notifier)
          .syncWithWebDav();
      if (mounted) {
        ToastService.showSuccess(
          S.current.bookmarkSync_webdavSyncSuccess(
            report.totalActive,
            report.uploadedArticles,
            report.downloadedArticles,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(
          S.current.bookmarkSync_webdavSyncFailed(formatBookmarkErrorMessage(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncNotion() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final report = await ref
          .read(cloudBookmarksProvider.notifier)
          .syncAllWithNotion();
      if (mounted) {
        ToastService.showSuccess(
          S.current.bookmarkSync_notionSyncSuccess(
            report.pulled,
            report.pushed,
            report.totalActive,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(
          S.current.notion_syncFailed(formatBookmarkErrorMessage(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final notionCfg = ref.watch(notionConfigProvider);
    final webDavCfg = ref.watch(webDavConfigProvider);
    final autoCollect = ref.watch(autoCollectOfficialBookmarkProvider);
    final autoCollectSaveArticle = ref.watch(autoCollectSaveArticleProvider);
    final localCount = ref.watch(
      cloudBookmarksProvider.select((s) => s.items.length),
    );

    return Scaffold(
      appBar: AppBar(title: Text(l10n.bookmarkSync_settingsTitle)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
        children: [
          // 顶部简介卡
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLow,
              borderRadius: context.shapes.borderRadius(14),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Symbols.bookmarks_rounded,
                  size: 26,
                  color: context.emphasis.accent,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.bookmarkSync_localCountTitle(localCount),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        l10n.bookmarkSync_settingsSubtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 20),
          Text(
            l10n.bookmarkSync_behaviorSection,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          SegmentedCardGroup(
            children: [
              SwitchListTile(
                title: Text(l10n.bookmarkSync_autoCollectTitle),
                subtitle: Text(l10n.bookmarkSync_autoCollectDesc),
                value: autoCollect,
                onChanged: (val) => ref
                    .read(autoCollectOfficialBookmarkProvider.notifier)
                    .setEnabled(val),
              ),
              SwitchListTile(
                title: Text(l10n.bookmarkSync_autoCollectSaveArticleTitle),
                subtitle: Text(l10n.bookmarkSync_autoCollectSaveArticleDesc),
                value: autoCollectSaveArticle,
                onChanged: autoCollect
                    ? (val) => ref
                          .read(autoCollectSaveArticleProvider.notifier)
                          .setEnabled(val)
                    : null,
              ),
            ],
          ),

          const SizedBox(height: 20),
          Text(
            l10n.bookmarkSync_syncSection,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          SegmentedCardGroup(
            children: [
              _ServiceEntryTile(
                icon: Symbols.cloud_sync_rounded,
                iconColor: context.appColors.teal,
                title: l10n.bookmarkSync_webdavTitle,
                subtitle: webDavCfg.isComplete
                    ? webDavCfg.serverUrl
                    : l10n.bookmarkSync_webdavSubtitle,
                connected: webDavCfg.isComplete,
                trailingAction: webDavCfg.isComplete
                    ? IconButton(
                        tooltip: l10n.bookmarkSync_syncNow,
                        onPressed: _busy ? null : _syncWebDav,
                        icon: _busy
                            ? const LoadingSpinner(size: 18)
                            : const Icon(Symbols.sync_rounded, size: 20),
                      )
                    : null,
                onTap: () {
                  Navigator.of(context).push(
                    InteractionPageRoute(
                      builder: (_) => const WebDavBookmarkSettingsPage(),
                    ),
                  );
                },
              ),
              _ServiceEntryTile(
                icon: Symbols.database_rounded,
                iconColor: context.appColors.deepPurple,
                title: l10n.cloudBookmark_notionName,
                subtitle: notionCfg.isComplete
                    ? (notionCfg.databaseId ?? l10n.cloudBookmark_statusConnected)
                    : l10n.cloudBookmark_notionSubtitle,
                connected: notionCfg.isComplete,
                trailingAction: notionCfg.isComplete
                    ? IconButton(
                        tooltip: l10n.bookmarkSync_syncNow,
                        onPressed: _busy ? null : _syncNotion,
                        icon: _busy
                            ? const LoadingSpinner(size: 18)
                            : const Icon(Symbols.sync_rounded, size: 20),
                      )
                    : null,
                onTap: () {
                  Navigator.of(context).push(
                    InteractionPageRoute(
                      builder: (_) => const NotionSettingsPage(),
                    ),
                  );
                },
              ),
            ],
          ),

          const SizedBox(height: 20),
          Text(
            l10n.bookmarkSync_dataSection,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          SegmentedCardGroup(
            children: [
              ListTile(
                leading: Icon(
                  Symbols.move_to_inbox_rounded,
                  color: context.emphasis.accent,
                ),
                title: Text(l10n.bookmarkSync_importFromForum),
                subtitle: Text(l10n.bookmarkSync_importFromForumDesc),
                trailing: const Icon(Symbols.chevron_right_rounded, size: 20),
                onTap: () {
                  Navigator.of(context).push(
                    InteractionPageRoute(
                      builder: (_) => const BookmarkMigrationPage(),
                    ),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Symbols.data_object_rounded),
                title: Text(l10n.bookmarkSync_exportJson),
                subtitle: Text(l10n.bookmarkSync_exportJsonDesc),
                trailing: const Icon(Symbols.chevron_right_rounded, size: 20),
                onTap: _busy ? null : _exportJson,
              ),
              ListTile(
                leading: const Icon(Symbols.description_rounded),
                title: Text(l10n.bookmarkSync_exportMarkdown),
                subtitle: Text(l10n.bookmarkSync_exportMarkdownDesc),
                trailing: const Icon(Symbols.chevron_right_rounded, size: 20),
                onTap: _busy ? null : _exportMarkdown,
              ),
              ListTile(
                leading: const Icon(Symbols.upload_file_rounded),
                title: Text(l10n.bookmarkSync_importJson),
                subtitle: Text(l10n.bookmarkSync_importJsonDesc),
                trailing: const Icon(Symbols.chevron_right_rounded, size: 20),
                onTap: _busy ? null : _importJson,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ServiceEntryTile extends StatelessWidget {
  const _ServiceEntryTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.connected,
    required this.onTap,
    this.trailingAction,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final bool connected;
  final VoidCallback onTap;
  final Widget? trailingAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(9),
              decoration: ShapeDecoration(
                color: iconColor.withValues(alpha: 0.12),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(10),
                ),
              ),
              child: Icon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: connected
                              ? theme.colorScheme.primaryContainer
                              : theme.colorScheme.surfaceContainerHighest,
                          borderRadius: context.shapes.borderRadius(999),
                        ),
                        child: Text(
                          connected
                              ? l10n.cloudBookmark_statusConnected
                              : l10n.cloudBookmark_statusNotConfigured,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: connected
                                ? theme.colorScheme.onPrimaryContainer
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            ?trailingAction,
            Icon(
              Symbols.chevron_right_rounded,
              color: theme.colorScheme.outline.withValues(alpha: 0.5),
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}
