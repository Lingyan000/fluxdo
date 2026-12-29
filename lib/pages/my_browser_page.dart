import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart' show TextInputAction;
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
import '../widgets/common/adaptive_text_edit.dart';

import '../theme/app_colors.dart';

class WebBookmarkListPage extends ConsumerWidget {
  const WebBookmarkListPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bookmarks = ref.watch(webBookmarkProvider);
    final theme = FluxTheme.of(context);
    final desktop = FluxAdaptive.of(context).platform.isDesktopPlatform;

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
                findChildIndexCallback: (key) {
                  final index = bookmarks.indexWhere(
                    (b) => ValueKey(b.url) == key,
                  );
                  return index < 0 ? null : index;
                },
                itemBuilder: (context, index) {
                  final item = bookmarks[index];
                  final card = _BookmarkCard(
                    item: item,
                    showArrow: !desktop,
                    onTap: () => Navigator.of(context).pop(item.url),
                  );
                  void delete() => _confirmDelete(context, ref, item);
                  return Padding(
                    key: ValueKey(item.url),
                    padding: EdgeInsets.only(
                      bottom: index < bookmarks.length - 1 ? 12 : 0,
                    ),
                    child: AdaptiveTextEdit(
                      label: context.l10n.myBrowser_inputTitle,
                      dialogTitle: context.l10n.myBrowser_editTitle,
                      initialValue: item.title,
                      padding: const EdgeInsets.all(16),
                      onSave: (title) => ref
                          .read(webBookmarkProvider.notifier)
                          .rename(item.url, title),
                      builder: (edit, editor) {
                        if (desktop) {
                          return FluxCard(
                            margin: EdgeInsets.zero,
                            child:
                                editor ??
                                Row(
                                  children: [
                                    Expanded(child: card),
                                    FluxIconButton(
                                      icon: AppIcon(AppIcons.compose, size: 18),
                                      label: context.l10n.myBrowser_editTitle,
                                      onPressed: edit,
                                    ),
                                    FluxIconButton(
                                      icon: AppIcon(AppIcons.trash, size: 18),
                                      label: context.l10n.myBrowser_delete,
                                      onPressed: delete,
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                ),
                          );
                        }
                        return SwipeActionCell(
                          key: ValueKey(item.url),
                          trailingActions: [
                            SwipeAction(
                              icon: AppIcons.compose,
                              color: context.appColors.blue,
                              label: S.current.myBrowser_edit,
                              onPressed: edit,
                            ),
                            SwipeAction(
                              icon: AppIcons.trash,
                              color: context.appColors.red,
                              label: S.current.myBrowser_delete,
                              onPressed: delete,
                            ),
                          ],
                          child: card,
                        );
                      },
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
      onDisposed: () {
        urlController.dispose();
        titleController.dispose();
      },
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
              textInputAction: TextInputAction.next,
              decoration: FluxInputDecoration(
                floatingLabelBehavior: FluxLabelBehavior.inside,
                labelText: S.current.myBrowser_inputUrl,
                hintText: 'https://',
              ),
            ),
            const SizedBox(height: 12),
            FluxTextField(
              controller: titleController,
              decoration: FluxInputDecoration(
                floatingLabelBehavior: FluxLabelBehavior.inside,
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

/// 收藏内容。桌面的编辑、删除和打开网页各有独立点击区域。
class _BookmarkCard extends StatelessWidget {
  final WebBookmark item;
  final VoidCallback onTap;
  final bool showArrow;

  const _BookmarkCard({
    required this.item,
    required this.onTap,
    required this.showArrow,
  });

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
            if (showArrow)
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
