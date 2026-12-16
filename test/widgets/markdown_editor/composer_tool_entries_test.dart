import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tool_action.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tool_actions.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tool_registry.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_block_commands.dart';
import 'package:fluxdo/widgets/markdown_editor/source_autocomplete.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:material_ui/material_ui.dart';

import 'composer_interaction_test.dart' show pumpApp;
import 'rich_tool_test_host.dart';

void main() {
  for (final enabled in [true, false]) {
    testWidgets('面板、右键、快捷搜索和斜杠遵守同一份站点设置，清单与详情启用=$enabled', (tester) async {
      await tester.runAsync(
        () => PreloadedDataService().hydrateFromHtml(
          '<meta id="data-discourse-setup"><script id="data-preloaded" type="application/json">'
          '{"currentUser":{"id":1,"username":"tester"},"siteSettings":{"checklist_enabled":$enabled,"details_enabled":$enabled},"site":{"categories":[]}}</script>',
        ),
      );

      final key = GlobalKey<MarkdownToolbarState>();
      final text = TextEditingController(text: '正文');
      final state = EditorState.fromTexts(['正文']);
      addTearDown(text.dispose);
      addTearDown(state.dispose);
      await pumpApp(
        tester,
        Scaffold(
          body: MarkdownToolbar(
            key: key,
            controller: text,
            visibleToolIds: const [],
          ),
        ),
      );
      final context = key.currentContext!;
      final host = richToolTestHost(state);

      List<ComposerToolAction> commands({required bool rich}) =>
          buildComposerActions(
            context: context,
            desktop: true,
            run: (action) => action(),
            pinned: () => const [],
            togglePin: (_) {},
            canUndo: false,
            canRedo: false,
            undo: () {},
            redo: () {},
            switchMode: null,
            rich: rich ? host : null,
            source: rich ? null : key.currentState,
          );

      final source = ComposerToolAction.leaves(commands(rich: false));
      final rich = ComposerToolAction.leaves(commands(rich: true));
      final slash = sourceSlashCommands(context).toList();
      final blocks = buildRichBlockCommands(context, host);
      expect(slash.map((e) => e.$1.id).toSet(), hasLength(slash.length));
      expect(blocks.map((b) => b.id).toSet(), hasLength(blocks.length));
      for (final items in [source, rich]) {
        final ids = items.map((a) => a.id).toSet();
        expect(ids, hasLength(items.length));
        for (final id in ['checklist', 'details', 'ai-details']) {
          expect(ids.contains(id), enabled, reason: id);
        }
        expect(ids, isNot(contains('insertBlock')));
        for (final action in items) {
          final tool = composerToolsById[action.id];
          if (tool == null) continue;
          for (final alias in tool.keywords) {
            expect(
              action.searchIndex,
              contains(alias.toLowerCase()),
              reason: tool.id,
            );
          }
        }
      }

      // 从定义枚举应有命令，防止某一入口单独漏掉子项或混入其他模式的动作。
      for (final parent in composerTools.where((t) => !t.legacy)) {
        for (final tool in [parent, ...parent.children]) {
          final visible = parent.visible(context) && tool.visible(context);
          final inSource = visible && tool.source != null;
          final inRich =
              visible && (tool.rich != null || tool.transform != null);
          expect(source.any((a) => a.id == tool.id), inSource, reason: tool.id);
          expect(rich.any((a) => a.id == tool.id), inRich, reason: tool.id);
          expect(
            slash.any((e) => e.$2 == tool && e.$1.matches(tool.id)),
            inSource,
            reason: tool.id,
          );
          final spec = tool.slash;
          if (spec != null) {
            final command = blocks
                .where((b) => b.id == (spec.id ?? tool.id))
                .firstOrNull;
            expect(command != null, inRich, reason: tool.id);
            if (inRich) {
              expect(command!.keywords, contains(tool.id));
              expect(command.syncAction, same(tool.transform));
            }
          }
        }
      }
      text.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
      source.singleWhere((a) => a.id == 'bold').run();
      expect(text.text, '**正文**');
      final id = state.blocks.first.id;
      state.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: id, offset: 0),
          extent: EditorPosition(blockId: id, offset: 2),
        ),
      );
      rich.singleWhere((a) => a.id == 'bold').run();
      expect(docToMarkdown(state.blocks), '**正文**');
      expect(
        commands(rich: true).singleWhere((a) => a.id == 'bold').active,
        isTrue,
      );
    });
  }
}
