import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _StubHttpClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    throw UnimplementedError();
  }
}

class _MockOpenAiImageHttpClient extends http.BaseClient {
  _MockOpenAiImageHttpClient(this._b64Payload);

  final String _b64Payload;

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
}

class _FakeImageAiChatService extends AiChatService {
  _FakeImageAiChatService(this._streamFactory);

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const imageProvider = AiProvider(
    id: 'p-img',
    name: 'Image Provider',
    type: AiProviderType.openai,
    baseUrl: 'https://api.example.com/v1',
  );
  const imageModel = AiModel(
    id: 'gpt-image-1',
    name: 'Image Model',
    output: [Modality.image],
  );
  const selectedImageModel = (provider: imageProvider, model: imageModel);

  late Directory tempRoot;
  late Directory managedDir;
  late Directory albumDir;
  late Directory prefixDecoyDir;
  late SharedPreferences prefs;
  late AiChatStorageService storage;
  var generatedSeq = 1;

  File createFile(Directory dir, String name) {
    final file = File(p.join(dir.path, name));
    file.writeAsBytesSync(const [1, 2, 3, 4]);
    return file;
  }

  File createGeneratedFile(Directory dir, {String ext = 'png'}) {
    final hex = (generatedSeq++).toRadixString(16).padLeft(8, '0');
    return createFile(dir, '1700000000000_$hex.$ext');
  }

  AiChatMessage imageMsg(String id, List<String> paths) {
    return AiChatMessage(
      id: id,
      role: ChatRole.assistant,
      content: '',
      createdAt: DateTime(2026, 1, 1),
      status: MessageStatus.completed,
      attachments: [
        for (final path in paths)
          AiChatAttachment(mimeType: 'image/png', localPath: path),
      ],
    );
  }

  setUp(() async {
    generatedSeq = 1;
    SharedPreferences.setMockInitialValues({'ai_apikey_p-img': 'sk-test'});
    prefs = await SharedPreferences.getInstance();
    tempRoot = await Directory.systemTemp.createTemp('ai_orphan_images_test_');
    managedDir = Directory(
      p.join(tempRoot.path, AiChatStorageService.generatedImagesDirName),
    )..createSync(recursive: true);
    albumDir = Directory(p.join(tempRoot.path, 'user_album'))
      ..createSync(recursive: true);
    prefixDecoyDir = Directory(
      p.join(tempRoot.path, '${AiChatStorageService.generatedImagesDirName}_backup'),
    )..createSync(recursive: true);

    storage = AiChatStorageService(
      prefs,
      generatedImagesDir: managedDir,
    );
  });

