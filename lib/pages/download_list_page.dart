import 'dart:async';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ai_model_manager/ai_model_manager.dart'
    show SwipeActionCell, SwipeAction, SwipeActionScope;
import 'package:flux_ui/flux_ui.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:cross_file/cross_file.dart';

import '../models/download_item.dart';
import '../models/shortcut_binding.dart';
import '../navigation/navigation_activity_scope.dart';
import '../utils/share_utils.dart';
import '../providers/download_provider.dart';
import '../providers/shortcut_provider.dart';
import '../services/local_notification_service.dart';
import '../services/toast_service.dart';
import '../utils/time_utils.dart';
import '../l10n/s.dart';
import '../utils/dialog_utils.dart';
import '../services/public_file_channel.dart';
import '../utils/platform_utils.dart';
import '../widgets/common/app_context_menu.dart';
import '../theme/app_colors.dart';

/// 下载管理页面
class DownloadListPage extends ConsumerStatefulWidget {
  final String? highlightItemId;

  const DownloadListPage({super.key, this.highlightItemId});

  /// 全局导航到下载列表页面
  static void navigateTo({String? highlightItemId}) {
    navigatorKey.currentState?.push(
      InteractionPageRoute(
        builder: (_) => DownloadListPage(highlightItemId: highlightItemId),
      ),
    );
  }

  @override
  ConsumerState<DownloadListPage> createState() => _DownloadListPageState();
}

class _DownloadListPageState extends ConsumerState<DownloadListPage> {
  final _scrollController = ScrollController();
  final _toolbarKey = GlobalKey();
  ShortcutScopeBinding? _shortcuts;
  // null 表示浏览，顶栏主动进入多选时允许暂时未选任何文件。
  Set<String>? _selection;
  bool _sharing = false;
  String? _highlightingId;
  Timer? _highlightTimer;

