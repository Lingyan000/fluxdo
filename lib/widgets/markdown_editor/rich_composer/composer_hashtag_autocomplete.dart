import 'dart:async';

import 'package:common_ui/common_ui.dart'
    show UiEmphasisContext, UiShapesContext;
import 'package:flutter/services.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:material_ui/material_ui.dart';

import '../../../services/discourse/discourse_service.dart'
    show HashtagSearchItem;
import '../../../utils/color_utils.dart';
import '../../../utils/font_awesome_helper.dart';
import '../../../utils/tag_icon_list.dart';
import '../../mention/mention_candidate_list.dart';

/// `#` 分类 / 标签自动补全数据源。
typedef HashtagDataSource =
    Future<List<HashtagSearchItem>> Function(String term);

/// 补全浮层锚定布局结果（与宿主光标锚定算法解耦）。
typedef HashtagOverlayAnchor = ({
  double left,
  double? top,
  double? bottom,
  double width,
  double maxHeight,
});

/// `#` 分类 / 标签触发匹配结果。
class HashtagTriggerMatch {
  const HashtagTriggerMatch({required this.start, required this.query});

  /// `#` 字符在当前块文本中的起始偏移。
  final int start;

  /// `#` 后的查询词（不含 `#`，且不含任何空白字符）。
  final String query;
}

const int _maxHashtagQueryLength = 64;
final RegExp _hashtagWhitespaceRe = RegExp(r'[\s\u3000]');
final RegExp _invalidHashtagRefRe = RegExp(r'[\s#]');

/// 从光标前文本匹配 `#` 分类 / 标签自动补全触发片段。
///
/// 触发规则：
/// - 仅在行首或任意空白字符（空格、制表符、换行、全角空格等）后输入 `#`，
///   后接不含空白的查询词时触发（如 `#`、`#dev`、`#分类`）；
/// - 输入空格（例如 `# `）立即返回 null，避免干扰 `# ` 标题输入规则；
/// - 连续 `#`（如 `##`）或词中 `#`（如 `foo#bar`、`https://a.com#x`）不触发；
/// - 组合输入态（[hasComposing]）、行内代码（[inInlineCode]）与链接内（[inLink]）绝不触发。
HashtagTriggerMatch? matchHashtagTrigger(
  String textBeforeCursor, {
  bool hasComposing = false,
  bool inInlineCode = false,
  bool inLink = false,
}) {
  if (hasComposing || inInlineCode || inLink || textBeforeCursor.isEmpty) {
    return null;
  }

  final minScan = textBeforeCursor.length > _maxHashtagQueryLength + 1
      ? textBeforeCursor.length - _maxHashtagQueryLength - 1
      : 0;

  for (var i = textBeforeCursor.length - 1; i >= minScan; i--) {
    final codeUnit = textBeforeCursor.codeUnitAt(i);
    // 任意空白或行内原子占位符立即终止扫描，确保 `# ` 第一时间让路给标题规则。
    if (codeUnit == 0x20 ||
        codeUnit == 0x0A ||
        codeUnit == 0x0D ||
        codeUnit == 0x09 ||
        codeUnit == 0x3000 ||
        codeUnit == 0xFFFC ||
        _hashtagWhitespaceRe.hasMatch(textBeforeCursor[i])) {
      return null;
    }

    if (codeUnit == 0x23 /* # */) {
      // `#` 必须在文本首或紧跟空白之后，避开 `##`、`foo#bar` 与 URL 锚点。
      if (i > 0 && !_hashtagWhitespaceRe.hasMatch(textBeforeCursor[i - 1])) {
        return null;
      }
      return HashtagTriggerMatch(
        start: i,
        query: textBeforeCursor.substring(i + 1),
      );
    }
  }
  return null;
}

/// 构造用于插入语义编辑器的 hashtag 片段文档（节点后自动附带单个空格）。
SemanticNode? buildHashtagSemanticFragment(HashtagSearchItem item) {
  final ref = item.ref.trim();
  if (ref.isEmpty || _invalidHashtagRefRe.hasMatch(ref)) return null;
  final rawHref = item.relativeUrl?.trim();
  final safeHref =
      rawHref != null &&
          rawHref.isNotEmpty &&
          isSafeSemanticUrl(rawHref, allowEmpty: true)
      ? rawHref
      : null;
  return SemanticNode(
    'doc',
    content: [
      SemanticNode(
        'paragraph',
        content: [
          SemanticNode(
            'hashtag',
            attrs: {'ref': ref, 'href': ?safeHref},
          ),
          SemanticNode('text', text: ' '),
        ],
      ),
    ],
  );
}

