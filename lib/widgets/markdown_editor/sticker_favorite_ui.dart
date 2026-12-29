import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../models/sticker.dart';
import '../../providers/sticker_favorites_provider.dart';
import '../../services/sticker_favorites_service.dart';
import '../../services/toast_service.dart';
import '../common/adaptive_text_edit.dart';
import '../common/app_bottom_sheet.dart';

/// 分类的显示名:默认分类叫「收藏」。
String stickerFavoriteCategoryLabel(StickerFavoriteCategory category) =>
    category.isDefault || category.name.isEmpty
    ? S.current.sticker_favorites
    : category.name;

/// 收藏一张表情:还没有自定义分类时直接收进默认分类,否则让用户选。
Future<void> favoriteSticker(BuildContext context, StickerItem item) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final categories = container.read(stickerFavoritesProvider);
  if (categories.every((c) => c.isDefault)) {
    await container.read(stickerFavoritesProvider.notifier).add(item);
    ToastService.showSuccess(
      S.current.sticker_favoritedTo(S.current.sticker_favorites),
    );
    return;
  }
  if (!context.mounted) return;
  await showFavoriteCategoryPicker(context, item);
}

/// 「收藏到…」:选一个分类(当前所在分类打勾),或新建分类后收进去。
Future<void> showFavoriteCategoryPicker(
  BuildContext context,
  StickerItem item,
) {
  return AppBottomSheet.show(
    context: context,
    title: S.current.sticker_favoriteTo,
    contentPadding: const EdgeInsets.only(bottom: 8),
    builder: (sheetContext) =>
        SingleChildScrollView(child: _CategoryPickerBody(item: item)),
  );
}

class _CategoryPickerBody extends ConsumerWidget {
  const _CategoryPickerBody({required this.item});

  final StickerItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = FluxTheme.of(context);
    final categories = ref.watch(stickerFavoritesProvider);
    final notifier = ref.read(stickerFavoritesProvider.notifier);
    final current = notifier.categoryOf(item.url);
    // 默认分类即使还不存在也要能选
    final options = [
      if (!categories.any((c) => c.isDefault))
        const StickerFavoriteCategory(
          id: StickerFavoriteCategory.defaultId,
          name: '',
        ),
      ...categories,
    ];

    Future<void> saveTo(String categoryId, String label) async {
      Navigator.of(context).pop();
      await notifier.add(item, categoryId: categoryId);
      ToastService.showSuccess(S.current.sticker_favoritedTo(label));
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final category in options)
          FluxListRow(
            leading: AppIcon(
              category.isDefault ? AppIcons.star : AppIcons.folder,
              fill: category.id == current ? 1 : 0,
            ),
            title: Text(stickerFavoriteCategoryLabel(category)),
            subtitle: Text(
              S.current.sticker_emojiCount(category.items.length),
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            trailing: category.id == current
                ? AppIcon(AppIcons.check, color: context.emphasis.selected)
                : null,
            onTap: () =>
                saveTo(category.id, stickerFavoriteCategoryLabel(category)),
          ),
        StickerCategoryNameEdit(
          key: ValueKey(item.url),
          item: item,
          onSaved: (name) {
            Navigator.of(context).pop();
            ToastService.showSuccess(
              S.current.sticker_favoritedTo(name.trim()),
            );
          },
          builder: (edit, editor) =>
              editor ??
              FluxListRow(
                leading: AppIcon(AppIcons.add),
                title: Text(S.current.sticker_newCategory),
                onTap: edit,
              ),
        ),
      ],
    );
  }
}

/// 收藏和管理入口共享同一份分类名称校验与提交逻辑。
class StickerCategoryNameEdit extends ConsumerWidget {
  const StickerCategoryNameEdit({
    super.key,
    this.category,
    this.item,
    this.onSaved,
    required this.builder,
  }) : assert(category == null || item == null);

  final StickerFavoriteCategory? category;
  final StickerItem? item;
  final ValueChanged<String>? onSaved;
  final Widget Function(VoidCallback edit, Widget? editor) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    return AdaptiveTextEdit(
      label: l.sticker_categoryName,
      dialogTitle: category == null
          ? l.sticker_newCategory
          : l.sticker_renameCategory,
      initialValue: category?.name ?? '',
      maxLength: 30,
      validator: (value) =>
          value.trim().isEmpty ? l.settings_requiredField : null,
      onSave: (name) async {
        final notifier = ref.read(stickerFavoritesProvider.notifier);
        if (category case final existing?) {
          await notifier.renameCategory(existing.id, name);
        } else {
          await notifier.createCategory(name, item: item);
        }
        return true;
      },
      onSaved: onSaved,
      padding: const EdgeInsets.all(12),
      builder: builder,
    );
  }
}
