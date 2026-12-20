import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('输入、首次提交和完整分页分别使用对应的搜索参数', () async {
    SharedPreferences.setMockInitialValues({});
    final service = DiscourseService();
    final requests = <RequestOptions>[];
    final mock = InterceptorsWrapper(
      onRequest: (options, handler) {
        requests.add(options);
        handler.resolve(
          Response<Map<String, dynamic>>(
            requestOptions: options,
            statusCode: 200,
            data: {
              'users': [
                {'id': 1, 'username': 'flutter_dev'},
              ],
              'categories': [
                {'id': 2, 'slug': 'dev', 'name': '开发'},
              ],
              'tags': [
                {'id': 3, 'name': 'flutter'},
              ],
              'groups': [
                {'name': 'flutter-cn', 'full_name': '开发者组'},
              ],
              'grouped_search_result': {'more_posts': true},
            },
          ),
        );
      },
    );
    service.dio.interceptors.insert(0, mock);
    addTearDown(() => service.dio.interceptors.remove(mock));

    final suggestions = await service.searchSuggestions(
      query: 'flutter',
      cancelToken: CancelToken(),
    );
    expect(requests.single.uri.path, '/search/query.json');
    expect(requests.single.uri.queryParameters, {
      'term': 'flutter',
      'type_filter': 'exclude_topics',
      'skip_search_log': 'true',
    });
    expect(requests.single.extra['isSilent'], isTrue);
    expect(suggestions.categories.single.id, 2);
    expect(suggestions.tags.single.name, 'flutter');
    expect(suggestions.users.single.username, 'flutter_dev');
    expect(suggestions.groups.single.displayName, '开发者组');

    final first = await service.quickSearch(
      query: 'flutter #dev',
      cancelToken: CancelToken(),
    );
    expect(first.hasMorePosts, isTrue);
    expect(requests.last.uri.path, '/search/query.json');
    expect(requests.last.uri.queryParameters, {
      'term': 'flutter #dev',
      'type_filter': 'topic',
    });

    await service.search(query: 'flutter #dev', page: 2, typeFilter: 'topic');
    expect(requests.last.uri.path, '/search.json');
    expect(requests.last.uri.queryParameters, {
      'q': 'flutter #dev',
      'type_filter': 'topic',
      'page': '2',
    });
    expect(requests, hasLength(3));
  });

  test('切换输入时取消信号能传递到建议和首批话题请求', () async {
    SharedPreferences.setMockInitialValues({});
    final service = DiscourseService();
    for (final quick in [false, true]) {
      final started = Completer<void>();
      final cancelled = Completer<void>();
      final mock = InterceptorsWrapper(
        onRequest: (options, handler) async {
          started.complete();
          final error = await options.cancelToken!.whenCancel;
          cancelled.complete();
          handler.reject(error);
        },
      );
      service.dio.interceptors.insert(0, mock);
      try {
        final token = CancelToken();
        final request = quick
            ? service.quickSearch(query: 'flutter', cancelToken: token)
            : service.searchSuggestions(query: 'flutter', cancelToken: token);
        final result = expectLater(
          request,
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );
        await started.future;
        token.cancel();
        await cancelled.future.timeout(const Duration(seconds: 2));
        await result;
      } finally {
        service.dio.interceptors.remove(mock);
      }
    }
  });
}
