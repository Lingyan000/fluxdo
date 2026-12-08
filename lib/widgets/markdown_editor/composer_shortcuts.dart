import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import '../../models/shortcut_binding.dart';
import '../../services/toast_service.dart';
import 'markdown_toolbar.dart';

/// 撰写(composer)快捷键事实源 —— 键位对齐 Discourse composer toolbar
/// (Cmd/Ctrl+B/I/E/K、Cmd/Ctrl+Shift+7/8/9、Cmd/Ctrl+Alt+1..4)。
///
/// 消费方:
/// - 源码编辑器(markdown_editor.dart)的 CallbackShortcuts 绑定;
/// - 两个工具栏按钮 tooltip 的快捷键后缀([composerShortcutHint]);
/// - 快捷键帮助浮层(shortcut_help_overlay.dart)的「撰写」分区。
///
/// 富文本模式的按键**行为**在内核 switch 里
/// (packages/fluxdo_render .../input/editor_key_handler.dart),
/// 不由本表驱动 —— 增删键位需两处同步。
class ComposerShortcutSpec {
  /// 对应 editor_tools.dart 的工具 id(tooltip 后缀查表用;标题系列
  /// 走二级菜单,用合成 id `heading1..4` 供菜单项标注查表)
  final String toolId;

  /// 行 label(帮助浮层用,复用现有 toolPanel_* / toolbar_h*)
  final String Function(AppLocalizations s) label;

  /// 激活键(构造时已按平台选好 meta/control)
  final SingleActivator activator;

