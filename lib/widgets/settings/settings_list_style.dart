import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../providers/settings_list_style_provider.dart';
import '../../utils/platform_utils.dart';

/// 只影响可切换样式的设置列表。弹窗和独立表单中的说明默认完整显示。
class SettingsListScope extends InheritedWidget {
  const SettingsListScope({
    super.key,
    required this.showDescriptions,
    required super.child,
  });

  final bool showDescriptions;

  static SettingsListScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsListScope>();

  static bool detailed(BuildContext context) =>
      maybeOf(context)?.showDescriptions ?? true;

  @override
  bool updateShouldNotify(SettingsListScope oldWidget) =>
      showDescriptions != oldWidget.showDescriptions;
}

/// 手写的设置列表与数据驱动页面共用同一个偏好。
class SettingsListBody extends ConsumerWidget {
  const SettingsListBody({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsListScope(
    showDescriptions: ref.watch(settingsDescriptionsProvider),
    child: child,
  );
}

class SettingsListStyleButton extends ConsumerWidget {
  const SettingsListStyleButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detailed = ref.watch(settingsDescriptionsProvider);
    return SwipeDismissiblePopupMenuButton<bool>(
      tooltip: context.l10n.settings_listStyle,
      icon: AppIcon(detailed ? AppIcons.detailedList : AppIcons.listView),
      position: PopupMenuPosition.under,
      openOnPress: false,
      constraints: const BoxConstraints.tightFor(width: 244),
      menuPadding: EdgeInsets.zero,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(20),
      ),
      itemBuilder: (_) => [_StylePicker(detailed)],
      onSelected: ref.read(settingsDescriptionsProvider.notifier).setVisible,
    );
  }
}

/// 两个选项横排，共用一条提示。高度随文字缩放，height 仅供弹出动画定位。
class _StylePicker extends PopupMenuEntry<bool> {
  const _StylePicker(this.detailed);
  final bool detailed;

  @override
  double get height => 142;
  @override
  bool represents(bool? value) => false;
  @override
  State<_StylePicker> createState() => _StylePickerState();
}

class _StylePickerState extends State<_StylePicker> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final muted = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                for (final detailed in [false, true])
                  Expanded(
                    child: _StyleChoice(
                      detailed: detailed,
                      selected: detailed == widget.detailed,
                      label: detailed
                          ? l10n.settings_listDetailed
                          : l10n.settings_listCompact,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AppIcon(
                PlatformUtils.isDesktop ? AppIcons.mouse : AppIcons.fingerTap,
                size: 16,
                color: muted,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  PlatformUtils.isDesktop
                      ? l10n.settings_listHelpHintDesktop
                      : l10n.settings_listHelpHint,
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StyleChoice extends StatelessWidget {
  const _StyleChoice({
    required this.detailed,
    required this.selected,
    required this.label,
  });

  final bool detailed;
  final bool selected;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ink = selected ? context.emphasis.selected : colors.onSurfaceVariant;
    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(14),
      side: selected ? BorderSide(color: ink, width: 1.5) : BorderSide.none,
    );
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: ink.withValues(alpha: selected ? .1 : .06),
        shape: shape,
        child: InkWell(
          customBorder: shape,
          onTap: () => Navigator.of(context).pop(detailed),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 7,
              children: [
                ExcludeSemantics(
                  child: SizedBox(
                    height: 42,
                    child: Column(
                      spacing: 4,
                      children: [
                        for (var i = 0; i < (detailed ? 2 : 3); i++)
                          Expanded(child: _previewRow(context, ink, i)),
                      ],
                    ),
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (selected) ...[
                      AppIcon(AppIcons.check, size: 15, color: ink),
                      const SizedBox(width: 3),
                    ],
                    Flexible(
                      child: Text(
                        label,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.labelLarge
                            ?.copyWith(color: ink),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _previewRow(BuildContext context, Color ink, int index) {
    final surface = Theme.of(context).colorScheme.surface;
    final active = index.isEven;
    Widget bar(double fraction, double opacity) => FractionallySizedBox(
      widthFactor: fraction,
      child: Container(
        height: 2.5,
        decoration: BoxDecoration(
          color: ink.withValues(alpha: opacity),
          borderRadius: context.shapes.borderRadius(2),
        ),
      ),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: context.shapes.borderRadius(5),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                bar(active ? .5 : .68, .7),
                if (detailed) bar(.9, .28),
              ],
            ),
          ),
          Container(
            width: 12,
            height: 7,
            padding: const EdgeInsets.all(1),
            alignment: active ? Alignment.centerRight : Alignment.centerLeft,
            decoration: BoxDecoration(
              color: ink.withValues(alpha: active ? .85 : .3),
              borderRadius: context.shapes.borderRadius(5),
            ),
            child: Container(
              width: 5,
              height: 5,
              decoration: BoxDecoration(color: surface, shape: BoxShape.circle),
            ),
          ),
        ],
      ),
    );
  }
}
