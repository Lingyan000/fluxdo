import 'dart:async';
import 'dart:typed_data';

import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:ai_model_manager/services/ai_stream_http_client.dart';
import 'package:ai_model_manager/services/dio_http_bridge.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class _TrackingAdapter implements HttpClientAdapter {
  _TrackingAdapter({this.onFetch});

  final Future<ResponseBody> Function(
    RequestOptions options,
    Future<void>? cancelFuture,
  )? onFetch;

  int closeCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (onFetch != null) {
      return onFetch!(options, cancelFuture);
    }
    return ResponseBody.fromString('ok', 200);
  }

  @override
  void close({bool force = false}) {
    closeCount++;
  }
}

class _TrackingHttpClient extends http.BaseClient {
  int closeCount = 0;

  bool get isClosed => closeCount > 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    throw UnimplementedError();
  }

  @override
  void close() {
    closeCount++;
  }
}

class _AbortingOnCloseHttpClient extends _TrackingHttpClient {
  Completer<void>? _inFlightRequest;
  int abortedCount = 0;

  /// 模拟一个阻塞在底层网络读写上的在途请求；当 [close] 被调用时以传输错误打断。
  Future<void> waitInFlightRequest() {
    final completer = Completer<void>();
    _inFlightRequest = completer;
    return completer.future;
  }

  @override
  void close() {
    super.close();
    final pending = _inFlightRequest;
    _inFlightRequest = null;
    if (pending != null && !pending.isCompleted) {
      abortedCount++;
      pending.completeError(
        http.ClientException('client closed during stream'),
      );
    }
  }
}

class _FakeAiChatService extends AiChatService {
  _FakeAiChatService(this._streamFactory);

  final Stream<AiChatChunk> Function(
    String model,
    http.Client? requestClient,
  ) _streamFactory;

