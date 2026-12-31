import 'package:common_ui/common_ui.dart';

import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ai_model_manager/ai_model_manager.dart'
    show SwipeActionCell, SwipeAction, SwipeActionScope;
import 'package:flux_ui/flux_ui.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:cross_file/cross_file.dart';

import '../models/download_item.dart';
import '../utils/share_utils.dart';
import '../providers/download_provider.dart';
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
  String? _highlightingId;

  @override
  void initState() {
    super.initState();
    if (widget.highlightItemId != null) {
      _highlightingId = widget.highlightItemId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToItem(widget.highlightItemId!);
        // 2 秒后淡出高亮
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted) setState(() => _highlightingId = null);
        });
      });
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToItem(String id) {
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
    final theme = FluxTheme.of(context);

    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(context.l10n.myBrowser_downloads),
        actions: [
          if (downloads.any((e) => e.status == DownloadItemStatus.completed))
            FluxIconButton(
              icon: AppIcon(AppIcons.clearList),
              label: context.l10n.myBrowser_clearCompleted,
              onPressed: _confirmDelete,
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
          : SwipeActionScope(
              child: ListView.builder(
                controller: _scrollController,
                padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
                itemCount: downloads.length,
                itemBuilder: (context, index) {
                  final item = downloads[index];
                  final isHighlighted = item.id == _highlightingId;

                  return Padding(
                    padding: EdgeInsets.only(
                      bottom: index < downloads.length - 1 ? 12 : 0,
                    ),
                    child: SwipeActionCell(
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
                          color: isHighlighted
                              ? theme.colorScheme.primary.withValues(
                                  alpha: 0.12,
                                )
                              : FluxSwatches.transparent,
                          shape: RoundedSuperellipseBorder(
                            borderRadius: context.shapes.borderRadius(12),
                          ),
                        ),
                        child: _DownloadCard(
                          item: item,
                          onAction: () => _handleAction(item),
                          actionsBuilder: () => _itemActions(item),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
    );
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
    _confirmDelete(item);
  }

  Future<void> _confirmDelete([DownloadItem? item]) async {
    final ids = item == null
        ? ref
              .read(downloadProvider)
              .where((e) => e.status == DownloadItemStatus.completed)
              .map((e) => e.id)
              .toSet()
        : {item.id};
    if (ids.isEmpty) return;
    final l10n = context.l10n;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        title: Text(
          item == null
              ? l10n.myBrowser_clearCompleted
              : l10n.myBrowser_deleteDownload,
        ),
        content: Text(
          item == null
              ? l10n.myBrowser_clearCompletedConfirm(ids.length)
              : l10n.myBrowser_deleteDownloadConfirm(item.fileName),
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

  const _DownloadCard({
    required this.item,
    required this.onAction,
    required this.actionsBuilder,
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
    final body = FluxPressable(
      onTap: () => showAppDialog<void>(
        context: context,
        builder: (_) => _DownloadDetails(item: item),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 8, 16),
        child: Row(
          children: [
            _icon(context),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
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
                        style: secondary?.copyWith(
                          color: _statusColor(context),
                        ),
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
              ),
            ),
          ],
        ),
      ),
    );
    return Row(
      children: [
        Expanded(
          child: item.status == DownloadItemStatus.completed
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
          onPressed: onAction,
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
    DownloadItemStatus.completed => AppIcons.downloadDone,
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
