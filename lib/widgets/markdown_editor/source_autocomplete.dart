import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../services/emoji_alias_service.dart';
import 'composer_block_picker.dart';
import 'composer_tool_action.dart';
import 'composer_tool_registry.dart';
import 'editor_tools.dart';
import 'markdown_toolbar.dart';
import 'rich_composer/composer_autocomplete_coordinator.dart'
    show matchSlashTrigger;
import 'rich_composer/composer_hashtag_autocomplete.dart';
import 'source_list_edit.dart';

typedef SourceTrigger = ({String kind, int start, String query});

SourceTrigger? sourceTrigger(TextEditingValue value) {
  final selection = value.selection;
  if (!selection.isValid ||
      !selection.isCollapsed ||
      !value.composing.isCollapsed ||
      selection.end == 0 ||
      selection.end > value.text.length) {
    return null;
  }
  final text = value.text;
  final offset = selection.end;
  final lineStart = text.lastIndexOf('\n', offset - 1) + 1;
  final line = text.substring(lineStart, offset);
  final hash = matchHashtagTrigger(line);
  final emoji = RegExp(r'(?:^|[^\w:]):([\w+\-\u3400-\u9fff]{1,64})$')
      .firstMatch(line);
  final slash = matchSlashTrigger(line, line.length);
  if (hash == null && emoji == null && slash == null) return null;
  if (line.startsWith('    ') ||
      line.startsWith('\t') ||
      RegExp(r'\]\([^)]*$').hasMatch(line) ||
      RegExp(r'(?<!\\)`+').allMatches(line).length.isOdd ||
      insideCodeFence(text, lineStart)) {
    return null;
  }
  if (hash != null) {
    return (kind: '#', start: lineStart + hash.start, query: hash.query);
  }
  if (emoji != null) {
    return (kind: ':', start: offset - emoji[1]!.length - 1, query: emoji[1]!);
  }
  if (slash == null ||
      slash.query.contains('/') ||
      slash.query.contains('\\')) {
    return null;
  }
  return (kind: '/', start: lineStart + slash.triggerStart, query: slash.query);
}

/// 源码可直接执行所有工具。将菜单展平为可搜索命令，跳过仅兼容旧固定记录的组合。
Iterable<(ComposerBlockChoice, ComposerTool)> sourceSlashCommands(
  BuildContext context,
) sync* {
  final s = context.l10n;
  for (final group in ComposerToolGroup.values) {
    for (final tool in editorTools) {
      final definition = tool.definition;
      if (definition.legacy ||
          definition.group != group ||
          !definition.visible(context, richMode: false)) {
        continue;
      }
      for (final item in tool.hasMenu ? tool.options(context) : [definition]) {
        final choice = ComposerBlockChoice(
          id: tool.hasMenu ? '${tool.id}.${item.value}' : tool.id,
          label: tool.hasMenu
              ? '${tool.label(s)} · ${item.title(s)}'
              : item.title(s),
          icon:
              item.sourceSymbol ??
              item.symbol ??
              item.slash?.icon ??
              Icons.text_fields,
          group: group.label,
          keywords: item.keywords,
        );
        yield (choice, item);
      }
    }
  }
}

/// 复用富文本的候选面板。只在实际输入时触发，光标移动、异步响应过期、
/// 切换模式均取消候选，避免把旧查询覆盖到其他选区。
class SourceAutocomplete extends TextInputFormatter {
  SourceAutocomplete({
    required this.fieldKey,
    required this.toolbar,
    required this.hashtags,
  });
  final GlobalKey fieldKey;
  final MarkdownToolbarState? Function() toolbar;
  final HashtagDataSource hashtags;
  ComposerBlockPickerController? _picker;
  Timer? _timer;
  int _generation = 0;
  TextEditingValue? _value;
  bool _emojiSession = false;
  int? _slashStart;
  bool get showing => _picker != null;

  void dismiss() {
    _generation++;
    _timer?.cancel();
    _picker?.dismiss(immediate: true, restoreFocus: false);
    _picker = null;
    _value = null;
    _slashStart = null;
    if (_emojiSession) {
      EmojiAliasService().invalidate();
      _emojiSession = false;
    }
  }

  void invalidateIfMoved(TextEditingValue value) {
    if (_value != null && value != _value) {
      final picker = _picker;
      if (picker != null &&
          !picker.isClosing &&
          _slashStart != null &&
          _value?.text != value.text) {
        final next = sourceTrigger(value);
        if (next?.kind == '/' && next?.start == _slashStart) {
          picker.updateQuery(next!.query);
          if (picker.results.isNotEmpty) {
            _value = value;
            picker.refreshAnchor();
            return;
          }
        }
      }
      // 只清理过期面板，连续输入同一表情名时沿用已加载的别名数据。
      _generation++;
      _timer?.cancel();
      _picker?.dismiss(immediate: true, restoreFocus: false);
      _picker = null;
      _value = null;
    }
  }

