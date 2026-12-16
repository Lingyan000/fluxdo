import 'package:flutter/services.dart';

const _marker = r'[-+*]|\d{1,9}[.)]';
const _indent = r'^([ \t]*(?:>[ \t]*)*)';
final _task = RegExp(
  '$_indent($_marker)'
  r'[ \t]+\[([ xX]?)\](?!\(|\[)[ \t]?',
);
final _bullet = RegExp(
  '$_indent(?:($_marker)'
  r'[ \t]+)?',
);
final _quotePrefix = RegExp(r'(?: {0,3}>[ \t]?)*');
final _fenceLine = RegExp(r' {0,3}(`{3,}|~{3,})(.*)');

/// 只检查目标行之前的围栏。退出引用会隐式结束该层引用里的代码块。
bool insideCodeFence(String text, int before) {
  if (before == 0 || (!text.contains('```') && !text.contains('~~~'))) {
    return false;
  }
  String? fence;
  var fenceDepth = 0;
  var start = 0;
  while (start <= before) {
    final quote = _quotePrefix.matchAsPrefix(text, start)!;
    final depth = '>'.allMatches(quote[0]!).length;
    if (depth < fenceDepth) fence = null;
    if (start == before) break;
    final line = _fenceLine.matchAsPrefix(text, quote.end);
    if (line != null) {
      final marker = line[1]!;
      final info = line[2]!;
      if (fence == null) {
        if (marker.startsWith('~') || !info.contains('`')) {
          fence = marker;
          fenceDepth = depth;
        }
      } else if (depth == fenceDepth &&
          marker.startsWith(fence) &&
          info.trim().isEmpty) {
        fence = null;
      }
    }
    final newline = text.indexOf('\n', start);
    if (newline < 0) break;
    start = newline + 1;
  }
  return fence != null;
}

/// 跳过上一项下的缩进行，遇到外层列表或不同的引用时停止。
bool _hasPreviousItem(String text, int lineStart, Match current) {
  final indent = current[1]!;
  var end = lineStart - 1;
  while (end >= 0) {
    final start = end == 0 ? 0 : text.lastIndexOf('\n', end - 1) + 1;
    final line = text.substring(start, end);
    if (line.trim().isNotEmpty) {
      final previous = _bullet.firstMatch(line)!;
      final prefix = previous[1]!;
      if (prefix == indent) return previous[2] == current[2];
      if (!prefix.startsWith(indent) || prefix.contains('>', indent.length)) {
        return false;
      }
    }
    end = start - 1;
  }
  return false;
}

/// 无序清单首项退格先去掉复选框，后续同级项一次去掉任务前缀。
/// 表情面板的退格直接改控制器，和系统键盘共用这里的判定。
TextEditingValue? deleteSourceTaskPrefix(
  TextEditingValue value, {
  bool forward = false,
}) {
  final text = value.text;
  final selection = value.selection;
  if (!selection.isValid || !value.composing.isCollapsed) return null;
  var start = selection.start;
  var end = selection.end;
  if (selection.isCollapsed) {
    if (forward) {
      end++;
    } else {
      start--;
    }
  }
  if (start < 0 || end > text.length || text[start] == '\n') return null;
  final lineStart = start == 0 ? 0 : text.lastIndexOf('\n', start - 1) + 1;
  final newline = text.indexOf('\n', start);
  final lineEnd = newline < 0 ? text.length : newline;
  if (end > lineEnd) return null;
  final line = text.substring(lineStart, lineEnd);
  final task = _task.firstMatch(line);
  final bullet = _bullet.firstMatch(line)!;
  final backward = selection.isCollapsed && !forward;
  final unordered = bullet[2]?.length == 1;
  final markerEnd = lineStart + bullet.end;
  if (task == null && !(backward && unordered && end == markerEnd)) {
    return null;
  }
  var prefixStart = lineStart + bullet[1]!.length;
  final prefixEnd = task == null ? markerEnd : lineStart + task.end;
  if (start < prefixStart ||
      start >= prefixEnd ||
      insideCodeFence(text, lineStart)) {
    return null;
  }
  if (backward &&
      unordered &&
      start >= markerEnd &&
      !_hasPreviousItem(text, lineStart, bullet)) {
    prefixStart = markerEnd;
  }
  return TextEditingValue(
    text: text.replaceRange(prefixStart, end > prefixEnd ? end : prefixEnd, ''),
    selection: TextSelection.collapsed(offset: prefixStart),
  );
}

