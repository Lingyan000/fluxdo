import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../settings/settings_catalog.g.dart' as settings;
import '../../settings/settings_model.dart';
import '../../theme/theme_style.dart';
import 'settings_presentation.dart';
import 'settings_list_style.dart';

/// 说明入口与设置操作分别响应。鼠标、键盘和长按共用相同的说明内容。
class SettingsHelp extends StatefulWidget {
  const SettingsHelp({
    super.key,
    required this.title,
    required this.description,
    this.settingId,
    required Widget this.child,
  }) : row = null,
       helpAtEnd = false;

  const SettingsHelp.row({
    super.key,
    required this.title,
    required this.description,
    this.settingId,
    this.helpAtEnd = false,
    required Widget Function(Widget? help) this.row,
  }) : child = null;

  final String title;
  final String? description;
  final String? settingId;

  /// 帮助按钮跟随标题时向末端展开，位于行尾时反向展开。
  final bool helpAtEnd;
  final Widget? child;
  final Widget Function(Widget? help)? row;

  @override
  State<SettingsHelp> createState() => _SettingsHelpState();
}

class _SettingsHelpState extends State<SettingsHelp> {
  late final _helpButton = GlobalKey();
  bool _hovered = false;
  bool _focused = false;
  bool _open = false;

  Future<void> _show() async {
    final data = settings.helpById[widget.settingId]?.call(context.l10n);
    final summary = data?.summary ?? widget.description;
    final title = widget.title;
    final surface = SettingsPresentation.of(context);
    final anchored = surface.useAnchoredPanel;
    Widget content(BuildContext ctx) {
      final theme = Theme.of(ctx);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (anchored) SettingsPanelHeader(title: title),
          if (summary != null && summary.isNotEmpty) ...[
            if (anchored) const SizedBox(height: 6),
            Text(
              summary,
              style: anchored
                  ? theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.5,
                    )
                  : data?.summary != null
                  ? theme.textTheme.bodyLarge?.copyWith(fontSize: 15)
                  : theme.textTheme.bodyLarge,
            ),
            if (data != null) const SizedBox(height: 16),
          ],
          if (data != null) _HelpCard(items: data.items),
          if (!surface.useDialog) ...[
            SizedBox(height: data?.summary != null ? 16 : 20),
            FluxThemeBridge.ensure(
              ctx,
              FluxButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(ctx.l10n.common_gotIt),
              ),
            ),
          ],
        ],
      );
    }

    if (anchored) {
      if (_open) return;
      setState(() => _open = true);
      try {
        await showAnchoredPanel<void>(
          // 右键、长按与键盘也对准说明按钮。没有按钮的行从标题侧展开。
          context: _helpButton.currentContext ?? context,
          alignToStart: !widget.helpAtEnd,
          semanticLabel: title,
          width: (data?.items.length ?? 0) > 1 ? 392 : 336,
          builder: (ctx) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: content(ctx),
          ),
        );
      } finally {
        if (mounted) setState(() => _open = false);
      }
    } else {
      await SettingsPresentation.showPanel<void>(
        context: context,
        title: title,
        builder: (ctx) => SingleChildScrollView(child: content(ctx)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final structured = settings.helpById.containsKey(widget.settingId);
    final available = structured || (widget.description?.isNotEmpty ?? false);
    final withButton =
        available &&
        widget.row != null &&
        SettingsPresentation.of(context).useAnchoredPanel;
    final visible = structured || _hovered || _focused || _open;
    final button = !withButton
        ? null
        : Visibility(
            visible: visible,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: IconButton(
              key: _helpButton,
              tooltip: context.l10n.common_viewDetails,
              onPressed: _show,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              icon: AppIcon(
                AppIcons.about,
                size: 16,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          );
    Widget item = FluxThemeBridge.ensure(
      context,
      widget.row?.call(button) ?? widget.child!,
    );
    if (!available) return item;
    if (withButton) {
      item = MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Focus(
          canRequestFocus: false,
          onFocusChange: (v) {
            if (mounted) setState(() => _focused = v);
          },
          child: item,
        ),
      );
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu): _show,
        const SingleActivator(LogicalKeyboardKey.f10, shift: true): _show,
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: _show,
        onSecondaryTap: _show,
        child: item,
      ),
    );
  }
}

