import 'package:fluxdo_render/editor.dart';

import '../uploads/markdown_insertion_anchor.dart'
    show computeSafeTextDiff, snapToUtf16Boundary;

/// 异步转换期间追踪原选区。目标块被删除、拆分或选中文字（含跨块中间块）被修改时失效，
/// 不把迟到内容插到用户的新光标，也不覆盖用户在等待期间修改的文字。
class InsertionBookmark {
  InsertionBookmark(this.editor, {EditorSelection? selection})
    : selection = selection ?? editor.selection {
    _capture();
    editor.addListener(_update);
  }
  final EditorState editor;
  EditorSelection? selection;
  Map<String, EditorBlock> _previous = {};
  List<String> _previousOrder = const [];
  bool valid = true;
  bool _disposed = false;

  void _capture() {
    _previous = {for (final block in editor.blocks) block.id: block};
    _previousOrder = [for (final block in editor.blocks) block.id];
  }

  void _update() {
    final selected = selection;
    if (!valid || selected == null) return;

    if (!selected.isCollapsed && !selected.isSingleBlock) {
      // 跨块选区全区间校验：覆盖区间内任何块（含全部中间块）增删、重排或修改均保守失效。
      final oldBaseIdx = _previousOrder.indexOf(selected.base.blockId);
      final oldExtentIdx = _previousOrder.indexOf(selected.extent.blockId);
      final newBaseIdx = editor.indexOfBlock(selected.base.blockId);
      final newExtentIdx = editor.indexOfBlock(selected.extent.blockId);
      if (oldBaseIdx < 0 ||
          oldExtentIdx < 0 ||
          newBaseIdx < 0 ||
          newExtentIdx < 0) {
        valid = false;
        _capture();
        return;
      }
      final oldFrom = oldBaseIdx < oldExtentIdx ? oldBaseIdx : oldExtentIdx;
      final oldTo = oldBaseIdx > oldExtentIdx ? oldBaseIdx : oldExtentIdx;
      final newFrom = newBaseIdx < newExtentIdx ? newBaseIdx : newExtentIdx;
      final newTo = newBaseIdx > newExtentIdx ? newBaseIdx : newExtentIdx;
      if (newTo - newFrom != oldTo - oldFrom) {
        valid = false;
        _capture();
        return;
      }
      for (var i = 0; i <= oldTo - oldFrom; i++) {
        final expectedId = _previousOrder[oldFrom + i];
        final nextBlock = editor.blocks[newFrom + i];
        if (nextBlock.id != expectedId || nextBlock != _previous[expectedId]) {
          valid = false;
          _capture();
          return;
        }
      }
      _capture();
      return;
    }

    EditorPosition? map(EditorPosition pos) {
      final index = editor.indexOfBlock(pos.blockId);
      if (index < 0) return null;
      final old = _previous[pos.blockId];
      final next = editor.blocks[index];
      if (old == next) return pos;
      if (old is! TextBlock || next is! TextBlock) return null;
      final a = old.content.text;
      final b = next.content.text;
      if (a == b) return pos;
      final diff = computeSafeTextDiff(a, b);
      // 块拆分检测：原块尾部截短且紧随其后出现先前不存在的新块时，
      // 落于被拆出后缀区间（含段尾 pos.offset == diff.oldEnd）的书签必须失效。
      final tailTruncated =
          diff.oldEnd == a.length &&
          diff.newEnd < diff.oldEnd &&
          diff.start < diff.oldEnd;
      final hasNewNextBlock =
          index + 1 < editor.blocks.length &&
          !_previous.containsKey(editor.blocks[index + 1].id);
      if (tailTruncated && hasNewNextBlock && pos.offset > diff.start) {
        return null;
      }
      if (!selected.isCollapsed && selected.isSingleBlock) {
        final from = selected.base.offset < selected.extent.offset
            ? selected.base.offset
            : selected.extent.offset;
        final to = selected.base.offset > selected.extent.offset
            ? selected.base.offset
            : selected.extent.offset;
        if (diff.start < to && diff.oldEnd > from) return null;
      }
      if (pos.offset <= diff.start) return pos;
      if (pos.offset < diff.oldEnd) return null;
      final mapped = snapToUtf16Boundary(
        b,
        pos.offset + diff.newEnd - diff.oldEnd,
      );
      return pos.copyWith(offset: mapped);
    }

    final base = map(selected.base);
    final extent = map(selected.extent);
    valid = base != null && extent != null;
    if (valid) selection = EditorSelection(base: base!, extent: extent!);
    _capture();
  }

  void moveTo(EditorSelection? value) {
    selection = value;
    valid = value != null;
    _capture();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    editor.removeListener(_update);
  }
}
