import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ai_model_manager/ai_model_manager.dart'
    show SwipeActionCell, SwipeAction, SwipeActionScope;

import '../models/web_bookmark.dart';
import '../utils/adaptive_menu.dart';
import '../providers/web_bookmark_provider.dart';
import '../providers/web_history_provider.dart';
import '../utils/time_utils.dart';
import '../l10n/s.dart';
import '../utils/dialog_utils.dart';
import '../widgets/browser/browser_site_row.dart';
import '../widgets/common/adaptive_text_edit.dart';

import '../theme/app_colors.dart';

/// 由浏览器接收导航意图，等列表路由弹出后再切换网页。
typedef BrowserLibraryTarget = ({String url, bool newTab});

class WebBookmarkListPage extends ConsumerWidget {
  const WebBookmarkListPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bookmarks = ref.watch(webBookmarkProvider);
    return _LibraryList(
      title: context.l10n.myBrowser_bookmarks,
      action: FluxIconButton(
        icon: AppIcon(AppIcons.add),
        label: context.l10n.myBrowser_addManually,
        onPressed: () => _showAddDialog(context, ref),
      ),
      empty: FluxEmptyState(
        icon: AppEmptyIcon(AppIcons.star),
        title: context.l10n.myBrowser_empty,
      ),
      urls: [for (final item in bookmarks) item.url],
      buildItem: (context, index, editing) {
        final item = bookmarks[index];
        return AdaptiveTextEdit(
          label: context.l10n.myBrowser_inputTitle,
          dialogTitle: context.l10n.myBrowser_editTitle,
          initialValue: item.title,
          padding: const EdgeInsets.all(16),
          onSave: (title) =>
              ref.read(webBookmarkProvider.notifier).rename(item.url, title),
          builder: (edit, editor) =>
              editor ??
              _LibraryRow(
                url: item.url,
                title: item.title,
                time: item.createdAt,
                editing: editing,
                onEdit: edit,
                onDelete: () => _confirmDelete(context, ref, item),
              ),
        );
      },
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

    return _LibraryList(
      title: context.l10n.myBrowser_history,
      action: history.isEmpty
          ? null
          : FluxIconButton(
              icon: AppIcon(AppIcons.clearList),
              color: FluxTheme.of(context).colors.danger,
              label: context.l10n.myBrowser_clearHistory,
              onPressed: () => _confirmClear(context, ref),
            ),
      empty: FluxEmptyState(
        icon: AppEmptyIcon(AppIcons.history),
        title: context.l10n.myBrowser_historyEmpty,
      ),
      urls: [for (final item in history) item.url],
      buildItem: (context, index, editing) {
        final item = history[index];
        return _LibraryRow(
          url: item.url,
          title: item.title,
          time: item.visitedAt,
          editing: editing,
          onDelete: () =>
              ref.read(webHistoryProvider.notifier).removeByUrl(item.url),
        );
      },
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

/// 对较长的浏览记录按需构建，编辑和侧滑状态跟随网址移动。
class _LibraryList extends StatefulWidget {
  const _LibraryList({
    required this.title,
    required this.action,
    required this.empty,
    required this.urls,
    required this.buildItem,
  });
  final String title;
  final Widget? action;
  final Widget empty;
  final List<String> urls;
  final Widget Function(BuildContext, int, bool) buildItem;

  @override
  State<_LibraryList> createState() => _LibraryListState();
}

class _LibraryListState extends State<_LibraryList> {
  bool _editing = false;

  @override
  void didUpdateWidget(_LibraryList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.urls.isEmpty) _editing = false;
  }

  @override
  Widget build(BuildContext context) {
    final desktop = FluxAdaptive.of(context).platform.isDesktopPlatform;
    final urls = widget.urls;
    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(widget.title),
        actions: [
          ?widget.action,
          if (!desktop && urls.isNotEmpty)
            FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () => setState(() => _editing = !_editing),
              child: Text(
                _editing ? context.l10n.common_done : context.l10n.common_edit,
              ),
            ),
        ],
      ),
      scrollBody: (topInset) => urls.isEmpty
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: widget.empty,
            )
          : SwipeActionScope(
              child: ListView.builder(
                padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
                itemCount: urls.length,
                findChildIndexCallback: (key) {
                  if (key is! ValueKey<String>) return null;
                  final index = urls.indexOf(key.value);
                  return index < 0 ? null : index;
                },
                itemBuilder: (context, index) => FluxListItem(
                  key: ValueKey(urls[index]),
                  index: index,
                  count: urls.length,
                  gap: FluxListGroup.defaultGap,
                  child: widget.buildItem(context, index, _editing && !desktop),
                ),
              ),
            ),
    );
  }
}

