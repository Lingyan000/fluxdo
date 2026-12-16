import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../services/preloaded_data_service.dart';
import 'ai_content_block.dart';
import 'composer_elements.dart';
import 'composer_target.dart';
import 'composer_tool_action.dart';
import 'markdown_toolbar.dart';
import 'rich_composer/rich_tool_context.dart';
import 'source_list_edit.dart';

typedef ToolLabel = String Function(AppLocalizations);
typedef SourceCommand = void Function(MarkdownToolbarState);
typedef RichCommand = FutureOr<void> Function(RichToolContext);
typedef RichToolPredicate = bool Function(RichToolSnapshot);

/// 块选择器额外需要的展示信息。普通元素自动进入选择器，模板可覆盖默认弹窗。
class ComposerSlash {
  const ComposerSlash({
    this.id,
    this.keywords = const [],
    this.order = 100,
    this.icon,
    this.title,
    this.description,
    this.template,
    this.inline = false,
    this.replaceRange = true,
  });

  /// 已有块选择器使用的短标识。缺省使用工具 ID，搜索词不参与分发。
  final String? id;
  final List<String> keywords;
  final int order;
  final IconData? icon;
  final ToolLabel? title;
  final ToolLabel? description;
  final ToolLabel? template;
  final bool inline;
  final bool replaceRange;
}

/// 每个工具只在这里注册一次。两种模式分别提供命令，空命令表示该模式走子菜单或不支持。
/// 普通工具自动接入工具栏、展开面板、搜索和正文菜单；块变换和插入元素还会接入块选择器。
class ComposerTool {
  const ComposerTool({
    required this.id,
    required this.group,
    required this.title,
    required this.source,
    required this.rich,
    this.inlineMark,
    this.icon,
    this.symbol,
    this.sourceSymbol,
    this.richSymbol,
    this.menuSymbol,
    this.richTitle,
    this.search,
    this.sourcePin,
    this.richPin,
    this.sourceValue,
    this.children = const [],
    this.flatInRich = false,
    this.legacy = false,
    this.available,
    this.isEnabled,
    this.isActive,
    this.iconLabelBuilder,
    this.glyph,
    this.shortcut,
    this.sourceShortcut,
    this.shortcutLabel,
    this.selectionOrder,
    this.selectionActive,
    this.selectionDivider = false,
    this.transform,
    this.element,
    this._slash,
    this.quickLabel,
  }) : assert(icon != null || symbol != null),
       assert(sourceShortcut == null || shortcut != null);

  /// 可在正文和脚注中直接切换的行内样式，共用执行动作和选中态。
  ComposerTool.mark({
    required String id,
    required ToolLabel title,
    required FaIconData icon,
    required IconData menuSymbol,
    required SourceCommand source,
    required MarkKind mark,
    required EditorKeyBinding shortcut,
    required int selectionOrder,
  }) : this(
         id: id,
         group: ComposerToolGroup.format,
         title: title,
         icon: icon,
         menuSymbol: menuSymbol,
         source: source,
         inlineMark: mark,
         rich: (context) => context.state.toggleMark(mark),
         isActive: (snapshot) => snapshot.has(mark),
         shortcut: shortcut,
         selectionOrder: selectionOrder,
       );

  final String id;
  final ComposerToolGroup group;
  final ToolLabel title;
  final ToolLabel? richTitle;
  final ToolLabel? quickLabel;
  final String? search;
  final FaIconData? icon;
  final IconData? symbol;
  final IconData? sourceSymbol;
  final IconData? richSymbol;
  final IconData? menuSymbol;
  final String? glyph;
  final String? Function(RichToolSnapshot)? iconLabelBuilder;
  final String? sourcePin;
  final String? richPin;
  final String? sourceValue;
  final List<ComposerTool> children;
  final bool flatInRich;
  final bool legacy;
  final SourceCommand? source;
  final RichCommand? rich;
  final MarkKind? inlineMark;
  final bool Function(BuildContext)? available;
  final RichToolPredicate? isEnabled;
  final RichToolPredicate? isActive;
  final EditorKeyBinding? shortcut;
  final SourceCommand? sourceShortcut;
  final ToolLabel? shortcutLabel;
  final int? selectionOrder;
  final bool Function(EditorState)? selectionActive;
  final bool selectionDivider;
  final void Function(EditorState)? transform;
  final ComposerElement? element;
  final ComposerSlash? _slash;

