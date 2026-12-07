import 'package:flutter/widgets.dart';

bool _isHighSurrogate(int codeUnit) =>
    codeUnit >= 0xD800 && codeUnit <= 0xDBFF;
bool _isLowSurrogate(int codeUnit) =>
    codeUnit >= 0xDC00 && codeUnit <= 0xDFFF;

/// 判断 [offset] 是否落在 [text] 的 UTF-16 代理对中间。
bool isInsideSurrogatePair(String text, int offset) =>
    offset > 0 &&
    offset < text.length &&
    _isHighSurrogate(text.codeUnitAt(offset - 1)) &&
    _isLowSurrogate(text.codeUnitAt(offset));

/// 将 [offset] 收敛到 [text] 的合法 UTF-16 码点边界，避免劈断 Emoji 等增补字符。
int snapToUtf16Boundary(
  String text,
  int offset, {
  bool preferForward = false,
}) {
  final clamped = offset.clamp(0, text.length);
  if (!isInsideSurrogatePair(text, clamped)) return clamped;
  return preferForward ? clamped + 1 : clamped - 1;
}

/// 计算 [oldText] 到 [newText] 的最小变更区间，并将起止点对齐到 UTF-16 代理对边界。
({int start, int oldEnd, int newEnd}) computeSafeTextDiff(
  String oldText,
  String newText,
) {
  var start = 0;
  while (start < oldText.length &&
      start < newText.length &&
      oldText.codeUnitAt(start) == newText.codeUnitAt(start)) {
    start++;
  }
  var oldEnd = oldText.length;
  var newEnd = newText.length;
  while (oldEnd > start &&
      newEnd > start &&
      oldText.codeUnitAt(oldEnd - 1) == newText.codeUnitAt(newEnd - 1)) {
    oldEnd--;
    newEnd--;
  }
  while (start > 0 &&
      (isInsideSurrogatePair(oldText, start) ||
          isInsideSurrogatePair(newText, start))) {
    start--;
  }
  while ((oldEnd < oldText.length && isInsideSurrogatePair(oldText, oldEnd)) ||
      (newEnd < newText.length && isInsideSurrogatePair(newText, newEnd))) {
    if (oldEnd < oldText.length) oldEnd++;
    if (newEnd < newText.length) newEnd++;
  }
  return (start: start, oldEnd: oldEnd, newEnd: newEnd);
}

/// 上传插入点不写入正文；同位置的任务按创建顺序排列。
class MarkdownInsertionAnchor {
  MarkdownInsertionAnchor._(this.offset, this.order);
  int offset;
  final int order;
}

/// 跨弹窗异步期间追踪的源码选区锚点。
///
/// 外部编辑或异步上传发生在原选区两侧时自动平移起止偏移；
/// 若修改命中原选区内部，则置 [rangeDirty] 防止返回后覆写他人新内容。
class MarkdownSelectionRangeAnchor {
  MarkdownSelectionRangeAnchor._(this.start, this.end);
  int start;
  int end;
  bool rangeDirty = false;
}

class MarkdownInsertionAnchors {
  MarkdownInsertionAnchors(this.controller) : _text = controller.text {
    controller.addListener(_onChanged);
  }

  final TextEditingController controller;
  final List<MarkdownInsertionAnchor> _anchors = [];
  final List<MarkdownSelectionRangeAnchor> _rangeAnchors = [];
  String _text;
  int _order = 0;
  bool _inserting = false;
  bool _disposed = false;

  /// 正文监听器可据此跳过仅针对键入的自动续行。
  bool get isInserting => _inserting;

  MarkdownInsertionAnchor capture() {
    final selection = controller.selection;
    final anchor = MarkdownInsertionAnchor._(
      selection.isValid ? selection.start : controller.text.length,
      _order++,
    );
    _anchors.add(anchor);
    return anchor;
  }

  MarkdownInsertionAnchor fork(MarkdownInsertionAnchor source) {
    final anchor = MarkdownInsertionAnchor._(source.offset, _order++);
    _anchors.add(anchor);
    return anchor;
  }

  void release(MarkdownInsertionAnchor anchor) => _anchors.remove(anchor);

  /// 捕获当前选区区间，用于跨弹窗异步编辑后的安全替换。
  MarkdownSelectionRangeAnchor captureRange() {
    _onChanged();
    final selection = controller.selection;
    final start = selection.isValid
        ? snapToUtf16Boundary(controller.text, selection.start)
        : controller.text.length;
    final end = selection.isValid
        ? snapToUtf16Boundary(controller.text, selection.end)
        : start;
    final range = MarkdownSelectionRangeAnchor._(start, end);
    _rangeAnchors.add(range);
    return range;
  }

  void releaseRange(MarkdownSelectionRangeAnchor range) =>
      _rangeAnchors.remove(range);

