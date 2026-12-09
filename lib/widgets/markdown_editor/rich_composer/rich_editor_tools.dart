/// 富文本编辑器工具注册表。
///
/// **为什么要单独一份**：源码模式的 `editorTools` 全部作用于
/// `MarkdownToolbarState`（往 controller.text 里塞 markdown 字面量），
/// 富文本必须调 [EditorState] 命令（改文档模型）。两者动作签名不兼容，
/// 但**机制**要一致 —— 都靠一张注册表驱动「工具栏外显 + 更多面板网格 +
/// pin 自定义」，这样两种模式的用户心智才是同一套。
///
/// 与源码注册表的对应关系：id 尽量沿用（bold/italic/link…），使得
/// [composerShortcutHint] 的快捷键标注、以及未来两边共享 pin 偏好成为
/// 可能。富文本独有的（行内剧透）用新 id。
library;

export '../../../constants/composer_tool_defaults.dart'
    show kDefaultRichVisibleTools;

import 'package:material_ui/material_ui.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../../../l10n/s.dart';
import '../ai_content_block.dart';

const kRichAiContentToolId = 'insert:ai content';

/// 旧版分别固定的 AI 类型与旧版独立标题（heading1..heading3）合并到统一入口，
/// 保留首次出现的位置。
List<String> normalizeRichToolbarTools(List<String> ids) {
  final aliases = {
    for (final block in AiContentBlock.values)
      'insert:ai ${block.name}': kRichAiContentToolId,
    'heading1': 'heading',
    'heading2': 'heading',
    'heading3': 'heading',
  };
  return ids.map((id) => aliases[id] ?? id).toSet().toList();
}

/// 富文本工具的执行上下文：命令目标 + 需要宿主配合的动作。
class RichToolContext {
  const RichToolContext({
    required this.state,
    required this.onInsertLink,
    required this.onPickImage,
    required this.onToggleInlineSpoiler,
    required this.onSetHeading,
  });

  final EditorState state;

  /// 插入链接（要弹对话框，宿主实现）
  final VoidCallback onInsertLink;

  /// 上传图片（要走文件选择 + 上传链路，宿主实现）
  final VoidCallback onPickImage;

  /// 行内剧透（无选区时要插占位并整选，逻辑在宿主）
  final VoidCallback onToggleInlineSpoiler;

  /// 设置标题级别（null = 正文，1..6 = H1..H6）
  final ValueChanged<int?> onSetHeading;
}

/// 富文本二级菜单工具的子选项（如统一标题菜单的 正文 + H1–H6）。
class RichEditorToolOption {
  const RichEditorToolOption({
    required this.id,
    required this.label,
    required this.run,
    this.glyph,
    this.searchText = '',
    this.isActive,
  });

  final String id;
  final String label;
  final String? glyph;
  final String searchText;
  final void Function(RichToolContext ctx) run;
  final bool Function(RichToolSnapshot snap)? isActive;
}

/// 一个富文本工具。
class RichEditorTool {
  const RichEditorTool({
    required this.id,
    required this.icon,
    String? label,
    String Function()? labelBuilder,
    required this.run,
    this.iconLabel,
    this.iconLabelBuilder,
    this.isActive,
    this.isEnabled,
    this.menuOptions,
  }) : assert(label != null || labelBuilder != null),
       _label = label,
       _labelBuilder = labelBuilder;

  /// 稳定 id，用于 pin 偏好存储与快捷键查表。
  final String id;

  final FaIconData icon;

  /// 静态紧凑文字字形。
  final String? iconLabel;

  /// 按当前光标快照动态计算的紧凑字形（如标题按钮显示 H1..H6）。
  final String? Function(RichToolSnapshot snap)? iconLabelBuilder;

  final String? _label;
  final String Function()? _labelBuilder;

  /// 工具显示名称（支持静态文案或延迟读取本地化文案）。
  String get label => _labelBuilder?.call() ?? _label!;

