import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/search_filter.dart';
import 'package:fluxdo/models/search_result.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/user_content_search_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Search extends Fake implements DiscourseService {
  final queries = <(String, int)>[];
  final pending = <Completer<SearchResult>>[];

  @override
  Future<SearchResult> search({
    required String query,
    int page = 1,
    String? typeFilter,
  }) {
    queries.add((query, page));
    final request = Completer<SearchResult>();
    pending.add(request);
    return request.future;
  }
}

SearchResult _result(int id, {bool hasMore = false}) => SearchResult.fromJson({
  'posts': [
    {'id': id, 'username': 'author', 'blurb': '结果 $id'},
  ],
  'grouped_search_result': {'more_full_page_results': hasMore},
});

void main() {
  final provider = userContentSearchProvider(SearchInType.bookmarks);
  late ProviderContainer container;
  late UserContentSearchNotifier search;
  late _Search service;
  UserContentSearchState current() => container.read(provider);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    service = _Search();
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          await SharedPreferences.getInstance(),
        ),
        discourseServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    search = container.read(provider.notifier)..enterSearchMode();
  });

  test('首次输入后直接应用筛选，清空保留条件，重搜同词忽略旧请求', () async {
    search.updateQuery('  Dart  ');
    expect(service.queries, isEmpty);
    final first = search.applyFilter(
      const SearchFilter(status: SearchStatus.open),
    );
    expect(service.queries.single, ('Dart in:bookmarks status:open', 1));
    search.updateQuery('');
    expect(current().query, isEmpty);
    expect(current().isLoading, isFalse);
    expect(current().filter.status, SearchStatus.open);
    final second = search.search('Dart');
    service.pending.last.complete(_result(2));
    await second;
    service.pending.first.complete(_result(1));
    await first;
    expect(current().results.single.id, 2);
  });

  test('退出并重新进入后忽略迟到的首屏错误，旧输入也不会随筛选提交', () async {
    final first = search.search('旧词');
    search.exitSearchMode();
    search.enterSearchMode();
    await search.applyFilter(const SearchFilter(tags: ['dart']));
    expect(service.queries, hasLength(1));
    final second = search.search('新词');
    service.pending.first.completeError(StateError('旧请求失败'));
    await first;
    expect(current().error, isNull);
    expect(current().isLoading, isTrue);
    service.pending.last.complete(_result(2));
    await second;
    expect(current().results.single.id, 2);
  });

  for (final fail in [false, true]) {
    test('编辑时翻页沿用已提交的词，应用筛选后忽略旧分页的${fail ? '错误' : '结果'}', () async {
      final first = search.search('甲');
      service.pending.single.complete(_result(1, hasMore: true));
      await first;
      search.updateQuery('乙');
      final page = search.loadMore();
      expect(service.queries.last, ('甲 in:bookmarks', 2));
      final newQuery = search.applyFilter(const SearchFilter(tags: ['dart']));
      expect(service.queries.last, ('乙 in:bookmarks tags:dart', 1));
      service.pending.last.complete(_result(3, hasMore: true));
      await newQuery;
      if (fail) {
        service.pending[1].completeError(StateError('旧分页失败'));
      } else {
        service.pending[1].complete(_result(2));
      }
      await page;
      expect(current().page, 1);
      expect(current().results.single.id, 3);
      expect(current().error, isNull);
      expect(current().isLoadMoreFailed, isFalse);
      final next = search.loadMore();
      expect(service.queries.last, ('乙 in:bookmarks tags:dart', 2));
      service.pending.last.complete(_result(4));
      await next;
      expect(current().results.map((post) => post.id), [3, 4]);
    });
  }
}