/// 只接管任务前缀删除和单个换行。粘贴、输入法组字和代码围栏保持原文。
class SourceTaskFormatter extends TextInputFormatter {
  const SourceTaskFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final selection = oldValue.selection;
    if (!selection.isValid ||
        !newValue.selection.isValid ||
        !newValue.composing.isCollapsed ||
        !oldValue.composing.isCollapsed ||
        !newValue.selection.isCollapsed) {
      return newValue;
    }
    final removed = oldValue.text.length - newValue.text.length;
    if (removed > 0) {
      final start = newValue.selection.extentOffset;
      final forward = start == selection.start;
      final deleting = selection.isCollapsed
          ? removed == 1 && (forward || start + 1 == selection.start)
          : forward && start + removed == selection.end;
      if (!deleting || start + removed > oldValue.text.length) return newValue;
      final task = deleteSourceTaskPrefix(oldValue, forward: forward);
      if (task != null &&
          oldValue.text.replaceRange(start, start + removed, '') ==
              newValue.text) {
        return task;
      }
      return newValue;
    }
    final offset = selection.extentOffset;
    if (!selection.isCollapsed ||
        newValue.selection.extentOffset != offset + 1 ||
        newValue.text.length != oldValue.text.length + 1 ||
        newValue.text[offset] != '\n') {
      return newValue;
    }
    final start = offset == 0
        ? 0
        : oldValue.text.lastIndexOf('\n', offset - 1) + 1;
    final line = oldValue.text.substring(start, offset);
    final match = _task.firstMatch(line);
    if (match == null ||
        newValue.text != oldValue.text.replaceRange(offset, offset, '\n')) {
      return newValue;
    }
    if (insideCodeFence(oldValue.text, start)) return newValue;
    if (line.substring(match.end).trim().isEmpty &&
        (offset == oldValue.text.length || oldValue.text[offset] == '\n')) {
      return TextEditingValue(
        text: oldValue.text.replaceRange(start, offset, match[1]!),
        selection: TextSelection.collapsed(offset: start + match[1]!.length),
      );
    }
    final bullet = match[2]!;
    final number = int.tryParse(bullet.substring(0, bullet.length - 1));
    final next = number == null
        ? bullet
        : '${number + 1}${bullet[bullet.length - 1]}';
    final prefix = '${match[1]}$next [ ] ';
    return TextEditingValue(
      text: newValue.text.replaceRange(offset + 1, offset + 1, prefix),
      selection: TextSelection.collapsed(offset: offset + 1 + prefix.length),
    );
  }
}

enum SourceLineAction { checklist, markDone, indentList, outdentList }

TextEditingValue editSourceLines(
  TextEditingValue value,
  SourceLineAction action,
) {
  final text = value.text;
  final sel = value.selection.isValid
      ? value.selection
      : TextSelection.collapsed(offset: text.length);
  final start = sel.start == 0 ? 0 : text.lastIndexOf('\n', sel.start - 1) + 1;
  final end = text.indexOf('\n', sel.end > sel.start ? sel.end - 1 : sel.end);
  final stop = end < 0 ? text.length : end;
  final lines = text.substring(start, stop).split('\n');
  final remove = lines.every(_task.hasMatch);
  final check = lines.any(
    (line) => switch (_task.firstMatch(line)?[3]) {
      ' ' || '' => true,
      _ => false,
    },
  );
  int base = sel.baseOffset, extent = sel.extentOffset;
  var cursor = start;
  for (var i = 0; i < lines.length; i++) {
    final old = lines[i];
    final task = _task.firstMatch(old);
    final bullet = _bullet.firstMatch(old)!;
    final prefix = bullet[1]!;
    final line = switch (action) {
      SourceLineAction.indentList => '  $old',
      SourceLineAction.outdentList => old.replaceFirst(
        RegExp(r'^(?: {1,2}|\t)'),
        '',
      ),
      SourceLineAction.markDone =>
        task == null || task[3] == 'X'
            ? old
            : old.replaceFirst(RegExp(r'\[[ x]?\]'), check ? '[x]' : '[ ]'),
      SourceLineAction.checklist =>
        remove
            ? '${task![1]}${task[2]} ${old.substring(task.end)}'
            : task != null
            ? old
            : '${bullet[0]}${bullet[0] == prefix ? '- ' : ''}[ ] ${old.substring(bullet.end)}',
    };
    final delta = line.length - old.length;
    int adjust(int pos) => pos < cursor
        ? pos
        : pos + delta < cursor
        ? cursor
        : pos + delta;
    base = adjust(base);
    extent = adjust(extent);
    lines[i] = line;
    cursor += line.length + 1;
  }
  return TextEditingValue(
    text: text.replaceRange(start, stop, lines.join('\n')),
    selection: TextSelection(baseOffset: base, extentOffset: extent),
  );
}
