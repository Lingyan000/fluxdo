import 'dart:async';
import 'dart:convert';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/discourse_cook_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/media_transcoder/media_compressor.dart';
import 'package:fluxdo/services/media_transcoder/media_transcoder.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/image_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_view_mode_switcher.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/media_upload_helper.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/insertion_bookmark.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_recovery_store.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/markdown_insertion_anchor.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/task_controller.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:fluxdo_render/semantic_editor.dart';

class _TestUser extends CurrentUserNotifier {
  static int userId = 1;
  @override
  Future<User?> build() async =>
      User(id: userId, username: 'tester', trustLevel: 1);
}

class _ControllableCodec extends SemanticComposerCodec {
  bool failExport = false;
  Future<ComposerImportResult<SemanticNode>> Function(String raw)? onImport;

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async {
    if (onImport != null) return onImport!(raw);
    return ComposerImportResult.success(
      SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: raw.isEmpty ? const [] : [SemanticNode('text', text: raw)],
          ),
        ],
      ),
    );
  }

  @override
  String export(SemanticNode tree) {
    if (failExport) throw StateError('模拟导出失败');
    return super.export(tree);
  }
}

class _FakeTranscoder extends MediaTranscoder {
  int cancelCalls = 0;

  @override
  Future<MediaProbeInfo?> probe(String path) async => null;

  @override
  Future<bool> transcode(TranscodeSpec spec) async => false;

  @override
  Future<double> progress({String? taskId}) async => 0.4;

  @override
  Future<void> cancel({String? taskId}) async {
    cancelCalls++;
  }
}

UploadResult _uploadResult({
  String shortUrl = 'upload://abc123.png',
  String filename = 'photo.png',
  String? url,
}) => UploadResult(
  shortUrl: shortUrl,
  originalFilename: filename,
  url: url ?? 'https://example.com/uploads/$filename',
);

