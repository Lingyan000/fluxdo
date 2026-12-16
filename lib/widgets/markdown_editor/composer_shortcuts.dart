import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo_render/editor.dart';

import '../../l10n/s.dart';
import '../../models/shortcut_binding.dart';
import '../../services/toast_service.dart';
import 'composer_elements.dart';
import 'composer_tool_registry.dart';

/// 由工具定义生成的源码绑定和帮助条目。内核快捷键与宿主使用同一份键位。
class ComposerShortcutSpec {
  final String toolId;

  /// 行 label(帮助浮层用,复用现有 toolPanel_* / toolbar_h*)
  final String Function(AppLocalizations s) label;

  /// 激活键(构造时已按平台选好 meta/control)
  final SingleActivator activator;

  /// 源码模式动作(操作 MarkdownToolbarState 的既有格式化 API)
  final SourceCommand? sourceAction;

  const ComposerShortcutSpec({
    required this.toolId,
    required this.label,
    required this.activator,
    required this.sourceAction,
  });
}

bool get _isMac => !kIsWeb && Platform.isMacOS;

/// 平台主修饰键(mac=Cmd,其余=Ctrl;对齐 Discourse PLATFORM_KEY_MODIFIER)
SingleActivator _primary(
  LogicalKeyboardKey key, {
  bool shift = false,
  bool alt = false,
}) {
  return _isMac
      ? SingleActivator(key, meta: true, shift: shift, alt: alt)
      : SingleActivator(key, control: true, shift: shift, alt: alt);
}

SingleActivator composerDirectionActivator() =>
    _primary(LogicalKeyboardKey.digit6, shift: true);

/// 编辑器快捷搜索，与底栏的工具展开独立。
SingleActivator composerQuickPanelActivator() =>
    _primary(LogicalKeyboardKey.keyP, shift: true);

List<SingleActivator> composerQuickPanelActivators() => const [
  SingleActivator(LogicalKeyboardKey.keyP, meta: true, shift: true),
  SingleActivator(LogicalKeyboardKey.keyP, control: true, shift: true),
];

/// 提交快捷键(Cmd/Ctrl+Enter,含小键盘 Enter;宿主页绑定用)
List<SingleActivator> composerSubmitActivators() => [
  _primary(LogicalKeyboardKey.enter),
  _primary(LogicalKeyboardKey.numpadEnter),
];

/// 清除选区覆盖各行行首的 ATX 标题前缀（`# `..`###### `），保持选区方向并平移偏移。
void clearHeadingPrefixInController(TextEditingController controller) {
  final value = controller.value;
  final text = value.text;
  final sel = value.selection;
  final base = (sel.isValid ? sel.baseOffset : text.length).clamp(0, text.length);
  final extent = (sel.isValid ? sel.extentOffset : text.length).clamp(0, text.length);
  final lo = base <= extent ? base : extent;
  final hi = base <= extent ? extent : base;

  final firstLineStart = lo == 0 ? 0 : text.lastIndexOf('\n', lo - 1) + 1;
  final endProbe = hi > lo && hi > 0 && text[hi - 1] == '\n' ? hi - 1 : hi;
  final lastNl = text.indexOf('\n', endProbe);
  final lastLineEnd = lastNl < 0 ? text.length : lastNl;

  final segment = text.substring(firstLineStart, lastLineEnd);
  final lines = segment.split('\n');
  final headingRe = RegExp(r'^#{1,6}(?:[ \t]+|$)');

  final buf = StringBuffer();
  var nextBase = base;
  var nextExtent = extent;
  var offset = firstLineStart;
  var changed = false;

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final m = headingRe.firstMatch(line);
    if (m != null) {
      final cutLen = m.end;
      if (cutLen > 0) {
        changed = true;
        final cutEnd = offset + cutLen;
        if (base > offset) {
          nextBase -= base >= cutEnd ? cutLen : (base - offset);
        }
        if (extent > offset) {
          nextExtent -= extent >= cutEnd ? cutLen : (extent - offset);
        }
        buf.write(line.substring(cutLen));
      } else {
        buf.write(line);
      }
    } else {
      buf.write(line);
    }
    if (i < lines.length - 1) buf.write('\n');
    offset += line.length + 1;
  }

  if (!changed) return;
  final nextText =
      text.substring(0, firstLineStart) + buf.toString() + text.substring(lastLineEnd);
  controller.value = TextEditingValue(
    text: nextText,
    selection: TextSelection(
      baseOffset: nextBase.clamp(0, nextText.length),
      extentOffset: nextExtent.clamp(0, nextText.length),
    ),
  );
}

