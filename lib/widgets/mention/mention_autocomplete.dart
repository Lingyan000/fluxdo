import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../models/mention_user.dart';
import '../../constants.dart';
import '../common/smart_avatar.dart';
import '../../../../../l10n/s.dart';
import 'mention_candidate_list.dart';

/// 搜索用户的数据源类型
typedef MentionDataSource = Future<MentionSearchResult> Function(String term);

/// `@` 提及触发匹配结果
class MentionTriggerMatch {
  const MentionTriggerMatch({
    required this.start,
    required this.query,
    this.trailingSpace = false,
  });

  /// `@` 在文本中的起始偏移
  final int start;

  /// `@` 后的查询词（不含 `@`）
  final String query;

  /// 查询词是否以单个空格结尾（用于支持含空格昵称搜索）
  final bool trailingSpace;
}

/// 允许紧邻在 `@` 之前的前置边界字符（空白、英文/中文开括号及常见分隔标点）
final RegExp _mentionAllowedPrecedingRe = RegExp(
  r'[\s(\[{+（【「『《，。、；：！？,;:!?]',
);

/// `@` 查询词最大扫描长度
const int _maxMentionQueryLength = 40;

/// 从光标前文本匹配 `@` 提及触发片段（对齐 Discourse `d-autocomplete` 规则）：
/// - 支持任意 Unicode 字符（用户名、中文昵称等），不局限于 ASCII；
/// - 校验 `@` 前置边界，避免邮箱（如 `a@b.com`）误触发；
/// - 当 [allowSingleSpace] 为 `true` 时允许查询词包含最多 1 个普通空格（用于搜索
///   含空格昵称如 `John Doe`），遇连续空格、换行、制表符或内联原子占位符退出。
MentionTriggerMatch? matchMentionTrigger(
  String textBeforeCursor, {
  bool allowSingleSpace = false,
}) {
  if (textBeforeCursor.isEmpty) return null;

  var spaceCount = 0;
  final minScan = textBeforeCursor.length > _maxMentionQueryLength + 1
      ? textBeforeCursor.length - _maxMentionQueryLength - 1
      : 0;

  for (var i = textBeforeCursor.length - 1; i >= minScan; i--) {
    final codeUnit = textBeforeCursor.codeUnitAt(i);
    // 换行、回车、制表符、行内原子占位符立即终止扫描
    if (codeUnit == 0x0A ||
        codeUnit == 0x0D ||
        codeUnit == 0x09 ||
        codeUnit == 0xFFFC) {
      return null;
    }

    if (codeUnit == 0x20) {
      if (!allowSingleSpace) return null;
      spaceCount++;
      if (spaceCount > 1) return null;
      continue;
    }

    if (codeUnit == 0x40 /* @ */) {
      if (i > 0) {
        final prevChar = textBeforeCursor[i - 1];
        if (!_mentionAllowedPrecedingRe.hasMatch(prevChar)) {
          return null;
        }
      }
      final query = textBeforeCursor.substring(i + 1);
      // `@ ` 紧跟空格不触发
      if (query.startsWith(' ')) return null;
      return MentionTriggerMatch(
        start: i,
        query: query,
        trailingSpace: query.endsWith(' '),
      );
    }
  }
  return null;
}

/// 用户提及自动补全组件
///
/// 监听文本输入中的 @ 符号触发自动补全搜索
/// 通过 [dataSource] 回调获取数据，实现与 API 层解耦
class MentionAutocomplete extends StatefulWidget {
  /// 关联的文本控制器
  final TextEditingController controller;

  /// 焦点节点（用于定位和取消）
  final FocusNode? focusNode;

  /// 数据源（由外部注入，解耦 API 调用）
  final MentionDataSource dataSource;

  /// 选中后的回调（返回完整用户名）
  final ValueChanged<String>? onMentionInserted;

  /// 子组件（通常是输入框）
  final Widget child;

  /// 防抖延迟（毫秒）
  final int debounceMs;

  const MentionAutocomplete({
    super.key,
    required this.controller,
    required this.dataSource,
    required this.child,
    this.focusNode,
    this.onMentionInserted,
    this.debounceMs = 300,
  });

  @override
  State<MentionAutocomplete> createState() => _MentionAutocompleteState();
}

class _MentionAutocompleteState extends State<MentionAutocomplete> {
  OverlayEntry? _overlayEntry;
  final LayerLink _layerLink = LayerLink();

  List<MentionItem> _results = [];
  bool _isLoading = false;
  int _selectedIndex = 0;
  String _currentSearchTerm = '';

  Timer? _debounceTimer;

  // @ 触发的起始位置
  int? _mentionStartIndex;

  // 已触发 @ 会话并刚敲下单个空格时保留的 @ 位置（用于继续输入含空格的昵称）
  int? _pendingSpaceStart;

