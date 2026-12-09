import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_block_picker.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_shortcuts.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_hashtag_autocomplete.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_editor_tools.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show LinkRun;
import 'package:fluxdo_render/semantic_editor.dart';

class _StubSemanticCodec extends SemanticComposerCodec {
  _StubSemanticCodec();

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async {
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

Future<void> _pumpComposer(
  WidgetTester tester,
  Widget child, {
  bool desktop = true,
  Locale locale = const Locale('zh'),
  Size size = const Size(900, 760),
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  tester.view.physicalSize = size;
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
        emojiGroupsProvider.overrideWith(
          (ref) => Stream.value(<String, List<Emoji>>{}),
        ),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          locale: locale,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: Scaffold(resizeToAvoidBottomInset: false, body: child),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WP4 宿主层：清除格式工具栏、快捷键与四语文案', () {
    test('clearFormatting 已注册且不改动默认外显 7 个按钮', () {
      expect(kDefaultRichVisibleTools.length, 7);
      expect(kDefaultRichVisibleTools, isNot(contains('clearFormatting')));

      final tool = richEditorTools.firstWhere((t) => t.id == 'clearFormatting');
      expect(tool.icon, FontAwesomeIcons.eraser);
      expect(tool.hasMenu, isFalse);
    });

    test('快捷键事实源包含 clearFormatting（Cmd/Ctrl+\\）并提供提示后缀', () {
      final specs = buildComposerShortcutSpecs();
      final spec = specs.firstWhere((s) => s.toolId == 'clearFormatting');
      expect(spec.activator.trigger, LogicalKeyboardKey.backslash);
      expect(spec.activator.control || spec.activator.meta, isTrue);

      final hint = composerShortcutHint('clearFormatting');
      expect(hint, isNotNull);
      expect(hint, contains(r'\'));
    });

    test('源码模式剥除常见行内格式并保留链接、图片与标识符下划线', () {
      expect(
        stripSimpleInlineFormatting(
          '**粗体** *斜体* _另一斜体_ ~~删除~~ `代码` <u>下划线</u> [u]BB下划线[/u]',
        ),
        '粗体 斜体 另一斜体 删除 代码 下划线 BB下划线',
      );
      expect(
        stripSimpleInlineFormatting('***~~嵌套~~***'),
        '嵌套',
      );
      expect(
        stripSimpleInlineFormatting(
          '**[文档](https://example.com/a_b_c)** 与 ![图](upload://x_y.png) 和 foo_bar_baz',
        ),
        '[文档](https://example.com/a_b_c) 与 ![图](upload://x_y.png) 和 foo_bar_baz',
      );

      final controller = TextEditingController(
        text: '前缀 **加粗** 与 [链接](https://a.com/x_y) 后缀',
      );
      addTearDown(controller.dispose);

      // 折叠选区不改内容。
      controller.selection = const TextSelection.collapsed(offset: 4);
      clearInlineFormattingInController(controller);
      expect(controller.text, '前缀 **加粗** 与 [链接](https://a.com/x_y) 后缀');

      // 反向选区清除格式后维持原方向且保留链接完整。
      controller.selection = const TextSelection(baseOffset: 37, extentOffset: 3);
      clearInlineFormattingInController(controller);
      expect(controller.text, '前缀 加粗 与 [链接](https://a.com/x_y) 后缀');
      expect(controller.selection.baseOffset, 33);
      expect(controller.selection.extentOffset, 3);
    });

    test('clearFormatting 工具动作调用 EditorState.clearFormatting 清除行内格式并保留链接', () {
      final state = EditorState.fromTexts(const ['hello world']);
      addTearDown(state.dispose);
      final id = state.blocks.first.id;
      state.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: id, offset: 0),
          extent: EditorPosition(blockId: id, offset: 5),
        ),
      );
      state.toggleMark(MarkKind.strong);
      state.toggleMark(MarkKind.em);
      state.applyLink('https://example.com');

      final tool = richEditorTools.firstWhere((t) => t.id == 'clearFormatting');
      tool.run(
        RichToolContext(
          state: state,
          onInsertLink: () {},
          onPickImage: () {},
          onToggleInlineSpoiler: () {},
          onSetHeading: (_) {},
        ),
      );

      final block = state.blocks.first as TextBlock;
      expect(block.content.isRangeFullyMarked(0, 5, MarkKind.strong), isFalse);
      expect(block.content.isRangeFullyMarked(0, 5, MarkKind.em), isFalse);
      expect(block.content.linkHrefAt(3), 'https://example.com');
    });

    test('四语文案包含 toolbar_clearFormatting 并供快捷键标签使用', () async {
      final expectedByLocale = {
        AppLocale.zh: '清除格式',
        AppLocale.en: 'Clear formatting',
        AppLocale.zhHk: '清除格式',
        AppLocale.zhTw: '清除格式',
      };
      for (final entry in expectedByLocale.entries) {
        final translations = await entry.key.build();
        expect(translations.toolbar_clearFormatting, entry.value);
        final spec = buildComposerShortcutSpecs().firstWhere(
          (s) => s.toolId == 'clearFormatting',
        );
        expect(spec.label(translations), entry.value);
      }
    });

    testWidgets('clearFormatting 工具在本地化上下文中解析正确标签', (tester) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const SizedBox.shrink(),
          ),
        ),
      );
      final tool = richEditorTools.firstWhere((t) => t.id == 'clearFormatting');
      expect(tool.label, '清除格式');
    });
  });

  group('WP5-1 斜杠触发放宽：全角 ／、行首顿号 、、空格后 /', () {
    test('纯函数 matchSlashTrigger 覆盖行首、全角、行首顿号、空格后与防误触边界', () {
      // 行首半角 `/`
      final m1 = matchSlashTrigger('/code', 5);
      expect(m1, isNotNull);
      expect(m1!.triggerStart, 0);
      expect(m1.lineStart, 0);
      expect(m1.prefix, '/code');
      expect(m1.query, 'code');
      expect(m1.triggerChar, '/');

      // 行首全角 `／`
      final m2 = matchSlashTrigger('／标题', 3);
      expect(m2, isNotNull);
      expect(m2!.triggerStart, 0);
      expect(m2.prefix, '／标题');
      expect(m2.query, '标题');
      expect(m2.triggerChar, '／');

      // 严格行首顿号 `、`
      final m3 = matchSlashTrigger('、h1', 3);
      expect(m3, isNotNull);
      expect(m3!.triggerStart, 0);
      expect(m3.prefix, '、h1');
      expect(m3.query, 'h1');
      expect(m3.triggerChar, '、');

      // 句中顿号绝不误触
      expect(matchSlashTrigger('苹果、香蕉', 5), isNull);
      expect(matchSlashTrigger('苹果、', 3), isNull);
      // 行首空格后的顿号不触发（严格行首）
      expect(matchSlashTrigger('  、h1', 5), isNull);

      // 空格 / 制表符 / 全角空格后的半角 `/` 与全角 `／`
      final m4 = matchSlashTrigger('hello /code', 11);
      expect(m4, isNotNull);
      expect(m4!.triggerStart, 6);
      expect(m4.lineStart, 0);
      expect(m4.prefix, '/code');
      expect(m4.query, 'code');

      final m5 = matchSlashTrigger('前文\t／表格', 6);
      expect(m5, isNotNull);
      expect(m5!.triggerStart, 3);
      expect(m5.prefix, '／表格');
      expect(m5.query, '表格');

      final m6 = matchSlashTrigger('中文\u3000/h2', 6);
      expect(m6, isNotNull);
      expect(m6!.triggerStart, 3);
      expect(m6.query, 'h2');

      // 软换行后的新行严格行首顿号
      final m7 = matchSlashTrigger('第一行\n、ul', 7);
      expect(m7, isNotNull);
      expect(m7!.lineStart, 4);
      expect(m7.triggerStart, 4);
      expect(m7.query, 'ul');

      // URL、词中斜杠、行中「A / B」分隔写法不误触
      expect(matchSlashTrigger('https://linux.do', 16), isNull);
      expect(matchSlashTrigger('a/b', 3), isNull);
      expect(matchSlashTrigger('苹果／香蕉', 5), isNull);
      expect(matchSlashTrigger('选 A / B', 7), isNull);
      expect(matchSlashTrigger('/a\uFFFCb', 4), isNull);

      // composing 与 inlineCode 内不触发
      expect(matchSlashTrigger('/code', 5, hasComposing: true), isNull);
      expect(matchSlashTrigger('/code', 5, inInlineCode: true), isNull);
    });

    testWidgets('全角 ／ 与行首顿号 、 可唤起命令面板，句中顿号不误触', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await _pumpComposer(
        tester,
        RichComposerEditor(
          controller: controller,
          semanticCodec: _StubSemanticCodec(),
        ),
      );
      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
      final popup = find.byType(ComposerBlockPicker);

      // 句中顿号不触发
      editor.state.insertText('苹果、香蕉');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(popup, findsNothing);

      // 清空后输入全角 `／标题` 触发面板
      final blockId = editor.state.blocks.first.id;
      editor.state.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: blockId, offset: 0),
          extent: EditorPosition(blockId: blockId, offset: 5),
        ),
      );
      editor.state.deleteSelection();
      editor.state.insertText('／标题');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(popup, findsOneWidget);
      final picker = tester.widget<ComposerBlockPicker>(popup).controller;
      expect(picker.results.first.id, 'h1');

      // 按 Esc 关闭后改试严格行首顿号 `、h2`
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(popup, findsNothing);

      final curBlock = editor.state.blocks.first as TextBlock;
      editor.state.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: curBlock.id, offset: 0),
          extent: EditorPosition(
            blockId: curBlock.id,
            offset: curBlock.content.length,
          ),
        ),
      );
      editor.state.deleteSelection();
      editor.state.insertText('、h2');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(popup, findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(popup, findsNothing);
      final headingBlock = editor.state.blocks.first as TextBlock;
      expect(headingBlock.isHeading, isTrue);
      expect(headingBlock.headingLevel, 2);
      expect(headingBlock.content.text, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('行中空格后触发 `/h1` 不吞掉同行前文 `hello `', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await _pumpComposer(
        tester,
        RichComposerEditor(
          controller: controller,
          semanticCodec: _StubSemanticCodec(),
        ),
      );
      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
      final popup = find.byType(ComposerBlockPicker);

      editor.state.insertText('hello /h1');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(popup, findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(popup, findsNothing);

      expect(editor.state.blocks.length, 2);
      final first = editor.state.blocks[0] as TextBlock;
      final second = editor.state.blocks[1] as TextBlock;
      // 块级斜杠命令在有字段落中剥离触发前分隔空格（#284 P1-11）。
      expect(first.content.text, 'hello');
      expect(first.isHeading, isFalse);
      expect(second.isHeading, isTrue);
      expect(second.headingLevel, 1);
      expect(second.content.text, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('WP5-2 `#` 分类 / 标签自动补全', () {
    test('HashtagSearchItem 正确解析分类/标签 JSON 并过滤脏数据', () {
      final items = HashtagSearchItem.parseResults({
        'results': [
          {
            'id': 4,
            'text': '开发调优',
            'slug': 'develop',
            'ref': 'develop',
            'type': 'category',
            'description': '开发相关讨论',
            'icon': 'code',
            'colors': ['0088CC', '25AAE2'],
            'relative_url': '/c/develop/4',
          },
          {
            'id': 'flutter',
            'text': 'Flutter',
            'slug': 'flutter',
            'ref': 'flutter::tag',
            'type': 'tag',
            'secondary_text': '42',
            'icon': 'tag',
            'relative_url': '/tag/flutter',
          },
          // 缺 ref 但有 slug 时自动回退 slug
          {'slug': 'fallback-only', 'type': 'tag'},
          // 既无 ref 又无 slug 的脏数据应被过滤
          {'text': 'invalid-empty'},
          'non-map-entry',
        ],
      });

      expect(items.length, 3);
      expect(items[0].isCategory, isTrue);
      expect(items[0].ref, 'develop');
      expect(items[0].text, '开发调优');
      expect(items[0].colors, ['0088CC', '25AAE2']);
      expect(items[0].relativeUrl, '/c/develop/4');

      expect(items[1].isTag, isTrue);
      expect(items[1].ref, 'flutter::tag');
      expect(items[1].secondaryText, '42');

      expect(items[2].ref, 'fallback-only');
      expect(items[2].text, 'fallback-only');
    });

    test('纯函数 matchHashtagTrigger 覆盖行首/空格后触发、空格让路标题与代码/链接避让', () {
      // 行首 `#`、`#dev`、`#分类`
      final h1 = matchHashtagTrigger('#');
      expect(h1, isNotNull);
      expect(h1!.start, 0);
      expect(h1.query, '');

      final h2 = matchHashtagTrigger('#dev');
      expect(h2, isNotNull);
      expect(h2!.start, 0);
      expect(h2.query, 'dev');

      final h3 = matchHashtagTrigger('#分类');
      expect(h3, isNotNull);
      expect(h3!.start, 0);
      expect(h3.query, '分类');

      // 空白字符（空格 / 换行 / 制表符 / 全角空格）后触发
      final h4 = matchHashtagTrigger('讨论 #dev');
      expect(h4, isNotNull);
      expect(h4!.start, 3);
      expect(h4.query, 'dev');

      final h5 = matchHashtagTrigger('第一行\n#tag');
      expect(h5, isNotNull);
      expect(h5!.start, 4);
      expect(h5.query, 'tag');

      final h6 = matchHashtagTrigger('中文\u3000#标签');
      expect(h6, isNotNull);
      expect(h6!.start, 3);
      expect(h6.query, '标签');

      // `# ` 敲空格立即返回 null，绝不干扰标题输入规则
      expect(matchHashtagTrigger('# '), isNull);
      expect(matchHashtagTrigger('#dev '), isNull);
      // `##` 与词中 `#`、URL 锚点、原子占位符后绝不误触
      expect(matchHashtagTrigger('##'), isNull);
      expect(matchHashtagTrigger('##h'), isNull);
      expect(matchHashtagTrigger('foo#bar'), isNull);
      expect(matchHashtagTrigger('https://example.com#sec'), isNull);
      expect(matchHashtagTrigger('#a\uFFFC'), isNull);

      // composing / inlineCode / link 内绝不触发
      expect(matchHashtagTrigger('#dev', hasComposing: true), isNull);
      expect(matchHashtagTrigger('#dev', inInlineCode: true), isNull);
      expect(matchHashtagTrigger('#dev', inLink: true), isNull);
    });

    testWidgets('`#` 补全支持浮层展示、键盘导航回车插入 hashtag，且 `# ` 让路标题规则', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final queries = <String>[];
      const mockItems = [
        HashtagSearchItem(
          id: 4,
          ref: 'develop',
          text: '开发调优',
          slug: 'develop',
          type: 'category',
          colors: ['0088CC'],
          relativeUrl: '/c/develop/4',
        ),
        HashtagSearchItem(
          id: 'dev-tag',
          ref: 'dev::tag',
          text: 'dev',
          slug: 'dev',
          type: 'tag',
          secondaryText: '18',
          relativeUrl: '/tag/dev',
        ),
      ];

      await _pumpComposer(
        tester,
        RichComposerEditor(
          controller: controller,
          semanticCodec: _StubSemanticCodec(),
          hashtagDataSource: (term) async {
            queries.add(term);
            return mockItems;
          },
        ),
      );
      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));

      // 输入 `讨论 #dev` 触发防抖并展示浮层
      editor.state.insertText('讨论 #dev');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump();
      expect(queries, ['dev']);
      expect(find.byType(HashtagCandidatePanel), findsOneWidget);
      expect(find.text('开发调优'), findsOneWidget);
      expect(find.text('#dev::tag'), findsOneWidget);

      // 按 ↓ 选中第二项后按 Enter 确认插入 hashtag + 空格
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.byType(HashtagCandidatePanel), findsNothing);

      final block = editor.state.blocks.first as TextBlock;
      final hashtagAtom = block.content.atoms.values
          .whereType<LinkRun>()
          .firstOrNull;
      expect(hashtagAtom, isNotNull);
      expect(hashtagAtom!.hashtagRef, 'dev::tag');
      // 保留前文 `讨论 ` 与尾随空格
      expect(block.content.text, '讨论 \uFFFC ');

      // 另起一段输入 `#` 弹出浮层后立即敲空格，浮层收起且标题输入规则生效
      editor.state.splitBlock();
      editor.state.insertText('#');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump();
      expect(find.byType(HashtagCandidatePanel), findsOneWidget);

      // 模拟真实 IME 输入空格（含前导哨兵空格），验证浮层立即收起且 `# ` 标题规则生效
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: ' # ',
          selection: TextSelection.collapsed(offset: 3),
        ),
      );
      await tester.pump();
      expect(find.byType(HashtagCandidatePanel), findsNothing);
      final headingBlock = editor.state.blocks.last as TextBlock;
      expect(headingBlock.isHeading, isTrue);
      expect(headingBlock.headingLevel, 1);

      // 行内代码与链接内输入 `#dev` 均不触发浮层
      editor.state.splitBlock();
      editor.state.toggleMark(MarkKind.inlineCode);
      editor.state.insertText('#dev');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump();
      expect(find.byType(HashtagCandidatePanel), findsNothing);

      editor.state.splitBlock();
      editor.state.insertText('link');
      final linkBlock = editor.state.blocks.last as TextBlock;
      editor.state.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: linkBlock.id, offset: 0),
          extent: EditorPosition(blockId: linkBlock.id, offset: 4),
        ),
      );
      editor.state.applyLink('https://example.com');
      editor.state.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: linkBlock.id, offset: 4),
        ),
      );
      editor.state.insertText(' #dev');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump();
      // 光标位于链接外（空格后无 link mark）应能正常触发，验证按 Esc 可关闭
      // 若在链接内部则不触发：把光标放到链接内部文字中插 `#`
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byType(HashtagCandidatePanel), findsNothing);

      editor.state.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: linkBlock.id, offset: 2),
        ),
      );
      editor.state.insertText(' #x');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump();
      expect(find.byType(HashtagCandidatePanel), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('软键盘回车（onImeNewline）可确认选中当前 `#` 候选', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await _pumpComposer(
        tester,
        RichComposerEditor(
          controller: controller,
          semanticCodec: _StubSemanticCodec(),
          hashtagDataSource: (_) async => const [
            HashtagSearchItem(
              id: 7,
              ref: 'announcement',
              text: '公告',
              slug: 'announcement',
              type: 'category',
              colors: ['E45735'],
              relativeUrl: '/c/announcement/7',
            ),
          ],
        ),
        desktop: false,
      );
      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));

      editor.state.insertText('#ann');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump();
      expect(find.byType(HashtagCandidatePanel), findsOneWidget);

      final handled = editor.onImeNewline?.call();
      await tester.pump();
      expect(handled, isTrue);
      expect(find.byType(HashtagCandidatePanel), findsNothing);

      final block = editor.state.blocks.first as TextBlock;
      final atom = block.content.atoms.values.whereType<LinkRun>().firstOrNull;
      expect(atom?.hashtagRef, 'announcement');

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
