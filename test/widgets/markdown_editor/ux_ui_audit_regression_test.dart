import 'dart:convert';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/app_theme.dart' show AppThemeBridge;
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart'
    show HashtagSearchItem;
import 'package:fluxdo/services/emoji_alias_service.dart' show EmojiAliasHit;
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/fading_edge_scroll_view.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_block_hover.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_block_picker.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_desktop_layout.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_shortcuts.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_table_panel.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tool_style.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_workbench.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_autocomplete_coordinator.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_editor_tools.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show CodeBlockNode, EmojiRun, ImageRun, TableNode;
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:fluxdo_render/src/editor/widget/editor_table_grid.dart';

class _AuditTestUser extends CurrentUserNotifier {
  @override
  Future<User?> build() async =>
      User(id: 1, username: 'tester', trustLevel: 1);
}

/// 轻量内存语义编解码器：支持表格、折叠详情、代码块、公式块等快速测试，不依赖外部进程。
class _AuditSemanticCodec extends SemanticComposerCodec {
  _AuditSemanticCodec({this.initialDoc});

  final SemanticNode? initialDoc;
  int _imports = 0;

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async {
    _imports++;
    if (_imports == 1 && initialDoc != null) {
      return ComposerImportResult.success(initialDoc!);
    }
    final trimmed = raw.trim();
    if (trimmed.startsWith('|')) {
      final table = _parseMarkdownTable(trimmed);
      if (table != null) {
        return ComposerImportResult.success(
          SemanticNode('doc', content: [table]),
        );
      }
    }
    if (trimmed.startsWith('[details')) {
      final lines = trimmed.split('\n');
      final body = lines.length >= 3
          ? lines.sublist(1, lines.length - 1).join('\n')
          : '折叠内容';
      return ComposerImportResult.success(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'details',
              content: [
                SemanticNode(
                  'summary',
                  content: [SemanticNode('text', text: '点开看')],
                ),
                SemanticNode(
                  'paragraph',
                  content: [SemanticNode('text', text: body)],
                ),
              ],
            ),
          ],
        ),
      );
    }
    if (trimmed.startsWith(r'$$') && trimmed.endsWith(r'$$')) {
      final latex = trimmed.substring(2, trimmed.length - 2).trim();
      return ComposerImportResult.success(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'math_block',
              content: latex.isEmpty
                  ? const []
                  : [SemanticNode('text', text: latex)],
            ),
          ],
        ),
      );
    }
    if (trimmed.startsWith('```')) {
      final lines = trimmed.split('\n');
      final lang = lines.first.substring(3).trim();
      final body = lines.length >= 3
          ? lines.sublist(1, lines.length - 1).join('\n')
          : '';
      return ComposerImportResult.success(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'code_block',
              attrs: {if (lang.isNotEmpty) 'params': lang},
              content: body.isEmpty
                  ? const []
                  : [SemanticNode('text', text: body)],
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

  SemanticNode? _parseMarkdownTable(String raw) {
    final lines = raw
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.length < 2) return null;
    List<String> splitCells(String line) {
      var s = line.trim();
      if (s.startsWith('|')) s = s.substring(1);
      if (s.endsWith('|')) s = s.substring(0, s.length - 1);
      return s.split('|').map((e) => e.trim()).toList();
    }

    final headerCells = splitCells(lines[0]);
    final sepCells = splitCells(lines[1]);
    String? alignStyle(int c) {
      if (c >= sepCells.length) return null;
      final token = sepCells[c].replaceAll(' ', '');
      final left = token.startsWith(':');
      final right = token.endsWith(':');
      if (left && right) return 'text-align:center';
      if (right) return 'text-align:right';
      if (left) return 'text-align:left';
      return null;
    }

    SemanticNode buildCell(String text, {required bool header, int col = 0}) {
      final style = alignStyle(col);
      return SemanticNode(
        'table_cell',
        attrs: {'header': header, 'style': ?style},
        content: text.isEmpty ? const [] : [SemanticNode('text', text: text)],
      );
    }

    final rows = <SemanticNode>[
      SemanticNode(
        'table_row',
        content: [
          for (var c = 0; c < headerCells.length; c++)
            buildCell(headerCells[c], header: true, col: c),
        ],
      ),
      for (var r = 2; r < lines.length; r++)
        SemanticNode(
          'table_row',
          content: () {
            final cells = splitCells(lines[r]);
            return [
              for (var c = 0; c < headerCells.length; c++)
                buildCell(
                  c < cells.length ? cells[c] : '',
                  header: false,
                  col: c,
                ),
            ];
          }(),
        ),
    ];
    return SemanticNode('table', content: rows);
  }
}