final _protectedInlineSyntaxRe = RegExp(
  r'!?\[[^\]\n]*\]\([^)\n]*\)|<(?:https?://|mailto:)[^>\s]+>',
  caseSensitive: false,
);
final _inlineCodeMarkupRe = RegExp(r'`([^`\n]+)`');
final _boldItalicMarkupRe = RegExp(
  r'(?:\*\*\*|___)([^\n]+?)(?:\*\*\*|___)',
);
final _boldMarkupRe = RegExp(r'(?:\*\*|__)([^\n]+?)(?:\*\*|__)');
final _strikeMarkupRe = RegExp(r'~~([^\n]+?)~~');
final _asteriskItalicMarkupRe = RegExp(r'(?<!\*)\*([^*\n]+?)\*(?!\*)');
final _underscoreItalicMarkupRe = RegExp(
  r'(?<![A-Za-z0-9_])_([^_\n]+?)_(?![A-Za-z0-9_])',
);
final _htmlInlineFormatRe = RegExp(
  '<(b|strong|i|em|s|del|ins|code|${ComposerStyle.values.map((s) => s.tag).join('|')})>'
  r'([\s\S]*?)</\1>',
  caseSensitive: false,
);
final _bbcodeInlineFormatRe = RegExp(
  r'\[(u|b|i|s)\]([\s\S]*?)\[/\1\]',
  caseSensitive: false,
);

/// 剥除源码文本片段中的常见行内格式标记，保留链接与图片语法完整。
String stripSimpleInlineFormatting(String input) {
  if (input.isEmpty) return input;
  final protected = <String>[];
  var working = input.replaceAllMapped(_protectedInlineSyntaxRe, (match) {
    final token = '\uE000${protected.length}\uE001';
    protected.add(match.group(0)!);
    return token;
  });

  // 多轮剥除嵌套标记（例如 ***~~文字~~***），最多 4 轮避免异常输入死循环。
  for (var round = 0; round < 4; round++) {
    final before = working;
    working = working
        .replaceAllMapped(_inlineCodeMarkupRe, (m) => m.group(1)!)
        .replaceAllMapped(_boldItalicMarkupRe, (m) => m.group(1)!)
        .replaceAllMapped(_boldMarkupRe, (m) => m.group(1)!)
        .replaceAllMapped(_strikeMarkupRe, (m) => m.group(1)!)
        .replaceAllMapped(_asteriskItalicMarkupRe, (m) => m.group(1)!)
        .replaceAllMapped(_underscoreItalicMarkupRe, (m) => m.group(1)!)
        .replaceAllMapped(_htmlInlineFormatRe, (m) => m.group(2)!)
        .replaceAllMapped(_bbcodeInlineFormatRe, (m) => m.group(2)!);
    if (working == before) break;
  }

  for (var i = protected.length - 1; i >= 0; i--) {
    working = working.replaceAll('\uE000$i\uE001', protected[i]);
  }
  return working;
}

