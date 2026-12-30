import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/services/emoji_alias_service.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart'
    show HashtagSearchItem;
import 'package:fluxdo/widgets/markdown_editor/composer_shortcuts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_element_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_elements.dart';
import 'package:fluxdo/widgets/markdown_editor/diagram_preview.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_target.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_switch_fade.dart';
import 'package:fluxdo/widgets/markdown_editor/editor_tools.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/poll_builder_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/source_autocomplete.dart';
import 'package:fluxdo/widgets/markdown_editor/source_list_edit.dart';
import 'package:fluxdo/widgets/markdown_editor/source_image_group.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/markdown_insertion_anchor.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_editor_tools.dart';

import 'composer_interaction_test.dart' show pumpApp;

TextEditingValue input(String text) => TextEditingValue(
  text: text,
  selection: TextSelection.collapsed(offset: text.length),
);

void main() {
  test('工具 id 唯一，源码与富文本都有文字样式和清单', () {
    final source = editorTools.map((e) => e.id).toSet();
    final rich = richEditorTools.map((e) => e.id).toSet();
    expect(source, hasLength(editorTools.length));
    expect(source, containsAll(ComposerElement.values.map((e) => e.name)));
    expect(
      source.intersection(rich),
      containsAll([
        'checklist',
        'markDone',
        ...ComposerStyle.values.map((e) => e.name),
      ]),
    );
    expect(
      resolveVisibleTools(['insertBlock', 'codeBlock', 'toc']).map((e) => e.id),
      ['insertBlock', 'codeBlock', 'toc'],
    );
  });
  test('嵌套清单续写、退出、反向选区与永久勾选', () {
    const formatter = SourceTaskFormatter();
    TextEditingValue enter(String text) =>
        formatter.formatEditUpdate(input(text), input('$text\n'));
    expect(enter('  - [x] 第一项').text, '  - [x] 第一项\n  - [ ] ');
    expect(enter('> 1. [ ] 第一项').text, '> 1. [ ] 第一项\n> 2. [ ] ');
    expect(enter('- [ ] ').text, '');
    expect(enter('```\n- [ ] 代码').text, '```\n- [ ] 代码\n');
    expect(enter('> 1) [x] 甲').text, '> 1) [x] 甲\n> 2) [ ] ');
    const lines = '- 甲\n  - 乙';
    final tasks = editSourceLines(
      TextEditingValue(
        text: lines,
        selection: TextSelection(baseOffset: lines.length, extentOffset: 0),
      ),
      SourceLineAction.checklist,
    );
    expect(tasks.text, '- [ ] 甲\n  - [ ] 乙');
    expect(tasks.selection.baseOffset, tasks.text.length);
    expect(
      editSourceLines(tasks, SourceLineAction.markDone).text,
      '- [x] 甲\n  - [x] 乙',
    );
    expect(editSourceLines(tasks, SourceLineAction.checklist).text, lines);
    expect(
      editSourceLines(input('- [X] 保持'), SourceLineAction.markDone).text,
      '- [X] 保持',
    );
  });
  test('引用中的代码不触发任务删除或续写，退出引用后恢复', () {
    const formatter = SourceTaskFormatter();
    for (final raw in [
      '> ```md\n> - [ ] ',
      '> > ~~~\n> > - [ ] ',
      '> ````\n> ```\n> - [ ] ',
      '```\n> ```\n- [ ] ',
    ]) {
      expect(deleteSourceTaskPrefix(input(raw)), isNull, reason: raw);
      final enter = formatter.formatEditUpdate(input(raw), input('$raw\n'));
      expect(enter.text, '$raw\n', reason: raw);
    }
    for (final before in [
      '> ```\n',
      '> ```\n> ```\n> ',
      '> ```\n\n> ',
      '> > ~~~\n> ',
    ]) {
      final raw = '$before- [ ] ';
      expect(
        deleteSourceTaskPrefix(input(raw))?.text,
        '$before- ',
        reason: raw,
      );
    }
  });
  test('无序清单首项退格分两步，后续项和向前删除整体移除前缀', () {
    const formatter = SourceTaskFormatter();
    TextEditingValue delete(String text, int offset, {bool forward = false}) {
      final start = forward ? offset : offset - 1;
      return formatter.formatEditUpdate(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: offset),
        ),
        TextEditingValue(
          text: text.replaceRange(start, start + 1, ''),
          selection: TextSelection.collapsed(offset: start),
        ),
      );
    }

    for (final prefix in ['- [] ', '- [ ] ', '* [x] ', '1. [X] ']) {
      final before = '前文\n>   ${prefix[0]} 上一项\n>   ';
      final full = '$before$prefix正文\n下一行';
      for (final i in [0, prefix.length - 2, prefix.length - 1]) {
        final start = before.length + i;
        for (final value in [
          delete(full, start + 1),
          delete(full, start, forward: true),
        ]) {
          expect(value.text, '$before正文\n下一行');
          expect(value.selection.extentOffset, before.length);
        }
      }
      if (!prefix.startsWith('1.')) {
        const quote = '前文\n>   ';
        final first = '$quote$prefix正文\n下一行';
        final plain = delete(first, quote.length + prefix.length);
        expect(plain.text, '$quote${prefix[0]} 正文\n下一行');
        expect(plain.selection.extentOffset, quote.length + 2);
        expect(
          delete(plain.text, plain.selection.extentOffset).text,
          '$quote正文\n下一行',
        );
        expect(
          delete(first, quote.length, forward: true).text,
          '$quote正文\n下一行',
        );
      }
    }
    expect(delete('- []', 4).text, '- ');
    expect(delete('- []正文', 4).text, '- 正文');
    expect(delete('- ', 2).text, isEmpty);
    expect(
      deleteSourceTaskPrefix(input('- [ ] 甲\n  - [] '))!.text,
      '- [ ] 甲\n  - ',
    );
    expect(
      deleteSourceTaskPrefix(input('- [ ] 甲\n  - [] 乙\n- [ ] '))!.text,
      '- [ ] 甲\n  - [] 乙\n',
    );
    expect(
      deleteSourceTaskPrefix(input('> - [ ] 甲\n- []'))!.text,
      '> - [ ] 甲\n- ',
    );
    expect(delete('- [ ] 甲乙', 7).text, '- [ ] 乙');
    expect(delete('- [x](url)', 5).text, '- [x(url)');
    expect(delete('- 普通项', 2).text, '普通项');
    expect(delete('前文 [ ] ', 7).text, '前文 [ ]');
    expect(delete('```\n- [ ] ', 10).text, '```\n- [ ]');
    expect(
      editSourceLines(input('- [] 任务'), SourceLineAction.markDone).text,
      '- [x] 任务',
    );
  });
  test('源码全选删除不保留列表符，正向和反向选区一致', () {
    const formatter = SourceTaskFormatter();
    for (final raw in ['- []', '- [ ] 甲', '- [ ] 甲\n- [x] 乙', '- 甲\n- 乙']) {
      for (final reversed in [false, true]) {
        final value = TextEditingValue(
          text: raw,
          selection: TextSelection(
            baseOffset: reversed ? raw.length : 0,
            extentOffset: reversed ? 0 : raw.length,
          ),
        );
        expect(
          formatter.formatEditUpdate(value, input('')),
          input(''),
          reason: raw,
        );
      }
    }
  });
  test('选区清理覆盖所有新增样式且不改变链接', () {
    for (final style in ComposerStyle.values) {
      expect(
        stripSimpleInlineFormatting(
          '<${style.tag}>样式</${style.tag}> [链接](https://a.b)',
        ),
        '样式 [链接](https://a.b)',
      );
    }
  });
  test('表格粘贴保留空单元格并转义分隔符，代码围栏不提前闭合', () {
    expect(
      composerTable('A\tB\r\n1\t甲|乙\r\n2\t\n', 1, 1, '列'),
      '| A | B |\n| --- | --- |\n| 1 | 甲\\|乙 |\n| 2 |  |',
    );
    expect(composerTable('', 0, 2, '列'), isNull);
    expect(fencedCode('```\n代码', 'text'), '````text\n```\n代码\n````');
  });
  test('特权插件受开关、用户权限及是否为首帖限制', () {
    const create = ComposerTarget(canHostEvent: true);
    const reply = ComposerTarget(canQuote: true);
    const settings = {
      'policy_enabled': true,
      'discourse_events_enabled': true,
      'discourse_post_event_enabled': true,
    };
    const user = {
      'can_create_policy': true,
      'can_create_discourse_post_event': true,
    };
    expect(ComposerElement.calendar.available(create, settings, user), isTrue);
    expect(ComposerElement.calendar.available(reply, settings, user), isFalse);
    expect(ComposerElement.event.available(create, settings, user), isTrue);
    expect(ComposerElement.event.available(reply, settings, user), isFalse);
    expect(ComposerElement.policy.available(reply, settings, {}), isFalse);
    expect(ComposerElement.policy.available(reply, {}, user), isFalse);
    expect(ComposerElement.policy.available(reply, settings, user), isTrue);
    expect(
      ComposerElement.quoteReply.available(create, settings, user),
      isFalse,
    );
    expect(ComposerElement.quoteReply.available(reply, settings, user), isTrue);
    const denied = {'can_create_poll': false};
    expect(reply.canCreatePoll(denied), isFalse);
    expect(reply.canCreatePoll({...denied, 'staff': true}), isTrue);
    expect(
      const ComposerTarget(isPmWithNonHumanUser: true).canCreatePoll(denied),
      isTrue,
    );
  });
  test('源码在网格和轮播之间切换不重套标记，不跨过正文', () {
    const images = '![甲](upload://a.png)\n![乙](upload://b.png)';
    final grid = sourceImageGroup(input(images), carousel: false)!;
    expect(grid.text, '[grid]\n$images\n[/grid]');
    final carousel = sourceImageGroup(grid, carousel: true)!;
    expect(carousel.text, '[grid mode=carousel]\n$images\n[/grid]');
    expect(sourceImageGroup(carousel, carousel: false), grid);
    expect(sourceImageGroup(carousel, carousel: true), carousel);
    final separated = images.replaceFirst('\n', '\n正文\n');
    expect(sourceImageGroup(input(separated), carousel: true), isNull);
  });
  test('源码轮播等待全部图片，按选择顺序组成图片组且不吞掉中途编辑', () {
    for (final edit in [false, true]) {
      final controller = TextEditingController(text: '尾段')
        ..selection = const TextSelection.collapsed(offset: 0);
      final anchors = MarkdownInsertionAnchors(controller);
      final origin = anchors.capture();
      final batch = SourceImageBatch(
        anchors,
        origin,
        2,
        '[grid mode=carousel]',
      );
      anchors.release(origin);
      void upload(int index) {
        final raw = '![$index](upload://$index.png)';
        anchors.insertBlock(batch.images[index], raw);
        batch.delivered(index, raw);
        batch.release(index);
      }

      upload(1);
      expect(controller.text, '![1](upload://1.png)\n尾段');
      if (edit) {
        controller.text = controller.text.replaceFirst('![1]', '![用户改过]');
      }
      upload(0);
      if (edit) {
        expect(
          controller.text,
          '![0](upload://0.png)\n![用户改过](upload://1.png)\n尾段',
        );
      } else {
        expect(
          controller.text,
          '[grid mode=carousel]\n![0](upload://0.png)\n![1](upload://1.png)\n[/grid]\n尾段',
        );
        expect(controller.selection.baseOffset, 0);
      }
      anchors.dispose();
      controller.dispose();
    }
  });
  test('模板保留未识别变量，支持重复替换和缺省值', () {
    expect(
      expandTemplate(
        '%{my_username}/%{my_username} %{reply_to_name,fallback:大家} %{unknown}',
        {'my_username': '小林', 'reply_to_name': null},
      ),
      '小林/小林 大家 %{unknown}',
    );
  });
  test('排序投票保留群组、动态和外部属性', () {
    final poll = PollSpec.tryParse(
      '[poll type=ranked_choice dynamic=true groups=a,b name=origin]\n* 甲\n* 乙\n[/poll]',
    )!;
    final back = PollSpec.tryParse(poll.toBBCode())!;
    expect(back.type, kPollTypeRanked);
    expect(back.extraAttrs, {
      'name': 'origin',
      'groups': 'a,b',
      'dynamic': 'true',
    });
    expect(back.options, ['甲', '乙']);
  });
  test('源码补全跳过代码、组合输入和网址', () {
    expect(sourceTrigger(input('前文 ／表格'))?.query, '表格');
    expect(sourceTrigger(input('#dev'))?.query, 'dev');
    expect(sourceTrigger(input('试试 :笑'))?.query, '笑');
    for (final text in [
      '```dart\n/table',
      '`:smile',
      'https://a.dev/path',
      '# 标题',
      '12:30',
      '[链接](#url',
    ]) {
      expect(sourceTrigger(input(text)), isNull, reason: text);
    }
    expect(
      sourceTrigger(
        input('/拼').copyWith(composing: const TextRange(start: 1, end: 2)),
      ),
      isNull,
    );
  });
  testWidgets('源码插入脚注与摘录时直接选中占位正文，有选区时原样包裹', (tester) async {
    final key = GlobalKey<MarkdownToolbarState>();
    final controller = TextEditingController(text: '前后');
    addTearDown(controller.dispose);
    await pumpApp(
      tester,
      FluxScaffold(
        body: MarkdownToolbar(
          key: key,
          controller: controller,
          visibleToolIds: const ['footnote', 'excerpt'],
        ),
      ),
    );
    controller.selection = const TextSelection.collapsed(offset: 1);
    await key.currentState!.insertElement(ComposerElement.footnote);
    expect(controller.text, '前^[${S.current.editor_footnote}]后');
    expect(
      controller.selection.textInside(controller.text),
      S.current.editor_footnote,
    );
    controller.value = input('前文');
    await key.currentState!.insertElement(ComposerElement.excerpt);
    expect(
      controller.selection.textInside(controller.text),
      S.current.editor_excerptPlaceholder,
    );
    controller.value = const TextEditingValue(
      text: '前**粗体**后',
      selection: TextSelection(baseOffset: 1, extentOffset: 7),
    );
    await key.currentState!.insertElement(ComposerElement.excerpt);
    expect(controller.text, '前\n\n[excerpt]\n**粗体**\n[/excerpt]\n\n后');
  });

  testWidgets('粘贴显示实际数据行和最宽列，清空恢复手填值，插入时忽略隐藏字段', (tester) async {
    await pumpApp(tester, const FluxScaffold(body: SizedBox()));
    final ctx = tester.element(find.byType(FluxScaffold));
    final result = composeElement(ctx, ComposerElement.customTable, '');
    await tester.pumpAndSettle();
    final fields = find.byType(FluxTextField);
    final s = S.current;
    await tester.enterText(fields.first, '4');
    await tester.enterText(fields.at(1), '7');
    const data = 'A\tB\r\n1\t乙|丙\t\t\r\n2\t3\r\n4\r\n';
    await tester.enterText(fields.last, data);
    await tester.pumpAndSettle();
    expect(fields, findsOneWidget);
    expect(find.text(s.editor_tableSize(3, 4)), findsOneWidget);
    expect(find.text(s.editor_tableHeader), findsOneWidget);
    await tester.tap(find.text(s.common_clear));
    await tester.pumpAndSettle();
    expect(fields, findsNWidgets(3));
    expect(find.text('4'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
    await tester.enterText(fields.first, '[');
    await tester.enterText(fields.last, data);
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.composer_toolsInsert));
    await tester.pumpAndSettle();
    expect(await result, composerTable(data, 0, 0, s.editor_tableColumn));
  });

  testWidgets('行列独立校验，先聚焦首个错误，修正后插入空表格', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 600);
    addTearDown(tester.view.reset);
    await pumpApp(tester, const FluxScaffold(body: SizedBox()), desktop: false);
    final ctx = tester.element(find.byType(FluxScaffold));
    final result = composeElement(ctx, ComposerElement.customTable, '');
    await tester.pumpAndSettle();
    final fields = find.byType(FluxTextField);
    final s = S.current;
    final insert = find.text(s.composer_toolsInsert);
    await tester.enterText(fields.first, '0');
    await tester.enterText(fields.at(1), '31');
    await tester.tap(insert);
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxTextField>(fields.first).focusNode!.hasFocus,
      isTrue,
    );
    expect(find.text(s.editor_tableRowRange(100)), findsOneWidget);
    expect(find.text(s.editor_tableColumnRange(30)), findsOneWidget);
    await tester.enterText(fields.first, '1');
    await tester.pumpAndSettle();
    expect(find.text(s.editor_tableRowRange(100)), findsNothing);
    await tester.tap(insert);
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxTextField>(fields.at(1)).focusNode!.hasFocus,
      isTrue,
    );
    await tester.enterText(fields.at(1), '3');
    await tester.tap(insert);
    await tester.pumpAndSettle();
    expect(await result, composerTable('', 1, 3, s.editor_tableColumn));
  });

  testWidgets('选区预填的表格超限时在粘贴框提示，只有表头时补一行', (tester) async {
    await pumpApp(tester, const FluxScaffold(body: SizedBox()));
    final ctx = tester.element(find.byType(FluxScaffold));
    final result = composeElement(ctx, ComposerElement.table, '列\n' * 102);
    await tester.pumpAndSettle();
    final s = S.current;
    final field = find.byType(FluxTextField);
    expect(find.text(s.editor_tableRowRange(100)), findsOneWidget);
    await tester.tap(find.text(s.composer_toolsInsert));
    await tester.pumpAndSettle();
    expect(tester.widget<FluxTextField>(field).focusNode!.hasFocus, isTrue);
    await tester.enterText(field, '标题\t数字');
    await tester.pumpAndSettle();
    expect(find.text(s.editor_tableSize(1, 2)), findsOneWidget);
    expect(find.text(s.editor_tableRowRange(100)), findsNothing);
    await tester.tap(find.text(s.composer_toolsInsert));
    await tester.pumpAndSettle();
    expect(await result, '| 标题 | 数字 |\n| --- | --- |\n|  |  |');
  });

  testWidgets('公式输入、清空和无效表达式不会移动弹窗', (tester) async {
    await pumpApp(tester, const FluxScaffold(body: SizedBox()));
    final ctx = tester.element(find.byType(FluxScaffold));
    for (final element in [ComposerElement.math, ComposerElement.inlineMath]) {
      final result = composeElement(ctx, element, '');
      await tester.pumpAndSettle();
      final field = find.byType(FluxTextField);
      final before = tester.getRect(field);
      for (final formula in [r'\frac{a}{b}', r'\frac{', '', 'x^2']) {
        await tester.enterText(field, formula);
        await tester.pump();
        expect(tester.getRect(field), before);
      }
      await tester.tap(find.text(S.current.common_confirm));
      await tester.pumpAndSettle();
      expect(await result, contains('x^2'));
    }
  });

  testWidgets('图表插入预览与实际代码一致，支持切换 Graphviz 引擎', (tester) async {
    await pumpApp(tester, const FluxScaffold(body: SizedBox()));
    final ctx = tester.element(find.byType(FluxScaffold));
    for (final element in [ComposerElement.mermaid, ComposerElement.graphviz]) {
      final isDot = element == ComposerElement.graphviz;
      final raw = isDot ? 'graph { a -- b }' : 'flowchart LR\n A --> B';
      final result = composeElement(ctx, element, raw);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        tester.widget<DiagramPreview>(find.byType(DiagramPreview)).source,
        raw,
      );
      if (isDot) {
        final input = tester.getRect(find.byType(FluxTextField));
        final preview = tester.getRect(find.byType(DiagramPreview));
        expect(find.byType(FluxDropdownFormField<String>), findsOneWidget);
        await tester.tap(find.byType(FluxDropdown<String>));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.ensureVisible(find.text('circo').last);
        await tester.tap(find.text('circo').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(tester.getRect(find.byType(FluxTextField)), input);
        expect(tester.getRect(find.byType(DiagramPreview)), preview);
        expect(
          tester.widget<DiagramPreview>(find.byType(DiagramPreview)).engine,
          'circo',
        );
      }
      await tester.ensureVisible(find.text(S.current.common_confirm));
      await tester.tap(find.text(S.current.common_confirm));
      await tester.pumpAndSettle();
      expect(
        await result,
        isDot
            ? '[graphviz engine=circo]\n$raw\n[/graphviz]'
            : fencedCode(raw, 'mermaid'),
      );
    }
  });

  testWidgets('源码折叠详情沿用原选区、摘要及默认展开标志', (tester) async {
    final key = GlobalKey<MarkdownToolbarState>();
    final controller = TextEditingController(text: '前原文后');
    addTearDown(controller.dispose);
    await pumpApp(
      tester,
      FluxScaffold(
        body: MarkdownToolbar(
          key: key,
          controller: controller,
          visibleToolIds: const ['details'],
        ),
      ),
    );
    controller.selection = const TextSelection(baseOffset: 1, extentOffset: 3);
    final future = key.currentState!.insertElement(ComposerElement.details);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FluxTextField, '原文'), findsOneWidget);
    await tester.enterText(find.byType(FluxTextField).first, '点开看');
    await tester.tap(find.text(S.current.editor_open));
    await tester.tap(find.text(S.current.common_confirm));
    await tester.pumpAndSettle();
    await future;
    expect(controller.text, '前\n\n[details="点开看" open]\n原文\n[/details]\n\n后');
  });
  testWidgets('双向书写站点只切换正文方向，保留标题方向和原文', (tester) async {
    await tester.runAsync(
      () => PreloadedDataService().hydrateFromHtml(
        '<meta id="data-discourse-setup"><script id="data-preloaded" type="application/json">'
        '{"currentUser":{"id":1,"username":"tester"},"siteSettings":{"support_mixed_text_direction":true},"site":{"categories":[],"top_tags":[]}}</script>',
      ),
    );
    final controller = TextEditingController(text: 'أهلاً');
    addTearDown(controller.dispose);
    final toolbar = GlobalKey<MarkdownToolbarState>();
    await pumpApp(
      tester,
      FluxScaffold(
        body: ComposerSwitchFade(
          child: Column(
            children: [
              const Text('标题'),
              ComposerBodyTransitionContent(
                child: FluxTextField(controller: controller),
              ),
              MarkdownToolbar(
                key: toolbar,
                controller: controller,
                visibleToolIds: const ['direction'],
              ),
            ],
          ),
        ),
      ),
    );
    final action = editorTools.singleWhere((t) => t.id == 'direction');
    expect(composerToolAvailable(toolbar.currentContext!, action.id), isTrue);
    action.action!(toolbar.currentState!);
    await tester.pumpAndSettle();
    expect(
      Directionality.of(tester.element(find.byType(FluxTextField))),
      TextDirection.rtl,
    );
    expect(
      Directionality.of(tester.element(find.text('标题'))),
      TextDirection.ltr,
    );
    expect(controller.text, 'أهلاً');
    action.action!(toolbar.currentState!);
    await tester.pumpAndSettle();
    expect(
      Directionality.of(tester.element(find.byType(FluxTextField))),
      TextDirection.ltr,
    );
  });

  testWidgets('源码斜杠面板回车执行工具且保留行首正文', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.runAsync(
      () => PreloadedDataService().hydrateFromHtml(
        '<meta id="data-discourse-setup"><script id="data-preloaded" type="application/json">'
        '{"currentUser":{"id":1,"username":"tester"},"siteSettings":{"min_post_length":1},"site":{"categories":[],"top_tags":[]}}</script>',
      ),
    );
    final lateResult = Completer<List<HashtagSearchItem>>();
    const tag = HashtagSearchItem(
      ref: 'dev::tag',
      text: '开发',
      slug: 'dev',
      type: 'tag',
    );
    await pumpApp(
      tester,
      FluxScaffold(
        body: MarkdownEditor(
          controller: controller,
          expands: true,
          hashtagDataSource: (term) =>
              term == 'old' ? lateResult.future : Future.value([tag]),
        ),
      ),
    );
    final field = find.byType(FluxTextField).first;
    await tester.enterText(field, '前文\n/check');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(field, '前文\n/checklist');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('composer-block-picker')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.text, '前文\n- [ ] ');
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(controller.text, '前文\n- ');
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(controller.text, '前文\n');
    await tester.enterText(field, '#old');
    await tester.pump(const Duration(milliseconds: 180));
    await tester.enterText(field, '# 标题');
    lateResult.complete([tag]);
    await tester.pumpAndSettle();
    expect(find.text('开发'), findsNothing);
    await tester.enterText(field, '前文 #dev');
    await tester.pump(const Duration(milliseconds: 180));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开发'));
    await tester.pumpAndSettle();
    expect(controller.text, '前文 #dev::tag ');
    EmojiAliasService().debugSetAliases({
      'smile': ['微笑'],
    });
    addTearDown(EmojiAliasService().debugReset);
    await tester.enterText(field, '前文 :微笑');
    await tester.pump(const Duration(milliseconds: 180));
    await tester.pumpAndSettle();
    await tester.tap(find.text(':smile:'));
    await tester.pumpAndSettle();
    expect(controller.text, '前文 :smile: ');
  });
}
