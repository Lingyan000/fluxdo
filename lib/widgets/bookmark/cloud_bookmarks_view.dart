import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/s.dart';
import '../../models/cloud_bookmark.dart';
import '../../models/topic.dart' show Tag;
import '../../pages/bookmarks/bookmark_migration_page.dart';
import '../../pages/cloud_bookmark_settings_page.dart';
import '../../providers/cloud_bookmark_providers.dart';
import '../../providers/core_providers.dart';
import '../../providers/notion_config_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../services/bookmarks/bookmark_export_import_service.dart';
import '../../services/toast_service.dart';
import '../../theme/theme_style.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/platform_utils.dart';
import '../../utils/time_utils.dart';
import '../common/app_bottom_sheet.dart';
import '../common/category_tags_line.dart';
import '../common/smart_avatar.dart';
import '../topic/topic_card.dart' show TopicCardInteractiveSurface;
import '../topic/topic_card_appearance.dart';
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
      FluxButton(
        variant: FluxButtonVariant.plain,
        onPressed: () {
          ref.read(cloudBookmarkFilterProvider.notifier).reset();
          Navigator.of(context).pop();
        },
        child: Text(context.l10n.cloudBookmark_filterReset),
      ),
    ],
    builder: (_) => _CloudFilterSheetBody(facets: facets, initial: initial),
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
      ? await container
            .read(discourseServiceProvider)
            .getTopicDetail(item.topicId)
      : null;
  if (!store.isAccountContextValid(accountContext)) {
    return false;
  }

  final targetPost = (detail != null && item.postId != null)
      ? detail.postStream.posts.where((p) => p.id == item.postId).firstOrNull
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
    this.topInset = 0,
  });

  final double topInset;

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
    if (result == null ||
        !mounted ||
        !store.isAccountContextValid(accountContext)) {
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
        FluxIconButton(
          label: context.l10n.common_copy,
          icon: AppIcon(AppIcons.copy, size: 18),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: markdown));
            ToastService.showSuccess(S.current.common_copiedToClipboard);
          },
        ),
        FluxIconButton(
          label: context.l10n.export_deliverSave,
          icon: AppIcon(AppIcons.saveFile, size: 18),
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
          child: FluxSelectableText(
            markdown,
            style: FluxTheme.of(ctx).textTheme.bodyMedium
                ?.copyWith(height: 1.55),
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
    final theme = FluxTheme.of(context);
    final storeState = ref.watch(cloudBookmarksProvider);
    final filter = ref.watch(cloudBookmarkFilterProvider);
    final facets = ref.watch(cloudBookmarkFacetsProvider);
    final items = ref.watch(filteredCloudBookmarksProvider);
    final titleStyle = topicHeadline(
      theme,
      editorial: context.themeStyle.detail == DetailStyle.editorial,
      read: false,
      fontSize: ref.watch(
        preferencesProvider.select((p) => p.topicCardStyle.titleFontSize),
      ),
      color: theme.colorScheme.onSurface,
    );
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
    final categoryItems = <FluxDropdownItem<String>>[
      FluxDropdownItem<String>(
        value: allCategoryValue,
        label: '${context.l10n.cloudBookmark_filterAll} (${facets.totalCount})',
        leading: AppIcon(AppIcons.bookmarks, size: 16),
      ),
      if (facets.unsetCategoryCount > 0)
        FluxDropdownItem<String>(
          value: kCloudBookmarkUnsetCategory,
          label:
              '${context.l10n.cloudBookmark_filterUnsetCategory} (${facets.unsetCategoryCount})',
          leading: AppIcon(AppIcons.folderOff, size: 16),
        ),
      for (final cat in facets.sortedCategories)
        FluxDropdownItem<String>(
          value: cat,
          label: '$cat (${facets.categoryCounts[cat] ?? 0})',
          leading: AppIcon(AppIcons.folder, size: 16),
        ),
    ];

    Widget emptyState() => FluxEmptyState(
      icon: filter.hasActiveFilters
          ? AppEmptyIcon(AppIcons.searchEmpty)
          : AppEmptyIcon.bookmarks(),
      title: filter.hasActiveFilters
          ? context.l10n.cloudBookmark_emptyFiltered
          : context.l10n.bookmarkSync_localEmpty,
      message: filter.hasActiveFilters
          ? null
          : context.l10n.bookmarkSync_localEmptyDesc,
      action: filter.hasActiveFilters
          ? FluxButton(
              variant: FluxButtonVariant.outlined,
              onPressed: () {
                ref.read(cloudBookmarkFilterProvider.notifier).reset();
              },
              child: Text(context.l10n.cloudBookmark_filterReset),
            )
          : FluxButton(
              onPressed: () {
                Navigator.of(context).push(
                  InteractionPageRoute(
                    builder: (_) => const BookmarkMigrationPage(),
                  ),
                );
              },
              icon: AppIcon(AppIcons.inbox, size: 18),
              child: Text(context.l10n.bookmarkSync_importFromForum),
            ),
    );

    final header = Column(
      mainAxisSize: MainAxisSize.min,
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
                    child: FluxDropdown<String>(
                      compact: true,
                      isDense: true,
                      menuMinWidth: 180,
                      value:
                          categoryItems.any(
                            (item) => item.value == selectedCategoryValue,
                          )
                          ? selectedCategoryValue
                          : allCategoryValue,
                      items: categoryItems,
                      onChanged: (val) {
                        if (val == null || val == allCategoryValue) {
                          ref
                              .read(cloudBookmarkFilterProvider.notifier)
                              .update(
                                (cur) => cur.copyWith(clearCategory: true),
                              );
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
                FluxDropdown<CloudBookmarkSortBy>(
                  compact: true,
                  isDense: true,
                  menuMinWidth: 148,
                  value: filter.sortBy,
                  items: [
                    FluxDropdownItem<CloudBookmarkSortBy>(
                      value: CloudBookmarkSortBy.bookmarkedAtDesc,
                      label: context.l10n.cloudBookmark_sortNewest,
                      leading: AppIcon(AppIcons.clock, size: 16),
                    ),
                    FluxDropdownItem<CloudBookmarkSortBy>(
                      value: CloudBookmarkSortBy.bookmarkedAtAsc,
                      label: context.l10n.cloudBookmark_sortBookmarkedAtAsc,
                      leading: AppIcon(AppIcons.history, size: 16),
                    ),
                    FluxDropdownItem<CloudBookmarkSortBy>(
                      value: CloudBookmarkSortBy.updatedAtDesc,
                      label: context.l10n.cloudBookmark_sortUpdatedAt,
                      leading: AppIcon(AppIcons.reload, size: 16),
                    ),
                    FluxDropdownItem<CloudBookmarkSortBy>(
                      value: CloudBookmarkSortBy.frequentlyOpened,
                      label: context.l10n.cloudBookmark_sortFrequentlyOpened,
                      leading: AppIcon(AppIcons.preview, size: 16),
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
                  FluxPressable(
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
                FluxPressable(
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
                          : FluxSwatches.transparent,
                      borderRadius: context.shapes.borderRadius(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppIcon(
                          AppIcons.filter,
                          size: 16,
                          fill: extraFilterCount > 0 ? 1 : 0,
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
                      const FluxSpinner(size: 14),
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
                        FluxButton(
                          variant: FluxButtonVariant.plain,
                          style: FluxButtonStyle.fixed(
                            density: FluxDensity.compact,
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
                  FluxLinearProgress(
                    minHeight: 4,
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
            child: FluxPressable(
              borderRadius: context.shapes.borderRadius(10),
              onTap: () {
                final err = storeState.lastError!;
                showAppDialog<void>(
                  context: context,
                  builder: (ctx) => FluxAlertDialog(
                    title: Text(ctx.l10n.bookmarkSync_localTab),
                    content: FluxSelectableText(err),
                    actions: [
                      FluxButton(
                        variant: FluxButtonVariant.plain,
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: err));
                          ToastService.showSuccess(
                            S.current.common_copiedToClipboard,
                          );
                        },
                        child: Text(ctx.l10n.common_copy),
                      ),
                      FluxButton(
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
                    FluxButton(
                      variant: FluxButtonVariant.plain,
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
      ],
    );

    // 手机上让筛选、同步提示和收藏共用一个滚动区域，顶栏才能采样实际内容。
    final scrollHeader = !PlatformUtils.isDesktop;
    final list = FluxRefreshIndicator(
      edgeOffset: scrollHeader ? widget.topInset : 0,
      onRefresh: _onPullRefresh,
      child: !scrollHeader && items.isEmpty
          ? emptyState()
          : CustomScrollView(
              physics: items.isEmpty
                  ? const AlwaysScrollableScrollPhysics()
                  : null,
              slivers: [
                if (scrollHeader)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.only(top: widget.topInset),
                      child: header,
                    ),
                  ),
                if (items.isEmpty)
                  SliverFillRemaining(hasScrollBody: false, child: emptyState())
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      TopicCardAppearance.listInset,
                      8,
                      TopicCardAppearance.listInset,
                      16 + MediaQuery.paddingOf(context).bottom,
                    ),
                    sliver: SliverList.builder(
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final item = items[index];
                        final isBusy = _busyKeys.contains(item.dedupeKey);
                        return _LocalBookmarkRow(
                          item: item,
                          titleStyle: titleStyle,
                          first: index == 0,
                          selected: false,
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
              ],
            ),
    );
    if (scrollHeader) return list;
    return Padding(
      padding: EdgeInsets.only(top: widget.topInset),
      child: Column(
        children: [
          header,
          Expanded(child: list),
        ],
      ),
    );
  }
}

class _LocalBookmarkRow extends StatelessWidget {
  const _LocalBookmarkRow({
    required this.item,
    required this.titleStyle,
    required this.first,
    required this.selected,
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
  final TextStyle titleStyle;
  final bool first;
  final bool selected;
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
    final theme = FluxTheme.of(context);
    final row = TopicCardAppearance.of(theme);
    final radius = context.shapes.borderRadius(row.radius);
    return FeedCardFrame(
      inset: false,
      padded: false,
      first: first,
      selected: selected,
      interactive: (face) => TopicCardInteractiveSurface(
        borderRadius: radius,
        onTap: onTap,
        child: face,
      ),
      child: Padding(
        padding: row.padding,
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
                    style: titleStyle,
                  ),
                ),
                if (isBusy)
                  const Padding(
                    padding: EdgeInsets.all(10),
                    child: FluxSpinner(size: 16),
                  )
                else
                  FluxMenuButton<String>(
                    icon: AppIcon(AppIcons.moreVert, size: 18),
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
                      FluxMenuItem(
                        value: 'toggle_pin',
                        child: Row(
                          children: [
                            AppIcon(
                              item.pinned ? AppIcons.unpin : AppIcons.pin,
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
                      FluxMenuItem(
                        value: 'edit',
                        child: Row(
                          children: [
                            AppIcon(AppIcons.compose, size: 18),
                            const SizedBox(width: 8),
                            Text(ctx.l10n.common_edit),
                          ],
                        ),
                      ),
                      if (item.hasLocalArticle)
                        FluxMenuItem(
                          value: 'view_offline',
                          child: Row(
                            children: [
                              AppIcon(AppIcons.article, size: 18),
                              const SizedBox(width: 8),
                              Text(ctx.l10n.bookmarkSync_viewOfflineArticle),
                            ],
                          ),
                        ),
                      FluxMenuItem(
                        value: 'save_offline',
                        child: Row(
                          children: [
                            AppIcon(AppIcons.download, size: 18),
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
                        FluxMenuItem(
                          value: 'sync_notion',
                          child: Row(
                            children: [
                              AppIcon(AppIcons.cloudUpload, size: 18),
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
                        FluxMenuItem(
                          value: 'open_notion',
                          child: Row(
                            children: [
                              AppIcon(AppIcons.openInNew, size: 18),
                              const SizedBox(width: 8),
                              Text(ctx.l10n.bookmarkSync_openInNotion),
                            ],
                          ),
                        ),
                      FluxMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            AppIcon(
                              AppIcons.trash,
                              size: 18,
                              color: theme.colorScheme.error,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              ctx.l10n.common_delete,
                              style: TextStyle(color: theme.colorScheme.error),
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
            const SizedBox(height: 8),
            _LocalBookmarkMetadata(item: item),
          ],
        ),
      ),
    );
  }
}

/// 离线数据只存作者名。使用本地头像占位，保留收藏分类和同步状态。
class _LocalBookmarkMetadata extends StatelessWidget {
  const _LocalBookmarkMetadata({required this.item});

  final CloudBookmarkItem item;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    final style = theme.textTheme.bodySmall?.copyWith(color: color);
    Widget label(AppIconSpec? icon, String value) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          AppIcon(icon, size: 13, color: color),
          const SizedBox(width: 3),
        ],
        Flexible(
          child: Text(
            value,
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );

    // 自定义标签保留原图标，原帖标签沿用话题卡的 # 样式，同名只显示一次。
    final seenTags = item.tags.map((tag) => tag.trim().toLowerCase()).toSet();
    final siteTags = [
      for (final name in item.siteTags.map((tag) => tag.trim()))
        if (name.isNotEmpty && seenTags.add(name.toLowerCase()))
          Tag(name: name),
    ];
    final details = [
      if (item.pinned) label(AppIcons.pin, context.l10n.bookmarks_pinned),
      if (item.category?.isNotEmpty == true)
        label(AppIcons.folder, item.category!),
      for (final tag in item.tags) label(AppIcons.tag, tag),
      if (item.siteCategory?.isNotEmpty == true)
        label(null, item.siteCategory!),
      if (siteTags.isNotEmpty)
        CategoryTagsLine(tags: siteTags, metaColor: color),
      if (item.hasLocalArticle)
        label(AppIcons.checkCircle, context.l10n.bookmarkSync_badgeOffline),
      if (item.hasNotionBackup)
        label(AppIcons.cloudDone, context.l10n.cloudBookmark_notionName),
    ];
    final time = Text(
      TimeUtils.formatRelativeTime(item.bookmarkedAt),
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return Row(
      children: [
        if (item.author.isNotEmpty) ...[
          SmartAvatar(
            imageUrl: item.authorAvatarUrl(size: 64),
            radius: 16,
            fallbackText: item.author,
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (item.author.isNotEmpty)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '@${item.author}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    time,
                  ],
                ),
              if (details.isNotEmpty || item.author.isEmpty)
                Wrap(
                  spacing: 8,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [...details, if (item.author.isEmpty) time],
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CloudFilterSheetBody extends StatefulWidget {
  const _CloudFilterSheetBody({required this.facets, required this.initial});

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
    final theme = FluxTheme.of(context);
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
                FluxChoiceChip(
                  label: Text(option.$2),
                  selected: _draft.sortBy == option.$1,
                  onSelected: (_) => setState(
                    () => _draft = _draft.copyWith(sortBy: option.$1),
                  ),
                ),
            ],
          ),

          const SizedBox(height: 14),

          Text(
            context.l10n.cloudBookmark_filterContentState,
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: 8),
          FluxButtonGroup<CloudBookmarkContentFilter>.connected(
            minTargetHeight: 0,
            items: [
              FluxButtonGroupItem(
                value: CloudBookmarkContentFilter.all,
                label: Text(context.l10n.cloudBookmark_filterContentAll),
              ),
              FluxButtonGroupItem(
                value: CloudBookmarkContentFilter.synced,
                label: Text(
                  '${context.l10n.cloudBookmark_filterContentSynced} (${facets.syncedContentCount})',
                ),
              ),
              FluxButtonGroupItem(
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
                  FluxFilterChip(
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
              FluxSwitchRow(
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
                  FluxChoiceChip(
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
                  FluxChoiceChip(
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
          FluxButton(
            onPressed: () => Navigator.of(context).pop(_draft),
            child: Text(context.l10n.common_confirm),
          ),
        ],
      ),
    );
  }
}