class _LibraryRow extends ConsumerWidget {
  const _LibraryRow({
    required this.url,
    required this.title,
    required this.time,
    required this.editing,
    required this.onDelete,
    this.onEdit,
  });

  final String url, title;
  final DateTime time;
  final bool editing;
  final VoidCallback? onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final desktop = FluxAdaptive.of(context).platform.isDesktopPlatform;
    final saved =
        onEdit != null ||
        ref.watch(
          webBookmarkProvider.select(
            (items) => items.any((item) => item.url == url),
          ),
        );
    void open({bool newTab = false}) =>
        Navigator.of(context)
            .pop<BrowserLibraryTarget>((url: url, newTab: newTab));
    final delete = FluxIconButton(
      label: l10n.myBrowser_delete,
      icon: AppIcon(
        AppIcons.trash,
        size: 18,
        color: FluxTheme.of(context).colorScheme.error,
      ),
      onPressed: onDelete,
    );
    final more = FluxMenuButton<VoidCallback>(
      tooltip: l10n.common_more,
      icon: AppIcon(AppIcons.moreHoriz, size: 20),
      onSelected: (action) => action(),
      itemBuilder: (context) =>
          adaptivePopupMenuEntries<VoidCallback>(context, [
            AdaptiveMenuItem(
              value: () => open(newTab: true),
              icon: AppIcons.add,
              label: l10n.webview_openNewTab,
            ),
            if (onEdit case final edit?)
              AdaptiveMenuItem(
                value: edit,
                icon: AppIcons.compose,
                label: l10n.myBrowser_editTitle,
              )
            else
              AdaptiveMenuItem(
                value: () =>
                    ref.read(webBookmarkProvider.notifier).toggle(url, title),
                icon: AppIcons.star,
                iconFill: saved ? 1 : 0,
                label: saved
                    ? l10n.webview_removeBookmark
                    : l10n.webview_addBookmark,
              ),
            AdaptiveMenuItem(
              value: onDelete,
              icon: AppIcons.trash,
              label: l10n.myBrowser_delete,
              destructive: true,
            ),
          ]),
    );
    final row = BrowserSiteRow(
      url: url,
      title: title,
      annotation: TimeUtils.formatRelativeTime(time),
      onTap: editing ? onEdit : open,
      trailing: editing
          ? delete
          : desktop && onEdit != null
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FluxIconButton(
                  icon: AppIcon(AppIcons.compose, size: 18),
                  label: l10n.myBrowser_editTitle,
                  onPressed: onEdit,
                ),
                delete,
                more,
              ],
            )
          : more,
    );
    if (editing || desktop && onEdit != null) return row;
    return SwipeActionCell(
      embedded: true,
      trailingActions: [
        if (onEdit case final edit?)
          SwipeAction(
            icon: AppIcons.compose,
            color: context.appColors.blue,
            label: l10n.myBrowser_edit,
            onPressed: edit,
          ),
        SwipeAction(
          icon: AppIcons.trash,
          color: context.appColors.red,
          label: l10n.myBrowser_delete,
          onPressed: onDelete,
        ),
      ],
      child: row,
    );
  }
}
