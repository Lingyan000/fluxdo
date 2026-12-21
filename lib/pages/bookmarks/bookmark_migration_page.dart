import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart'
    show UiShapesContext, AppEmptyIcon, AppEmptyState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../models/topic.dart';
import '../../providers/cloud_bookmark_providers.dart';
import '../../providers/discourse_providers.dart';
import '../../services/discourse/discourse_service.dart';
import '../../services/toast_service.dart';
import '../../utils/bookmark_name_utils.dart';

/// 从论坛书签导入到本地收藏：
/// - 列表滚到底部自动加载下一页（无需手动点按钮翻页）；
/// - 支持挑选导入，也支持「一键导入全部论坛书签」（实时展示进度、可随时停止）；
/// - 仅拉取书签元数据与原分类，绝不批量抓取帖子正文、绝不删除原论坛书签。
class BookmarkMigrationPage extends ConsumerStatefulWidget {
  const BookmarkMigrationPage({super.key});

  @override
  ConsumerState<BookmarkMigrationPage> createState() =>
      _BookmarkMigrationPageState();
}

class _BookmarkMigrationPageState extends ConsumerState<BookmarkMigrationPage> {
  final ScrollController _scrollController = ScrollController();
  final List<Topic> _loadedTopics = [];
  final Set<int> _selectedTopicIds = {};
  final TextEditingController _overrideCategoryController =
      TextEditingController();
  final TextEditingController _extraTagController = TextEditingController();

  Set<int> _importedTopicIds = const {};
  bool _showBatchOptions = false;

  int _nextPage = 0;
  bool _hasMore = true;
  bool _loadingPage = false;
  bool _importingSelected = false;
  bool _importingAll = false;
  bool _cancelImportAll = false;

  int _importDone = 0;
  int _importTotal = 0;
  int _allPagesFetched = 0;
  int _allImportedCount = 0;
  int _allSkippedCount = 0;
  String? _loadError;

