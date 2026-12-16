import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/message_bus/message_bus_service_provider.dart';
import 'package:fluxdo/providers/message_bus/topic_channel_provider.dart';
import 'package:fluxdo/providers/message_bus/topic_tracking_providers.dart';
import 'package:fluxdo/providers/topic_detail_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/message_bus_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> postJson({
    required int id,
    required int postNumber,
    String username = 'alice',
    String cooked = '<p>hello</p>',
  }) => {
    'id': id,
    'post_number': postNumber,
    'username': username,
    'avatar_template': '/avatar/{size}.png',
    'cooked': cooked,
    'created_at': '2026-12-08T01:00:00.000Z',
    'updated_at': '2026-12-08T01:00:00.000Z',
  };

  Map<String, dynamic> topicJson({
    required int topicId,
    required List<int> stream,
    required List<Map<String, dynamic>> posts,
    int? messageBusLastId,
  }) => {
    'id': topicId,
    'title': 'MessageBus 同步测试',
    'posts_count': stream.length,
    'message_bus_last_id': ?messageBusLastId,
    'post_stream': {'stream': stream, 'posts': posts},
  };

  test('TopicDetail.fromJson 正确解析 message_bus_last_id 并透传 copyWith', () {
    final detail = TopicDetail.fromJson(
      topicJson(
        topicId: 10,
        stream: [101],
        posts: [postJson(id: 101, postNumber: 1)],
        messageBusLastId: 321,
      ),
    );
    expect(detail.messageBusLastId, 321);
    expect(detail.copyWith(title: 'updated').messageBusLastId, 321);
    expect(detail.copyWith(messageBusLastId: 400).messageBusLastId, 400);
  });

  testWidgets('TopicChannelNotifier 延迟至拿到 message_bus_last_id 才订阅 /topic/:id，依赖刷新重建时沿用旧游标', (tester) async {
    final pollAdapter = _NoopPollAdapter();
    final pollDio = Dio(BaseOptions(baseUrl: 'https://example.test'))
      ..httpClientAdapter = pollAdapter;
    final bus = MessageBusService.withDio(pollDio);
    addTearDown(() async {
      bus.dispose();
      pollDio.close(force: true);
      await tester.pump(Duration.zero);
    });

    final service = DiscourseService();
    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) {
        if (request.path.contains('/presence/get')) {
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: request,
              statusCode: 200,
              data: const {},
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
      overrides: [
        messageBusServiceProvider.overrideWithValue(bus),
        discourseServiceProvider.overrideWithValue(service),
        messageBusInitProvider.overrideWith(_StubMessageBusInitNotifier.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.pump(const Duration(seconds: 31));
    });

    final sub = container.listen(topicChannelProvider(77), (_, _) {});
    addTearDown(sub.close);

    // 未收到详情快照前，不应先以 -1 订阅 /topic/77
    expect(bus.lastMessageIdFor('/topic/77'), isNull);

    container
        .read(topicChannelProvider(77).notifier)
        .subscribeTopicChannel(messageBusLastId: 88);
    expect(bus.lastMessageIdFor('/topic/77'), 88);

    // 模拟已消费到游标 95，随后 messageBusInitProvider 被 invalidate 触发重建
    bus.advanceLastMessageId('/topic/77', 95);
    container.invalidate(messageBusInitProvider);
    container.read(topicChannelProvider(77));

    // 重建后应沿用 95，不能退回 -1
    expect(bus.lastMessageIdFor('/topic/77'), 95);
    await tester.pump(const Duration(seconds: 1));
  });

  test('refreshWithPostNumber 加载期间到达的 created 事件会被缓冲并在落地后补拉', () async {
    const topicId = 2001;
    final service = DiscourseService();
    final refreshGate = Completer<String>();
    var topicDetailCalls = 0;

    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) async {
        if (request.path == '/t/$topicId.json' ||
            request.path == '/t/$topicId/1.json') {
          topicDetailCalls++;
          if (topicDetailCalls == 1) {
            handler.resolve(
              Response<String>(
                requestOptions: request,
                statusCode: 200,
                data: jsonEncode(
                  topicJson(
                    topicId: topicId,
                    stream: [101],
                    posts: [postJson(id: 101, postNumber: 1)],
                  ),
                ),
              ),
            );
            return;
          }
          final body = await refreshGate.future;
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: body,
            ),
          );
          return;
        }
        if (request.path == '/t/$topicId/posts.json') {
          final ids = List<int>.from(
            request.queryParameters['post_ids[]'] as List<dynamic>,
          );
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: jsonEncode({
                'post_stream': {
                  'posts': [
                    for (final id in ids)
                      if (id == 102) postJson(id: 102, postNumber: 2),
                  ],
                },
              }),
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

    final provider = topicDetailProvider(const TopicDetailParams(topicId));
    container.listen(provider, (_, _) {});
    await container.read(provider.future);
    final notifier = container.read(provider.notifier);

    final refreshFuture = notifier.refreshWithPostNumber(1);
    expect(container.read(provider).isLoading, isTrue);

    // 刷新在途期间收到 102 的 created，不应被 isLoading 丢弃
    notifier.onNewPostCreated(102);

    // 服务端返回的是早于 102 落库的快照（只含 101）
    refreshGate.complete(
      jsonEncode(
        topicJson(
          topicId: topicId,
          stream: [101],
          posts: [postJson(id: 101, postNumber: 1)],
        ),
      ),
    );
    await refreshFuture;
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final detail = container.read(provider).requireValue;
    expect(detail.postStream.stream, [101, 102]);
    expect(detail.postStream.posts.map((p) => p.id), [101, 102]);
  });

  test('loadPrevious 在途期间通过 MessageBus 在底部落地的新帖不会被旧快照抹除', () async {
    const topicId = 2002;
    final service = DiscourseService();
    final prevGate = Completer<String>();

    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) async {
        if (request.path == '/t/$topicId/2.json') {
          // 初始从第 2 楼进入：顶部还有 101（_hasMoreBefore=true），底部已在页尾（_hasMoreAfter=false）
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: jsonEncode(
                topicJson(
                  topicId: topicId,
                  stream: [101, 102],
                  posts: [postJson(id: 102, postNumber: 2)],
                ),
              ),
            ),
          );
          return;
        }
        if (request.path == '/t/$topicId/posts.json' &&
            request.queryParameters['asc'] == false) {
          final body = await prevGate.future;
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: body,
            ),
          );
          return;
        }
        if (request.path == '/t/$topicId/posts.json' &&
            request.queryParameters['post_ids[]'] != null) {
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: jsonEncode({
                'post_stream': {
                  'posts': [postJson(id: 103, postNumber: 3)],
                },
              }),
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

    final provider = topicDetailProvider(
      const TopicDetailParams(topicId, postNumber: 2),
    );
    container.listen(provider, (_, _) {});
    await container.read(provider.future);
    final notifier = container.read(provider.notifier);

    expect(notifier.hasMoreBefore, isTrue);
    expect(notifier.hasMoreAfter, isFalse);

    // 触发向上加载前页 101
    final loadPrevFuture = notifier.loadPrevious();
    await Future<void>.delayed(const Duration(milliseconds: 10));

    // 在途期间底部经 MessageBus 推送并落地了 103
    notifier.onNewPostCreated(103);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      container.read(provider).requireValue.postStream.posts.map((p) => p.id),
      [102, 103],
    );

    // 此时 loadPrevious 返回 101，必须保留底部刚落地的 103
    prevGate.complete(
      jsonEncode({
        'post_stream': {
          'posts': [postJson(id: 101, postNumber: 1)],
        },
      }),
    );
    await loadPrevFuture;

    final detail = container.read(provider).requireValue;
    expect(detail.postStream.stream, [101, 102, 103]);
    expect(detail.postStream.posts.map((p) => p.id), [101, 102, 103]);
  });

  test('loadMore 在途期间新帖进入 stream 后，返回结果不会擦除它且保持 hasMoreAfter=true', () async {
    const topicId = 2003;
    final service = DiscourseService();
    final moreGate = Completer<String>();

    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) async {
        if (request.path == '/t/$topicId.json') {
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: jsonEncode(
                topicJson(
                  topicId: topicId,
                  stream: [101, 102],
                  posts: [postJson(id: 101, postNumber: 1)],
                ),
              ),
            ),
          );
          return;
        }
        if (request.path == '/t/$topicId/posts.json' &&
            request.queryParameters['asc'] == true) {
          final body = await moreGate.future;
          handler.resolve(
            Response<String>(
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

    final provider = topicDetailProvider(const TopicDetailParams(topicId));
    container.listen(provider, (_, _) {});
    await container.read(provider.future);
    final notifier = container.read(provider.notifier);

    final loadMoreFuture = notifier.loadMore();
    await Future<void>.delayed(const Duration(milliseconds: 10));

    // loadMore 在途期间 MessageBus 推送了 103（因 hasMoreAfter=true，先进 stream）
    notifier.onNewPostCreated(103);
    expect(container.read(provider).requireValue.postStream.stream, [101, 102, 103]);

    // loadMore 只返回了旧快照范围里的 102
    moreGate.complete(
      jsonEncode({
        'post_stream': {
          'posts': [postJson(id: 102, postNumber: 2)],
        },
      }),
    );
    await loadMoreFuture;

    final detail = container.read(provider).requireValue;
    expect(detail.postStream.stream, [101, 102, 103]);
    expect(detail.postStream.posts.map((p) => p.id), [101, 102]);
    expect(notifier.hasMoreAfter, isTrue);
  });

  test('addPost(wasAtBottom: true) 中间夹着他人未加载楼层时不跳楼锁死，仅自己抢跑时正常插入', () async {
    const topicId = 2004;
    final service = DiscourseService();
    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) {
        if (request.path == '/t/$topicId.json') {
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: jsonEncode(
                topicJson(
                  topicId: topicId,
                  stream: [101, 102],
                  posts: [postJson(id: 101, postNumber: 1)],
                ),
              ),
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

    final provider = topicDetailProvider(const TopicDetailParams(topicId));
    container.listen(provider, (_, _) {});
    await container.read(provider.future);
    final notifier = container.read(provider.notifier);

    // 102 尚未加载进 posts，此时用户发出 103 并带着 wasAtBottom=true
    final added103 = notifier.addPost(
      Post.fromJson(postJson(id: 103, postNumber: 3)),
      wasAtBottom: true,
    );
    expect(added103, isFalse);
    expect(notifier.hasMoreAfter, isTrue);
    final afterSkip = container.read(provider).requireValue;
    expect(afterSkip.postStream.posts.map((p) => p.id), [101]);
    expect(afterSkip.postStream.stream, [101, 102, 103]);
  });

  test('addPost(wasAtBottom: true) 仅自己新帖抢跑进 stream 时仍可直接追加', () async {
    const topicId = 2005;
    final service = DiscourseService();
    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) {
        if (request.path == '/t/$topicId.json') {
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: jsonEncode(
                topicJson(
                  topicId: topicId,
                  stream: [101, 102],
                  posts: [postJson(id: 101, postNumber: 1)],
                ),
              ),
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

    final provider = topicDetailProvider(const TopicDetailParams(topicId));
    container.listen(provider, (_, _) {});
    await container.read(provider.future);
    final notifier = container.read(provider.notifier);

    // 102 就是自己刚发的（抢跑进了 stream），中间无其他未加载楼层
    final added102 = notifier.addPost(
      Post.fromJson(postJson(id: 102, postNumber: 2)),
      wasAtBottom: true,
    );
    expect(added102, isTrue);
    expect(notifier.hasMoreAfter, isFalse);
    final detail = container.read(provider).requireValue;
    expect(detail.postStream.posts.map((p) => p.id), [101, 102]);
    expect(detail.postStream.stream, [101, 102]);
  });

  test('markPostRecovered 恢复窗口内缺失的已删除帖子时拉取并按序插回 stream 与 posts', () async {
    const topicId = 2006;
    final service = DiscourseService();
    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) {
        if (request.path == '/t/$topicId.json') {
          // 进入话题时 102（#2）处于软删除状态，只返回 101（#1）和 103（#3）
          handler.resolve(
            Response<String>(
              requestOptions: request,
              statusCode: 200,
              data: jsonEncode(
                topicJson(
                  topicId: topicId,
                  stream: [101, 103],
                  posts: [
                    postJson(id: 101, postNumber: 1),
                    postJson(id: 103, postNumber: 3),
                  ],
                ),
              ),
            ),
          );
          return;
        }
        if (request.path == '/posts/102.json') {
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: request,
              statusCode: 200,
              data: postJson(id: 102, postNumber: 2, cooked: '<p>recovered</p>'),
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

    final provider = topicDetailProvider(const TopicDetailParams(topicId));
    container.listen(provider, (_, _) {});
    await container.read(provider.future);
    final notifier = container.read(provider.notifier);

    await notifier.markPostRecovered(102);

    final detail = container.read(provider).requireValue;
    expect(detail.postStream.stream, [101, 102, 103]);
    expect(detail.postStream.posts.map((p) => p.id), [101, 102, 103]);
    expect(detail.postsCount, 3);
  });
  test('日历刷新仅改变首帖的日程数据，保留正文；局部更新携带原文', () async {
    const topicId = 971;
    const raw = '内容\n\n[calendar]\n[/calendar]';
    const cooked = '<div class="calendar" data-calendar-type="dynamic"></div>';
    final first = postJson(id: 101, postNumber: 1, cooked: cooked);
    final updated = {
      ...first,
      'calendar_details': [
        {'post_number': 2, 'message': '会议', 'from': '2026-12-25T03:00:00Z'},
      ],
    };
    final service = DiscourseService();
    final updates = <dynamic>[];
    final interceptor = InterceptorsWrapper(
      onRequest: (request, handler) {
        final path = request.path;
        if (path == '/posts/101.json') {
          if (request.method == 'PUT') updates.add(request.data);
          handler.resolve(Response<Map<String, dynamic>>(
            requestOptions: request, statusCode: 200,
            data: request.method == 'PUT' ? {'post': updated} : updated,
          ));
        } else if (path == '/t/$topicId.json' || path == '/t/$topicId/1.json') {
          handler.resolve(Response<String>(
            requestOptions: request, statusCode: 200,
            data: jsonEncode(topicJson(topicId: topicId, stream: [101], posts: [first])),
          ));
        } else {
          handler.reject(DioException(requestOptions: request));
        }
      },
    );
    service.dio.interceptors.insert(0, interceptor);
    addTearDown(() => service.dio.interceptors.remove(interceptor));
    final container = ProviderContainer(
      overrides: [discourseServiceProvider.overrideWithValue(service)],
    );
    addTearDown(container.dispose);
    final provider = topicDetailProvider(const TopicDetailParams(topicId));
    container.listen(provider, (_, _) {});
    final old = (await container.read(provider.future)).postStream.posts.first;
    await container.read(provider.notifier).refreshPost(101, preserveCooked: true);
    final current = container.read(provider).requireValue.postStream.posts.first;
    expect(current.cooked, old.cooked);
    expect(current, isNot(equals(old)));
    expect(current.calendar!.entries.single.postNumber, 2);
    expect(current.calendar!.entries.single.title, '会议');
    final next = raw.replaceFirst('[calendar]', '[calendar weekends="false"]');
    await service.updatePost(postId: 101, raw: next, originalText: raw);
    await service.updatePost(postId: 101, raw: raw);
    expect(updates, [
      {'post[raw]': next, 'post[original_text]': raw},
      {'post[raw]': raw},
    ]);
  });

}

class _StubMessageBusInitNotifier extends MessageBusInitNotifier {
  @override
  void build() {}
}

class _NoopPollAdapter implements HttpClientAdapter {
  final _controllers = <StreamController<Uint8List>>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final controller = StreamController<Uint8List>();
    _controllers.add(controller);
    return ResponseBody(controller.stream, 200, onClose: controller.close);
  }

  @override
  void close({bool force = false}) {
    for (final c in _controllers) {
      unawaited(c.close());
    }
  }
}