class _FakeEmojiSource implements ComposerEmojiAliasSource {
  @override
  bool get isLoaded => true;

  @override
  Future<void> ensureLoaded() async {}

  @override
  bool isKnownEmoji(String name) => name == 'smile';

  @override
  List<EmojiAliasHit> search(String query, {required int limit}) =>
      query.isNotEmpty && 'smile'.startsWith(query)
      ? const [EmojiAliasHit(name: 'smile', matchedAlias: 'smile')]
      : const [];

  @override
  void invalidate() {}
}

Future<void> _pumpAuditHost(
  WidgetTester tester,
  Widget child, {
  required bool desktop,
  Size? size,
  bool dark = false,
  bool liveRender = false,
  bool enterSoftBreak = false,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  tester.view.physicalSize =
      size ?? (desktop ? const Size(1200, 760) : const Size(390, 760));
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

  SharedPreferences.setMockInitialValues({
    'pref_composer_live_render': liveRender,
    'pref_composer_enter_soft_break': enterSoftBreak,
  });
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
        currentUserProvider.overrideWith(_AuditTestUser.new),
        emojiGroupsProvider.overrideWith(
          (ref) => Stream.value(<String, List<Emoji>>{}),
        ),
      ],
      child: TranslationProvider(
        child: AppWindow(
          builder: (context, child) => AppThemeBridge(child: child!),
          locale: const Locale('zh'),
          navigatorKey: navigatorKey,
          supportedLocales: AppLocaleUtils.supportedLocales,
          theme: FluxThemeData.standard(
            platform: desktop ? TargetPlatform.windows : TargetPlatform.android,
            colorScheme: buildSeedPalette(seedColor: const Color(0xff315fe7), brightness: dark ? Brightness.dark : Brightness.light),
          ),
          home: FluxScaffold(
            resizeToAvoidBottomInset: false,
            appBar: FluxPageBar(title: const Text('回归验证')),
            body: child,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

SemanticNode _tableAndTailDoc() => SemanticNode(
  'doc',
  content: [
    SemanticNode(
      'table',
      attrs: const {'unknownTable': 'keep'},
      content: [
        SemanticNode(
          'table_row',
          attrs: const {'unknownRow': 'r0'},
          content: [
            SemanticNode(
              'table_cell',
              attrs: const {
                'header': true,
                'style': 'text-align:center',
                'unknownCell': 'c00',
              },
              content: [SemanticNode('text', text: 'H1')],
            ),
            SemanticNode(
              'table_cell',
              attrs: const {'header': true, 'style': 'text-align:right'},
              content: [SemanticNode('text', text: 'H2')],
            ),
          ],
        ),
        SemanticNode(
          'table_row',
          content: [
            SemanticNode(
              'table_cell',
              attrs: const {'header': false, 'style': 'text-align:center'},
              content: [SemanticNode('text', text: 'R1C1')],
            ),
            SemanticNode(
              'table_cell',
              attrs: const {'header': false, 'style': 'text-align:right'},
              content: [SemanticNode('text', text: 'R1C2')],
            ),
          ],
        ),
      ],
    ),
    SemanticNode(
      'paragraph',
      content: [SemanticNode('text', text: '正文内容')],
    ),
  ],
);

void _expectToolDivider(WidgetTester tester, Axis axis) {
  final divider = find.byType(FluxDivider);
  final line = find.descendant(of: divider, matching: find.byType(ColoredBox));
  final side = FluxDivider.listSideOf(tester.element(divider));
  expect(tester.widget<ColoredBox>(line).color, side.color);
  final size = tester.getSize(line);
  expect(axis == Axis.vertical ? size.width : size.height, side.width);
}

void main() {
  group('宿主交互手感回归', () {
    testWidgets('#284 P0-1 表格单元格 Ctrl+V 粘贴 TSV 成功扩表并保留原表元数据', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'init');
      final codec = _AuditSemanticCodec(initialDoc: _tableAndTailDoc());
      await _pumpAuditHost(
        tester,
        RichComposerEditor(controller: controller, semanticCodec: codec),
        desktop: true,
      );

      // 模拟剪贴板 TSV 2x3 粘贴到 (1,1)，2x2 表格应扩为 3x4。
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            return <String, dynamic>{'text': 'A\tB\tC\nD\tE\tF'};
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

      await tester.tap(find.text('R1C2'));
      await tester.pump();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final tableNode = (editor.blocks.first as IslandBlock).node as TableNode;
      expect(tableNode.rows.length, 3);
      expect(tableNode.columnCount, 4);
      expect(tableNode.hasHeader, isTrue);
      expect(tableNode.rows[0][0].alignment, TextAlign.center);
      expect(tableNode.rows[0][1].alignment, TextAlign.right);
      expect(tableNode.rows[0][2].isHeader, isTrue);
      expect(tableNode.rows[2][0].alignment, TextAlign.center);
      final tree =
          (editor.documentBindingState as SemanticEditorProjection).source;
      expect(tree.content.first.attrs['unknownTable'], 'keep');
      expect(tree.content.first.content.first.attrs['unknownRow'], 'r0');
      expect(
        tree.content.first.content.first.content.first.attrs['unknownCell'],
        'c00',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('#284 P0-4 桌面端表格编辑态禁用格式按钮且撤销按钮衔接格内撤销不误删背后正文', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'init');
      final codec = _AuditSemanticCodec(initialDoc: _tableAndTailDoc());
      await _pumpAuditHost(
        tester,
        RichComposerEditor(controller: controller, semanticCodec: codec),
        desktop: true,
        size: const Size(1200, 760),
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      // 先对尾段做一次可撤销编辑，确保主撤销栈非空。
      final tailId = editor.blocks.last.id;
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: tailId, offset: 4)),
      );
      editor.insertText('追加');
      editor.sealHistory();
      await tester.pump();

      // 点击首格 H1 并修改内容。
      await tester.tap(find.text('H1'));
      await tester.pump();
      await tester.pump();
      final cellField = find.descendant(
        of: find.byType(EditorTableGrid),
        matching: find.byType(EditableText),
      );
      expect(cellField, findsOneWidget);
      await tester.enterText(cellField, 'H1-已修改');
      await tester.pump();

      // 点桌面工具栏「粗体」按钮应被禁用拦截，不得修改背后正文 pendingMarks。
      final boldBtn = find.byTooltip(
        '${S.current.toolPanel_bold}${composerShortcutHint('bold')}',
      );
      expect(boldBtn, findsOneWidget);
      await tester.tap(boldBtn, warnIfMissed: false);
      await tester.pump();
      expect(editor.pendingMarks, isNull);

      // 点桌面工具栏「撤销」按钮：应先撤销格内修改回到 'H1'，绝不删掉背后正文「追加」。
      final undoBtn = find.byTooltip(
        '${S.current.toolbar_undo}${composerShortcutHint('undo')}',
      );
      expect(undoBtn, findsOneWidget);
      await tester.tap(undoBtn);
      await tester.pump();
      expect(
        tester.widget<EditableText>(cellField).controller.text,
        'H1',
      );
      expect(
        (editor.textBlockById(tailId)!).content.text,
        '正文内容追加',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('#284 P0-5 移动端表格改字后立即点第 1 行面板立即可用不锁死', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'init');
      final codec = _AuditSemanticCodec(initialDoc: _tableAndTailDoc());
      await _pumpAuditHost(
        tester,
        RichComposerEditor(controller: controller, semanticCodec: codec),
        desktop: false,
      );

      await tester.tap(find.text('H1'));
      await tester.pump();
      await tester.pump();
      final cellField = find.descendant(
        of: find.byType(EditorTableGrid),
        matching: find.byType(EditableText),
      );
      // 改字后直接点击「第 1 行」，不多等额外帧。
      await tester.enterText(cellField, '新表头');
      await tester.tap(find.byKey(const ValueKey('table-row-operations')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));

      final rowAfterBtn = tester.widget<FluxButton>(
        find.byKey(const ValueKey('table-action-rowAfter')),
      );
      expect(rowAfterBtn.onPressed, isNotNull);
      expect(find.text(S.current.editor.table_changed), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('#284 P0-6 & P1-9 IR 模式下粗体/链接后触发 #hashtag、选区粗体高亮与点击不失焦', (
      tester,
    ) async {
      final initialDoc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode(
                'text',
                text: '加粗词',
                marks: [SemanticMark('strong')],
              ),
              SemanticNode('text', text: ' 普通词 '),
              SemanticNode(
                'text',
                text: '外链',
                marks: [
                  SemanticMark('link', const {'href': 'https://linux.do'}),
                ],
              ),
            ],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focus = FocusNode();
      await _pumpAuditHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _AuditSemanticCodec(initialDoc: initialDoc),
          hashtagDataSource: (term) async => const [
            HashtagSearchItem(
              type: 'category',
              ref: 'dev',
              text: '开发调优',
              slug: 'dev',
            ),
          ],
        ),
        desktop: true,
        liveRender: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      expect(editor.mode, EditorMode.ir);
      focus.requestFocus();
      await tester.pump();
      final blockId = editor.blocks.first.id;

      // (a) 选中 IR 展开态内的 "加粗词"（源 2..5），richToolbarMarks 必须命中 strong，
      // 且点击斜体后仍保持 IR 展开态且不偏移错位。
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 1)),
      );
      await tester.pump();
      final displayBefore = editor.displayBlockFor(editor.textBlockById(blockId)!);
      expect(displayBefore.content.text, startsWith('**加粗词**'));
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: blockId, offset: 2),
          extent: EditorPosition(blockId: blockId, offset: 5),
        ),
      );
      await tester.pump();
      expect(richToolbarMarks(editor), contains(MarkKind.strong));
      editor.toggleMark(MarkKind.em);
      await tester.pump();
      expect(richToolbarMarks(editor), containsAll([MarkKind.strong, MarkKind.em]));
      final displayAfter = editor.displayBlockFor(editor.textBlockById(blockId)!);
      expect(displayAfter.content.text, contains('加粗词'));

      // (b) 光标移到源末尾输入 " #de"，触发 #hashtag 候选并用鼠标点击确认，焦点保持主编辑器。
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: blockId, offset: displayAfter.content.length),
        ),
      );
      await tester.pump();
      editor.insertText(' #de');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump();
      expect(find.text('开发调优'), findsOneWidget);
      await tester.tap(find.text('开发调优'), kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(focus.hasPrimaryFocus, isTrue);
      expect(find.text('开发调优'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      focus.dispose();
      controller.dispose();
    });

    testWidgets('#282 P1-7 分段模式下 Shift+Enter 在列表/引用/普通段纯插软换行不拆块', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      await _pumpAuditHost(
        tester,
        RichComposerEditor(controller: controller, focusNode: focus),
        desktop: true,
        enterSoftBreak: false,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      focus.requestFocus();
      await tester.pump();

      // 普通段连按两次 Shift+Enter，仍为 1 段且含两个 '\n'。
      editor.insertText('首行');
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(editor.blocks.length, 1);
      expect((editor.blocks.first as TextBlock).content.text, '首行\n\n');

      // 转为列表项再按 Shift+Enter，不拆块。
      editor.toggleList(ordered: false);
      await tester.pump();
      final listCountBefore = editor.blocks.length;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(editor.blocks.length, listCountBefore);

      await tester.pumpWidget(const SizedBox.shrink());
      focus.dispose();
      controller.dispose();
    });

    testWidgets('#284 P1-8 公式空源码删块与代码块改 mermaid 切双态块后焦点完整归还主编辑器', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode('math_block', content: [SemanticNode('text', text: 'x=1')]),
          SemanticNode(
            'code_block',
            attrs: const {'params': 'dart'},
            content: [SemanticNode('text', text: 'void main() {}')],
          ),
          SemanticNode('paragraph', content: [SemanticNode('text', text: '尾段')]),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focus = FocusNode();
      await _pumpAuditHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _AuditSemanticCodec(initialDoc: doc),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      // 1) 公式块进入编辑态 → 清空源码 → 点应用删块 → 焦点归还主编辑器。
      final mathId = editor.blocks.first.id;
      editor.requestIslandEdit(mathId);
      await tester.pump();
      await tester.pump();
      final sourceField = find.descendant(
        of: find.byType(EditorPreviewSourceBlock),
        matching: find.byType(FluxTextField),
      );
      expect(sourceField, findsOneWidget);
      await tester.enterText(sourceField, '   ');
      await tester.tap(find.text('应用'));
      await tester.pump();
      await tester.pump();
      expect(editor.blocks.any((b) => b.id == mathId), isFalse);
      expect(focus.hasPrimaryFocus, isTrue);

      // 2) 代码块改语言为 mermaid 切双态块后焦点不掉进焦点黑洞。
      final codeBlock = editor.blocks.whereType<IslandBlock>().first;
      editor.requestIslandEdit(codeBlock.id);
      await tester.pump();
      await tester.pump();
      final langField = find.descendant(
        of: find.byType(EditorCodeBlock),
        matching: find.byType(FluxTextField),
      ).first;
      await tester.enterText(langField, 'mermaid');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump();
      expect(
        ((editor.blockById(codeBlock.id) as IslandBlock).node as CodeBlockNode)
            .language,
        'mermaid',
      );
      expect(focus.hasPrimaryFocus, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      focus.dispose();
      controller.dispose();
    });

    testWidgets('#284 P1-10 引用块内插 /details 光标落在子容器内不掉出外层逃生空段', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'blockquote',
            content: [SemanticNode('paragraph')],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      await _pumpAuditHost(
        tester,
        RichComposerEditor(
          controller: controller,
          semanticCodec: _AuditSemanticCodec(initialDoc: doc),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final qId = editor.blocks.first.id;
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: qId, offset: 0)),
      );
      editor.insertText('/details');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      await tester.pump();

      final caretBlock = editor.textBlockById(editor.selection!.extent.blockId)!;
      expect(caretBlock.containers.any((f) => f is QuoteFrame), isTrue);
      expect(caretBlock.containers.any((f) => f is DetailsFrame), isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('#284 P1-11 有字段落行中 /details 剥离前分隔空格且单步撤销', (
      tester,
    ) async {
      final controller = TextEditingController();
      await _pumpAuditHost(
        tester,
        RichComposerEditor(
          controller: controller,
          semanticCodec: _AuditSemanticCodec(
            initialDoc: SemanticNode('doc', content: [SemanticNode('paragraph')]),
          ),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      editor.insertText('hello /details');
      editor.sealHistory();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      await tester.pump();

      // 前段干净保留 "hello" 无尾随空格。
      expect((editor.blocks.first as TextBlock).content.text, 'hello');
      expect(
        editor.blocks.any(
          (b) => b.containers.any((f) => f is DetailsFrame),
        ),
        isTrue,
      );
      // 仅按 1 次撤销直接回到 "hello /details"。
      editor.undo();
      await tester.pump();
      expect(editor.blocks.length, 1);
      expect((editor.blocks.first as TextBlock).content.text, 'hello /details');

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('#284 P1-12 :emoji 候选确认与 :name: 短码转换均为单步原子撤销', (
      tester,
    ) async {
      final editor = EditorState(
        blocks: [TextBlock(id: 'p0', content: EditableTextContent(text: 'hi :sm'))],
      );
      addTearDown(editor.dispose);
      editor.updateSelection(
        EditorSelection.collapsed(const EditorPosition(blockId: 'p0', offset: 6)),
      );
      editor.sealHistory();

      final actions = FluxdoEditorContentActions();
      final coordinator = ComposerAutocompleteCoordinator(
        editor: () => editor,
        session: () => null,
        contentActions: actions,
        sessionEpoch: () => 0,
        isSessionLive: (_, _) => true,
        isMounted: () => true,
        resumeEditing: () {},
        mentionDataSource: () => null,
        hashtagDataSource: () => (_) async => const [],
        blockCommands: () => const [],
        onInsertEmoji: (name) =>
            editor.insertAtom(EmojiRun(name: name, url: '/emoji/$name.png')),
        onOpenEmojiPanelWithQuery: (_) {},
        emojiAliasSource: _FakeEmojiSource(),
      );
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            locale: const Locale('zh'),
            navigatorKey: navigatorKey,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: FluxScaffold(
              body: Builder(
                builder: (ctx) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    coordinator.updateOnDocChanged(ctx, editor);
                  });
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      // 候选确认
      final handled = coordinator.handleImeNewline(editor);
      expect(handled, isTrue);
      expect(
        (editor.blocks.first as TextBlock).content.atoms.values.whereType<EmojiRun>(),
        hasLength(1),
      );
      // 1 次撤销直接恢复 'hi :sm'。
      editor.undo();
      expect((editor.blocks.first as TextBlock).content.text, 'hi :sm');

      // 短码自动转换 ':smile:'
      editor.insertText('ile:');
      editor.sealHistory();
      coordinator.updateOnDocChanged(
        tester.element(find.byType(FluxScaffold)),
        editor,
      );
      expect(
        (editor.blocks.first as TextBlock).content.atoms.values.whereType<EmojiRun>(),
        hasLength(1),
      );
      editor.undo();
      expect((editor.blocks.first as TextBlock).content.text, 'hi :smile:');
    });

    testWidgets('#284 P1-13 左栏胶囊在普通引用与 AI 引用识别为 quote，选正文解除引用', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'blockquote',
            content: [
              SemanticNode('paragraph', content: [SemanticNode('text', text: '普通引用')]),
            ],
          ),
          SemanticNode(
            'blockquote',
            attrs: const {'aiGenerated': true},
            content: [
              SemanticNode('paragraph', content: [SemanticNode('text', text: 'AI引用')]),
            ],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      await _pumpAuditHost(
        tester,
        RichComposerEditor(
          controller: controller,
          semanticCodec: _AuditSemanticCodec(initialDoc: doc),
        ),
        desktop: true,
        size: const Size(1200, 760),
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      for (final block in editor.blocks.whereType<TextBlock>().toList()) {
        editor.updateSelection(
          EditorSelection.collapsed(EditorPosition(blockId: block.id, offset: 0)),
        );
        await tester.pump();
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('composer-block-type')),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        final picker = tester
            .widget<ComposerBlockPicker>(find.byType(ComposerBlockPicker))
            .controller;
        expect(picker.selectedId, 'quote');

        await tester.tap(
          find.byKey(const ValueKey('composer-block-choice-paragraph')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        await tester.pump();
        expect(editor.textBlockById(block.id)!.quoteDepth, 0);
      }

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('#284 P1-14 & #283 P1-13 & P2-16 移动端单图底栏统一 < 返回并折叠光标、右侧按钮风格统一', (
      tester,
    ) async {
      final controller = TextEditingController();
      await _pumpAuditHost(
        tester,
        RichComposerEditor(controller: controller),
        desktop: false,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final id = editor.blocks.first.id;
      editor.insertAtom(
        const ImageRun(
          src: 'https://example.com/a.png',
          alt: 'a.png',
          width: 200,
          height: 200,
        ),
      );
      await tester.pump();
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: id, offset: 0),
          extent: EditorPosition(blockId: id, offset: 1),
        ),
      );
      await tester.pump();
      await tester.pump();

      // 左侧统一由 ComposerReplacedToolbarBar 提供 < 返回键。
      final backBtn = find.byKey(const ValueKey('composer-context-toolbar-back'));
      expect(backBtn, findsOneWidget);
      // 右侧操作区全为 TextButton.icon（查看 / 续写 / 更多），无孤立裸 IconButton。
      final objectBar = find.byKey(const ValueKey('composer-object-toolbar'));
      expect(
        find.descendant(of: objectBar, matching: find.byType(FluxIconButton)),
        findsNothing,
      );
      expect(find.text('续写'), findsOneWidget);

      // 点 < 返回后光标折叠到图片右侧，直接输入立刻生效。
      await tester.tap(backBtn);
      await tester.pump();
      await tester.pump();
      expect(editor.selection, isNotNull);
      expect(editor.selection!.isCollapsed, isTrue);
      editor.insertText('abc');
      expect((editor.textBlockById(id)!).content.text, contains('abc'));

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('#284 P2-15 桌面左胶囊点表格与普通代码块「编辑」优先走原地编辑不弹源码框', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          _tableAndTailDoc().content.first,
          SemanticNode(
            'code_block',
            attrs: const {'params': 'dart'},
            content: [SemanticNode('text', text: 'print(1);')],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      await _pumpAuditHost(
        tester,
        RichComposerEditor(
          controller: controller,
          semanticCodec: _AuditSemanticCodec(initialDoc: doc),
        ),
        desktop: true,
        size: const Size(1200, 760),
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      // 1) 选中表格 → 左胶囊菜单点「编辑」→ 原地展开单元格 EditableText，不弹「编辑源码」弹窗。
      final tableId = editor.blocks[0].id;
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: tableId, offset: 0),
          extent: EditorPosition(blockId: tableId, offset: 1),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('composer-block-hover-select')),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      await tester.tap(find.text('编辑'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.text('编辑源码'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(EditorTableGrid),
          matching: find.byType(EditableText),
        ),
        findsOneWidget,
      );

      // 2) 选中代码块 → 左胶囊菜单点「编辑」→ 原地进入 EditorCodeBlock 编辑态，不弹「编辑源码」。
      final codeId = editor.blocks[1].id;
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: codeId, offset: 0),
          extent: EditorPosition(blockId: codeId, offset: 1),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('composer-block-hover-select')),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      await tester.tap(find.text('编辑'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.text('编辑源码'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(EditorCodeBlock),
          matching: find.byType(EditableText),
        ),
        findsWidgets,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });
  });

  group('多端 UI 视觉精修回归', () {
    testWidgets('#283 P0-2 斜杠面板含底部分割线、垂直渐隐与可见滚动条', (tester) async {
      final controller = TextEditingController();
      await _pumpAuditHost(
        tester,
        RichComposerEditor(controller: controller),
        desktop: true,
        dark: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      editor.insertText('/');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));

      expect(
        find.byKey(const ValueKey('composer-block-picker-footer-divider')),
        findsOneWidget,
      );
      final fading = tester.widget<FadingEdgeScrollView>(
        find.descendant(
          of: find.byType(ComposerBlockPicker),
          matching: find.byType(FadingEdgeScrollView),
        ),
      );
      expect(fading.scrollDirection, Axis.vertical);
      expect(fading.fadeRight, isTrue);
      final scrollbar = tester.widget<FluxScrollbar>(
        find.descendant(
          of: find.byType(ComposerBlockPicker),
          matching: find.byType(FluxScrollbar),
        ),
      );
      final thumbColor = scrollbar.thumbColor;
      expect(thumbColor, isNotNull);
      expect(thumbColor!.a, greaterThanOrEqualTo(0.55));

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('#283 P0-3 & P1-11 窄窗 640x700 底部留白 88、渐隐遮罩、底栏紧贴无空档与暗色分割线', (
      tester,
    ) async {
      const viewport = ComposerDesktopViewport(
        size: Size(640, 700),
        topInset: 56,
        child: SizedBox.shrink(),
      );
      expect(viewport.useRail, isFalse);
      expect(viewport.documentBottomInset, 88);

      final controller = TextEditingController();
      await _pumpAuditHost(
        tester,
        RichComposerEditor(controller: controller),
        desktop: true,
        dark: true,
        size: const Size(640, 700),
      );

      expect(
        find.byKey(const ValueKey('composer-desktop-narrow-bottom-fade')),
        findsOneWidget,
      );
      final toolsScroll = tester.getRect(
        find.byKey(const ValueKey('composer-desktop-pinned-tools')),
      );
      final toolsRow = tester.getRect(
        find.descendant(
          of: find.byKey(const ValueKey('composer-desktop-pinned-tools')),
          matching: find.byType(Row),
        ),
      );
      // 非溢出时外框宽度应紧贴按钮行实际宽度，不再留出 ~50px 突兀空白。
      expect((toolsScroll.width - toolsRow.width).abs(), lessThanOrEqualTo(2.0));

      // 暗色下也沿用主题的物理细线，横向槽位保持不变。
      await tester.pumpWidget(
        AppWindow(
          theme: FluxThemeData.standard(brightness: Brightness.dark),
          home: const FluxScaffold(body: Center(child: ComposerToolbarDivider())),
        ),
      );
      _expectToolDivider(tester, Axis.vertical);
      expect(tester.getSize(find.byType(ComposerToolbarDivider)).width, 5);

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('#283 P1-5 桌面端 H1 左侧胶囊对齐首行视觉中线，普通段保持 rect.top + 4', (
      tester,
    ) async {
      final state = EditorState(
        blocks: [
          TextBlock(
            id: 'h1_blk',
            kind: TextBlockKind.heading,
            headingLevel: 1,
            content: EditableTextContent(text: '一级标题'),
          ),
          TextBlock(
            id: 'p_blk',
            content: EditableTextContent(text: '普通段落'),
          ),
        ],
      );
      addTearDown(state.dispose);
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final actions = FluxdoEditorContentActions();

      await _pumpAuditHost(
        tester,
        ComposerBlockHover(
          editor: state,
          contentActions: actions,
          focusNode: focus,
          topInset: 0,
          bottomInset: 0,
          desktop: true,
          onMenu: (_, _) async {},
          onPicker: (_, _) async {},
          child: Padding(
            padding: const EdgeInsets.only(left: 100),
            child: FluxdoEditor(
              state: state,
              focusNode: focus,
              contentActions: actions,
              baseTextStyle: const TextStyle(fontSize: 16, height: 1.5),
            ),
          ),
        ),
        desktop: true,
      );

      focus.requestFocus();
      state.updateSelection(
        EditorSelection.collapsed(
          const EditorPosition(blockId: 'h1_blk', offset: 0),
        ),
      );
      await tester.pump();
      await tester.pump();
      final h1Rect = actions.objectBounds(const EditorBlockTarget('h1_blk'))!;
      final h1Handle = tester.getRect(
        find.byKey(const ValueKey('composer-block-hover-handle-position')),
      );
      expect(h1Handle.top - h1Rect.top, greaterThan(10.0));

      state.updateSelection(
        EditorSelection.collapsed(
          const EditorPosition(blockId: 'p_blk', offset: 0),
        ),
      );
      await tester.pump();
      await tester.pump();
      final pRect = actions.objectBounds(const EditorBlockTarget('p_blk'))!;
      final pHandle = tester.getRect(
        find.byKey(const ValueKey('composer-block-hover-handle-position')),
      );
      expect(pHandle.top - pRect.top, closeTo(4.0, 1.0));
    });

    testWidgets('#283 P1-7 ComposerTableControls 在 cell == null 时折叠隐藏', (
      tester,
    ) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: FluxScaffold(
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ComposerTableControls(cell: null, onOpen: (_, _) {}),
                ],
              ),
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('table-row-operations')), findsNothing);
      expect(tester.getSize(find.byType(ComposerTableControls)).height, 0);
    });

    testWidgets('#283 P1-12 桌面对象菜单避让选中块正文并于危险操作前插细分割线', (
      tester,
    ) async {
      const anchorRect = Rect.fromLTWH(20, 120, 64, 32);
      const blockRect = Rect.fromLTWH(92, 116, 400, 64);
      await _pumpAuditHost(
        tester,
        Builder(
          builder: (ctx) => Center(
            child: FluxButton(
              onPressed: () {
                showComposerObjectMenu(
                  ctx,
                  ComposerObjectSelection(
                    label: '段落',
                    rect: blockRect,
                    dismiss: () {},
                    after: () {},
                    actions: [
                      ComposerObjectAction('复制', AppIcons.copy, () {}),
                      ComposerObjectAction(
                        '删除段落',
                        AppIcons.trash,
                        () {},
                        destructive: true,
                      ),
                    ],
                  ),
                  globalAnchorRect: anchorRect,
                );
              },
              child: const Text('打开菜单'),
            ),
          ),
        ),
        desktop: true,
        dark: true,
      );

      await tester.tap(find.text('打开菜单'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));

      expect(
        find.byKey(const ValueKey('composer-object-menu-destructive-divider')),
        findsOneWidget,
      );
      final panelRect = tester.getRect(
        find.byKey(const ValueKey('composer-anchored-panel')),
      );
      // 菜单顶部应落在选中块底缘下方并留出 6px 呼吸间距，不遮挡选中块正文。
      expect(panelRect.top, greaterThanOrEqualTo(blockRect.bottom + 5.0));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    });

    testWidgets('#283 P2-14 & P2-15 移动端无 metaBar 收紧工具岛第一行且暗色分割线跟随主题', (
      tester,
    ) async {
      await _pumpAuditHost(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: ComposerWorkbench(
            metadata: null,
            controls: const [SizedBox(width: 30, height: 30)],
            tools: const SizedBox(height: 44),
          ),
        ),
        desktop: false,
        dark: true,
      );

      final ctxRow = tester.getRect(
        find.byKey(const ValueKey('composer-context-row')),
      );
      expect(ctxRow.height, 32.0);
      _expectToolDivider(tester, Axis.horizontal);
      expect(tester.getSize(find.byType(FluxDivider)).height, 1);
    });
  });
}
