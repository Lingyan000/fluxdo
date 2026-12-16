import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import 'composer_shortcuts.dart';
import 'composer_tool_action.dart';
import 'composer_tool_registry.dart';
import 'editor_tools.dart';
import 'markdown_toolbar.dart';
import 'rich_composer/rich_editor_tools.dart';

/// 将一次菜单打开时的选区、撤销栈和用户偏好绑定到工具。面板、搜索与右键共用此出口。
List<ComposerToolAction> buildComposerActions({
  required BuildContext context,
  required void Function(VoidCallback) run,
  required List<String> Function() pinned,
  required ValueChanged<String> togglePin,
  required bool desktop,
  required bool canUndo,
  required bool canRedo,
  required VoidCallback undo,
  required VoidCallback redo,
  required VoidCallback? switchMode,
  MarkdownToolbarState? source,
  RichToolContext? rich,
  VoidCallback? pangu,
}) {
  assert((source == null) != (rich == null));
  final richMode = rich != null;
  final snapshot = rich == null
      ? null
      : RichToolSnapshot.fromEditor(rich.state);
  final s = context.l10n;

  ComposerToolAction bind(ComposerTool tool, {ComposerTool? parent}) {
    final key = richMode ? tool.richKey : tool.sourceKey;
    final menu = richMode ? tool.hasMenu : tool.source == null;
    final glyph = snapshot == null
        ? null
        : tool.iconLabelBuilder?.call(snapshot) ?? tool.glyph;
    final parentId = parent?.id;
    return ComposerToolAction(
      id: tool.id,
      pinId: parent == null
          ? key
          : richMode
          ? tool.richPin ?? '$parentId:${tool.id}'
          : '$parentId.${tool.value}',
      label: richMode ? tool.label : tool.title(s),
      quickLabel: tool.quickLabel?.call(s),
      icon: glyph == null
          ? tool.leading(
              richMode: richMode,
              size: richMode && tool.icon != null ? 19 : null,
            )
          : ComposerHeadingGlyph(glyph),
      menuSymbol: tool.menuSymbol,
      searchText: parent == null
          ? tool.searchText
          : '$parentId ${tool.searchText} ${tool.value}',
      group: tool.group,
      shortcut: composerShortcutHint(tool.id),
      active: snapshot != null && (tool.isActive?.call(snapshot) ?? false),
      enabled: snapshot == null || (tool.isEnabled?.call(snapshot) ?? true),
      isPinned: parent == null ? () => pinned().contains(key) : null,
      togglePinned: parent == null ? () => togglePin(key) : null,
      run: menu
          ? () {}
          : () => run(() {
              if (rich != null) {
                tool.run(rich);
              } else {
                tool.source!(source!);
              }
            }),
      children: [
        if (menu)
          for (final option in tool.options(richMode: richMode))
            if (option.visible(context)) bind(option, parent: tool),
      ],
    );
  }

  final target = richMode ? s.composerView_source : s.composerView_rich;
  return [
    for (final restore in [false, true])
      ComposerToolAction(
        id: restore ? 'redo' : 'undo',
        label: restore ? s.toolbar_redo : s.toolbar_undo,
        icon: Icon(restore ? Icons.redo : Icons.undo),
        menuSymbol: restore ? AppIcons.redo : AppIcons.undo,
        enabled: restore ? canRedo : canUndo,
        shortcut: composerShortcutHint(restore ? 'redo' : 'undo'),
        searchText: restore ? 'redo' : 'undo',
        group: ComposerToolGroup.editing,
        isPinned: desktop
            ? null
            : () => pinned().contains(restore ? 'redo' : 'undo'),
        togglePinned: desktop
            ? null
            : () => togglePin(restore ? 'redo' : 'undo'),
        run: () => run(restore ? redo : undo),
      ),
    for (final tool
        in richMode
            ? richEditorTools
            : editorTools.map((tool) => tool.definition))
      if (tool.visible(context, richMode: richMode) &&
          (!tool.legacy || pinned().contains(tool.sourceKey)))
        bind(tool),
    if (pangu != null)
      ComposerToolAction(
        id: 'pangu',
        label: s.toolbar_mixOptimize,
        icon: const Icon(Icons.auto_fix_high),
        searchText: 'pangu spacing',
        group: ComposerToolGroup.editing,
        run: () => run(pangu),
      ),
    if (switchMode != null)
      ComposerToolAction(
        id: 'switch-mode',
        label: target,
        quickLabel: '${s.composerView_switch}: $target',
        icon: const Icon(Icons.swap_horiz_rounded),
        shortcut: composerShortcutHint('switchEditorMode'),
        searchText:
            '${richMode ? "markdown source" : "rich text"} ${s.composerView_switch}',
        group: ComposerToolGroup.editing,
        run: switchMode,
      ),
  ];
}
