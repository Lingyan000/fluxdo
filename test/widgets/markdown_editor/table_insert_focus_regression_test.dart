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
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:fluxdo_render/src/editor/widget/editor_table_grid.dart';

class _TestUser extends CurrentUserNotifier {
  @override
  Future<User?> build() async =>
      User(id: 1, username: 'tester', trustLevel: 1);
}

class _RichBlockTestCodec extends SemanticComposerCodec {
  _RichBlockTestCodec({this.importDelay = Duration.zero});

  final Duration importDelay;

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async {
    if (importDelay > Duration.zero) {
      await Future<void>.delayed(importDelay);
    }
    return ComposerImportResult.success(_parseMarkdown(raw));
  }
}

SemanticNode _parseMarkdown(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return SemanticNode('doc', content: [SemanticNode('paragraph')]);
  }
  if (trimmed == '---') {
    return SemanticNode('doc', content: [SemanticNode('horizontal_rule')]);
  }
  if (trimmed.startsWith('|')) {
    return SemanticNode('doc', content: [_parseTable(trimmed)]);
  }
  if (trimmed.startsWith('```')) {
    final lines = trimmed.split('\n');
    final lang = lines.first.substring(3).trim();
    final body = lines.length >= 3
        ? lines.sublist(1, lines.length - 1).join('\n')
        : '';
    return SemanticNode(
      'doc',
      content: [
        SemanticNode(
          'code_block',
          attrs: {if (lang.isNotEmpty) 'params': lang},
          content: body.isEmpty ? const [] : [SemanticNode('text', text: body)],
        ),
      ],
    );
  }
  if (trimmed.startsWith(r'$$') && trimmed.endsWith(r'$$')) {
    final body = trimmed.substring(2, trimmed.length - 2).trim();
    return SemanticNode(
      'doc',
      content: [
        SemanticNode(
          'math_block',
          content: body.isEmpty ? const [] : [SemanticNode('text', text: body)],
        ),
      ],
    );
  }
  if (trimmed.startsWith('[details=')) {
    final lines = trimmed.split('\n');
    final body = lines.length >= 3 ? lines[1] : '折叠内容';
    return SemanticNode(
      'doc',
      content: [
        SemanticNode(
          'details',
          attrs: const {'open': true},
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
    );
  }
  if (trimmed.startsWith('[spoiler]')) {
    final lines = trimmed.split('\n');
    final body = lines.length >= 3 ? lines[1] : '剧透内容';
    return SemanticNode(
      'doc',
      content: [
        SemanticNode(
          'spoiler',
          content: [
            SemanticNode(
              'paragraph',
              content: [SemanticNode('text', text: body)],
            ),
          ],
        ),
      ],
    );
  }
  if (trimmed.startsWith('[quote]')) {
    final lines = trimmed.split('\n');
    final body = lines.length >= 3 ? lines[1] : '引用内容';
    return SemanticNode(
      'doc',
      content: [
        SemanticNode(
          'blockquote',
          content: [
            SemanticNode(
              'paragraph',
              content: [SemanticNode('text', text: body)],
            ),
          ],
        ),
      ],
    );
  }
  return SemanticNode(
    'doc',
    content: [
      SemanticNode(
        'paragraph',
        content: [SemanticNode('text', text: raw)],
      ),
    ],
  );
}

SemanticNode _parseTable(String raw) {
  final lines = raw
      .trim()
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  List<String> splitCells(String line) {
    var s = line;
    if (s.startsWith('|')) s = s.substring(1);
    if (s.endsWith('|')) s = s.substring(0, s.length - 1);
    return s.split('|').map((c) => c.trim()).toList();
  }

  final headerCells = splitCells(lines.first);
  final bodyLines = lines.length > 2 ? lines.sublist(2) : const <String>[];
  SemanticNode makeCell(String text, {required bool header}) => SemanticNode(
    'table_cell',
    attrs: {'header': header},
    content: text.isEmpty ? const [] : [SemanticNode('text', text: text)],
  );

  return SemanticNode(
    'table',
    content: [
      SemanticNode(
        'table_head',
        content: [
          SemanticNode(
            'table_row',
            content: [
              for (final text in headerCells) makeCell(text, header: true),
            ],
          ),
        ],
      ),
      SemanticNode(
        'table_body',
        content: [
          for (final row in bodyLines)
            SemanticNode(
              'table_row',
              content: [
                for (final text in splitCells(row))
                  makeCell(text, header: false),
              ],
            ),
        ],
      ),
    ],
  );
}

Future<void> _pumpHost(
  WidgetTester tester,
  Widget child, {
  required bool desktop,
  bool liveRender = false,
  List<String>? pinnedTools,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  tester.view.physicalSize = desktop
      ? const Size(1100, 760)
      : const Size(390, 760);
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
    'pref_rich_toolbar_tools': ?pinnedTools,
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

void _expectTableFirstCellFocused(
  WidgetTester tester,
  FocusNode editorFocus, {
  String expectedCellText = '列 1',
  required String scenario,
}) {
  expect(find.byType(EditorTableGrid), findsOneWidget, reason: scenario);
  final cellEditable = find.descendant(
    of: find.byType(EditorTableGrid),
    matching: find.byType(EditableText),
  );
  final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
  expect(
    cellEditable,
    findsOneWidget,
    reason:
        '$scenario: 表格首格应保持编辑态（editorPrimary=${editorFocus.hasPrimaryFocus}, sel=${editor.selection}）',
  );
  final editable = tester.widget<EditableText>(cellEditable);
  expect(editable.controller.text, expectedCellText, reason: scenario);
  expect(editable.focusNode.hasFocus, isTrue, reason: scenario);
  expect(editorFocus.hasPrimaryFocus, isFalse, reason: scenario);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('表格插入后焦点稳定停留在首格（跨过后台镜像与恢复输入窗口）', () {
    testWidgets('桌面端斜杠 /table 回车插入表格，跨过 800ms/1s 镜像定时后焦点仍在首格', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: true,
      );
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.insertText('/table');
      await tester.pump();
      // 模拟真实敲字停顿 500ms 后按回车，使 1s deadline 在表格刚聚焦后到期
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();
      // 跨过 1s deadline 与 800ms debounce 后台定时镜像窗口
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      _expectTableFirstCellFocused(tester, focus, scenario: '桌面斜杠 /table 回车');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('桌面端 IR 模式斜杠 /table 回车插入表格，跨过镜像定时后焦点仍在首格', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: true,
        liveRender: true,
      );
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.insertText('/table');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      _expectTableFirstCellFocused(tester, focus, scenario: '桌面 IR 斜杠 /table');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('桌面端工具展开面板点击表格，跨过定时镜像后焦点仍在首格且可继续输入并显式落盘', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: true,
      );
      unawaited(key.currentState!.showTools());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('composer-tool-insert:table')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      _expectTableFirstCellFocused(tester, focus, scenario: '桌面工具面板插表格');

      // 直接在首格输入新内容，显式 flushToControllerAsync 仍应主动落盘
      await tester.enterText(
        find.descendant(
          of: find.byType(EditorTableGrid),
          matching: find.byType(EditableText),
        ),
        '表头甲',
      );
      await tester.pump();
      final flushFuture = key.currentState!.flushToControllerAsync();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      expect(await flushFuture, isTrue);
      expect(controller.text, contains('表头甲'));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('桌面端固定底栏按钮插入表格，跨过镜像定时后焦点留在首格', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: true,
        pinnedTools: const ['bold', 'insert:table'],
      );
      await tester.tap(find.byTooltip('表格'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      _expectTableFirstCellFocused(tester, focus, scenario: '桌面固定底栏按钮插表格');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('桌面端快捷面板选择表格，跨过镜像定时后焦点留在首格', (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: true,
      );
      unawaited(key.currentState!.showQuickPanel());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.enterText(
        find.byKey(const ValueKey('composer-tools-search')),
        '表格',
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      _expectTableFirstCellFocused(tester, focus, scenario: '桌面快捷面板插表格');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('块完成规则 |a|b| 回车建表格，跨过定时镜像后焦点留在首格 a', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: true,
      );
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.insertText('|a|b|');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      _expectTableFirstCellFocused(
        tester,
        focus,
        expectedCellText: 'a',
        scenario: '|a|b| 回车建表格',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('移动端工具岛插入表格且后续触发 resumeEditing 交接时，绝不抢走首格焦点', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: false,
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      unawaited(key.currentState!.showTools());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      // 移动端展开工具岛后软键盘收起让位，滚动工具网格找到表格并点击
      tester.view.viewInsets = const FakeViewPadding();
      await tester.pump();
      final tableTool = find.byKey(const ValueKey('composer-tool-insert:table'));
      await tester.scrollUntilVisible(
        tableTool,
        180,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('composer-tools-panel')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(tableTool);
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();

      // 模拟移动端键盘交接动画迟到回调 resumeEditing()，必须保留表格单元格焦点
      key.currentState!.resumeEditing();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      _expectTableFirstCellFocused(tester, focus, scenario: '移动端工具岛插表格');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('移动端斜杠 /table 点击插入表格，跨过镜像定时后焦点仍在首格', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: false,
      );
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.insertText('/table');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('composer-block-picker')),
          matching: find.text('表格'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      _expectTableFirstCellFocused(tester, focus, scenario: '移动端斜杠 /table 点击');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('同链路关联块插入焦点回归（代码块 / 公式块 / 容器块 / 分隔线）', () {
    testWidgets('斜杠 /code 插入代码块后跨过 800ms/1s 镜像定时，焦点保持在代码框', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: true,
      );
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.insertText('/code');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      expect(find.byType(EditorCodeBlock), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(EditorCodeBlock),
          matching: find.byType(EditableText),
        ),
        findsWidgets,
      );
      expect(focus.hasPrimaryFocus, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('斜杠 /math 插入公式块后自动进入源码编辑态并跨过镜像定时保持聚焦', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: true,
      );
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.insertText('/math');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      expect(find.byType(EditorPreviewSourceBlock), findsOneWidget);
      expect(find.byKey(kPreviewSourceTextFieldKey), findsOneWidget);
      expect(focus.hasPrimaryFocus, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('斜杠 /details、/spoiler 与工具栏引用卡插入容器块后，光标落在容器正文内而非块外下一行', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: true,
      );
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.insertText('/details');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();

      final active = editor.blockById(editor.selection!.extent.blockId);
      expect(active, isA<TextBlock>());
      expect(
        (active as TextBlock).containers.any((f) => f is DetailsFrame),
        isTrue,
        reason: '折叠详情插入后光标应停留在容器内部正文段落',
      );
      expect(active.content.text, '折叠内容');
      expect(editor.selection!.extent.offset, active.content.length);

      // 再测试剧透遮罩与引用卡片段插入，光标同样落在容器正文内
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.last.id, offset: 0),
        ),
      );
      final keyState = tester.state<RichComposerEditorState>(
        find.byType(RichComposerEditor),
      );
      final spoilerFuture = keyState.insertMarkdownSnippet(
        '[spoiler]\n剧透内容\n[/spoiler]',
      );
      await tester.pump(const Duration(milliseconds: 50));
      await spoilerFuture;
      await tester.pump();
      final spoilerBlock = editor.blockById(editor.selection!.extent.blockId);
      expect(spoilerBlock, isA<TextBlock>());
      expect(
        (spoilerBlock as TextBlock).containers.any((f) => f is SpoilerFrame),
        isTrue,
        reason: '剧透遮罩插入后光标应停留在容器内部正文段落',
      );
      expect(spoilerBlock.content.text, '剧透内容');

      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.last.id, offset: 0),
        ),
      );
      final quoteFuture = keyState.insertMarkdownSnippet(
        '[quote]\n引用内容\n[/quote]',
      );
      await tester.pump(const Duration(milliseconds: 50));
      await quoteFuture;
      await tester.pump();
      final quoteBlock = editor.blockById(editor.selection!.extent.blockId);
      expect(quoteBlock, isA<TextBlock>());
      expect(
        (quoteBlock as TextBlock).containers.any((f) => f is QuoteFrame),
        isTrue,
        reason: '引用卡插入后光标应停留在容器内部正文段落',
      );
      expect(quoteBlock.content.text, '引用内容');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('块完成 --- 回车插入分隔线后焦点正常落到下一行且不残留待编辑孤岛标记', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focus = FocusNode(debugLabel: 'HostEditorFocus');
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await _pumpHost(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focus,
          semanticCodec: _RichBlockTestCodec(
            importDelay: const Duration(milliseconds: 20),
          ),
        ),
        desktop: true,
      );
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      editor.insertText('---');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump();

      expect(editor.hasPendingIslandEdit, isFalse);
      expect(focus.hasPrimaryFocus, isTrue);
      final active = editor.blockById(editor.selection!.extent.blockId);
      expect(active, isA<TextBlock>());
      expect((active as TextBlock).containers, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });
}
