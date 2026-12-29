import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'settings_tiles.dart';

/// 标题从卡片内容的起点开始，行首有图标时也不再缩进。
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader({
    super.key,
    required this.title,
    this.trailing,
    this.inset = FluxSpacing.medium,
    this.wrapActions = false,
  });

  final String title;
  final Widget? trailing;
  final double inset;

  /// 多个操作在窄窗或大字号下可以整体换到标题下一行。
  final bool wrapActions;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final heading = Semantics(
      header: true,
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
          color: theme.colors.secondary,
        ),
      ),
    );
    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: inset,
        end: trailing == null ? inset : 0,
      ),
      child: wrapActions && trailing != null
          ? SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: FluxSpacing.small,
                children: [heading, trailing!],
              ),
            )
          : Row(
              children: [
                Expanded(child: heading),
                ?trailing,
              ],
            ),
    );
  }
}

/// 整组共用的说明放在组外，和组标题使用同一个内容边距。
class SettingsSectionNote extends StatelessWidget {
  const SettingsSectionNote(
    this.text, {
    super.key,
    this.inset = FluxSpacing.medium,
  });

  final String text;
  final double inset;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: inset),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: SettingsNote(text),
    ),
  );
}