  void _shiftRangeForEdit(
    MarkdownSelectionRangeAnchor range,
    String nextText, {
    required int editStart,
    required int oldEnd,
    required int newEnd,
  }) {
    final delta = newEnd - oldEnd;
    if (range.start < range.end) {
      final hitsInterior =
          (editStart < range.end && oldEnd > range.start) ||
          (editStart > range.start && editStart < range.end);
      if (hitsInterior) {
        range.rangeDirty = true;
      }
    } else if (editStart < range.start && oldEnd > range.start) {
      range.rangeDirty = true;
    }

    if (oldEnd <= range.start) {
      range.start += delta;
      range.end += delta;
    } else if (editStart < range.end) {
      if (range.start > editStart) {
        range.start = range.start >= oldEnd ? range.start + delta : editStart;
      }
      if (range.end > editStart) {
        range.end = range.end >= oldEnd ? range.end + delta : editStart;
      }
    }

    range.start = snapToUtf16Boundary(nextText, range.start);
    range.end = snapToUtf16Boundary(nextText, range.end);
    if (range.end < range.start) {
      range.end = range.start;
    }
  }

  /// 按当前平移后的锚点安全替换正文。
  ///
  /// 若原选区已被外部修改（[MarkdownSelectionRangeAnchor.rangeDirty]），
  /// 退化为在锚点起点处纯插入，避免覆盖并发写入的新文本。
  bool replaceRange(
    MarkdownSelectionRangeAnchor range,
    String replacement, {
    TextSelection Function(int start, int length)? selectionBuilder,
  }) {
    if (_disposed || !_rangeAnchors.contains(range)) return false;
    _onChanged();
    final text = controller.text;
    final start = snapToUtf16Boundary(text, range.start);
    final end = range.rangeDirty
        ? start
        : snapToUtf16Boundary(text, range.end);
    final newText = text.replaceRange(start, end, replacement);
    final nextSelection = selectionBuilder != null
        ? selectionBuilder(start, replacement.length)
        : TextSelection.collapsed(offset: start + replacement.length);
    releaseRange(range);
    controller.value = TextEditingValue(
      text: newText,
      selection: nextSelection,
    );
    return true;
  }

  void _onChanged() {
    if (_disposed || _inserting) return;
    final next = controller.text;
    if (_text == next) return;
    final diff = computeSafeTextDiff(_text, next);
    for (final anchor in _anchors) {
      if (anchor.offset > diff.start) {
        anchor.offset = anchor.offset >= diff.oldEnd
            ? anchor.offset + diff.newEnd - diff.oldEnd
            : diff.start;
      }
      anchor.offset = snapToUtf16Boundary(next, anchor.offset);
    }
    for (final range in _rangeAnchors) {
      _shiftRangeForEdit(
        range,
        next,
        editStart: diff.start,
        oldEnd: diff.oldEnd,
        newEnd: diff.newEnd,
      );
    }
    _text = next;
  }

  /// 保留用户当前选区和输入法组合区；从不请求焦点。
  void insertBlock(MarkdownInsertionAnchor anchor, String markdown) {
    if (_disposed || !_anchors.contains(anchor)) return;
    _onChanged();
    final value = controller.value;
    final offset = snapToUtf16Boundary(value.text, anchor.offset);
    final prefix = offset > 0 && value.text[offset - 1] != '\n' ? '\n' : '';
    final insertion = '$prefix$markdown\n';
    TextSelection shiftSelection(TextSelection sel) {
      if (!sel.isValid) return sel;
      if (sel.isCollapsed) {
        final pos = sel.baseOffset > offset
            ? sel.baseOffset + insertion.length
            : sel.baseOffset;
        return sel.copyWith(baseOffset: pos, extentOffset: pos);
      }
      // 非折叠选区起点与锚点重合（或整体在锚点右侧）时双端同移，
      // 避免把新插入的块卷入用户待替换选区。
      if (sel.start >= offset) {
        return sel.copyWith(
          baseOffset: sel.baseOffset + insertion.length,
          extentOffset: sel.extentOffset + insertion.length,
        );
      }
      if (sel.end <= offset) return sel;
      return sel.copyWith(
        baseOffset: sel.baseOffset > offset
            ? sel.baseOffset + insertion.length
            : sel.baseOffset,
        extentOffset: sel.extentOffset > offset
            ? sel.extentOffset + insertion.length
            : sel.extentOffset,
      );
    }

    for (final other in _anchors) {
      if (other.offset > offset ||
          (other.offset == offset && other.order > anchor.order)) {
        other.offset += insertion.length;
      }
    }
    release(anchor);
    _text = value.text.replaceRange(offset, offset, insertion);
    for (final range in _rangeAnchors) {
      _shiftRangeForEdit(
        range,
        _text,
        editStart: offset,
        oldEnd: offset,
        newEnd: offset + insertion.length,
      );
    }
    _inserting = true;
    try {
      controller.value = value.copyWith(
        text: _text,
        selection: shiftSelection(value.selection),
        composing: value.composing.isValid
            ? (offset > value.composing.start && offset < value.composing.end
                  ? TextRange.empty
                  : TextRange(
                      start: value.composing.start >= offset
                          ? value.composing.start + insertion.length
                          : value.composing.start,
                      end:
                          value.composing.end > offset ||
                              value.composing.start >= offset
                          ? value.composing.end + insertion.length
                          : value.composing.end,
                    ))
            : value.composing,
      );
    } finally {
      _inserting = false;
      // 其他正文监听器可能同步执行自动排版。
      _onChanged();
    }
  }

  void dispose() {
    _disposed = true;
    controller.removeListener(_onChanged);
    _anchors.clear();
    _rangeAnchors.clear();
  }
}