/// 富文本编辑器 `#` 分类 / 标签自动补全协调器。
///
/// 独立管理触发检测、防抖查询、候选浮层生命周期与键盘 / 软键盘确认逻辑，
/// 避免主编辑器状态文件继续膨胀。
class ComposerHashtagController {
  ComposerHashtagController({
    required this.dataSource,
    required this.overlayAnchor,
    this.session,
    Duration debounce = const Duration(milliseconds: 220),
  }) : _debounceDuration = debounce;

  final HashtagDataSource Function() dataSource;
  final HashtagOverlayAnchor Function(
    BuildContext context, {
    required double menuWidth,
    required double maxHeight,
  })
  overlayAnchor;
  final SemanticEditorSession? Function()? session;
  final Duration _debounceDuration;

  OverlayEntry? _entry;
  Timer? _debounce;
  List<HashtagSearchItem> _candidates = const [];
  int _selectedIndex = 0;
  String? _activeQuery;
  String? _activeBlockId;
  int? _activeStart;
  (String, int, String)? _dismissedSession;
  int _requestToken = 0;
  bool _disposed = false;

  /// 当前候选浮层是否可见。
  bool get isShowing => _entry != null;

  /// 当前候选列表（只读，便于测试检查）。
  List<HashtagSearchItem> get candidates => _candidates;

  /// 当前键盘高亮索引。
  int get selectedIndex => _selectedIndex;

  /// 光标变化时通知浮层按最新锚点重算位置。
  void markNeedsBuild() {
    if (_disposed) return;
    _entry?.markNeedsBuild();
  }

  /// 文档或选区变更时检测 `#` 触发并按防抖拉取候选。
  void update(BuildContext context, EditorState? editor) {
    if (_disposed || editor == null) {
      dismiss();
      return;
    }
    if (editor.hasComposing) {
      dismiss();
      return;
    }
    final sel = editor.selection;
    if (sel == null || !sel.isCollapsed) {
      dismiss();
      return;
    }
    final rawBlock = editor.textBlockById(sel.extent.blockId);
    if (rawBlock == null) {
      dismiss();
      return;
    }
    final block = editor.displayBlockFor(rawBlock);
    final caret = sel.extent.offset.clamp(0, block.content.length);
    final foldedCaret = editor
        .toFoldedPosition(sel.extent)
        .offset
        .clamp(0, rawBlock.content.length);
    final inInlineCode =
        editor.effectiveMarksAtCaret().contains(MarkKind.inlineCode) ||
        block.content.marksAt(caret).contains(MarkKind.inlineCode);
    final inLink =
        rawBlock.content.linkRangeAt(foldedCaret) != null ||
        block.content.linkRangeAt(caret) != null;
    final before = block.content.text.substring(0, caret);
    final match = matchHashtagTrigger(
      before,
      hasComposing: editor.hasComposing,
      inInlineCode: inInlineCode,
      inLink: inLink,
    );
    if (match == null) {
      _dismissedSession = null;
      dismiss();
      return;
    }

    if (_dismissedSession == (block.id, match.start, match.query)) {
      return;
    }
    _dismissedSession = null;

    final sameQuery =
        _activeBlockId == block.id &&
        _activeStart == match.start &&
        _activeQuery == match.query;
    _activeBlockId = block.id;
    _activeStart = match.start;
    if (sameQuery && (_entry != null || _debounce?.isActive == true)) {
      return;
    }
    _activeQuery = match.query;
    _debounce?.cancel();

    final query = match.query;
    final blockId = block.id;
    final start = match.start;
    final token = ++_requestToken;
    _debounce = Timer(_debounceDuration, () async {
      if (_disposed || !context.mounted) return;
      try {
        final items = await dataSource()(query);
        if (_disposed ||
            !context.mounted ||
            token != _requestToken ||
            _activeQuery != query ||
            _activeBlockId != blockId ||
            _activeStart != start) {
          return;
        }
        _candidates = List<HashtagSearchItem>.unmodifiable(items);
        _selectedIndex = 0;
        if (_candidates.isEmpty) {
          _removeOverlay();
        } else {
          _showOverlay(context, editor);
        }
      } catch (_) {
        if (token == _requestToken) {
          _removeOverlay();
        }
      }
    });
  }