  /// 执行动作（带 [menuOptions] 的工具可为空实现）。
  final void Function(RichToolContext ctx) run;

  /// 当前是否处于激活态（如光标处已是粗体）。null = 无激活概念。
  final bool Function(RichToolSnapshot snap)? isActive;

  /// 当前是否可执行（如列表缩进仅在列表项中可用）。null = 始终可用。
  final bool Function(RichToolSnapshot snap)? isEnabled;

  /// 二级菜单选项（如统一标题：正文 + H1–H6）。
  final List<RichEditorToolOption> Function()? menuOptions;

  bool get hasMenu => menuOptions != null;
}

/// 光标处的状态快照，驱动工具激活态显示。
///
/// 用不可变快照而不是直接读 [EditorState]，是为了让工具栏能做「签名相等
/// 则跳过重建」的优化（纯打字时签名不变，零重建）。
class RichToolSnapshot {
  const RichToolSnapshot({
    required this.marks,
    required this.headingLevel,
    required this.isListItem,
    required this.ordered,
    required this.inQuote,
  });

  final Set<MarkKind> marks;
  final int headingLevel;
  final bool isListItem;
  final bool ordered;
  final bool inQuote;

  bool has(MarkKind k) => marks.contains(k);
}

/// 单块与跨块选区只有完整覆盖才高亮；折叠光标沿用内核的 pending marks。
///
/// 在 IR 活跃块下，[EditorState.normalizedSelection] 处于源坐标系，须先经
/// [EditorState.toFoldedPosition] 折算回 L1 折叠坐标系后再对照权威 `marks` 判定。
Set<MarkKind> richToolbarMarks(EditorState state) {
  if (state.selection?.isCollapsed != false) {
    return state.effectiveMarksAtCaret();
  }
  final range = state.normalizedSelection();
  if (range == null) return const {};
  final foldedStart = state.toFoldedPosition(range.$1);
  final foldedEnd = state.toFoldedPosition(range.$2);
  final fromIdx = state.indexOfBlock(foldedStart.blockId);
  final toIdx = state.indexOfBlock(foldedEnd.blockId);
  if (fromIdx < 0 || toIdx < 0) return const {};
  final spans = <(EditableTextContent content, int start, int end)>[];
  for (var i = fromIdx; i <= toIdx; i++) {
    final block = state.blocks[i];
    if (block is! TextBlock) continue;
    final start = i == fromIdx
        ? foldedStart.offset.clamp(0, block.content.length)
        : 0;
    final end = i == toIdx
        ? foldedEnd.offset.clamp(0, block.content.length)
        : block.content.length;
    if (start < end) spans.add((block.content, start, end));
  }
  if (spans.isEmpty) return const {};
  return {
    for (final kind in MarkKind.values)
      if (kind != MarkKind.link &&
          spans.every((s) => s.$1.isRangeFullyMarked(s.$2, s.$3, kind)))
        kind,
  };
}

List<RichEditorToolOption> _buildHeadingOptions() => [
      RichEditorToolOption(
        id: 'paragraph',
        glyph: 'T',
        label: S.current.toolbar_paragraph,
        searchText: 'paragraph text 正文 段落',
        run: (c) => c.onSetHeading(null),
        isActive: (s) => s.headingLevel == 0,
      ),
      for (final level in const [1, 2, 3, 4, 5, 6])
        RichEditorToolOption(
          id: 'heading$level',
          glyph: 'H$level',
          label: switch (level) {
            1 => S.current.toolbar_h1,
            2 => S.current.toolbar_h2,
            3 => S.current.toolbar_h3,
            4 => S.current.toolbar_h4,
            5 => S.current.toolbar_h5,
            _ => S.current.toolbar_h6,
          },
          searchText: 'h$level heading$level 标题$level 标题 $level',
          run: (c) => c.onSetHeading(level),
          isActive: (s) => s.headingLevel == level,
        ),
    ];

