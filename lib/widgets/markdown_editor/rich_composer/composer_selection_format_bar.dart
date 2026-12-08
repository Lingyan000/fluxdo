/// 桌面端轻量选区悬浮格式气泡条。
///
/// 仅在桌面端鼠标拖选正文松手后浮于选区上方安全区，提供 6 项高频行内格式动作：
/// 粗体 / 斜体 / 行内代码 / 删除线 / 插入链接 / 清除格式。
/// - 全部视觉遵循主题形状与强调 token；
/// - 包裹在 [TextFieldTapRegion] 中，点击后不丢选区、不抢编辑器焦点并即时刷新激活态；
/// - 移动端恒不显示。
library;

import 'dart:math' show max, min;

import 'package:common_ui/common_ui.dart' show UiEmphasisContext, UiShapesContext;
import 'package:fluxdo_render/editor.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/s.dart';
import '../composer_object_surface.dart';
import '../composer_shortcuts.dart' show composerShortcutHint;
import '../composer_tool_style.dart';
import 'rich_editor_tools.dart';

/// 选区格式气泡条的纯函数布局结果。
typedef SelectionFormatBarLayout = ({
  double left,
  double right,
  double top,
  double alignX,
  bool placedAbove,
});

/// 计算桌面端选区格式气泡条在屏幕安全区内的位置。
///
/// 优先悬浮于选区上方（留出 [gap] 呼吸距离），上方空间不足时自动翻至选区下方，
/// 并在窄窗下安全收敛边距与水平对齐系数，避免越界或 `clamp` 异常。
SelectionFormatBarLayout computeSelectionFormatBarLayout({
  required Size screenSize,
  required EdgeInsets viewPadding,
  required EdgeInsets viewInsets,
  required Rect boundsGlobal,
  double barHeight = 42.0,
  double gap = 8.0,
  double horizontalMargin = 12.0,
  double topSafeInset = kToolbarHeight,
}) {
  final effectiveMargin = min(horizontalMargin, screenSize.width / 2);
  final minTop = max(8.0, viewPadding.top + 8.0);
  final bottomInset = max(viewInsets.bottom, viewPadding.bottom);
  final maxTop = max(
    minTop,
    screenSize.height - bottomInset - barHeight - 8.0,
  );
  final preferAbove = boundsGlobal.top - barHeight - gap;
  final preferBelow = boundsGlobal.bottom + gap;
  final canPlaceAbove = preferAbove >= max(topSafeInset, minTop);
  final rawTop = canPlaceAbove ? preferAbove : preferBelow;
  final top = rawTop.clamp(minTop, maxTop);

  final availWidth = screenSize.width - effectiveMargin * 2;
  final maxAnchorX = max(effectiveMargin, screenSize.width - effectiveMargin);
  final anchorX = boundsGlobal.center.dx.clamp(effectiveMargin, maxAnchorX);
  final alignX = availWidth <= 0
      ? 0.0
      : (((anchorX - effectiveMargin) / availWidth) * 2 - 1).clamp(-1.0, 1.0);
  return (
    left: effectiveMargin,
    right: effectiveMargin,
    top: top,
    alignX: alignX,
    placedAbove: canPlaceAbove,
  );
}

/// 判断当前非空选区内是否包含有效链接标记（用于高亮「插入链接」按键）。
///
/// 在 IR 活跃块下，[EditorState.normalizedSelection] 处于源坐标系，须先经
/// [EditorState.toFoldedPosition] 折算回 L1 折叠坐标系后再对照权威 `marks` 判定。
bool selectionHasActiveLinkMark(EditorState editor) {
  final range = editor.normalizedSelection();
  if (range == null) return false;
  final foldedStart = editor.toFoldedPosition(range.$1);
  final foldedEnd = editor.toFoldedPosition(range.$2);
  final fromIdx = editor.indexOfBlock(foldedStart.blockId);
  final toIdx = editor.indexOfBlock(foldedEnd.blockId);
  if (fromIdx < 0 || toIdx < 0) return false;
  for (var i = fromIdx; i <= toIdx; i++) {
    final block = editor.blocks[i];
    if (block is! TextBlock) continue;
    final start = i == fromIdx
        ? foldedStart.offset.clamp(0, block.content.length)
        : 0;
    final end = i == toIdx
        ? foldedEnd.offset.clamp(0, block.content.length)
        : block.content.length;
    if (start >= end) continue;
    for (final mark in block.content.marks) {
      if (mark.kind == MarkKind.link && mark.start < end && mark.end > start) {
        return true;
      }
    }
  }
  return false;
}

