import 'dart:async';
import 'dart:convert';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/mention_user.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/emoji_alias_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_image_properties.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_adapter.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_controller.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_autocomplete_coordinator.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_media_upload_coordinator.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_paste_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/task_controller.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show CodeBlockNode, EmojiRun, ImageGridNode, ImageRun, MentionRun;
import 'package:fluxdo_render/semantic_editor.dart';

import '../../helpers/discourse_cook_node.dart';

class _TestUser extends CurrentUserNotifier {
  @override
  Future<User?> build() async =>
      User(id: 1, username: 'tester', trustLevel: 1);
}

class _StubSemanticCodec extends SemanticComposerCodec {
  _StubSemanticCodec({this.initialDoc, this.onImport});

  final SemanticNode? initialDoc;
  final Future<ComposerImportResult<SemanticNode>> Function(String raw)?
  onImport;
  int importCalls = 0;

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async {
    importCalls++;
    if (importCalls == 1 && initialDoc != null) {
      return ComposerImportResult.success(initialDoc!);
    }
    if (onImport != null) return onImport!(raw);
    if (raw.startsWith('## ')) {
      return ComposerImportResult.success(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'heading',
              attrs: const {'level': 2},
              content: [SemanticNode('text', text: raw.substring(3).trim())],
            ),
          ],
        ),
      );
    }
    if (raw.startsWith('**') && raw.endsWith('**') && raw.length > 4) {
      return ComposerImportResult.success(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'paragraph',
              content: [
                SemanticNode(
                  'text',
                  text: raw.substring(2, raw.length - 2),
                  marks: [SemanticMark('strong')],
                ),
              ],
            ),
          ],
        ),
      );
    }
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
}

class _FakeEmojiAliasSource implements ComposerEmojiAliasSource {
  _FakeEmojiAliasSource(this._items);

  final List<EmojiAliasHit> _items;
  bool invalidated = false;

  @override
  bool get isLoaded => true;

  @override
  Future<void> ensureLoaded() async {}

  @override
  bool isKnownEmoji(String name) => _items.any((item) => item.name == name);

  @override
  List<EmojiAliasHit> search(String query, {required int limit}) {
    final q = query.toLowerCase();
    return _items
        .where((item) => item.name.toLowerCase().contains(q))
        .take(limit)
        .toList();
  }

  @override
  void invalidate() {
    invalidated = true;
  }
}

UploadResult _fakeUploadResult(
  String shortUrl, {
  String filename = 'pic.png',
  int width = 800,
  int height = 600,
}) => UploadResult(
  shortUrl: shortUrl,
  originalFilename: filename,
  url: 'https://example.com/uploads/$filename',
  width: width,
  height: height,
);

