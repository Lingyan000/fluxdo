import '../composer_tool_registry.dart';

export '../../../constants/composer_tool_defaults.dart'
    show kDefaultRichVisibleTools;
export '../composer_tool_registry.dart'
    show kRichAiContentToolId, composerToolAvailable;
export 'rich_tool_context.dart';

typedef RichEditorTool = ComposerTool;

/// 音视频在富文本工具栏可单独固定，源码工具栏以一个菜单展示。
final List<RichEditorTool> richEditorTools = List.unmodifiable([
  for (final tool in composerTools)
    if (tool.flatInRich)
      ...tool.options(richMode: true)
    else if (tool.supportsRich)
      tool,
]);

final _byId = {
  for (final tool in richEditorTools) ...{
    tool.id: tool,
    if (tool.richKey != tool.id) tool.richKey: tool,
  },
};

/// 旧版固定的 AI 子类型及标题级别归并到父菜单。未知项保留在偏好中，显示时忽略。
final _legacyParents = {
  for (final tool in richEditorTools)
    if (tool.hasMenu)
      for (final option in tool.options(richMode: true))
        option.richKey: tool.richKey,
};

List<String> normalizeRichToolbarTools(List<String> ids) =>
    {for (final id in ids) _legacyParents[id] ?? _byId[id]?.richKey ?? id}
        .toList();

RichEditorTool? richToolForPin(String id) => _byId[id];

List<RichEditorTool> resolveVisibleRichTools(List<String> ids) =>
    normalizeRichToolbarTools(ids).map((id) => _byId[id]).nonNulls.toList();

final selectionFormatTools =
    richEditorTools.where((tool) => tool.selectionOrder != null).toList()
      ..sort((a, b) => a.selectionOrder!.compareTo(b.selectionOrder!));