  ComposerSlash? get slash =>
      _slash ??
      (element != null || transform != null ? const ComposerSlash() : null);

  String get label => (richTitle ?? title)(S.current);
  List<String> get keywords => {id, ?search, ...?slash?.keywords}.toList();
  String get searchText => keywords.join(' ');
  String get sourceKey => sourcePin ?? id;
  String get richKey => richPin ?? id;
  String get value => sourceValue ?? id;

  bool get supportsSource =>
      source != null || children.any((c) => c.supportsSource);
  bool get supportsRich =>
      rich != null || transform != null || children.any((c) => c.supportsRich);
  bool get hasMenu => rich == null && transform == null && children.isNotEmpty;
  bool visible(BuildContext context, {bool? richMode}) {
    if (available?.call(context) == false) return false;
    if (richMode == null) return true;
    if (richMode ? rich != null || transform != null : source != null) {
      return true;
    }
    return options(richMode: richMode).any((child) => child.visible(context));
  }

  Widget leading({required bool richMode, double? size}) {
    final data = (richMode ? richSymbol : sourceSymbol) ?? symbol;
    return data == null ? FaIcon(icon!, size: size) : Icon(data, size: size);
  }

  /// 标题在工具栏是切换，斜杠替换时是直接设定，后者与删除触发词合在一个撤销步骤内。
  FutureOr<void> run(RichToolContext context) {
    if (rich case final command?) return command(context);
    transform!(context.state);
  }

  Iterable<ComposerTool> options({required bool richMode}) =>
      children.where((c) => richMode ? c.supportsRich : c.supportsSource);
}

bool _setting(String key) =>
    PreloadedDataService().siteSettingsSync?[key] != false;
bool _checklist(BuildContext _) => _setting('checklist_enabled');
bool _elementAvailable(BuildContext context, ComposerElement element) {
  final service = PreloadedDataService();
  return element.available(
    ComposerTarget.of(context),
    service.siteSettingsSync ?? const {},
    service.currentUserSync ?? const {},
  );
}

const kEditorToolImage = 'image';
const kRichAiContentToolId = 'insert:ai content';