  /// 源码模式动作(操作 MarkdownToolbarState 的既有格式化 API)
  final void Function(MarkdownToolbarState t) sourceAction;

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
  r'<(u|b|strong|i|em|s|del|ins|mark|code)>([\s\S]*?)</\1>',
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

Future<void> _pastePlainTextInSource(MarkdownToolbarState toolbar) async {
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  final text = data?.text;
  if (!toolbar.mounted || text == null || text.isEmpty) return;
  toolbar.insertText(text);
}

/// 全部撰写格式化快捷键(顺序即帮助浮层「撰写」分区展示顺序)
List<ComposerShortcutSpec> buildComposerShortcutSpecs() {
  return [
    ComposerShortcutSpec(
      toolId: 'bold',
      label: (s) => s.toolPanel_bold,
      activator: _primary(LogicalKeyboardKey.keyB),
      sourceAction: (t) => t.wrapSelection(
        '**',
        '**',
        placeholder: S.current.toolbar_boldPlaceholder,
      ),
    ),
    ComposerShortcutSpec(
      toolId: 'italic',
      label: (s) => s.toolPanel_italic,
      activator: _primary(LogicalKeyboardKey.keyI),
      sourceAction: (t) => t.wrapSelection(
        '*',
        '*',
        placeholder: S.current.toolbar_italicPlaceholder,
      ),
    ),
    ComposerShortcutSpec(
      toolId: 'underline',
      label: (s) => s.editor_shortcutUnderline,
      activator: _primary(LogicalKeyboardKey.keyU),
      sourceAction: (t) => t.wrapSelection('[u]', '[/u]'),
    ),
    ComposerShortcutSpec(
      toolId: 'inlineCode',
      label: (s) => s.toolPanel_inlineCode,
      activator: _primary(LogicalKeyboardKey.keyE),
      sourceAction: (t) => t.insertInlineCode(),
    ),
    ComposerShortcutSpec(
      toolId: 'strikethrough',
      label: (s) => s.toolPanel_strikethrough,
      activator: _primary(LogicalKeyboardKey.keyX, shift: true),
      sourceAction: (t) => t.insertStrikethrough(),
    ),
    ComposerShortcutSpec(
      toolId: 'clearFormatting',
      label: (s) => s.toolbar_clearFormatting,
      activator: _primary(LogicalKeyboardKey.backslash),
      sourceAction: (t) =>
          clearInlineFormattingInController(t.widget.controller),
    ),
    ComposerShortcutSpec(
      toolId: 'link',
      label: (s) => s.toolPanel_link,
      activator: _primary(LogicalKeyboardKey.keyK),
      sourceAction: (t) => t.insertLink(t.context),
    ),
    ComposerShortcutSpec(
      toolId: 'horizontalRule',
      label: (s) => s.editor_shortcutHorizontalRule,
      activator: _primary(LogicalKeyboardKey.minus, shift: true),
      sourceAction: (t) => t.insertBlockSnippet('---'),
    ),
    ComposerShortcutSpec(
      toolId: 'numberedList',
      label: (s) => s.toolPanel_numberedList,
      activator: _primary(LogicalKeyboardKey.digit7, shift: true),
      sourceAction: (t) => t.applyLinePrefix('1. '),
    ),
    ComposerShortcutSpec(
      toolId: 'bulletList',
      label: (s) => s.toolPanel_bulletList,
      activator: _primary(LogicalKeyboardKey.digit8, shift: true),
      sourceAction: (t) => t.applyLinePrefix('- '),
    ),
    ComposerShortcutSpec(
      toolId: 'quote',
      label: (s) => s.toolPanel_quote,
      activator: _primary(LogicalKeyboardKey.digit9, shift: true),
      sourceAction: (t) => t.insertQuote(),
    ),
    ComposerShortcutSpec(
      toolId: 'paragraph',
      label: (s) => s.editor_shortcutClearHeading,
      activator: _primary(LogicalKeyboardKey.digit0, alt: true),
      sourceAction: (t) => clearHeadingPrefixInController(t.widget.controller),
    ),
    for (final (level, key) in const [
      (1, LogicalKeyboardKey.digit1),
      (2, LogicalKeyboardKey.digit2),
      (3, LogicalKeyboardKey.digit3),
      (4, LogicalKeyboardKey.digit4),
      (5, LogicalKeyboardKey.digit5),
      (6, LogicalKeyboardKey.digit6),
    ])
      ComposerShortcutSpec(
        toolId: 'heading$level',
        label: (s) => switch (level) {
          1 => s.toolbar_h1,
          2 => s.toolbar_h2,
          3 => s.toolbar_h3,
          4 => s.toolbar_h4,
          5 => s.toolbar_h5,
          _ => s.toolbar_h6,
        },
        activator: _primary(key, alt: true),
        sourceAction: (t) => t.applyLinePrefix('${'#' * level} '),
      ),
    ComposerShortcutSpec(
      toolId: 'pastePlainText',
      label: (s) => s.editor_shortcutPastePlainText,
      activator: _primary(LogicalKeyboardKey.keyV, shift: true),
      sourceAction: (t) => unawaited(_pastePlainTextInSource(t)),
    ),
    ComposerShortcutSpec(
      toolId: 'switchEditorMode',
      label: (s) => s.editor_shortcutSwitchMode,
      // 对齐 Discourse toggle-switch：跨平台统一 Ctrl+M，避免占用 macOS Cmd+M 最小化
      activator: const SingleActivator(LogicalKeyboardKey.keyM, control: true),
      sourceAction: (t) {
        if (t.hasPendingUploads) {
          ToastService.showError(t.context.l10n.editorUploads_pendingSwitchMode);
          return;
        }
        t.widget.onSwitchToRich?.call();
      },
    ),
  ];
}

/// 撤销/恢复的键位。
///
/// **不**进 [buildComposerShortcutSpecs]:源码模式的 Cmd/Ctrl+Z 由 Flutter
/// DefaultTextEditingShortcuts 原生处理(直接打到 TextField 的
/// UndoHistoryController),富文本模式由内核 editor_key_handler 处理 ——
/// 再用 CallbackShortcuts 绑一遍只会遮蔽原生行为。这里只作为
/// tooltip / 帮助浮层的**展示**事实源。
Map<String, SingleActivator> composerHistoryActivators() => {
  'undo': _primary(LogicalKeyboardKey.keyZ),
  'redo': _primary(LogicalKeyboardKey.keyZ, shift: true),
};

/// 工具 tooltip 的快捷键后缀,如「 (⌘B)」/「 (Ctrl+B)」;无对应键位返回 null
String? composerShortcutHint(String toolId) {
  final history = composerHistoryActivators()[toolId];
  if (history != null) {
    return ' (${ShortcutBinding.formatActivator(history)})';
  }
  for (final spec in buildComposerShortcutSpecs()) {
    if (spec.toolId == toolId) {
      return ' (${ShortcutBinding.formatActivator(spec.activator)})';
    }
  }
  return null;
}