  bool handleKey(KeyEvent event) => _picker?.handleKey(event) ?? false;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final picker = _picker;
    final offset = oldValue.selection.end;
    if (picker != null &&
        !picker.isClosing &&
        picker.results.isNotEmpty &&
        oldValue == _value &&
        newValue.composing.isCollapsed &&
        newValue.text.length == oldValue.text.length + 1 &&
        newValue.text == oldValue.text.replaceRange(offset, offset, '\n')) {
      scheduleMicrotask(() {
        if (_picker == picker) {
          picker.handleLogicalKey(LogicalKeyboardKey.enter);
        }
      });
      return oldValue;
    }
    return newValue;
  }

  Rect _caret() {
    final root = fieldKey.currentContext?.findRenderObject();
    RenderEditable? field;
    void visit(RenderObject node) {
      if (node is RenderEditable) {
        field = node;
      } else {
        node.visitChildren(visit);
      }
    }

    if (root != null) visit(root);
    final render = field;
    final value = _value;
    if (render == null ||
        !render.attached ||
        !render.hasSize ||
        value == null) {
      return Rect.zero;
    }
    return render
        .getLocalRectForCaret(value.selection.extent)
        .shift(render.localToGlobal(Offset.zero));
  }

  void update(
    BuildContext context,
    TextEditingController text,
    FocusNode focus,
  ) {
    final value = text.value;
    final trigger = sourceTrigger(value);
    if (trigger == null || !focus.hasFocus || toolbar() == null) {
      return dismiss();
    }
    invalidateIfMoved(value);
    if (_picker != null && _value == value) return;
    if (_emojiSession && trigger.kind != ':') dismiss();
    _value = value;
    final ticket = ++_generation;
    _timer?.cancel();
    _timer = Timer(
      trigger.kind == '/' ? Duration.zero : const Duration(milliseconds: 140),
      () async {
        bool live() =>
            context.mounted && ticket == _generation && text.value == _value;
        if (!live() || !focus.hasFocus) return;
        final choices = <ComposerBlockChoice>[];
        final actions = <String, ComposerTool>{};
        final slash = trigger.kind == '/';
        if (slash) {
          for (final (choice, tool) in sourceSlashCommands(context)) {
            choices.add(choice);
            actions[choice.id] = tool;
          }
        } else if (trigger.kind == '#') {
          try {
            final items = await hashtags(trigger.query);
            for (final item in items) {
              if (item.ref.isEmpty || RegExp(r'[\s#]').hasMatch(item.ref)) {
                continue;
              }
              choices.add(
                ComposerBlockChoice(
                  id: '#${item.ref}',
                  label: item.text,
                  description: item.secondaryText ?? '#${item.ref}',
                  icon: Icons.tag_rounded,
                ),
              );
            }
          } catch (_) {
            return;
          }
        } else {
          _emojiSession = true;
          final aliases = EmojiAliasService();
          await aliases.ensureLoaded();
          if (!live()) return;
          for (final hit in aliases.search(trigger.query)) {
            final name = ':${hit.name}:';
            choices.add(
              ComposerBlockChoice(
                id: name,
                label: name,
                description: hit.matchedAlias,
                icon: Icons.emoji_emotions_outlined,
              ),
            );
          }
        }
        if (!context.mounted || !live() || !focus.hasFocus || choices.isEmpty) {
          return;
        }
        final picker = ComposerBlockPickerController(
          choices: choices,
          selectedId: '',
          query: slash ? trigger.query : '',
          showSearch: slash,
        );
        if (picker.results.isEmpty) {
          picker.dispose();
          return;
        }
        _picker = picker;
        _slashStart = slash ? trigger.start : null;
        try {
          final choice = await picker.show(
            context: context,
            anchor: _caret,
            viewport: () => null,
          );
          if (choice == null || !live()) return;
          final target = toolbar();
          if (target == null || !target.mounted) return;
          final end = text.selection.end;
          final selected = actions[choice.id];
          final element = selected?.element;
          if (element != null && !element.wrapsImages) {
            text.selection = TextSelection(
              baseOffset: trigger.start,
              extentOffset: end,
            );
            await target.insertElement(element, fromCommand: true);
          } else {
            final insertion = slash ? '' : '${choice.id} ';
            text.value = TextEditingValue(
              text: text.text.replaceRange(trigger.start, end, insertion),
              selection: TextSelection.collapsed(
                offset: trigger.start + insertion.length,
              ),
            );
            if (slash) selected?.source?.call(target);
          }
        } finally {
          if (_picker == picker) {
            dismiss();
          }
          picker.dispose();
        }
      },
    );
  }
}