/// 桌面端 6 键轻量选区格式气泡条。
class ComposerSelectionFormatBar extends StatelessWidget {
  const ComposerSelectionFormatBar({
    super.key,
    required this.editor,
    required this.onInsertLink,
    this.onAfterAction,
  });

  final EditorState editor;
  final VoidCallback onInsertLink;
  final VoidCallback? onAfterAction;

  static String _tooltip(String label, String toolId) {
    return '$label${composerShortcutHint(toolId) ?? ''}';
  }

  void _runFormat(VoidCallback action) {
    action();
    onAfterAction?.call();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selectedEmphasis = context.emphasis.selected;

    Widget buildButton({
      required Key key,
      required FaIconData icon,
      required String label,
      required String toolId,
      required bool active,
      required VoidCallback onPressed,
    }) {
      final baseStyle = composerToolButtonStyle(
        context,
        active: active,
        compact: true,
      );
      final style = baseStyle.copyWith(
        minimumSize: const WidgetStatePropertyAll(Size(34, 34)),
        maximumSize: const WidgetStatePropertyAll(Size(34, 34)),
        shape: WidgetStatePropertyAll(
          RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
        ),
        foregroundColor: WidgetStatePropertyAll(
          active ? selectedEmphasis : colors.onSurfaceVariant,
        ),
      );
      return IconButton(
        key: key,
        tooltip: _tooltip(label, toolId),
        isSelected: active,
        style: style,
        onPressed: onPressed,
        icon: FaIcon(icon, size: 14),
      );
    }

    return TextFieldTapRegion(
      child: ComposerObjectSurface(
        key: const ValueKey('composer-selection-format-bar'),
        compact: true,
        radius: 12,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: ListenableBuilder(
            listenable: editor,
            builder: (context, _) {
              final marks = richToolbarMarks(editor);
              final hasLink = selectionHasActiveLinkMark(editor);
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  buildButton(
                    key: const ValueKey('selection-format-bold'),
                    icon: FontAwesomeIcons.bold,
                    label: S.current.toolPanel_bold,
                    toolId: 'bold',
                    active: marks.contains(MarkKind.strong),
                    onPressed: () =>
                        _runFormat(() => editor.toggleMark(MarkKind.strong)),
                  ),
                  buildButton(
                    key: const ValueKey('selection-format-italic'),
                    icon: FontAwesomeIcons.italic,
                    label: S.current.toolPanel_italic,
                    toolId: 'italic',
                    active: marks.contains(MarkKind.em),
                    onPressed: () =>
                        _runFormat(() => editor.toggleMark(MarkKind.em)),
                  ),
                  buildButton(
                    key: const ValueKey('selection-format-inlineCode'),
                    icon: FontAwesomeIcons.code,
                    label: S.current.toolPanel_inlineCode,
                    toolId: 'inlineCode',
                    active: marks.contains(MarkKind.inlineCode),
                    onPressed: () => _runFormat(
                      () => editor.toggleMark(MarkKind.inlineCode),
                    ),
                  ),
                  buildButton(
                    key: const ValueKey('selection-format-strikethrough'),
                    icon: FontAwesomeIcons.strikethrough,
                    label: S.current.toolPanel_strikethrough,
                    toolId: 'strikethrough',
                    active: marks.contains(MarkKind.lineThrough),
                    onPressed: () => _runFormat(
                      () => editor.toggleMark(MarkKind.lineThrough),
                    ),
                  ),
                  const ComposerToolbarDivider(height: 16),
                  buildButton(
                    key: const ValueKey('selection-format-link'),
                    icon: FontAwesomeIcons.link,
                    label: S.current.toolPanel_link,
                    toolId: 'link',
                    active: hasLink,
                    onPressed: onInsertLink,
                  ),
                  buildButton(
                    key: const ValueKey('selection-format-clearFormatting'),
                    icon: FontAwesomeIcons.eraser,
                    label: S.current.toolbar_clearFormatting,
                    toolId: 'clearFormatting',
                    active: false,
                    onPressed: () => _runFormat(editor.clearFormatting),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