  @override
  Stream<AiChatChunk> sendChatStream({
    required AiProvider provider,
    required String model,
    required String apiKey,
    required List<AiChatMessage> messages,
    String? systemPrompt,
    ThinkingConfig thinkingConfig = const ThinkingConfig(),
    String? imagePromptContext,
    String? imageAspect,
    http.Client? requestClient,
    ChatStreamStats? stats,
  }) {
    return _streamFactory(model, requestClient);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const testProvider = AiProvider(
    id: 'p1',
    name: 'Test Provider',
    type: AiProviderType.openai,
    baseUrl: 'https://api.example.com/v1',
  );
  const testModel = AiModel(id: 'gpt-test', name: 'GPT Test');
  const selectedModel = (provider: testProvider, model: testModel);

  group('AiStreamHttpClient', () {
    test('close() 幂等，关闭后再请求抛 ClientException', () async {
      final client = AiStreamHttpClient();
      client.close();
      client.close();

      await expectLater(
        client.get(Uri.parse('https://api.example.com/v1/models')),
        throwsA(isA<http.ClientException>()),
      );
    });

    test('注入外部 adapter 时 close() 仅取消在途请求且不关闭外部 adapter', () async {
      final started = Completer<void>();
      var cancelled = false;
      final adapter = _TrackingAdapter(
        onFetch: (options, cancelFuture) {
          started.complete();
          final completer = Completer<ResponseBody>();
          cancelFuture?.whenComplete(() {
            cancelled = true;
            if (!completer.isCompleted) {
              completer.completeError(
                DioException.requestCancelled(
                  requestOptions: options,
                  reason: 'cancelled',
                ),
              );
            }
          });
          return completer.future;
        },
      );

      final client = AiStreamHttpClient(adapter: adapter);
      final pending = client.get(Uri.parse('https://api.example.com/v1/chat'));
      await started.future;

      client.close();
      client.close();

      await expectLater(pending, throwsA(isA<http.ClientException>()));
      expect(cancelled, isTrue);
      expect(adapter.closeCount, 0);
    });
  });

  group('aiChatServiceProvider', () {
    test('应用网络模式下 dispose 与重建时关闭自建 bridgedClient', () async {
      SharedPreferences.setMockInitialValues({'ai_use_app_network': true});
      final prefs = await SharedPreferences.getInstance();
      final createdAdapters = <_TrackingAdapter>[];

      final container = ProviderContainer(
        overrides: [
          aiSharedPreferencesProvider.overrideWithValue(prefs),
          aiDioAdapterFactoryProvider.overrideWithValue(() {
            final adapter = _TrackingAdapter();
            createdAdapters.add(adapter);
            return adapter;
          }),
        ],
      );

      final firstService = container.read(aiChatServiceProvider);
      expect(firstService.bridgedClient, isA<DioBackedHttpClient>());
      expect(createdAdapters, hasLength(1));
      expect(createdAdapters.first.closeCount, 0);

      // 变更依赖触发 aiChatServiceProvider 重建，旧 bridgedClient 必须被关闭
      container.read(aiPartialImagesProvider.notifier).state = true;
      final secondService = container.read(aiChatServiceProvider);
      expect(secondService, isNot(same(firstService)));
      expect(createdAdapters, hasLength(2));
      expect(createdAdapters[0].closeCount, 1);
      expect(createdAdapters[1].closeCount, 0);

      container.dispose();
      expect(createdAdapters[1].closeCount, 1);
    });

    test('默认 AiStreamHttpClient 模式下 dispose 时关闭自建 bridgedClient', () async {
      SharedPreferences.setMockInitialValues({'ai_use_app_network': false});
      final prefs = await SharedPreferences.getInstance();

      final container = ProviderContainer(
        overrides: [
          aiSharedPreferencesProvider.overrideWithValue(prefs),
        ],
      );

      final service = container.read(aiChatServiceProvider);
      final bridgedClient = service.bridgedClient!;
      expect(bridgedClient, isA<AiStreamHttpClient>());

      container.dispose();

      await expectLater(
        bridgedClient.get(Uri.parse('https://api.example.com/v1/models')),
        throwsA(isA<http.ClientException>()),
      );
    });
  });

  group('TopicAiChatNotifier 请求级 HTTP client 生命周期', () {
    late AiChatStorageService storageService;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'ai_apikey_p1': 'sk-test'});
      final prefs = await SharedPreferences.getInstance();
      storageService = AiChatStorageService(prefs);
    });

    test('流正常 onDone 时关闭 requestClient 且保留完整回复', () async {
      final clients = <_TrackingHttpClient>[];
      final controller = StreamController<AiChatChunk>();
      final notifier = TopicAiChatNotifier(
        chatService: _FakeAiChatService((_, __) => controller.stream),
        storageService: storageService,
        topicId: 101,
        requestClientFactory: () {
          final client = _TrackingHttpClient();
          clients.add(client);
          return client;
        },
      );
      addTearDown(() async {
        await controller.close();
        if (notifier.mounted) notifier.dispose();
      });

      await notifier.sendMessage(
        '你好',
        ContextScope.first5,
        selectedModel: selectedModel,
      );
      expect(clients, hasLength(1));
      expect(clients.single.closeCount, 0);

      controller.add(const TextDelta('回复内容'));
      await controller.close();
      await Future<void>.delayed(Duration.zero);

      expect(clients.single.closeCount, 1);
      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.content, '回复内容');
      expect(notifier.state.messages.last.status, MessageStatus.completed);
    });

    test('流 onError 时关闭 requestClient', () async {
      final clients = <_TrackingHttpClient>[];
      final controller = StreamController<AiChatChunk>();
      final notifier = TopicAiChatNotifier(
        chatService: _FakeAiChatService((_, __) => controller.stream),
        storageService: storageService,
        topicId: 102,
        requestClientFactory: () {
          final client = _TrackingHttpClient();
          clients.add(client);
          return client;
        },
      );
      addTearDown(() async {
        await controller.close();
        if (notifier.mounted) notifier.dispose();
      });

      await notifier.sendMessage(
        '触发错误',
        ContextScope.first5,
        selectedModel: selectedModel,
      );
      expect(clients, hasLength(1));

      controller.addError(Exception('upstream error'));
      await Future<void>.delayed(Duration.zero);

      expect(clients.single.closeCount, 1);
      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.status, MessageStatus.error);
    });

    test('sendChatStream 同步抛异常（catch）时关闭 requestClient', () async {
      final clients = <_TrackingHttpClient>[];
      final notifier = TopicAiChatNotifier(
        chatService: _FakeAiChatService((_, __) {
          throw StateError('sync failure');
        }),
        storageService: storageService,
        topicId: 103,
        requestClientFactory: () {
          final client = _TrackingHttpClient();
          clients.add(client);
          return client;
        },
      );
      addTearDown(() {
        if (notifier.mounted) notifier.dispose();
      });

      await notifier.sendMessage(
        '同步失败',
        ContextScope.first5,
        selectedModel: selectedModel,
      );

      expect(clients, hasLength(1));
      expect(clients.single.closeCount, 1);
      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.status, MessageStatus.error);
    });

    test('连续 sendMessage 前关闭旧 requestClient 并结束旧占位 streaming，stop 与 dispose 也安全关闭',
        () async {
      final clients = <_TrackingHttpClient>[];
      final controllers = <StreamController<AiChatChunk>>[];
      final notifier = TopicAiChatNotifier(
        chatService: _FakeAiChatService((_, __) {
          final c = StreamController<AiChatChunk>();
          controllers.add(c);
          return c.stream;
        }),
        storageService: storageService,
        topicId: 104,
        requestClientFactory: () {
          final client = _TrackingHttpClient();
          clients.add(client);
          return client;
        },
      );
      addTearDown(() async {
        for (final c in controllers) {
          if (!c.isClosed) await c.close();
        }
        if (notifier.mounted) notifier.dispose();
      });

      await notifier.sendMessage(
        '第一条',
        ContextScope.first5,
        selectedModel: selectedModel,
      );
      expect(clients, hasLength(1));
      expect(clients[0].closeCount, 0);
      final firstAssistantId = notifier.state.messages.last.id;
      expect(notifier.state.messages.last.status, MessageStatus.streaming);

      // 未结束前直接发第二条，应关闭第一条 client 且将第一条占位消息退出 streaming
      await notifier.sendMessage(
        '第二条',
        ContextScope.first5,
        selectedModel: selectedModel,
      );
      expect(clients, hasLength(2));
      expect(clients[0].closeCount, 1);
      expect(clients[1].closeCount, 0);
      final firstAssistantAfterReplace = notifier.state.messages
          .firstWhere((m) => m.id == firstAssistantId);
      expect(firstAssistantAfterReplace.status, MessageStatus.completed);

      // stopGeneration 关闭第二条，且后续 dispose 不重复关闭已置空的实例
      notifier.stopGeneration();
      expect(clients[1].closeCount, 1);

      // 再发第三条后直接 dispose，确保 dispose 关闭当前活跃 client
      await notifier.sendMessage(
        '第三条',
        ContextScope.first5,
        selectedModel: selectedModel,
      );
      expect(clients, hasLength(3));
      expect(clients[2].closeCount, 0);

      notifier.dispose();
      expect(clients[2].closeCount, 1);
    });

    test('请求 A 卡在图片提示词优化期间被停止并发起 B，优化流与 client 立即清理且绝不反杀 B',
        () async {
      const optimizerModel = AiModel(id: 'opt-model', name: 'Optimizer');
      const imageModel = AiModel(
        id: 'gpt-image-1',
        name: 'Image Gen',
        output: [Modality.image],
      );
      const imageSelected = (provider: testProvider, model: imageModel);
      const optimizerSelected = (provider: testProvider, model: optimizerModel);

      final optimizerStarted = Completer<void>();
      var optimizerCancelled = false;
      final optimizerController = StreamController<AiChatChunk>(
        onCancel: () {
          optimizerCancelled = true;
        },
      );
      var streamBCancelled = false;
      final streamBController = StreamController<AiChatChunk>(
        onCancel: () {
          streamBCancelled = true;
        },
      );
      var imageGenCalls = 0;
      final clients = <_TrackingHttpClient>[];

      final notifier = TopicAiChatNotifier(
        chatService: _FakeAiChatService((model, _) {
          if (model == optimizerModel.id) {
            if (!optimizerStarted.isCompleted) optimizerStarted.complete();
            return optimizerController.stream;
          }
          if (model == imageModel.id) {
            imageGenCalls++;
            return const Stream<AiChatChunk>.empty();
          }
          return streamBController.stream;
        }),
        storageService: storageService,
        topicId: 105,
        imagePromptOptimizerModel: optimizerSelected,
        requestClientFactory: () {
          final client = _TrackingHttpClient();
          clients.add(client);
          return client;
        },
      );
      notifier.setContextPosts('测试话题', const [
        TopicPostContext(postNumber: 1, username: 'alice', cooked: '<p>内容</p>'),
      ]);
      addTearDown(() {
        if (notifier.mounted) notifier.dispose();
        if (!optimizerController.isClosed) {
          unawaited(optimizerController.close());
        }
        if (!streamBController.isClosed) {
          unawaited(streamBController.close());
        }
      });

      // 1. 发起 A（图像生成），卡在提示词优化流阶段（已创建独立 optimizerClient）
      final sendAFuture = notifier.sendMessage(
        '画一只猫',
        ContextScope.first5,
        selectedModel: imageSelected,
      );
      await optimizerStarted.future;
      expect(clients, hasLength(1));
      final optimizerClient = clients.single;
      expect(optimizerClient.closeCount, 0);
      expect(imageGenCalls, 0);

      // 2. 停止 A：优化流订阅立即被取消且 optimizerClient 立即被关闭
      notifier.stopGeneration();
      await sendAFuture;
      expect(optimizerCancelled, isTrue);
      expect(optimizerClient.closeCount, 1);

      // 3. 发起 B（普通对话），B 正在收流
      await notifier.sendMessage(
        '你好 B',
        ContextScope.first5,
        selectedModel: selectedModel,
      );
      expect(clients, hasLength(2));
      final clientB = clients.last;
      streamBController.add(const TextDelta('B-首段'));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.isGenerating, isTrue);
      expect(notifier.state.messages.last.content, 'B-首段');

      // 4. 确认 A 未发出任何生图请求且 B 完全未受干扰
      expect(imageGenCalls, 0);
      expect(clientB.closeCount, 0);
      expect(streamBCancelled, isFalse);

      // 5. B 继续收完剩余内容并正常结束
      streamBController.add(const TextDelta('-尾段'));
      await streamBController.close();
      await Future<void>.delayed(Duration.zero);

      expect(clientB.closeCount, 1);
      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.content, 'B-首段-尾段');
      expect(notifier.state.messages.last.status, MessageStatus.completed);
    });

    test('停止 A 后优化器 API Key 晚返时优化请求次数为 0 且不创建优化 client', () async {
      const optimizerProvider = AiProvider(
        id: 'opt-p',
        name: 'Optimizer Provider',
        type: AiProviderType.openai,
        baseUrl: 'https://opt.example.com/v1',
      );
      const optimizerModel = AiModel(id: 'opt-model', name: 'Optimizer');
      const imageModel = AiModel(
        id: 'gpt-image-1',
        name: 'Image Gen',
        output: [Modality.image],
      );
      const imageSelected = (provider: testProvider, model: imageModel);
      const optimizerSelected = (
        provider: optimizerProvider,
        model: optimizerModel,
      );

      final optimizerKeyRequested = Completer<void>();
      final optimizerKeyGate = Completer<String?>();
      var optimizerStreamCalls = 0;
      var imageGenCalls = 0;
      final clients = <_TrackingHttpClient>[];

      final notifier = TopicAiChatNotifier(
        chatService: _FakeAiChatService((model, _) {
          if (model == optimizerModel.id) {
            optimizerStreamCalls++;
          } else if (model == imageModel.id) {
            imageGenCalls++;
          }
          return const Stream<AiChatChunk>.empty();
        }),
        storageService: storageService,
        topicId: 106,
        imagePromptOptimizerModel: optimizerSelected,
        requestClientFactory: () {
          final client = _TrackingHttpClient();
          clients.add(client);
          return client;
        },
        apiKeyLoader: (providerId) async {
          if (providerId == optimizerProvider.id) {
            if (!optimizerKeyRequested.isCompleted) {
              optimizerKeyRequested.complete();
            }
            return optimizerKeyGate.future;
          }
          return 'sk-test';
        },
      );
      notifier.setContextPosts('测试话题', const [
        TopicPostContext(postNumber: 1, username: 'alice', cooked: '<p>内容</p>'),
      ]);
      addTearDown(() {
        if (notifier.mounted) notifier.dispose();
      });

      final sendAFuture = notifier.sendMessage(
        '画一棵树',
        ContextScope.first5,
        selectedModel: imageSelected,
      );
      await optimizerKeyRequested.future;

      // 在优化器密钥返回前停止 A
      notifier.stopGeneration();
      optimizerKeyGate.complete('sk-opt');
      await sendAFuture;
      await Future<void>.delayed(Duration.zero);

      expect(optimizerStreamCalls, 0);
      expect(imageGenCalls, 0);
      expect(clients, isEmpty);
      expect(notifier.state.isGenerating, isFalse);
    });

    test('state 监听器收到 A 终态（onDone/onError）时同步启动 B，最终 isGenerating 不被 A 覆写',
        () async {
      final streamA = StreamController<AiChatChunk>();
      final streamB = StreamController<AiChatChunk>();
      final streamErr = StreamController<AiChatChunk>();
      final streamC = StreamController<AiChatChunk>();
      var callIdx = 0;

      final notifier = TopicAiChatNotifier(
        chatService: _FakeAiChatService((_, __) {
          callIdx++;
          return switch (callIdx) {
            1 => streamA.stream,
            2 => streamB.stream,
            3 => streamErr.stream,
            _ => streamC.stream,
          };
        }),
        storageService: storageService,
        topicId: 107,
        requestClientFactory: _TrackingHttpClient.new,
      );
      addTearDown(() {
        if (notifier.mounted) notifier.dispose();
        for (final c in [streamA, streamB, streamErr, streamC]) {
          if (!c.isClosed) unawaited(c.close());
        }
      });

      var startedB = false;
      var startedC = false;
      notifier.addListener((state) {
        if (!startedB &&
            state.messages.isNotEmpty &&
            state.messages.last.status == MessageStatus.completed &&
            state.messages.last.content == 'A完成') {
          startedB = true;
          unawaited(
            notifier.sendMessage(
              '请求 B',
              ContextScope.first5,
              selectedModel: selectedModel,
            ),
          );
        } else if (!startedC &&
            state.messages.isNotEmpty &&
            state.messages.last.status == MessageStatus.error) {
          startedC = true;
          unawaited(
            notifier.sendMessage(
              '请求 C',
              ContextScope.first5,
              selectedModel: selectedModel,
            ),
          );
        }
      });

      // 1. onDone 终态同步触发 B
      await notifier.sendMessage(
        '请求 A',
        ContextScope.first5,
        selectedModel: selectedModel,
      );
      streamA.add(const TextDelta('A完成'));
      await streamA.close();
      await Future<void>.delayed(Duration.zero);

      expect(startedB, isTrue);
      expect(notifier.state.isGenerating, isTrue);

      // 结束 B
      streamB.add(const TextDelta('B完成'));
      await streamB.close();
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.isGenerating, isFalse);

      // 2. onError 终态同步触发 C
      await notifier.sendMessage(
        '触发错',
        ContextScope.first5,
        selectedModel: selectedModel,
      );
      streamErr.addError(Exception('boom'));
      await Future<void>.delayed(Duration.zero);

      expect(startedC, isTrue);
      expect(notifier.state.isGenerating, isTrue);
    });

    test('async* 优化流在取消并关闭 client 后重抛传输错误时，Zone 零未捕获异常且 B 正常完成', () async {
      const optimizerModel = AiModel(id: 'opt-model', name: 'Optimizer');
      const imageModel = AiModel(
        id: 'gpt-image-1',
        name: 'Image Gen',
        output: [Modality.image],
      );
      const imageSelected = (provider: testProvider, model: imageModel);
      const optimizerSelected = (provider: testProvider, model: optimizerModel);

      final zoneErrors = <Object>[];
      var optimizerRethrew = false;
      var optimizerFinallyHit = false;
      var imageGenCalls = 0;
      final clients = <_AbortingOnCloseHttpClient>[];
      late TopicAiChatNotifier notifier;
      late StreamController<AiChatChunk> streamBController;

      await runZonedGuarded<Future<void>>(
        () async {
          final optimizerStarted = Completer<void>();
          streamBController = StreamController<AiChatChunk>();

          Stream<AiChatChunk> optimizerAsyncStarStream(
            _AbortingOnCloseHttpClient client,
          ) async* {
            if (!optimizerStarted.isCompleted) optimizerStarted.complete();
            try {
              await client.waitInFlightRequest();
            } catch (_) {
              // 复现 ai_chat_service.dart:269：关闭 client 触发传输错误后重抛给 async*
              optimizerRethrew = true;
              rethrow;
            } finally {
              optimizerFinallyHit = true;
            }
          }

          notifier = TopicAiChatNotifier(
            chatService: _FakeAiChatService((model, requestClient) {
              if (model == optimizerModel.id) {
                return optimizerAsyncStarStream(
                  requestClient! as _AbortingOnCloseHttpClient,
                );
              }
              if (model == imageModel.id) {
                imageGenCalls++;
                return const Stream<AiChatChunk>.empty();
              }
              return streamBController.stream;
            }),
            storageService: storageService,
            topicId: 108,
            imagePromptOptimizerModel: optimizerSelected,
            requestClientFactory: () {
              final client = _AbortingOnCloseHttpClient();
              clients.add(client);
              return client;
            },
          );
          notifier.setContextPosts('测试话题', const [
            TopicPostContext(postNumber: 1, username: 'alice', cooked: '<p>内容</p>'),
          ]);

          final sendAFuture = notifier.sendMessage(
            '画一只狗',
            ContextScope.first5,
            selectedModel: imageSelected,
          );
          await optimizerStarted.future;

          // 停止 A 并立即启动 B：取消 async* 订阅后关闭 client 触发重抛，不能向 Zone 漏异常
          notifier.stopGeneration();
          await sendAFuture;

          await notifier.sendMessage(
            '对话 B',
            ContextScope.first5,
            selectedModel: selectedModel,
          );
          streamBController.add(const TextDelta('B完成'));
          await streamBController.close();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        },
        (error, _) => zoneErrors.add(error),
      );

      addTearDown(() {
        if (notifier.mounted) notifier.dispose();
        if (!streamBController.isClosed) {
          unawaited(streamBController.close());
        }
      });

      expect(zoneErrors, isEmpty);
      expect(optimizerRethrew, isTrue);
      expect(optimizerFinallyHit, isTrue);
      expect(imageGenCalls, 0);
      expect(clients, hasLength(2));
      expect(clients[0].abortedCount, 1);
      expect(clients[0].closeCount, 1);
      expect(clients[1].abortedCount, 0);
      expect(clients[1].closeCount, 1);
      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.content, 'B完成');
      expect(notifier.state.messages.last.status, MessageStatus.completed);
    });
  });
}
