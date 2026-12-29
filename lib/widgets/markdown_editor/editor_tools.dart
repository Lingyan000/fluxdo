import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import 'composer_tool_registry.dart';
import 'markdown_toolbar.dart';

export 'composer_tool_registry.dart'
    show kEditorToolImage, composerToolAvailable;

/// 源码工具栏的展示适配。菜单、搜索和补全共用相同的子命令。
class EditorTool {
  const EditorTool(this.definition);
  final ComposerTool definition;
  String get id => definition.id;
  Widget get icon => definition.leading();
  ToolLabel get label => definition.title;
  SourceCommand? get action => definition.source;
  bool get hasMenu => action == null;

  Iterable<ComposerTool> options(BuildContext context) => definition
      .options(richMode: false)
      .where((option) => option.visible(context));

  List<FluxMenuEntry<String>> visibleMenuItems(BuildContext context) => [
    for (final option in options(context))
      FluxMenuItem(
        value: option.value,
        child: Text(option.title(context.l10n)),
      ),
  ];

  void Function(MarkdownToolbarState, String)? get onMenuSelected => !hasMenu
      ? null
      : (toolbar, value) {
          final option = options(toolbar.context)
              .where((item) => item.value == value)
              .firstOrNull;
          option?.source?.call(toolbar);
        };
}

final List<EditorTool> editorTools = List.unmodifiable([
  for (final tool in composerTools)
    if (tool.supportsSource) EditorTool(tool),
]);

final _byId = {
  for (final tool in editorTools) ...{
    tool.id: tool,
    if (tool.definition.sourceKey != tool.id) tool.definition.sourceKey: tool,
  },
};

/// 同一工具的新旧标识只保留首次出现的位置。
List<EditorTool> resolveVisibleTools(List<String> ids) =>
    ids.map((id) => _byId[id]).nonNulls.toSet().toList();

EditorTool? sourceToolForPin(String id) => _byId[id];
