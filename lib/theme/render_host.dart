import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart' as render;
import 'package:flutter/widgets.dart';

import '../utils/dialog_utils.dart';
import 'app_colors.dart';

/// 渲染引擎不依赖窗口库。帖子、编辑器和它们的浮层在实际挂载点读取局部主题。
class AppRenderHost extends StatelessWidget {
  const AppRenderHost({super.key, required this.child});

  final Widget child;
  static final _snapshots = Expando<render.RenderThemeData>();

  static render.RenderThemeData _resolve(BuildContext context) {
    final theme = FluxTheme.of(context);
    return _snapshots[theme] ??= _snapshot(theme);
  }

  static render.RenderThemeData _snapshot(FluxThemeData theme) {
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    return render.RenderThemeData(
      brightness: theme.brightness,
      platform: theme.platform,
      cardColor: theme.cardTheme.color,
      linkColor: theme.colors.link,
      colorScheme: (
        primary: colors.primary,
        onPrimary: colors.onPrimary,
        primaryContainer: colors.primaryContainer,
        onPrimaryContainer: colors.onPrimaryContainer,
        secondary: colors.secondary,
        tertiary: colors.tertiary,
        surface: colors.surface,
        onSurface: colors.onSurface,
        onSurfaceVariant: colors.onSurfaceVariant,
        surfaceContainerLow: colors.surfaceContainerLow,
        surfaceContainerHigh: colors.surfaceContainerHigh,
        surfaceContainerHighest: colors.surfaceContainerHighest,
        outline: colors.outline,
        outlineVariant: colors.outlineVariant,
        error: colors.error,
        errorContainer: colors.errorContainer,
        onError: colors.onError,
      ),
      textTheme: (
        bodyMedium: text.bodyMedium ?? theme.text.body,
        bodySmall: text.bodySmall ?? theme.text.detail,
        labelLarge: text.labelLarge ?? theme.text.label,
        labelMedium: text.labelMedium ?? theme.text.label,
        labelSmall: text.labelSmall ?? theme.text.label,
        titleMedium: text.titleMedium ?? theme.text.title,
        titleSmall: text.titleSmall ?? theme.text.title,
      ),
      extensions: [
        // 直接使用当帧插值后的角色，避免主题过渡中正文颜色与外壳错开。
        if (theme.extension<AppColors>() case final colors?) colors.render,
        render.FluxdoRenderShapes(
          scale: theme.shapes.scale,
          max: theme.shapes.max,
        ),
        ...theme.extensions.values.whereType<render.RenderStyleExtension>(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final labels = ControlLocalizations.of(context);
    return render.RenderTheme.resolve(
      resolve: _resolve,
      child: render.ContentHost(
        control: _buildControl,
        menu: _showMenu,
        prompt: _showPrompt,
        deleteLabel: labels.deleteButtonTooltip,
        backLabel: labels.backButtonTooltip,
        moreLabel: labels.moreButtonTooltip,
        child: FluxSelectionTheme(
          handlesFor: render.ContentSelectionPresentation.handlesFor,
          magnifierConfiguration:
              render.ContentSelectionPresentation.magnifierConfiguration,
          touchToolbarBuilder: render.ContentSelectionPresentation.touchToolbar,
          viewportInsets: render.SelectionViewportInsetsScope.readInsets,
          child: child,
        ),
      ),
    );
  }

  static Widget _buildControl(
    BuildContext context,
    render.ContentControl control,
  ) => switch (control) {
    render.ContentAction() => FluxPressable(
      onTap: control.onTap,
      onLongPress: control.onLongPress,
      onSecondaryTap: control.onSecondaryTap,
      onSecondaryTapUp: control.onSecondaryTapUp,
      shape: control.shape,
      borderRadius: control.borderRadius,
      hoverColor: control.hoverColor,
      focusNode: control.focusNode,
      child: control.child,
    ),
    render.ContentButton() => _button(control),
    render.ContentTooltip() => FluxTooltip(
      message: control.message,
      waitDuration: control.waitDuration,
      child: control.child,
    ),
    render.ContentProgress() => FluxCircularProgress(
      strokeWidth: control.strokeWidth,
    ),
    render.ContentField() => _field(context, control),
    render.ContentChoice() => FluxButtonGroup<int>.connected(
      selected: control.selected,
      onSelected: control.onChanged,
      minTargetHeight: 40,
      itemPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      items: [
        for (final (index, item) in control.items.indexed)
          FluxButtonGroupItem(
            value: index,
            label: Text(item.label),
            icon: item.icon,
          ),
      ],
    ),
    render.EditorPrompt() => FluxAlertDialog(
      title: control.title,
      content: control.content,
      actions: control.actions,
    ),
  };

  static Widget _button(render.ContentButton action) {
    final variant = action.filled
        ? FluxButtonVariant.filled
        : action.outlined
        ? FluxButtonVariant.outlined
        : FluxButtonVariant.plain;
    final style = FluxButtonStyle.fixed(
      backgroundColor: action.backgroundColor,
      foregroundColor: action.foregroundColor,
      padding: action.padding,
      shape: action.shape,
      side: action.side,
      minimumSize: action.minimumSize,
      maximumSize: action.maximumSize,
      target: action.minimumSize == null ? null : FluxDensity.compact,
    );
    if (action.child == null) {
      return FluxIconButton(
        label: action.tooltip,
        icon: action.icon!,
        focusNode: action.focusNode,
        onPressed: action.onPressed,
        variant: variant,
        selected: action.isSelected,
        constraints: action.constraints,
        style: style,
      );
    }
    return FluxButton(
      variant: variant,
      style: style,
      focusNode: action.focusNode,
      onPressed: action.onPressed,
      icon: action.icon,
      child: action.child!,
    );
  }

  static Widget _field(BuildContext context, render.ContentField field) {
    if (field.initialValue != null) {
      return FluxTextFormField(
        initialValue: field.initialValue,
        autofocus: field.autofocus,
        onChanged: field.onChanged,
        onFieldSubmitted: field.onSubmitted,
      );
    }
    final shape = field.shape;
    final border = shape is RoundedSuperellipseBorder
        ? FluxOutlineBorder(
            borderSide: shape.side,
            borderRadius: shape.borderRadius.resolve(
              Directionality.of(context),
            ),
          )
        : FluxInputBorder.none;
    return FluxTextField(
      controller: field.controller,
      focusNode: field.focusNode,
      autofocus: field.autofocus,
      enabled: field.enabled,
      maxLines: field.maxLines,
      minLines: field.minLines,
      style: field.style,
      inputFormatters: field.inputFormatters,
      onChanged: field.onChanged,
      onSubmitted: field.onSubmitted,
      decoration: field.hintText == null && shape == null
          ? null
          : FluxInputDecoration(
              hintText: field.hintText,
              hintStyle: field.hintStyle,
              isDense: true,
              filled: false,
              contentPadding: field.contentPadding,
              border: border,
              enabledBorder: border,
              focusedBorder: border.copyWith(
                borderSide: BorderSide(
                  color: FluxTheme.of(context).colorScheme.primary,
                  width: 2,
                ),
              ),
            ),
    );
  }

  static Future<String?> _showMenu(
    BuildContext context,
    render.EditorMenu menu,
  ) => showFluxMenu<String>(
    context: context,
    position: menu.position,
    color: menu.color,
    shape: menu.shape,
    items: [
      for (final item in menu.items)
        if (item.value == null)
          FluxMenuDivider(height: item.height)
        else
          FluxMenuItem(
            value: item.value,
            enabled: item.enabled,
            height: item.height,
            child: item.child!,
          ),
    ],
  );

  static Future<String?> _showPrompt(
    BuildContext context,
    WidgetBuilder builder,
  ) => showAppDialog<String>(context: context, builder: builder);
}
