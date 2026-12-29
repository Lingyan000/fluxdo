import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';

enum PhotoTool {
  move,
  paint,
  text,
  crop,
  tune,
  filter,
  blur,
  emoji;

  (Object, String) describe(AppLocalizations s) => switch (this) {
    move => (AppIcons.hand, s.imageEditor_move),
    paint => (AppIcons.paintBrush, s.imageEditor_mark),
    text => (AppIcons.textSize, s.imageEditor_text),
    crop => (AppIcons.scissors, s.imageEditor_cropRotate),
    tune => (AppIcons.tune, s.imageEditor_adjust),
    filter => (AppIcons.filter, s.imageEditor_filter),
    blur => (AppIcons.blur, s.imageEditor_blur),
    emoji => (AppIcons.emoji, s.imageEditor_emoji),
  };
}

class PhotoToolbar extends StatelessWidget {
  const PhotoToolbar({
    super.key,
    required this.side,
    required this.selected,
    required this.onSelected,
  });
  final bool side;
  final PhotoTool selected;
  final ValueChanged<PhotoTool> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final s = context.l10n;
    final radius = theme.shapes.borderRadius(16);
    Widget option(PhotoTool tool) {
      final active = tool == selected;
      final (icon, title) = tool.describe(s);
      final foreground = active
          ? theme.colorScheme.onSecondaryContainer
          : theme.colorScheme.onSurfaceVariant;
      return Semantics(
        selected: tool == PhotoTool.text || tool == PhotoTool.emoji
            ? null
            : active,
        child: FluxPressable(
          onTap: () => onSelected(tool),
          borderRadius: radius,
          child: Container(
            constraints: const BoxConstraints(minWidth: 58),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              color: active ? theme.colorScheme.secondaryContainer : null,
              borderRadius: radius,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(icon, size: 22, color: foreground),
                const SizedBox(height: 3),
                Text(
                  title,
                  style: theme.text.detail.copyWith(
                    color: foreground,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return PhotoStrip(
      side: side,
      children: [for (final tool in PhotoTool.values) option(tool)],
    );
  }
}

class PhotoStrip extends StatelessWidget {
  const PhotoStrip({
    super.key,
    required this.children,
    required this.side,
    this.spacing = 4,
  });
  final List<Widget> children;
  final bool side;
  final double spacing;

  @override
  Widget build(BuildContext context) => side
      ? Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: spacing,
          runSpacing: spacing,
          children: children,
        )
      : SingleChildScrollView(
          primary: false,
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: spacing,
            children: children,
          ),
        );
}

class ToolOptions<T> extends StatelessWidget {
  const ToolOptions({
    super.key,
    required this.side,
    required this.values,
    required this.value,
    required this.changed,
  });
  final bool side;
  final Map<T, String> values;
  final T value;
  final ValueChanged<T> changed;

  @override
  Widget build(BuildContext context) {
    if (side) {
      return PhotoStrip(
        side: true,
        children: [
          for (final option in values.entries)
            FluxChoiceChip(
              label: Text(option.value),
              showCheckmark: false,
              selected: option.key == value,
              onSelected: (_) => changed(option.key),
            ),
        ],
      );
    }
    return FluxButtonGroup<T>.connected(
      items: [
        for (final e in values.entries)
          FluxButtonGroupItem(value: e.key, label: Text(e.value)),
      ],
      selected: value,
      onSelected: changed,
      scrollable: true,
    );
  }
}
