import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ai_model_manager/ai_model_manager.dart'
    show SwipeActionCell, SwipeAction, SwipeActionScope;

import '../models/web_bookmark.dart';
import '../models/web_history_item.dart';
import '../providers/web_bookmark_provider.dart';
import '../providers/web_history_provider.dart';
import '../utils/time_utils.dart';
import '../l10n/s.dart';
import '../utils/dialog_utils.dart';

import '../theme/app_colors.dart';

class WebBookmarkListPage extends ConsumerWidget {
  const WebBookmarkListPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bookmarks = ref.watch(webBookmarkProvider);
    final theme = FluxTheme.of(context);

    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(context.l10n.myBrowser_bookmarks),
        actions: [
          FluxIconButton(
            icon: AppIcon(AppIcons.add),
            label: context.l10n.myBrowser_addManually,
            onPressed: () => _showAddDialog(context, ref),
          ),
        ],
      ),
      scrollBody: (topInset) => bookmarks.isEmpty
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AppIcon(
                      AppIcons.star,
                      size: 64,
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.4,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      context.l10n.myBrowser_empty,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : SwipeActionScope(
              child: ListView.builder(
                padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
                itemCount: bookmarks.length,
                itemBuilder: (context, index) {
                  final item = bookmarks[index];
                  return Padding(
                    padding: EdgeInsets.only(
                      bottom: index < bookmarks.length - 1 ? 12 : 0,
                    ),
                    child: SwipeActionCell(
                      key: ValueKey(item.url),
                      trailingActions: [
                        SwipeAction(
                          icon: AppIcons.compose,
                          color: context.appColors.blue,
                          label: S.current.myBrowser_edit,
                          onPressed: () => _showEditDialog(context, ref, item),
                        ),
                        SwipeAction(
                          icon: AppIcons.trash,
                          color: context.appColors.red,
                          label: S.current.myBrowser_delete,
                          onPressed: () => _confirmDelete(context, ref, item),
                        ),
                      ],
                      child: _BookmarkCard(
                        item: item,
                        onTap: () => Navigator.of(context).pop(item.url),
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }

  void _showAddDialog(BuildContext context, WidgetRef ref) {
    final urlController = TextEditingController();
    final titleController = TextEditingController();

    showAppDialog(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        scrollable: true,
        title: Text(S.current.myBrowser_addManually),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FluxTextField(
              controller: urlController,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: FluxInputDecoration(
                labelText: S.current.myBrowser_inputUrl,
                hintText: 'https://',
              ),
            ),
            const SizedBox(height: 12),
            FluxTextField(
              controller: titleController,
              decoration: FluxInputDecoration(
                labelText: S.current.myBrowser_inputTitle,
              ),
            ),
          ],
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(ctx),
            child: Text(S.current.common_cancel),
          ),
          FluxButton(
            onPressed: () {
              var url = urlController.text.trim();
              if (url.isEmpty) return;
              if (!url.startsWith('http://') && !url.startsWith('https://')) {
                url = 'https://$url';
              }
              ref
                  .read(webBookmarkProvider.notifier)
                  .add(
                    WebBookmark(
                      url: url,
                      title: titleController.text.trim(),
                      createdAt: DateTime.now(),
                    ),
                  );
              Navigator.pop(ctx);
            },
            child: Text(S.current.common_confirm),
          ),
        ],
      ),
    );
  }

  void _showEditDialog(BuildContext context, WidgetRef ref, WebBookmark item) {
    final titleController = TextEditingController(text: item.title);

    showAppDialog(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        scrollable: true,
        title: Text(S.current.myBrowser_editTitle),
        content: FluxTextField(
          controller: titleController,
          autofocus: true,
          decoration: FluxInputDecoration(
            labelText: S.current.myBrowser_inputTitle,
          ),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(ctx),
            child: Text(S.current.common_cancel),
          ),
          FluxButton(
            onPressed: () {
              final notifier = ref.read(webBookmarkProvider.notifier);
              notifier.removeByUrl(item.url);
              notifier.add(
                WebBookmark(
                  url: item.url,
                  title: titleController.text.trim(),
                  createdAt: item.createdAt,
                ),
              );
              Navigator.pop(ctx);
            },
            child: Text(S.current.common_confirm),
          ),
        ],
      ),
    );
  }

  void _confirmDelete(BuildContext context, WidgetRef ref, WebBookmark item) {
    showAppDialog(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        title: Text(S.current.myBrowser_delete),
        content: Text(S.current.myBrowser_confirmDelete),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(ctx),
            child: Text(S.current.common_cancel),
          ),
          FluxButton(
            onPressed: () {
              ref.read(webBookmarkProvider.notifier).removeByUrl(item.url);
              Navigator.pop(ctx);
            },
            style: FluxButtonStyle.fixed(
              backgroundColor: FluxTheme.of(ctx).colorScheme.error,
            ),
            child: Text(S.current.myBrowser_delete),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 浏览历史页（二级页面）
// ---------------------------------------------------------------------------

class WebHistoryPage extends ConsumerWidget {
  const WebHistoryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(webHistoryProvider);
    final theme = FluxTheme.of(context);

    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(context.l10n.myBrowser_history),
        actions: [
          if (history.isNotEmpty)
            FluxIconButton(
              icon: AppIcon(AppIcons.clearList),
              label: context.l10n.myBrowser_clearHistory,
              onPressed: () => _confirmClear(context, ref),
            ),
        ],
      ),
      scrollBody: (topInset) => history.isEmpty
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AppIcon(
                      AppIcons.history,
                      size: 64,
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.4,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      context.l10n.myBrowser_historyEmpty,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : SwipeActionScope(
              child: ListView.builder(
                padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
                itemCount: history.length,
                itemBuilder: (context, index) {
                  final item = history[index];
                  return Padding(
                    padding: EdgeInsets.only(
                      bottom: index < history.length - 1 ? 12 : 0,
                    ),
                    child: SwipeActionCell(
                      key: ValueKey(
                        '${item.url}_${item.visitedAt.millisecondsSinceEpoch}',
                      ),
                      trailingActions: [
                        SwipeAction(
                          icon: AppIcons.trash,
                          color: context.appColors.red,
                          label: S.current.myBrowser_delete,
                          onPressed: () => ref
                              .read(webHistoryProvider.notifier)
                              .removeByUrl(item.url),
                        ),
                      ],
                      child: _HistoryCard(
                        item: item,
                        onTap: () => Navigator.of(context).pop(item.url),
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }

  void _confirmClear(BuildContext context, WidgetRef ref) {
    showAppDialog(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        title: Text(S.current.myBrowser_clearHistory),
        content: Text(S.current.myBrowser_clearHistoryConfirm),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(ctx),
            child: Text(S.current.common_cancel),
          ),
          FluxButton(
            onPressed: () {
              ref.read(webHistoryProvider.notifier).clearAll();
              Navigator.pop(ctx);
            },
            style: FluxButtonStyle.fixed(
              backgroundColor: FluxTheme.of(ctx).colorScheme.error,
            ),
            child: Text(S.current.myBrowser_clearHistory),
          ),
        ],
      ),
    );
  }
}

/// 历史卡片
class _HistoryCard extends StatelessWidget {
  final WebHistoryItem item;
  final VoidCallback onTap;

  const _HistoryCard({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final uri = Uri.tryParse(item.url);
    final host = uri?.host ?? '';

    return FluxPressable(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: ShapeDecoration(
                color: context.appColors.purple.withValues(alpha: 0.1),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(12),
                ),
              ),
              child: AppIcon(
                AppIcons.history,
                color: context.appColors.purple,
                size: 24,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title.isNotEmpty ? item.title : item.url,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          host.isNotEmpty ? host : item.url,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        TimeUtils.formatRelativeTime(item.visitedAt),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            AppIcon(
              AppIcons.chevronRight,
              color: theme.colorScheme.outline.withValues(alpha: 0.4),
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}

/// 收藏卡片 — 不包 Card，由外层 SwipeActionCell 提供容器
class _BookmarkCard extends StatelessWidget {
  final WebBookmark item;
  final VoidCallback onTap;

  const _BookmarkCard({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final uri = Uri.tryParse(item.url);
    final host = uri?.host ?? '';

    return FluxPressable(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: ShapeDecoration(
                color: context.emphasis.accent.withValues(alpha: 0.1),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(12),
                ),
              ),
              child: AppIcon(
                AppIcons.network,
                color: context.emphasis.accent,
                size: 24,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title.isNotEmpty ? item.title : item.url,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          host.isNotEmpty ? host : item.url,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        TimeUtils.formatRelativeTime(item.createdAt),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            AppIcon(
              AppIcons.chevronRight,
              color: theme.colorScheme.outline.withValues(alpha: 0.4),
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}
