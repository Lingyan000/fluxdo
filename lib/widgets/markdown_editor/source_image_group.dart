import 'package:flutter/services.dart';

import 'uploads/markdown_insertion_anchor.dart';

String imageGroupOpening({required bool carousel}) =>
    carousel ? '[grid mode=carousel]' : '[grid]';

final _grid = RegExp(
  r'\[grid(?:\s+[^\]]+)?\][\s\S]*?\[/grid\]',
  caseSensitive: false,
);
final _image = RegExp(r'!\[[^\]]*\]\([^)]+\)');
final _mode = RegExp(
  r'''\s+mode=(?:"[^"]*"|'[^']*'|[^\s\]]+)''',
  caseSensitive: false,
);

/// 仅处理命中选区的图片组或相邻的连续图片，不能把两段图片之间的正文卷进去。
/// 返回 null 表示没有可用的图片组，原值表示已是要求的布局。
TextEditingValue? sourceImageGroup(
  TextEditingValue value, {
  required bool carousel,
}) {
  final text = value.text;
  final sel = value.selection.isValid
      ? value.selection
      : TextSelection.collapsed(offset: text.length);
  TextEditingValue change(int start, int end, String replacement) =>
      TextEditingValue(
        text: text.replaceRange(start, end, replacement),
        selection: TextSelection.collapsed(offset: start + replacement.length),
      );
  final opening = imageGroupOpening(carousel: carousel);
  final grids = _grid.allMatches(text).toList();
  for (final grid in grids) {
    if (sel.start >= grid.start && sel.end <= grid.end) {
      final raw = grid[0]!;
      final tag = raw.substring(0, raw.indexOf(']'));
      final updated =
          tag.replaceFirst(_mode, '') + opening.substring('[grid'.length);
      if (updated == '$tag]') return value;
      return change(
        grid.start,
        grid.end,
        updated + raw.substring(tag.length + 1),
      );
    }
  }
  final matches = _image
      .allMatches(text)
      .where(
        (m) =>
            (sel.isCollapsed || (sel.start <= m.start && sel.end >= m.end)) &&
            !grids.any((g) => g.start <= m.start && g.end >= m.end),
      )
      .toList();
  if (matches.length < 2) return null;
  var first = 0;
  for (var i = 1; i <= matches.length; i++) {
    if (i < matches.length &&
        text.substring(matches[i - 1].end, matches[i].start).trim().isEmpty) {
      continue;
    }
    final start = matches[first].start, end = matches[i - 1].end;
    final adjacent = sel.start < start
        ? text.substring(sel.start, start).trim().isEmpty
        : sel.start > end
        ? text.substring(end, sel.start).trim().isEmpty
        : true;
    if (i - first >= 2 &&
        (sel.isCollapsed ? adjacent : first == 0 && i == matches.length)) {
      final prefix = start > 0 && text[start - 1] != '\n' ? '\n' : '';
      final suffix = end < text.length && text[end] != '\n' ? '\n' : '';
      return change(
        start,
        end,
        '$prefix$opening\n${text.substring(start, end)}\n[/grid]$suffix',
      );
    }
    first = i;
  }
  return null;
}

/// 上传仍逐张交付。只有整批成功且用户没有改动这一段时才加上图片组标记。
class SourceImageBatch {
  SourceImageBatch(
    this.anchors,
    MarkdownInsertionAnchor origin,
    int count,
    this.opening,
  ) : start = anchors.fork(origin),
      images = List.generate(count, (_) => anchors.fork(origin)),
      end = anchors.fork(origin),
      _results = List.filled(count, null);

  final MarkdownInsertionAnchors anchors;
  final List<MarkdownInsertionAnchor> images;
  final MarkdownInsertionAnchor start, end;
  final String opening;
  final List<String?> _results;

  void delivered(int index, String markdown) {
    _results[index] = markdown;
    if (_results.contains(null)) return;
    final text = anchors.controller.text;
    final body = text
        .substring(start.offset, end.offset)
        .trim()
        .replaceAll(RegExp(r'\n+'), '\n');
    if (body == _results.join('\n')) {
      anchors.insertBlock(end, '[/grid]');
      anchors.insertBlock(start, opening);
    }
    _releaseBounds();
  }

  void release(int index) {
    anchors.release(images[index]);
    if (_results[index] == null) _releaseBounds();
  }

  void _releaseBounds() {
    anchors.release(start);
    anchors.release(end);
  }
}