  tearDown(() async {
    storage.debugBeforeDeleteFile = null;
    storage.debugTrustedSystemRootAliases = null;
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  group('AiChatStorageService 孤儿生成图清理 (L-P2-9)', () {
    test('删除会话清理孤儿生成图，保留他会话仍引用文件并严禁误删目录外与路径穿越文件', () async {
      final onlyS1 = createGeneratedFile(managedDir);
      final shared = createGeneratedFile(managedDir);
      final albumPhoto = createFile(albumDir, 'photo.jpg');
      final traversalTarget = createFile(albumDir, 'secret.jpg');
      final prefixDecoy = createGeneratedFile(prefixDecoyDir);

      final traversalPath = p.join(
        managedDir.path,
        '..',
        'user_album',
        'secret.jpg',
      );

      await storage.saveSessionMessages(1, 's1', [
        imageMsg('m1', [
          onlyS1.path,
          shared.path,
          albumPhoto.path,
          traversalPath,
          prefixDecoy.path,
        ]),
      ]);
      await storage.saveSessionMessages(2, 's2', [
        imageMsg('m2', [shared.path]),
      ]);

      await storage.deleteSession(1, 's1');

      expect(onlyS1.existsSync(), isFalse);
      expect(shared.existsSync(), isTrue);
      expect(albumPhoto.existsSync(), isTrue);
      expect(traversalTarget.existsSync(), isTrue);
      expect(prefixDecoy.existsSync(), isTrue);
    });

    test('更新会话消息覆写/移除旧图片时清理不再被引用的生成图', () async {
      final oldImg = createGeneratedFile(managedDir);
      final keepImg = createGeneratedFile(managedDir);

      await storage.saveSessionMessages(1, 's1', [
        imageMsg('m1', [oldImg.path, keepImg.path]),
      ]);
      await storage.saveSessionMessages(1, 's1', [
        imageMsg('m1', [keepImg.path]),
      ]);

      expect(oldImg.existsSync(), isFalse);
      expect(keepImg.existsSync(), isTrue);
    });

    test('enforceLimit LRU 淘汰旧会话时清理被淘汰会话的孤儿生成图', () async {
      final img1 = createGeneratedFile(managedDir);
      final img2 = createGeneratedFile(managedDir);
      final img3 = createGeneratedFile(managedDir);

      await storage.setMaxSessions(2);
      await storage.saveSessionMessages(1, 's1', [imageMsg('m1', [img1.path])]);
      await storage.saveSessionMessages(1, 's2', [imageMsg('m2', [img2.path])]);
      await storage.saveSessionMessages(1, 's3', [imageMsg('m3', [img3.path])]);

      expect(img1.existsSync(), isFalse);
      expect(img2.existsSync(), isTrue);
      expect(img3.existsSync(), isTrue);
    });

    test('deleteAllTopicSessions 与 deleteAllSessions 清理所有孤儿生成图且保护目录外文件', () async {
      final t1Only = createGeneratedFile(managedDir);
      final crossTopicShared = createGeneratedFile(managedDir);
      final t2Only = createGeneratedFile(managedDir);
      final albumOutside = createFile(albumDir, 'keep_album.png');

      await storage.saveSessionMessages(10, 's10', [
        imageMsg('m10', [t1Only.path, crossTopicShared.path, albumOutside.path]),
      ]);
      await storage.saveSessionMessages(20, 's20', [
        imageMsg('m20', [crossTopicShared.path, t2Only.path]),
      ]);

      await storage.deleteAllTopicSessions(10);
      expect(t1Only.existsSync(), isFalse);
      expect(crossTopicShared.existsSync(), isTrue);
      expect(t2Only.existsSync(), isTrue);
      expect(albumOutside.existsSync(), isTrue);

      await storage.deleteAllSessions();
      expect(crossTopicShared.existsSync(), isFalse);
      expect(t2Only.existsSync(), isFalse);
      expect(albumOutside.existsSync(), isTrue);
    });

    test('异步删除窗口内并发保存会话 B 引用同一图片时绝不误删 B 的图片', () async {
      final sharedImg = createGeneratedFile(managedDir);
      await storage.saveSessionMessages(1, 's1', [
        imageMsg('m1', [sharedImg.path]),
      ]);

      final deleteHookEntered = Completer<void>();
      final allowDelete = Completer<void>();
      storage.debugBeforeDeleteFile = (file) async {
        if (!deleteHookEntered.isCompleted) {
          deleteHookEntered.complete();
        }
        await allowDelete.future;
      };

      // s1 删除扫描完成后停在真正 file.delete() 之前的异步窗口
      final deleteFuture = storage.deleteSession(1, 's1');
      await deleteHookEntered.future;

      // 并发保存会话 B，引用同一张本地图片
      final saveFuture = storage.saveSessionMessages(2, 's2', [
        imageMsg('m2', [sharedImg.path]),
      ]);

      // 放行 s1 的异步删除，等待两者全部完成
      allowDelete.complete();
      await Future.wait([deleteFuture, saveFuture]);

      expect(sharedImg.existsSync(), isTrue);
      expect(sharedImg.readAsBytesSync(), const [1, 2, 3, 4]);
      expect(
        AiChatStorageService.extractLocalPaths(storage.loadSessionMessages('s2')),
        contains(sharedImg.path),
      );
    });

    test('生成图根目录为符号链接/重解析点或含非生成图命名/子目录文件时严禁误删', () async {
      // 1. 根目录本身为指向外部相册的符号链接/重解析点：拒绝任何自动删除
      final symlinkRoot = Link(
        p.join(tempRoot.path, 'symlink_${AiChatStorageService.generatedImagesDirName}'),
      )..createSync(albumDir.path);
      addTearDown(() {
        if (symlinkRoot.existsSync()) {
          symlinkRoot.deleteSync();
        }
      });

      final albumPhoto = createFile(albumDir, 'vacation.jpg');
      final albumLooksLikeGenerated = createGeneratedFile(albumDir);
      final viaLinkPhoto = p.join(symlinkRoot.path, p.basename(albumPhoto.path));
      final viaLinkGenerated = p.join(
        symlinkRoot.path,
        p.basename(albumLooksLikeGenerated.path),
      );

      final symlinkStorage = AiChatStorageService(
        prefs,
        generatedImagesDir: Directory(symlinkRoot.path),
      );
      await symlinkStorage.saveSessionMessages(30, 's-link', [
        imageMsg('m-link', [
          albumPhoto.path,
          albumLooksLikeGenerated.path,
          viaLinkPhoto,
          viaLinkGenerated,
        ]),
      ]);
      await symlinkStorage.deleteSession(30, 's-link');

      expect(albumPhoto.existsSync(), isTrue);
      expect(albumLooksLikeGenerated.existsSync(), isTrue);

      // 2. 真实受管目录中：仅清理顶层符合生成图命名规范的文件，
      // 非生成图命名的手工文件与子目录内文件一律保护。
      final normalGenerated = createGeneratedFile(managedDir);
      final manualPhotoInManaged = createFile(managedDir, 'manual_photo.png');
      final nestedDir = Directory(p.join(managedDir.path, 'nested'))
        ..createSync(recursive: true);
      final nestedGenerated = createGeneratedFile(nestedDir);

      await storage.saveSessionMessages(31, 's-real', [
        imageMsg('m-real', [
          normalGenerated.path,
          manualPhotoInManaged.path,
          nestedGenerated.path,
        ]),
      ]);
      await storage.deleteSession(31, 's-real');

      expect(normalGenerated.existsSync(), isFalse);
      expect(manualPhotoInManaged.existsSync(), isTrue);
      expect(nestedGenerated.existsSync(), isTrue);
    });

    test('跨入口双实例共享互斥队列与保护计数：第二实例 deleteAllSessions 阻塞在图 Y 时第一实例保存会话 B，放行前未落盘且放行后完整保留 B 与图 X', () async {
      final imgY = createGeneratedFile(managedDir);
      final imgX = createGeneratedFile(managedDir);
      imgX.writeAsBytesSync(const [9, 8, 7, 6, 5, 4]);

      // 模拟另一入口独立构造的第二个 AiChatStorageService 实例（与第一实例共享同一 SharedPreferences）
      final secondInstance = AiChatStorageService(
        prefs,
        generatedImagesDir: managedDir,
      );

      await storage.saveSessionMessages(1, 's1', [
        imageMsg('m1', [imgY.path, imgX.path]),
      ]);

      final yHookEntered = Completer<void>();
      final allowYDelete = Completer<void>();
      secondInstance.debugBeforeDeleteFile = (file) async {
        if (p.equals(file.path, imgY.path) && !yHookEntered.isCompleted) {
          yHookEntered.complete();
          await allowYDelete.future;
        }
      };

      // 由第二实例执行持有 Y、X 两个候选文件的 deleteAllSessions() 并停在图 Y 屏障处
      final deleteAllFuture = secondInstance.deleteAllSessions();
      await yHookEntered.future;

      // 阻塞期间：由第一实例提交引用图 X 的新会话 B
      final saveBFuture = storage.saveSessionMessages(
        2,
        'sB',
        [imageMsg('mB', [imgX.path])],
        topicTitle: 'Topic B',
      );
      await Future<void>.delayed(Duration.zero);

      // 放行前先断言会话 B 尚未落盘（独立检出两实例共享同一串行互斥队列）
      expect(storage.loadSessionMessages('sB'), isEmpty);
      expect(storage.getTopicSessions(2), isEmpty);

      // 放行后断言 Y 被删、B 的索引/附件与图 X 原始字节完整保留（独立检出两实例共享保护计数）
      allowYDelete.complete();
      await Future.wait([deleteAllFuture, saveBFuture]);

      expect(imgY.existsSync(), isFalse);
      expect(imgX.existsSync(), isTrue);
      expect(imgX.readAsBytesSync(), const [9, 8, 7, 6, 5, 4]);
      expect(storage.getTotalSessionCount(), 1);
      expect(storage.getTopicSessions(2).map((s) => s.id), ['sB']);
      expect(
        AiChatStorageService.extractLocalPaths(storage.loadSessionMessages('sB')),
        contains(imgX.path),
      );
    });

    test('候选扫描后删除前若受管目录被替换为指向外部目录的符号链接，最终同步安全复核立即中止并保留外部文件', () async {
      final replaceableManagedDir = Directory(
        p.join(tempRoot.path, 'swap_${AiChatStorageService.generatedImagesDirName}'),
      )..createSync(recursive: true);
      final genFile = createGeneratedFile(replaceableManagedDir);
      final externalSameName = File(
        p.join(albumDir.path, p.basename(genFile.path)),
      )..writeAsBytesSync(const [42, 43, 44, 45]);

      final swapStorage = AiChatStorageService(
        prefs,
        generatedImagesDir: replaceableManagedDir,
      );
      await swapStorage.saveSessionMessages(43, 's-swap', [
        imageMsg('m-swap', [genFile.path]),
      ]);

      final hookEntered = Completer<void>();
      final allowContinue = Completer<void>();
      Link? swappedLink;
      addTearDown(() {
        swapStorage.debugBeforeDeleteFile = null;
        final link = swappedLink;
        if (link != null && link.existsSync()) {
          link.deleteSync();
        }
      });

      swapStorage.debugBeforeDeleteFile = (file) async {
        // 候选已扫描完成，在真正同步删除前将受管目录掉包为指向外部相册的符号链接
        replaceableManagedDir.deleteSync(recursive: true);
        swappedLink = Link(replaceableManagedDir.path)
          ..createSync(albumDir.path);
        if (!hookEntered.isCompleted) hookEntered.complete();
        await allowContinue.future;
      };

      final deleteFuture = swapStorage.deleteSession(43, 's-swap');
      await hookEntered.future;
      allowContinue.complete();
      await deleteFuture;

      expect(externalSameName.existsSync(), isTrue);
      expect(externalSameName.readAsBytesSync(), const [42, 43, 44, 45]);
    });

    test('祖父目录符号链接重定向到外部目录时 100% 保留外部文件', () async {
      final externalGrandparent = Directory(
        p.join(tempRoot.path, 'ext_grandparent_target'),
      )..createSync(recursive: true);
      final externalManaged = Directory(
        p.join(
          externalGrandparent.path,
          'Documents',
          AiChatStorageService.generatedImagesDirName,
        ),
      )..createSync(recursive: true);
      final externalGenFile = createGeneratedFile(externalManaged);

      final grandparentAlias = Link(
        p.join(tempRoot.path, 'alias_grandparent'),
      )..createSync(externalGrandparent.path);
      addTearDown(() {
        if (grandparentAlias.existsSync()) grandparentAlias.deleteSync();
      });

      final viaAliasDir = Directory(
        p.join(
          grandparentAlias.path,
          'Documents',
          AiChatStorageService.generatedImagesDirName,
        ),
      );
      final viaAliasFile = p.join(
        viaAliasDir.path,
        p.basename(externalGenFile.path),
      );

      final aliasStorage = AiChatStorageService(
        prefs,
        generatedImagesDir: viaAliasDir,
      );
      await aliasStorage.saveSessionMessages(40, 's-gp', [
        imageMsg('m-gp', [viaAliasFile, externalGenFile.path]),
      ]);
      await aliasStorage.deleteSession(40, 's-gp');

      expect(externalGenFile.existsSync(), isTrue);
    });

    test('直接父目录符号链接重定向到外部目录时 100% 保留外部文件', () async {
      final externalParent = Directory(
        p.join(tempRoot.path, 'ext_docs_target'),
      )..createSync(recursive: true);
      final externalManaged = Directory(
        p.join(
          externalParent.path,
          AiChatStorageService.generatedImagesDirName,
        ),
      )..createSync(recursive: true);
      final externalGenFile = createGeneratedFile(externalManaged);

      final parentAlias = Link(p.join(tempRoot.path, 'alias_docs'))
        ..createSync(externalParent.path);
      addTearDown(() {
        if (parentAlias.existsSync()) parentAlias.deleteSync();
      });

      final viaAliasDir = Directory(
        p.join(
          parentAlias.path,
          AiChatStorageService.generatedImagesDirName,
        ),
      );
      final viaAliasFile = p.join(
        viaAliasDir.path,
        p.basename(externalGenFile.path),
      );

      final aliasStorage = AiChatStorageService(
        prefs,
        generatedImagesDir: viaAliasDir,
      );
      await aliasStorage.saveSessionMessages(41, 's-parent', [
        imageMsg('m-parent', [viaAliasFile, externalGenFile.path]),
      ]);
      await aliasStorage.deleteSession(41, 's-parent');

      expect(externalGenFile.existsSync(), isTrue);
    });

    test('受信任系统根级别名（模拟 /var -> /private/var）下正常受管生成图可正常清理', () async {
      final privateVarDir = Directory(
        p.join(tempRoot.path, 'private_var'),
      )..createSync(recursive: true);
      final realManaged = Directory(
        p.join(
          privateVarDir.path,
          'Documents',
          AiChatStorageService.generatedImagesDirName,
        ),
      )..createSync(recursive: true);
      final managedGenFile = createGeneratedFile(realManaged);

      final sysVarAlias = Link(p.join(tempRoot.path, 'sys_var'))
        ..createSync(privateVarDir.path);
      addTearDown(() {
        if (sysVarAlias.existsSync()) sysVarAlias.deleteSync();
      });

      final logicalManagedDir = Directory(
        p.join(
          sysVarAlias.path,
          'Documents',
          AiChatStorageService.generatedImagesDirName,
        ),
      );
      final logicalFilePath = p.join(
        logicalManagedDir.path,
        p.basename(managedGenFile.path),
      );

      final aliasStorage = AiChatStorageService(
        prefs,
        generatedImagesDir: logicalManagedDir,
      )..debugTrustedSystemRootAliases = {
        sysVarAlias.path: privateVarDir.path,
      };
      addTearDown(() {
        aliasStorage.debugTrustedSystemRootAliases = null;
      });

      await aliasStorage.saveSessionMessages(42, 's-sysvar', [
        imageMsg('m-sysvar', [logicalFilePath]),
      ]);
      await aliasStorage.deleteSession(42, 's-sysvar');

      expect(managedGenFile.existsSync(), isFalse);
    });
  });

  group('TopicAiChatNotifier 生图流中断/错误/替换孤儿清理 (L-P2-9)', () {
    test('onError 清理未保存临时生成图并清空错误消息附件，不误删目录外文件', () async {
      final controller = StreamController<AiChatChunk>();
      final tempPartial = createGeneratedFile(managedDir);
      final outsideFile = createFile(albumDir, 'err_outside.png');

      final notifier = TopicAiChatNotifier(
        chatService: _FakeImageAiChatService((_) => controller.stream),
        storageService: storage,
        topicId: 201,
        requestClientFactory: _StubHttpClient.new,
        apiKeyLoader: (_) async => 'sk-test',
      );
      addTearDown(() async {
        if (!controller.isClosed) await controller.close();
        if (notifier.mounted) notifier.dispose();
      });

      await notifier.sendMessage(
        '画一张图',
        ContextScope.first5,
        selectedModel: selectedImageModel,
      );
      controller.add(
        ImageGenerated(
          localPath: tempPartial.path,
          mimeType: 'image/png',
          partialImageIndex: 0,
        ),
      );
      controller.add(
        ImageGenerated(
          localPath: outsideFile.path,
          mimeType: 'image/png',
          partialImageIndex: 1,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(tempPartial.existsSync(), isTrue);

      controller.addError(Exception('image stream failed'));
      await Future<void>.delayed(Duration.zero);

      expect(tempPartial.existsSync(), isFalse);
      expect(outsideFile.existsSync(), isTrue);
      expect(notifier.state.messages.last.status, MessageStatus.error);
      expect(notifier.state.messages.last.attachments, isEmpty);
    });

    test('stopGeneration 立即清理尚未保存进最终会话的临时生成图且保留历史已保存图', () async {
      final savedImg = createGeneratedFile(managedDir);
      await storage.saveSessionMessages(202, 'existing-session', [
        imageMsg('old-msg', [savedImg.path]),
      ]);

      final controller = StreamController<AiChatChunk>();
      final tempDraft = createGeneratedFile(managedDir);

      final notifier = TopicAiChatNotifier(
        chatService: _FakeImageAiChatService((_) => controller.stream),
        storageService: storage,
        topicId: 202,
        requestClientFactory: _StubHttpClient.new,
        apiKeyLoader: (_) async => 'sk-test',
      );
      addTearDown(() async {
        if (!controller.isClosed) await controller.close();
        if (notifier.mounted) notifier.dispose();
      });

      await notifier.sendMessage(
        '继续画',
        ContextScope.first5,
        selectedModel: selectedImageModel,
      );
      controller.add(
        ImageGenerated(
          localPath: tempDraft.path,
          mimeType: 'image/png',
          partialImageIndex: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(tempDraft.existsSync(), isTrue);

      notifier.stopGeneration();

      expect(tempDraft.existsSync(), isFalse);
      expect(savedImg.existsSync(), isTrue);
      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.attachments, isEmpty);
    });

    test('新发送中断旧生图流与 dispose 均清理未提交临时图，正常终态仅保留最终图', () async {
      final streamA = StreamController<AiChatChunk>();
      final streamB = StreamController<AiChatChunk>();
      final streamC = StreamController<AiChatChunk>();
      final tempA = createGeneratedFile(managedDir);
      final lateA = createGeneratedFile(managedDir);
      final partialB0 = createGeneratedFile(managedDir);
      final partialB0v2 = createGeneratedFile(managedDir);
      final finalB = createGeneratedFile(managedDir);
      final tempC = createGeneratedFile(managedDir);

      final notifier = TopicAiChatNotifier(
        chatService: _FakeImageAiChatService((callIdx) {
          return switch (callIdx) {
            1 => streamA.stream,
            2 => streamB.stream,
            _ => streamC.stream,
          };
        }),
        storageService: storage,
        topicId: 203,
        requestClientFactory: _StubHttpClient.new,
        apiKeyLoader: (_) async => 'sk-test',
      );
      addTearDown(() async {
        for (final c in [streamA, streamB, streamC]) {
          if (!c.isClosed) await c.close();
        }
        if (notifier.mounted) notifier.dispose();
      });

      // 请求 A 产出临时图后尚未结束就被请求 B 中断
      await notifier.sendMessage(
        '第一张',
        ContextScope.first5,
        selectedModel: selectedImageModel,
      );
      streamA.add(
        ImageGenerated(
          localPath: tempA.path,
          mimeType: 'image/png',
          partialImageIndex: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(tempA.existsSync(), isTrue);

      await notifier.sendMessage(
        '第二张',
        ContextScope.first5,
        selectedModel: selectedImageModel,
      );
      expect(tempA.existsSync(), isFalse);

      // 验证晚到未提交孤儿图可被安全清理且不影响 B
      expect(lateA.existsSync(), isTrue);
      await storage.cleanupUnreferencedGeneratedImages([lateA.path]);
      expect(lateA.existsSync(), isFalse);

      // 请求 B 经历 partial 覆盖与终态替换，正常完成后只留 finalB
      streamB.add(
        ImageGenerated(
          localPath: partialB0.path,
          mimeType: 'image/png',
          partialImageIndex: 0,
        ),
      );
      streamB.add(
        ImageGenerated(
          localPath: partialB0v2.path,
          mimeType: 'image/png',
          partialImageIndex: 0,
        ),
      );
      streamB.add(
        ImageGenerated(localPath: finalB.path, mimeType: 'image/png'),
      );
      await streamB.close();
      await Future<void>.delayed(Duration.zero);

      expect(partialB0.existsSync(), isFalse);
      expect(partialB0v2.existsSync(), isFalse);
      expect(finalB.existsSync(), isTrue);

      // 请求 C 收到临时图后直接 dispose，临时图被清理但已保存的 finalB 保持完整
      await notifier.sendMessage(
        '第三张',
        ContextScope.first5,
        selectedModel: selectedImageModel,
      );
      streamC.add(
        ImageGenerated(
          localPath: tempC.path,
          mimeType: 'image/png',
          partialImageIndex: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(tempC.existsSync(), isTrue);

      notifier.dispose();
      expect(tempC.existsSync(), isFalse);
      expect(finalB.existsSync(), isTrue);
    });

    test('真实 AiChatService 写图期间 stopGeneration 与新请求取消自动清理已落盘文件且不误删新图', () async {
      final b64Payload = base64Encode(const [0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);
      final realService = AiChatService();
      realService.debugGeneratedImagesDirProvider = () async => managedDir;

      var writeAttempt = 0;
      final firstWriteEntered = Completer<File>();
      final firstWriteGate = Completer<void>();
      final secondWriteEntered = Completer<File>();
      final secondWriteGate = Completer<void>();
      final thirdWriteDone = Completer<File>();

      realService.debugWriteImageBytes = (file, bytes) async {
        final attempt = ++writeAttempt;
        await file.writeAsBytes(bytes);
        if (attempt == 1) {
          firstWriteEntered.complete(file);
          await firstWriteGate.future;
        } else if (attempt == 2) {
          secondWriteEntered.complete(file);
          await secondWriteGate.future;
        } else if (attempt == 3) {
          thirdWriteDone.complete(file);
        }
      };

      final notifier = TopicAiChatNotifier(
        chatService: realService,
        storageService: storage,
        topicId: 204,
        requestClientFactory: () => _MockOpenAiImageHttpClient(b64Payload),
        apiKeyLoader: (_) async => 'sk-test',
      );
      addTearDown(() {
        realService.debugWriteImageBytes = null;
        realService.debugGeneratedImagesDirProvider = null;
        if (notifier.mounted) notifier.dispose();
      });

      // 场景 1：第 1 次生图写盘挂起期间 stopGeneration()，放行后落盘文件必须被自动清理
      await notifier.sendMessage(
        '第一张图',
        ContextScope.first5,
        selectedModel: selectedImageModel,
      );
      final firstFile = await firstWriteEntered.future;
      expect(firstFile.existsSync(), isTrue);

      notifier.stopGeneration();
      firstWriteGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(firstFile.existsSync(), isFalse);
      expect(managedDir.listSync(), isEmpty);

      // 场景 2：第 2 次生图写盘挂起期间发起第 3 次新请求中断旧订阅，
      // 放行旧写盘后旧文件被删除，第 3 次新请求生成的图片正常保留并写入状态
      await notifier.sendMessage(
        '第二张图',
        ContextScope.first5,
        selectedModel: selectedImageModel,
      );
      final secondFile = await secondWriteEntered.future;
      expect(secondFile.existsSync(), isTrue);

      await notifier.sendMessage(
        '第三张图',
        ContextScope.first5,
        selectedModel: selectedImageModel,
      );
      final thirdFile = await thirdWriteDone.future;
      secondWriteGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(secondFile.existsSync(), isFalse);
      expect(thirdFile.existsSync(), isTrue);
      expect(notifier.state.isGenerating, isFalse);
      expect(notifier.state.messages.last.status, MessageStatus.completed);
      expect(
        notifier.state.messages.last.attachments?.map((a) => a.localPath),
        [thirdFile.path],
      );
    });

    test('真实 ProviderContainer autoDispose 卸载时清理未提交 partial 图且保留历史已落盘图与无 Zone 异常', () async {
      final historyImg = createGeneratedFile(managedDir);
      historyImg.writeAsBytesSync(const [7, 7, 7, 7]);
      await storage.saveSessionMessages(205, 'hist-session', [
        imageMsg('hist-msg', [historyImg.path]),
      ]);

      final partialImg = createGeneratedFile(managedDir);
      final streamController = StreamController<AiChatChunk>();

      final container = ProviderContainer(
        overrides: [
          aiSharedPreferencesProvider.overrideWithValue(prefs),
          aiChatStorageServiceProvider.overrideWithValue(storage),
          aiChatServiceProvider.overrideWithValue(
            _FakeImageAiChatService((_) => streamController.stream),
          ),
          aiTitleModelProvider.overrideWithValue(null),
          aiImagePromptOptimizerModelProvider.overrideWithValue(null),
          aiRequestClientFactoryProvider.overrideWithValue(_StubHttpClient.new),
        ],
      );
      addTearDown(() async {
        if (!streamController.isClosed) await streamController.close();
        container.dispose();
      });

      // 通过真实 autoDispose 订阅触发完整的 ref.onDispose -> notifier.dispose 生命周期
      final sub = container.listen(topicAiChatProvider(205), (_, __) {});
      final notifier = container.read(topicAiChatProvider(205).notifier);

      await storage.warmUpGeneratedImagesDir();
      await storage.debugWaitForPendingMutations();

      await notifier.sendMessage(
        '画一张草图',
        ContextScope.first5,
        selectedModel: selectedImageModel,
      );
      streamController.add(
        ImageGenerated(
          localPath: partialImg.path,
          mimeType: 'image/png',
          partialImageIndex: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(partialImg.existsSync(), isTrue);
      expect(notifier.state.isGenerating, isTrue);

      // 流仍未结束时关闭最后一个监听者，触发真实 Riverpod autoDispose
      sub.close();
      await Future<void>.delayed(Duration.zero);
      await storage.debugWaitForPendingMutations();

      expect(partialImg.existsSync(), isFalse);
      expect(historyImg.existsSync(), isTrue);
      expect(historyImg.readAsBytesSync(), const [7, 7, 7, 7]);
    });
  });
}
