import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/topic_detail_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> buildPostJson({
    required int id,
    required String cooked,
    required String updatedAt,
  }) => {
    'id': id,
    'post_number': 1,
    'username': 'alice',
    'avatar_template': '/avatar/{size}.png',
    'cooked': cooked,
    'created_at': '2026-12-08T01:00:00.000Z',
    'updated_at': updatedAt,
  };

  Future<({ProviderContainer container, TopicDetailNotifier notifier, List<Completer<Map<String, dynamic>>> gates})>
      mountTopic({
    required int topicId,
    required int postId,
    required String initialUpdatedAt,
    String initialCooked = '<p>v1</p>',
  }) async {
    final service = DiscourseService();
    final gates = <Completer<Map<String, dynamic>>>[];
    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) async {
        if (request.path == '/t/$topicId.json') {
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: jsonEncode({
                'id': topicId,
                'title': 'refreshPost 测试',
                'posts_count': 1,
                'post_stream': {
                  'stream': [postId],
                  'posts': [
                    buildPostJson(
                      id: postId,
                      cooked: initialCooked,
                      updatedAt: initialUpdatedAt,
                    ),
                  ],
                },
              }),
            ),
          );
          return;
        }
        if (request.path == '/posts/$postId.json') {
          final gate = Completer<Map<String, dynamic>>();
          gates.add(gate);
          final body = await gate.future;
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: request,
              statusCode: 200,
              data: body,
            ),
          );
          return;
        }
        handler.next(request);
      },
    );
    service.dio.interceptors.insert(0, interceptor);
    addTearDown(() => service.dio.interceptors.remove(interceptor));

    final container = ProviderContainer(
      overrides: [discourseServiceProvider.overrideWithValue(service)],
    );
    addTearDown(container.dispose);

    final provider = topicDetailProvider(TopicDetailParams(topicId));
    container.listen(provider, (_, _) {});
    await container.read(provider.future);
    return (
      container: container,
      notifier: container.read(provider.notifier),
      gates: gates,
    );
  }

  Future<void> waitForGateCount(
    List<Completer<Map<String, dynamic>>> gates,
    int expected,
  ) async {
    for (var i = 0; i < 40 && gates.length < expected; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('在途期间收到旧 updatedAt 消息，首请求已返回更新数据时不再发第二次请求', () async {
    final harness = await mountTopic(
      topicId: 1001,
      postId: 2001,
      initialUpdatedAt: '2026-12-08T01:00:00.000Z',
    );
    final t1 = DateTime.utc(2026, 12, 8, 1, 1, 0);
    final t2 = DateTime.utc(2026, 12, 8, 1, 2, 0);

    final first = harness.notifier.refreshPost(2001, updatedAt: t1);
    await waitForGateCount(harness.gates, 1);
    expect(harness.gates, hasLength(1));

    // 在途期间又收到 updatedAt=t2 的事件
    await harness.notifier.refreshPost(2001, updatedAt: t2);
    expect(harness.gates, hasLength(1));

    // 首请求直接带回了 updatedAt=t2 的最新数据，尾部重试应短路
    harness.gates.single.complete(
      buildPostJson(
        id: 2001,
        cooked: '<p>v2</p>',
        updatedAt: '2026-12-08T01:02:00.000Z',
      ),
    );
    await first;
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(harness.gates, hasLength(1));
  });

  test('在途期间收到更新的 updatedAt 且首请求返回较旧数据时，会触发尾部补拉', () async {
    final harness = await mountTopic(
      topicId: 1002,
      postId: 2002,
      initialUpdatedAt: '2026-12-08T01:00:00.000Z',
    );
    final t1 = DateTime.utc(2026, 12, 8, 1, 1, 0);
    final t3 = DateTime.utc(2026, 12, 8, 1, 3, 0);

    final first = harness.notifier.refreshPost(2002, updatedAt: t1);
    await waitForGateCount(harness.gates, 1);
    expect(harness.gates, hasLength(1));

    await harness.notifier.refreshPost(2002, updatedAt: t3);
    harness.gates[0].complete(
      buildPostJson(
        id: 2002,
        cooked: '<p>v1.5</p>',
        updatedAt: '2026-12-08T01:01:00.000Z',
      ),
    );
    await first;
    await waitForGateCount(harness.gates, 2);

    expect(harness.gates, hasLength(2));
    harness.gates[1].complete(
      buildPostJson(
        id: 2002,
        cooked: '<p>v3</p>',
        updatedAt: '2026-12-08T01:03:00.000Z',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final post = harness.container
        .read(topicDetailProvider(const TopicDetailParams(1002)))
        .requireValue
        .postStream
        .posts
        .single;
    expect(post.cooked, '<p>v3</p>');
  });

  test('在途期间收到无 updatedAt 的强制刷新（如点赞/回应），保留无条件尾部补拉与 preserveCooked=false', () async {
    final harness = await mountTopic(
      topicId: 1003,
      postId: 2003,
      initialUpdatedAt: '2026-12-08T01:00:00.000Z',
    );
    final t1 = DateTime.utc(2026, 12, 8, 1, 1, 0);

    final first = harness.notifier.refreshPost(
      2003,
      preserveCooked: true,
      updatedAt: t1,
    );
    await waitForGateCount(harness.gates, 1);
    expect(harness.gates, hasLength(1));

    // 同时合并一次全量正文刷新（preserveCooked: false）和一次无 updatedAt 刷新
    await harness.notifier.refreshPost(
      2003,
      preserveCooked: false,
      updatedAt: t1,
    );
    await harness.notifier.refreshPost(2003, preserveCooked: true);

    harness.gates[0].complete(
      buildPostJson(
        id: 2003,
        cooked: '<p>ignored-by-first</p>',
        updatedAt: '2026-12-08T01:01:00.000Z',
      ),
    );
    await first;
    await waitForGateCount(harness.gates, 2);

    expect(harness.gates, hasLength(2));
    harness.gates[1].complete(
      buildPostJson(
        id: 2003,
        cooked: '<p>fresh-cooked</p>',
        updatedAt: '2026-12-08T01:01:00.000Z',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final post = harness.container
        .read(topicDetailProvider(const TopicDetailParams(1003)))
        .requireValue
        .postStream
        .posts
        .single;
    expect(post.cooked, '<p>fresh-cooked</p>');
  });
}
