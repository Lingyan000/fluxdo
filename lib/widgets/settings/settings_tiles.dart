import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../settings/settings_catalog.g.dart' as settings;
import '../../settings/settings_model.dart';
import '../../theme/theme_style.dart';
import 'settings_presentation.dart';

EdgeInsets? _rowPadding(BuildContext context) =>
    SettingsPresentation.defaultContentWidthOf(context) == null
    ? const EdgeInsets.symmetric(horizontal: FluxSpacing.medium)
    : null;

/// 在行控件分配完宽度后判断说明是否能完整放下。操作按钮只负责打开说明。
class SettingsHelp extends StatelessWidget {
  const SettingsHelp({
    super.key,
    required this.title,
    required this.description,
    this.data,
    this.settingId,
    this.compactDescription,
    this.descriptionMode = SettingsDescriptionMode.automatic,
    this.status,
    this.child,
  });

  final String title;
  final String? description;
  final SettingsHelpData? data;
  final String? settingId;
  final SettingsDescriptionMode descriptionMode;

  /// 长说明收起时仍需要展示的风险、隐私或操作条件。与说明相同则始终展开。
  final String? compactDescription;

  /// 动态状态独立于说明，始终可见。
  final Widget? status;

  /// 设置项标题。滑杆等已有标题的控件仅需说明区。
  final Widget? child;

  bool _fits(BuildContext context, String text, double width) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: SettingsNote.styleOf(context)),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 2,
    )..layout(maxWidth: width.clamp(0.0, double.infinity));
    final fits = !painter.didExceedMaxLines;
    painter.dispose();
    return fits;
  }

  @override
  Widget build(BuildContext context) {
    final full = description;
    final structured = data != null || settings.helpById.containsKey(settingId);
    Widget content({String? note, bool help = false}) {
      Widget? heading = child;
      if (help) {
        // 入口跟随标题，不让它与行尾的开关、选择值或展开箭头挤在一起。
        heading = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (child != null) Flexible(child: child!),
            SettingsHelpAction.icon(
              title: title,
              data: data,
              settingId: settingId,
              description: full,
            ),
          ],
        );
      }
      if (status == null && (note == null || note.isEmpty)) {
        return heading ?? const SizedBox.shrink();
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?heading,
          ?status,
          if (note != null && note.isNotEmpty) SettingsNote(note),
        ],
      );
    }

    if (descriptionMode == SettingsDescriptionMode.searchOnly) {
      return content(note: compactDescription);
    }
    if (descriptionMode == SettingsDescriptionMode.always ||
        full == compactDescription ||
        full == null ||
        full.isEmpty) {
      return content(note: full ?? compactDescription, help: structured);
    }
    if (structured || descriptionMode == SettingsDescriptionMode.helpOnly) {
      return content(note: compactDescription, help: true);
    }
    return LayoutBuilder(
      builder: (context, constraints) =>
          _fits(context, full, constraints.maxWidth)
          ? content(note: full)
          : content(note: compactDescription, help: true),
    );
  }
}

/// 组内多项共用说明时放在组头；单项说明贴近对应标题。
class SettingsHelpAction extends StatelessWidget {
  const SettingsHelpAction({
    super.key,
    required this.title,
    this.description,
    this.data,
  }) : assert(description != null || data != null),
       settingId = null,
       _iconOnly = false;

  const SettingsHelpAction.icon({
    super.key,
    required this.title,
    this.description,
    this.settingId,
    this.data,
  }) : _iconOnly = true;

  final String title;
  final String? description;
  final String? settingId;
  final SettingsHelpData? data;
  final bool _iconOnly;

  @override
  Widget build(BuildContext context) => _iconOnly
      ? FluxIconButton(
          label: context.l10n.common_viewDetails,
          padding: EdgeInsets.zero,
          onPressed: () => _show(context),
          icon: AppIcon(
            AppIcons.help,
            size: 18,
            color: context.emphasis.accent,
          ),
        )
      : FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => _show(context),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              Text(context.l10n.settings_explanation),
              AppIcon(AppIcons.about, size: 16),
            ],
          ),
        );

  Future<void> _show(BuildContext context) async {
    final data = this.data ?? settings.helpById[settingId]?.call(context.l10n);
    final summary = data?.summary ?? description;
    final surface = SettingsPresentation.of(context);
    final anchored = surface.useAnchoredPanel;
    Widget content(BuildContext ctx) {
      final theme = FluxTheme.of(ctx);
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
            if (description != null && description != summary)
              SettingsNote(description!),
            if (data != null) const SizedBox(height: 16),
          ],
          if (data != null) _HelpCard(items: data.items),
          if (!surface.useDialog) ...[
            SizedBox(height: data?.summary != null ? 16 : 20),
            FluxButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(ctx.l10n.common_gotIt),
            ),
          ],
        ],
      );
    }

    if (anchored) {
      await showFluxAnchoredPanel<void>(
        context: context,
        alignToStart: _iconOnly,
        semanticLabel: title,
        width: (data?.items.length ?? 0) > 1 ? 392 : 336,
        builder: (ctx) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: content(ctx),
        ),
      );
    } else {
      await SettingsPresentation.showPanel<void>(
        context: context,
        title: title,
        scrollBuilder: (ctx, topInset) => SingleChildScrollView(
          padding: EdgeInsets.only(top: topInset),
          child: content(ctx),
        ),
      );
    }
  }
}

