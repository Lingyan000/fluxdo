import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart'
    show
        AppDropdown,
        AppDropdownItem,
        AppEmptyState,
        InteractionPageRoute,
        SwipeDismissiblePopupMenuButton,
        UiShapesContext;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/s.dart';
import '../../models/cloud_bookmark.dart';
import '../../pages/bookmarks/bookmark_migration_page.dart';
import '../../pages/cloud_bookmark_settings_page.dart';
import '../../providers/cloud_bookmark_providers.dart';
import '../../providers/core_providers.dart';
import '../../providers/notion_config_provider.dart';
import '../../services/bookmarks/bookmark_export_import_service.dart';
import '../../services/toast_service.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/time_utils.dart';
import '../common/app_bottom_sheet.dart';
import 'bookmark_undo_delete.dart';
import 'cloud_bookmark_edit_sheet.dart';

/// 弹出本地收藏高级筛选 BottomSheet（供书签页顶栏筛选按钮与空态复用）。
Future<void> showLocalBookmarkFilterSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final facets = ref.read(cloudBookmarkFacetsProvider);
  final initial = ref.read(cloudBookmarkFilterProvider);
  final updated = await AppBottomSheet.show<CloudBookmarkFilter>(
    context: context,
    title: context.l10n.cloudBookmark_filterTitle,
    actions: [
      TextButton(
        onPressed: () {
          ref.read(cloudBookmarkFilterProvider.notifier).reset();
          Navigator.of(context).pop();
        },
        child: Text(context.l10n.cloudBookmark_filterReset),
      ),
    ],
    builder: (_) => _CloudFilterSheetBody(
      facets: facets,
      initial: initial,
    ),
  );
  if (updated != null && context.mounted) {
    ref.read(cloudBookmarkFilterProvider.notifier).update((_) => updated);
  }
}

/// 收藏视图「推送到 Notion」核心编排：
/// 在首个 `await`（拉取话题详情）前即固定原账号与认证代际；
/// 若在详情加载期间发生切号或登出，直接中止且绝不发 Notion 请求或写本地库。
/// 返回动作结束时原账号是否仍处于活跃态（决定是否提示成功 Toast）。
@visibleForTesting
Future<bool> pushBookmarkItemToNotion({
  required ProviderContainer container,
  required CloudBookmarkItem item,
}) async {
  final store = container.read(cloudBookmarksProvider.notifier);
  final initialContext = store.captureAccountContext();
  final accountContext = await store.resolveAccountContext(initialContext);

  final detail = item.topicId > 0
      ? await container.read(discourseServiceProvider).getTopicDetail(
          item.topicId,
        )
      : null;
  if (!store.isAccountContextValid(accountContext)) {
    return false;
  }

  final targetPost = (detail != null && item.postId != null)
      ? detail.postStream.posts
            .where((p) => p.id == item.postId)
            .firstOrNull
      : null;
  await store.syncToNotionSingle(
    item: item,
    detail: detail,
    post: targetPost,
    syncContent: detail != null,
    includeAllPosts: false,
    accountContext: accountContext,
  );
  return store.isAccountContextValid(accountContext);
}

/// 本地收藏主视图（0 配置开箱即用，支持分类、多标签、备注、离线正文及可选 WebDAV / Notion 同步）。
class CloudBookmarksView extends ConsumerStatefulWidget {
  const CloudBookmarksView({
    super.key,
    required this.onOpenTopic,
  });

  final void Function({
    required int topicId,
    required String title,
    int? scrollToPostNumber,
  })
  onOpenTopic;

  @override
  ConsumerState<CloudBookmarksView> createState() => _CloudBookmarksViewState();
}

