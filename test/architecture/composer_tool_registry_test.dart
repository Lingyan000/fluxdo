import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/constants/composer_tool_defaults.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_elements.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_shortcuts.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tool_registry.dart';
import 'package:fluxdo/widgets/markdown_editor/editor_tools.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_editor_tools.dart';
import 'package:fluxdo/widgets/markdown_editor/source_list_edit.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show PluginBlockKind;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('站点扩展块共用插入菜单的标签、图标和编辑入口', () {
    for (final kind in PluginBlockKind.values) {
      if (kind == PluginBlockKind.timezones) {
        expect(kind.element, isNull);
        expect(composerToolsById, isNot(contains(kind.name)));
        continue;
      }
      final tool = composerToolsById[kind.name]!;
      expect(tool.element, same(kind.element));
      expect(tool.supportsSource && tool.supportsRich, isTrue);
    }
  });

  test('编辑器的表单下拉选择使用 common_ui', () {
    final native = RegExp(
      r'\bDropdown(?:Button(?:FormField)?|Menu)\s*(?:<|\()',
    );
    final paths = Directory('lib/widgets/markdown_editor')
        .listSync(recursive: true)
        .whereType<File>()
        .where(
          (file) =>
              file.path.endsWith('.dart') &&
              native.hasMatch(file.readAsStringSync()),
        )
        .map((file) => file.path);
    expect(paths, isEmpty, reason: '请使用 FluxDropdown 或 FluxDropdownFormField');
  });

  test('工具和子命令全局唯一，有可执行动作，菜单子项在所属模式可达', () {
    expect(composerToolsById, hasLength(allComposerTools.length));
    for (final tool in allComposerTools) {
      expect(tool.id.trim(), isNotEmpty);
      expect(composerToolsById[tool.id], same(tool));
      expect(tool.supportsSource || tool.supportsRich, isTrue, reason: tool.id);
      if (tool.slash != null || tool.selectionOrder != null) {
        expect(tool.rich ?? tool.transform, isNotNull, reason: tool.id);
      }
      for (final child in tool.children) {
        expect(child.children, isEmpty, reason: child.id);
        if (child.supportsSource) {
          expect(tool.source, isNull, reason: child.id);
        }
        if (child.supportsRich) {
          expect(tool.hasMenu, isTrue, reason: child.id);
        }
      }
      final values = tool.options(richMode: false).map((c) => c.value);
      expect(values.toSet(), hasLength(values.length), reason: tool.id);
    }
    final selection = allComposerTools.where((t) => t.selectionOrder != null);
    expect(selectionFormatTools, unorderedEquals(selection));
    expect(
      selection.map((t) => t.selectionOrder).toSet(),
      hasLength(selection.length),
    );
  });

  test('所有元素、文字样式与行操作都自动接入两个模式，元素都有斜杠入口', () {
    for (final item in <Enum>[
      ...ComposerElement.values,
      ...ComposerStyle.values,
      ...SourceLineAction.values,
    ]) {
      final tool = composerToolsById[item.name]!;
      expect(sourceToolForPin(item.name)?.definition, same(tool));
      expect(richToolForPin(item.name), same(tool));
      if (item is ComposerElement) {
        expect(tool.element, item);
        expect(tool.slash, isNotNull, reason: item.name);
      }
    }
  });

  test('默认、旧版和当前固定键都指回原工具，不与其他工具重名', () {
    for (final tool in editorTools) {
      expect(sourceToolForPin(tool.id), same(tool));
      expect(sourceToolForPin(tool.definition.sourceKey), same(tool));
    }
    for (final tool in richEditorTools) {
      expect(richToolForPin(tool.id), same(tool));
      expect(resolveVisibleRichTools([tool.richKey]), [tool]);
    }
    expect(
      resolveVisibleTools(kDefaultSourceVisibleTools).map((t) => t.id),
      kDefaultSourceVisibleTools,
    );
    expect(
      resolveVisibleRichTools(kDefaultRichVisibleTools).map((t) => t.id),
      kDefaultRichVisibleTools,
    );
    expect(
      resolveVisibleTools(['spoiler', 'bold', 'spoilerInline'])
          .map((t) => t.id),
      ['spoilerInline', 'bold'],
    );
    expect(
      normalizeRichToolbarTools([
        'insert:table',
        'bold',
        'table',
        'insert:poll vote',
        'heading2',
        'heading',
        'unknown',
      ]),
      ['insert:table', 'bold', 'insert:poll vote', 'heading', 'unknown'],
    );
  });

  test('快捷键进入帮助和提示，且不与其他工具、内核编辑命令或宿主快捷键冲突', () {
    final keys = <(LogicalKeyboardKey, bool, bool), String>{};
    void claim(LogicalKeyboardKey key, bool shift, bool alt, String id) {
      final chord = (key, shift, alt);
      expect(keys[chord], isNull, reason: '$id 与 ${keys[chord]} 冲突');
      keys[chord] = id;
    }

    for (final key in EditorShortcut.values) {
      claim(key.key, key.shift, key.alt, key.name);
      final tool = composerToolsById[key.name];
      if (tool != null) {
        expect(tool.shortcut, key, reason: '${key.name} 没有关联内核快捷键');
      }
      expect(
        EditorShortcut.match(
          key.key,
          primary: !key.controlOnly,
          ctrl: key.controlOnly,
          meta: !key.controlOnly,
          shift: key.shift,
          alt: key.alt,
          isMac: true,
        ),
        key,
      );
    }
    // 在不同键盘上，由输入层识别的备用组合也不能分配给其他工具。
    for (final (key, shift, command) in [
      (LogicalKeyboardKey.keyY, false, EditorShortcut.redo),
      (LogicalKeyboardKey.underscore, true, EditorShortcut.hr),
    ]) {
      claim(key, shift, false, command.name);
      expect(
        EditorShortcut.match(
          key,
          primary: true,
          ctrl: true,
          meta: false,
          shift: shift,
          alt: false,
          isMac: false,
        ),
        command,
      );
    }
    for (final key in [
      composerDirectionActivator(),
      composerQuickPanelActivator(),
      ...composerSubmitActivators(),
    ]) {
      claim(key.trigger, key.shift, key.alt, key.toString());
    }
    final specs = buildComposerShortcutSpecs();
    final claimed = <EditorShortcut>{};
    for (final tool in allComposerTools) {
      final key = tool.shortcut;
      if (key == null) continue;
      if (key is EditorShortcut) {
        expect(claimed.add(key), isTrue, reason: '$key 绑定了多个工具');
        expect(key.name, tool.id, reason: '工具与内核执行的动作不一致');
      } else {
        claim(key.key, key.shift, key.alt, tool.id);
      }
      final spec = specs.singleWhere((s) => s.toolId == tool.id);
      expect(spec.activator.trigger, key.key);
      expect(spec.activator.shift, key.shift);
      expect(spec.activator.alt, key.alt);
      expect(spec.sourceAction, same(tool.sourceShortcut ?? tool.source));
      expect(composerShortcutHint(tool.id), isNotNull);
    }
  });
}