class _HelpCard extends StatelessWidget {
  const _HelpCard({required this.items});

  final List<SettingsHelpItem> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = theme.textTheme.titleSmall?.copyWith(
      fontSize: 15,
      fontWeight: FontWeight.w600,
    );
    final body = theme.textTheme.bodyMedium?.copyWith(
      height: 1.55,
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Material(
      color: raisedSurfaceColor(theme.colorScheme),
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(20),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          spacing: 16,
          children: [
            for (final item in items)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppIcon(item.icon, size: 20, color: context.emphasis.accent),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: item.note == null ? 3 : 5,
                      children: [
                        if (item.note case final note?) ...[
                          Text(item.title, style: theme.textTheme.titleSmall),
                          Text(item.body, style: theme.textTheme.bodyMedium),
                          SettingsNote(note),
                        ] else ...[
                          Text(item.title, style: title),
                          Text(item.body, style: body),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// 开关的当前状态、风险提示与可收起的解释分开处理。
class SettingsSwitchTile extends StatelessWidget {
  const SettingsSwitchTile({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.description,
    this.compactDescription,
    this.settingId,
  });

  final String title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? description;
  final String? compactDescription;
  final String? settingId;

  @override
  Widget build(BuildContext context) {
    final subtitle = SettingsListScope.detailed(context)
        ? description ?? compactDescription
        : compactDescription;
    return SettingsHelp.row(
      settingId: settingId,
      title: title,
      description: description,
      helpAtEnd: true,
      row: (help) => FluxSwitchRow(
        secondaryAction: help,
        title: Text(title),
        subtitle: subtitle == null ? null : SettingsNote(subtitle),
        value: value,
        onChanged: onChanged,
      ),
    );
  }
}

class SettingsRadioTile<T> extends StatelessWidget {
  const SettingsRadioTile({
    super.key,
    required this.title,
    required this.description,
    required this.value,
    this.enabled = true,
  });
  final String title;
  final String description;
  final T value;
  final bool enabled;

  @override
  Widget build(BuildContext context) => SettingsHelp(
    title: title,
    description: description,
    child: FluxRadioRow<T>(
      title: Text(title),
      subtitle: SettingsListScope.detailed(context)
          ? SettingsNote(description)
          : null,
      value: value,
      enabled: enabled,
    ),
  );
}

class SettingsNote extends StatelessWidget {
  const SettingsNote(this.text, {super.key, this.wrap = true});
  final String text;
  final bool wrap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      maxLines: wrap ? null : 1,
      overflow: wrap ? TextOverflow.visible : TextOverflow.ellipsis,
      style: theme.textTheme.bodySmall?.copyWith(
        fontSize: 13,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

/// 当前选择在两种模式下都可见，窄屏或长值换到标题下方。
class SettingsActionTile extends StatelessWidget {
  const SettingsActionTile({
    super.key,
    this.settingId,
    required this.title,
    required this.onTap,
    this.value,
    this.description,
    this.compactDescription,
    this.wrapDescription = true,
    this.enabled = true,
    this.trailing,
    this.tileColor,
    this.focusNode,
  });

  final String? settingId;
  final String title;
  final VoidCallback? onTap;
  final String? value;
  final String? description;
  final String? compactDescription;
  final bool wrapDescription;
  final bool enabled;
  final Widget? trailing;
  final Color? tileColor;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final colors = FluxThemeBridge.of(context).colors;
    final current = value;
    final note = SettingsListScope.detailed(context)
        ? description
        : compactDescription;
    return SettingsHelp.row(
      settingId: settingId,
      title: title,
      description: description ?? current,
      row: (help) => ColoredBox(
        color: tileColor ?? Colors.transparent,
        child: FluxListRow(
          enabled: enabled,
          focusNode: focusNode,
          title: help == null
              ? Text(title)
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: Text(title)),
                    help,
                  ],
                ),
          value: current == null
              ? null
              : Text(current, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: note == null
              ? null
              : SettingsNote(note, wrap: wrapDescription),
          trailing:
              trailing ??
              (onTap == null
                  ? null
                  : AppIcon(
                      AppIcons.chevronRight,
                      size: 19,
                      color: enabled ? colors.outline : colors.disabled,
                    )),
          onTap: onTap,
        ),
      ),
    );
  }
}