Future<void> _pumpHost(
  WidgetTester tester,
  Widget child, {
  required bool desktop,
  Size? size,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  tester.view.physicalSize =
      size ?? (desktop ? const Size(1100, 760) : const Size(390, 760));
  tester.view.devicePixelRatio = 1;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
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

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.runAsync(() async {
    if (!PreloadedDataService().isLoaded) {
      await PreloadedDataService().hydrateFromHtml(
        '<meta id="data-discourse-setup">'
        '<script id="data-preloaded" type="application/json">'
        '${jsonEncode({
          'currentUser': {'id': 1, 'username': 'tester'},
          'siteSettings': {'min_post_length': 1, 'max_post_length': 10000},
          'site': {'categories': [], 'top_tags': []},
        })}'
        '</script>',
      );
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
            platform: desktop ? TargetPlatform.windows : TargetPlatform.android,
            colorScheme: buildSeedPalette(seedColor: const Color(0xff315fe7)),
          ),
          home: FluxScaffold(resizeToAvoidBottomInset: false, body: child),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WP3-1B-1 ComposerAutocompleteCoordinator 补全仲裁与导出兼容', () {
    test('原 rich_composer_editor.dart 保持全部公开导出符号向后兼容', () {
      final slash = matchSlashTrigger('hello /code', 11);
      expect(slash, isA<SlashTriggerMatch>());
      expect(slash!.query, 'code');

      final layout = computeComposerOverlayLayout(
        screenSize: const Size(400, 800),
        viewPadding: EdgeInsets.zero,
        viewInsets: EdgeInsets.zero,
        caretRect: const Rect.fromLTWH(24, 120, 2, 20),
      );
      expect(layout.width, 260.0);

      final linkFrag = buildExplicitLinkSemanticFragment(
        '示例',
        'https://linux.do',
      );
      expect(linkFrag.type, 'doc');

      final attFrag = buildAttachmentSemanticFragment(
        _fakeUploadResult('upload://a.pdf', filename: 'a.pdf'),
      );
      expect(attFrag.type, 'doc');
    });

    testWidgets('统一调度 @mention / :emoji / #hashtag 浮层、键盘导航与软键盘回车', (
      tester,
    ) async {
      final state = EditorState.fromTexts(const ['']);
      addTearDown(state.dispose);
      final insertedEmojis = <String>[];
      final moreQueries = <String>[];
      final emojiSource = _FakeEmojiAliasSource(const [
        EmojiAliasHit(name: 'smile'),
        EmojiAliasHit(name: 'smiley'),
      ]);

      late BuildContext hostContext;
      final coordinator = ComposerAutocompleteCoordinator(
        editor: () => state,
        session: () => null,
        contentActions: FluxdoEditorContentActions(),
        sessionEpoch: () => 1,
        isSessionLive: (_, _) => true,
        isMounted: () => true,
        resumeEditing: () {},
        mentionDataSource: () => (query) async => const MentionSearchResult(
          users: [
            MentionUser(username: 'alice', name: '爱丽丝'),
            MentionUser(username: 'alex', name: '亚历克斯'),
          ],
          groups: [],
        ),
        hashtagDataSource: () => (_) async => const [
          HashtagSearchItem(
            id: 1,
            ref: 'dev',
            text: '开发',
            slug: 'dev',
            type: 'category',
          ),
        ],
        blockCommands: () => const [],
        onInsertEmoji: (name) {
          insertedEmojis.add(name);
          state.insertAtom(EmojiRun(name: name, url: '/emoji/$name.png'));
        },
        onOpenEmojiPanelWithQuery: moreQueries.add,
        emojiAliasSource: emojiSource,
        mentionDebounce: const Duration(milliseconds: 20),
        hashtagDebounce: const Duration(milliseconds: 20),
      );
      addTearDown(coordinator.dispose);

      await _pumpHost(
        tester,
        Builder(
          builder: (context) {
            hostContext = context;
            return const SizedBox.expand();
          },
        ),
        desktop: true,
      );

      // 1. @mention 触发 + ↓ 切第二项 + Enter 插入 MentionRun + 尾随空格
      coordinator.refreshAnchors(const Rect.fromLTWH(40, 120, 2, 20));
      expect(coordinator.caretGlobalRect, const Rect.fromLTWH(40, 120, 2, 20));
      state.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: state.blocks.first.id, offset: 0),
        ),
      );
      state.insertText('@al');
      coordinator.updateOnDocChanged(hostContext, state);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.pump();

      expect(coordinator.isMentionShowing, isTrue);
      expect(coordinator.mentionCandidates.length, 2);
      expect(coordinator.mentionSelectedIndex, 0);

      expect(
        coordinator.handleKeyEvent(
          const KeyDownEvent(
            physicalKey: PhysicalKeyboardKey.arrowDown,
            logicalKey: LogicalKeyboardKey.arrowDown,
            timeStamp: Duration.zero,
          ),
          state,
        ),
        isTrue,
      );
      expect(coordinator.mentionSelectedIndex, 1);

      expect(
        coordinator.handleKeyEvent(
          const KeyDownEvent(
            physicalKey: PhysicalKeyboardKey.enter,
            logicalKey: LogicalKeyboardKey.enter,
            timeStamp: Duration.zero,
          ),
          state,
        ),
        isTrue,
      );
      await tester.pump();
      expect(coordinator.isMentionShowing, isFalse);
      final blockAfterMention = state.blocks.first as TextBlock;
      final mentionAtom = blockAfterMention.content.atoms.values
          .whereType<MentionRun>()
          .firstOrNull;
      expect(mentionAtom?.username, 'alex');
      expect(blockAfterMention.content.text.endsWith(' '), isTrue);

      // 2. 完整 :smile: 自动转 EmojiRun
      state.insertText(':smile:');
      coordinator.updateOnDocChanged(hostContext, state);
      await tester.pump();
      expect(insertedEmojis, ['smile']);
      expect(coordinator.isEmojiShowing, isFalse);

      // 3. :sm 触发浮层 → 两次 ↓ 落到末行「更多」→ 软键盘回车打开面板并清除触发词
      state.insertText(' :sm');
      coordinator.updateOnDocChanged(hostContext, state);
      await tester.pump();
      expect(coordinator.isEmojiShowing, isTrue);
      expect(coordinator.emojiCandidates.length, 2);

      coordinator.handleKeyEvent(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowDown,
          logicalKey: LogicalKeyboardKey.arrowDown,
          timeStamp: Duration.zero,
        ),
        state,
      );
      coordinator.handleKeyEvent(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowDown,
          logicalKey: LogicalKeyboardKey.arrowDown,
          timeStamp: Duration.zero,
        ),
        state,
      );
      expect(coordinator.emojiSelectedIndex, 2);
      expect(coordinator.handleImeNewline(state), isTrue);
      await tester.pump();
      expect(moreQueries, ['sm']);
      expect(coordinator.isEmojiShowing, isFalse);
      expect((state.blocks.first as TextBlock).content.text, isNot(contains(':sm')));

      // 4. #hashtag 触发 + Esc 收起
      state.insertText(' #de');
      coordinator.updateOnDocChanged(hostContext, state);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.pump();
      expect(coordinator.isHashtagShowing, isTrue);
      expect(
        coordinator.handleKeyEvent(
          const KeyDownEvent(
            physicalKey: PhysicalKeyboardKey.escape,
            logicalKey: LogicalKeyboardKey.escape,
            timeStamp: Duration.zero,
          ),
          state,
        ),
        isTrue,
      );
      expect(coordinator.isHashtagShowing, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('WP3-1B-2 ComposerPastePipeline 粘贴责任链单测', () {
    test('网页内嵌图按正文顺序确认上传，坏图保留说明，不把数据写进编辑器', () async {
      const png =
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=';
      const src = 'data:image/png;base64,$png';
      final session = SemanticEditorSession(
        SemanticNode('doc', content: [SemanticNode('paragraph')]),
      );
      addTearDown(session.dispose);
      final editor = session.editor;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.first.id, offset: 0),
        ),
      );
      final codec = SemanticComposerCodec(
        cook: cookWithNode,
        tokenize: parseWithNode,
      );
      var html =
          '<p><strong>前</strong><img src="$src" alt="图片一">'
          '中<img src="$src">后<img src="data:image/png;base64,!!!" alt="坏图">'
          '<img src="data:text/html;base64,$png" alt="非图片">'
          '<img src="data:image/png;base64,iVBORw0KGgo=" alt="残缺图"></p>';
      var uploads = 0;
      var confirmations = 0;
      var removeFirst = false;
      final pipeline = ComposerPastePipeline(
        semanticCodec: () => codec,
        session: () => session,
        editor: () => editor,
        isDocumentReplaced: () => false,
        sessionEpoch: () => 1,
        isSessionLive: (_, _) => true,
        clipboardReader: () async => ComposerClipboardSnapshot(htmlText: html),
        onPastedImage: (_, _) async => fail('内嵌图不走纯位图粘贴'),
        preparePastedImages: (images) async {
          confirmations++;
          final pending = <int, PreparedPasteImage>{};
          for (final (index, (bytes, ext)) in (await images.toList()).indexed) {
            expect(ext, 'png');
            if (html.contains('image/svg+xml')) {
              expect(bytes.take(8), base64Decode(png).take(8));
            } else {
              expect(bytes, base64Decode(png));
            }
            if (removeFirst && index == 0) continue;
            final id = '${++uploads}';
            pending[index] = (
              id: id,
              enqueue: () =>
                  expect(session.transientBlockIds(id), hasLength(1)),
              release: () async => fail('已入队的图片由上传控制器释放'),
            );
          }
          return pending;
        },
      );
      expect(await pipeline.importRichPaste(editor.selection), isTrue);
      expect(confirmations, 1);
      expect(uploads, 2);
      for (final id in ['2', '1']) {
        session.resolveTransient(
          id,
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode('image', attrs: {'src': 'upload://test$id.png'}),
            ],
          ),
        );
      }
      final md = editor.exportMarkdown();
      expect(
        md,
        matches(
          RegExp(
            r'\*\*前\*\*.*test1.png.*中.*test2.png.*后坏图非图片残缺图',
            dotAll: true,
          ),
        ),
      );
      expect(md, isNot(contains('data:')));
      expect(md, isNot(contains('图片一')));

      html = '<img src="$src">';
      expect(await pipeline.importRichPaste(editor.selection), isTrue);
      expect(uploads, 3);
      expect(session.transientBlockIds('3'), hasLength(1));

      final svg = base64Encode(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4">'
          '<circle cx="2" cy="2" r="1"/></svg>',
        ),
      );
      html =
          '<a class="lightbox" href="data:image/svg+xml;base64,$svg">'
          '<img src="$src"></a>';
      expect(await pipeline.importRichPaste(editor.selection), isTrue);
      expect(uploads, 4);
      expect(session.transientBlockIds('4'), hasLength(1));

      removeFirst = true;
      html =
          '<p>甲<img src="$src">乙<img src="data:image/png;base64,!!!" '
          'alt="损坏">丙<img src="$src">丁</p>';
      expect(await pipeline.importRichPaste(editor.selection), isTrue);
      expect(confirmations, 4);
      expect(uploads, 5);
      session.resolveTransient(
        '5',
        SemanticNode(
          'paragraph',
          content: [
            SemanticNode('image', attrs: {'src': 'upload://kept.png'}),
          ],
        ),
      );
      expect(
        editor.exportMarkdown(),
        matches(RegExp(r'甲乙损坏丙.*kept.png.*丁', dotAll: true)),
      );
    });

    test('整段粘贴保留加粗和同级列表，取消不吞空格和段落，移动光标仍在原处插入', () async {
      const img =
          '<img src="data:image/png;base64,'
          'iVBORw0KGgoAAAANSUhEUgAAAAUAAAAFCAYAAACNbyblAAAAHElEQVQI12P4//8/'
          'w38GIAXDIBKE0DHxgljNBAAO9TXL0Y4OHwAAAABJRU5ErkJggg==">';
      final codec = SemanticComposerCodec(
        cook: cookWithNode,
        tokenize: parseWithNode,
      );
      Future<String> paste(
        String html, {
        bool cancel = false,
        bool move = false,
      }) async {
        final session = SemanticEditorSession(
          SemanticNode(
            'doc',
            content: [
              SemanticNode(
                'paragraph',
                content: [if (move) SemanticNode('text', text: '原文')],
              ),
            ],
          ),
        );
        addTearDown(session.dispose);
        final editor = session.editor;
        void caret(int offset) => editor.updateSelection(
          EditorSelection.collapsed(
            EditorPosition(blockId: editor.blocks.first.id, offset: offset),
          ),
        );
        caret(0);
        final pipeline = ComposerPastePipeline(
          semanticCodec: () => codec,
          session: () => session,
          editor: () => editor,
          isDocumentReplaced: () => false,
          sessionEpoch: () => 1,
          isSessionLive: (_, _) => true,
          clipboardReader: () async {
            if (move) caret(2);
            return ComposerClipboardSnapshot(htmlText: html);
          },
          onPastedImage: (_, _) async => fail('不应调用纯位图回调'),
          preparePastedImages: (images) async {
            final decoded = await images.toList();
            if (cancel) return {};
            expect(decoded, hasLength(1));
            return {
              0: (
                id: 'task',
                enqueue: () => session.resolveTransient(
                  'task',
                  SemanticNode(
                    'paragraph',
                    content: [
                      SemanticNode('image', attrs: {'src': 'upload://ok.png'}),
                    ],
                  ),
                ),
                release: () async {},
              ),
            };
          },
        );
        expect(await pipeline.importRichPaste(editor.selection), isTrue);
        if (move) {
          expect(editor.selection!.extent.blockId, editor.blocks.last.id);
          expect(
            editor.selection!.extent.offset,
            editor.blocks.last.selectionLength,
          );
        }
        final md = codec.export(session.exportTree());
        expect(md, isNot(contains('data:')));
        return cookWithNode(md);
      }

      final bold = await paste('<strong>甲$img乙</strong>');
      expect(bold, contains('<strong>甲</strong>'));
      expect(bold, contains('<strong>乙</strong>'));
      final list = await paste('<ul><li>甲$img乙</li><li>丙</li></ul>');
      expect('<ul>'.allMatches(list), hasLength(1));
      expect('<li>'.allMatches(list), hasLength(2));
      expect(
        await paste('Hello $img world', cancel: true),
        matches(RegExp(r'Hello +world')),
      );
      expect(
        await paste('<p>甲</p><p>$img</p><p>乙</p>', cancel: true),
        '<p>甲</p>\n<p>乙</p>',
      );
      expect(
        await paste(
          '<h2>$img</h2><p>甲<strong>$img</strong>乙</p>'
          '<ul><li>丙</li><li>$img</li><li>丁</li></ul>',
          cancel: true,
        ),
        '<p>甲乙</p>\n<ul>\n<li>丙</li>\n<li>丁</li>\n</ul>',
      );
      expect(
        await paste('前$img后', move: true),
        matches(RegExp('前.*ok.png.*后原文', dotAll: true)),
      );
    });

    test('优先 URL 贴选区变链接、次之 HTML 清洗导入、无文本时位图回调与纯文本降级', () async {
      final session = SemanticEditorSession(
        SemanticNode(
          'doc',
          content: [
            SemanticNode('paragraph', content: [SemanticNode('text', text: '点击这里')]),
          ],
        ),
      );
      addTearDown(session.dispose);
      final codec = _StubSemanticCodec();
      final pastedImages = <(Uint8List, String)>[];
      ComposerClipboardSnapshot? nextClipboard;
      String? nextPlainClipboard;

      final pipeline = ComposerPastePipeline(
        semanticCodec: () => codec,
        session: () => session,
        editor: () => session.editor,
        isDocumentReplaced: () => false,
        sessionEpoch: () => 1,
        isSessionLive: (_, _) => true,
        onPastedImage: (bytes, ext) async => pastedImages.add((bytes, ext)),
        clipboardReader: () async => nextClipboard,
        plainTextReader: () async => nextPlainClipboard,
      );

      final editor = session.editor;
      final firstId = editor.blocks.first.id;

      // 1. 非折叠选区粘贴单 URL（即使同时带 HTML），优先走 paste-to-link
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: firstId, offset: 0),
          extent: EditorPosition(blockId: firstId, offset: 4),
        ),
      );
      nextClipboard = const ComposerClipboardSnapshot(
        plainText: 'https://linux.do/docs',
        htmlText: '<b>不应该覆盖链接</b>',
      );
      expect(await pipeline.importRichPaste(editor.selection), isTrue);
      final block1 = editor.blocks.first as TextBlock;
      expect(block1.content.linkHrefAt(1), 'https://linux.do/docs');

      // 2. 折叠光标粘贴富 HTML → clipboardHtmlToMarkdown → 语义导入
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: firstId, offset: block1.content.length),
        ),
      );
      nextClipboard = const ComposerClipboardSnapshot(
        htmlText: '<p><strong>粗体词</strong></p>',
        plainText: '粗体词',
      );
      expect(await pipeline.importRichPaste(editor.selection), isTrue);
      expect(editor.exportMarkdown(), contains('**粗体词**'));

      // 3. HTML 存在但无法转出有效 Markdown 且同时携带位图 → 降级返回 false，绝不误传位图
      nextClipboard = ComposerClipboardSnapshot(
        htmlText: '   ',
        image: (Uint8List.fromList([1, 2, 3]), 'png'),
      );
      expect(await pipeline.importRichPaste(editor.selection), isFalse);
      expect(pastedImages, isEmpty);

      // 4. 纯位图（无 HTML 无纯文本）→ 走 onPastedImage 回调
      nextClipboard = ComposerClipboardSnapshot(
        image: (Uint8List.fromList([9, 8, 7]), 'png'),
      );
      expect(await pipeline.importRichPaste(editor.selection), isTrue);
      expect(pastedImages.length, 1);
      expect(pastedImages.single.$2, 'png');

      // 5. 纯字面粘贴原样写入 Markdown 源码字符不做富解析
      nextPlainClipboard = ' **raw**';
      await pipeline.pastePlainTextFromClipboard();
      expect((editor.blocks.first as TextBlock).content.text, contains('**raw**'));

      // 6. insertMarkdownSnippet 整段导入失败时按顶层空行分块并局部纯文本降级
      final partialCodec = _StubSemanticCodec(
        onImport: (raw) async {
          if (raw.contains('UNSUPPORTED')) {
            return const ComposerImportResult.failure(
              ComposerImportFailure.unsupported,
            );
          }
          if (raw.startsWith('## ')) {
            return ComposerImportResult.success(
              SemanticNode(
                'doc',
                content: [
                  SemanticNode(
                    'heading',
                    attrs: const {'level': 2},
                    content: [SemanticNode('text', text: raw.substring(3))],
                  ),
                ],
              ),
            );
          }
          return ComposerImportResult.success(
            SemanticNode(
              'doc',
              content: [
                SemanticNode('paragraph', content: [SemanticNode('text', text: raw)]),
              ],
            ),
          );
        },
      );
      final partialPipeline = ComposerPastePipeline(
        semanticCodec: () => partialCodec,
        session: () => session,
        editor: () => session.editor,
        isDocumentReplaced: () => false,
        sessionEpoch: () => 1,
        isSessionLive: (_, _) => true,
        onPastedImage: (_, _) async {},
      );
      editor.splitBlock();
      final res = await partialPipeline.insertMarkdownSnippet(
        '## 正常标题\n\nUNSUPPORTED_BLOCK',
      );
      expect(res.inserted, isTrue);
      expect(
        editor.blocks.whereType<TextBlock>().any(
          (b) => b.isHeading && b.headingLevel == 2 && b.content.text == '正常标题',
        ),
        isTrue,
      );
      expect(
        editor.blocks.whereType<TextBlock>().any(
          (b) => b.content.text.contains('UNSUPPORTED_BLOCK'),
        ),
        isTrue,
      );
    });
  });

  group('WP3-1B-3 + WP3-2 多图连传自动成 [grid] 与安全防护', () {
    testWidgets('批量上传 ≥2 张图（乱序并发完成）自动合成为 [grid] 并保留用户新光标，可单步撤销', (
      tester,
    ) async {
      final controller = TextEditingController();
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: _StubSemanticCodec(),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final introId = editor.blocks.first.id;
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: introId, offset: 0)),
      );
      editor.insertText('游记照片');

      final c1 = Completer<UploadResult>();
      final c2 = Completer<UploadResult>();
      final c3 = Completer<UploadResult>();

      final batch = key.currentState!.debugBeginImageUploadBatch();
      final after1 = key.currentState!.debugQueueUpload(
        '/tmp/1.png',
        '1.png',
        image: true,
        imageBatchToken: batch,
        execute: (_, _) => c1.future,
      );
      final after2 = key.currentState!.debugQueueUpload(
        '/tmp/2.png',
        '2.png',
        image: true,
        insertionSelection: after1,
        imageBatchToken: batch,
        execute: (_, _) => c2.future,
      );
      key.currentState!.debugQueueUpload(
        '/tmp/3.png',
        '3.png',
        image: true,
        insertionSelection: after2,
        imageBatchToken: batch,
        execute: (_, _) => c3.future,
      );
      key.currentState!.debugEndImageUploadBatch(batch);
      await tester.pump();

      // 用户把光标移回第一段「游记照片」处继续编辑（入队占位后段首块已重新投影，取最新 ID）
      final currentIntroId = editor.blocks.first.id;
      expect((editor.blocks.first as TextBlock).content.text, '游记照片');
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: currentIntroId, offset: 2),
        ),
      );

      // 乱序完成：先 3 → 再 1 → 最后 2
      c3.complete(_fakeUploadResult('upload://3.png', filename: '3.png'));
      await tester.pump();
      await tester.pump();
      // 尚未全部完成时不提前成组
      expect(
        editor.blocks.whereType<IslandBlock>().where(
          (b) => b.node is ImageGridNode,
        ),
        isEmpty,
      );

      c1.complete(_fakeUploadResult('upload://1.png', filename: '1.png'));
      await tester.pump();
      await tester.pump();
      expect(
        editor.blocks.whereType<IslandBlock>().where(
          (b) => b.node is ImageGridNode,
        ),
        isEmpty,
      );

      c2.complete(_fakeUploadResult('upload://2.png', filename: '2.png'));
      await tester.pump();
      await tester.pump();

      // 全部落地后自动合成为单张 ImageGridNode，保持原始 1-2-3 顺序
      final grids = editor.blocks
          .whereType<IslandBlock>()
          .where((b) => b.node is ImageGridNode)
          .toList();
      expect(grids.length, 1);
      final gridNode = grids.single.node as ImageGridNode;
      expect(
        gridNode.images.map((img) => img.src).toList(),
        ['upload://1.png', 'upload://2.png', 'upload://3.png'],
      );
      // 导出 Markdown 含标准 [grid] ... [/grid]
      expect(key.currentState!.flushToController(), isTrue);
      expect(controller.text, contains('[grid]'));
      expect(controller.text, contains('[/grid]'));
      // 用户光标仍停在原段落「游记照片」offset 2 未被抢走
      expect(editor.selection?.extent.blockId, currentIntroId);
      expect(editor.selection?.extent.offset, 2);

      // 单步 undo 可撤回合并回到 3 个独立单图段落
      editor.undo();
      await tester.pump();
      expect(
        editor.blocks.whereType<IslandBlock>().where(
          (b) => b.node is ImageGridNode,
        ),
        isEmpty,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('单图上传、被插文拆开或被删至 1 张时绝不误合并为 [grid]', (tester) async {
      final controller = TextEditingController();
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: _StubSemanticCodec(),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;

      // 用例 A：单图上传（即使开启 batch 也只有 1 张）→ 不成组
      final singleBatch = key.currentState!.debugBeginImageUploadBatch();
      key.currentState!.debugQueueUpload(
        '/tmp/only.png',
        'only.png',
        image: true,
        imageBatchToken: singleBatch,
        execute: (_, _) async =>
            _fakeUploadResult('upload://only.png', filename: 'only.png'),
      );
      key.currentState!.debugEndImageUploadBatch(singleBatch);
      await tester.pump();
      await tester.pump();
      expect(
        editor.blocks.whereType<IslandBlock>().where(
          (b) => b.node is ImageGridNode,
        ),
        isEmpty,
      );

      // 用例 B：批量 2 张图，第 1 张落地后用户在其后插入文字拆开，第 2 张完成后不再相邻 → 不合并
      final c1 = Completer<UploadResult>();
      final c2 = Completer<UploadResult>();
      final splitBatch = key.currentState!.debugBeginImageUploadBatch();
      final after1 = key.currentState!.debugQueueUpload(
        '/tmp/s1.png',
        's1.png',
        image: true,
        imageBatchToken: splitBatch,
        execute: (_, _) => c1.future,
      );
      key.currentState!.debugQueueUpload(
        '/tmp/s2.png',
        's2.png',
        image: true,
        insertionSelection: after1,
        imageBatchToken: splitBatch,
        execute: (_, _) => c2.future,
      );
      key.currentState!.debugEndImageUploadBatch(splitBatch);
      await tester.pump();

      c1.complete(_fakeUploadResult('upload://s1.png', filename: 's1.png'));
      await tester.pump();
      await tester.pump();

      // 找到 s1 所在的块，在图片后输入额外文字（破除纯单图段落）并拆段插入阻隔文字
      final s1Block = editor.blocks.whereType<TextBlock>().firstWhere(
        (b) =>
            b.content.atoms[0] is ImageRun &&
            (b.content.atoms[0] as ImageRun).src == 'upload://s1.png',
      );
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: s1Block.id, offset: s1Block.content.length),
        ),
      );
      editor.splitBlock();
      editor.insertText('插在两张图中间的说明');
      await tester.pump();

      c2.complete(_fakeUploadResult('upload://s2.png', filename: 's2.png'));
      await tester.pump();
      await tester.pump();

      expect(
        editor.blocks.whereType<IslandBlock>().where(
          (b) => b.node is ImageGridNode,
        ),
        isEmpty,
      );

      // 用例 C：批量 2 张图，中途取消其中 1 张只剩 1 张成功 → 不成组
      final d1 = Completer<UploadResult>();
      final d2 = Completer<UploadResult>();
      final cancelBatch = key.currentState!.debugBeginImageUploadBatch();
      final afterD1 = key.currentState!.debugQueueUpload(
        '/tmp/c1.png',
        'c1.png',
        image: true,
        imageBatchToken: cancelBatch,
        execute: (_, _) => d1.future,
      );
      key.currentState!.debugQueueUpload(
        '/tmp/c2.png',
        'c2.png',
        image: true,
        insertionSelection: afterD1,
        imageBatchToken: cancelBatch,
        execute: (_, _) => d2.future,
      );
      key.currentState!.debugEndImageUploadBatch(cancelBatch);
      await tester.pump();

      final c2Task = key.currentState!.debugUploads.tasks.firstWhere(
        (t) => t.name == 'c2.png',
      );
      key.currentState!.debugUploads.cancel(c2Task.id);
      d1.complete(_fakeUploadResult('upload://c1.png', filename: 'c1.png'));
      await tester.pump();
      await tester.pump();

      expect(
        editor.blocks.whereType<IslandBlock>().where(
          (b) => b.node is ImageGridNode,
        ),
        isEmpty,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });

    test('autoGridImages 在前邻已有无关网格时新建独立网格，不误吸前邻旧网格', () {
      final session = SemanticEditorSession(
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
                      attrs: const {'src': 'upload://old.png', 'alt': 'old'},
                    ),
                  ],
                ),
              ],
            ),
            SemanticNode(
              'paragraph',
              content: [
                SemanticNode(
                  'image',
                  attrs: const {'src': 'upload://new1.png', 'alt': 'new1'},
                ),
              ],
            ),
            SemanticNode(
              'paragraph',
              content: [
                SemanticNode(
                  'image',
                  attrs: const {'src': 'upload://new2.png', 'alt': 'new2'},
                ),
              ],
            ),
          ],
        ),
      );
      addTearDown(session.dispose);

      final coordinator = ComposerMediaUploadCoordinator(
        context: () => throw StateError('不需要 UI 上下文'),
        editor: () => session.editor,
        session: () => session,
        semanticCodec: () => _StubSemanticCodec(),
        isDocumentReplaced: () => false,
        sessionEpoch: () => 1,
        isSessionLive: (_, _) => true,
        isMounted: () => true,
        onStateChanged: () {},
      );
      addTearDown(coordinator.dispose);

      final blocks = session.editor.blocks;
      final created = coordinator.autoGridImages([blocks[1].id, blocks[2].id]);
      expect(created, 1);

      final grids = session.editor.blocks
          .whereType<IslandBlock>()
          .where((b) => b.node is ImageGridNode)
          .toList();
      expect(grids.length, 2);
      expect(
        (grids[0].node as ImageGridNode).images.map((i) => i.src).toList(),
        ['upload://old.png'],
      );
      expect(
        (grids[1].node as ImageGridNode).images.map((i) => i.src).toList(),
        ['upload://new1.png', 'upload://new2.png'],
      );
    });

    testWidgets('批量 3 图中间 1 张失败不跨占位误合并，重试成功后 3 图自动合成为 [grid]', (
      tester,
    ) async {
      final controller = TextEditingController();
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: _StubSemanticCodec(),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;

      final c1 = Completer<UploadResult>();
      var bAttempts = 0;
      Completer<UploadResult> c2 = Completer<UploadResult>();
      final c3 = Completer<UploadResult>();

      final batch = key.currentState!.debugBeginImageUploadBatch();
      final after1 = key.currentState!.debugQueueUpload(
        '/tmp/a.png',
        'a.png',
        image: true,
        imageBatchToken: batch,
        execute: (_, _) => c1.future,
      );
      final after2 = key.currentState!.debugQueueUpload(
        '/tmp/b.png',
        'b.png',
        image: true,
        insertionSelection: after1,
        imageBatchToken: batch,
        execute: (_, _) {
          bAttempts++;
          if (bAttempts == 1) {
            return Future<UploadResult>.error(StateError('模拟网络抖动'));
          }
          return c2.future;
        },
      );
      key.currentState!.debugQueueUpload(
        '/tmp/c.png',
        'c.png',
        image: true,
        insertionSelection: after2,
        imageBatchToken: batch,
        execute: (_, _) => c3.future,
      );
      key.currentState!.debugEndImageUploadBatch(batch);
      await tester.pump();

      // A、C 成功，中间 B 失败：因 B 占位在中间，A 与 C 绝不跨占位误合并
      c1.complete(_fakeUploadResult('upload://a.png', filename: 'a.png'));
      c3.complete(_fakeUploadResult('upload://c.png', filename: 'c.png'));
      await tester.pump();
      await tester.pump();

      final bTask = key.currentState!.debugUploads.tasks.firstWhere(
        (t) => t.name == 'b.png',
      );
      expect(bTask.phase, UploadTaskPhase.failed);
      expect(
        editor.blocks.whereType<IslandBlock>().where(
          (b) => b.node is ImageGridNode,
        ),
        isEmpty,
      );

      // 重试 B 并成功：此前保留的 A、C 与新落地的 B 共同合成为 3 图 [grid]
      key.currentState!.debugUploads.retry(bTask.id);
      c2.complete(_fakeUploadResult('upload://b.png', filename: 'b.png'));
      await tester.pump();
      await tester.pump();

      final grids = editor.blocks
          .whereType<IslandBlock>()
          .where((b) => b.node is ImageGridNode)
          .toList();
      expect(grids.length, 1);
      expect(
        (grids.single.node as ImageGridNode).images.map((i) => i.src).toList(),
        ['upload://a.png', 'upload://b.png', 'upload://c.png'],
      );
      expect(key.currentState!.flushToController(), isTrue);
      expect(controller.text, contains('[grid]'));
      expect(controller.text, contains('[/grid]'));

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('WP3-2 图片原位 Alt-text 编辑体验（移动端底栏替换 + 桌面端浮条 + 网格图）', () {
    testWidgets('移动端选中图片编辑替代文本：原地替换底部工具栏无弹窗、自动全选、Enter 保存与 < 取消', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode(
                'image',
                attrs: const {
                  'src': 'https://example.com/demo.png',
                  'alt': '初始描述',
                  'width': 320,
                  'height': 200,
                },
              ),
            ],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _StubSemanticCodec(initialDoc: doc),
        ),
        desktop: false,
      );

      final fluxdo = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
      final editor = fluxdo.state;
      final imageBlockId = editor.blocks.first.id;
      fluxdo.contentActions!.selectObject(
        EditorImageTarget(imageBlockId, 0, 'https://example.com/demo.png'),
      );
      await tester.pump();
      await tester.pump();

      // 点击对象工具栏「更多」→「替代文本」
      await tester.tap(find.byKey(const ValueKey('composer-object-more')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('替代文本'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump();

      // 移动端原地替换底栏，绝不弹 AlertDialog
      expect(find.byType(FluxAlertDialog), findsNothing);
      expect(
        find.byKey(const ValueKey('composer-replaced-toolbar-image-alt')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('composer-inline-alt-bar')),
        findsOneWidget,
      );

      final inputFinder = find.byKey(const ValueKey('composer-image-alt-input'));
      final textField = tester.widget<FluxTextField>(inputFinder);
      expect(textField.controller!.text, '初始描述');
      // 验证自动全选
      expect(textField.controller!.selection.baseOffset, 0);
      expect(textField.controller!.selection.extentOffset, '初始描述'.length);

      // 修改文本后按键盘完成（Enter）保存
      await tester.enterText(inputFinder, '新的原位替代文本');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('composer-inline-alt-bar')),
        findsNothing,
      );
      expect(
        (editor.textBlockById(imageBlockId)!.content.atoms[0] as ImageRun).alt,
        '新的原位替代文本',
      );
      expect(editor.selection!.isCollapsed, isFalse);

      // 再次打开后修改并点击最左侧 `<` 取消：不修改 alt
      await tester.tap(find.byKey(const ValueKey('composer-object-more')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('替代文本'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump();

      await tester.enterText(inputFinder, '不应该保存的文本');
      await tester.tap(
        find.byKey(const ValueKey('composer-context-toolbar-back')),
      );
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('composer-inline-alt-bar')),
        findsNothing,
      );
      expect(
        (editor.textBlockById(imageBlockId)!.content.atoms[0] as ImageRun).alt,
        '新的原位替代文本',
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('桌面端图片原位 Alt-text 浮条：自动全选、Enter 保存还焦、Esc 放弃还焦', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode(
                'image',
                attrs: const {
                  'src': 'https://example.com/desktop.png',
                  'alt': '桌面旧描述',
                  'width': 320,
                  'height': 200,
                },
              ),
            ],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focusNode = FocusNode(debugLabel: 'DesktopBody');
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _StubSemanticCodec(initialDoc: doc),
        ),
        desktop: true,
      );

      final fluxdo = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
      final editor = fluxdo.state;
      final imageBlockId = editor.blocks.first.id;
      final target = EditorImageTarget(
        imageBlockId,
        0,
        'https://example.com/desktop.png',
      );

      // 打开桌面瞬态对象菜单并点「替代文本」
      fluxdo.onObjectMenuRequested!(
        EditorObjectMenuRequest(
          target: target,
          globalPosition: const Offset(200, 180),
          transient: true,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('替代文本'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump();

      expect(find.byType(FluxAlertDialog), findsNothing);
      expect(
        find.byKey(const ValueKey('composer-inline-alt-bar')),
        findsOneWidget,
      );
      final inputFinder = find.byKey(const ValueKey('composer-image-alt-input'));
      final field = tester.widget<FluxTextField>(inputFinder);
      expect(field.controller!.selection.baseOffset, 0);
      expect(field.controller!.selection.extentOffset, '桌面旧描述'.length);

      // Enter 提交保存并还焦正文
      await tester.enterText(inputFinder, '桌面已更新描述');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('composer-inline-alt-bar')),
        findsNothing,
      );
      expect(
        (editor.textBlockById(imageBlockId)!.content.atoms[0] as ImageRun).alt,
        '桌面已更新描述',
      );
      expect(focusNode.hasFocus, isTrue);

      // 再次打开修改文本后按 Esc 放弃并还焦正文
      fluxdo.onObjectMenuRequested!(
        EditorObjectMenuRequest(
          target: target,
          globalPosition: const Offset(200, 180),
          transient: true,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('替代文本'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump();

      await tester.enterText(inputFinder, '草稿改动放弃');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('composer-inline-alt-bar')),
        findsNothing,
      );
      expect(
        (editor.textBlockById(imageBlockId)!.content.atoms[0] as ImageRun).alt,
        '桌面已更新描述',
      );
      expect(focusNode.hasFocus, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('网格内图片同样支持原位 Alt-text 编辑并无损同步 SemanticEditorSession', (
      tester,
    ) async {
      final doc = SemanticNode(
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
                    attrs: const {'src': 'upload://g1.png', 'alt': '网格图一'},
                  ),
                ],
              ),
              SemanticNode(
                'paragraph',
                content: [
                  SemanticNode(
                    'image',
                    attrs: const {'src': 'upload://g2.png', 'alt': '网格图二'},
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: _StubSemanticCodec(initialDoc: doc),
        ),
        desktop: true,
      );

      final fluxdo = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
      final editor = fluxdo.state;
      final gridBlockId = editor.blocks
          .whereType<IslandBlock>()
          .firstWhere((b) => b.node is ImageGridNode)
          .id;

      fluxdo.onObjectMenuRequested!(
        EditorObjectMenuRequest(
          target: EditorGridImageTarget(gridBlockId, 1, 'upload://g2.png'),
          globalPosition: const Offset(240, 180),
          transient: true,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('替代文本'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump();

      final inputFinder = find.byKey(const ValueKey('composer-image-alt-input'));
      await tester.enterText(inputFinder, '更新后的网格图二');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump();

      final updatedGrid =
          (editor.blockById(gridBlockId) as IslandBlock).node as ImageGridNode;
      expect(updatedGrid.images[1].alt, '更新后的网格图二');
      expect(key.currentState!.flushToController(), isTrue);
      expect(controller.text, contains('更新后的网格图二'));

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('showComposerAltEditor 向下兼容保留并折叠多行换行', (tester) async {
      String? result;
      await _pumpHost(
        tester,
        Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () async {
              result = await showComposerAltEditor(context, '第一行\r\n第二行');
            },
            child: const Text('打开弹窗'),
          ),
        ),
        desktop: true,
      );
      await tester.tap(find.text('打开弹窗'));
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('composer-image-alt-input'));
      expect(tester.widget<FluxTextField>(input).controller!.text, '第一行 第二行');
      await tester.enterText(input, '兼容保存文本');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(result, '兼容保存文本');
    });
  });

  group('WP3-2 块操作菜单「上移 / 下移」与 canMoveBlockById 动态控制', () {
    test('单块隐藏上下移；多块按首/中/末位置动态启用禁用并可重排与单步撤销', () {
      // 1. 单块文档：上移/下移均不可用，菜单自动隐藏两项
      final singleState = EditorState.fromTexts(const ['唯一段落']);
      addTearDown(singleState.dispose);
      final singleCtrl = ComposerObjectController(
        context: () => throw StateError('无需 UI 上下文'),
        editor: () => singleState,
        contentActions: FluxdoEditorContentActions(),
        resumeEditing: () {},
        focusEditor: () {},
        viewImage: (_, _) {},
        editIsland: (_) {},
        editContainer: (_) {},
        openLink: (_) {},
        requestMenu: (_) {},
      );
      addTearDown(singleCtrl.dispose);
      final singleMenu = singleCtrl.presentation(
        EditorBlockTarget(singleState.blocks.first.id),
      )!;
      expect(singleMenu.actions.any((a) => a.label == '上移'), isFalse);
      expect(singleMenu.actions.any((a) => a.label == '下移'), isFalse);

      // 2. 多块文档（段落 + 代码块 + 段落）：通过 SemanticEditorSession 验证语义无损同步
      final session = SemanticEditorSession(
        SemanticNode(
          'doc',
          content: [
            SemanticNode('paragraph', content: [SemanticNode('text', text: '第一段')]),
            SemanticNode(
              'code_block',
              attrs: const {'params': 'dart'},
              content: [SemanticNode('text', text: 'void main() {}')],
            ),
            SemanticNode('paragraph', content: [SemanticNode('text', text: '末段')]),
          ],
        ),
      );
      addTearDown(session.dispose);
      final state = session.editor;
      var focused = 0;
      final ctrl = ComposerObjectController(
        context: () => throw StateError('无需 UI 上下文'),
        editor: () => state,
        contentActions: FluxdoEditorContentActions(),
        resumeEditing: () {},
        focusEditor: () => focused++,
        viewImage: (_, _) {},
        editIsland: (_) {},
        editContainer: (_) {},
        openLink: (_) {},
        requestMenu: (_) {},
      );
      addTearDown(ctrl.dispose);

      final firstId = state.blocks[0].id;
      final codeId = state.blocks[1].id;
      final lastId = state.blocks[2].id;

      // 首块：上移禁用、下移可用
      final firstMenu = ctrl.presentation(EditorBlockTarget(firstId))!;
      final firstUp = firstMenu.actions.singleWhere((a) => a.label == '上移');
      final firstDown = firstMenu.actions.singleWhere((a) => a.label == '下移');
      expect(firstUp.run, isNull);
      expect(firstDown.run, isNotNull);

      // 末块：上移可用、下移禁用
      final lastMenu = ctrl.presentation(EditorBlockTarget(lastId))!;
      final lastUp = lastMenu.actions.singleWhere((a) => a.label == '上移');
      final lastDown = lastMenu.actions.singleWhere((a) => a.label == '下移');
      expect(lastUp.run, isNotNull);
      expect(lastDown.run, isNull);

      // 中间代码块：上下移均可用，执行「上移」后跑到第 0 位
      final codeAdapter = ComposerObjectAdapter.forObject(
        resolveEditorObject(state, EditorBlockTarget(codeId))!,
      );
      expect(codeAdapter.commands, contains(ComposerObjectCommand.moveBlockUp));
      expect(
        codeAdapter.commands,
        contains(ComposerObjectCommand.moveBlockDown),
      );

      final codeMenu = ctrl.presentation(EditorBlockTarget(codeId))!;
      final codeUp = codeMenu.actions.singleWhere((a) => a.label == '上移');
      final codeDown = codeMenu.actions.singleWhere((a) => a.label == '下移');
      expect(codeUp.run, isNotNull);
      expect(codeDown.run, isNotNull);

      codeUp.run!();
      expect(state.blocks.map((b) => b.id).toList(), [codeId, firstId, lastId]);
      expect((state.blocks.first as IslandBlock).node, isA<CodeBlockNode>());
      expect(focused, 1);

      // 单步撤销还原原顺序
      state.undo();
      expect(state.blocks.map((b) => b.id).toList(), [firstId, codeId, lastId]);

      // 执行「下移」后代码块跑到末位
      ctrl
          .presentation(EditorBlockTarget(codeId))!
          .actions
          .singleWhere((a) => a.label == '下移')
          .run!();
      expect(state.blocks.map((b) => b.id).toList(), [firstId, lastId, codeId]);
      expect(
        session.exportTree().content.map((n) => n.type).toList(),
        ['paragraph', 'paragraph', 'code_block'],
      );
    });

    test('多块容器外框按 containerGroupId 整组上下移且文首/文末禁用态准确', () {
      final session = SemanticEditorSession(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'blockquote',
              content: [
                SemanticNode('paragraph', content: [SemanticNode('text', text: '引用段A')]),
                SemanticNode('paragraph', content: [SemanticNode('text', text: '引用段B')]),
              ],
            ),
            SemanticNode('paragraph', content: [SemanticNode('text', text: '外部段落C')]),
          ],
        ),
      );
      addTearDown(session.dispose);
      final state = session.editor;
      final ctrl = ComposerObjectController(
        context: () => throw StateError('无需 UI 上下文'),
        editor: () => state,
        contentActions: FluxdoEditorContentActions(),
        resumeEditing: () {},
        focusEditor: () {},
        viewImage: (_, _) {},
        editIsland: (_) {},
        editContainer: (_) {},
        openLink: (_) {},
        requestMenu: (_) {},
      );
      addTearDown(ctrl.dispose);

      final quoteFirst = state.blocks[0] as TextBlock;
      final quoteSecond = state.blocks[1] as TextBlock;
      final outside = state.blocks[2] as TextBlock;
      final groupId = quoteFirst.containers.single.groupId;
      final containerTarget = EditorContainerTarget(quoteFirst.id, groupId);

      // 文首多块容器外框：上移禁用、下移可用
      final atTopMenu = ctrl.presentation(containerTarget)!;
      final topUp = atTopMenu.actions.singleWhere((a) => a.label == '上移');
      final topDown = atTopMenu.actions.singleWhere((a) => a.label == '下移');
      expect(topUp.run, isNull);
      expect(topDown.run, isNotNull);

      // 点「下移」→ 整个多块引用容器 [A, B] 整体移到外部段落 C 下方，而非内部 A/B 互换
      topDown.run!();
      expect(
        state.blocks.map((b) => (b as TextBlock).content.text).toList(),
        ['外部段落C', '引用段A', '引用段B'],
      );
      expect(
        session.exportTree().content.map((n) => n.type).toList(),
        ['paragraph', 'blockquote'],
      );

      // 此时多块容器已在文末：上移可用、下移禁用（绝不误亮下移！）
      final atBottomMenu = ctrl.presentation(containerTarget)!;
      final bottomUp = atBottomMenu.actions.singleWhere((a) => a.label == '上移');
      final bottomDown = atBottomMenu.actions.singleWhere((a) => a.label == '下移');
      expect(bottomUp.run, isNotNull);
      expect(bottomDown.run, isNull);

      // 点「上移」整组回到文首，且支持单步 undo 还原回文末
      bottomUp.run!();
      expect(
        state.blocks.map((b) => b.id).toList(),
        [quoteFirst.id, quoteSecond.id, outside.id],
      );
      state.undo();
      expect(
        state.blocks.map((b) => b.id).toList(),
        [outside.id, quoteFirst.id, quoteSecond.id],
      );
    });
  });
}
