import 'dart:async';

import 'package:fluxdo_render/editor.dart';
import 'package:material_ui/material_ui.dart';

import '../ai_content_block.dart';
import '../composer_elements.dart';

/// 由编辑器提供需要弹框、上传或异步导入的操作。工具定义只持有回调，不持有页面实例。
class RichInsertions {
  const RichInsertions({
    required this.element,
    required this.aiContent,
    required this.callout,
    required this.poll,
    required this.encrypt,
    required this.media,
    required this.voice,
    required this.file,
    required this.template,
    required this.direction,
    required this.custom,
    required this.snippet,
  });

  final Future<void> Function(
    ComposerElement element, {
    EditorSelection? replaceSelection,
    bool splitBeforeInsert,
  })
  element;
  final Future<void> Function(
    String markdown, {
    EditorSelection? replaceSelection,
    bool splitBeforeInsert,
  })
  snippet;
  final Future<void> Function(AiContentBlock block) aiContent;
  final Future<void> Function() callout,
      poll,
      encrypt,
      voice,
      file,
      template,
      custom;
  final Future<void> Function({required bool isAudio}) media;
  final VoidCallback? direction;
}

/// 富文本工具的执行上下文：命令目标 + 需要宿主配合的动作。
class RichToolContext {
  const RichToolContext({
    required this.state,
    required this.onInsertLink,
    required this.onPickImage,
    required this.onToggleInlineSpoiler,
    required this.onSetHeading,
    required this.insertions,
  });

  final EditorState state;
  final RichInsertions insertions;

  /// 插入链接（要弹对话框，宿主实现）
  final FutureOr<void> Function() onInsertLink;

  /// 上传图片（要走文件选择 + 上传链路，宿主实现）
  final FutureOr<void> Function() onPickImage;

  /// 行内剧透（无选区时要插占位并整选，逻辑在宿主）
  final VoidCallback onToggleInlineSpoiler;

  /// 设置标题级别（null = 正文，1..6 = H1..H6）
  final ValueChanged<int?> onSetHeading;
}

/// 光标处的状态快照，驱动工具激活态显示。
///
/// 用不可变快照而不是直接读 [EditorState]，是为了让工具栏能做「签名相等
/// 则跳过重建」的优化（纯打字时签名不变，零重建）。
class RichToolSnapshot {
  const RichToolSnapshot({
    required this.marks,
    required this.headingLevel,
    required this.isListItem,
    required this.ordered,
    required this.inQuote,
  });

  factory RichToolSnapshot.fromEditor(EditorState editor) {
    final selection = editor.selection;
    final block = selection == null
        ? null
        : editor.textBlockById(selection.extent.blockId);
    return RichToolSnapshot(
      marks: richToolbarMarks(editor),
      headingLevel: block?.isHeading == true ? block!.headingLevel : 0,
      isListItem: block?.isListItem ?? false,
      ordered: block?.isListItem == true && block!.ordered,
      inQuote: (block?.quoteDepth ?? 0) > 0,
    );
  }

  final Set<MarkKind> marks;
  final int headingLevel;
  final bool isListItem;
  final bool ordered;
  final bool inQuote;

  bool has(MarkKind k) => marks.contains(k);
}

/// 单块与跨块选区只有完整覆盖才高亮；折叠光标沿用内核的 pending marks。
///
/// 在 IR 活跃块下，[EditorState.normalizedSelection] 处于源坐标系，须先经
/// [EditorState.toFoldedPosition] 折算回 L1 折叠坐标系后再对照权威 `marks` 判定。
Set<MarkKind> richToolbarMarks(EditorState state) {
  if (state.selection?.isCollapsed != false) {
    return state.effectiveMarksAtCaret();
  }
  final range = state.normalizedSelection();
  if (range == null) return const {};
  final foldedStart = state.toFoldedPosition(range.$1);
  final foldedEnd = state.toFoldedPosition(range.$2);
  final fromIdx = state.indexOfBlock(foldedStart.blockId);
  final toIdx = state.indexOfBlock(foldedEnd.blockId);
  if (fromIdx < 0 || toIdx < 0) return const {};
  final spans = <(EditableTextContent content, int start, int end)>[];
  for (var i = fromIdx; i <= toIdx; i++) {
    final block = state.blocks[i];
    if (block is! TextBlock) continue;
    final start = i == fromIdx
        ? foldedStart.offset.clamp(0, block.content.length)
        : 0;
    final end = i == toIdx
        ? foldedEnd.offset.clamp(0, block.content.length)
        : block.content.length;
    if (start < end) spans.add((block.content, start, end));
  }
  if (spans.isEmpty) return const {};
  return {
    for (final kind in MarkKind.values)
      if (kind != MarkKind.link &&
          spans.every((s) => s.$1.isRangeFullyMarked(s.$2, s.$3, kind)))
        kind,
  };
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
