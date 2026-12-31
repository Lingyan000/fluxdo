import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/providers/search_settings_provider.dart';
import 'package:fluxdo/utils/search_query.dart';

TextEditingValue _atEnd(String text) => TextEditingValue(
  text: text,
  selection: TextSelection.collapsed(offset: text.length),
);

void main() {
  test('邮箱、链接、引号内的短语和非折叠选区不触发条件联想', () {
    for (final text in [
      'me@demo.com',
      'https://linux.do/t/topic/1#part',
      '"flutter @al',
      '"flutter @al"',
    ]) {
      expect(SearchToken.atCursor(_atEnd(text)), isNull);
    }
    expect(
      SearchToken.atCursor(
        const TextEditingValue(
          text: '@alice',
          selection: TextSelection(baseOffset: 1, extentOffset: 3),
        ),
      ),
      isNull,
    );
  });

  test('补全多标签不破坏相交和并集语法', () {
    for (final prefix in ['tags:dart+', 'tags:dart,']) {
      final value = _atEnd('路径 ${prefix}fl');
      final token = SearchToken.atCursor(value)!;
      expect(token.term, 'fl');
      expect(
        token.complete(value.text, 'tags:flutter'),
        _atEnd('路径 ${prefix}flutter '),
      );
    }
  });

  test('只提取独立排序词，面板条件与输入条件相同时只发送一次', () {
    final query = SearchQuery(
      'preorder:likes "order:views" #dev order:latest_topic',
    );
    expect(query.order, SearchSortOrder.latestTopic);
    expect(query.withoutOrder, 'preorder:likes "order:views" #dev');
    expect(
      query.withFilters('#dev tags:flutter'),
      'preorder:likes "order:views" #dev tags:flutter',
    );
    expect(SearchQuery('dart @ #dev').incompleteOffset, 6);
    expect(SearchQuery('dart @alice #dev').incompleteOffset, isNull);
  });

  test('补查用户只传关键词或作者名，排除帖子专用的条件', () {
    expect(SearchQuery('"Anna Yu" @bob #dev order:likes').userTerm, 'Anna Yu');
    expect(SearchQuery('@Alice in:title').userTerm, 'Alice');
    expect(SearchQuery('tags:dart status:open').userTerm, isEmpty);
  });

  test('插入条件不拆开光标所在关键词，也不丢掉后面已有条件', () {
    const value = TextEditingValue(
      text: '📱 Flutter #dev',
      selection: TextSelection.collapsed(offset: 5),
    );
    final next = SearchToken.insert(value, SearchOperator.author);
    expect(next.text, '📱 Flutter @ #dev');
    expect(next.selection.extentOffset, '📱 Flutter @'.length);
    expect(
      SearchToken.insert(next, SearchOperator.scope).text,
      '📱 Flutter in: #dev',
    );
  });
}
