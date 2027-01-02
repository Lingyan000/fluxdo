import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../l10n/s.dart';
import '../../models/sticker.dart';
import '../../providers/sticker_favorites_provider.dart';
import '../../services/discourse/discourse_service.dart';
import '../../services/sticker_favorites_service.dart';
import '../../services/toast_service.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/url_helper.dart';
import '../common/app_bottom_sheet.dart';
import 'sticker_favorite_ui.dart';
import 'sticker_preview.dart';

/// 轻点收藏表情切换选择，长按拖动排序。退出多选后可以上传原图。
class StickerFavoriteCategorySheet extends ConsumerStatefulWidget {
  const StickerFavoriteCategorySheet({super.key, required this.categoryId});

  final String categoryId;

  static Future<void> show(BuildContext context, String categoryId) {
    return showAppBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      respectPopScopeOnDrag: true,
      builder: (_) => StickerFavoriteCategorySheet(categoryId: categoryId),
    );
  }

  @override
  ConsumerState<StickerFavoriteCategorySheet> createState() =>
      _StickerFavoriteCategorySheetState();
}

class _StickerFavoriteCategorySheetState
    extends ConsumerState<StickerFavoriteCategorySheet> {
  final _selected = <String>{};
  final _picker = ImagePicker();
  bool _busy = false;
  int _uploadDone = 0;
  int _uploadTotal = 0;

  bool get _uploading => _uploadTotal > 0;

  StickerFavoritesNotifier get _notifier =>
      ref.read(stickerFavoritesProvider.notifier);

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggle(StickerItem item) {
    setState(() {
      if (!_selected.remove(item.url)) _selected.add(item.url);
    });
  }

  Future<void> _moveSelected(List<StickerFavoriteCategory> targets) async {
    final target = await AppBottomSheet.show<String>(
      context: context,
      title: S.current.sticker_moveTo,
      contentPadding: const EdgeInsets.only(bottom: 8),
      scrollBuilder: (sheetContext, top) => ListView.builder(
        shrinkWrap: true,
        padding: EdgeInsets.only(top: top),
        itemCount: targets.length,
        itemBuilder: (_, index) {
          final c = targets[index];
          return FluxListRow(
            leading: AppIcon(
              c.isDefault ? AppIcons.star : AppIcons.folder,
              fill: c.isDefault ? 1 : 0,
            ),
            title: Text(stickerFavoriteCategoryLabel(c)),
            onTap: () => Navigator.of(sheetContext).pop(c.id),
          );
        },
      ),
    );
    if (target == null || !mounted) return;
    final items = _selectedItems();
    if (items.isEmpty) return;
    final notifier = _notifier;
    if (target == StickerFavoriteCategory.defaultId &&
        !ref.read(stickerFavoritesProvider).any((c) => c.isDefault)) {
      // 先用第一张创建默认分类，剩余表情保留原顺序一次移动。
      await notifier.add(items.removeAt(0));
    }
    if (items.isNotEmpty) {
      await notifier.move(items.map((item) => item.url).toSet(), target);
    }
  }

  Future<void> _deleteSelected() async {
    final confirmed = await showAppConfirmation(
      context: context,
      title: S.current.sticker_deleteSelectedConfirm(_selected.length),
      confirmText: S.current.common_delete,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    final urls = _selectedItems().map((item) => item.url).toSet();
    if (urls.isNotEmpty) await _notifier.remove(urls);
  }

  // 确认弹窗打开期间分类也可能发生变化，只处理还留在本分类的选中项。
  List<StickerItem> _selectedItems() => [
    for (final c in ref.read(stickerFavoritesProvider))
      if (c.id == widget.categoryId)
        for (final item in c.items)
          if (_selected.contains(item.url)) item,
  ];

  Future<void> _addImages() async {
    final images = await _picker.pickMultiImage();
    if (images.isEmpty || !mounted) return;
    setState(() {
      _uploadDone = 0;
      _uploadTotal = images.length;
    });
    var failed = 0;
    for (final image in images) {
      try {
        final result = await DiscourseService().uploadImage(image.path);
        final url = result.url;
        if (url == null) throw StateError('upload without url');
        final name = image.name.contains('.')
            ? image.name.substring(0, image.name.lastIndexOf('.'))
            : image.name;
        await _notifier.add(
          StickerItem(
            id: 'upload:${result.shortUrl}',
            name: name,
            url: UrlHelper.resolveUrlWithCdn(url),
            width: result.width ?? 0,
            height: result.height ?? 0,
            groupId: '',
          ),
          categoryId: widget.categoryId,
        );
      } catch (e) {
        debugPrint('[StickerFavorites] 上传失败 ${image.name}: $e');
        failed++;
      }
      if (mounted) setState(() => _uploadDone++);
    }
    if (failed > 0) {
      ToastService.showError(S.current.sticker_uploadFailed(failed));
    }
    if (mounted) {
      setState(() {
        _uploadDone = 0;
        _uploadTotal = 0;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final categories = ref.watch(stickerFavoritesProvider);
    final category = categories
        .where((c) => c.id == widget.categoryId)
        .firstOrNull;
    final items = category?.items ?? const <StickerItem>[];
    if (_selected.isNotEmpty) {
      _selected.retainAll(items.map((item) => item.url));
    }
    final selecting = _selected.isNotEmpty;
    final all = _selected.length == items.length;
    final l = context.l10n;
    return PopScope<void>(
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selecting && !_busy) setState(_selected.clear);
      },
      child: FluxResizableSheet.scrollable(
        initialSize: .75,
        title: Text(
          selecting
              ? l.sticker_selectedCount(_selected.length)
              : category == null
              ? ''
              : stickerFavoriteCategoryLabel(category),
          style: FluxTheme.of(context).textTheme.titleMedium,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (selecting)
            FluxIconButton(
              label: all ? l.webview_deselectAll : l.webview_selectAll,
              icon: AppIcon(all ? AppIcons.deselect : AppIcons.selectAll),
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      if (all) {
                        _selected.clear();
                      } else {
                        _selected.addAll(items.map((item) => item.url));
                      }
                    }),
            ),
        ],
        // 弹层已经避开键盘和系统安全区，内部只计算工具栏的实际遮挡。
        scrollBody: (context, scrollController, topInset) =>
            MediaQuery.removeViewInsets(
              context: context,
              removeBottom: true,
              child: FluxScaffold(
                backgroundColor: FluxSwatches.transparent,
                floatingToolbar: _buildFooter(categories),
                body: Builder(
                  builder: (context) =>
                      _buildGrid(context, items, scrollController, topInset),
                ),
              ),
            ),
      ),
    );
  }

  Widget _buildGrid(
    BuildContext context,
    List<StickerItem> items,
    ScrollController scrollController,
    double topInset,
  ) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    if (items.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: FluxSheetPlaceholder(
          controller: scrollController,
          topInset: topInset,
          child: AppEmptyState.compact(
            icon: AppIcons.star,
            title: context.l10n.sticker_favoriteEmpty,
            animate: false,
          ),
        ),
      );
    }
    return GridView.builder(
      controller: scrollController,
      padding: EdgeInsets.fromLTRB(12, topInset + 4, 12, bottom + 12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 88,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) => _buildCell(items[index], index),
    );
  }

  Widget _buildCell(StickerItem item, int index) {
    final theme = FluxTheme.of(context);
    final selected = _selected.contains(item.url);
    final radius = context.shapes.borderRadius(12);
    final onTap = _busy ? null : () => _toggle(item);
    final cell = DecoratedBox(
      decoration: ShapeDecoration(
        color: selected
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.surfaceContainer,
        shape: RoundedSuperellipseBorder(borderRadius: radius),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.all(6),
            child: StickerThumbnail(sticker: item),
          ),
          if (_selected.isNotEmpty)
            PositionedDirectional(
              top: 4,
              end: 4,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: theme.colors.surface,
                  shape: theme.shapes.circle(),
                ),
                child: FluxCheckboxIndicator(
                  value: selected,
                  size: 20,
                  side: BorderSide(color: theme.colors.outline),
                ),
              ),
            ),
        ],
      ),
    );

    return DragTarget<int>(
      onWillAcceptWithDetails: (details) => !_busy && details.data != index,
      onAcceptWithDetails: (details) {
        _notifier.reorderItems(widget.categoryId, details.data, index);
        HapticFeedback.selectionClick();
      },
      builder: (context, candidates, _) => LongPressDraggable<int>(
        data: index,
        maxSimultaneousDrags: _busy ? 0 : 1,
        hapticFeedbackOnStart: true,
        feedback: SizedBox.square(
          dimension: 80,
          child: FluxSurface(
            kind: FluxSurfaceKind.clear,
            child: Transform.scale(scale: 1.1, child: cell),
          ),
        ),
        childWhenDragging: Opacity(opacity: 0.3, child: cell),
        child: Semantics(
          checked: selected,
          enabled: !_busy,
          label: item.name,
          onTap: onTap,
          child: FluxPressable(
            borderRadius: radius,
            onTap: onTap,
            excludeFromSemantics: true,
            child: candidates.isEmpty
                ? cell
                : DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: ShapeDecoration(
                      shape: RoundedSuperellipseBorder(
                        borderRadius: radius,
                        side: BorderSide(color: theme.colorScheme.primary),
                      ),
                    ),
                    child: cell,
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildFooter(List<StickerFavoriteCategory> categories) {
    final l = context.l10n;
    final selecting = _selected.isNotEmpty;
    final targets = [
      if (widget.categoryId != StickerFavoriteCategory.defaultId &&
          !categories.any((c) => c.isDefault))
        const StickerFavoriteCategory(
          id: StickerFavoriteCategory.defaultId,
          name: '',
        ),
      for (final c in categories)
        if (c.id != widget.categoryId) c,
    ];
    return Stack(
      alignment: Alignment.center,
      children: [
        Visibility(
          visible: !selecting,
          // 工具栏入场首帧还没有尺寸。保留原按钮的实测高度以免末行跳动。
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: SizedBox(
            width: double.infinity,
            child: FluxButton(
              onPressed: _busy || selecting ? null : () => _run(_addImages),
              icon: _uploading
                  ? const FluxSpinner(size: 18)
                  : AppIcon(AppIcons.addPhoto, size: 18),
              child: Text(
                _uploading
                    ? l.sticker_uploading(_uploadDone, _uploadTotal)
                    : l.sticker_addImages,
              ),
            ),
          ),
        ),
        FluxFloatingToolbar(
          visible: selecting,
          blurred: true,
          showLabels: true,
          moreLabel: l.common_more,
          actions: [
            FluxToolbarAction(
              label: l.sticker_moveAction,
              icon: AppIcon(AppIcons.moveFile),
              onPressed: _busy || targets.isEmpty
                  ? null
                  : () => _run(() => _moveSelected(targets)),
            ),
            FluxToolbarAction(
              label: l.common_delete,
              icon: AppIcon(AppIcons.trash),
              onPressed: _busy ? null : () => _run(_deleteSelected),
            ),
          ],
        ),
      ],
    );
  }
}
