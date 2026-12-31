import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/platform_utils.dart';
import '../common/app_bottom_sheet.dart';
import '../search/inline_search_bar.dart';
import 'settings_detail_guard.dart';

part 'settings_scaffold.dart';

/// 由统一入口决定容器。调用方只提供内容和语义，页面无需判断平台。
abstract final class SettingsPresentation {
  static const maxContentWidth = 760.0;
  static const barHeight = 60.0;
  static const closeExtent = barHeight;

  /// 只定位所在列表。内层滚动会联动折叠标题，重复定位外层会取消这次滚动。
  static void revealItem(BuildContext? item) {
    final target = item?.findRenderObject();
    if (item == null || target == null) return;
    Scrollable.of(item, axis: Axis.vertical).position.ensureVisible(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      alignment: .3,
    );
  }

  /// 独立桌面窗口限制正文行长，接入指针不改变平板的内容宽度。
  static double? defaultContentWidthOf(BuildContext context) {
    final desktop =
        FluxAdaptiveScope.maybeOf(context)?.platform.isDesktopPlatform ??
        PlatformUtils.isDesktop;
    return desktop ? maxContentWidth : null;
  }

  /// 设置卡片的外边距。内侧再留一份行边距，让标题和列表对齐。
  static double pageInsetOf(BuildContext context) =>
      defaultContentWidthOf(context) == null ? 12 : 16;

  static double groupGapOf(BuildContext context) =>
      defaultContentWidthOf(context) == null ? 12 : 18;

  // 独立挂载的设置页可能没有窗口级输入作用域。
  static FluxInput get _fallbackInput =>
      PlatformUtils.isDesktop ? FluxInput.desktop : FluxInput.touchOnly;

  static FluxPresentation of(BuildContext context) =>
      FluxAdaptive.presentationOf(context, fallbackInput: _fallbackInput);

  /// 窗口主题已经解析过密度。保持子树层级稳定，切换输入时保留焦点和滚动位置。
  static Widget withDensity(BuildContext context, Widget child) {
    if (FluxAdaptiveScope.maybeOf(context) == null && PlatformUtils.isDesktop) {
      return FluxTheme(
        data: FluxTheme.of(context).copyWith(density: FluxDensity.compact),
        child: child,
      );
    }
    return child;
  }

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
      return FluxPageBar(
        title: Text(title),
        centerTitle: centerTitle,
        bottom: bottom,
        actions: actions,
      );
    }
    final first = ModalRoute.isFirstOf(context) == true;
    final nested = isSubpage || !first;
    final colors = FluxTheme.of(context).colors;
    return FluxAppBar(
      height: barHeight,
      dividerOnScroll: true,
      padding: EdgeInsetsDirectional.only(
        start: nested ? 4 : 18,
        end: closeExtent,
      ),
      leading: nested
          ? AppBackButton(onPressed: first ? category.open : null)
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
    if (!inDialog && FluxAdaptive.isPortraitPhone(context)) {
      // 日志和连接列表前有固定的筛选区，正文不会滚进搜索栏。
      return InlineSearchBar.pageBar(
        context,
        controller: controller,
        hintText: hint,
        onChanged: (_) => onChanged(),
        onClose: onBack,
        bottom: bottom,
      );
    }
    final clear = controller.text.isEmpty
        ? null
        : FluxIconButton(
            label: context.l10n.common_clear,
            icon: AppIcon(AppIcons.close, size: inDialog ? 17 : null),
            onPressed: () {
              controller.clear();
              onChanged();
            },
          );
    final field = SettingsDetailGuard.search(
      onCancelSearch: onBack,
      child: FluxTextField(
        controller: controller,
        autofocus: true,
        decoration: FluxInputDecoration(
          hintText: hint,
          isDense: inDialog ? true : null,
          suffixIcon: inDialog ? clear : null,
        ).withoutBorder(),
        textInputAction: TextInputAction.search,
        onChanged: (_) => onChanged(),
      ),
    );
    if (!inDialog) {
      return FluxPageBar(
        leading: FluxIconButton(
          icon: AppIcon(AppIcons.back),
          onPressed: onBack,
        ),
        title: field,
        actions: [?clear],
        bottom: bottom,
      );
    }
    return FluxAppBar(
      height: barHeight,
      dividerOnScroll: true,
      padding: const EdgeInsetsDirectional.only(start: 4, end: closeExtent + 4),
      leading: AppBackButton(onPressed: onBack),
      title: FluxInputShell(height: 38, child: field),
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
          ? FluxIconButton(
              icon: AppIcon(AppIcons.history),
              label: label,
              onPressed: onPressed,
            )
          : FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: onPressed,
              child: Text(label),
            );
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

  /// 滚动列表用 [scrollBuilder] 在视口内预留标题高度，固定工具区用 [builder]。
  static Future<T?> showPanel<T>({
    required BuildContext context,
    required String title,
    WidgetBuilder? builder,
    Widget Function(BuildContext context, double topInset)? scrollBuilder,
  }) {
    assert((builder == null) != (scrollBuilder == null));
    if (!of(context).useDialog) {
      return AppBottomSheet.show<T>(
        context: context,
        title: title,
        scrollBuilder: scrollBuilder,
        builder: builder,
      );
    }
    return showAppDialog<T>(
      context: context,
      builder: (dialog) => FluxDialog(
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
                Flexible(
                  child: Builder(
                    builder: builder ?? (ctx) => scrollBuilder!(ctx, 0),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 有明确取消和确认操作的弹窗由操作区负责退出，不额外添加关闭入口。
class SettingsPanelHeader extends StatelessWidget {
  const SettingsPanelHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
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
    final colors = FluxTheme.of(context).colorScheme;
    return FluxIconButton(
      label: ControlLocalizations.of(context).closeButtonTooltip,
      onPressed: () => Navigator.of(context).maybePop(),
      icon: FluxSurface(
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