/// 旧记录只用于兼容固定工具和菜单键，搜索文本不参与标识符的生成。
final List<ComposerTool> composerTools = List.unmodifiable([
  ComposerTool(
    id: kEditorToolImage,
    group: ComposerToolGroup.media,
    title: (s) => s.toolPanel_image,
    richTitle: (s) => s.editor_blockImage,
    icon: FontAwesomeIcons.image,
    source: (t) => t.pickAndUploadImages(),
    rich: (c) => c.onPickImage(),
    slash: ComposerSlash(
      order: 3,
      keywords: const ['image', '图片', 'tp'],
      icon: Icons.image_outlined,
      description: (s) => s.editor_blockImageHint,
    ),
  ),
  ComposerTool(
    id: 'attachment',
    richSymbol: Icons.attach_file_rounded,
    group: ComposerToolGroup.media,
    title: (s) => s.toolPanel_attachment,
    icon: FontAwesomeIcons.paperclip,
    search: 'file attachment',
    richPin: 'insert:file attachment',
    source: (t) => t.pickAndUploadFile(),
    rich: (c) => c.insertions.file(),
  ),
  ComposerTool(
    id: 'media',
    group: ComposerToolGroup.media,
    title: (s) => s.editor_media,
    icon: FontAwesomeIcons.film,
    source: null,
    rich: null,
    flatInRich: true,
    children: [
      for (final audio in [true, false])
        ComposerTool(
          id: audio ? 'audio' : 'video',
          group: ComposerToolGroup.media,
          title: (s) => audio ? s.editor_audio : s.editor_video,
          symbol: audio ? Icons.audiotrack_rounded : Icons.videocam_outlined,
          richPin: audio ? 'insert:audio' : 'insert:video',
          source: (t) => t.pickAndUploadMedia(isAudio: audio),
          rich: (c) => c.insertions.media(isAudio: audio),
          slash: ComposerSlash(
            order: audio ? 61 : 60,
            keywords: audio ? ['audio', '音频', 'yp'] : ['video', '视频', 'sp'],
          ),
        ),
      ComposerTool(
        id: 'voice',
        group: ComposerToolGroup.media,
        title: (s) => s.editor_voice,
        symbol: Icons.mic_rounded,
        richPin: 'insert:voice',
        source: (t) => t.recordAndInsertVoice(),
        rich: (c) => c.insertions.voice(),
        slash: const ComposerSlash(
          order: 62,
          keywords: ['voice', '语音', 'luyin'],
        ),
      ),
    ],
  ),
  ComposerTool(
    id: 'heading',
    group: ComposerToolGroup.paragraph,
    title: (s) => s.toolPanel_heading,
    icon: FontAwesomeIcons.heading,
    source: null,
    rich: null,
    iconLabelBuilder: (s) => s.headingLevel > 0 ? 'H${s.headingLevel}' : null,
    isActive: (s) => s.headingLevel > 0,
    children: _headings(),
  ),
  ComposerTool.mark(
    id: 'bold',
    title: (s) => s.toolPanel_bold,
    icon: FontAwesomeIcons.bold,
    menuSymbol: Symbols.format_bold_rounded,
    source: (t) => t.wrapSelection(
      '**',
      '**',
      placeholder: S.current.toolbar_boldPlaceholder,
    ),
    mark: MarkKind.strong,
    shortcut: EditorShortcut.bold,
    selectionOrder: 0,
  ),
  ComposerTool.mark(
    id: 'italic',
    title: (s) => s.toolPanel_italic,
    icon: FontAwesomeIcons.italic,
    menuSymbol: Symbols.format_italic_rounded,
    source: (t) => t.wrapSelection(
      '*',
      '*',
      placeholder: S.current.toolbar_italicPlaceholder,
    ),
    mark: MarkKind.em,
    shortcut: EditorShortcut.italic,
    selectionOrder: 1,
  ),
  ComposerTool.mark(
    id: 'strikethrough',
    title: (s) => s.toolPanel_strikethrough,
    icon: FontAwesomeIcons.strikethrough,
    menuSymbol: Symbols.format_strikethrough_rounded,
    source: (t) => t.insertStrikethrough(),
    mark: MarkKind.lineThrough,
    shortcut: EditorShortcut.strikethrough,
    selectionOrder: 3,
  ),
  for (final ordered in [false, true])
    ComposerTool(
      id: ordered ? 'numberedList' : 'bulletList',
      group: ComposerToolGroup.paragraph,
      title: (s) => ordered ? s.toolPanel_numberedList : s.toolPanel_bulletList,
      icon: ordered ? FontAwesomeIcons.listOl : FontAwesomeIcons.listUl,
      source: (t) => t.applyLinePrefix(ordered ? '1. ' : '- '),
      rich: null,
      transform: (s) => s.toggleList(ordered: ordered),
      isActive: (s) => s.isListItem && s.ordered == ordered,
      shortcut: ordered
          ? EditorShortcut.numberedList
          : EditorShortcut.bulletList,
      slash: ComposerSlash(
        id: ordered ? 'ol' : 'ul',
        order: ordered ? 6 : 5,
        keywords: ordered
            ? ['ol', '有序', 'yxlb']
            : ['ul', 'list', '列表', 'lb', 'wxlb'],
        icon: ordered
            ? Icons.format_list_numbered_rounded
            : Icons.format_list_bulleted_rounded,
      ),
    ),
  ComposerTool(
    id: 'link',
    group: ComposerToolGroup.insert,
    title: (s) => s.toolPanel_link,
    richTitle: (s) => s.link_insertTitle,
    icon: FontAwesomeIcons.link,
    source: (t) => t.insertLink(t.context),
    rich: (c) => c.onInsertLink(),
    shortcut: const EditorKeyBinding(LogicalKeyboardKey.keyK),
    selectionOrder: 4,
    selectionDivider: true,
    selectionActive: selectionHasActiveLinkMark,
    slash: const ComposerSlash(
      order: 55,
      keywords: ['link', '链接', 'lj'],
      icon: Icons.link_rounded,
      inline: true,
    ),
  ),
  ComposerTool(
    id: 'quote',
    group: ComposerToolGroup.paragraph,
    title: (s) => s.toolPanel_quote,
    icon: FontAwesomeIcons.quoteRight,
    source: (t) => t.insertQuote(),
    rich: null,
    transform: (s) => s.toggleQuote(),
    isActive: (s) => s.inQuote,
    shortcut: EditorShortcut.quote,
    slash: const ComposerSlash(
      order: 7,
      keywords: ['quote', '引用', 'yy'],
      icon: Icons.format_quote_rounded,
    ),
  ),
  ComposerTool(
    id: 'aiContent',
    group: ComposerToolGroup.extensions,
    title: (s) => s.editor_aiContent,
    symbol: Icons.auto_awesome_outlined,
    source: null,
    rich: null,
    search: 'ai content',
    richPin: kRichAiContentToolId,
    children: [
      for (final block in AiContentBlock.values)
        ComposerTool(
          id: 'ai-${block.name}',
          sourceValue: block.name,
          group: ComposerToolGroup.extensions,
          title: block.label,
          symbol: block.icon,
          available: (_) => AiContentBlock.available.contains(block),
          search: 'ai ${block.name}',
          richPin: 'insert:ai ${block.name}',
          source: (t) => t.insertAiContent(block),
          rich: (c) => c.insertions.aiContent(block),
          slash: ComposerSlash(
            order: 20 + block.index,
            keywords: ['ai-${block.name}', 'ai', block.name],
            template: (s) => block.markdown(s, ''),
          ),
        ),
    ],
  ),
  ComposerTool(
    id: 'callout',
    richSymbol: Icons.sticky_note_2_outlined,
    group: ComposerToolGroup.blocks,
    title: (s) => s.toolPanel_callout,
    icon: FontAwesomeIcons.noteSticky,
    richPin: 'insert:callout',
    source: null,
    rich: (c) => c.insertions.callout(),
    children: _callouts(),
    quickLabel: (s) => '${s.toolPanel_callout} Callout',
    slash: ComposerSlash(
      order: 40,
      keywords: const ['callout', '标注', 'bz', 'note'],
      icon: Icons.sticky_note_2_outlined,
      description: (s) => s.editor_blockCalloutHint,
    ),
  ),
  ComposerTool(
    id: 'template',
    richSymbol: Icons.assignment_rounded,
    group: ComposerToolGroup.extensions,
    title: (s) => s.toolPanel_template,
    icon: FontAwesomeIcons.clipboard,
    richPin: 'insert:template',
    source: (t) => t.insertTemplate(t.context),
    rich: (c) => c.insertions.template(),
    slash: ComposerSlash(
      order: 65,
      keywords: const ['template', '模板', 'mb'],
      icon: Icons.assignment_outlined,
      title: (s) => s.editor_blockTemplates,
    ),
  ),
  ComposerTool.mark(
    id: 'inlineCode',
    title: (s) => s.toolPanel_inlineCode,
    icon: FontAwesomeIcons.code,
    menuSymbol: AppIcons.code,
    shortcut: EditorShortcut.inlineCode,
    selectionOrder: 2,
    source: (t) => t.insertInlineCode(),
    mark: MarkKind.inlineCode,
  ),
  ComposerTool(
    id: 'direction',
    group: ComposerToolGroup.editing,
    title: (s) => s.editor_writingDirection,
    symbol: Icons.swap_horiz_rounded,
    richPin: 'insert:direction rtl ltr',
    search: 'direction rtl ltr',
    available: (context) =>
        ComposerTargetScope.directionAction(context) != null,
    source: (t) => ComposerTargetScope.directionAction(t.context)?.call(),
    rich: (c) => c.insertions.direction?.call(),
  ),
  ComposerTool(
    id: 'clearFormatting',
    group: ComposerToolGroup.editing,
    title: (s) => s.toolbar_clearFormatting,
    icon: FontAwesomeIcons.eraser,
    shortcut: EditorShortcut.clearFormatting,
    selectionOrder: 5,
    source: (t) => t.clearInlineFormatting(),
    rich: (c) => c.state.clearFormatting(),
  ),
  for (final style in ComposerStyle.values)
    ComposerTool(
      id: style.name,
      group: style.group,
      title: style.label,
      icon: style.icon,
      source: (t) => t.applyStyle(style),
      rich: (c) => c.state.toggleMark(style.mark),
      isActive: (s) => s.has(style.mark),
      shortcut: style.shortcut,
      // 下划线快捷键在空选区只插入标记，按钮则选中占位文字。
      sourceShortcut: style == ComposerStyle.underline
          ? (t) => t.wrapSelection('[u]', '[/u]')
          : null,
      menuSymbol: style.menuSymbol,
    ),
  for (final line in SourceLineAction.values) _lineTool(line),
  for (final element in ComposerElement.values) _elementTool(element),
  _legacyInsertBlock(),
  ComposerTool(
    id: 'spoilerInline',
    sourcePin: 'spoiler',
    group: ComposerToolGroup.format,
    title: (s) => s.editor_inlineSpoiler,
    icon: FontAwesomeIcons.eyeSlash,
    menuSymbol: AppIcons.visibilityOff,
    available: (_) => _setting('spoiler_enabled'),
    source: (t) => t.insertSpoiler(),
    rich: (c) => c.onToggleInlineSpoiler(),
    isActive: (s) => s.has(MarkKind.spoilerInline),
  ),
  ComposerTool(
    id: 'encrypt',
    richSymbol: Icons.enhanced_encryption_rounded,
    group: ComposerToolGroup.extensions,
    title: (s) => s.crypto_encrypt,
    icon: FontAwesomeIcons.key,
    richPin: 'insert:encrypt',
    source: (t) => t.insertEncryptedBlock(),
    rich: (c) => c.insertions.encrypt(),
  ),
  ComposerTool(
    id: 'poll',
    richSymbol: Icons.poll_rounded,
    group: ComposerToolGroup.extensions,
    title: (s) => s.editor_poll,
    icon: FontAwesomeIcons.squarePollVertical,
    richPin: 'insert:poll vote',
    search: 'poll vote',
    available: (context) =>
        _setting('poll_enabled') &&
        ComposerTarget.of(context)
            .canCreatePoll(PreloadedDataService().currentUserSync),
    source: (t) => t.insertPoll(t.context),
    rich: (c) => c.insertions.poll(),
    slash: const ComposerSlash(
      order: 64,
      keywords: ['poll', '投票', 'vote', 'tp2'],
      icon: Icons.poll_rounded,
    ),
  ),
  ComposerTool(
    id: 'markdownSnippet',
    group: ComposerToolGroup.insert,
    title: (s) => s.editor_sourceSnippet,
    symbol: Icons.data_object_rounded,
    richPin: 'insert:markdown snippet',
    search: 'markdown snippet',
    source: null,
    rich: (c) => c.insertions.custom(),
  ),
]);