/// 清除源码编辑器当前选区内的常见行内格式标记（`**`/`*`/`~~`/`` ` ``/`<u>`/`[u]` 等），
/// 保留链接和图片结构并维持原选区方向。
void clearInlineFormattingInController(TextEditingController controller) {
  final value = controller.value;
  final text = value.text;
  final sel = value.selection;
  if (!sel.isValid || sel.isCollapsed) return;
  final base = sel.baseOffset.clamp(0, text.length);
  final extent = sel.extentOffset.clamp(0, text.length);
  final lo = base <= extent ? base : extent;
  final hi = base <= extent ? extent : base;
  if (lo >= hi) return;

  final selected = text.substring(lo, hi);
  final cleaned = stripSimpleInlineFormatting(selected);
  if (cleaned == selected) return;

  final nextText = text.substring(0, lo) + cleaned + text.substring(hi);
  final nextEnd = lo + cleaned.length;
  controller.value = TextEditingValue(
    text: nextText,
    selection: TextSelection(
      baseOffset: base <= extent ? lo : nextEnd,
      extentOffset: base <= extent ? nextEnd : lo,
    ),
  );
}

SingleActivator composerActivator(EditorKeyBinding key) => key.controlOnly
    ? SingleActivator(key.key, control: true, shift: key.shift, alt: key.alt)
    : _primary(key.key, shift: key.shift, alt: key.alt);

/// 内核命令直接交给富文本输入层。只有宿主注册的键位（如插入链接）由宿主拦截。
final _hostShortcuts = {
  for (final tool in allComposerTools)
    if (tool.shortcut case final shortcut?
        when shortcut is! EditorShortcut && tool.supportsRich)
      (shortcut.key, shortcut.shift, shortcut.alt): tool,
};

ComposerTool? richShortcutTool(KeyEvent event) {
  final keyboard = HardwareKeyboard.instance;
  final tool =
      _hostShortcuts[(
        event.logicalKey,
        shiftModifierHeld(),
        keyboard.isAltPressed,
      )];
  if (tool == null) return null;
  final primary = tool.shortcut!.controlOnly
      ? keyboard.isControlPressed && !keyboard.isMetaPressed
      : primaryModifierHeldForReversibleAction(event);
  return primary ? tool : null;
}

final _shortcutTools =
    allComposerTools.where((tool) => tool.shortcut != null).toList()
      ..sort((a, b) {
        int order(ComposerTool t) => switch (t.shortcut) {
          final EditorShortcut key => key.index,
          _ => EditorShortcut.values.length,
        };
        return order(a).compareTo(order(b));
      });

final List<ComposerShortcutSpec> _specs = List.unmodifiable([
  for (final tool in _shortcutTools)
    ComposerShortcutSpec(
      toolId: tool.id,
      label: tool.shortcutLabel ?? tool.title,
      activator: composerActivator(tool.shortcut!),
      sourceAction: tool.sourceShortcut ?? tool.source,
    ),
  ComposerShortcutSpec(
    toolId: EditorShortcut.pastePlainText.name,
    label: (s) => s.editor_shortcutPastePlainText,
    activator: composerActivator(EditorShortcut.pastePlainText),
    sourceAction: (t) => unawaited(t.pastePlainTextFromClipboard()),
  ),
  ComposerShortcutSpec(
    toolId: EditorShortcut.switchEditorMode.name,
    label: (s) => s.editor_shortcutSwitchMode,
    activator: composerActivator(EditorShortcut.switchEditorMode),
    sourceAction: (t) {
      if (t.hasPendingUploads) {
        ToastService.showError(t.context.l10n.editorUploads_pendingSwitchMode);
        return;
      }
      t.widget.onSwitchToRich?.call();
    },
  ),
]);

List<ComposerShortcutSpec> buildComposerShortcutSpecs() => _specs;

/// 撤销与恢复在输入层处理，仅提供按键提示。
Map<String, SingleActivator> composerHistoryActivators() => {
  for (final key in [EditorShortcut.undo, EditorShortcut.redo])
    key.name: composerActivator(key),
};

final _hints = {
  for (final key in EditorShortcut.values) key.name: composerActivator(key),
  for (final tool in _shortcutTools) tool.id: composerActivator(tool.shortcut!),
  'direction': composerDirectionActivator(),
};

String? composerShortcutHint(String toolId) {
  final activator = _hints[toolId];
  return activator == null
      ? null
      : ' (${ShortcutBinding.formatActivator(activator)})';
}