Future<void> _pumpHost(
  WidgetTester tester,
  Widget child, {
  bool desktop = false,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  tester.view.physicalSize = const Size(390, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);

  const keyboardChannel = MethodChannel('com.fluxdo/interactive_keyboard');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    keyboardChannel,
    (call) async => call.method == 'begin' ? {'supported': false} : null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      keyboardChannel,
      null,
    ),
  );

  final prefs = await SharedPreferences.getInstance();
  await tester.runAsync(() async {
    if (!PreloadedDataService().isLoaded) {
      await PreloadedDataService().hydrateFromHtml(
        '<meta id="data-discourse-setup"><script id="data-preloaded" type="application/json">${jsonEncode({
          'currentUser': {'id': 1, 'username': 'tester'},
          'siteSettings': {'min_post_length': 1, 'max_post_length': 10000},
          'site': {'categories': [], 'top_tags': []},
        })}</script>',
      );
      await DiscourseCookService().ensureInitialized();
    }
  });

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_TestUser.new),
        emojiGroupsProvider.overrideWith(
          (ref) => Stream.value(<String, List<Emoji>>{}),
        ),
      ],
      child: TranslationProvider(
        child: AppWindow(
          locale: const Locale('zh'),
          navigatorKey: navigatorKey,
          supportedLocales: AppLocaleUtils.supportedLocales,
          theme: FluxThemeData.standard(
            platform: desktop ? TargetPlatform.macOS : TargetPlatform.android,
            colorScheme: buildSeedPalette(seedColor: const Color(0xff315fe7)),
          ),
          home: FluxScaffold(
            resizeToAvoidBottomInset: false,
            body: child,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _TestUser.userId = 1;
  });
  tearDown(() => PlatformUtils.debugDesktopOverride = null);

  group('MarkdownInsertionAnchors & UTF-16 安全边界 (P1-57 / P1-58)', () {
    test('非折叠选区与锚点重合时双端同移，不卷入新插块且保留反向选区', () {
      final controller = TextEditingController(text: 'HelloWorld');
      addTearDown(controller.dispose);
      final anchors = MarkdownInsertionAnchors(controller);
      addTearDown(anchors.dispose);

      controller.selection = const TextSelection.collapsed(offset: 5);
      final anchor = anchors.capture();

      // 用户选中了光标后面的 "World"（反向选区：base=10, extent=5，start == 5）
      controller.selection = const TextSelection(
        baseOffset: 10,
        extentOffset: 5,
      );

      anchors.insertBlock(anchor, '![img](upload://1.png)');

      final selected = controller.selection.textInside(controller.text);
      expect(selected, 'World');
      expect(controller.selection.baseOffset > controller.selection.extentOffset,
          isTrue);
      expect(controller.text, contains('![img](upload://1.png)'));
    });

    test('UTF-16 代理对编辑不劈断 surrogate pair，锚点保持有效字符边界', () {
      final diff = computeSafeTextDiff('😀a', '😁');
      expect(isInsideSurrogatePair('😀a', diff.start), isFalse);
      expect(isInsideSurrogatePair('😀a', diff.oldEnd), isFalse);
      expect(isInsideSurrogatePair('😁', diff.newEnd), isFalse);

      final controller = TextEditingController(text: '😀a尾');
      addTearDown(controller.dispose);
      final anchors = MarkdownInsertionAnchors(controller);
      addTearDown(anchors.dispose);

      // 锚点落在代理对之后（offset = 2，即 'a' 之前）
      controller.selection = const TextSelection.collapsed(offset: 2);
      final anchor = anchors.capture();

      // 把 '😀a' 替换成 '😁'（高位代理 0xD83D 相同）
      controller.value = const TextEditingValue(
        text: '😁尾',
        selection: TextSelection.collapsed(offset: 2),
      );
      expect(isInsideSurrogatePair(controller.text, anchor.offset), isFalse);

      anchors.insertBlock(anchor, '![ok](upload://2.png)');
      // 校验最终字符串不含孤立代理码元
      for (var i = 0; i < controller.text.length; i++) {
        final unit = controller.text.codeUnitAt(i);
        if (unit >= 0xD800 && unit <= 0xDBFF) {
          expect(i + 1 < controller.text.length, isTrue);
          final next = controller.text.codeUnitAt(i + 1);
          expect(next >= 0xDC00 && next <= 0xDFFF, isTrue);
          i++;
        } else {
          expect(unit < 0xDC00 || unit > 0xDFFF, isTrue);
        }
      }
    });
  });

  group('InsertionBookmark 全区间与块拆分校验 (P1-59 / P1-60)', () {
    test('跨三块选区中任一中间块内容被改动时书签失效', () {
      final editor = EditorState(
        blocks: [
          TextBlock(id: 'b0', content: EditableTextContent(text: '第一段')),
          TextBlock(id: 'b1', content: EditableTextContent(text: '中间段')),
          TextBlock(id: 'b2', content: EditableTextContent(text: '第三段')),
        ],
      );
      addTearDown(editor.dispose);

      editor.updateSelection(
        const EditorSelection(
          base: EditorPosition(blockId: 'b0', offset: 1),
          extent: EditorPosition(blockId: 'b2', offset: 2),
        ),
      );
      final bookmark = InsertionBookmark(editor);
      addTearDown(bookmark.dispose);
      expect(bookmark.valid, isTrue);

      // 改动中间块 b1 内容（不影响 b0 / b2）
      editor.updateSelection(
        const EditorSelection.collapsed(
          EditorPosition(blockId: 'b1', offset: 3),
        ),
      );
      editor.insertText('改动');
      expect(bookmark.valid, isFalse);
    });

    test('单块段尾书签在块拆分时置失效，拆点之前的书签仍有效', () {
      final editor = EditorState(
        blocks: [
          TextBlock(
            id: 'b0',
            content: EditableTextContent(text: 'HelloWorld'),
          ),
        ],
      );
      addTearDown(editor.dispose);

      final tailBookmark = InsertionBookmark(
        editor,
        selection: const EditorSelection.collapsed(
          EditorPosition(blockId: 'b0', offset: 10),
        ),
      );
      final headBookmark = InsertionBookmark(
        editor,
        selection: const EditorSelection.collapsed(
          EditorPosition(blockId: 'b0', offset: 2),
        ),
      );
      addTearDown(tailBookmark.dispose);
      addTearDown(headBookmark.dispose);

      editor.updateSelection(
        const EditorSelection.collapsed(
          EditorPosition(blockId: 'b0', offset: 5),
        ),
      );
      editor.splitBlock();

      expect(tailBookmark.valid, isFalse);
      expect(headBookmark.valid, isTrue);
      expect(headBookmark.selection!.extent.offset, 2);
    });
  });

  group('UploadTaskController 取消/重试 generation 护栏 (P1-54 / P1-56)', () {
    test('processing 阶段 cancel 阻断交付并保留 result，retry 零重传且推进 generation',
        () async {
      var executeCalls = 0;
      var firstDelivery = true;
      int? firstGeneration;
      final deliveryCompleter = Completer<void>();
      final deliveredGenerations = <int>[];
      late UploadTaskController controller;
      controller = UploadTaskController(
        onCompleted: (task, result) async {
          if (firstDelivery) {
            firstDelivery = false;
            firstGeneration = task.generation;
            await deliveryCompleter.future;
          }
          if (!controller.isDeliveryActive(task.id, task.generation)) return;
          deliveredGenerations.add(task.generation);
        },
      );
      addTearDown(controller.dispose);

      final id = controller.allocateId();
      controller.enqueue(
        id,
        UploadTaskRequest(
          path: '/tmp/a.png',
          name: 'a.png',
          isImage: true,
          execute: (_, _) async {
            executeCalls++;
            return _uploadResult();
          },
        ),
      );

      // 等到上传执行完成并进入 processing 异步交付阶段
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(executeCalls, 1);
      expect(firstGeneration, isNotNull);
      expect(controller.tasks.single.phase, UploadTaskPhase.uploading);
      expect(controller.tasks.single.result, isNotNull);
      expect(controller.isDeliveryActive(id, firstGeneration!), isTrue);

      // processing 阶段取消
      controller.cancel(id);
      expect(controller.tasks.single.phase, UploadTaskPhase.cancelled);
      expect(controller.tasks.single.result, isNotNull);
      expect(controller.isDeliveryActive(id, firstGeneration!), isFalse);

      // 迟到的旧交付放行，但不得覆盖 cancelled 也不得触发写入
      deliveryCompleter.complete();
      await Future<void>.delayed(Duration.zero);
      expect(controller.tasks.single.phase, UploadTaskPhase.cancelled);
      expect(deliveredGenerations, isEmpty);

      // 重试：直接复用已有 result，不重新调用 execute，且 generation 严格推进
      controller.retry(id);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(executeCalls, 1);
      expect(controller.tasks.single.phase, UploadTaskPhase.succeeded);
      expect(controller.tasks.single.generation, greaterThan(firstGeneration!));
      expect(deliveredGenerations, [controller.tasks.single.generation]);
    });
  });

  group('RichComposerEditor 宿主集成回归 (I1 / I7 / I8)', () {
    testWidgets('I1: 恢复失败横幅显示复制纯文本逃生按钮，点击复制且保留备份', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final store = SemanticRecoveryStore();
      final codec = _ControllableCodec();
      final controller = TextEditingController(text: '原始正文');
      final key = GlobalKey<RichComposerEditorState>();
      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final editor =
          tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.first.id, offset: 0),
        ),
      );
      editor.insertText('绝不能丢的正文');
      codec.failExport = true;
      expect(key.currentState!.flushToController(), isFalse);
      expect(key.currentState!.isMirrorSyncBlocked, isTrue);

      await tester.pumpWidget(const SizedBox());
      await store.read(const SemanticRecoveryScope(site: 'barrier', userId: 1));

      final reopened = TextEditingController(text: '原始正文');
      final nextCodec = _ControllableCodec();
      await _pumpHost(
        tester,
        RichComposerEditor(controller: reopened, semanticCodec: nextCodec),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(FluxBanner), findsOneWidget);
      // 尚未失败时不显示复制纯文本
      expect(find.text(S.current.editor_copyPlainText), findsNothing);

      await tester.tap(find.text(S.current.common_restore));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      nextCodec.failExport = true;
      await tester.tap(find.text(S.current.common_confirm));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // 恢复失败后出现「复制纯文本」逃生按钮
      expect(find.text(S.current.editor_copyPlainText), findsOneWidget);
      await tester.tap(find.text(S.current.editor_copyPlainText));
      await tester.pump();
      expect(copied, isNotEmpty);
      expect(copied.last, contains('绝不能丢的正文'));

      // 备份依然完整保留
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(SemanticRecoveryStore.storageKey), isNotEmpty);

      await tester.pumpWidget(const SizedBox());
      await store.read(const SemanticRecoveryScope(site: 'barrier', userId: 1));
      controller.dispose();
      reopened.dispose();
    });

    testWidgets('I7: 导出失败备份后再次 flushToController 成功，自动删除磁盘备份并解除镜像阻塞',
        (tester) async {
      final store = SemanticRecoveryStore();
      final codec = _ControllableCodec();
      final controller = TextEditingController(text: '草稿初版');
      final key = GlobalKey<RichComposerEditorState>();
      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final editor =
          tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.first.id, offset: 0),
        ),
      );
      editor.insertText('新增');
      codec.failExport = true;
      expect(key.currentState!.flushToController(), isFalse);
      expect(key.currentState!.isMirrorSyncBlocked, isTrue);

      await store.read(const SemanticRecoveryScope(site: 'barrier', userId: 1));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(SemanticRecoveryStore.storageKey), isNotEmpty);

      // 导出恢复正常并再次 flush
      codec.failExport = false;
      expect(key.currentState!.flushToController(), isTrue);
      expect(key.currentState!.isMirrorSyncBlocked, isFalse);

      await store.read(const SemanticRecoveryScope(site: 'barrier', userId: 1));
      expect(prefs.getStringList(SemanticRecoveryStore.storageKey), isEmpty);

      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });

    testWidgets('I8: 有 pending 上传时拦截 replaceDocumentFromRaw 与切源码，不失焦不丢任务',
        (tester) async {
      final codec = _ControllableCodec();
      final controller = TextEditingController(text: '正文');
      final focusNode = FocusNode();
      final key = GlobalKey<RichComposerEditorState>();
      var switchedToSource = false;
      final uploadCompleter = Completer<UploadResult>();

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          focusNode: focusNode,
          semanticCodec: codec,
          onSwitchToSource: () => switchedToSource = true,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      focusNode.requestFocus();
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);

      key.currentState!.queueUpload(
        '/tmp/pic.png',
        'pic.png',
        image: true,
        execute: (_, _) => uploadCompleter.future,
      );
      await tester.pump();
      expect(key.currentState!.hasPendingUploads, isTrue);

      // 1. replaceDocumentFromRaw 被门禁拦截
      final replaced = await key.currentState!.replaceDocumentFromRaw('模板内容');
      expect(replaced, isFalse);
      expect(controller.text, '正文');
      expect(key.currentState!.hasPendingUploads, isTrue);

      // 2. 点击切源码按钮被拦截且焦点不丢失
      final modeButton = find.byType(ComposerModeButton);
      expect(modeButton, findsOneWidget);
      await tester.tap(modeButton);
      await tester.pump();
      expect(switchedToSource, isFalse);
      expect(focusNode.hasFocus, isTrue);
      expect(key.currentState!.hasPendingUploads, isTrue);

      // 3. 选区跨越已有 pending_upload 占位块时再次 queueUpload：零孤儿任务，不启动新 HTTP
      final editor =
          tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      expect(editor.blocks.length, greaterThanOrEqualTo(2));
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: editor.blocks.first.id, offset: 0),
          extent: EditorPosition(
            blockId: editor.blocks.last.id,
            offset: editor.blocks.last.selectionLength,
          ),
        ),
      );
      var secondExecuted = false;
      key.currentState!.queueUpload(
        '/tmp/second.png',
        'second.png',
        image: true,
        execute: (_, _) async {
          secondExecuted = true;
          return _uploadResult();
        },
      );
      await tester.pump();
      expect(secondExecuted, isFalse);
      expect(key.currentState!.debugUploads.tasks.length, 1);

      uploadCompleter.complete(_uploadResult());
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      focusNode.dispose();
    });

    testWidgets('I8: processing 期 cancel 阻断迟到富文本插块，retry 零重传恢复正式内容',
        (tester) async {
      final importGate = Completer<ComposerImportResult<SemanticNode>>();
      var importCalls = 0;
      final codec = _ControllableCodec()
        ..onImport = (raw) {
          if (raw.contains('<audio')) {
            importCalls++;
            if (importCalls == 1) return importGate.future;
          }
          return Future.value(
            ComposerImportResult.success(
              SemanticNode(
                'doc',
                content: [
                  SemanticNode(
                    'paragraph',
                    content: [SemanticNode('text', text: raw)],
                  ),
                ],
              ),
            ),
          );
        };

      final controller = TextEditingController(text: '初稿');
      final key = GlobalKey<RichComposerEditorState>();
      var executeCalls = 0;
      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      key.currentState!.debugQueueUpload(
        '/tmp/clip.mp3',
        'clip.mp3',
        image: false,
        media: const PreparedMediaUpload(
          path: '/tmp/clip.mp3',
          name: 'clip.mp3',
          isAudio: true,
          voice: false,
        ),
        execute: (_, _) async {
          executeCalls++;
          return _uploadResult(
            shortUrl: 'upload://clip1.xz',
            filename: 'clip.mp3',
          );
        },
      );
      await tester.pump();
      await tester.pump();

      final task = key.currentState!.debugUploads.tasks.single;
      expect(executeCalls, 1);
      expect(importCalls, 1);

      // processing 阶段取消
      key.currentState!.debugUploads.cancel(task.id);
      await tester.pump();

      // 放行迟到的第一次 import：不得把媒体插进正文
      importGate.complete(
        ComposerImportResult.success(
          SemanticNode(
            'doc',
            content: [
              SemanticNode(
                'paragraph',
                content: [SemanticNode('text', text: '不该出现的媒体')],
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final editor =
          tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      expect(editor.exportMarkdown(), isNot(contains('不该出现的媒体')));

      // 重试：零重传（executeCalls 仍为 1），第二次 import 成功替换占位
      key.currentState!.debugUploads.retry(task.id);
      await tester.pump();
      await tester.pump();
      expect(executeCalls, 1);
      expect(key.currentState!.debugUploads.tasks.single.phase,
          UploadTaskPhase.succeeded);
      expect(editor.exportMarkdown(), contains('clip1'));

      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });

    testWidgets('I7 + #H1: insertMarkdownSnippet 区分前文平移与用户主动移光标，且跨 session 不污染',
        (tester) async {
      final gate1 = Completer<ComposerImportResult<SemanticNode>>();
      final gate2 = Completer<ComposerImportResult<SemanticNode>>();
      var callIndex = 0;
      final codec = _ControllableCodec()
        ..onImport = (raw) {
          if (raw == 'SNIP1') {
            callIndex++;
            return gate1.future;
          }
          if (raw == 'SNIP2') {
            callIndex++;
            return gate2.future;
          }
          return Future.value(
            ComposerImportResult.success(
              SemanticNode(
                'doc',
                content: [
                  SemanticNode(
                    'paragraph',
                    content: [SemanticNode('text', text: raw)],
                  ),
                ],
              ),
            ),
          );
        };

      final controller = TextEditingController(text: 'ABCD');
      final key = GlobalKey<RichComposerEditorState>();
      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final editor =
          tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final blockId = editor.blocks.first.id;

      // 1. 前文插入使书签与当前光标同步平移：userMoved 必须为 false（P2-12①）
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: blockId, offset: 4),
        ),
      );
      final future1 = key.currentState!.insertMarkdownSnippet('SNIP1');
      // 仅修改段首字符后把光标移回与书签平移后的同一位置（offset=6），模拟光标紧随书签
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: blockId, offset: 0),
        ),
      );
      editor.insertText('前文');
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: blockId, offset: 6),
        ),
      );
      gate1.complete(
        ComposerImportResult.success(
          SemanticNode(
            'doc',
            content: [
              SemanticNode(
                'paragraph',
                content: [SemanticNode('text', text: '插入1')],
              ),
            ],
          ),
        ),
      );
      final res1 = await future1;
      expect(res1.inserted, isTrue);
      expect(res1.userMoved, isFalse);

      // 2. 异步期间用户主动移光标到另一段落：userMoved 为 true 且保留新光标位
      final blockId2 = editor.blocks.first.id;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: blockId2, offset: 4),
        ),
      );
      editor.splitBlock();
      final firstBlockId = editor.blocks.first.id;
      final secondBlockId = editor.blocks.last.id;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: firstBlockId, offset: 2),
        ),
      );
      final future2 = key.currentState!.insertMarkdownSnippet('SNIP2');
      // 异步导入期间用户将光标移至第二段 offset=1
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: secondBlockId, offset: 1),
        ),
      );
      gate2.complete(
        ComposerImportResult.success(
          SemanticNode(
            'doc',
            content: [
              SemanticNode(
                'paragraph',
                content: [SemanticNode('text', text: '插入2')],
              ),
            ],
          ),
        ),
      );
      final res2 = await future2;
      expect(res2.inserted, isTrue);
      expect(res2.userMoved, isTrue);
      expect(editor.selection?.extent.blockId, secondBlockId);
      expect(editor.selection?.extent.offset, 1);
      expect(callIndex, 2);

      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });

    testWidgets('I7 + #H1: RichComposerEditor 动态切换 focusNode 无 use-after-dispose',
        (tester) async {
      final codec = _ControllableCodec();
      final controller = TextEditingController(text: '正文');
      final externalNode = FocusNode();

      // 初始自建 FocusNode (focusNode: null)
      await _pumpHost(
        tester,
        RichComposerEditor(controller: controller, semanticCodec: codec),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // 切换为外部 FocusNode（触发 didUpdateWidget 延后释放旧自建 node）
      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: externalNode,
          semanticCodec: codec,
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // 再切回自建 FocusNode，外部 node 不得被销毁
      await _pumpHost(
        tester,
        RichComposerEditor(controller: controller, semanticCodec: codec),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(() => externalNode.canRequestFocus, returnsNormally);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      controller.dispose();
      externalNode.dispose();
    });

    testWidgets('I8 + #H3: 网格批量多图连续追加 3 张全部入网格，且取消任务不强插',
        (tester) async {
      DiscourseImageUtils.seedUploadUrl(
        'upload://seed.png',
        'https://example.com/uploads/seed.png',
      );
      final codec = _ControllableCodec()
        ..onImport = (raw) async => ComposerImportResult.success(
              SemanticNode(
                'doc',
                content: [
                  SemanticNode(
                    'image_grid',
                    attrs: const {'data-mode': 'grid'},
                    content: [
                      SemanticNode(
                        'paragraph',
                        content: [
                          SemanticNode(
                            'image',
                            attrs: const {
                              'src': 'upload://seed.png',
                              'alt': 'seed',
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            );
      final controller = TextEditingController(text: '[grid]\n![seed](upload://seed.png)\n[/grid]');
      final key = GlobalKey<RichComposerEditorState>();
      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final editor =
          tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final gridBlock = editor.blocks
          .whereType<IslandBlock>()
          .firstWhere((b) => b.node is ImageGridNode);

      final c1 = Completer<UploadResult>();
      final c2 = Completer<UploadResult>();
      final c3 = Completer<UploadResult>();
      final c4 = Completer<UploadResult>();

      key.currentState!.queueUpload(
        '/tmp/1.png',
        '1.png',
        image: true,
        gridId: gridBlock.id,
        execute: (_, _) => c1.future,
      );
      key.currentState!.queueUpload(
        '/tmp/2.png',
        '2.png',
        image: true,
        gridId: gridBlock.id,
        execute: (_, _) => c2.future,
      );
      key.currentState!.queueUpload(
        '/tmp/3.png',
        '3.png',
        image: true,
        gridId: gridBlock.id,
        execute: (_, _) => c3.future,
      );
      key.currentState!.queueUpload(
        '/tmp/4.png',
        '4.png',
        image: true,
        gridId: gridBlock.id,
        execute: (_, _) => c4.future,
      );
      await tester.pump();

      // 取消第 4 张网格上传任务，随后放行其迟到响应：不得写入网格
      final fourthTask = key.currentState!.debugUploads.tasks
          .firstWhere((t) => t.name == '4.png');
      key.currentState!.debugUploads.cancel(fourthTask.id);
      c4.complete(_uploadResult(shortUrl: 'upload://g4.png', filename: '4.png'));
      await tester.pump();
      await tester.pump();

      c1.complete(_uploadResult(shortUrl: 'upload://g1.png', filename: '1.png'));
      await tester.pump();
      await tester.pump();
      c2.complete(_uploadResult(shortUrl: 'upload://g2.png', filename: '2.png'));
      await tester.pump();
      await tester.pump();
      c3.complete(_uploadResult(shortUrl: 'upload://g3.png', filename: '3.png'));
      await tester.pump();
      await tester.pump();

      final updated = editor.blockById(gridBlock.id) as IslandBlock;
      final gridNode = updated.node as ImageGridNode;
      expect(
        gridNode.images.map((i) => i.src).toList(),
        [
          'upload://seed.png',
          'upload://g1.png',
          'upload://g2.png',
          'upload://g3.png',
        ],
      );

      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });

    testWidgets('I8: 正文多图循环用户移走光标后 _queueUpload 返回占位后落点不串位，冲突拒绝返回 null',
        (tester) async {
      final codec = _ControllableCodec();
      final controller = TextEditingController(text: '第一段');
      final key = GlobalKey<RichComposerEditorState>();
      final c1 = Completer<UploadResult>();
      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final editor =
          tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      // 准备两段，初始书签在第一段尾，等待期间用户将光标移到第二段
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.first.id, offset: 3),
        ),
      );
      editor.splitBlock();
      editor.insertText('第二段');
      final firstId = editor.blocks.first.id;
      final secondId = editor.blocks.last.id;
      final originalSelection = EditorSelection.collapsed(
        EditorPosition(blockId: firstId, offset: 3),
      );
      final userSelection = EditorSelection.collapsed(
        EditorPosition(blockId: secondId, offset: 1),
      );
      editor.updateSelection(userSelection);

      // 按 originalSelection 入队第 1 张：编辑器应恢复用户光标到第二段，
      // 但返回的 afterInsert 必须指向占位之后（不得串到 secondId）
      final afterInsert = key.currentState!.debugQueueUpload(
        '/tmp/p1.png',
        'p1.png',
        image: true,
        insertionSelection: originalSelection,
        execute: (_, _) => c1.future,
      );
      await tester.pump();
      expect(afterInsert, isNotNull);
      expect(afterInsert!.extent.blockId, isNot(secondId));
      expect(editor.selection?.extent.blockId, secondId);
      expect(editor.selection?.extent.offset, 1);

      // 选区跨已有 pending_upload 占位块时被拒绝并返回 null（不推进书签、零新任务）
      final conflictSelection = EditorSelection(
        base: EditorPosition(blockId: editor.blocks.first.id, offset: 0),
        extent: EditorPosition(
          blockId: editor.blocks.last.id,
          offset: editor.blocks.last.selectionLength,
        ),
      );
      final rejected = key.currentState!.debugQueueUpload(
        '/tmp/p2.png',
        'p2.png',
        image: true,
        insertionSelection: conflictSelection,
        execute: (_, _) async => _uploadResult(),
      );
      await tester.pump();
      expect(rejected, isNull);
      expect(key.currentState!.debugUploads.tasks.length, 1);

      c1.complete(_uploadResult(shortUrl: 'upload://p1.png', filename: 'p1.png'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });

    testWidgets('I7: 会话原地替换后旧异步 insertMarkdownSnippet 落回不污染新会话',
        (tester) async {
      final slowImport = Completer<ComposerImportResult<SemanticNode>>();
      final codec = _ControllableCodec()
        ..onImport = (raw) {
          if (raw == 'SLOW') return slowImport.future;
          return Future.value(
            ComposerImportResult.success(
              SemanticNode(
                'doc',
                content: [
                  SemanticNode(
                    'paragraph',
                    content: [SemanticNode('text', text: raw)],
                  ),
                ],
              ),
            ),
          );
        };

      final controller = TextEditingController(text: '旧会话');
      final key = GlobalKey<RichComposerEditorState>();
      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final staleInsert = key.currentState!.insertMarkdownSnippet('SLOW');

      // 异步插入尚未返回时替换整个文档会话
      final replaced = await key.currentState!.replaceDocumentFromRaw('全新模板');
      expect(replaced, isTrue);
      await tester.pump();

      // 旧异步导入此刻返回：应因 epoch 变化直接放弃
      slowImport.complete(
        ComposerImportResult.success(
          SemanticNode(
            'doc',
            content: [
              SemanticNode(
                'paragraph',
                content: [SemanticNode('text', text: '陈旧片段')],
              ),
            ],
          ),
        ),
      );
      final res = await staleInsert;
      expect(res.inserted, isFalse);
      expect(key.currentState!.flushToController(), isTrue);
      expect(controller.text, '全新模板');
      expect(controller.text, isNot(contains('陈旧片段')));

      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });
  });

  group('MarkdownEditor 源码侧门禁与生命周期 (P1-53 / P2-12⑦)', () {
    testWidgets('源码存在 pending 上传时拦截工具栏切富文本且保留任务，动态换 controller/focusNode 无泄漏',
        (tester) async {
      var switchedToRich = false;
      final c1 = TextEditingController(text: '第一份');
      final c2 = TextEditingController(text: '第二份');
      final f1 = FocusNode();
      final editorKey = GlobalKey<MarkdownEditorState>();
      final uploadCompleter = Completer<UploadResult>();

      await _pumpHost(
        tester,
        MarkdownEditor(
          key: editorKey,
          controller: c1,
          onSwitchToRich: () => switchedToRich = true,
        ),
      );
      await tester.pump();

      final toolbarState =
          tester.state<MarkdownToolbarState>(find.byType(MarkdownToolbar));
      toolbarState.debugUploads.add(
        UploadTaskRequest(
          path: '/tmp/a.png',
          name: 'a.png',
          isImage: true,
          execute: (_, _) => uploadCompleter.future,
        ),
      );
      await tester.pump();
      expect(editorKey.currentState!.hasPendingUploads, isTrue);

      // 工具栏切富文本按钮被拦截
      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      expect(switchedToRich, isFalse);
      expect(editorKey.currentState!.hasPendingUploads, isTrue);

      // 完成后解除拦截
      uploadCompleter.complete(_uploadResult());
      await tester.pump();
      await tester.pump();
      expect(editorKey.currentState!.hasPendingUploads, isFalse);

      // 动态替换 controller 与 focusNode（触发 didUpdateWidget）
      await _pumpHost(
        tester,
        MarkdownEditor(
          key: editorKey,
          controller: c2,
          focusNode: f1,
          onSwitchToRich: () => switchedToRich = true,
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // 旧 controller 修改不再影响列表续行，外部 FocusNode 卸载后仍存活
      c1.text = '- 旧内容\n';
      await tester.pump();
      expect(c1.text, '- 旧内容\n');

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(() => f1.canRequestFocus, returnsNormally);
      c1.dispose();
      c2.dispose();
      f1.dispose();
    });
  });

  group('媒体路径解析与压缩弹窗取消 (P2-12⑤ / P2-12⑥)', () {
    test('p.basename 兼容 POSIX 路径，Windows 风格路径可用 windows context 稳定提取', () {
      expect(p.basename('/var/tmp/voice_01.m4a'), 'voice_01.m4a');
      expect(
        p.windows.basename(r'C:\Users\alice\AppData\Local\Temp\voice_01.m4a'),
        'voice_01.m4a',
      );
    });

    testWidgets('压缩进度弹窗意外 pop 关闭时调用 transcoder.cancel()', (tester) async {
      final transcoder = _FakeTranscoder();
      final cancellation = MediaCompressionCancellation();
      final status = ValueNotifier<String>('压缩中…');
      final completer = Completer<CompressResult>();
      addTearDown(status.dispose);

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: buildCompressProgressDialogForTest(
              transcoder: transcoder,
              cancellation: cancellation,
              status: status,
              resultFuture: completer.future,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(transcoder.cancelCalls, 0);

      // 未完成即卸载（模拟返回键或外部 Navigator.pop 关闭）
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(cancellation.cancelled, isTrue);
      expect(transcoder.cancelCalls, 1);

      completer.complete(const CompressResult.cancelled());
    });

    testWidgets('压缩进度弹窗正常完成时不误调 transcoder.cancel()', (tester) async {
      final transcoder = _FakeTranscoder();
      final cancellation = MediaCompressionCancellation();
      final status = ValueNotifier<String>('压缩中…');
      final completer = Completer<CompressResult>();
      addTearDown(status.dispose);

      await tester.pumpWidget(
        AppWindow(
          home: Builder(
            builder: (context) => FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () {
                showInteractionDialog<CompressResult>(
                  context: context,
                  builder: (_) => buildCompressProgressDialogForTest(
                    transcoder: transcoder,
                    cancellation: cancellation,
                    status: status,
                    resultFuture: completer.future,
                  ),
                );
              },
              child: const Text('OPEN'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      completer.complete(const CompressResult.ok('/tmp/out.mp4'));
      await tester.pumpAndSettle();
      expect(transcoder.cancelCalls, 0);
    });
  });
}