/// 全部富文本工具（顺序 = 工具栏外显与面板网格的展示顺序）。
final List<RichEditorTool> richEditorTools = [
  RichEditorTool(
    id: 'bold',
    icon: FontAwesomeIcons.bold,
    label: '粗体',
    run: (c) => c.state.toggleMark(MarkKind.strong),
    isActive: (s) => s.has(MarkKind.strong),
  ),
  RichEditorTool(
    id: 'italic',
    icon: FontAwesomeIcons.italic,
    label: '斜体',
    run: (c) => c.state.toggleMark(MarkKind.em),
    isActive: (s) => s.has(MarkKind.em),
  ),
  RichEditorTool(
    id: 'strikethrough',
    icon: FontAwesomeIcons.strikethrough,
    label: '删除线',
    run: (c) => c.state.toggleMark(MarkKind.lineThrough),
    isActive: (s) => s.has(MarkKind.lineThrough),
  ),
  RichEditorTool(
    id: 'inlineCode',
    icon: FontAwesomeIcons.code,
    label: '行内代码',
    run: (c) => c.state.toggleMark(MarkKind.inlineCode),
    isActive: (s) => s.has(MarkKind.inlineCode),
  ),
  RichEditorTool(
    id: 'spoilerInline',
    icon: FontAwesomeIcons.eyeSlash,
    label: '行内剧透',
    run: (c) => c.onToggleInlineSpoiler(),
    isActive: (s) => s.has(MarkKind.spoilerInline),
  ),
  RichEditorTool(
    id: 'clearFormatting',
    icon: FontAwesomeIcons.eraser,
    labelBuilder: () => S.current.toolbar_clearFormatting,
    run: (c) => c.state.clearFormatting(),
  ),
  RichEditorTool(
    id: 'heading',
    icon: FontAwesomeIcons.heading,
    iconLabelBuilder: (s) => s.headingLevel > 0 ? 'H${s.headingLevel}' : null,
    label: '标题',
    run: (_) {},
    isActive: (s) => s.headingLevel > 0,
    menuOptions: _buildHeadingOptions,
  ),
  RichEditorTool(
    id: 'bulletList',
    icon: FontAwesomeIcons.listUl,
    label: '无序列表',
    run: (c) => c.state.toggleList(ordered: false),
    isActive: (s) => s.isListItem && !s.ordered,
  ),
  RichEditorTool(
    id: 'numberedList',
    icon: FontAwesomeIcons.listOl,
    label: '有序列表',
    run: (c) => c.state.toggleList(ordered: true),
    isActive: (s) => s.isListItem && s.ordered,
  ),
  RichEditorTool(
    id: 'indentList',
    icon: FontAwesomeIcons.indent,
    label: '增加缩进',
    run: (c) => c.state.indentListItem(),
    isEnabled: (s) => s.isListItem,
  ),
  RichEditorTool(
    id: 'outdentList',
    icon: FontAwesomeIcons.outdent,
    label: '减少缩进',
    run: (c) => c.state.outdentListItem(),
    isEnabled: (s) => s.isListItem,
  ),
  RichEditorTool(
    id: 'quote',
    icon: FontAwesomeIcons.quoteRight,
    label: '引用',
    run: (c) => c.state.toggleQuote(),
    isActive: (s) => s.inQuote,
  ),
  RichEditorTool(
    id: 'link',
    icon: FontAwesomeIcons.link,
    label: '插入链接',
    run: (c) => c.onInsertLink(),
  ),
  RichEditorTool(
    id: 'image',
    icon: FontAwesomeIcons.image,
    label: '上传图片',
    run: (c) => c.onPickImage(),
  ),
];

/// 按用户保存的顺序解析固定工具，忽略未知或已移除的 id。
List<RichEditorTool> resolveVisibleRichTools(List<String> ids) {
  final byId = {for (final tool in richEditorTools) tool.id: tool};
  return [
    for (final id in ids.toSet())
      if (byId[id] != null) byId[id]!,
  ];
}
