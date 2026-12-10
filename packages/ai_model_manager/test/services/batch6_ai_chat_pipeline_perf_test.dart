import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _StubHttpClient extends http.BaseClient {
  int closeCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    throw UnimplementedError();
  }

  @override
  void close() {
    closeCount++;
  }
}

class _FakeStreamAiChatService extends AiChatService {
  _FakeStreamAiChatService(this._streamFactory);

  final Stream<AiChatChunk> Function(int callIndex) _streamFactory;
  int _callCount = 0;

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
    _callCount++;
    return _streamFactory(_callCount);
  }
}

class _CapturingSseHttpClient extends http.BaseClient {
  final List<String> capturedBodies = [];
  final List<Uri> capturedUris = [];
  int closeCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    capturedUris.add(request.url);
    final String body;
    if (request is http.Request) {
      body = request.body;
    } else {
      final bytes = await request.finalize().toBytes();
      body = utf8.decode(bytes);
    }
    capturedBodies.add(body);
    return http.StreamedResponse(
      const Stream<List<int>>.empty(),
      200,
      headers: const {'content-type': 'text/event-stream'},
      request: request,
    );
  }

  @override
  void close() {
    closeCount++;
  }
}

class _MockOpenAiImageHttpClient extends http.BaseClient {
  _MockOpenAiImageHttpClient(this._b64Payload);

  final String _b64Payload;
  int closeCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = jsonEncode({
      'created': 1700000000,
      'data': [
        {'b64_json': _b64Payload},
      ],
    });
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(body)),
      200,
      headers: const {'content-type': 'application/json'},
      request: request,
    );
  }

  @override
  void close() {
    closeCount++;
  }
}

/// 阻塞在 `send()` 上、直到 `close()` 被调用才抛出 `ClientException` 解除阻塞的客户端，
/// 用于验证主动取消时会先关闭请求级 client 打断在途非流式 HTTP 请求而绝不死等超时。
class _BlockingUntilCloseHttpClient extends http.BaseClient {
  final Completer<void> sendStarted = Completer<void>();
  Completer<http.StreamedResponse>? _pendingSend;
  int closeCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (!sendStarted.isCompleted) {
      sendStarted.complete();
    }
    if (closeCount > 0) {
      return Future<http.StreamedResponse>.error(
        http.ClientException('client already closed'),
      );
    }
    final completer = Completer<http.StreamedResponse>();
    _pendingSend = completer;
    return completer.future;
  }

  @override
  void close() {
    closeCount++;
    final pending = _pendingSend;
    _pendingSend = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(http.ClientException('aborted by close'));
    }
  }
}

/// 返回单段合法 OpenAI Chat Completions SSE 文本流的测试客户端，
/// 用于真实 `AiChatService + TopicAiChatNotifier` 联调验证 `closeCount == 1`。
class _MockOpenAiSseHttpClient extends http.BaseClient {
  _MockOpenAiSseHttpClient(this._replyText, {this.failWithError});