  @override
  void initState() {
    super.initState();
    if (widget.highlightItemId case final id?) {
      _highlightingId = id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reveal(id);
      });
    }
  }

  @override
  void dispose() {
    _shortcuts?.dispose();
    _highlightTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _reveal(String id) {
    if (_selection != null) _exitSelection();
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      setState(() => _highlightingId = null);
    });
    if (!_scrollController.hasClients) return;
    final downloads = ref.read(downloadProvider);
    final index = downloads.indexWhere((e) => e.id == id);
    if (index < 0) return;
    // 每项约 80px 高 + 12px 间距
    final offset = (index * 92.0).clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    _scrollController.animateTo(
      offset,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final downloads = ref.watch(downloadProvider);
    final l10n = context.l10n;
    final selection = _selection;
    final selecting = selection != null;
    final interceptBack =
        selecting && NavigationActivityScope.isActive(context);
    final completed = downloads.where(
      (e) => e.status == DownloadItemStatus.completed,
    );
    final all =
        selecting &&
        selection.isNotEmpty &&
        completed.every((e) => selection.contains(e.id));
    final canAct = selecting && selection.isNotEmpty && !_sharing;
    if (selecting) {
      ref.listen(downloadProvider, (_, items) {
        final ids = _selection;
        if (ids == null) return;
        // 下载在后台完成时不自动勾选。已被移除的记录不再参与计数。
        final available = _completedIds(items);
        if (available.isEmpty) {
          _exitSelection();
        } else if (!available.containsAll(ids)) {
          _updateSelection(ids.intersection(available));
        }
      });
    }

    return PopScope(
      canPop: !interceptBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && interceptBack) _exitSelection();
      },
      child: FluxScaffold(
        appBar: FluxPageBar(
          leading: selecting
              ? FluxIconButton(
                  icon: AppIcon(AppIcons.close),
                  label: l10n.common_cancel,
                  onPressed: _exitSelection,
                )
              : null,
          title: Text(
            selecting
                ? l10n.common_selectedCount(selection.length)
                : l10n.myBrowser_downloads,
          ),
          actions: [
            if (selecting)
              FluxIconButton(
                icon: AppIcon(all ? AppIcons.deselect : AppIcons.selectAll),
                label: all ? l10n.webview_deselectAll : l10n.webview_selectAll,
                onPressed: _sharing
                    ? null
                    : all
                    ? _exitSelection
                    : () => _updateSelection(
                        _completedIds(ref.read(downloadProvider)),
                      ),
              )
            else if (completed.isNotEmpty) ...[
              FluxIconButton(
                icon: AppIcon(AppIcons.checklist),
                label: l10n.common_multiSelect,
                onPressed: _enterSelection,
              ),
              FluxIconButton(
                icon: AppIcon(AppIcons.clearList),
                color: FluxTheme.of(context).colors.danger,
                label: l10n.myBrowser_clearCompleted,
                onPressed: _confirmDelete,
              ),
            ],
          ],
        ),
        floatingToolbar: FluxFloatingToolbar(
          key: _toolbarKey,
          visible: selecting,
          showLabels: true,
          blurred: true,
          moreLabel: l10n.common_more,
          actions: [
            if (ShareUtils.canShareFiles)
              FluxToolbarAction(
                icon: AppIcon(AppIcons.share),
                label: l10n.common_share,
                onPressed: canAct ? _shareSelected : null,
              ),
            FluxToolbarAction(
              icon: AppIcon(AppIcons.trash),
              label: l10n.common_delete,
              onPressed: canAct
                  ? () => _confirmDelete(selected: selection)
                  : null,
            ),
          ],
        ),
        scrollBody: (topInset) => downloads.isEmpty
            ? Padding(
                padding: EdgeInsets.only(top: topInset),
                child: FluxEmptyState(
                  icon: AppEmptyIcon(AppIcons.download),
                  title: context.l10n.myBrowser_downloadEmpty,
                ),
              )
            : Builder(
                builder: (context) => SwipeActionScope(
                  child: ListView.builder(
                    controller: _scrollController,
                    padding: EdgeInsets.fromLTRB(
                      16,
                      16 + topInset,
                      16,
                      16 + MediaQuery.paddingOf(context).bottom,
                    ),
                    itemCount: downloads.length,
                    itemBuilder: (context, index) {
                      final item = downloads[index];
                      return Padding(
                        padding: EdgeInsets.only(
                          bottom: index < downloads.length - 1 ? 12 : 0,
                        ),
                        child: _buildRow(item),
                      );
                    },
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildRow(DownloadItem item) {
    final theme = FluxTheme.of(context);
    final selection = _selection;
    final card = _DownloadCard(
      item: item,
      onAction: () => _handleAction(item),
      actionsBuilder: () => _itemActions(item),
      selected: selection?.contains(item.id),
      onChanged: _sharing
          ? null
          : (value) {
              final ids = _selection;
              if (ids == null) return;
              _updateSelection(
                value ? {...ids, item.id} : ({...ids}..remove(item.id)),
              );
            },
    );
    // 多选期间整行只有勾选动作，避免侧滑删除和长按预览争抢手势。
    if (selection != null) {
      final base =
          theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLow;
      return FluxSurface(
        key: ValueKey(item.id),
        color: selection.contains(item.id)
            ? Color.alphaBlend(
                context.emphasis.selected.withValues(alpha: .10),
                base,
              )
            : base,
        elevation: theme.cardTheme.elevation ?? 1,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(16),
        ),
        clipBehavior: Clip.antiAlias,
        child: card,
      );
    }
    return SwipeActionCell(
      key: ValueKey(item.id),
      enableLongPressMenu: false,
      trailingActions: [
        // Linux 上 share_plus 不支持分享文件,隐藏该动作
        if (item.status == DownloadItemStatus.completed &&
            ShareUtils.canShareFiles)
          SwipeAction(
            icon: AppIcons.share,
            color: context.appColors.blue,
            label: S.current.common_share,
            onPressed: () => _shareFile(item),
          ),
        SwipeAction(
          icon: AppIcons.trash,
          color: context.appColors.red,
          label: S.current.myBrowser_delete,
          onPressed: () => _remove(item.id),
        ),
      ],
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 800),
        decoration: ShapeDecoration(
          color: item.id == _highlightingId
              ? theme.colorScheme.primary.withValues(alpha: 0.12)
              : FluxSwatches.transparent,
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(12),
          ),
        ),
        child: card,
      ),
    );
  }

  Set<String> _completedIds(List<DownloadItem> items) => {
    for (final item in items)
      if (item.status == DownloadItemStatus.completed) item.id,
  };

  void _enterSelection([String? id]) {
    if (!mounted) return;
    final completed = _completedIds(ref.read(downloadProvider));
    if (completed.isEmpty || (id != null && !completed.contains(id))) return;
    if (PlatformUtils.isDesktop && _shortcuts == null) {
      _shortcuts = ShortcutScopeBinding(
        ref: ref,
        scope: ShortcutScope.context,
        enabled: () =>
            mounted &&
            _selection != null &&
            NavigationActivityScope.isActive(context),
      )..register(context, {ShortcutAction.closeOverlay: _exitSelection});
    }
    setState(() => _selection = {?id});
  }

  void _exitSelection() => setState(() => _selection = null);

  void _updateSelection(Set<String> ids) =>
      setState(() => _selection = ids.isEmpty ? null : ids);

  Future<void> _shareSelected() async {
    final ids = _selection;
    if (_sharing || ids == null || ids.isEmpty) return;
    final files = [
      for (final item in ref.read(downloadProvider))
        if (item.status == DownloadItemStatus.completed &&
            ids.contains(item.id))
          XFile(item.savePath, mimeType: item.mimeType),
    ];
    if (files.length != ids.length) return;
    final box = _toolbarKey.currentContext?.findRenderObject() as RenderBox?;
    setState(() => _sharing = true);
    try {
      final outcome = await ShareUtils.shareFiles(
        files,
        sharePositionOrigin: box == null
            ? null
            : box.localToGlobal(Offset.zero) & box.size,
      );
      if (mounted && outcome.shared && identical(_selection, ids)) {
        _exitSelection();
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  void _handleAction(DownloadItem item) {
    switch (item.status) {
      case DownloadItemStatus.completed:
        _openFile(item);
        break;
      case DownloadItemStatus.failed:
      case DownloadItemStatus.cancelled:
        ref.read(downloadProvider.notifier).retry(item);
        break;
      case DownloadItemStatus.downloading:
        ref.read(downloadProvider.notifier).cancel(item.id);
        break;
    }
  }

  /// 用户请求操作时才核实文件。下载目录里的原件保留，保存只交付副本。
  Future<List<FluxContextMenuAction>> _itemActions(DownloadItem item) async {
    final exists = await File(item.savePath).exists();
    if (!mounted) return const [];
    if (!exists) {
      ToastService.showError(S.current.myBrowser_fileNotFound);
      return const [];
    }
    final l10n = context.l10n;
    return [
      FluxContextMenuAction(
        icon: AppIcon(AppIcons.fileOpen),
        label: l10n.exportHistory_openFile,
        onTap: () => _openFile(item),
      ),
      // 桌面系统的保存操作已经会弹出路径选择器。
      if (PlatformUtils.isDesktop || PublicFileChannel.hasPublicDownloads)
        FluxContextMenuAction(
          icon: AppIcon(AppIcons.download),
          label: l10n.export_deliverSave,
          onTap: () => _saveCopy(item, asNew: false),
        ),
      if (!PlatformUtils.isDesktop)
        FluxContextMenuAction(
          icon: AppIcon(AppIcons.upload),
          label: l10n.export_deliverSaveAs,
          onTap: () => _saveCopy(item, asNew: true),
        ),
      if (ShareUtils.canShareFiles)
        FluxContextMenuAction(
          icon: AppIcon(AppIcons.share),
          label: l10n.common_share,
          onTap: () => _shareFile(item),
        ),
      FluxContextMenuAction(
        icon: AppIcon(AppIcons.checklist),
        label: l10n.common_multiSelect,
        onTap: () => _enterSelection(item.id),
      ),
      FluxContextMenuAction(
        icon: AppIcon(AppIcons.trash),
        label: l10n.myBrowser_delete,
        destructive: true,
        onTap: () => _remove(item.id),
      ),
    ];
  }

  /// 把下载好的文件另存一份到用户能找到的位置（原文件留在应用目录）。
  Future<void> _saveCopy(DownloadItem item, {required bool asNew}) async {
    final file = XFile(item.savePath, mimeType: item.mimeType);
    final outcome = asNew
        ? await ShareUtils.saveFileAs(file)
        : await ShareUtils.saveFile(file);
    if (!outcome.shared || !mounted) return;
    final name = outcome.displayName?.isNotEmpty == true
        ? outcome.displayName!
        : p.basename(item.savePath);
    ToastService.showSuccess(S.current.export_savedAs(name));
  }

  /// 用系统默认应用打开文件
  Future<void> _openFile(DownloadItem item) async {
    final file = File(item.savePath);
    if (!file.existsSync()) {
      ToastService.showError(S.current.myBrowser_fileNotFound);
      return;
    }
    final result = await OpenFilex.open(item.savePath, type: item.mimeType);
    if (result.type != ResultType.done && mounted) {
      // 打开失败就说打不开:原先回退成「另存为对话框」,用户想打开却被要求
      // 再存一份,语义不通
      ToastService.showError(S.current.exportHistory_openFailed);
    }
  }

  void _shareFile(DownloadItem item) {
    final file = File(item.savePath);
    if (!file.existsSync()) {
      ToastService.showError(S.current.myBrowser_fileNotFound);
      return;
    }
    ShareUtils.shareFile(XFile(item.savePath));
  }

  void _remove(String id) {
    if (!mounted) return;
    final item = ref
        .read(downloadProvider)
        .where((e) => e.id == id)
        .singleOrNull;
    if (item == null) return;
    if (item.status != DownloadItemStatus.completed) {
      ref.read(downloadProvider.notifier).removeById(id);
      return;
    }
    _confirmDelete(item: item);
  }

  Future<void> _confirmDelete({
    DownloadItem? item,
    Set<String>? selected,
  }) async {
    final completed = _completedIds(ref.read(downloadProvider));
    final ids = item != null
        ? completed.intersection({item.id})
        : selected?.intersection(completed) ?? completed;
    if (ids.isEmpty) return;
    final clearAll = item == null && selected == null;
    final l10n = context.l10n;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        title: Text(
          clearAll
              ? l10n.myBrowser_clearCompleted
              : l10n.myBrowser_deleteDownload,
        ),
        content: Text(
          item != null
              ? l10n.myBrowser_deleteDownloadConfirm(item.fileName)
              : clearAll
              ? l10n.myBrowser_clearCompletedConfirm(ids.length)
              : l10n.myBrowser_deleteSelectedConfirm(ids.length),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(ctx),
            child: Text(S.current.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FluxButtonStyle.fixed(
              backgroundColor: FluxTheme.of(ctx).colorScheme.error,
            ),
            child: Text(l10n.common_delete),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final notifier = ref.read(downloadProvider.notifier);
    if (item == null) {
      notifier.clearCompleted(ids);
    } else {
      notifier.removeById(item.id);
    }
  }
}

/// 下载卡片
class _DownloadCard extends StatelessWidget {
  final DownloadItem item;
  final VoidCallback onAction;
  final Future<List<FluxContextMenuAction>> Function() actionsBuilder;
  final bool? selected;
  final ValueChanged<bool>? onChanged;

  const _DownloadCard({
    required this.item,
    required this.onAction,
    required this.actionsBuilder,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    final (actionIcon, actionLabel) = switch (item.status) {
      DownloadItemStatus.downloading => (
        AppIcons.close,
        l10n.myBrowser_cancelDownload,
      ),
      DownloadItemStatus.completed => (
        AppIcons.openInNew,
        l10n.exportHistory_openFile,
      ),
      DownloadItemStatus.failed => (AppIcons.reload, l10n.common_retry),
      DownloadItemStatus.cancelled => (
        AppIcons.reload,
        l10n.myBrowser_downloadAgain,
      ),
    };
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item.fileName,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w500,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 2,
          children: [
            if (item.fileSize > 0)
              Text(_formatSize(item.fileSize), style: secondary),
            Text(
              TimeUtils.formatRelativeTime(item.createdAt),
              style: secondary,
            ),
            Text(
              item.statusText(context),
              style: secondary?.copyWith(color: _statusColor(context)),
            ),
          ],
        ),
        if (item.status == DownloadItemStatus.downloading) ...[
          const SizedBox(height: 8),
          FluxLinearProgress(
            value: item.progress > 0 ? item.progress : null,
            trackColor: theme.colorScheme.surfaceContainerHighest,
          ),
        ],
      ],
    );
    final details = Row(
      children: [
        _icon(context),
        const SizedBox(width: 16),
        Expanded(child: info),
      ],
    );
    if (selected != null && item.status == DownloadItemStatus.completed) {
      // 图标与文件信息一起参与内容高度计算。复选行自带上下 8 的留白，
      // 尾部热区也与浏览态的打开按钮等宽，切换时长文件名不重新折行。
      return FluxCheckboxRow(
        value: selected!,
        onChanged: onChanged,
        controlPosition: FluxControlPosition.trailing,
        dense: false,
        contentPadding: EdgeInsetsDirectional.fromSTEB(
          16,
          8,
          theme.density.minTarget - FluxDensity.compact.minTarget,
          8,
        ),
        title: details,
      );
    }
    final body = FluxPressable(
      onTap: selected != null
          ? null
          : () => showAppDialog<void>(
              context: context,
              builder: (_) => _DownloadDetails(item: item),
            ),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 8, 16),
        child: details,
      ),
    );
    return Row(
      children: [
        Expanded(
          child: selected != null
              ? body
              : item.status == DownloadItemStatus.completed
              ? AppContextMenuSource(
                  actionsBuilder: actionsBuilder,
                  onPreviewTap: onAction,
                  previewBuilder: (context) => FluxContextMenuCard(
                    leading: _icon(context),
                    title: item.fileName,
                    detail: [
                      if (item.fileSize > 0) _formatSize(item.fileSize),
                      item.statusText(context),
                      TimeUtils.formatRelativeTime(item.createdAt),
                    ].join(' · '),
                  ),
                  child: body,
                )
              : GestureDetector(
                  // 未完成的任务没有长按菜单，松手也不应误开文件信息。
                  excludeFromSemantics: true,
                  onLongPress: () {},
                  child: body,
                ),
        ),
        FluxIconButton(
          icon: AppIcon(actionIcon, size: 20),
          label: actionLabel,
          onPressed: selected != null ? null : onAction,
        ),
        const SizedBox(width: 8),
      ],
    );
  }

  Widget _icon(BuildContext context) => Container(
    padding: const EdgeInsets.all(10),
    decoration: ShapeDecoration(
      color: _statusColor(context).withValues(alpha: 0.1),
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(12),
      ),
    ),
    child: AppIcon(_statusIcon, color: _statusColor(context), size: 24),
  );

  Color _statusColor(BuildContext context) => switch (item.status) {
    DownloadItemStatus.downloading => context.appColors.blue,
    DownloadItemStatus.completed => context.appColors.teal,
    DownloadItemStatus.failed => context.appColors.red,
    DownloadItemStatus.cancelled => FluxTheme.of(
      context,
    ).colorScheme.onSurfaceVariant,
  };

  AppIconSpec get _statusIcon => switch (item.status) {
    DownloadItemStatus.downloading => AppIcons.downloading,
    // 多选时只让右侧勾表示选中，完成状态仍由文件名下的文字说明。
    DownloadItemStatus.completed =>
      selected == null ? AppIcons.downloadDone : AppIcons.file,
    DownloadItemStatus.failed => AppIcons.error,
    DownloadItemStatus.cancelled => AppIcons.cancelCircle,
  };
}