  bool get _isBusy => _importingSelected || _importingAll;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    Future.microtask(_refreshImportedIds);
    _loadNextPage();
  }

  @override
  void dispose() {
    _cancelImportAll = true;
    _scrollController.dispose();
    _overrideCategoryController.dispose();
    _extraTagController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients || _loadingPage || !_hasMore || _isBusy) {
      return;
    }
    if (_loadError != null) return;
    final remaining =
        _scrollController.position.maxScrollExtent -
        _scrollController.position.pixels;
    if (remaining <= 320) {
      _loadNextPage();
    }
  }

  Future<void> _refreshImportedIds() async {
    final ids = await ref
        .read(cloudBookmarksProvider.notifier)
        .readImportedTopicIds();
    if (!mounted) return;
    setState(() {
      _importedTopicIds = ids;
      _selectedTopicIds.removeWhere(ids.contains);
    });
  }

  Future<List<Topic>> _loadNextPage() async {
    if (_loadingPage || !_hasMore) return const [];
    setState(() {
      _loadingPage = true;
      _loadError = null;
    });
    try {
      final res = await DiscourseService().getUserBookmarks(
        page: _nextPage,
        limit: 20,
      );
      if (!mounted) return const [];
      final existingIds = {for (final t in _loadedTopics) t.id};
      final newlyAdded = <Topic>[];
      for (final topic in res.topics) {
        if (existingIds.add(topic.id)) {
          _loadedTopics.add(topic);
          newlyAdded.add(topic);
        }
      }
      setState(() {
        _nextPage++;
        _hasMore =
            res.moreTopicsUrl != null &&
            res.moreTopicsUrl!.isNotEmpty &&
            newlyAdded.isNotEmpty;
        _loadingPage = false;
      });
      return newlyAdded;
    } catch (e) {
      if (!mounted) return const [];
      setState(() {
        _loadingPage = false;
        _loadError = formatBookmarkErrorMessage(e);
      });
      return const [];
    }
  }

  void _toggleSelectAllLoaded() {
    final selectable = _loadedTopics
        .where((t) => !_importedTopicIds.contains(t.id))
        .map((t) => t.id)
        .toSet();
    setState(() {
      if (_selectedTopicIds.length == selectable.length &&
          selectable.isNotEmpty) {
        _selectedTopicIds.clear();
      } else {
        _selectedTopicIds
          ..clear()
          ..addAll(selectable);
      }
    });
  }

  Map<int, String> _categoryNameMap() {
    final categoryMap = ref.read(categoryMapProvider).value ?? const {};
    return {
      for (final entry in categoryMap.entries) entry.key: entry.value.name,
    };
  }

  Future<void> _startImportSelected() async {
    if (_isBusy || _selectedTopicIds.isEmpty) return;
    final selected = _loadedTopics
        .where((t) => _selectedTopicIds.contains(t.id))
        .toList(growable: false);
    if (selected.isEmpty) return;

    final overrideCat = _overrideCategoryController.text.trim();
    final extraTag = _extraTagController.text.trim();

    setState(() {
      _importingSelected = true;
      _importDone = 0;
      _importTotal = selected.length;
    });

    try {
      final summary = await ref
          .read(cloudBookmarksProvider.notifier)
          .importOfficialTopics(
            topics: selected,
            categoryNameById: _categoryNameMap(),
            overrideCategory: overrideCat.isEmpty ? null : overrideCat,
            extraTags: extraTag.isEmpty ? const [] : [extraTag],
            onProgress: (done, total) {
              if (!mounted) return;
              setState(() {
                _importDone = done;
                _importTotal = total;
              });
            },
          );
      if (!mounted) return;

      final refreshedIds = await ref
          .read(cloudBookmarksProvider.notifier)
          .readImportedTopicIds();
      if (!mounted) return;

      setState(() {
        _importedTopicIds = refreshedIds;
        _selectedTopicIds.clear();
      });

      ToastService.showSuccess(
        context.l10n.cloudBookmark_migrateResult(
          summary.imported,
          summary.skipped,
          summary.failedItems.length,
        ),
      );
    } catch (e) {
      if (mounted) {
        ToastService.showError(formatBookmarkErrorMessage(e));
      }
    } finally {
      if (mounted) {
        setState(() => _importingSelected = false);
      }
    }
  }

  /// 一键逐页同步并导入全部论坛书签（实时展示页数与条数进度，可随时停止）。
  Future<void> _startImportAll() async {
    if (_isBusy) return;
    final categoryNameById = _categoryNameMap();
    final overrideCat = _overrideCategoryController.text.trim();
    final extraTag = _extraTagController.text.trim();
    final notifier = ref.read(cloudBookmarksProvider.notifier);

    setState(() {
      _importingAll = true;
      _cancelImportAll = false;
      _allPagesFetched = _nextPage;
      _allImportedCount = 0;
      _allSkippedCount = 0;
      _loadError = null;
    });

    try {
      // 1. 先把当前页面已经拉取到的条目导入
      if (_loadedTopics.isNotEmpty) {
        final summary = await notifier.importOfficialTopics(
          topics: List<Topic>.from(_loadedTopics),
          categoryNameById: categoryNameById,
          overrideCategory: overrideCat.isEmpty ? null : overrideCat,
          extraTags: extraTag.isEmpty ? const [] : [extraTag],
        );
        final refreshed = await notifier.readImportedTopicIds();
        if (!mounted) return;
        setState(() {
          _allImportedCount += summary.imported;
          _allSkippedCount += summary.skipped;
          _importedTopicIds = refreshed;
          _selectedTopicIds.removeWhere(refreshed.contains);
        });
      }

      // 2. 继续逐页拉取剩余论坛书签并边拉边导入
      while (mounted && _hasMore && !_cancelImportAll) {
        // 如果正在加载当前页，等它完成
        if (_loadingPage) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          continue;
        }
        final batch = await _loadNextPage();
        if (!mounted) return;
        if (_loadError != null) break;

        if (batch.isNotEmpty) {
          final summary = await notifier.importOfficialTopics(
            topics: batch,
            categoryNameById: categoryNameById,
            overrideCategory: overrideCat.isEmpty ? null : overrideCat,
            extraTags: extraTag.isEmpty ? const [] : [extraTag],
          );
          final refreshed = await notifier.readImportedTopicIds();
          if (!mounted) return;
          setState(() {
            _allPagesFetched = _nextPage;
            _allImportedCount += summary.imported;
            _allSkippedCount += summary.skipped;
            _importedTopicIds = refreshed;
            _selectedTopicIds.removeWhere(refreshed.contains);
          });
        } else {
          setState(() => _allPagesFetched = _nextPage);
        }

        if (_hasMore && !_cancelImportAll) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }

      if (!mounted) return;
      if (_loadError != null) {
        ToastService.showError(_loadError!);
      } else if (_cancelImportAll) {
        ToastService.showInfo(
          context.l10n.cloudBookmark_migrateStopped(
            _allImportedCount,
            _allSkippedCount,
          ),
        );
      } else {
        ToastService.showSuccess(
          context.l10n.cloudBookmark_migrateResult(
            _allImportedCount,
            _allSkippedCount,
            0,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(formatBookmarkErrorMessage(e));
      }
    } finally {
      if (mounted) {
        setState(() {
          _importingAll = false;
          _cancelImportAll = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectableCount = _loadedTopics
        .where((t) => !_importedTopicIds.contains(t.id))
        .length;

    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.bookmarkSync_importFromForum),
        actions: [
          IconButton(
            tooltip: context.l10n.cloudBookmark_migrateBatchOptions,
            icon: Icon(
              _showBatchOptions
                  ? Symbols.expand_less_rounded
                  : Symbols.tune_rounded,
              size: 20,
            ),
            onPressed: _isBusy
                ? null
                : () => setState(() => _showBatchOptions = !_showBatchOptions),
          ),
          if (selectableCount > 0)
            TextButton(
              onPressed: _isBusy ? null : _toggleSelectAllLoaded,
              child: Text(context.l10n.cloudBookmark_migrateSelectPage),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: Row(
              children: [
                Icon(
                  Symbols.shield_rounded,
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    context.l10n.cloudBookmark_migrateSafetyNote,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),

          if (_showBatchOptions)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Column(
                children: [
                  TextField(
                    controller: _overrideCategoryController,
                    enabled: !_isBusy,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText:
                          context.l10n.cloudBookmark_migrateOverrideCategory,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _extraTagController,
                    enabled: !_isBusy,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: context.l10n.cloudBookmark_migrateExtraTag,
                    ),
                  ),
                ],
              ),
            ),

          if (_importingAll)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withValues(
                    alpha: 0.45,
                  ),
                  borderRadius: context.shapes.borderRadius(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const LoadingSpinner(size: 16),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            context.l10n.cloudBookmark_migrateAllProgress(
                              _allPagesFetched,
                              _loadedTopics.length,
                              _allImportedCount,
                            ),
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () =>
                              setState(() => _cancelImportAll = true),
                          child: Text(context.l10n.common_cancel),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const LinearProgressIndicator(),
                  ],
                ),
              ),
            ),

          Expanded(
            child: _loadedTopics.isEmpty && _loadingPage
                ? const Center(child: LoadingSpinner())
                : _loadedTopics.isEmpty && _loadError != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _loadError!,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: _loadNextPage,
                            child: Text(context.l10n.common_retry),
                          ),
                        ],
                      ),
                    ),
                  )
                : _loadedTopics.isEmpty
                ? AppEmptyState(
                    icon: const AppEmptyIcon(Symbols.bookmarks_rounded),
                    title: context.l10n.bookmarks_empty,
                  )
                : ListView.separated(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
                    itemCount:
                        _loadedTopics.length +
                        ((_hasMore || _loadError != null) ? 1 : 0),
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      if (index == _loadedTopics.length) {
                        if (_loadError != null) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Center(
                              child: OutlinedButton.icon(
                                onPressed: _isBusy ? null : _loadNextPage,
                                icon: const Icon(
                                  Symbols.refresh_rounded,
                                  size: 18,
                                ),
                                label: Text(context.l10n.common_retry),
                              ),
                            ),
                          );
                        }
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 16),
                          child: Center(child: LoadingSpinner(size: 20)),
                        );
                      }
                      final topic = _loadedTopics[index];
                      final alreadyImported = _importedTopicIds.contains(
                        topic.id,
                      );
                      final selected = _selectedTopicIds.contains(topic.id);
                      final origName = normalizeBookmarkName(
                        topic.bookmarkName,
                      );

                      return Material(
                        color: alreadyImported
                            ? theme.colorScheme.surfaceContainerLowest
                            : theme.colorScheme.surfaceContainerLow,
                        borderRadius: context.shapes.borderRadius(12),
                        child: CheckboxListTile(
                          value: alreadyImported ? true : selected,
                          onChanged: (alreadyImported || _isBusy)
                              ? null
                              : (checked) {
                                  setState(() {
                                    if (checked == true) {
                                      _selectedTopicIds.add(topic.id);
                                    } else {
                                      _selectedTopicIds.remove(topic.id);
                                    }
                                  });
                                },
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(
                            topic.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                              color: alreadyImported
                                  ? theme.colorScheme.onSurfaceVariant
                                  : null,
                            ),
                          ),
                          subtitle: alreadyImported
                              ? Text(
                                  context
                                      .l10n
                                      .cloudBookmark_migrateAlreadyImported,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.primary,
                                  ),
                                )
                              : (origName != null
                                    ? Text(
                                        origName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: theme
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                      )
                                    : null),
                        ),
                      );
                    },
                  ),
          ),

          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: _selectedTopicIds.isEmpty
                  ? SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: (_isBusy || (_loadedTopics.isEmpty && !_hasMore))
                            ? null
                            : _startImportAll,
                        icon: _importingAll
                            ? const LoadingSpinner(size: 16)
                            : const Icon(
                                Symbols.download_rounded,
                                size: 18,
                              ),
                        label: Text(
                          _importingAll
                              ? context.l10n.cloudBookmark_migrateAllRunning
                              : context.l10n.cloudBookmark_migrateAllButton,
                        ),
                      ),
                    )
                  : Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: _isBusy ? null : _startImportAll,
                          icon: const Icon(
                            Symbols.download_rounded,
                            size: 18,
                          ),
                          label: Text(
                            context.l10n.cloudBookmark_migrateAllShort,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _isBusy ? null : _startImportSelected,
                            icon: _importingSelected
                                ? const LoadingSpinner(size: 16)
                                : const Icon(
                                    Symbols.move_to_inbox_rounded,
                                    size: 18,
                                  ),
                            label: Text(
                              _importingSelected
                                  ? context.l10n.cloudBookmark_migrateProgress(
                                      _importDone,
                                      _importTotal,
                                    )
                                  : context.l10n.cloudBookmark_migrateStart(
                                      _selectedTopicIds.length,
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