class _HelpCard extends StatelessWidget {
  const _HelpCard({required this.items});

  final List<SettingsHelpItem> items;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final title = theme.textTheme.titleSmall?.copyWith(
      fontSize: 15,
      fontWeight: FontWeight.w600,
    );
    final body = theme.textTheme.bodyMedium?.copyWith(
      height: 1.55,
      color: theme.colorScheme.onSurfaceVariant,
    );
    return FluxSurface(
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
                  if (item.icon case final icon?) ...[
                    AppIcon(icon, size: 20, color: context.emphasis.accent),
                    const SizedBox(width: 12),
                  ],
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

class SettingsSwitchTile extends StatelessWidget {
  const SettingsSwitchTile({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.description,
    this.descriptionMode = SettingsDescriptionMode.automatic,
    this.compactDescription,
    this.settingId,
    this.status,
  });

  final String title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? description;
  final SettingsDescriptionMode descriptionMode;
  final String? compactDescription;
  final String? settingId;
  final Widget? status;

  @override
  Widget build(BuildContext context) => FluxSwitchRow(
    contentPadding: _rowPadding(context),
    title: SettingsHelp(
      settingId: settingId,
      title: title,
      description: description,
      descriptionMode: descriptionMode,
      compactDescription: compactDescription,
      status: status,
      child: Text(title),
    ),
    value: value,
    onChanged: onChanged,
  );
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
  Widget build(BuildContext context) => FluxRadioRow<T>.choice(
    contentPadding: const EdgeInsets.symmetric(horizontal: FluxSpacing.medium),
    title: SettingsHelp(
      title: title,
      description: description,
      child: Text(title),
    ),
    mergeSemantics: false,
    value: value,
    enabled: enabled,
  );
}

class SettingsNote extends StatelessWidget {
  const SettingsNote(this.text, {super.key});
  final String text;

  static TextStyle styleOf(BuildContext context) {
    final theme = FluxTheme.of(context);
    final base = DefaultTextStyle.of(context).style
        .merge(theme.textTheme.bodySmall);
    return base.copyWith(
      fontSize: 13,
      fontWeight: MediaQuery.boldTextOf(context) ? FontWeight.bold : null,
      color: theme.colorScheme.onSurfaceVariant,
    );
  }

  @override
  Widget build(BuildContext context) => Text(text, style: styleOf(context));
}

/// 当前选择始终可见，窄屏或长值换到标题下方。
class SettingsActionTile extends StatelessWidget {
  const SettingsActionTile({
    super.key,
    this.settingId,
    required this.title,
    required this.onTap,
    this.value,
    this.wrapValue,
    this.help,
    this.description,
    this.descriptionMode = SettingsDescriptionMode.automatic,
    this.compactDescription,
    this.status,
    this.enabled = true,
    this.trailing,
    this.tileColor,
    this.focusNode,
  });

  final String? settingId;
  final String title;
  final VoidCallback? onTap;
  final String? value;
  final Widget Function(Widget)? wrapValue;
  final SettingsHelpData? help;
  final String? description;
  final SettingsDescriptionMode descriptionMode;
  final String? compactDescription;
  final Widget? status;
  final bool enabled;
  final Widget? trailing;
  final Color? tileColor;
  final FocusNode? focusNode;

  Widget _content(BuildContext context) {
    final label = SettingsHelp(
      settingId: settingId,
      data: help,
      title: title,
      description: description,
      descriptionMode: descriptionMode,
      compactDescription: compactDescription,
      status: status,
      child: Text(title),
    );
    final current = value;
    if (current == null || current.isEmpty) return label;
    final theme = FluxTheme.of(context);
    final style = theme.text.body.copyWith(
      color: enabled ? theme.colors.secondary : theme.colors.disabled,
    );
    final text = Text(current, style: style);
    final selection = wrapValue?.call(text) ?? text;
    // 没有行内说明时，连同帮助按钮一起测量标题，窄屏先把值移到下一行。
    final inlineDescription =
        description != null &&
        descriptionMode != SettingsDescriptionMode.helpOnly &&
        descriptionMode != SettingsDescriptionMode.searchOnly;
    if (!inlineDescription && status == null && compactDescription == null) {
      return FluxRowContent(title: label, value: selection);
    }

    // 先留出当前值，再让说明按左栏的实际宽度决定是否收起。标题和值
    // 本身都放不下时，整块换行，避免把说明挤成一列单字。
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = FluxSpacing.medium;
        final width = TextPainter.computeWidth(
          text: TextSpan(
            style: DefaultTextStyle.of(context).style,
            children: [
              TextSpan(text: title),
              TextSpan(text: current, style: style),
            ],
          ),
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: Directionality.of(context),
          locale: Localizations.maybeLocaleOf(context),
        );
        if (width + gap > constraints.maxWidth) {
          return FluxRowContent(title: label, value: selection);
        }
        return Row(
          spacing: gap,
          children: [
            Expanded(child: label),
            selection,
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    return ColoredBox(
      color: tileColor ?? FluxSwatches.transparent,
      child: FluxListRow(
        contentPadding: _rowPadding(context),
        enabled: enabled,
        focusNode: focusNode,
        title: Builder(builder: _content),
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
    );
  }
}