class _CloudBookmarksViewState extends ConsumerState<CloudBookmarksView>
    with AutomaticKeepAliveClientMixin {
  final Set<String> _busyKeys = {};

  // 切换书签页签时，正在保存正文或同步的条目仍由本页跟踪。
  @override
  bool get wantKeepAlive => true;

  Future<void> _editItem(CloudBookmarkItem item) async {
    final store = ref.read(cloudBookmarksProvider.notifier);
    final accountContext = store.captureAccountContext();
    final result = await showCloudBookmarkEditSheet(
      context: context,
      ref: ref,
      title: item.title,
      initialCategory: item.category,
      initialTags: item.tags,
      initialNote: item.note,
      allowDelete: true,
    );
    if (result == null || !mounted || !store.isAccountContextValid(accountContext)) {
      return;
    }

    try {
      if (result.deleted) {
        await deleteLocalBookmarkWithUndo(store, item);
        return;
      }
      final updated = item.copyWith(
        category: result.category,
        clearCategory: result.category == null,
        tags: result.tags,
        note: result.note,
        updatedAt: DateTime.now(),
      );
      await store.upsertLocal(updated, accountContext: accountContext);
      if (mounted && store.isAccountContextValid(accountContext)) {
        ToastService.showSuccess(S.current.cloudBookmark_saved);
      }
    } on BookmarkAccountSwitchedException {
      // 切号或登出后静默忽略
    } catch (e) {
      if (mounted && store.isAccountContextValid(accountContext)) {
        ToastService.showError(formatBookmarkErrorMessage(e));
      }
    }
  }

  Future<void> _saveOfflineContent(CloudBookmarkItem item) async {
    if (_busyKeys.contains(item.dedupeKey)) return;
    final store = ref.read(cloudBookmarksProvider.notifier);
    final initialContext = store.captureAccountContext();
    final discourseService = ref.read(discourseServiceProvider);
    setState(() => _busyKeys.add(item.dedupeKey));
    try {
      final accountContext = await store.resolveAccountContext(initialContext);
      final detail = await discourseService.getTopicDetail(item.topicId);
      if (!store.isAccountContextValid(accountContext)) return;
      final targetPost = item.postId != null
          ? detail.postStream.posts
                .where((p) => p.id == item.postId)
                .firstOrNull
          : null;
      await store.saveOfflineArticle(
        item: item,
        detail: detail,
        post: targetPost,
        includeAllPosts: false,
        accountContext: accountContext,
      );
      if (mounted && store.isAccountContextValid(accountContext)) {
        ToastService.showSuccess(S.current.bookmarkSync_offlineArticleSaved);
      }
    } on BookmarkAccountSwitchedException {
      // 切号或登出后静默中止
    } catch (e) {
      if (mounted && store.isAccountContextValid(initialContext)) {
        ToastService.showError(
          S.current.cloudBookmark_contentBackupFailed(
            formatBookmarkErrorMessage(e),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyKeys.remove(item.dedupeKey));
      }
    }
  }

  Future<void> _viewOfflineContent(CloudBookmarkItem item) async {
    final markdown = await ref
        .read(cloudBookmarksProvider.notifier)
        .readOfflineArticle(item);
    if (!mounted) return;
    if (markdown == null || markdown.trim().isEmpty) {
      ToastService.showInfo(S.current.bookmarkSync_offlineArticleMissing);
      return;
    }

    await AppBottomSheet.show<void>(
      context: context,
      title: item.title,
      actions: [
        IconButton(
          tooltip: context.l10n.common_copy,
          icon: const Icon(Symbols.content_copy_rounded, size: 18),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: markdown));
            ToastService.showSuccess(S.current.common_copiedToClipboard);
          },
        ),
        IconButton(
          tooltip: context.l10n.export_deliverSave,
          icon: const Icon(Symbols.save_rounded, size: 18),
          onPressed: () async {
            try {
              final outcome =
                  await BookmarkExportImportService.exportArticleMarkdown(
                    title: item.title,
                    markdown: markdown,
                  );
              if (outcome.shared) {
                ToastService.showSuccess(
                  S.current.export_savedAs(outcome.displayName ?? 'article.md'),
                );
              }
            } catch (e) {
              ToastService.showError(S.current.export_failed('$e'));
            }
          },
        ),
      ],
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * 0.6,
        child: SingleChildScrollView(
          child: SelectableText(
            markdown,
            style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(height: 1.55),
          ),
        ),
      ),
    );
  }

  Future<void> _pushToNotion(CloudBookmarkItem item) async {
    if (_busyKeys.contains(item.dedupeKey)) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final store = ref.read(cloudBookmarksProvider.notifier);
    final initialContext = store.captureAccountContext();
    setState(() => _busyKeys.add(item.dedupeKey));
    try {
      final stillActive = await pushBookmarkItemToNotion(
        container: container,
        item: item,
      );
      if (mounted && stillActive) {
        ToastService.showSuccess(S.current.notion_syncSucceed);
      }
    } on BookmarkAccountSwitchedException {
      // 推送期间切号或登出，静默中止，不向新账号展示旧账号错误
    } catch (e) {
      if (mounted && store.isAccountContextValid(initialContext)) {
        ToastService.showError(
          S.current.notion_syncFailed(formatBookmarkErrorMessage(e)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyKeys.remove(item.dedupeKey));
      }
    }
  }

  Future<void> _togglePin(CloudBookmarkItem item) async {
    try {
      final pinned = await ref
          .read(cloudBookmarksProvider.notifier)
          .togglePin(item);
      if (mounted) {
        ToastService.showSuccess(
          pinned ? S.current.bookmarks_pinned : S.current.bookmarks_unpinned,
        );
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(formatBookmarkErrorMessage(e));
      }
    }
  }

  Future<void> _openNotionDoc(CloudBookmarkItem item) async {
    final url = item.effectiveDocumentUrl;
    if (url == null || url.isEmpty) return;
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _onPullRefresh() async {
    final webDavReady = ref.read(webDavConfigProvider).isComplete;
    final notionReady = ref.read(notionConfigProvider).isComplete;
    if (!webDavReady && !notionReady) return;
    final notifier = ref.read(cloudBookmarksProvider.notifier);
    final accountContext = notifier.captureAccountContext();
    try {
      if (webDavReady) {
        final report = await notifier.syncWithWebDav();
        if (mounted &&
            report.hasChanges &&
            notifier.isAccountContextValid(accountContext)) {
          ToastService.showSuccess(
            S.current.bookmarkSync_webdavSyncSuccess(
              report.totalActive,
              report.uploadedArticles,
              report.downloadedArticles,
            ),
          );
        }
      } else {
        final report = await notifier.syncAllWithNotion();
        if (mounted &&
            report.hasChanges &&
            notifier.isAccountContextValid(accountContext)) {
          ToastService.showSuccess(
            S.current.bookmarkSync_notionSyncSuccess(
              report.pulled,
              report.pushed,
              report.totalActive,
            ),
          );
        }
      }
    } on BookmarkAccountSwitchedException {
      // 同步期间切号或登出，静默退出
    } catch (e) {
      if (mounted && notifier.isAccountContextValid(accountContext)) {
        ToastService.showError(formatBookmarkErrorMessage(e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final storeState = ref.watch(cloudBookmarksProvider);
    final filter = ref.watch(cloudBookmarkFilterProvider);
    final facets = ref.watch(cloudBookmarkFacetsProvider);
    final items = ref.watch(filteredCloudBookmarksProvider);
    final notionReady = ref.watch(
      notionConfigProvider.select((c) => c.isComplete),
    );
    final extraFilterCount =
        (filter.tags.isNotEmpty ? 1 : 0) +
        (filter.siteCategory != null ? 1 : 0) +
        (filter.siteTag != null ? 1 : 0) +
        (filter.contentFilter != CloudBookmarkContentFilter.all ? 1 : 0);

    const allCategoryValue = '__local_category_all__';
    final selectedCategoryValue = filter.category ?? allCategoryValue;
    final categoryItems = <AppDropdownItem<String>>[
      AppDropdownItem<String>(
        value: allCategoryValue,
        label: '${context.l10n.cloudBookmark_filterAll} (${facets.totalCount})',
        leading: const Icon(Symbols.bookmarks_rounded, size: 16),
      ),
      if (facets.unsetCategoryCount > 0)
        AppDropdownItem<String>(
          value: kCloudBookmarkUnsetCategory,
          label:
              '${context.l10n.cloudBookmark_filterUnsetCategory} (${facets.unsetCategoryCount})',
          leading: const Icon(Symbols.folder_off_rounded, size: 16),
        ),
      for (final cat in facets.sortedCategories)
        AppDropdownItem<String>(
          value: cat,
          label: '$cat (${facets.categoryCounts[cat] ?? 0})',
          leading: const Icon(Symbols.folder_rounded, size: 16),
        ),
    ];

    return Column(
      children: [
        // 轻量筛选工具行：分类下拉 + 快捷排序下拉 + 高级筛选入口
        if (facets.totalCount > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: AppDropdown<String>(
                      compact: true,
                      isDense: true,
                      menuMinWidth: 180,
                      value: categoryItems.any(
                            (item) => item.value == selectedCategoryValue,
                          )
                          ? selectedCategoryValue
                          : allCategoryValue,
                      items: categoryItems,
                      onChanged: (val) {
                        if (val == null || val == allCategoryValue) {
                          ref
                              .read(cloudBookmarkFilterProvider.notifier)
                              .update((cur) => cur.copyWith(clearCategory: true));
                        } else {
                          ref
                              .read(cloudBookmarkFilterProvider.notifier)
                              .update((cur) => cur.copyWith(category: val));
                        }
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                AppDropdown<CloudBookmarkSortBy>(
                  compact: true,
                  isDense: true,
                  menuMinWidth: 148,
                  value: filter.sortBy,
                  items: [
                    AppDropdownItem<CloudBookmarkSortBy>(
                      value: CloudBookmarkSortBy.bookmarkedAtDesc,
                      label: context.l10n.cloudBookmark_sortNewest,
                      leading: const Icon(Symbols.schedule_rounded, size: 16),
                    ),
                    AppDropdownItem<CloudBookmarkSortBy>(
                      value: CloudBookmarkSortBy.bookmarkedAtAsc,
                      label: context.l10n.cloudBookmark_sortBookmarkedAtAsc,
                      leading: const Icon(Symbols.history_rounded, size: 16),
                    ),
                    AppDropdownItem<CloudBookmarkSortBy>(
                      value: CloudBookmarkSortBy.updatedAtDesc,
                      label: context.l10n.cloudBookmark_sortUpdatedAt,
                      leading: const Icon(Symbols.refresh_rounded, size: 16),
                    ),
                    AppDropdownItem<CloudBookmarkSortBy>(
                      value: CloudBookmarkSortBy.frequentlyOpened,
                      label: context.l10n.cloudBookmark_sortFrequentlyOpened,
                      leading: const Icon(Symbols.visibility_rounded, size: 16),
                    ),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      ref
                          .read(cloudBookmarkFilterProvider.notifier)
                          .setSortBy(val);
                    }
                  },
                ),
                const SizedBox(width: 2),
                if (extraFilterCount > 0) ...[
                  InkWell(
                    borderRadius: context.shapes.borderRadius(8),
                    onTap: () => ref
                        .read(cloudBookmarkFilterProvider.notifier)
                        .update(
                          (cur) => cur.copyWith(
                            tags: const <String>{},
                            clearSiteCategory: true,
                            clearSiteTag: true,
                            contentFilter: CloudBookmarkContentFilter.all,
                          ),
                        ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      child: Text(
                        context.l10n.cloudBookmark_filterReset,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
                InkWell(
                  borderRadius: context.shapes.borderRadius(8),
                  onTap: () => showLocalBookmarkFilterSheet(context, ref),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: extraFilterCount > 0
                          ? theme.colorScheme.primaryContainer.withValues(
                              alpha: 0.7,
                            )
                          : Colors.transparent,
                      borderRadius: context.shapes.borderRadius(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Symbols.filter_list_rounded,
                          size: 16,
                          color: extraFilterCount > 0
                              ? theme.colorScheme.onPrimaryContainer
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          extraFilterCount > 0
                              ? '${context.l10n.common_filter} ($extraFilterCount)'
                              : context.l10n.common_filter,
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: extraFilterCount > 0
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: extraFilterCount > 0
                                ? theme.colorScheme.onPrimaryContainer
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

        if (storeState.isSyncing)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer.withValues(
                  alpha: 0.45,
                ),
                borderRadius: context.shapes.borderRadius(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const LoadingSpinner(size: 14),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          storeState.syncProgressTotal > 0
                              ? context.l10n.bookmarkSync_syncProgress(
                                  storeState.syncProgressDone,
                                  storeState.syncProgressTotal,
                                )
                              : context.l10n.bookmarkSync_syncing,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (storeState.syncProgressTotal > 0)
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          onPressed: () => ref
                              .read(cloudBookmarksProvider.notifier)
                              .cancelSync(),
                          child: Text(context.l10n.common_cancel),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: storeState.syncProgressTotal > 0
                        ? (storeState.syncProgressDone /
                                  storeState.syncProgressTotal)
                              .clamp(0.0, 1.0)
                        : null,
                  ),
                ],
              ),
            ),
          ),

        if (storeState.lastError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: InkWell(
              borderRadius: context.shapes.borderRadius(10),
              onTap: () {
                final err = storeState.lastError!;
                showAppDialog<void>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(ctx.l10n.bookmarkSync_localTab),
                    content: SelectableText(err),
                    actions: [
                      TextButton(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: err));
                          ToastService.showSuccess(
                            S.current.common_copiedToClipboard,
                          );
                        },
                        child: Text(ctx.l10n.common_copy),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: Text(ctx.l10n.common_confirm),
                      ),
                    ],
                  ),
                );
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.errorContainer,
                  borderRadius: context.shapes.borderRadius(10),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        storeState.lastError!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          InteractionPageRoute(
                            builder: (_) => const CloudBookmarkSettingsPage(),
                          ),
                        );
                      },
                      child: Text(context.l10n.settings_title),
                    ),
                  ],
                ),
              ),
            ),
          ),

        Expanded(
          child: M3eRefreshIndicator(
            onRefresh: _onPullRefresh,
            child: items.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      const SizedBox(height: 64),
                      AppEmptyState(
                        icon: const Icon(
                          Symbols.bookmarks_rounded,
                          size: 48,
                        ),
                        title: filter.hasActiveFilters
                            ? context.l10n.cloudBookmark_emptyFiltered
                            : context.l10n.bookmarkSync_localEmpty,
                        message: filter.hasActiveFilters
                            ? null
                            : context.l10n.bookmarkSync_localEmptyDesc,
                        action: filter.hasActiveFilters
                            ? OutlinedButton(
                                onPressed: () {
                                  ref
                                      .read(
                                        cloudBookmarkFilterProvider.notifier,
                                      )
                                      .reset();
                                },
                                child: Text(
                                  context.l10n.cloudBookmark_filterReset,
                                ),
                              )
                            : FilledButton.icon(
                                onPressed: () {
                                  Navigator.of(context).push(
                                    InteractionPageRoute(
                                      builder: (_) =>
                                          const BookmarkMigrationPage(),
                                    ),
                                  );
                                },
                                icon: const Icon(
                                  Symbols.move_to_inbox_rounded,
                                  size: 18,
                                ),
                                label: Text(
                                  context.l10n.bookmarkSync_importFromForum,
                                ),
                              ),
                      ),
                    ],
                  )
                : ListView.separated(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      8,
                      12,
                      16 + MediaQuery.paddingOf(context).bottom,
                    ),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final isBusy = _busyKeys.contains(item.dedupeKey);
                      return _LocalBookmarkCard(
                        item: item,
                        isBusy: isBusy,
                        notionReady: notionReady,
                        onTap: () {
                          unawaited(
                            ref
                                .read(cloudBookmarksProvider.notifier)
                                .recordOpened(item),
                          );
                          if (item.topicId > 0) {
                            widget.onOpenTopic(
                              topicId: item.topicId,
                              title: item.title,
                              scrollToPostNumber: item.postNumber,
                            );
                          } else if (item.hasLocalArticle) {
                            _viewOfflineContent(item);
                          } else {
                            _openNotionDoc(item);
                          }
                        },
                        onTogglePin: () => _togglePin(item),
                        onEdit: () => _editItem(item),
                        onSaveOffline: () => _saveOfflineContent(item),
                        onViewOffline: () => _viewOfflineContent(item),
                        onSyncNotion: () => _pushToNotion(item),
                        onOpenNotionDoc: () => _openNotionDoc(item),
                        onDelete: () async {
                          try {
                            await deleteLocalBookmarkWithUndo(
                              ref.read(cloudBookmarksProvider.notifier),
                              item,
                            );
                          } catch (e) {
                            if (mounted) {
                              ToastService.showError(
                                formatBookmarkErrorMessage(e),
                              );
                            }
                          }
                        },
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

class _LocalBookmarkCard extends StatelessWidget {
  const _LocalBookmarkCard({
    required this.item,
    required this.isBusy,
    required this.notionReady,
    required this.onTap,
    required this.onTogglePin,
    required this.onEdit,
    required this.onSaveOffline,
    required this.onViewOffline,
    required this.onSyncNotion,
    required this.onOpenNotionDoc,
    required this.onDelete,
  });

  final CloudBookmarkItem item;
  final bool isBusy;
  final bool notionReady;
  final VoidCallback onTap;
  final VoidCallback onTogglePin;
  final VoidCallback onEdit;
  final VoidCallback onSaveOffline;
  final VoidCallback onViewOffline;
  final VoidCallback onSyncNotion;
  final VoidCallback onOpenNotionDoc;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasAnyPill =
        item.pinned ||
        (item.category != null && item.category!.isNotEmpty) ||
        item.tags.isNotEmpty ||
        (item.siteCategory != null && item.siteCategory!.isNotEmpty) ||
        item.hasLocalArticle ||
        item.hasNotionBackup;

    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: context.shapes.borderRadius(14),
      child: InkWell(
        borderRadius: context.shapes.borderRadius(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                  ),
                  if (isBusy)
                    const Padding(
                      padding: EdgeInsets.all(10),
                      child: LoadingSpinner(size: 16),
                    )
                  else
                    SwipeDismissiblePopupMenuButton<String>(
                      icon: const Icon(Symbols.more_vert_rounded, size: 18),
                      onSelected: (action) {
                        switch (action) {
                          case 'toggle_pin':
                            onTogglePin();
                          case 'edit':
                            onEdit();
                          case 'view_offline':
                            onViewOffline();
                          case 'save_offline':
                            onSaveOffline();
                          case 'sync_notion':
                            onSyncNotion();
                          case 'open_notion':
                            onOpenNotionDoc();
                          case 'delete':
                            onDelete();
                        }
                      },
                      itemBuilder: (ctx) => [
                        PopupMenuItem(
                          value: 'toggle_pin',
                          child: Row(
                            children: [
                              Icon(
                                item.pinned
                                    ? Symbols.keep_off_rounded
                                    : Symbols.keep_rounded,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                item.pinned
                                    ? ctx.l10n.bookmarks_unpin
                                    : ctx.l10n.bookmarks_pin,
                              ),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'edit',
                          child: Row(
                            children: [
                              const Icon(Symbols.edit_rounded, size: 18),
                              const SizedBox(width: 8),
                              Text(ctx.l10n.common_edit),
                            ],
                          ),
                        ),
                        if (item.hasLocalArticle)
                          PopupMenuItem(
                            value: 'view_offline',
                            child: Row(
                              children: [
                                const Icon(
                                  Symbols.article_rounded,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Text(ctx.l10n.bookmarkSync_viewOfflineArticle),
                              ],
                            ),
                          ),
                        PopupMenuItem(
                          value: 'save_offline',
                          child: Row(
                            children: [
                              const Icon(
                                Symbols.download_for_offline_rounded,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                item.hasLocalArticle
                                    ? ctx.l10n.bookmarkSync_updateOfflineArticle
                                    : ctx.l10n.bookmarkSync_saveOfflineArticle,
                              ),
                            ],
                          ),
                        ),
                        if (notionReady)
                          PopupMenuItem(
                            value: 'sync_notion',
                            child: Row(
                              children: [
                                const Icon(
                                  Symbols.cloud_upload_rounded,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  item.contentSyncedAt != null
                                      ? ctx.l10n.bookmarkSync_updateNotionContent
                                      : ctx.l10n.bookmarkSync_pushToNotion,
                                ),
                              ],
                            ),
                          ),
                        if (item.effectiveDocumentUrl != null)
                          PopupMenuItem(
                            value: 'open_notion',
                            child: Row(
                              children: [
                                const Icon(
                                  Symbols.open_in_new_rounded,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Text(ctx.l10n.bookmarkSync_openInNotion),
                              ],
                            ),
                          ),
                        PopupMenuItem(
                          value: 'delete',
                          child: Row(
                            children: [
                              Icon(
                                Symbols.delete_outline_rounded,
                                size: 18,
                                color: theme.colorScheme.error,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                ctx.l10n.common_delete,
                                style: TextStyle(
                                  color: theme.colorScheme.error,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                ],
              ),
              if (item.note.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  item.note,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ],
              if (hasAnyPill) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (item.pinned)
                      _TagPill(
                        icon: Symbols.keep_rounded,
                        label: context.l10n.bookmarks_pinned,
                        bg: theme.colorScheme.tertiaryContainer,
                        fg: theme.colorScheme.onTertiaryContainer,
                      ),
                    if (item.category != null && item.category!.isNotEmpty)
                      _TagPill(
                        icon: Symbols.folder_rounded,
                        label: item.category!,
                        bg: theme.colorScheme.primaryContainer,
                        fg: theme.colorScheme.onPrimaryContainer,
                      ),
                    for (final tag in item.tags)
                      _TagPill(
                        icon: Symbols.sell_rounded,
                        label: tag,
                        bg: theme.colorScheme.secondaryContainer,
                        fg: theme.colorScheme.onSecondaryContainer,
                      ),
                    if (item.siteCategory != null &&
                        item.siteCategory!.isNotEmpty)
                      _TagPill(
                        label: item.siteCategory!,
                        bg: theme.colorScheme.surfaceContainerHigh,
                        fg: theme.colorScheme.onSurfaceVariant,
                      ),
                    if (item.hasLocalArticle)
                      _TagPill(
                        icon: Symbols.offline_pin_rounded,
                        label: context.l10n.bookmarkSync_badgeOffline,
                        bg: theme.colorScheme.tertiaryContainer,
                        fg: theme.colorScheme.onTertiaryContainer,
                      ),
                    if (item.hasNotionBackup)
                      _TagPill(
                        icon: Symbols.cloud_done_rounded,
                        label: context.l10n.cloudBookmark_notionName,
                        bg: theme.colorScheme.surfaceContainerHigh,
                        fg: theme.colorScheme.onSurfaceVariant,
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 6),
              Row(
                children: [
                  if (item.author.isNotEmpty) ...[
                    Text(
                      '@${item.author}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Text(
                    TimeUtils.formatRelativeTime(item.bookmarkedAt),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TagPill extends StatelessWidget {
  const _TagPill({
    this.icon,
    required this.label,
    required this.bg,
    required this.fg,
  });

  final IconData? icon;
  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: context.shapes.borderRadius(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _CloudFilterSheetBody extends StatefulWidget {
  const _CloudFilterSheetBody({
    required this.facets,
    required this.initial,
  });

  final CloudBookmarkFacets facets;
  final CloudBookmarkFilter initial;

  @override
  State<_CloudFilterSheetBody> createState() => _CloudFilterSheetBodyState();
}

class _CloudFilterSheetBodyState extends State<_CloudFilterSheetBody> {
  late CloudBookmarkFilter _draft;

  @override
  void initState() {
    super.initState();
    _draft = widget.initial;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final facets = widget.facets;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.l10n.cloudBookmark_filterSort,
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final option in [
                (
                  CloudBookmarkSortBy.bookmarkedAtDesc,
                  context.l10n.cloudBookmark_sortNewest,
                ),
                (
                  CloudBookmarkSortBy.bookmarkedAtAsc,
                  context.l10n.cloudBookmark_sortBookmarkedAtAsc,
                ),
                (
                  CloudBookmarkSortBy.updatedAtDesc,
                  context.l10n.cloudBookmark_sortUpdatedAt,
                ),
                (
                  CloudBookmarkSortBy.frequentlyOpened,
                  context.l10n.cloudBookmark_sortFrequentlyOpened,
                ),
              ])
                ChoiceChip(
                  label: Text(option.$2),
                  selected: _draft.sortBy == option.$1,
                  onSelected: (_) =>
                      setState(() => _draft = _draft.copyWith(sortBy: option.$1)),
                ),
            ],
          ),

          const SizedBox(height: 14),

          Text(
            context.l10n.cloudBookmark_filterContentState,
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: 8),
          M3eButtonGroup<CloudBookmarkContentFilter>(
            items: [
              M3eButtonGroupItem(
                value: CloudBookmarkContentFilter.all,
                label: Text(context.l10n.cloudBookmark_filterContentAll),
              ),
              M3eButtonGroupItem(
                value: CloudBookmarkContentFilter.synced,
                label: Text(
                  '${context.l10n.cloudBookmark_filterContentSynced} (${facets.syncedContentCount})',
                ),
              ),
              M3eButtonGroupItem(
                value: CloudBookmarkContentFilter.unsynced,
                label: Text(
                  '${context.l10n.cloudBookmark_filterContentUnsynced} (${facets.unsyncedContentCount})',
                ),
              ),
            ],
            selected: _draft.contentFilter,
            onSelected: (v) {
              setState(() => _draft = _draft.copyWith(contentFilter: v));
              return null;
            },
          ),

          if (facets.sortedTags.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              context.l10n.cloudBookmark_filterTags,
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in facets.sortedTags)
                  FilterChip(
                    label: Text('$tag (${facets.tagCounts[tag] ?? 0})'),
                    selected: _draft.tags.contains(tag),
                    onSelected: (selected) {
                      final next = Set<String>.from(_draft.tags);
                      if (selected) {
                        next.add(tag);
                      } else {
                        next.remove(tag);
                      }
                      setState(() => _draft = _draft.copyWith(tags: next));
                    },
                  ),
              ],
            ),
            if (_draft.tags.length > 1)
              M3eSwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.l10n.cloudBookmark_filterTagsMatchAll),
                value: _draft.matchAllTags,
                onChanged: (v) =>
                    setState(() => _draft = _draft.copyWith(matchAllTags: v)),
              ),
          ],

          if (facets.sortedSiteCategories.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              context.l10n.cloudBookmark_filterSiteCategory,
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final sc in facets.sortedSiteCategories)
                  ChoiceChip(
                    label: Text('$sc (${facets.siteCategoryCounts[sc] ?? 0})'),
                    selected: _draft.siteCategory == sc,
                    onSelected: (sel) => setState(() {
                      _draft = sel
                          ? _draft.copyWith(siteCategory: sc)
                          : _draft.copyWith(clearSiteCategory: true);
                    }),
                  ),
              ],
            ),
          ],

          if (facets.sortedSiteTags.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              context.l10n.cloudBookmark_filterSiteTag,
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final st in facets.sortedSiteTags.take(20))
                  ChoiceChip(
                    label: Text('$st (${facets.siteTagCounts[st] ?? 0})'),
                    selected: _draft.siteTag == st,
                    onSelected: (sel) => setState(() {
                      _draft = sel
                          ? _draft.copyWith(siteTag: st)
                          : _draft.copyWith(clearSiteTag: true);
                    }),
                  ),
              ],
            ),
          ],

          const SizedBox(height: 18),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_draft),
            child: Text(context.l10n.common_confirm),
          ),
        ],
      ),
    );
  }
}