ComposerTool _lineTool(SourceLineAction line) {
  final (icon, symbol, title) = switch (line) {
    SourceLineAction.checklist => (
      FontAwesomeIcons.listCheck,
      Icons.checklist_rounded,
      (AppLocalizations s) => s.editor_checklist,
    ),
    SourceLineAction.markDone => (
      FontAwesomeIcons.squareCheck,
      Icons.check_box_outlined,
      (AppLocalizations s) => s.editor_markDone,
    ),
    SourceLineAction.indentList => (
      FontAwesomeIcons.indent,
      Icons.format_indent_increase,
      (AppLocalizations s) => s.toolPanel_indentList,
    ),
    SourceLineAction.outdentList => (
      FontAwesomeIcons.outdent,
      Icons.format_indent_decrease,
      (AppLocalizations s) => s.toolPanel_outdentList,
    ),
  };
  final task =
      line == SourceLineAction.checklist || line == SourceLineAction.markDone;
  return ComposerTool(
    id: line.name,
    group: ComposerToolGroup.paragraph,
    title: title,
    icon: icon,
    sourceSymbol: symbol,
    source: (t) => t.applyLineAction(line),
    rich: switch (line) {
      SourceLineAction.checklist => null,
      SourceLineAction.markDone => (c) => c.state.toggleTaskCompletion(),
      SourceLineAction.indentList => (c) => c.state.indentListItem(),
      SourceLineAction.outdentList => (c) => c.state.outdentListItem(),
    },
    available: task ? _checklist : null,
    isEnabled: task ? null : (s) => s.isListItem,
    transform: line == SourceLineAction.checklist
        ? (s) => s.toggleChecklist()
        : null,
    slash: line == SourceLineAction.checklist
        ? const ComposerSlash(
            keywords: ['checklist', 'todo', '任务', '清单'],
            icon: Icons.checklist_rounded,
          )
        : null,
  );
}

