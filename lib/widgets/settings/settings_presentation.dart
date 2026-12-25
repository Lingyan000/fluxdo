import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/platform_utils.dart';
import '../common/app_bottom_sheet.dart';
import 'settings_detail_guard.dart';

/// 由统一入口决定容器。调用方只提供内容和语义，页面无需判断平台。
abstract final class SettingsPresentation {
  static const maxContentWidth = 760.0;
  static const barHeight = 60.0;
  static const closeExtent = barHeight;

  static FluxPresentation of(BuildContext context) => FluxPresentation(
    available: MediaQuery.sizeOf(context),
    preciseInput: PlatformUtils.isDesktop,
  );

  /// 分类和详情共用同一行。每页自行声明操作，整窗的关闭入口由宿主固定在末端。
  static PreferredSizeWidget appBar(
    BuildContext context, {
    required String title,
    List<Widget> actions = const [],
    bool isSubpage = false,
    bool? centerTitle,
    PreferredSizeWidget? bottom,
  }) {
    final category = SettingsDetailScope.maybeOf(context)?.dialogCategory;
    if (category == null) {
      return AppBar(
        title: Text(title),
        centerTitle: centerTitle,
        bottom: bottom,
        actions: actions,
      );
    }
    final first = ModalRoute.isFirstOf(context) == true;
    final nested = isSubpage || !first;
    final colors = FluxThemeBridge.of(context).colors;
    return FluxAppBar(
      height: barHeight,
      dividerOnScroll: true,
      padding: EdgeInsetsDirectional.only(
        start: nested ? 4 : 18,
        end: closeExtent,
      ),
      leading: nested
          ? BackButton(onPressed: first ? category.open : null)
          : null,
      title: LayoutBuilder(
        builder: (context, constraints) {
          final name = Text(
            nested ? title : category.name,
            style: const TextStyle(fontWeight: FontWeight.w600),
            overflow: TextOverflow.ellipsis,
          );
          // 操作较多或字体放大时优先显示当前页。
          if (constraints.maxWidth <
              11 * MediaQuery.textScalerOf(context).scale(16)) {
            return name;
          }
          return Row(
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * .45,
                ),
                child: Text(
                  nested ? category.name : context.l10n.settings_pathRoot,
                  style: TextStyle(
                    color: colors.secondary,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  '/',
                  style: TextStyle(
                    color: colors.outline,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ),
              Expanded(child: name),
            ],
          );
        },
      ),
      actions: actions,
      bottom: bottom,
    );
  }

  /// 页内搜索只替换本页标题和操作，左侧全局搜索与下方标签栏保持可用。
  static PreferredSizeWidget searchBar(
    BuildContext context, {
    required TextEditingController controller,
    required String hint,
    required VoidCallback onChanged,
    required VoidCallback onBack,
    PreferredSizeWidget? bottom,
  }) {
    final inDialog =
        SettingsDetailScope.maybeOf(context)?.dialogCategory != null;
    final clear = controller.text.isEmpty
        ? null
        : IconButton(
            tooltip: context.l10n.common_clear,
            icon: AppIcon(AppIcons.close, size: inDialog ? 17 : null),
            onPressed: () {
              controller.clear();
              onChanged();
            },
          );
    final field = TextField(
      controller: controller,
      autofocus: true,
      decoration: InputDecoration(
        hintText: hint,
        isDense: inDialog ? true : null,
        suffixIcon: inDialog ? clear : null,
      ).withoutBorder(),
      textInputAction: TextInputAction.search,
      onChanged: (_) => onChanged(),
    );
    if (!inDialog) {
      return AppBar(
        leading: IconButton(icon: AppIcon(AppIcons.back), onPressed: onBack),
        title: field,
        actions: [?clear],
        bottom: bottom,
      );
    }
    return FluxAppBar(
      height: barHeight,
      dividerOnScroll: true,
      padding: const EdgeInsetsDirectional.only(start: 4, end: closeExtent + 4),
      leading: BackButton(onPressed: onBack),
      title: InputFieldShell(height: 38, child: field),
      titleIsHeader: false,
      bottom: bottom,
    );
  }