  /// 硬件键盘导航：`↑`/`↓` 切换高亮、`Enter`/`Tab` 确认插入、`Esc` 关闭浮层。
  bool handleKeyEvent(KeyEvent event, EditorState? editor) {
    if (!isShowing || _candidates.isEmpty) return false;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final count = _candidates.length;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _selectedIndex = (_selectedIndex + 1) % count;
        _entry?.markNeedsBuild();
        return true;
      case LogicalKeyboardKey.arrowUp:
        _selectedIndex = (_selectedIndex - 1 + count) % count;
        _entry?.markNeedsBuild();
        return true;
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.tab:
        if (editor != null) {
          commitCandidate(
            editor,
            _candidates[_selectedIndex.clamp(0, count - 1)],
          );
        }
        return true;
      case LogicalKeyboardKey.escape:
        _dismissByUser();
        return true;
      default:
        return false;
    }
  }

  /// 移动端软键盘回车确认当前高亮候选。
  bool handleImeNewline(EditorState? editor) {
    if (!isShowing || _candidates.isEmpty || editor == null) return false;
    final count = _candidates.length;
    commitCandidate(editor, _candidates[_selectedIndex.clamp(0, count - 1)]);
    return true;
  }

  /// 选中候选并将 `#query` 替换为 `#ref `（语义会话下同步插入 hashtag 节点渲染）。
  void commitCandidate(EditorState editor, HashtagSearchItem item) {
    final sel = editor.selection;
    if (sel == null) {
      dismiss();
      return;
    }
    final rawBlock = editor.textBlockById(sel.extent.blockId);
    if (rawBlock == null) {
      dismiss();
      return;
    }
    final block = editor.displayBlockFor(rawBlock);
    final caret = sel.extent.offset.clamp(0, block.content.length);
    final before = block.content.text.substring(0, caret);
    final match = matchHashtagTrigger(before);
    if (match == null) {
      dismiss();
      return;
    }

    final replaceSelection = EditorSelection(
      base: EditorPosition(blockId: block.id, offset: match.start),
      extent: EditorPosition(blockId: block.id, offset: caret),
    );
    final activeSession = session?.call();
    final fragment = activeSession != null
        ? buildHashtagSemanticFragment(item)
        : null;
    var insertedViaSession = false;
    if (activeSession != null && fragment != null) {
      try {
        activeSession.insertFragmentAtSelection(
          fragment,
          selection: replaceSelection,
        );
        insertedViaSession = true;
      } catch (_) {
        insertedViaSession = false;
      }
    }
    if (!insertedViaSession) {
      editor.runAtomicEdit(() {
        editor.updateSelection(replaceSelection);
        editor.deleteSelection();
        editor.insertText('#${item.ref} ');
      });
    }
    _dismissedSession = null;
    dismiss();
  }

  void _dismissByUser() {
    if (_activeBlockId != null &&
        _activeStart != null &&
        _activeQuery != null) {
      _dismissedSession = (_activeBlockId!, _activeStart!, _activeQuery!);
    }
    dismiss();
  }

  /// 收起候选浮层并重置会话状态。
  void dismiss() {
    _requestToken++;
    _debounce?.cancel();
    _debounce = null;
    _activeQuery = null;
    _activeBlockId = null;
    _activeStart = null;
    _selectedIndex = 0;
    _candidates = const [];
    _removeOverlay();
  }

  /// 释放定时器与浮层资源。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    dismiss();
  }

  void _showOverlay(BuildContext context, EditorState editor) {
    if (_disposed || !context.mounted) return;
    if (_entry != null) {
      _entry!.markNeedsBuild();
      return;
    }
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    final entry = OverlayEntry(
      builder: (overlayContext) {
        final anchor = overlayAnchor(
          overlayContext,
          menuWidth: 272,
          maxHeight: 236,
        );
        return Positioned(
          left: anchor.left,
          top: anchor.top,
          bottom: anchor.bottom,
          width: anchor.width,
          child: TextFieldTapRegion(
            child: HashtagCandidatePanel(
              maxHeight: anchor.maxHeight,
              candidates: _candidates,
              selectedIndex: _selectedIndex,
              onSelect: (item) => commitCandidate(editor, item),
            ),
          ),
        );
      },
    );
    _entry = entry;
    overlay.insert(entry);
  }

  void _removeOverlay() {
    final entry = _entry;
    _entry = null;
    if (entry != null) {
      entry.remove();
      entry.dispose();
    }
  }
}

