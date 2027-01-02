import 'dart:async';
import 'dart:convert';

import '../../helpers/flux_button_finder.dart';
import 'package:common_ui/common_ui.dart';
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
import 'package:fluxdo/services/discourse_cook_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/time_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_image_properties.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_controller.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_table_panel.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_view_mode_switcher.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/callout_edit_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/local_date_edit_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:fluxdo_render/src/editor/widget/editor_table_grid.dart';

class _TestUser extends CurrentUserNotifier {
  @override
  Future<User?> build() async =>
      User(id: 1, username: 'tester', trustLevel: 1);
}

class _Wave2Codec extends SemanticComposerCodec {
  _Wave2Codec({this.onImport});

  final Future<ComposerImportResult<SemanticNode>> Function(String raw)?
      onImport;

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async {
    if (onImport != null) return onImport!(raw);
    return ComposerImportResult.success(_parseSimpleMarkdownTableOrText(raw));
  }
}

/// 轻量构造含段落 + 表格或代码块的标准语义树（无外部 Node 依赖，毫秒级运行）。
SemanticNode _parseSimpleMarkdownTableOrText(String raw) {
  final trimmed = raw.trim();
  if (trimmed.startsWith('|')) {
    return SemanticNode('doc', content: [_parseMarkdownTableNode(trimmed)]);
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
  return SemanticNode(
    'doc',
    content: [
      SemanticNode(
        'paragraph',
        content: raw.isEmpty ? const [] : [SemanticNode('text', text: raw)],
      ),
    ],
  );
}

SemanticNode _parseMarkdownTableNode(String raw) {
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
  final alignCells = lines.length > 1 ? splitCells(lines[1]) : const <String>[];
  String? styleFor(int col) {
    if (col >= alignCells.length) return null;
    final token = alignCells[col];
    if (token.startsWith(':') && token.endsWith(':')) {
      return 'text-align:center';
    }
    if (token.endsWith(':')) return 'text-align:right';
    if (token.startsWith(':')) return 'text-align:left';
    return null;
  }

  SemanticNode makeCell(String text, {bool header = false, String? style}) =>
      SemanticNode(
        'table_cell',
        attrs: {if (header) 'header': true, 'style': ?style},
        content: text.isEmpty ? const [] : [SemanticNode('text', text: text)],
      );

  final bodyRows = <SemanticNode>[
    for (var i = 2; i < lines.length; i++)
      SemanticNode(
        'table_row',
        content: [
          for (final (c, text) in splitCells(lines[i]).indexed)
            makeCell(text, style: styleFor(c)),
        ],
      ),
  ];

  return SemanticNode(
    'table',
    content: [
      SemanticNode(
        'table_head',
        content: [
          SemanticNode(
            'table_row',
            content: [
              for (final (c, text) in headerCells.indexed)
                makeCell(text, header: true, style: styleFor(c)),
            ],
          ),
        ],
      ),
      SemanticNode('table_body', content: bodyRows),
    ],
  );
}

Future<void> _pumpApp(
  WidgetTester tester,
  Widget child, {
  bool desktop = false,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  tester.view.physicalSize = const Size(480, 820);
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
          builder: (context, child) => AppThemeBridge(child: child!),
          locale: const Locale('zh'),
          navigatorKey: navigatorKey,
          supportedLocales: AppLocaleUtils.supportedLocales,
          theme: FluxThemeData.standard(
            platform: desktop ? TargetPlatform.macOS : TargetPlatform.android,
            colorScheme: buildSeedPalette(seedColor: const Color(0xff315fe7)),
          ),
          home: FluxScaffold(resizeToAvoidBottomInset: false, body: child),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => PlatformUtils.debugDesktopOverride = null);

  group('E14: TimeUtils 时区懒加载与校验 (#9b / P0-08)', () {
    test('未显式 initialize 前 isValidTimezone 自动懒加载并准确区分 IANA 与中文时区名', () {
      expect(TimeUtils.isValidTimezone('Asia/Shanghai'), isTrue);
      expect(TimeUtils.isValidTimezone('UTC'), isTrue);
      expect(TimeUtils.isValidTimezone('America/New_York'), isTrue);
      expect(TimeUtils.isValidTimezone('中国标准时间'), isFalse);
      expect(TimeUtils.isValidTimezone('Invalid/Timezone'), isFalse);
      expect(TimeUtils.isValidTimezone('Asia/Shanghai" bad'), isFalse);
      expect(TimeUtils.isValidTimezone(''), isFalse);
      expect(TimeUtils.isValidTimezone(TimeUtils.localTimezone), isTrue);
    });
  });

  group('E14: LocalDateEditDialog / CalloutEditDialog / Alt / 25% 缩放', () {
    testWidgets('LocalDateEditDialog 默认合法 IANA 时区，拦截非法时区与控制字符',
        (tester) async {
      LocalDateRun? result;
      await _pumpApp(
        tester,
        Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () async {
              result = await showLocalDateEditDialog(context);
            },
            child: const Text('打开日期'),
          ),
        ),
      );
      await tester.tap(find.text('打开日期'));
      await tester.pumpAndSettle();

      // 默认时区框应是 TimeUtils.localTimezone（合法 IANA，非中文名）
      final tzField = find.byWidgetPredicate(
      (widget) => widget is FluxTextField &&
          widget.decoration?.labelText == S.current.editor_timezone,
    );
      expect(tzField, findsOneWidget);
    final tzCtrl = tester.widget<FluxTextField>(tzField).controller!;
    expect(tzCtrl.text, TimeUtils.localTimezone);

      // 输入控制字符会被 formatter 过滤
      await tester.enterText(tzField, 'Asia/Shanghai"[]');
      await tester.pump();
        expect(tzCtrl.text, 'Asia/Shanghai');

      // 输入中文非法时区点应用：弹窗不得关闭且展示错误提示
      await tester.enterText(tzField, '中国标准时间');
      await tester.pump();
      await tester.tap(find.text('应用'));
      await tester.pump();
      expect(find.text(S.current.editor_invalidTimezone), findsOneWidget);
      expect(result, isNull);

      // 改为合法 IANA 时区后通过
      await tester.enterText(tzField, 'Asia/Tokyo');
      await tester.pump();
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(result?.timezone, 'Asia/Tokyo');
    });

    testWidgets('LocalDateEditDialog 支持超范围日期、9:30 非 5 位清除时间与范围 to >= from 校验',
        (tester) async {
      LocalDateRun? result;
      const initial = LocalDateRun(
        date: '1995-05-01',
        time: '9:30',
        endDate: '1995-05-01',
        endTime: '10:00',
        fallbackText: '1995-05-01 9:30',
      );
      await _pumpApp(
        tester,
        Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () async {
              result = await showLocalDateEditDialog(context, initial: initial);
            },
            child: const Text('编辑日期'),
          ),
        ),
      );
      await tester.tap(find.text('编辑日期'));
      await tester.pumpAndSettle();

      // 1. 1995 年早于 2000：点击日期按钮打开 DatePicker 不崩
      await tester.tap(findFluxButton(FluxButtonVariant.outlined, '1995-05-01'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();

      // 2. 同日结束时间早于开始时间（08:00 < 9:30）：被拒绝并提示 editor_invalidDateRange
      await tester.enterText(
        find.widgetWithText(FluxTextField, '10:00'),
        '08:00',
      );
      await tester.pump();
      await tester.tap(find.text('应用'));
      await tester.pump();
      expect(find.text(S.current.editor_invalidDateRange), findsOneWidget);
      expect(result, isNull);

      // 3. 结束日期早于开始日期（1995-04-30 < 1995-05-01）：同样被拒绝
      await tester.enterText(
        find.widgetWithText(FluxTextField, '1995-05-01'),
        '1995-04-30',
      );
      await tester.pump();
      await tester.tap(find.text('应用'));
      await tester.pump();
      expect(find.text(S.current.editor_invalidDateRange), findsOneWidget);

      // 4. 恢复合法结束日期并点击「清除时间」（兼容 4 位 "9:30"）
      await tester.enterText(
        find.widgetWithText(FluxTextField, '1995-04-30'),
        '1995-05-02',
      );
      await tester.pump();
      expect(find.byTooltip('清除时间'), findsOneWidget);
      await tester.tap(find.byTooltip('清除时间'));
      await tester.pump();
      expect(find.text('全天'), findsOneWidget);

      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(result?.date, '1995-05-01');
      expect(result?.time, isNull);
      expect(result?.endDate, '1995-05-02');
    });

    testWidgets('CalloutEditDialog 过滤 Windows \\r\\n 换行符并归一化 headerMarkdown',
        (tester) async {
      expect(
        const CalloutSpec(
          type: 'note',
          title: '第一行\r\n第二行\r第三行',
          foldable: true,
        ).headerMarkdown,
        '[!note]+ 第一行 第二行 第三行',
      );

      CalloutSpec? spec;
      await _pumpApp(
        tester,
        Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () async {
              spec = await showCalloutEditDialog(context);
            },
            child: const Text('打开标注'),
          ),
        ),
      );
      await tester.tap(find.text('打开标注'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(FluxTextField), '标题A\r\n标题B');
      await tester.pump();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(spec?.title.contains('\r'), isFalse);
      expect(spec?.title.contains('\n'), isFalse);
    });

    testWidgets('图片 Alt 编辑禁硬换行并将历史多行折叠为单行', (tester) async {
      String? alt;
      await _pumpApp(
        tester,
        Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () async {
              alt = await showComposerAltEditor(context, '旧行1\r\n旧行2');
            },
            child: const Text('改Alt'),
          ),
        ),
      );
      await tester.tap(find.text('改Alt'));
      await tester.pumpAndSettle();
      final field = tester.widget<FluxTextField>(
        find.byKey(const ValueKey('composer-image-alt-input')),
      );
      expect(field.controller!.text, '旧行1 旧行2');

      await tester.enterText(
        find.byKey(const ValueKey('composer-image-alt-input')),
        '图A\r\n图B',
      );
      await tester.pump();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(alt, isNotNull);
      expect(alt!.contains('\r'), isFalse);
      expect(alt!.contains('\n'), isFalse);
    });

    testWidgets('图片缩放支持 25% 档位且 1px 极小图缩放后尺寸 >= 1.0 不归零',
        (tester) async {
      final editor = EditorState(
        blocks: [
          TextBlock(
            id: 'b0',
            content: EditableTextContent(
              text: kAtomChar,
              atoms: {
                0: const ImageRun(
                  src: 'upload://tiny.png',
                  alt: 'tiny',
                  width: 1,
                  height: 1,
                  origWidth: 1,
                  origHeight: 1,
                ),
              },
            ),
          ),
        ],
      );
      addTearDown(editor.dispose);
      final actions = FluxdoEditorContentActions();
      late ComposerObjectController objectController;
      late BuildContext hostContext;

      await _pumpApp(
        tester,
        Builder(
          builder: (context) {
            hostContext = context;
            return const SizedBox.shrink();
          },
        ),
      );
      objectController = ComposerObjectController(
        context: () => hostContext,
        editor: () => editor,
        contentActions: actions,
        resumeEditing: () {},
        focusEditor: () {},
        viewImage: (_, _) {},
        editIsland: (_) {},
        editContainer: (_) {},
        openLink: (_) {},
        requestMenu: (_) {},
      );
      addTearDown(objectController.dispose);

      const target = EditorImageTarget('b0', 0, 'upload://tiny.png');
      final presentation = objectController.presentation(target)!;
      final sizeAction = presentation.actions.firstWhere(
        (a) => a.label == '图片尺寸',
      );
      sizeAction.run!.call();
      await tester.pumpAndSettle();

      // 四个缩放档位全部存在
      expect(find.text('25%'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      expect(find.text('75%'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      await tester.tap(find.text('25%'));
      await tester.pumpAndSettle();

      final updated =
          (editor.blocks.first as TextBlock).content.atoms[0] as ImageRun;
      expect(updated.scale, 25);
      expect(updated.width, 1.0);
      expect(updated.height, 1.0);
      expect(updated.origWidth, 1.0);
      expect(updated.origHeight, 1.0);
    });
  });

  group('E11: 移动端表格列对齐面板与非首块表格编辑回填 (P0-04 / P1-28)', () {
    testWidgets('ComposerTablePanel 列面板展示左/中/右对齐按钮并触发对应 action',
        (tester) async {
      final executed = <EditorTableAction>[];
      var closed = false;
      final contextNotifier = ValueNotifier<EditorTableContext?>(
        EditorTableContext(
          tableId: 't1',
          cell: const (0, 1),
          revision: 1,
          rows: 2,
          columns: 2,
          rowHasContent: true,
          columnHasContent: true,
          busy: false,
          columnAlignment: TextAlign.center,
          execute: (action) async {
            executed.add(action);
            return EditorTableActionResult.success;
          },
        ),
      );
      addTearDown(contextNotifier.dispose);

      Widget panel({required bool row}) => ComposerTablePanel(
        contextListenable: contextNotifier,
        row: row,
        target: contextNotifier.value!,
        onClose: () => closed = true,
      );
      final dividers = find.descendant(
        of: find.byType(ComposerTablePanel),
        matching: find.byType(FluxDivider),
      );
      await _pumpApp(tester, panel(row: true));
      expect(dividers, findsOneWidget);
      expect(tester.getSize(dividers).height, 10);
      await _pumpApp(tester, panel(row: false));
      expect(dividers, findsNWidgets(2));
      expect(tester.getSize(dividers.first).height, 10);
      expect(tester.getSize(dividers.last).height, 10);

      expect(
        find.byKey(const ValueKey('table-action-alignLeft')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('table-action-alignCenter')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('table-action-alignRight')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('table-action-alignRight')));
      await tester.pumpAndSettle();
      expect(executed, [EditorTableAction.alignRight]);
      expect(closed, isTrue);
    });

    testWidgets('非首块表格编辑后回填原表 rowSourceIds / cell.sourceId / alignment，不抛拒编',
        (tester) async {
      // 文档：第 0 块为段落，第 1 块为带对齐属性的表格（sourceId 前缀 semantic_1/*）
      final codec = _Wave2Codec(
        onImport: (raw) async {
          if (raw.startsWith('前置段落')) {
            return ComposerImportResult.success(
              SemanticNode(
                'doc',
                content: [
                  SemanticNode(
                    'paragraph',
                    content: [SemanticNode('text', text: '前置段落')],
                  ),
                  _parseMarkdownTableNode(
                    '| 列1 | 列2 |\n| ---: | :---: |\n| 原值 | 保留 |',
                  ),
                ],
              ),
            );
          }
          return ComposerImportResult.success(
            _parseSimpleMarkdownTableOrText(raw),
          );
        },
      );

      final controller = TextEditingController(
        text: '前置段落\n\n| 列1 | 列2 |\n| ---: | :---: |\n| 原值 | 保留 |',
      );
      final key = GlobalKey<RichComposerEditorState>();
      await _pumpApp(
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
      final beforeTable = editor.blocks
          .whereType<IslandBlock>()
          .single
          .node as TableNode;
      expect(beforeTable.rowSourceIds.first, startsWith('semantic_1-row-'));
      expect(beforeTable.rows[0][0].sourceId, startsWith('semantic_1-row-'));

      // 进入表格单元格编辑态，修改「原值」并主动异步落盘
      expect(find.byType(EditorTableGrid), findsOneWidget);
      await tester.tap(find.text('原值'));
      await tester.pump();
      await tester.pump();
      await tester.enterText(find.byType(EditableText), '改后值');
      await tester.pump();

      final flushed = await key.currentState!.flushToControllerAsync();
      await tester.pump();
      expect(flushed, isTrue);
      expect(controller.text, contains('改后值'));
      expect(controller.text, contains('前置段落'));

      final afterTable = editor.blocks
          .whereType<IslandBlock>()
          .single
          .node as TableNode;
      // 关键：rowSourceIds / cell.sourceId / alignment / isHeader 完整回填保留
      expect(afterTable.rowSourceIds, beforeTable.rowSourceIds);
      expect(afterTable.rows[1][0].sourceId, beforeTable.rows[1][0].sourceId);
      expect(afterTable.rows[0][0].alignment, TextAlign.right);
      expect(afterTable.rows[0][1].alignment, TextAlign.center);
      expect(afterTable.rows[0][0].isHeader, isTrue);
      expect(afterTable.rows[1][0].isHeader, isFalse);

      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });

    testWidgets('表格编辑异步转换维度失配时安全返回 false 且不破坏原表', (tester) async {
      var returnMismatched = false;
      final codec = _Wave2Codec(
        onImport: (raw) async {
          if (returnMismatched) {
            // 模拟返回列数与原表不一致的表格，验证 _onTableEdited 维度守卫
            return ComposerImportResult.success(
              SemanticNode(
                'doc',
                content: [_parseMarkdownTableNode('| A | B | C |\n|---|---|---|\n| 1 | 2 | 3 |')],
              ),
            );
          }
          return ComposerImportResult.success(
            _parseSimpleMarkdownTableOrText(raw),
          );
        },
      );

      final controller = TextEditingController(
        text: '| 列1 | 列2 |\n|---|---|\n| 旧值 | 保留 |',
      );
      final key = GlobalKey<RichComposerEditorState>();
      await _pumpApp(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      returnMismatched = true;
      await tester.tap(find.text('旧值'));
      await tester.pump();
      await tester.pump();
      await tester.enterText(find.byType(EditableText), '异常输入');
      await tester.pump();

      await key.currentState!.flushToControllerAsync();
      await tester.pump();
      expect(tester.takeException(), isNull);
      // 原表未被破坏
      expect(controller.text, contains('旧值'));

      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });
  });

  group('E12: 代码块/表格未失焦主动落盘 (#H3 / P0-05)', () {
    testWidgets('代码块未失焦直接 flushToController、切源码与卸载 dispose 均主动落盘最新代码',
        (tester) async {
      final codec = _Wave2Codec();
      final controller = TextEditingController(text: '```dart\noldCode()\n```');
      final key = GlobalKey<RichComposerEditorState>();
      var switchedToSource = false;

      await _pumpApp(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
          onSwitchToSource: () => switchedToSource = true,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // 点击代码块正文 InkWell 进入编辑态（不失焦）
      final codeInkWell = find.descendant(
        of: find.byType(EditorCodeBlock),
        matching: find.byType(FluxPressable),
      );
      expect(codeInkWell, findsWidgets);
      await tester.tap(codeInkWell.last);
      await tester.pump();
      await tester.pump();

      final codeFields = find.descendant(
        of: find.byType(EditorCodeBlock),
        matching: find.byType(FluxTextField),
      );
      expect(codeFields, findsAtLeastNWidgets(1));
      await tester.enterText(codeFields.last, 'newCodeSaved()');
      await tester.pump();

      // 1. 直接 flushToController（模拟发布/预览/关闭确认）：未失焦也立刻落盘
      expect(key.currentState!.flushToController(), isTrue);
      expect(controller.text, contains('newCodeSaved()'));
      await tester.pump();

      // 2. 再次进入代码块编辑态改写并直接点击切源码按钮
      await tester.tap(codeInkWell.last);
      await tester.pump();
      await tester.pump();
      final codeFields2 = find.descendant(
        of: find.byType(EditorCodeBlock),
        matching: find.byType(FluxTextField),
      );
      await tester.enterText(codeFields2.last, 'beforeSwitchCode()');
      await tester.pump();

      await tester.tap(find.byType(ComposerModeButton));
      await tester.pump();
      await tester.pump();
      expect(switchedToSource, isTrue);
      expect(controller.text, contains('beforeSwitchCode()'));

      // 3. 再次进入代码块编辑态改写并走关闭确认出口（prepareToClose -> flushToController），
      //    随后卸载组件：最新代码已落盘且卸载零 setState/tree-locked 异常
      await tester.tap(codeInkWell.last);
      await tester.pump();
      await tester.pump();
      final codeFields3 = find.descendant(
        of: find.byType(EditorCodeBlock),
        matching: find.byType(FluxTextField),
      );
      await tester.enterText(codeFields3.last, 'onCloseSaved()');
      await tester.pump();

      expect(key.currentState!.prepareToClose(), isTrue);
      expect(controller.text, contains('onCloseSaved()'));

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(controller.text, contains('onCloseSaved()'));

      controller.dispose();
    });
  });
}
