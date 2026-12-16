import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/insertion_bookmark.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_paste_pipeline.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show ChecklistRun, ListNode, ParagraphParser, CodeBlockNode;
import 'package:fluxdo_render/semantic_editor.dart';

import '../../helpers/discourse_cook_node.dart';

const settings = {
  'discourse_math_enabled': true,
  'discourse_math_enable_latex_delimiters': true,
  'discourse_graphviz_enabled': true,
  'details_enabled': true,
  'spoiler_enabled': true,
  'discourse_local_dates_enabled': true,
  'policy_enabled': true,
  'calendar_enabled': true,
  'discourse_post_event_enabled': true,
};
final codec = SemanticComposerCodec(
  cook: (raw) => cookWithNode(raw, footnotes: true, siteSettings: settings),
  tokenize: (raw) =>
      parseWithNode(raw, footnotes: true, siteSettings: settings),
);

EditorSelection sel(String id, int start, int end) => EditorSelection(
  base: EditorPosition(blockId: id, offset: start),
  extent: EditorPosition(blockId: id, offset: end),
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('站点扩展按官方解析范围保留源码并通过双向校验', () async {
    for (final block in [
      '[event start="2026-12-15 11:00" timezone="Asia/Shanghai" status="public"]\n[/event]',
      '[policy groups="team,staff" version="2" renew="7" accept="签署"]\n**条款**\n[/policy]',
      '[calendar]\n[/calendar]',
      '[timezones group="staff"]\n[/timezones]',
      '[graphviz]\ndigraph G { A -> B }\n[/graphviz]',
    ]) {
      final input = '开头\n\n$block\n\n结尾';
      final result = await codec.import(input);
      expect(result.failure, isNull, reason: input);
      final s = SemanticEditorSession(result.document!);
      addTearDown(s.dispose);
      expect(
        s.editor.blocks.whereType<IslandBlock>(),
        hasLength(1),
        reason: input,
      );
      expect(codec.export(s.exportTree()), input);
    }
  });
  test('摘录直接编辑正文，保留段落、链接和强调', () async {
    const raw = '[excerpt]\n**精华**\n\n[链接](https://example.com)\n[/excerpt]';
    final result = await codec.import(raw, guarded: true);
    expect(result.failure, isNull);
    final s = SemanticEditorSession(result.document!);
    addTearDown(s.dispose);
    expect(s.editor.blocks, hasLength(2));
    final first = s.editor.blocks.first as TextBlock;
    expect(first.containers.single, isA<ExcerptFrame>());
    expect(codec.export(s.exportTree()), raw);
    s.editor.updateSelection(sel(first.id, 0, 2));
    s.editor.toggleMark(MarkKind.strong);
    expect(codec.export(s.exportTree()), raw.replaceAll('**', ''));
    s.editor.undo();
    expect(codec.export(s.exportTree()), raw);
  });

  test('Graphviz 使用实际引擎预览，保留全部标签参数，普通 dot 围栏保持代码', () async {
    const source = 'digraph G { A -> B }';
    const raw = '[graphviz engine=circo svg=true]\n$source\n[/graphviz]';
    final parsed = await codec.import(raw, guarded: true);
    expect(parsed.failure, isNull);
    final s = SemanticEditorSession(parsed.document!);
    addTearDown(s.dispose);
    final node =
        s.editor.blocks.whereType<IslandBlock>().single.node as CodeBlockNode;
    expect(node.rawHtml, isFalse);
    expect(node.graphvizEngine, 'circo');
    expect(node.code, source);
    expect(codec.export(s.exportTree()), raw);
    final preview =
        ParagraphParser()
                .parse(await cookWithNode(raw, siteSettings: settings))
                .single
            as CodeBlockNode;
    expect(preview, node);
    expect(
      (ParagraphParser()
                  .parse('<pre><code class="lang-dot">abc</code></pre>')
                  .single
              as CodeBlockNode)
          .graphvizEngine,
      isNull,
    );
  });

  test('工具生成的内容可以切换模式、插入正文并撤销', () async {
    for (final raw in [
      '[details="说明" open]\n正文\n[/details]',
      '[quote]\n引用\n[/quote]',
      '[spoiler]\n剧透\n[/spoiler]',
      '前文 [wrap=box color=red]说明[/wrap] 后文',
      '[wrap=box color=red]\n正文\n[/wrap]',
      '<div data-theme-toc="true">\n\n目录\n\n</div>',
      '前文 \$x^2\$ 后文',
      '\$\$\nx^2\n\$\$',
      '```mermaid\nflowchart LR\n  A --> B\n```',
      '[grid mode=carousel]\n![甲](upload://foo.jpg)\n![乙](upload://bar.jpg)\n[/grid]',
      '[date=2026-12-15 time=12:00:00 timezone="Asia/Shanghai" recurring="1.weeks"]',
      '[poll type=ranked_choice dynamic=true groups=a,b]\n* 甲\n* 乙\n[/poll]',
      '| A | B |\n| --- | --- |\n| 1 | 甲\\|乙 |',
    ]) {
      final result = await codec.import(raw);
      expect(result.failure, isNull, reason: raw);
      final s = SemanticEditorSession((await codec.import('前后')).document!);
      addTearDown(s.dispose);
      s.insertFragmentAtSelection(
        result.document!,
        selection: sel(s.editor.blocks.first.id, 1, 1),
      );
      final output = codec.export(s.exportTree());
      expect(output, startsWith('前'), reason: raw);
      expect(output, endsWith('后'), reason: raw);
      expect(output, isNot('前后'), reason: raw);
      expect((await codec.import(output)).failure, isNull, reason: output);
      s.editor.undo();
      expect(codec.export(s.exportTree()), '前后', reason: raw);
    }
  });
  test('首次聚焦前通过弹窗插入元素，使用文末光标并支持撤销', () async {
    final session = SemanticEditorSession((await codec.import('原文')).document!);
    addTearDown(session.dispose);
    final editor = session.editor;
    editor.updateSelection(null);
    final bookmark = InsertionBookmark(editor);
    final pipeline = ComposerPastePipeline(
      semanticCodec: () => codec,
      session: () => session,
      editor: () => editor,
      isDocumentReplaced: () => false,
      sessionEpoch: () => 1,
      isSessionLive: (_, _) => true,
      onPastedImage: (_, _) async {},
    );
    final result = await pipeline.insertMarkdownSnippet(
      '^[新注解]',
      insertionBookmark: bookmark,
    );
    expect(result.inserted, isTrue);
    expect(codec.export(session.exportTree()), '原文^[新注解]');
    editor.undo();
    expect(codec.export(session.exportTree()), '原文');
  });
  test('编辑脚注和勾选任务可一次撤回', () async {
    final s = SemanticEditorSession(
      (await codec.import('- [ ] 内容^[注释]')).document!,
    );
    addTearDown(s.dispose);
    final before = codec.export(s.exportTree());
    final note = s.tree.content.last.content.single;
    expect(
      s.editFootnote(
        note,
        (await codec.import('**新版**')).document!.content.single,
      ),
      isTrue,
    );
    expect(codec.export(s.exportTree()), contains('**新版**'));
    s.editor.undo();
    expect(codec.export(s.exportTree()), before);
    s.editor.updateSelection(sel(s.editor.blocks.first.id, 4, 4));
    s.editor.toggleTaskCompletion();
    expect(codec.export(s.exportTree()), contains('[x] 内容'));
    s.editor.undo();
    expect(codec.export(s.exportTree()), before);
  });
  test('选区支持 HTML 样式、撤销和取消格式', () async {
    final doc = (await codec.import('前原文后')).document!;
    for (final kind in [
      MarkKind.underline,
      MarkKind.kbd,
      MarkKind.markStyle,
      MarkKind.superscript,
      MarkKind.subscript,
      MarkKind.smallStyle,
      MarkKind.bigStyle,
    ]) {
      final s = SemanticEditorSession(doc);
      addTearDown(s.dispose);
      final editor = s.editor;
      editor.updateSelection(sel(editor.blocks.first.id, 1, 3));
      editor.toggleMark(kind);
      final styled = codec.export(s.exportTree());
      expect(styled, isNot('前原文后'), reason: kind.name);
      expect((await codec.import(styled)).failure, isNull, reason: styled);
      editor.toggleMark(kind);
      expect(codec.export(s.exportTree()), '前原文后');
      editor.undo();
      expect(codec.export(s.exportTree()), styled);
    }
  });
  test('追加脚注保留旧引用，合并定义，支持撤销', () async {
    final s = SemanticEditorSession(
      (await codec.import('周一^[注释甲]周二')).document!,
    );
    addTearDown(s.dispose);
    final input = (await codec.import('^[注释乙]')).document!;
    final b = s.editor.blocks.first;
    final original = codec.export(s.exportTree());
    s.insertFragmentAtSelection(
      input,
      selection: sel(b.id, b.selectionLength, b.selectionLength),
    );
    final back = codec.export(s.exportTree());
    expect(back, '周一^[注释甲]周二^[注释乙]');
    expect((await codec.import(back)).failure, isNull);
    s.editor.undo();
    expect(codec.export(s.exportTree()), original);
  });
  test('清单在源码、富文本和正文之间保留勾选状态，代码和链接不转成任务', () async {
    const raw = '- [ ] 甲\n- [x] 乙\n- [X] 丙\n- `[ ]` [x](https://example.org)';
    final session = SemanticEditorSession((await codec.import(raw)).document!);
    addTearDown(session.dispose);
    final editor = session.editor;
    final tasks = editor.blocks.whereType<TextBlock>().toList();
    expect(tasks.last.content.atoms.values.whereType<ChecklistRun>(), isEmpty);
    final markers = tasks.take(3).map((b) => b.content.atoms[0]);
    expect(markers, [
      const ChecklistRun(checked: false),
      const ChecklistRun(checked: true),
      const ChecklistRun(checked: true, permanent: true),
    ]);
    editor.updateSelection(
      EditorSelection(
        base: EditorPosition(blockId: tasks.first.id, offset: 0),
        extent: EditorPosition(
          blockId: tasks.last.id,
          offset: tasks.last.selectionLength,
        ),
      ),
    );
    editor.toggleTaskCompletion();
    final saved = codec.export(session.exportTree());
    expect(saved, contains('[x] 甲'));
    expect(saved, contains('[X] 丙'));
    final list =
        ParagraphParser().parse(await cookWithNode(saved)).single as ListNode;
    final cooked = list.items
        .expand((item) => item.inlines)
        .whereType<ChecklistRun>();
    expect(cooked.map((task) => task.markdown), ['[x]', '[x]', '[X]']);
    editor.undo();
    expect(codec.export(session.exportTree()), contains('[ ] 甲'));
  });
  test('行内、转义、有序和嵌套清单经 Discourse 解析与回写后保持一致', () async {
    // 对照 checklist 插件 rich-editor-extension-test.js 的九组往返场景。
    for (final (raw, markers) in [
      ('[ ] 待办', ['[ ]']),
      ('[x] 完成', ['[x]']),
      ('[] 甲 [x] 乙', ['[ ]', '[x]']),
      ('* [ ] 甲\n* [x] 乙', ['[ ]', '[x]']),
      ('[ ] *甲* 与 [x] **乙**', ['[ ]', '[x]']),
      (r'\[x] 转义', <String>[]),
      (r'\[x] 转义 [x] 完成', ['[x]']),
      ('1. [ ] 甲\n2. [x] 乙', ['[ ]', '[x]']),
      ('* [ ] 甲\n  * [x] 乙', ['[ ]', '[x]']),
    ]) {
      final result = await codec.import(raw);
      expect(result.failure, isNull, reason: raw);
      final session = SemanticEditorSession(result.document!);
      addTearDown(session.dispose);
      final checks = session.editor.blocks
          .whereType<TextBlock>()
          .expand((b) => b.content.atoms.values)
          .whereType<ChecklistRun>();
      expect(checks.map((a) => a.markdown), markers, reason: raw);
      final output = codec.export(session.exportTree());
      expect(await cookWithNode(output), await cookWithNode(raw), reason: raw);
    }
  });
  test('导入空任务不改写原文，首次在框后输入正文才补空格，撤销恢复原文', () async {
    for (final mode in EditorMode.values) {
      for (final ime in [false, true]) {
        final session = SemanticEditorSession(
          (await codec.import('- []')).document!,
        );
        addTearDown(session.dispose);
        final editor = session.editor..mode = mode;
        final id = editor.blocks.single.id;
        final original = codec.export(session.exportTree());
        editor.updateSelection(sel(id, 1, 1));
        expect(codec.export(session.exportTree()), original);
        if (ime) {
          editor.imeReplace(id, 1, 1, '甲', caretOffset: 2);
        } else {
          editor.insertText('甲');
        }
        expect(codec.export(session.exportTree()), '- [ ] 甲');
        expect(editor.selection!.extent.offset, 3);
        editor.undo();
        expect(codec.export(session.exportTree()), original);
      }
    }
  });
  test('普通列表、清单和引用中的列表全选删除后导出为空，再输入没有列表符', () async {
    for (final raw in [
      '- 甲',
      '1. 甲\n2. 乙',
      '- []',
      '- [ ] 甲\n- [x] 乙',
      '> - [ ] 甲\n>   - [x] 乙',
      '- [ ] **甲**\n  - [x] 乙\n\n后文',
    ]) {
      final session = SemanticEditorSession(
        (await codec.import(raw)).document!,
      );
      addTearDown(session.dispose);
      final original = codec.export(session.exportTree());
      final editor = session.editor;
      editor.selectAll();
      editor.deleteForward();
      expect(codec.export(session.exportTree()), isEmpty, reason: raw);
      expect(
        (editor.blocks.single as TextBlock).isParagraph,
        isTrue,
        reason: raw,
      );
      editor.undo();
      expect(codec.export(session.exportTree()), original);
      editor.redo();
      editor.insertText('新内容');
      expect(codec.export(session.exportTree()), '新内容', reason: raw);
    }
  });
  test('后项开头退格只合并同级任务，保留格式且可以一次撤销', () async {
    for (final nested in [false, true]) {
      final raw = '- [x] 甲\n${nested ? '  ' : ''}- [ ] **乙**';
      final session = SemanticEditorSession(
        (await codec.import(raw)).document!,
      );
      addTearDown(session.dispose);
      final original = codec.export(session.exportTree());
      final editor = session.editor;
      editor.updateSelection(sel(editor.blocks.last.id, 2, 2));
      editor.backspace();
      expect(editor.blocks, hasLength(nested ? 2 : 1));
      final output = codec.export(session.exportTree());
      if (nested) {
        final child = editor.blocks.last as TextBlock;
        expect(child.depth, 1);
        expect(child.isListItem, isTrue);
        expect(output, contains('- **乙**'));
      } else {
        expect(output, contains('[x] 甲**乙**'));
      }
      expect((await codec.import(output)).failure, isNull, reason: output);
      editor.undo();
      expect(codec.export(session.exportTree()), original);
    }
  });
  test('首项先退为普通列表，再退为段落，保留格式和子项', () async {
    for (final raw in ['- []', '- [ ] **甲**\n  - [x] 乙\n- [ ] 丙']) {
      final session = SemanticEditorSession(
        (await codec.import(raw)).document!,
      );
      addTearDown(session.dispose);
      final editor = session.editor;
      final original = codec.export(session.exportTree());
      final first = editor.blocks.first;
      final end = raw == '- []' ? first.selectionLength : 2;
      editor.updateSelection(sel(first.id, end, end));
      editor.backspace();
      expect((editor.blocks.first as TextBlock).isListItem, isTrue);
      final plain = codec.export(session.exportTree());
      expect(plain, startsWith('-'));
      expect(plain, isNot(contains('[ ] **甲**')));
      if (raw != '- []') {
        expect((editor.blocks[1] as TextBlock).depth, 1);
        expect(plain, contains('**甲**'));
      }
      editor.backspace();
      expect((editor.blocks.first as TextBlock).isParagraph, isTrue);
      final result = codec.export(session.exportTree());
      if (raw == '- []') {
        expect(result, isEmpty);
      } else {
        expect(result, startsWith('**甲**'));
        expect(result, contains('[x] 乙'));
        expect(result, contains('[ ] 丙'));
        expect((editor.blocks[1] as TextBlock).depth, 0);
      }
      editor.undo();
      expect(codec.export(session.exportTree()), plain);
      editor.undo();
      expect(codec.export(session.exportTree()), original);
    }
  });
  test('清单分段、续项和空行退出', () async {
    final s = SemanticEditorSession(
      (await codec.import('- [x] 第一项')).document!,
    );
    addTearDown(s.dispose);
    final b = s.editor.blocks.first;
    s.editor.updateSelection(sel(b.id, b.selectionLength, b.selectionLength));
    s.editor.insertNewline();
    s.editor.insertText('第二项');
    expect(codec.export(s.exportTree()), contains('[ ] 第二项'));
    s.editor.splitBlock();
    s.editor.splitBlock();
    s.editor.insertText('普通段落');
    expect(codec.export(s.exportTree()), endsWith('\n\n普通段落'));
  });
  test('清单切换保留选区内链接及格式', () async {
    final s = SemanticEditorSession((await codec.import('**第一项**')).document!);
    addTearDown(s.dispose);
    final b = s.editor.blocks.first;
    s.editor.updateSelection(sel(b.id, 0, b.selectionLength));
    s.editor.toggleChecklist();
    expect(codec.export(s.exportTree()), contains('[ ] **第一项**'));
    s.editor.toggleChecklist();
    expect(codec.export(s.exportTree()), isNot(contains('[ ]')));
    expect(codec.export(s.exportTree()), contains('**第一项**'));
  });
}