  final String _replyText;
  final Object? failWithError;
  int closeCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (failWithError != null) {
      throw failWithError!;
    }
    final chunk = jsonEncode({
      'id': 'chatcmpl-real-1',
      'object': 'chat.completion.chunk',
      'created': 1700000000,
      'model': 'gpt-4o',
      'choices': [
        {
          'index': 0,
          'delta': {'role': 'assistant', 'content': _replyText},
          'finish_reason': 'stop',
        },
      ],
    });
    final payload = 'data: $chunk\n\ndata: [DONE]\n\n';
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(payload)),
      200,
      headers: const {'content-type': 'text/event-stream'},
      request: request,
    );
  }

  @override
  void close() {
    closeCount++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const textProvider = AiProvider(
    id: 'p-perf',
    name: 'Perf Provider',
    type: AiProviderType.openai,
    baseUrl: 'https://api.example.com/v1',
  );
  const textModel = AiModel(id: 'gpt-4o', name: 'GPT-4o');
  const selectedTextModel = (provider: textProvider, model: textModel);

  group('TopicAiChatNotifier 流式节流、轻量通道与会话切换 (P-P1-2 / Blocker #5)', () {
    late AiChatStorageService storage;
    late Directory tempRoot;
    late Directory managedImagesDir;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'ai_apikey_p-perf': 'sk-test'});
      final prefs = await SharedPreferences.getInstance();
      tempRoot = await Directory.systemTemp.createTemp('ai_chat_notifier_b6_');
      managedImagesDir = Directory(
        p.join(tempRoot.path, AiChatStorageService.generatedImagesDirName),
      )..createSync(recursive: true);
      storage = AiChatStorageService(
        prefs,
        generatedImagesDir: managedImagesDir,
      );
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('200 个连续高频 token 在节流窗口内合并为极少次 state 通知，首 token 即刻可见且最终文本/thinking 一字不差',
        () async {
      final controller = StreamController<AiChatChunk>();
      final notifier = TopicAiChatNotifier(
        chatService: _FakeStreamAiChatService((_) => controller.stream),
        storageService: storage,
        topicId: 601,
        requestClientFactory: _StubHttpClient.new,
        streamFlushInterval: const Duration(milliseconds: 80),
        apiKeyLoader: (_) async => 'sk-test',
      );
      addTearDown(() async {
        if (!controller.isClosed) await controller.close();
        if (notifier.mounted) notifier.dispose();
      });

      var stateNotifications = 0;
      var channelNotifications = 0;
      notifier.addListener((_) => stateNotifications++);
      void onChannelChange() => channelNotifications++;
      notifier.streamingContentListenable.addListener(onChannelChange);
      addTearDown(() {
        if (notifier.mounted) {
          notifier.streamingContentListenable.removeListener(onChannelChange);
        }
      });

      await notifier.sendMessage(
        '开始流式压测',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      stateNotifications = 0;
      channelNotifications = 0;

      // 1. 首条 thinking token 必须立即同步可见（0ms 延迟）
      controller.add(const ThinkingDelta('T0|'));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.messages.last.thinkingContent, 'T0|');
      expect(
        notifier.streamingContentListenable.value?.thinkingContent,
        'T0|',
      );
      expect(stateNotifications, 1);

      // 2. 紧接着在同一节流窗口内连续高速推入 99 个 thinking token + 100 个正文 token（共 200 个 token）
      final expectedThinking = StringBuffer('T0|');
      final expectedContent = StringBuffer();
      for (var i = 1; i < 100; i++) {
        final chunk = 'T$i|';
        expectedThinking.write(chunk);
        controller.add(ThinkingDelta(chunk));
      }
      for (var i = 0; i < 100; i++) {
        final chunk = 'C$i|';
        expectedContent.write(chunk);
        controller.add(TextDelta(chunk));
      }

      await Future<void>.delayed(Duration.zero);
      expect(stateNotifications, lessThanOrEqualTo(2));
      expect(channelNotifications, lessThanOrEqualTo(4));
      expect(notifier.debugHasActiveFlushTimer, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(notifier.debugHasActiveFlushTimer, isFalse);
      expect(
        notifier.streamingContentListenable.value?.thinkingContent,
        expectedThinking.toString(),
      );
      expect(
        notifier.streamingContentListenable.value?.content,
        expectedContent.toString(),
      );
      expect(stateNotifications, lessThanOrEqualTo(2));
      expect(channelNotifications, lessThanOrEqualTo(5));

      // 3. 流结束 onDone 立即同步提交终态，一字不差且清空轻量流式通道
      await controller.close();
      await Future<void>.delayed(Duration.zero);

      expect(notifier.debugHasActiveFlushTimer, isFalse);
      expect(notifier.streamingContentListenable.value, isNull);
      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.status, MessageStatus.completed);
      expect(
        notifier.state.messages.last.thinkingContent,
        expectedThinking.toString(),
      );
      expect(notifier.state.messages.last.content, expectedContent.toString());
      expect(stateNotifications, lessThanOrEqualTo(4));
    });

    test('stopGeneration 与 dispose 立即取消挂起 flush Timer 且停止保留已收到的半截内容',
        () async {
      final streamA = StreamController<AiChatChunk>();
      final streamB = StreamController<AiChatChunk>();
      var call = 0;
      final notifier = TopicAiChatNotifier(
        chatService: _FakeStreamAiChatService((_) {
          call++;
          return call == 1 ? streamA.stream : streamB.stream;
        }),
        storageService: storage,
        topicId: 602,
        requestClientFactory: _StubHttpClient.new,
        streamFlushInterval: const Duration(milliseconds: 120),
        apiKeyLoader: (_) async => 'sk-test',
      );
      addTearDown(() async {
        for (final c in [streamA, streamB]) {
          if (!c.isClosed) await c.close();
        }
        if (notifier.mounted) notifier.dispose();
      });

      await notifier.sendMessage(
        '测试停止',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      streamA.add(const TextDelta('首段'));
      streamA.add(const TextDelta('-中段'));
      streamA.add(const TextDelta('-未刷尾段'));
      await Future<void>.delayed(Duration.zero);

      expect(notifier.debugHasActiveFlushTimer, isTrue);

      notifier.stopGeneration();
      expect(notifier.debugHasActiveFlushTimer, isFalse);
      expect(notifier.streamingContentListenable.value, isNull);
      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.status, MessageStatus.completed);
      expect(notifier.state.messages.last.content, '首段-中段-未刷尾段');

      await notifier.sendMessage(
        '测试销毁',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      streamB.add(const TextDelta('B0'));
      streamB.add(const TextDelta('B1'));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.debugHasActiveFlushTimer, isTrue);

      notifier.dispose();
      expect(notifier.debugHasActiveFlushTimer, isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 160));
    });

    test('Blocker #5: 节流窗口内 resolveStreamingMessage、onError 与新消息抢占均完整保留未 flush 尾段',
        () async {
      final streamA = StreamController<AiChatChunk>();
      final streamB = StreamController<AiChatChunk>();
      final streamC = StreamController<AiChatChunk>();
      var call = 0;
      final notifier = TopicAiChatNotifier(
        chatService: _FakeStreamAiChatService((_) {
          call++;
          return switch (call) {
            1 => streamA.stream,
            2 => streamB.stream,
            _ => streamC.stream,
          };
        }),
        storageService: storage,
        topicId: 603,
        requestClientFactory: _StubHttpClient.new,
        streamFlushInterval: const Duration(milliseconds: 200),
        apiKeyLoader: (_) async => 'sk-test',
      );
      addTearDown(() async {
        for (final c in [streamA, streamB, streamC]) {
          if (!c.isClosed) await c.close();
        }
        if (notifier.mounted) notifier.dispose();
      });

      var stateChanges = 0;
      notifier.addListener((_) => stateChanges++);

      // 1. 40ms/200ms 节流窗口内收到 A、B 尚未 flush 时，resolveStreamingMessage 立即合并完整 AB 且不触发整表通知
      await notifier.sendMessage(
        '测试窗口内导出',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      streamA.add(const TextDelta('A'));
      streamA.add(const TextDelta('B'));
      streamA.add(const ThinkingDelta('思1'));
      await Future<void>.delayed(Duration.zero);

      expect(notifier.debugHasActiveFlushTimer, isTrue);
      // 尚未到期，published snapshot 仍只含首 token A
      expect(notifier.streamingContentListenable.value?.content, 'A');
      final beforeResolve = stateChanges;
      final resolved = notifier.resolveStreamingMessage(
        notifier.state.messages.last,
      );
      expect(resolved.content, 'AB');
      expect(resolved.thinkingContent, '思1');
      expect(stateChanges, beforeResolve);

      // 2. 节流窗口内 onError 必须完整保留尾段 AB 与思考内容
      streamA.add(const TextDelta('C'));
      streamA.addError(Exception('mid-stream failure'));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.debugHasActiveFlushTimer, isFalse);
      expect(notifier.state.messages.last.status, MessageStatus.error);
      expect(notifier.state.messages.last.content, 'ABC');
      expect(notifier.state.messages.last.thinkingContent, '思1');

      // 3. 节流窗口内新 sendMessage 抢占旧流，旧消息必须保留未 flush 尾段并收口为 completed
      await notifier.sendMessage(
        '旧消息',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      final oldAssistantId = notifier.state.messages.last.id;
      streamB.add(const TextDelta('X'));
      streamB.add(const TextDelta('Y'));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.debugHasActiveFlushTimer, isTrue);

      await notifier.sendMessage(
        '抢占新消息',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      final oldAssistant = notifier.state.messages.firstWhere(
        (m) => m.id == oldAssistantId,
      );
      expect(oldAssistant.status, MessageStatus.completed);
      expect(oldAssistant.content, 'XY');
    });

    test('Blocker #5: 流式中途 createNewSession 与 switchSession 切走再切回完整保留已生成正文且无孤儿 partial 图',
        () async {
      // 预先存一个已有会话 S0 供 switchSession 测试
      await storage.saveSessionMessages(604, 'session-existing', [
        AiChatMessage(
          id: 's0-u1',
          role: ChatRole.user,
          content: '旧会话问题',
          createdAt: DateTime(2026, 1, 1),
        ),
        AiChatMessage(
          id: 's0-a1',
          role: ChatRole.assistant,
          content: '旧会话回答',
          createdAt: DateTime(2026, 1, 1),
        ),
      ]);

      final stream1 = StreamController<AiChatChunk>();
      final stream2 = StreamController<AiChatChunk>();
      var call = 0;
      final notifier = TopicAiChatNotifier(
        chatService: _FakeStreamAiChatService((_) {
          call++;
          return call == 1 ? stream1.stream : stream2.stream;
        }),
        storageService: storage,
        topicId: 604,
        requestClientFactory: _StubHttpClient.new,
        streamFlushInterval: const Duration(milliseconds: 200),
        apiKeyLoader: (_) async => 'sk-test',
      );
      addTearDown(() async {
        for (final c in [stream1, stream2]) {
          if (!c.isClosed) await c.close();
        }
        if (notifier.mounted) notifier.dispose();
      });

      // 场景 A：流式生成中途（含未 flush 尾段 + partial 图）点击 createNewSession 再切回旧会话
      await notifier.sendMessage(
        '问题1',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      final session1Id = notifier.state.currentSessionId!;
      final partialFile1 = File(
        p.join(managedImagesDir.path, '1700000000001_aaaaaaaa.png'),
      )..writeAsBytesSync(const [1, 2, 3, 4]);

      stream1.add(const TextDelta('首段正文'));
      stream1.add(
        ImageGenerated(
          localPath: partialFile1.path,
          mimeType: 'image/png',
          partialImageIndex: 0,
        ),
      );
      stream1.add(const TextDelta('-未刷尾段'));
      await Future<void>.delayed(Duration.zero);
      expect(partialFile1.existsSync(), isTrue);

      notifier.createNewSession();
      final session2Id = notifier.state.currentSessionId!;
      expect(session2Id, isNot(session1Id));
      expect(notifier.state.messages, isEmpty);
      // partial 临时图已被清理
      expect(partialFile1.existsSync(), isFalse);

      // 立刻切回 session1（同步）与等异步写盘完成后持久化检验，正文均完整保留且无 partial 附件
      notifier.switchSession(session1Id);
      expect(notifier.state.messages.last.content, '首段正文-未刷尾段');
      expect(
        notifier.state.messages.last.attachments ?? const [],
        isEmpty,
      );

      await storage.debugWaitForPendingMutations();
      final persisted1 = storage.loadSessionMessages(session1Id);
      expect(persisted1.last.content, '首段正文-未刷尾段');
      expect(persisted1.last.attachments ?? const [], isEmpty);

      // 场景 B：在 session2 流式生成中途通过 switchSession 切回 session1，再切回 session2 完整保留
      notifier.switchSession(session2Id);
      await notifier.sendMessage(
        '问题2',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      final partialFile2 = File(
        p.join(managedImagesDir.path, '1700000000002_bbbbbbbb.png'),
      )..writeAsBytesSync(const [5, 6, 7, 8]);
      stream2.add(const TextDelta('会话二首段'));
      stream2.add(
        ImageGenerated(
          localPath: partialFile2.path,
          mimeType: 'image/png',
          partialImageIndex: 0,
        ),
      );
      stream2.add(const TextDelta('+会话二尾段'));
      await Future<void>.delayed(Duration.zero);

      notifier.switchSession(session1Id);
      expect(partialFile2.existsSync(), isFalse);
      await storage.debugWaitForPendingMutations();

      notifier.switchSession(session2Id);
      expect(notifier.state.messages.last.content, '会话二首段+会话二尾段');
      expect(notifier.state.messages.last.attachments ?? const [], isEmpty);

      final persisted2 = storage.loadSessionMessages(session2Id);
      expect(persisted2.last.content, '会话二首段+会话二尾段');
      expect(persisted2.last.attachments ?? const [], isEmpty);
    });
  });

  group('AiChatService 生成图所有权交接与取消清理 (Blocker #1)', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ai_image_handoff_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    const imageProvider = AiProvider(
      id: 'p-img',
      name: 'Image Provider',
      type: AiProviderType.openai,
      baseUrl: 'https://api.example.com/v1',
    );
    final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 9, 8, 7, 6]);
    final b64Payload = base64Encode(pngBytes);

    AiChatMessage drawPrompt() => AiChatMessage(
          id: 'draw-1',
          role: ChatRole.user,
          content: '画一只小猫',
          createdAt: DateTime(2026, 1, 1),
        );

    test('(a) 写盘成功后、最终 onData 执行前取消，未交付图片文件被自动删除', () async {
      final service = AiChatService()
        ..debugGeneratedImagesDirProvider = () async => tempDir;

      final received = <AiChatChunk>[];
      String? savedPath;
      Future<void>? cancelFuture;
      late StreamSubscription<AiChatChunk> sub;

      service.debugBeforeDeliverImageChunk = (chunk) {
        savedPath = chunk.localPath;
        expect(File(chunk.localPath).existsSync(), isTrue);
        // 就在送达最终 onData 前一刻取消订阅
        cancelFuture = sub.cancel();
      };

      final stream = service.sendChatStream(
        provider: imageProvider,
        model: 'gpt-image-1',
        apiKey: 'sk-test',
        messages: [drawPrompt()],
        requestClient: _MockOpenAiImageHttpClient(b64Payload),
      );
      sub = stream.listen(received.add);

      // 等待钩子触发并完成 cancelFuture
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (cancelFuture == null && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(cancelFuture, isNotNull);
      await cancelFuture;

      expect(savedPath, isNotNull);
      expect(received, isEmpty);
      expect(File(savedPath!).existsSync(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test('(b) 订阅 pause() 期间写盘并入队后 cancel()，未交付图片文件被自动删除', () async {
      final writeCompleted = Completer<File>();
      final service = AiChatService();
      service.debugGeneratedImagesDirProvider = () async => tempDir;
      service.debugWriteImageBytes = (file, bytes) async {
        await file.writeAsBytes(bytes);
        if (!writeCompleted.isCompleted) {
          writeCompleted.complete(file);
        }
      };

      final received = <AiChatChunk>[];
      final stream = service.sendChatStream(
        provider: imageProvider,
        model: 'gpt-image-1',
        apiKey: 'sk-test',
        messages: [drawPrompt()],
        requestClient: _MockOpenAiImageHttpClient(b64Payload),
      );
      final sub = stream.listen(received.add);
      sub.pause();

      final writtenFile = await writeCompleted.future;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(writtenFile.existsSync(), isTrue);
      expect(received, isEmpty);

      await sub.cancel();
      expect(received, isEmpty);
      expect(writtenFile.existsSync(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test('(c) 正常送达 onData 后所有权移交下游，文件完整保留且字节无损', () async {
      final service = AiChatService()
        ..debugGeneratedImagesDirProvider = () async => tempDir;

      final receivedImages = <ImageGenerated>[];
      final done = Completer<void>();
      final stream = service.sendChatStream(
        provider: imageProvider,
        model: 'gpt-image-1',
        apiKey: 'sk-test',
        messages: [drawPrompt()],
        requestClient: _MockOpenAiImageHttpClient(b64Payload),
      );
      stream.listen(
        (chunk) {
          if (chunk is ImageGenerated) receivedImages.add(chunk);
        },
        onDone: done.complete,
      );

      await done.future;
      expect(receivedImages, hasLength(1));
      final savedFile = File(receivedImages.single.localPath);
      expect(savedFile.existsSync(), isTrue);
      expect(savedFile.readAsBytesSync(), pngBytes);
    });
  });

  group('AiChatService 异步序列化与有界 LRU 本地附件编码缓存 (P-P1-16)', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ai_chat_service_perf_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    AiChatMessage userMsgWithImage(String text, String localPath) {
      return AiChatMessage(
        id: 'u-${text.hashCode}',
        role: ChatRole.user,
        content: text,
        createdAt: DateTime(2026, 1, 1),
        attachments: [
          AiChatAttachment(mimeType: 'image/png', localPath: localPath),
        ],
      );
    }

    test('跨 4 条协议路径多轮携带相同本地图片仅读盘与编码 1 次，精确校验 JSON 字段、同尺寸/异尺寸修改失效与缺图降级',
        () async {
      final imgFile = File(p.join(tempDir.path, 'sample.png'));
      final initialBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);
      imgFile.writeAsBytesSync(initialBytes);
      final initialB64 = base64Encode(initialBytes);

      var readCount = 0;
      var encodeCount = 0;
      final service = AiChatService()
        ..debugReadAttachmentBytes = (file) async {
          readCount++;
          return file.readAsBytes();
        }
        ..debugEncodeAttachmentBase64 = (bytes) async {
          encodeCount++;
          return base64Encode(bytes);
        };

      final mockClient = _CapturingSseHttpClient();
      const openaiProvider = AiProvider(
        id: 'p-openai',
        name: 'OpenAI',
        type: AiProviderType.openai,
        baseUrl: 'https://api.example.com/v1',
      );
      const responsesProvider = AiProvider(
        id: 'p-resp',
        name: 'OpenAI Responses',
        type: AiProviderType.openaiResponse,
        baseUrl: 'https://api.example.com/v1',
      );
      const geminiProvider = AiProvider(
        id: 'p-gemini',
        name: 'Gemini',
        type: AiProviderType.gemini,
        baseUrl: 'https://gemini.example.com',
      );
      const anthropicProvider = AiProvider(
        id: 'p-anthropic',
        name: 'Anthropic',
        type: AiProviderType.anthropic,
        baseUrl: 'https://anthropic.example.com/v1',
      );
      const providers = [
        openaiProvider,
        responsesProvider,
        geminiProvider,
        anthropicProvider,
      ];

      final history = [userMsgWithImage('看这张图', imgFile.path)];

      for (final provider in providers) {
        await service
            .sendChatStream(
              provider: provider,
              model: 'test-model',
              apiKey: 'sk-test',
              messages: history,
              requestClient: mockClient,
            )
            .drain<void>();
      }

      expect(readCount, 1);
      expect(encodeCount, 1);
      expect(service.debugAttachmentCacheEntryCount, 1);
      expect(mockClient.capturedBodies, hasLength(4));

      // 逐协议解析真实 JSON 断言 MIME 类型、协议字段位置与正文文本
      // 1) OpenAI Chat Completions
      final openAiJson =
          jsonDecode(mockClient.capturedBodies[0]) as Map<String, dynamic>;
      final openAiContent =
          (openAiJson['messages'] as List<dynamic>).single['content']
              as List<dynamic>;
      expect(
        openAiContent.any((p) => p['type'] == 'text' && p['text'] == '看这张图'),
        isTrue,
      );
      expect(
        openAiContent.any(
          (p) =>
              p['type'] == 'image_url' &&
              (p['image_url'] as Map<String, dynamic>)['url'] ==
                  'data:image/png;base64,$initialB64',
        ),
        isTrue,
      );

      // 2) OpenAI Responses
      final respJson =
          jsonDecode(mockClient.capturedBodies[1]) as Map<String, dynamic>;
      final respContent =
          (respJson['input'] as List<dynamic>).single['content']
              as List<dynamic>;
      expect(
        respContent.any(
          (p) => p['type'] == 'input_text' && p['text'] == '看这张图',
        ),
        isTrue,
      );
      expect(
        respContent.any(
          (p) =>
              p['type'] == 'input_image' &&
              p['image_url'] == 'data:image/png;base64,$initialB64',
        ),
        isTrue,
      );

      // 3) Gemini
      final geminiJson =
          jsonDecode(mockClient.capturedBodies[2]) as Map<String, dynamic>;
      final geminiParts =
          (geminiJson['contents'] as List<dynamic>).single['parts']
              as List<dynamic>;
      expect(geminiParts.any((p) => p['text'] == '看这张图'), isTrue);
      final geminiInlinePart = geminiParts.firstWhere(
        (p) =>
            p is Map<String, dynamic> &&
            (p.containsKey('inlineData') || p.containsKey('inline_data')),
      ) as Map<String, dynamic>;
      final inlineData =
          (geminiInlinePart['inlineData'] ?? geminiInlinePart['inline_data'])
              as Map<String, dynamic>;
      expect(inlineData['mimeType'] ?? inlineData['mime_type'], 'image/png');
      expect(inlineData['data'], initialB64);

      // 4) Anthropic
      final anthropicJson =
          jsonDecode(mockClient.capturedBodies[3]) as Map<String, dynamic>;
      final anthropicBlocks =
          (anthropicJson['messages'] as List<dynamic>).single['content']
              as List<dynamic>;
      expect(
        anthropicBlocks.any((b) => b['type'] == 'text' && b['text'] == '看这张图'),
        isTrue,
      );
      final anthropicImg = anthropicBlocks.firstWhere(
        (b) => b['type'] == 'image',
      ) as Map<String, dynamic>;
      final source = anthropicImg['source'] as Map<String, dynamic>;
      expect(source['type'], 'base64');
      expect(source['media_type'], 'image/png');
      expect(source['data'], initialB64);

      // 同尺寸修改（相同 8 字节但内容变化 + mtime 推进）自动失效重新编码
      final originalMtime = imgFile.lastModifiedSync();
      final sameSizeBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 9, 8, 7, 6]);
      expect(sameSizeBytes.length, initialBytes.length);
      imgFile.writeAsBytesSync(sameSizeBytes);
      imgFile.setLastModifiedSync(originalMtime.add(const Duration(seconds: 2)));
      final sameSizeB64 = base64Encode(sameSizeBytes);

      await service
          .sendChatStream(
            provider: openaiProvider,
            model: 'test-model',
            apiKey: 'sk-test',
            messages: history,
            requestClient: mockClient,
          )
          .drain<void>();

      expect(readCount, 2);
      expect(encodeCount, 2);
      expect(service.debugAttachmentCacheEntryCount, 1);
      expect(mockClient.capturedBodies.last, contains(sameSizeB64));
      expect(mockClient.capturedBodies.last, isNot(contains(initialB64)));

      // 异尺寸修改同样失效并覆写旧缓存
      final updatedBytes = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        9,
        8,
        7,
        6,
        5,
        4,
        3,
        2,
        1,
      ]);
      imgFile.writeAsBytesSync(updatedBytes);
      final updatedB64 = base64Encode(updatedBytes);

      await service
          .sendChatStream(
            provider: openaiProvider,
            model: 'test-model',
            apiKey: 'sk-test',
            messages: history,
            requestClient: mockClient,
          )
          .drain<void>();

      expect(readCount, 3);
      expect(encodeCount, 3);
      expect(service.debugAttachmentCacheEntryCount, 1);
      expect(mockClient.capturedBodies.last, contains(updatedB64));

      // 删除文件后 4 条协议均安全跳过附件且完整保留正文，旧缓存清空
      imgFile.deleteSync();
      final bodiesBeforeDelete = mockClient.capturedBodies.length;
      for (final provider in providers) {
        await service
            .sendChatStream(
              provider: provider,
              model: 'test-model',
              apiKey: 'sk-test',
              messages: history,
              requestClient: mockClient,
            )
            .drain<void>();
      }

      expect(readCount, 3);
      expect(encodeCount, 3);
      expect(service.debugAttachmentCacheEntryCount, 0);
      final afterDeleteBodies = mockClient.capturedBodies.sublist(
        bodiesBeforeDelete,
      );
      expect(afterDeleteBodies, hasLength(4));
      for (final body in afterDeleteBodies) {
        expect(body, contains('看这张图'));
        expect(body, isNot(contains(updatedB64)));
        expect(body, isNot(contains('image/png')));
      }
    });

    test('超阈值大文件真实经 Isolate.run 编码且缓存超上限自动 LRU 淘汰', () async {
      final f1 = File(p.join(tempDir.path, 'big1.png'));
      final f2 = File(p.join(tempDir.path, 'f2.png'));
      final f3 = File(p.join(tempDir.path, 'f3.png'));

      final bigBytes = Uint8List.fromList(
        List<int>.generate(70 * 1024, (i) => i % 251),
      );
      f1.writeAsBytesSync(bigBytes);
      f2.writeAsBytesSync(Uint8List.fromList([11, 12, 13, 14]));
      f3.writeAsBytesSync(Uint8List.fromList([21, 22, 23, 24, 25]));

      final readPaths = <String>[];
      final service = AiChatService()
        ..debugConfigureAttachmentCache(maxEntries: 2)
        ..debugReadAttachmentBytes = (file) async {
          readPaths.add(p.basename(file.path));
          return file.readAsBytes();
        };

      final mockClient = _CapturingSseHttpClient();

      Future<void> sendWith(File file) {
        return service
            .sendChatStream(
              provider: textProvider,
              model: 'gpt-4o',
              apiKey: 'sk-test',
              messages: [userMsgWithImage('check', file.path)],
              requestClient: mockClient,
            )
            .drain<void>();
      }

      await sendWith(f1);
      expect(mockClient.capturedBodies.last, contains(base64Encode(bigBytes)));
      expect(readPaths, ['big1.png']);

      await sendWith(f2);
      await sendWith(f1);
      expect(readPaths, ['big1.png', 'f2.png']);
      expect(service.debugAttachmentCacheEntryCount, 2);

      await sendWith(f3);
      expect(service.debugAttachmentCacheEntryCount, 2);
      expect(readPaths, ['big1.png', 'f2.png', 'f3.png']);

      await sendWith(f1);
      expect(readPaths, ['big1.png', 'f2.png', 'f3.png']);
      await sendWith(f2);
      expect(readPaths, ['big1.png', 'f2.png', 'f3.png', 'f2.png']);
    });

    test('异步读盘挂起期间取消流订阅立即中止后续附件读取、不发起 HTTP 请求且关闭 client', () async {
      final f1 = File(p.join(tempDir.path, 'c1.png'))
        ..writeAsBytesSync(const [1, 2, 3]);
      final f2 = File(p.join(tempDir.path, 'c2.png'))
        ..writeAsBytesSync(const [4, 5, 6]);

      final firstReadStarted = Completer<void>();
      final releaseFirstRead = Completer<void>();
      final readFiles = <String>[];

      final service = AiChatService()
        ..debugReadAttachmentBytes = (file) async {
          readFiles.add(p.basename(file.path));
          if (!firstReadStarted.isCompleted) {
            firstReadStarted.complete();
            await releaseFirstRead.future;
          }
          return file.readAsBytes();
        };

      final mockClient = _CapturingSseHttpClient();
      final stream = service.sendChatStream(
        provider: textProvider,
        model: 'gpt-4o',
        apiKey: 'sk-test',
        messages: [
          AiChatMessage(
            id: 'multi-att',
            role: ChatRole.user,
            content: '两张图',
            createdAt: DateTime(2026, 1, 1),
            attachments: [
              AiChatAttachment(mimeType: 'image/png', localPath: f1.path),
              AiChatAttachment(mimeType: 'image/png', localPath: f2.path),
            ],
          ),
        ],
        requestClient: mockClient,
      );

      final sub = stream.listen((_) {});
      await firstReadStarted.future;

      final cancelFuture = sub.cancel();
      releaseFirstRead.complete();
      await cancelFuture;
      await Future<void>.delayed(Duration.zero);

      expect(readFiles, ['c1.png']);
      expect(mockClient.capturedBodies, isEmpty);
      expect(service.debugAttachmentCacheEntryCount, 0);
      expect(mockClient.closeCount, 1);
    });

    test('可控挂起编码器在编码期间取消，断言未发 HTTP、未写缓存且请求级 client 已关闭', () async {
      final f1 = File(p.join(tempDir.path, 'enc_cancel.png'))
        ..writeAsBytesSync(const [10, 20, 30, 40]);

      final encodeStarted = Completer<void>();
      final releaseEncode = Completer<String>();
      final service = AiChatService()
        ..debugEncodeAttachmentBase64 = (bytes) {
          if (!encodeStarted.isCompleted) encodeStarted.complete();
          return releaseEncode.future;
        };

      final mockClient = _CapturingSseHttpClient();
      final stream = service.sendChatStream(
        provider: textProvider,
        model: 'gpt-4o',
        apiKey: 'sk-test',
        messages: [userMsgWithImage('编码期间取消', f1.path)],
        requestClient: mockClient,
      );

      final sub = stream.listen((_) {});
      await encodeStarted.future;

      final cancelFuture = sub.cancel();
      releaseEncode.complete(base64Encode(const [10, 20, 30, 40]));
      await cancelFuture;
      await Future<void>.delayed(Duration.zero);

      expect(mockClient.capturedBodies, isEmpty);
      expect(service.debugAttachmentCacheEntryCount, 0);
      expect(mockClient.closeCount, 1);
    });

    test('挂起非流式 HTTP 请求仅在 client.close() 时解除阻塞，直接 await sub.cancel() 立即触发 close(1) 并返回',
        () async {
      final service = AiChatService();
      final blockingClient = _BlockingUntilCloseHttpClient();
      final stream = service.sendChatStream(
        provider: textProvider,
        model: 'dall-e-3',
        apiKey: 'sk-test',
        messages: [
          AiChatMessage(
            id: 'draw-blocking',
            role: ChatRole.user,
            content: '画一只白鹭',
            createdAt: DateTime(2026, 1, 1),
          ),
        ],
        requestClient: blockingClient,
      );

      final sub = stream.listen((_) {});
      await blockingClient.sendStarted.future;
      expect(blockingClient.closeCount, 0);

      // 不从外部手动放行：cancel() 必须先关闭请求级 client 打断在途 HTTP 才能立刻返回
      await sub.cancel().timeout(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);

      expect(blockingClient.closeCount, 1);
    });

    test('真实 AiChatService + TopicAiChatNotifier 联调：自然结束、stopGeneration 与异常结束总 closeCount 均严格等于 1',
        () async {
      SharedPreferences.setMockInitialValues({'ai_apikey_p-perf': 'sk-test'});
      final prefs = await SharedPreferences.getInstance();
      final storage = AiChatStorageService(prefs);
      final service = AiChatService();

      late http.Client Function() nextClientFactory;
      final notifier = TopicAiChatNotifier(
        chatService: service,
        storageService: storage,
        topicId: 699,
        requestClientFactory: () => nextClientFactory(),
        apiKeyLoader: (_) async => 'sk-test',
      );
      addTearDown(() {
        if (notifier.mounted) notifier.dispose();
      });

      Future<void> waitUntilIdle() async {
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (notifier.state.isGenerating && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      // 1) 自然结束：真实 SSE 完整接收后关闭 client 精确 1 次
      final clientDone = _MockOpenAiSseHttpClient('真实联调回复');
      nextClientFactory = () => clientDone;
      await notifier.sendMessage(
        '第一问',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      await waitUntilIdle();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.status, MessageStatus.completed);
      expect(notifier.state.messages.last.content, '真实联调回复');
      expect(clientDone.closeCount, 1);

      // 2) 中途 stopGeneration()：挂起请求被立即关闭打断且总 closeCount 精确为 1、Zone 零异常
      final clientStop = _BlockingUntilCloseHttpClient();
      nextClientFactory = () => clientStop;
      final zoneErrors = <Object>[];
      await runZonedGuarded<Future<void>>(
        () async {
          await notifier.sendMessage(
            '第二问',
            ContextScope.first5,
            selectedModel: selectedTextModel,
          );
          await clientStop.sendStarted.future;
          expect(clientStop.closeCount, 0);

          notifier.stopGeneration();
          await Future<void>.delayed(const Duration(milliseconds: 30));
        },
        (error, _) => zoneErrors.add(error),
      );

      expect(zoneErrors, isEmpty);
      expect(notifier.state.isGenerating, isFalse);
      expect(clientStop.closeCount, 1);

      // 3) 异常结束：onError 路径同样精确关闭 1 次
      final clientErr = _MockOpenAiSseHttpClient(
        '',
        failWithError: http.ClientException('upstream boom'),
      );
      nextClientFactory = () => clientErr;
      await notifier.sendMessage(
        '第三问',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      await waitUntilIdle();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.status, MessageStatus.error);
      expect(clientErr.closeCount, 1);

      // dispose 不应再次关闭已完成的请求级 client
      notifier.dispose();
      expect(clientDone.closeCount, 1);
      expect(clientStop.closeCount, 1);
      expect(clientErr.closeCount, 1);
    });

    test('未移交所有权流在 onListen 同步调用 stopGeneration 时，requestClient 总 closeCount 仍严格等于 1',
        () async {
      SharedPreferences.setMockInitialValues({'ai_apikey_p-perf': 'sk-test'});
      final prefs = await SharedPreferences.getInstance();
      final storage = AiChatStorageService(prefs);

      final clients = <_StubHttpClient>[];
      late TopicAiChatNotifier notifier;
      late final StreamController<AiChatChunk> controller;
      controller = StreamController<AiChatChunk>(
        onListen: () {
          notifier.stopGeneration();
        },
      );

      notifier = TopicAiChatNotifier(
        chatService: _FakeStreamAiChatService((_) => controller.stream),
        storageService: storage,
        topicId: 700,
        requestClientFactory: () {
          final client = _StubHttpClient();
          clients.add(client);
          return client;
        },
        apiKeyLoader: (_) async => 'sk-test',
      );
      addTearDown(() async {
        if (!controller.isClosed) await controller.close();
        if (notifier.mounted) notifier.dispose();
      });

      await notifier.sendMessage(
        '同步停止测试',
        ContextScope.first5,
        selectedModel: selectedTextModel,
      );
      await Future<void>.delayed(Duration.zero);

      expect(clients, hasLength(1));
      expect(clients.single.closeCount, 1);
      expect(notifier.state.isGenerating, isFalse);

      notifier.dispose();
      expect(clients.single.closeCount, 1);
    });
  });
}