  static Widget restoreAction(
    BuildContext context, {
    required String label,
    required VoidCallback? onPressed,
    bool standaloneIcon = false,
  }) {
    if (SettingsDetailScope.maybeOf(context)?.dialogCategory == null) {
      return standaloneIcon
          ? IconButton(
              icon: AppIcon(AppIcons.history),
              tooltip: label,
              onPressed: onPressed,
            )
          : TextButton(onPressed: onPressed, child: Text(label));
    }
    return FluxButton(
      variant: FluxButtonVariant.plain,
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(AppIcons.history, size: 17),
          const SizedBox(width: 6),
          Text(label),
        ],
      ),
    );
  }

  /// 搜索、预览等需要独立操作空间的任务。内容自己管理滚动。
  static Future<T?> showPanel<T>({
    required BuildContext context,
    required String title,
    required WidgetBuilder builder,
  }) {
    if (!of(context).useDialog) {
      return AppBottomSheet.show<T>(
        context: context,
        title: title,
        builder: builder,
      );
    }
    return showAppDialog<T>(
      context: context,
      builder: (dialog) => Dialog(
        shape: RoundedSuperellipseBorder(
          borderRadius: dialog.shapes.borderRadius(24),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480, maxHeight: 560),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsPanelHeader(title: title),
                const SizedBox(height: 8),
                Flexible(child: Builder(builder: builder)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static Future<T?> choose<T extends Object>({
    required BuildContext context,
    required String title,
    required T value,
    required Map<T, String> options,
  }) {
    final anchored = of(context).useAnchoredPanel;
    Widget choices(BuildContext menu) => FluxThemeBridge.ensure(
      menu,
      CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
              FocusScope.of(menu).previousFocus(),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
              FocusScope.of(menu).nextFocus(),
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final entry in options.entries)
              Semantics(
                selected: value == entry.key,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: entry.key == value && anchored
                        ? menu.emphasis.selected.withValues(alpha: .09)
                        : Colors.transparent,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: menu.shapes.borderRadius(12),
                    ),
                  ),
                  child: FluxListRow(
                    autofocus: anchored && entry.key == value,
                    title: Text(
                      entry.value,
                      style: entry.key == value
                          ? TextStyle(color: menu.emphasis.selected)
                          : null,
                    ),
                    trailing: entry.key == value
                        ? AppIcon(
                            AppIcons.check,
                            color: menu.emphasis.selected,
                            size: 18,
                          )
                        : null,
                    onTap: () => Navigator.of(menu).pop(entry.key),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (anchored) {
      return showAnchoredPanel<T>(
        context: context,
        semanticLabel: title,
        width: 264,
        builder: (menu) =>
            Padding(padding: const EdgeInsets.all(6), child: choices(menu)),
      );
    }
    return showPanel<T>(
      context: context,
      title: title,
      builder: (menu) => SingleChildScrollView(child: choices(menu)),
    );
  }
}

/// 有明确取消和确认操作的弹窗由操作区负责退出，不额外添加关闭入口。
class SettingsPanelHeader extends StatelessWidget {
  const SettingsPanelHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        const SettingsPanelCloseButton(),
      ],
    );
  }
}

/// 挂到弹层自身的导航上下文，避免误退详情页。
class SettingsPanelCloseButton extends StatelessWidget {
  const SettingsPanelCloseButton({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
      onPressed: () => Navigator.of(context).maybePop(),
      icon: Material(
        color: colors.surfaceContainerHighest,
        shape: context.shapes.circle(),
        child: SizedBox.square(
          dimension: 28,
          child: Center(
            child: AppIcon(
              AppIcons.close,
              size: 18,
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
      padding: const EdgeInsets.all(4),
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    );
  }
}
