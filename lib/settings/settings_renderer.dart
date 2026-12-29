import 'package:flutter/widgets.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../widgets/settings/settings_double_slider.dart';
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
    if (!visibilityChecked && !(model.enabledWhen?.call(ref) ?? true)) {
      return const SizedBox.shrink();
    }
    return switch (model) {
      SwitchModel m => _buildSwitch(ref, m),
      DoubleSliderModel m => SettingsDoubleSlider(model: m),
      IntSliderModel m => _buildIntSlider(ref, m),
      ChoiceModel m => _buildChoice(ref, m),
      ActionModel m => _buildAction(context, ref, m),
      CustomModel m => m.builder(context, ref),
      PlatformConditionalModel m =>
        m.shouldShow
            ? SettingsRenderer(model: m.inner)
            : const SizedBox.shrink(),
    };
  }

  Widget _buildSwitch(WidgetRef ref, SwitchModel m) {
    final value = m.getValue(ref);
    final subtitle = m.subtitleBuilder?.call(ref) ?? m.subtitle;
    return SettingsSwitchTile(
      settingId: m.id,
      title: m.title,
      description: subtitle,
      compactDescription: m.compactSubtitle,
      descriptionMode: m.descriptionMode,
      value: value,
      onChanged: (v) {
        HapticFeedback.selectionClick();
        m.onChanged(ref, v);
      },
    );
  }

  Widget _buildIntSlider(WidgetRef ref, IntSliderModel m) {
    final value = m.getValue(ref);
    final suffix = m.valueSuffix ?? '';
    return FluxSliderRow(
      title: m.title,
      value: value.toDouble(),
      min: m.min.toDouble(),
      max: m.max.toDouble(),
      divisions: m.max == m.min ? null : m.max - m.min,
      subtitle: m.descriptionMode == SettingsDescriptionMode.searchOnly
          ? null
          : SettingsHelp(
              settingId: m.id,
              title: m.title,
              description: m.subtitle,
              descriptionMode: m.descriptionMode,
            ),
      formatValue: (v) => '${v.round()}$suffix',
      onChanged: (v) => m.onChanged(ref, v.round()),
    );
  }

  Widget _buildChoice<T>(WidgetRef ref, ChoiceModel<T> model) {
    final current = model.getValue(ref);
    return FluxDropdown<T>(
      compact: true,
      // 大字号和长名称允许换行，最大高度由窗口安全区决定。
      menuMaxHeight: double.infinity,
      value: current,
      items: [
        for (final entry in model.options.entries)
          FluxDropdownItem(value: entry.key, label: entry.value),
      ],
      onChanged: (selected) {
        if (selected is T && selected != current) {
          model.onChanged(ref, selected);
        }
      },
      rowBuilder: (context, onTap, focusNode, indicator, wrapValue) =>
          SettingsActionTile(
            settingId: model.id,
            title: model.title,
            help: model.help,
            description: model.subtitle,
            descriptionMode: model.descriptionMode,
            value: model.compactLabels[current] ?? model.options[current],
            wrapValue: wrapValue,
            trailing: indicator,
            enabled: onTap != null,
            focusNode: focusNode,
            onTap: onTap,
          ),
    );
  }

  Widget _buildAction(BuildContext context, WidgetRef ref, ActionModel m) {
    return SettingsActionTile(
      settingId: m.id,
      title: m.title,
      value: m.getDynamicSubtitle?.call(ref),
      description: m.subtitle,
      descriptionMode: m.descriptionMode,
      trailing: m.trailingIcon == null
          ? null
          : AppIcon(
              m.trailingIcon!,
              size: 19,
              color: FluxTheme.of(context).colors.outline,
            ),
      onTap: () => m.onTap(context, ref),
    );
  }
}
