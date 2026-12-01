import 'package:common_ui/common_ui.dart'
    show InteractionPageRoute, UiEmphasisContext;
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';
import 'package:m3e_ui/m3e_ui.dart';
import '../../models/cloud_bookmark.dart';
import '../../models/topic.dart';
import '../../l10n/s.dart';
import '../../pages/notion_settings_page.dart';
import '../../providers/cloud_bookmark_providers.dart';
import '../../providers/discourse_providers.dart';
import '../../providers/export_history_provider.dart';
import '../../providers/notion_config_provider.dart';
import '../../services/public_file_channel.dart';
import '../../services/toast_service.dart';
import '../../storage/export_history_dao.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/export_utils.dart';
import '../../utils/platform_utils.dart';
import '../../utils/share_utils.dart';
import '../bookmark/cloud_bookmark_edit_sheet.dart';
import '../common/app_bottom_sheet.dart';

/// 导出与收藏动作：本地文件保存/另存为/分享、收入本地收藏（可选含正文）、导出到 Notion。
enum _ExportAction { save, saveAs, share, localBookmark, notion }

/// 导出文章选项 Sheet
class ExportSheet extends ConsumerStatefulWidget {
  final TopicDetail detail;

  const ExportSheet({super.key, required this.detail});

  static Future<void> show(BuildContext context, TopicDetail detail) {
    return showAppBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => ExportSheet(detail: detail),
    );
  }

  @override
  ConsumerState<ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends ConsumerState<ExportSheet> {
  ExportScope _scope = ExportScope.firstPostOnly;
  ExportFormat _format = ExportFormat.markdown;

  _ExportAction? _running;
  int _progress = 0;
  int _total = 0;

  int get _totalPostsCount => widget.detail.postStream.stream.length;

  bool get _willBeLimited =>
      _format == ExportFormat.markdown &&
      _scope == ExportScope.allPosts &&
      _totalPostsCount > ExportUtils.maxMarkdownPosts;

  Future<void> _run(_ExportAction action) async {
    if (_running != null) return;
    setState(() {
      _running = action;
      _progress = 0;
      _total = 0;
    });

    try {
      switch (action) {
        case _ExportAction.save:
          await _exportLocal(ExportDelivery.save);
        case _ExportAction.saveAs:
          await _exportLocal(ExportDelivery.saveAs);
        case _ExportAction.share:
          await _exportLocal(ExportDelivery.share);
        case _ExportAction.localBookmark:
          await _saveToLocalBookmark();
        case _ExportAction.notion:
          await _exportToNotion();
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(
          S.current.export_failed(formatBookmarkErrorMessage(e)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _running = null);
      }
    }
  }

  Future<void> _exportLocal(ExportDelivery delivery) async {
    final result = await ExportUtils.exportTopic(
      detail: widget.detail,
      scope: _scope,
      format: _format,
      delivery: delivery,
      onProgress: (current, total) {
        if (mounted) {
          setState(() {
            _progress = current;
            _total = total;
          });
        }
      },
    );
    final isSaving =
        delivery == ExportDelivery.save || delivery == ExportDelivery.saveAs;
    if (isSaving && !result.shared) return;
    await ref
        .read(exportHistoryProvider.notifier)
        .add(
          ExportHistoryEntry(
            id: const Uuid().v4(),
            sourceType: ExportHistorySource.topic,
            sourceTopicId: widget.detail.id,
            sourceTitle: widget.detail.title,
            format: _format == ExportFormat.markdown
                ? ExportHistoryFormat.markdown
                : ExportHistoryFormat.html,
            targetType: isSaving
                ? ExportHistoryTarget.localFile
                : ExportHistoryTarget.shared,
            targetRef: isSaving ? (result.finalPath ?? '') : '',
            status: ExportHistoryStatus.success,
            createdAt: DateTime.now(),
            size: result.byteSize,
            postCount: result.postCount,
          ),
        );
    if (isSaving) {
      final name = result.displayName?.isNotEmpty == true
          ? result.displayName!
          : p.basename(result.finalPath ?? '');
      ToastService.showSuccess(S.current.export_savedAs(name));
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _saveToLocalBookmark() async {
    final existing = ref
        .read(cloudBookmarksProvider)
        .findByKey(widget.detail.id);
    if (!mounted) return;
    final edited = await showCloudBookmarkEditSheet(
      context: context,
      ref: ref,
      title: widget.detail.title,
      initialCategory: existing?.category,
      initialTags: existing?.tags ?? const [],
      initialNote: existing?.note ?? '',
      showContentSyncToggle: true,
      initialSyncContent: existing == null || !existing.hasLocalArticle,
      allowDelete: existing != null,
    );
    if (edited == null || !mounted) return;

    final store = ref.read(cloudBookmarksProvider.notifier);
    if (edited.deleted && existing != null) {
      await store.deleteLocal(existing);
      if (mounted) {
        ToastService.showSuccess(S.current.cloudBookmark_deleted);
        Navigator.pop(context);
      }
      return;
    }

    final categoryMap = ref.read(categoryMapProvider).value;
    final siteCategoryName = categoryMap?[widget.detail.categoryId]?.name;
    final draft = existing != null
        ? existing.copyWith(
            category: edited.category,
            clearCategory: edited.category == null,
            tags: edited.tags,
            note: edited.note,
            updatedAt: DateTime.now(),
          )
        : CloudBookmarkItem.fromTopicDetail(
            detail: widget.detail,
            siteCategoryName: siteCategoryName,
            category: edited.category,
            tags: edited.tags,
            note: edited.note,
          );

    final saved = await store.upsertLocal(draft);
    if (edited.alsoSyncContent) {
      await store.saveOfflineArticle(
        item: saved,
        detail: widget.detail,
        includeAllPosts: _scope == ExportScope.allPosts,
        onProgress: (cur, total) {
          if (!mounted) return;
          setState(() {
            _progress = cur;
            _total = total;
          });
        },
      );
    }
    if (mounted) {
      ToastService.showSuccess(
        edited.alsoSyncContent
            ? S.current.bookmarkSync_savedWithOfflineArticle
            : S.current.cloudBookmark_saved,
      );
      Navigator.pop(context);
    }
  }

  Future<void> _exportToNotion() async {
    await ref.read(notionConfigProvider.notifier).ensureLoaded();
    final cfg = ref.read(notionConfigProvider);
    if (!cfg.isComplete) {
      if (!mounted) return;
      Navigator.push(
        context,
        InteractionPageRoute(builder: (_) => const NotionSettingsPage()),
      );
      return;
    }

    final existing = ref
        .read(cloudBookmarksProvider)
        .findByKey(widget.detail.id);
    final categoryMap = ref.read(categoryMapProvider).value;
    final siteCategoryName = categoryMap?[widget.detail.categoryId]?.name;
    final draft =
        existing ??
        CloudBookmarkItem.fromTopicDetail(
          detail: widget.detail,
          siteCategoryName: siteCategoryName,
        );

    final synced = await ref
        .read(cloudBookmarksProvider.notifier)
        .syncToNotionSingle(
          item: draft,
          detail: widget.detail,
          syncContent: true,
          includeAllPosts: _scope == ExportScope.allPosts,
          onProgress: (cur, total) {
            if (!mounted) return;
            setState(() {
              _progress = cur;
              _total = total;
            });
          },
        );

    if (synced.effectiveDocumentUrl != null) {
      await ref
          .read(exportHistoryProvider.notifier)
          .add(
            ExportHistoryEntry(
              id: const Uuid().v4(),
              sourceType: ExportHistorySource.topic,
              sourceTopicId: widget.detail.id,
              sourceTitle: widget.detail.title,
              format: ExportHistoryFormat.notion,
              targetType: ExportHistoryTarget.notion,
              targetRef: synced.effectiveDocumentUrl!,
              status: ExportHistoryStatus.success,
              createdAt: DateTime.now(),
              size: 0,
              postCount: _scope == ExportScope.allPosts ? _totalPostsCount : 1,
            ),
          );
    }

    if (mounted) {
      ToastService.showSuccess(S.current.notion_syncSucceed);
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final existingLocal = ref
        .watch(cloudBookmarksProvider)
        .findByKey(widget.detail.id);
    final notionReady = ref.watch(
      notionConfigProvider.select((c) => c.isComplete),
    );
    final busy = _running != null;

    return AppSheetScaffold(
      title: context.l10n.export_title,
      showCloseButton: false,
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionLabel(theme, context.l10n.export_range),
          M3eButtonGroup<ExportScope>(
            items: [
              M3eButtonGroupItem(
                value: ExportScope.firstPostOnly,
                label: Text(context.l10n.export_firstPostOnly),
                icon: const Icon(Symbols.article_rounded),
              ),
              M3eButtonGroupItem(
                value: ExportScope.allPosts,
                label: Text(context.l10n.common_all),
                icon: const Icon(Symbols.forum_rounded),
              ),
            ],
            selected: _scope,
            onSelected: busy ? (_) {} : (v) => setState(() => _scope = v),
          ),
          const SizedBox(height: 16),
          _sectionLabel(theme, context.l10n.export_format),
          M3eButtonGroup<ExportFormat>(
            items: const [
              M3eButtonGroupItem(
                value: ExportFormat.markdown,
                label: Text('Markdown'),
                icon: Icon(Symbols.code_rounded),
              ),
              M3eButtonGroupItem(
                value: ExportFormat.html,
                label: Text('HTML'),
                icon: Icon(Symbols.html_rounded),
              ),
            ],
            selected: _format,
            onSelected: busy ? (_) {} : (v) => setState(() => _format = v),
          ),
          if (_willBeLimited) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Symbols.info_rounded,
                  size: 14,
                  color: context.emphasis.accent,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    context.l10n.export_markdownLimit(
                      ExportUtils.maxMarkdownPosts,
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: context.emphasis.accent,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          _sectionLabel(theme, context.l10n.export_deliverTitle),
          SegmentedCardGroup(
            children: [
              if (PlatformUtils.isDesktop ||
                  PublicFileChannel.hasPublicDownloads)
                _deliveryTile(
                  theme,
                  action: _ExportAction.save,
                  icon: Symbols.save_rounded,
                  title: context.l10n.export_deliverSave,
                  subtitle: PlatformUtils.isDesktop
                      ? context.l10n.export_deliverSaveDescDesktop
                      : context.l10n.export_deliverSaveDescMobile,
                ),
              if (!PlatformUtils.isDesktop)
                _deliveryTile(
                  theme,
                  action: _ExportAction.saveAs,
                  icon: Symbols.drive_folder_upload_rounded,
                  title: context.l10n.export_deliverSaveAs,
                  subtitle: context.l10n.export_deliverSaveAsDesc,
                ),
              if (ShareUtils.canShareFiles)
                _deliveryTile(
                  theme,
                  action: _ExportAction.share,
                  icon: Symbols.share_rounded,
                  title: context.l10n.export_deliverShare,
                  subtitle: context.l10n.export_deliverShareDesc,
                ),
              _deliveryTile(
                theme,
                action: _ExportAction.localBookmark,
                icon: Symbols.bookmarks_rounded,
                title: context.l10n.bookmarkSync_saveToLocal,
                subtitle: existingLocal != null
                    ? (existingLocal.category ??
                          context.l10n.bookmarkSync_alreadyInLocal)
                    : context.l10n.bookmarkSync_saveToLocalDesc,
              ),
              _deliveryTile(
                theme,
                action: _ExportAction.notion,
                icon: Symbols.cloud_upload_rounded,
                title: context.l10n.export_deliverNotion,
                subtitle: notionReady
                    ? context.l10n.export_deliverNotionDesc
                    : context.l10n.export_deliverNotionUnconfigured,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(ThemeData theme, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _deliveryTile(
    ThemeData theme, {
    required _ExportAction action,
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    final cs = theme.colorScheme;
    final isRunning = _running == action;
    final disabled = _running != null && !isRunning;

    return Opacity(
      opacity: disabled ? 0.4 : 1,
      child: ListTile(
        enabled: _running == null,
        onTap: () => _run(action),
        leading: Icon(icon, color: context.emphasis.accent),
        title: Text(
          title,
          style: theme.textTheme.bodyLarge?.copyWith(
            fontWeight: FontWeight.w600,
            color: cs.onSurface,
          ),
        ),
        subtitle: Text(
          isRunning ? _progressLabel(context) : subtitle,
          style: theme.textTheme.bodySmall?.copyWith(
            color: isRunning ? context.emphasis.accent : cs.onSurfaceVariant,
          ),
        ),
        trailing: isRunning
            ? LoadingSpinner(size: 18, color: cs.primary)
            : Icon(Symbols.chevron_right_rounded, color: cs.onSurfaceVariant),
      ),
    );
  }

  String _progressLabel(BuildContext context) {
    if (_total > 0) {
      return context.l10n.export_exporting(_progress, _total);
    }
    return context.l10n.export_exportingNoProgress;
  }
}
