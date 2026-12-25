import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/settings/settings_double_slider.dart';
import '../widgets/settings/settings_list_style.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_tiles.dart';
import 'settings_model.dart';

/// 根据 SettingsModel 类型分派到对应的 Widget
class SettingsRenderer extends ConsumerWidget {
  final SettingsModel model;

  /// 分组已处理可见性时，退场动画继续渲染原内容。
  final bool visibilityChecked;

  const SettingsRenderer({
    super.key,
    required this.model,
    this.visibilityChecked = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);

    return switch (model) {
      SwitchModel m => _buildSwitch(ref, m),
      DoubleSliderModel m => SettingsDoubleSlider(model: m),
      IntSliderModel m => _buildIntSlider(context, ref, theme, m),
      ChoiceModel m => _buildChoice(context, ref, m),
      ActionModel m => _buildAction(context, ref, m),
      CustomModel m => m.builder(context, ref),
      PlatformConditionalModel m =>
        m.shouldShow
            ? SettingsRenderer(model: m.inner)
            : const SizedBox.shrink(),
    };
  }

  Widget _buildSwitch(WidgetRef ref, SwitchModel m) {
    // 依赖的前置开关关闭时整行隐藏(展示无意义;前置开启当场出现)
    if (!visibilityChecked && !(m.enabledWhen?.call(ref) ?? true)) {
      return const SizedBox.shrink();
    }
    final value = m.getValue(ref);
    final subtitle = m.subtitleBuilder?.call(ref) ?? m.subtitle;
    return SettingsSwitchTile(
      settingId: m.id,
      title: m.title,
      description: subtitle,
      compactDescription: m.alwaysShowSubtitle ? subtitle : m.compactSubtitle,
      value: value,
      onChanged: (v) {
        HapticFeedback.selectionClick();
        m.onChanged(ref, v);
      },
    );
  }

  Widget _buildIntSlider(
    BuildContext context,
    WidgetRef ref,
    ThemeData theme,
    IntSliderModel m,
  ) {
    final value = m.getValue(ref);
    final suffix = m.valueSuffix ?? '';
    return SettingsHelp(
      settingId: m.id,
      title: m.title,
      description: m.subtitle,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(m.title, style: theme.textTheme.bodyLarge),
                ),
                Text(
                  '$value$suffix',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: context.emphasis.selected,
                  ),
                ),
              ],
            ),
            if (m.subtitle != null && SettingsListScope.detailed(context))
              SettingsNote(m.subtitle!),
            Slider(
              value: value.toDouble(),
              min: m.min.toDouble(),
              max: m.max.toDouble(),
              divisions: m.max - m.min,
              label: '$value$suffix',
              onChanged: (v) => m.onChanged(ref, v.round()),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChoice<T extends Object>(
    BuildContext context,
    WidgetRef ref,
    ChoiceModel<T> model,
  ) {
    final current = model.getValue(ref);
    return SettingsActionTile(
      settingId: model.id,
      title: model.title,
      description: model.subtitle,
      value: model.compactLabels[current] ?? model.options[current],
      trailing: SettingsPresentation.of(context).useAnchoredPanel
          ? AppIcon(AppIcons.chevronDown, size: 18)
          : null,
      onTap: () async {
        final selected = await SettingsPresentation.choose<T>(
          context: context,
          title: model.title,
          options: model.options,
          value: current,
        );
        if (context.mounted && selected != null && selected != current) {
          model.onChanged(ref, selected);
        }
      },
    );
  }

  Widget _buildAction(BuildContext context, WidgetRef ref, ActionModel m) {
    return SettingsActionTile(
      settingId: m.id,
      title: m.title,
      value: m.getDynamicSubtitle?.call(ref),
      description: m.subtitle,
      wrapDescription:
          m.wrapSubtitle || SettingsListScope.maybeOf(context) != null,
      onTap: () => m.onTap(context, ref),
    );
  }
}