List<ComposerTool> _headings() => [
  ComposerTool(
    id: 'paragraph',
    title: (s) => s.toolbar_paragraph,
    group: ComposerToolGroup.paragraph,
    glyph: 'T',
    symbol: Icons.title_rounded,
    search: 'paragraph text 正文 段落',
    source: null,
    rich: (c) => c.onSetHeading(null),
    transform: _convertToPlainParagraph,
    shortcut: EditorShortcut.paragraph,
    shortcutLabel: (s) => s.editor_shortcutClearHeading,
    sourceShortcut: (t) => t.clearHeadingPrefix(),
    isActive: (s) => s.headingLevel == 0,
    slash: const ComposerSlash(
      order: 0,
      keywords: ['paragraph', 'text', '正文', '段落'],
    ),
  ),
  for (final (level, key, title) in <(int, EditorShortcut, ToolLabel)>[
    (1, EditorShortcut.heading1, (s) => s.toolbar_h1),
    (2, EditorShortcut.heading2, (s) => s.toolbar_h2),
    (3, EditorShortcut.heading3, (s) => s.toolbar_h3),
    (4, EditorShortcut.heading4, (s) => s.toolbar_h4),
    (5, EditorShortcut.heading5, (s) => s.toolbar_h5),
    (6, EditorShortcut.heading6, (s) => s.toolbar_h6),
  ])
    ComposerTool(
      id: 'heading$level',
      sourceValue: '$level',
      title: title,
      group: ComposerToolGroup.paragraph,
      glyph: 'H$level',
      icon: FontAwesomeIcons.heading,
      search: 'h$level heading$level 标题$level 标题 $level',
      source: (t) => t.applyLinePrefix('${'#' * level} '),
      rich: (c) => c.onSetHeading(level),
      shortcut: key,
      isActive: (s) => s.headingLevel == level,
      transform: (s) => s.setHeading(level),
      slash: ComposerSlash(
        id: 'h$level',
        order: level <= 2 ? level : level + 5,
        icon: Icons.title_rounded,
        keywords: [
          'h$level',
          '标题$level',
          if (level == 1) ...['heading', '标题', 'bt'],
        ],
        title: (s) => '${s.toolPanel_heading} $level',
      ),
    ),
];

ComposerTool _elementTool(ComposerElement element) => ComposerTool(
  id: element.name,
  group: element.group,
  title: element.label,
  symbol: element.icon,
  search: element.alias,
  richPin: element.richPin,
  element: element,
  available: (context) => _elementAvailable(context, element),
  source: (t) => t.insertElement(element),
  rich: (c) => c.insertions.element(element),
  shortcut: element == ComposerElement.hr ? EditorShortcut.hr : null,
  sourceShortcut: element == ComposerElement.hr
      ? (t) => t.insertHorizontalRule()
      : null,
  // 保留斜杠快速插入模板；其他元素复用与工具栏相同的插入流程。
  slash: switch (element) {
    ComposerElement.table => ComposerSlash(
      order: 4,
      keywords: const ['table', '表格', 'bg'],
      description: (s) => s.editor_blockTableHint,
      template: (s) =>
          '| ${s.editor_tableColumn} 1 | ${s.editor_tableColumn} 2 |\n|---|---|\n| ${s.toolbar_calloutPlaceholder} | ${s.toolbar_calloutPlaceholder} |',
    ),
    ComposerElement.codeBlock => ComposerSlash(
      id: 'code',
      order: 12,
      keywords: const ['code', '代码', 'dm'],
      description: (s) => s.editor_blockCodeHint,
      template: (s) => '```dart\n// ${s.codeBlock_code}\n```',
    ),
    ComposerElement.math => ComposerSlash(
      order: 42,
      keywords: const ['math', '公式', 'gs'],
      icon: Icons.functions_rounded,
      template: (_) =>
          r'$$'
          '\nE=mc^2\n'
          r'$$',
    ),
    ComposerElement.hr => ComposerSlash(
      order: 13,
      keywords: const ['hr', 'divider', '分隔', 'fgx'],
      template: (_) => '---',
    ),
    ComposerElement.details => ComposerSlash(
      order: 14,
      keywords: const ['details', '折叠', 'zd'],
      description: (s) => s.editor_blockDetailsHint,
      template: (s) =>
          '[details="${s.editor_blockExpand}"]\n${s.editor_blockHidden}\n[/details]',
    ),
    ComposerElement.blockSpoiler => ComposerSlash(
      id: 'spoiler',
      order: 41,
      keywords: const ['spoiler', '剧透', 'jt'],
      template: (s) => '[spoiler]\n${s.toolbar_spoilerPlaceholder}\n[/spoiler]',
    ),
    ComposerElement.date => const ComposerSlash(
      order: 50,
      keywords: ['date', '日期', '时间', 'rq', 'sj'],
      replaceRange: false,
    ),
    _ when element.wrapsImages => const ComposerSlash(replaceRange: false),
    _ => null,
  },
);

/// 仅兼容已固定的旧复合工具。面板、快捷搜索和斜杠默认展示独立元素。
ComposerTool _legacyInsertBlock() => ComposerTool(
  id: 'insertBlock',
  title: (s) => s.editor_insertBlock,
  group: ComposerToolGroup.blocks,
  icon: FontAwesomeIcons.squarePlus,
  legacy: true,
  source: null,
  rich: null,
  children: [
    for (final element in [
      ComposerElement.table,
      ComposerElement.math,
      ComposerElement.hr,
      ComposerElement.details,
    ])
      ComposerTool(
        id: 'insertBlock.${element.name}',
        sourceValue: element.name,
        group: ComposerToolGroup.blocks,
        title: element.label,
        symbol: element.icon,
        available: (context) => _elementAvailable(context, element),
        source: (t) => t.insertElement(element),
        rich: null,
      ),
  ],
);

List<ComposerTool> _callouts() => [
  for (final entry in const {
    'Note': Icons.sticky_note_2_outlined,
    'Tip': Icons.lightbulb_outline_rounded,
    'Info': Icons.info_outline_rounded,
    'Warning': Icons.warning_amber_rounded,
    'Danger': Icons.bolt_rounded,
    'Bug': Icons.bug_report_outlined,
    'Example': Icons.science_outlined,
    'Quote': Icons.format_quote_rounded,
    'Abstract': Icons.subject_rounded,
    'Todo': Icons.check_box_outlined,
    'Success': Icons.check_circle_outline_rounded,
    'Question': Icons.help_outline_rounded,
    'Failure': Icons.cancel_outlined,
  }.entries)
    ComposerTool(
      id: 'callout.${entry.key.toLowerCase()}',
      sourceValue: entry.key.toLowerCase(),
      title: (_) => entry.key,
      quickLabel: (s) => '${s.toolPanel_callout} · ${entry.key}',
      symbol: entry.value,
      group: ComposerToolGroup.blocks,
      source: (t) => t.insertCallout(entry.key.toLowerCase()),
      rich: null,
    ),
];

final List<ComposerTool> allComposerTools = List.unmodifiable([
  for (final tool in composerTools) ...[tool, ...tool.children],
]);
final Map<String, ComposerTool> composerToolsById = Map.unmodifiable({
  for (final tool in allComposerTools) tool.id: tool,
});

bool composerToolAvailable(BuildContext context, String id) =>
    composerToolsById[id]?.visible(context) ?? false;

/// 将当前选区段落还原为纯正文：清除标题、列表项，并同步解除全部 QuoteFrame 引用层。
void _convertToPlainParagraph(EditorState state) {
  state.runAtomicEdit(() {
    final sel = state.selection;
    if (sel == null) {
      state.setHeading(null);
      return;
    }
    final blockId = sel.extent.blockId;
    final block = state.textBlockById(blockId);
    if (block == null) {
      state.setHeading(null);
      return;
    }
    if (block.isHeading) {
      state.setHeading(null);
    } else if (block.isListItem) {
      state.toggleList(ordered: block.ordered);
    }
    while (state
            .textBlockById(blockId)
            ?.containers
            .any((f) => f is QuoteFrame) ??
        false) {
      state.toggleQuote();
    }
  });
}
