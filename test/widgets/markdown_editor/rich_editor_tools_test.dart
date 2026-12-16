/// 富文本工具行为和固定偏好兼容。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/markdown_editor/ai_content_block.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_editor_tools.dart';

import 'rich_tool_test_host.dart';

EditorState _makeState() => EditorState.fromTexts(const ['第一段']);

void _caret(EditorState s, int offset) {
  final id = s.blocks.first.id;
  s.updateSelection(
    EditorSelection.collapsed(EditorPosition(blockId: id, offset: offset)),
  );
}

RichEditorTool _tool(String id) =>
    richEditorTools.firstWhere((t) => t.id == id);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('注册表 id 唯一', () {
    final ids = richEditorTools.map((t) => t.id).toList();
    expect(ids.toSet().length, ids.length);
  });

  test('默认外显工具都在注册表里', () {
    final ids = richEditorTools.map((t) => t.id).toSet();
    for (final id in kDefaultRichVisibleTools) {
      expect(ids, contains(id), reason: '$id 不在注册表中');
    }
  });

  test('resolveVisibleRichTools 保留用户固定顺序', () {
    final got = resolveVisibleRichTools(['link', 'bold', 'italic']);
    expect(got.map((t) => t.id).toList(), ['link', 'bold', 'italic']);
  });

  test('resolveVisibleRichTools 忽略未知 id', () {
    final got = resolveVisibleRichTools(['bold', 'nope']);
    expect(got.map((t) => t.id).toList(), ['bold']);
  });

  test('旧 AI 类型固定记录合并到单个入口并保留顺序', () {
    for (final block in AiContentBlock.values) {
      expect(
        normalizeRichToolbarTools([
          'bold',
          'insert:ai ${block.name}',
          'italic',
          for (final other in AiContentBlock.values) 'insert:ai ${other.name}',
          kRichAiContentToolId,
          'insert:table',
        ]),
        ['bold', kRichAiContentToolId, 'italic', 'insert:table'],
      );
    }
  });

  test('旧 heading1..3 固定记录归并到单个 heading 入口并去重', () {
    expect(
      normalizeRichToolbarTools([
        'bold',
        'heading2',
        'italic',
        'heading1',
        'heading3',
        'heading',
      ]),
      ['bold', 'heading', 'italic'],
    );
  });

  group('工具动作真的改文档', () {
    test('粗体：对选区施加后，光标落回区内激活态为真', () {
      final s = _makeState();
      final id = s.blocks.first.id;
      // 选中「第一段」三个字
      s.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: id, offset: 0),
          extent: EditorPosition(blockId: id, offset: 3),
        ),
      );
      _tool('bold').run(richToolTestHost(s));

      expect(_tool('bold').isActive!(RichToolSnapshot.fromEditor(s)), isTrue);
      // 折叠进已加粗的区间后仍保持激活。
      _caret(s, 2);
      expect(_tool('bold').isActive!(RichToolSnapshot.fromEditor(s)), isTrue);
      expect(
        _tool('italic').isActive!(RichToolSnapshot.fromEditor(s)),
        isFalse,
      );
    });

    test('无序列表：切换后块变列表项', () {
      final s = _makeState();
      _caret(s, 0);
      _tool('bulletList').run(richToolTestHost(s));
      final snap = RichToolSnapshot.fromEditor(s);
      expect(snap.isListItem, isTrue);
      expect(snap.ordered, isFalse);
      expect(_tool('bulletList').isActive!(snap), isTrue);
      expect(_tool('numberedList').isActive!(snap), isFalse);
    });

    test('混合格式不高亮，反向选区与 pending 样式仍正确', () {
      final s = _makeState();
      addTearDown(s.dispose);
      final id = s.blocks.first.id;
      void select(int start, int end) => s.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: id, offset: start),
          extent: EditorPosition(blockId: id, offset: end),
        ),
      );
      select(0, 2);
      _tool('bold').run(richToolTestHost(s));
      select(0, 3);
      expect(_tool('bold').isActive!(RichToolSnapshot.fromEditor(s)), isFalse);
      select(2, 0);
      expect(_tool('bold').isActive!(RichToolSnapshot.fromEditor(s)), isTrue);
      _caret(s, 1);
      _tool('italic').run(richToolTestHost(s));
      expect(
        RichToolSnapshot.fromEditor(s).marks,
        containsAll([MarkKind.strong, MarkKind.em]),
      );
    });

    test('引用：切换后 inQuote 为真', () {
      final s = _makeState();
      _caret(s, 0);
      _tool('quote').run(richToolTestHost(s));
      expect(_tool('quote').isActive!(RichToolSnapshot.fromEditor(s)), isTrue);
    });

    testWidgets('标题菜单：包含正文与 H1-H6 并转发级别给宿主回调', (tester) async {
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
      final s = _makeState();
      addTearDown(s.dispose);
      _caret(s, 0);
      final levels = <int?>[];
      final headingTool = _tool('heading');
      expect(headingTool.hasMenu, isTrue);
      final options = headingTool.options(richMode: true);
      expect(options.length, 7);
      // 触发正文(null)与 H1..H6
      for (final opt in options) {
        opt.run(richToolTestHost(s, onHeading: levels.add));
      }
      expect(levels, [null, 1, 2, 3, 4, 5, 6]);
    });

    test('跨块选区粗体：支持整段施加并正确反映激活态', () {
      final s = EditorState.fromTexts(const ['第一段', '第二段']);
      addTearDown(s.dispose);
      s.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: s.blocks[0].id, offset: 0),
          extent: EditorPosition(blockId: s.blocks[1].id, offset: 3),
        ),
      );
      _tool('bold').run(richToolTestHost(s));
      expect(_tool('bold').isActive!(RichToolSnapshot.fromEditor(s)), isTrue);
      _tool('bold').run(richToolTestHost(s));
      expect(_tool('bold').isActive!(RichToolSnapshot.fromEditor(s)), isFalse);
    });

    test('列表缩进工具：非列表态禁用，列表内可增减缩进', () {
      final s = EditorState.fromTexts(const ['一项', '二项']);
      addTearDown(s.dispose);
      _caret(s, 0);
      expect(
        _tool('indentList').isEnabled!(RichToolSnapshot.fromEditor(s)),
        isFalse,
      );
      expect(
        _tool('outdentList').isEnabled!(RichToolSnapshot.fromEditor(s)),
        isFalse,
      );
      _tool('bulletList').run(richToolTestHost(s));
      s.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: s.blocks[1].id, offset: 0),
        ),
      );
      _tool('bulletList').run(richToolTestHost(s));
      expect(
        _tool('indentList').isEnabled!(RichToolSnapshot.fromEditor(s)),
        isTrue,
      );
      _tool('indentList').run(richToolTestHost(s));
      expect((s.blocks[1] as TextBlock).depth, 1);
      _tool('outdentList').run(richToolTestHost(s));
      expect((s.blocks[1] as TextBlock).depth, 0);
    });

    test('链接/图片/剧透：转发给宿主回调（需要弹窗或上传）', () {
      final s = _makeState();
      _caret(s, 0);
      var link = 0, image = 0, spoiler = 0;
      _tool('link').run(richToolTestHost(s, onLink: () => link++));
      _tool('image').run(richToolTestHost(s, onImage: () => image++));
      _tool('spoilerInline')
          .run(richToolTestHost(s, onSpoiler: () => spoiler++));
      expect([link, image, spoiler], [1, 1, 1]);
    });
  });
}