extension on DownloadItem {
  String statusText(BuildContext context) => switch (status) {
    DownloadItemStatus.downloading =>
      progress > 0
          ? '${context.l10n.myBrowser_downloading} ${(progress * 100).floor()}%'
          : context.l10n.myBrowser_downloading,
    DownloadItemStatus.completed => context.l10n.myBrowser_downloadComplete,
    DownloadItemStatus.failed => context.l10n.myBrowser_downloadFailed,
    DownloadItemStatus.cancelled => context.l10n.myBrowser_downloadCancelled,
  };
}

String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

class _DownloadDetails extends ConsumerWidget {
  const _DownloadDetails({required this.item});

  final DownloadItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current =
        ref.watch(
          downloadProvider.select(
            (items) => items.where((e) => e.id == item.id).firstOrNull,
          ),
        ) ??
        item;
    final theme = FluxTheme.of(context);
    final type = current.mimeType?.split(';').first.trim();
    return FluxAlertDialog(
      title: Text(context.l10n.myBrowser_fileDetails),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(current.fileName, style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          Text(
            [
              current.statusText(context),
              if (current.fileSize > 0) _formatSize(current.fileSize),
              if (type != null && type.isNotEmpty) type,
            ].join(' · '),
          ),
          const SizedBox(height: 4),
          Text(
            TimeUtils.formatTooltipTime(current.createdAt),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      actions: [
        FluxButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.common_close),
        ),
      ],
    );
  }
}
