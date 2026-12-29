import 'package:app_icons/app_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_target.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tool_action.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tool_actions.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tool_registry.dart';
import 'package:fluxdo/widgets/markdown_editor/editor_tools.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_block_commands.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_editor_tools.dart';
import 'package:fluxdo/widgets/markdown_editor/source_autocomplete.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:flutter/widgets.dart';

import 'composer_interaction_test.dart' show pumpApp;
import 'rich_tool_test_host.dart';

void main() {
  testWidgets('同一模式下可同时固定的工具使用不同图标', (tester) async {
    await tester.runAsync(
      () => PreloadedDataService().hydrateFromHtml(
        '<meta id="data-discourse-setup"><script id="data-preloaded" type="application/json">'
        '{"currentUser":{"id":1,"username":"tester"},"siteSettings":{'
        '"enable_markdown_footnotes":true,"discourse_math_enabled":true,'
        '"discourse_local_dates_enabled":true,"calendar_enabled":true,'
        '"discourse_mermaid_enabled":true,"discourse_graphviz_enabled":true'
        '},"site":{"categories":[]}}</script>',
      ),
    );
    final key = GlobalKey();
    await pumpApp(
      tester,
      ComposerTargetScope(
        target: const ComposerTarget(canHostEvent: true),
        direction: TextDirection.ltr,
        child: SizedBox(key: key),
      ),
    );
    for (final (rich, tools) in [
      (false, editorTools.map((t) => t.definition)),
      (true, richEditorTools),
    ]) {
      final used = <Object, String>{};
      for (final tool in tools) {
        if (tool.legacy || !tool.visible(key.currentContext!, richMode: rich)) {
          continue;
        }
        // 富文本标题级别直接显示字标，子菜单也不会与父按钮同时固定。
        if (rich && tool.glyph != null) continue;
        final icon = switch (tool.icon) {
          AppFontIcon(:final data) => data,
          AppCustomIcon(:final painterBuilder) => painterBuilder,
        };
        expect(
          used[icon],
          isNull,
          reason: '${rich ? '富文本' : '源码'}工具栏的 ${tool.id} 与 ${used[icon]} 共用图标',
        );
        used[icon] = tool.id;
      }
    }
  });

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
        FluxScaffold(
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
            switchMode: () {},
            pangu: () {},
            rich: rich ? host : null,
            source: rich ? null : key.currentState,
          );

      final source = ComposerToolAction.leaves(commands(rich: false));
      final rich = ComposerToolAction.leaves(commands(rich: true));
      for (final (items, modeIcon) in [
        (source, AppIcons.richText),
        (rich, AppIcons.markdownMode),
      ]) {
        for (final (id, icon) in [
          ('switch-mode', modeIcon),
          ('pangu', AppIcons.mixOptimize),
          ('spoilerInline', AppIcons.inlineSpoiler),
          ('blockSpoiler', AppIcons.blockSpoiler),
        ]) {
          final action = items.singleWhere((a) => a.id == id);
          expect((action.icon as AppIcon).icon, same(icon), reason: id);
        }
      }
      final slash = sourceSlashCommands(context).toList();
      final blocks = buildRichBlockCommands(context, host);
      expect(slash.map((e) => e.$1.id).toSet(), hasLength(slash.length));
      expect(blocks.map((b) => b.id).toSet(), hasLength(blocks.length));
      for (final (choice, tool) in slash) {
        expect(choice.icon, same(tool.icon), reason: tool.id);
      }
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
              expect(command.icon, same(tool.icon));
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
