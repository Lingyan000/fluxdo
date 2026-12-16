import 'package:fluxdo_render/editor.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/s.dart';
import 'composer_autocomplete_coordinator.dart' show SlashBlockCommand;
import 'rich_editor_tools.dart';

/// 斜杠和文末添加块共用。只有可同步转换当前段落的命令才能进入段落转换菜单。
List<SlashBlockCommand> buildRichBlockCommands(
  BuildContext context,
  RichToolContext host,
) {
  final s = context.l10n;
  final commands = <SlashBlockCommand>[];
  for (final tool in richEditorTools) {
    if (!tool.visible(context, richMode: true)) continue;
    final leaves = tool.hasMenu ? tool.options(richMode: true) : [tool];
    for (final item in leaves) {
      final slash = item.slash;
      if (slash == null || !item.visible(context)) continue;
      final element = item.element;
      final template = slash.template;
      final name = item.label;
      Future<void> withRange({
        EditorSelection? replaceSelection,
        bool splitBeforeInsert = false,
      }) => template != null
          ? host.insertions.snippet(
              template(s),
              replaceSelection: replaceSelection,
              splitBeforeInsert: splitBeforeInsert,
            )
          : host.insertions.element(
              element!,
              replaceSelection: replaceSelection,
              splitBeforeInsert: splitBeforeInsert,
            );
      commands.add(
        SlashBlockCommand(
          id: slash.id ?? item.id,
          keywords: [...item.keywords, name],
          label: slash.title?.call(s) ?? item.quickLabel?.call(s) ?? name,
          icon: slash.icon ?? item.symbol ?? Icons.text_fields,
          priority: slash.order,
          description: slash.description?.call(s),
          glyph: item.glyph,
          isInline: slash.inline || (element?.inline ?? false),
          syncAction: item.transform,
          runWithRange:
              slash.replaceRange && (element != null || template != null)
              ? withRange
              : null,
          run: () async {
            if (item.transform case final transform?) {
              transform(host.state);
            } else if (template != null && element != null) {
              await withRange();
            } else {
              await item.run(host);
            }
          },
        ),
      );
    }
  }
  return commands;
}
