import 'package:flutter/services.dart';

import '../providers/search_settings_provider.dart';

/// 只处理独立的查询词，保留引号内的原文和网址、邮箱中的特殊字符。
enum SearchOperator {
  author('@'),
  category('#'),
  tag('tags:'),
  scope('in:'),
  status('status:'),
  order('order:');

  const SearchOperator(this.prefix);
  final String prefix;

  static SearchOperator? of(String word) {
    final lower = word.toLowerCase();
    if (lower.startsWith('tag:')) return tag;
    for (final op in values) {
      if (lower.startsWith(op.prefix)) return op;
    }
    return null;
  }
}

final _words = RegExp(r'"[^"]*(?:"|$)|\S+');

/// 当前光标所在的条件。位置按 TextEditingValue 的 UTF-16 偏移量计算。
class SearchToken {
  const SearchToken._(this.op, this.term, this.range);

  final SearchOperator op;
  final String term;
  final TextRange range;

  static SearchToken? atCursor(TextEditingValue value) {
    final selection = value.selection;
    if (!selection.isCollapsed ||
        !selection.isValid ||
        !value.composing.isCollapsed) {
      return null;
    }
    for (final word in _words.allMatches(value.text)) {
      if (selection.end <= word.start) break;
      if (selection.end > word.end) continue;
      final text = word[0]!;
      final op = SearchOperator.of(text);
      if (op == null) return null;
      final length = text.toLowerCase().startsWith('tag:')
          ? 4
          : op.prefix.length;
      if (selection.end < word.start + length) return null;
      // 多标签查询只补全正在输入的最后一个标签。
      final separator = op == SearchOperator.tag
          ? text.lastIndexOf(RegExp('[+,]'))
          : -1;
      final start = separator < 0 ? 0 : separator + 1;
      if (selection.end < word.start + start) return null;
      final term = text.substring(start == 0 ? length : start);
      return SearchToken._(
        op,
        term,
        TextRange(start: word.start + start, end: word.end),
      );
    }
    return null;
  }

  static TextEditingValue insert(TextEditingValue value, SearchOperator op) {
    final token = atCursor(value);
    final text = value.text;
    final selection = value.selection;
    var start = selection.isValid ? selection.start : text.length;
    var end = selection.isValid ? selection.end : start;
    if (token != null &&
        token.term.isEmpty &&
        text.startsWith(token.op.prefix, token.range.start)) {
      start = token.range.start;
      end = token.range.end;
    } else if (selection.isCollapsed) {
      // 光标在普通词中时不拆开原词。
      for (final word in _words.allMatches(text)) {
        if (start > word.start && start < word.end) {
          start = end = word.end;
          break;
        }
      }
    }
    final before = text.substring(0, start);
    final after = text.substring(end);
    final left = before == before.trimRight() && before.isNotEmpty
        ? '$before '
        : before;
    final right = after == after.trimLeft() && after.isNotEmpty
        ? ' $after'
        : after;
    return TextEditingValue(
      text: '$left${op.prefix}$right',
      selection: TextSelection.collapsed(
        offset: left.length + op.prefix.length,
      ),
    );
  }

  TextEditingValue complete(String text, String suggestion) {
    final replacement =
        op == SearchOperator.tag &&
            range.start > 0 &&
            RegExp('[+,]').hasMatch(text[range.start - 1])
        ? suggestion.substring(op.prefix.length)
        : suggestion;
    final suffix = range.textAfter(text);
    return TextEditingValue(
      text:
          '${range.textBefore(text)}$replacement${suffix.isEmpty ? ' ' : suffix}',
      selection: TextSelection.collapsed(
        offset: range.start + replacement.length + 1,
      ),
    );
  }
}

/// 排序通过工具栏管理。提取完整的 order: 词，避免误删普通文本或截断 latest_topic。
class SearchQuery {
  SearchQuery(this.text);

  final String text;
  static final _orders = {
    for (final order in SearchSortOrder.values)
      'order:${order.value ?? order.name}': order,
  };

  Iterable<String> get _terms =>
      _words.allMatches(text).map((m) => m[0]!.toLowerCase());

  SearchSortOrder? get order =>
      _terms.map((term) => _orders[term]).nonNulls.lastOrNull;

  String get withoutOrder => text.replaceAllMapped(_words, (word) {
    return _orders.containsKey(word[0]!.toLowerCase()) ? '' : word[0]!;
  }).trim();

  /// 用户查询不接受帖子筛选条件。仅输入作者条件时，按用户名继续查找。
  String get userTerm {
    final names = <String>[];
    String? author;
    for (final match in _words.allMatches(text)) {
      final word = match[0]!;
      final op = SearchOperator.of(word);
      if (op == null) {
        names.add(word.replaceAll('"', ''));
      } else if (op == SearchOperator.author) {
        author = word.substring(op.prefix.length);
      }
    }
    return names.isEmpty ? author ?? '' : names.join(' ').trim();
  }

  bool get titleOnly => _terms.contains('in:title');
  bool get repliesOnly => _terms.contains('in:replies');
  bool get hasKeyword => _terms.any((term) => SearchOperator.of(term) == null);
  bool get needsKeyword => withoutOrder.isEmpty || (titleOnly && !hasKeyword);

  /// 让未填完的快捷条件回到编辑状态，避免把裸前缀记入历史。
  int? get incompleteOffset {
    for (final word in _words.allMatches(text)) {
      final term = word[0]!.toLowerCase();
      if (SearchOperator.of(term)?.prefix == term || term == 'tag:') {
        return word.end;
      }
    }
    return null;
  }

  String withFilters(String filterQuery) {
    final existing = _terms.toSet();
    return [
      withoutOrder,
      for (final filter in filterQuery.split(' '))
        if (filter.isNotEmpty && !existing.contains(filter.toLowerCase()))
          filter,
    ].join(' ').trim();
  }
}