  // 记录上次的文本，用于判断是否真的有变化
  String _lastText = '';

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
    widget.focusNode?.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    widget.focusNode?.removeListener(_onFocusChanged);
    _debounceTimer?.cancel();
    _removeOverlay(rebuild: false);
    super.dispose();
  }

  void _onFocusChanged() {
    if (widget.focusNode?.hasFocus != true) {
      _removeOverlay();
    }
  }

  void _onTextChanged() {
    final text = widget.controller.text;
    final selection = widget.controller.selection;

    // 1. 检查光标位置 (即使文本没变，光标移出范围也应关闭)
    final activeStart = _mentionStartIndex ?? _pendingSpaceStart;
    if (activeStart != null) {
      if (!selection.isValid || selection.baseOffset <= activeStart) {
        _removeOverlay();
        return;
      }
    }

    // 2. 避免重复搜索
    if (text == _lastText) {
      return;
    }
    _lastText = text;

    if (!selection.isValid || !selection.isCollapsed) {
      _removeOverlay();
      return;
    }

    final cursorPos = selection.baseOffset;
    if (cursorPos == 0) {
      _removeOverlay();
      return;
    }

    // 查找光标前的 @ 符号（支持昵称 Unicode 与会话内单个空格）
    final textBeforeCursor = text.substring(0, cursorPos);
    final allowSingleSpace =
        _mentionStartIndex != null || _pendingSpaceStart != null;
    final match = matchMentionTrigger(
      textBeforeCursor,
      allowSingleSpace: allowSingleSpace,
    );

    if (match == null) {
      _removeOverlay();
      return;
    }

    final sameSession =
        match.start == _mentionStartIndex || match.start == _pendingSpaceStart;
    if (match.trailingSpace) {
      if (sameSession) {
        // 敲下单个空格时先收起弹窗，保留 @ 起点以待继续输入含空格昵称
        _hideOverlayKeepingPendingSpace(match.start);
      } else {
        _removeOverlay();
      }
      return;
    }

    if (match.query.contains(' ') && !sameSession) {
      _removeOverlay();
      return;
    }

    _mentionStartIndex = match.start;
    _pendingSpaceStart = null;
    final searchTerm = match.query;
    _currentSearchTerm = searchTerm;

    // 防抖搜索（空字符串也会触发请求，与官方行为一致）
    _debounceTimer?.cancel();
    _debounceTimer = Timer(Duration(milliseconds: widget.debounceMs), () {
      if (mounted) _performSearch(searchTerm);
    });
  }

  Future<void> _performSearch(String term) async {
    if (!mounted) return;

    setState(() => _isLoading = true);
    _showOverlay();

    try {
      final result = await widget.dataSource(term);
      if (!mounted || _mentionStartIndex == null || _currentSearchTerm != term) {
        return;
      }

      setState(() {
        _results = result.items;
        _isLoading = false;
        _selectedIndex = 0;
      });

      _updateOverlay();
    } catch (e) {
      if (!mounted || _mentionStartIndex == null || _currentSearchTerm != term) {
        return;
      }
      setState(() {
        _results = [];
        _isLoading = false;
      });
      _updateOverlay();
    }
  }

  void _showOverlay() {
    if (_overlayEntry != null) return;

    _overlayEntry = OverlayEntry(builder: _buildOverlay);
    Overlay.of(context).insert(_overlayEntry!);
  }

  void _updateOverlay() {
    _overlayEntry?.markNeedsBuild();
  }

  void _hideOverlayKeepingPendingSpace(int atIndex) {
    _debounceTimer?.cancel();
    final hadOverlay = _overlayEntry != null;
    _overlayEntry?.remove();
    _overlayEntry?.dispose();
    _overlayEntry = null;
    _results = [];
    _mentionStartIndex = null;
    _pendingSpaceStart = atIndex;
    _currentSearchTerm = '';
    if (hadOverlay) setState(() {});
  }

  void _removeOverlay({bool rebuild = true}) {
    _debounceTimer?.cancel();
    final hadOverlay = _overlayEntry != null;
    _overlayEntry?.remove();
    _overlayEntry?.dispose();
    _overlayEntry = null;
    _results = [];
    _mentionStartIndex = null;
    _pendingSpaceStart = null;
    _currentSearchTerm = '';
    if (hadOverlay && rebuild) setState(() {});
  }

  void _selectItem(MentionItem item) {
    if (_mentionStartIndex == null) return;

    final text = widget.controller.text;
    final selection = widget.controller.selection;
    final cursorPos = selection.isValid ? selection.baseOffset : text.length;

    // 替换 @xxx 为 @username + 空格
    final mentionText = '@${item.mentionName} ';
    final newText = text.replaceRange(
      _mentionStartIndex!,
      cursorPos,
      mentionText,
    );
    final newCursorPos = _mentionStartIndex! + mentionText.length;

    widget.controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: newCursorPos),
    );

    widget.onMentionInserted?.call(item.mentionName);
    _removeOverlay();
  }

  void _moveSelection(int delta) {
    if (_overlayEntry == null || _results.isEmpty) return;
    setState(() => _selectedIndex = (_selectedIndex + delta) % _results.length);
    _updateOverlay();
  }

  void _selectCurrentItem() {
    if (_overlayEntry == null || _results.isEmpty) return;
    _selectItem(_results[_selectedIndex]);
  }

  Widget _buildOverlay(BuildContext context) {
    final theme = FluxTheme.of(context);

    // 计算显示位置
    var showAbove = false; // 默认向下
    double anchorY = 0; // 锚点 Y 坐标（相对于组件顶部）
    double effectiveMaxHeight = 250.0; // 默认最大高度

    final renderBox = this.context.findRenderObject() as RenderBox?;
    if (renderBox != null) {
      final pos = renderBox.localToGlobal(Offset.zero);
      final size = renderBox.size;
      final mediaQuery = MediaQuery.of(context);
      final screenHeight = mediaQuery.size.height;
      final keyboardHeight = mediaQuery.viewInsets.bottom;
      final padding = mediaQuery.padding;

      // 1. 估算光标位置
      double cursorY = 0;
      double lineHeight = 20; // 默认行高

      final text = widget.controller.text;
      final selection = widget.controller.selection;

      if (selection.isValid) {
        // 使用 bodyLarge 估算 (Material 3 TextField 默认样式)
        // 减去水平 padding (假设左右各 12)
        final maxWidth = size.width - 24;
        final style =
            theme.textTheme.bodyLarge?.copyWith(fontSize: 16) ??
            const TextStyle(fontSize: 16);

        final painter = TextPainter(
          text: TextSpan(text: text, style: style),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: null,
        );

        painter.layout(maxWidth: maxWidth > 0 ? maxWidth : size.width);

        // 获取光标位置
        final caretOffset = painter.getOffsetForCaret(
          selection.base,
          Rect.zero,
        );
        cursorY = caretOffset.dy;
        lineHeight = painter.preferredLineHeight;
        painter.dispose();
      }

      // 添加垂直 padding 偏移
      const verticalPadding = 12.0;
      cursorY += verticalPadding;

      // 2. 限制在组件可视范围内
      final clampedCursorTop = cursorY.clamp(0.0, size.height);
      final clampedCursorBottom = (cursorY + lineHeight).clamp(
        0.0,
        size.height,
      );

      // 3. 计算可用空间
      const menuHeight = 220.0; // 稍微调小阈值 (因列表项变小了)

      final globalBottomY = pos.dy + clampedCursorBottom;
      final spaceBelow =
          screenHeight - keyboardHeight - padding.bottom - globalBottomY;

      final globalTopY = pos.dy + clampedCursorTop;
      final spaceAbove = globalTopY - padding.top - FluxPageBar.standardHeight;

      final isBottomHalf = (pos.dy + size.height / 2) > (screenHeight / 2);

      // 4. 决策方向
      // 策略优化：如果位于屏幕下半部分，且上方空间充足，优先显示在上方
      // 这可以有效解决键盘高度检测延迟或为0时，弹窗被遮挡的问题
      if (isBottomHalf && spaceAbove >= menuHeight) {
        showAbove = true;
        anchorY = clampedCursorTop;
      } else if (spaceBelow >= menuHeight) {
        showAbove = false;
        anchorY = clampedCursorBottom;
      } else if (spaceAbove >= menuHeight) {
        // 下半部分空间不够，但上半部分不在优先也不够？不对，如果 enters here, means !isBottomHalf or spaceAbove < menuHeight
        // Wait, logic:
        // If isBottomHalf && spaceAbove OK -> Up.
        // Else if spaceBelow OK -> Down.
        // Else if spaceAbove OK -> Up. (This catches TopHalf where Below is bad but Above is OK).
        showAbove = true;
        anchorY = clampedCursorTop;
      } else {
        // 空间都不够时，选择空间大的一侧
        showAbove = spaceAbove > spaceBelow;
        anchorY = showAbove ? clampedCursorTop : clampedCursorBottom;
      }

      // 计算实际可用高度
      final availableHeight = showAbove ? spaceAbove : spaceBelow;
      effectiveMaxHeight = (availableHeight - 4).clamp(0.0, 250.0);

      return Positioned(
        width: 280,
        child: CompositedTransformFollower(
          link: _layerLink,
          showWhenUnlinked: false,
          offset: Offset(0, anchorY + (showAbove ? -4 : 4)), // 根据光标位置偏移
          followerAnchor: showAbove ? Alignment.bottomLeft : Alignment.topLeft,
          targetAnchor: Alignment.topLeft,
          // 桌面端 TextField 默认"点击区域外即失焦":点弹窗的瞬间输入框
          // 失焦 → overlay 被移除 → 点击落空。把弹窗并入 EditableText 的
          // TapRegion 分组,点选就不再触发失焦。
          child: TapRegion(
            groupId: EditableText,
            child: Container(
              decoration: ShapeDecoration(
                color: theme.colorScheme.surfaceContainerHigh,
                shadows: [
                  BoxShadow(
                    color: FluxSwatches.black.withValues(alpha: 0.15),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(8),
                ),
              ),
              child: FluxSurface(
                color: FluxSwatches.transparent,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: effectiveMaxHeight),
                  child: _buildContent(theme),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return const SizedBox.shrink(); // Fallback if renderBox is null
  }

  Widget _buildContent(FluxThemeData theme) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 顶部 Loading 条 (保留旧数据时显示)
        if (_isLoading)
          FluxLinearProgress(
            trackColor: FluxSwatches.transparent,
            color: theme.colorScheme.primary,
          ),

        if (_results.isEmpty && !_isLoading)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              _currentSearchTerm.isEmpty
                  ? S.current.mention_searchHint
                  : S.current.mention_noUserFound,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          )
        else if (_results.isNotEmpty)
          Flexible(
            child: ClipRSuperellipse(
              borderRadius: context.shapes.borderRadius(8),
              child: MentionCandidateList(
                selectedIndex: _selectedIndex,
                children: [
                  for (final (index, item) in _results.indexed)
                    _MentionItemTile(
                      item: item,
                      isSelected: index == _selectedIndex,
                      onTap: () => _selectItem(item),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        if (_overlayEntry != null && _results.isNotEmpty) ...{
          const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
              _moveSelection(1),
          const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
              _moveSelection(-1),
          const SingleActivator(LogicalKeyboardKey.escape): _removeOverlay,
          for (final key in [
            LogicalKeyboardKey.enter,
            LogicalKeyboardKey.numpadEnter,
            LogicalKeyboardKey.tab,
          ])
            SingleActivator(key): _selectCurrentItem,
        },
      },
      child: CompositedTransformTarget(link: _layerLink, child: widget.child),
    );
  }
}

/// 单个提及项 Tile
class _MentionItemTile extends StatelessWidget {
  final MentionItem item;
  final bool isSelected;
  final VoidCallback onTap;

  const _MentionItemTile({
    required this.item,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);

    return FluxPressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 8,
        ), // 调小 Padding (16/12 -> 12/8)
        color: isSelected
            ? theme.colorScheme.primaryContainer.withValues(alpha: 0.1)
            : null,
        child: Row(
          children: [
            _buildAvatar(theme),
            const SizedBox(width: 8), // 调小间距 (12 -> 8)
            Expanded(child: _buildInfo(theme)),
            if (item.isGroup) _buildGroupBadge(theme),
          ],
        ),
      ),
    );
  }

  Widget _buildAvatar(FluxThemeData theme) {
    if (item.isUser) {
      final avatarUrl = item.user?.getAvatarUrl(AppConstants.baseUrl, size: 40);
      if (avatarUrl != null && avatarUrl.isNotEmpty) {
        return SmartAvatar(
          imageUrl: avatarUrl,
          radius: 12,
          fallbackText: item.mentionName,
        );
      }
    }

    // 群组或无头像时显示首字母
    final initial = item.mentionName.isNotEmpty
        ? item.mentionName[0].toUpperCase()
        : '?';
    return FluxAvatar(
      radius: 12,
      backgroundColor: item.isGroup
          ? theme.colorScheme.secondaryContainer
          : theme.colorScheme.primaryContainer,
      child: Text(
        initial,
        style: TextStyle(
          color: item.isGroup
              ? theme.colorScheme.onSecondaryContainer
              : theme.colorScheme.onPrimaryContainer,
          fontWeight: FontWeight.w500,
          fontSize: 12, // 调小 (14->12)
        ),
      ),
    );
  }

  Widget _buildInfo(FluxThemeData theme) {
    final username = item.mentionName;
    final displayName = item.displayName;
    final showDisplayName = displayName.isNotEmpty && displayName != username;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '@$username',
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w500,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (showDisplayName)
          Text(
            displayName,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    );
  }

  Widget _buildGroupBadge(FluxThemeData theme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: ShapeDecoration(
        color: theme.colorScheme.secondaryContainer,
        shape: RoundedSuperellipseBorder(
          borderRadius: UiShapes.current.borderRadius(4),
        ),
      ),
      child: Text(
        S.current.mention_group,
        style: TextStyle(
          fontSize: 10,
          color: theme.colorScheme.onSecondaryContainer,
        ),
      ),
    );
  }
}