/// `#` 分类 / 标签自动补全候选浮层容器。
class HashtagCandidatePanel extends StatelessWidget {
  const HashtagCandidatePanel({
    super.key,
    required this.maxHeight,
    required this.candidates,
    required this.selectedIndex,
    required this.onSelect,
  });

  final double maxHeight;
  final List<HashtagSearchItem> candidates;
  final int selectedIndex;
  final ValueChanged<HashtagSearchItem> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: ShapeDecoration(
        color: scheme.surfaceContainerLow,
        shadows: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: MentionCandidateList(
            selectedIndex: selectedIndex,
            padding: const EdgeInsets.all(4),
            children: [
              for (final (index, item) in candidates.indexed)
                HashtagCandidateRow(
                  item: item,
                  selected: index == selectedIndex,
                  onTap: () => onSelect(item),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// `#` 分类 / 标签单条候选行：展示分类色标或标签图标、名称、引用 slug 与可选计数。
class HashtagCandidateRow extends StatelessWidget {
  const HashtagCandidateRow({
    super.key,
    required this.item,
    required this.onTap,
    this.selected = false,
  });

  final HashtagSearchItem item;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final showRefSubtitle = item.ref.isNotEmpty && item.ref != item.text;
    final compactDesc = item.description
        ?.replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final subtitle = showRefSubtitle
        ? '#${item.ref}'
        : (compactDesc != null && compactDesc.isNotEmpty ? compactDesc : null);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      child: Material(
        color: selected
            ? context.emphasis.selected.withValues(alpha: 0.12)
            : Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                _HashtagLeadingBadge(item: item),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        item.text,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle,
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                if (item.secondaryText != null &&
                    item.secondaryText!.trim().isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(
                    item.secondaryText!.trim(),
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HashtagLeadingBadge extends StatelessWidget {
  const _HashtagLeadingBadge({required this.item});

  final HashtagSearchItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (item.isCategory) {
      if (item.colors.isNotEmpty) {
        final primaryColor = ColorUtils.category(item.colors.last, theme);
        final parentColor = item.colors.length >= 2
            ? ColorUtils.category(item.colors.first, theme)
            : null;
        return SizedBox(
          width: 20,
          height: 20,
          child: Center(
            child: ClipRRect(
              borderRadius: context.shapes.borderRadius(3),
              child: SizedBox(
                width: 12,
                height: 12,
                child: parentColor != null
                    ? Row(
                        children: [
                          Expanded(child: ColoredBox(color: parentColor)),
                          Expanded(child: ColoredBox(color: primaryColor)),
                        ],
                      )
                    : ColoredBox(color: primaryColor),
              ),
            ),
          ),
        );
      }
      final customIcon = item.icon != null && item.icon != 'square-full'
          ? FontAwesomeHelper.getIcon(item.icon)
          : null;
      return SizedBox(
        width: 20,
        height: 20,
        child: Center(
          child: customIcon != null
              ? FaIcon(customIcon, size: 13, color: scheme.onSurfaceVariant)
              : Icon(
                  Icons.folder_outlined,
                  size: 15,
                  color: scheme.onSurfaceVariant,
                ),
        ),
      );
    }

    if (item.isTag) {
      final tagInfo = TagIconList.get(item.slug);
      final faIcon =
          tagInfo?.icon ??
          (item.icon != null && item.icon != 'square-full'
              ? FontAwesomeHelper.getIcon(item.icon)
              : null);
      final iconColor = tagInfo != null
          ? ColorUtils.themed(tagInfo.color, theme)
          : scheme.onSurfaceVariant;
      return SizedBox(
        width: 20,
        height: 20,
        child: Center(
          child: faIcon != null
              ? FaIcon(faIcon, size: 13, color: iconColor)
              : Icon(
                  Icons.local_offer_outlined,
                  size: 15,
                  color: scheme.onSurfaceVariant,
                ),
        ),
      );
    }

    final fallbackIcon = item.icon != null && item.icon != 'square-full'
        ? FontAwesomeHelper.getIcon(item.icon)
        : null;
    return SizedBox(
      width: 20,
      height: 20,
      child: Center(
        child: fallbackIcon != null
            ? FaIcon(fallbackIcon, size: 13, color: scheme.onSurfaceVariant)
            : Icon(Icons.tag_rounded, size: 15, color: scheme.onSurfaceVariant),
      ),
    );
  }
}
