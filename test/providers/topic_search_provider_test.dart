import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/search_result.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/topic_search_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Search extends Fake implements DiscourseService {
  final pages = <int>[];
  final requests = <Completer<SearchResult>>[];

  @override
  Future<SearchResult> search({
    required String query,
    int page = 1,
    String? typeFilter,
  }) {
    pages.add(page);
    final request = Completer<SearchResult>();
    requests.add(request);
    return request.future;
  }
}

SearchResult _results(List<int> numbers, {bool more = true}) =>
    SearchResult.fromJson({
      'posts': [
        for (final n in numbers) {'id': 100 + n, 'post_number': n},
      ],
      'grouped_search_result': {'more_full_page_results': more},
    });

void main() {
  final provider = topicSearchProvider(42);
  late ProviderContainer container;
  late TopicSearchNotifier search;
  late _Search service;
  TopicSearchState current() => container.read(provider);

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
    container.listen(provider, (_, _) {});
    search = container.read(provider.notifier)..enterSearchMode();
    final first = search.search('Flux');
    service.requests.single.complete(_results([31, 8]));
    await first;
  });

  test('沿搜索结果顺序逐条切换，跨页失败不跳，重试去重并止于末项', () async {
    expect(search.openResult(0, resultsOffset: 80), 31);
    expect(await search.stepResult(forward: false), isNull);
    expect(await search.stepResult(forward: true), 8);
    final first = search.stepResult(forward: true);
    expect(await search.stepResult(forward: true), isNull);
    service.requests.last.completeError(StateError('暂时离线'));
    expect(await first, isNull);
    expect(current().readingIndex, 1);
    expect(current().isLoadMoreFailed, isTrue);
    final retry = search.stepResult(forward: true);
    service.requests.last.complete(_results([8, 17], more: false));
    expect(await retry, 17);
    expect(current().readingIndex, 2);
    expect(await search.stepResult(forward: true), isNull);
    expect(service.pages, [1, 2, 2]);
    expect(await search.stepResult(forward: false), 8);
    search.enterSearchMode();
    expect(current().showingResults, isTrue);
    expect(current().resultsOffset, 80);
    expect(current().query, 'Flux');
    search.exitSearchMode();
    expect(current().query, isEmpty);
    expect(current().resultsOffset, 0);
  });

  test('跨页等待中返回列表仍保留加载结果，不再跳转或覆盖重新选择的楼层', () async {
    search.openResult(1);
    final step = search.stepResult(forward: true);
    search.enterSearchMode();
    search.openResult(1, resultsOffset: 42);
    service.requests.last.complete(_results([18]));
    expect(await step, isNull);
    expect(current().readingIndex, 1);
    expect(current().resultsOffset, 42);
    expect(current().results, hasLength(3));
  });

  test('关闭后旧分页返回不再恢复搜索或触发定位', () async {
    search.openResult(1);
    final step = search.stepResult(forward: true);
    search.exitSearchMode();
    service.requests.last.complete(_results([9]));
    expect(await step, isNull);
    expect(current().isSearchMode, isFalse);
    expect(current().results, isEmpty);
  });

  test('服务器末页仍标记更多时也不会请求第 11 页', () async {
    search.openResult(1);
    for (var page = 2; page <= SearchResult.pageLimit; page++) {
      final step = search.stepResult(forward: true);
      service.requests.last.complete(_results([100 + page]));
      expect(await step, 100 + page);
    }
    expect(current().hasMore, isFalse);
    expect(await search.stepResult(forward: true), isNull);
    expect(service.pages.last, 10);
  });
}
