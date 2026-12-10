import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';

import 'composer_tool_action.dart';
import '../../l10n/s.dart';
import 'composer_tool_style.dart';

/// 工具栏两种编辑模式共用的展开状态与交互会话。
class ComposerToolsAnchor extends ChangeNotifier {
  List<ComposerToolAction> actions = const [];
  List<String> pinnedIds = const [];
  final targets = <String, GlobalKey>{};
  Completer<ComposerToolAction?>? _result;
  bool expanded = false;
  Widget? contextPanel;
  final contextExtent = ValueNotifier<double>(0);
  bool get preservesKeyboard => contextPanel != null;

  Future<ComposerToolAction?> expandContext(Widget panel) {
    if (presenting) return _result!.future;
    contextPanel = panel;
    return expand(const [], const []);
  }

  bool restoreInput = true;
  bool customizing = false;
  bool searching = false;
  String searchQuery = '';
  FocusNode? _searchFocusNode;
  bool get hasActiveSearchInput => _searchFocusNode?.hasFocus == true;
  int _pinnedRevision = 0;
  int get pinnedRevision => _pinnedRevision;
  ComposerToolAction? _picked;
  Animation<double>? animation;
  bool get presenting => _result != null;

  Future<ComposerToolAction?> expand(
    List<ComposerToolAction> items,
    List<String> pinned,
  ) {
    if (_result != null) return _result!.future;
    actions = items;
    pinnedIds = pinned;
    targets.clear();
    _picked = null;
    customizing = false;
    searching = false;
    searchQuery = '';
    _pinnedRevision = 0;
    restoreInput = true;
    _result = Completer<ComposerToolAction?>();
    expanded = true;
    notifyListeners();
    return _result!.future;
  }

  void collapse([ComposerToolAction? picked]) =>
      _collapse(picked, restore: true);

  /// 离开输入、预览或系统返回时收起工具，不重新弹出键盘。
  void dismiss() => _collapse(null, restore: false);

  void _collapse(ComposerToolAction? picked, {required bool restore}) {
    if (_result == null ||
        (!expanded && restoreInput == restore && _picked == picked)) {
      return;
    }
    _picked = picked;
    restoreInput = restore;
    expanded = false;
    notifyListeners();
  }

  /// 收起尚未结束时可以反向展开，继续使用同一次展开会话。
  void reopen() {
    if (_result == null || expanded) return;
    _picked = null;
    restoreInput = true;
    expanded = true;
    notifyListeners();
  }

  void finish() {
    final result = _result;
    _result = null;
    expanded = false;
    searching = false;
    searchQuery = '';
    animation = null;
    targets.clear();
    contextPanel = null;
    contextExtent.value = 0;
    result?.complete(_picked);
    if (result != null) notifyListeners();
  }

  void toggleCustomizing() {
    customizing = !customizing;
    if (customizing) {
      searching = false;
      searchQuery = '';
    }
    notifyListeners();
  }

  void setSearching(bool value) {
    if (searching == value && (value || searchQuery.isEmpty)) return;
    searching = value;
    if (value) {
      customizing = false;
    } else {
      searchQuery = '';
    }
    notifyListeners();
  }

  void setSearchQuery(String query) {
    if (searchQuery == query) return;
    searchQuery = query;
    notifyListeners();
  }

  void _attachSearchFocus(FocusNode node) {
    _searchFocusNode = node;
  }

  void _detachSearchFocus(FocusNode node) {
    if (identical(_searchFocusNode, node)) {
      _searchFocusNode = null;
    }
  }

  /// 同步最新固定工具顺序并通知面板刷新；[regroup] 为 true 时立即重排分组。
  void updatePinnedIds(List<String> ids, {bool regroup = false}) {
    pinnedIds = List<String>.unmodifiable(ids);
    if (regroup) _pinnedRevision++;
    notifyListeners();
  }

  @override
  void dispose() {
    finish();
    contextExtent.dispose();
    super.dispose();
  }

  final surfaceKey = GlobalKey();
  Rect? get rect {
    final box = surfaceKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }
}

class ComposerToolsToggle extends StatelessWidget {
  const ComposerToolsToggle({
    super.key,
    this.anchor,
    required this.active,
    required this.compact,
    this.axis = Axis.horizontal,
    this.onPressed,
  });
  final ComposerToolsAnchor? anchor;
  final bool active;
  final bool compact;
  final Axis axis;
  final VoidCallback? onPressed;
  Widget _button(BuildContext context) {
    final done = compact && anchor?.customizing == true;
    final expanded = anchor?.expanded ?? active;
    return IconButton(
      icon: Icon(
        done
            ? Symbols.check_rounded
            : axis == Axis.vertical
            ? (expanded ? AppIcons.chevronRight : AppIcons.chevronLeft)
            : expanded
            ? Symbols.expand_more_rounded
            : Symbols.expand_less_rounded,
        size: 20,
      ),
      tooltip: done
          ? S.current.common_done
          : expanded
          ? S.current.composer_collapseToolbar
          : S.current.composer_expandToolbar,
      style: composerToolButtonStyle(
        context,
        active: expanded || done,
        compact: compact,
      ),
      onPressed: done ? anchor?.toggleCustomizing : onPressed,
    );
  }

  @override
  Widget build(BuildContext context) => anchor == null
      ? _button(context)
      : AnimatedBuilder(
          animation: anchor!,
          builder: (context, _) => _button(context),
        );
}

/// 展开时复用底栏原有工具槽，不额外增加自定义按钮行。
class ComposerCompactTools extends StatelessWidget {
  const ComposerCompactTools({
    super.key,
    required this.anchor,
    required this.child,
    this.onSearch,
    this.onResetPinned,
  });
  final ComposerToolsAnchor? anchor;
  final Widget child;
  final VoidCallback? onSearch;
  final VoidCallback? onResetPinned;
  @override
  Widget build(BuildContext context) {
    final controller = anchor;
    if (controller == null) return child;
    return AnimatedBuilder(
      animation: controller,
      child: child,
      builder: (_, child) => AnimatedBuilder(
        animation: controller.animation ?? const AlwaysStoppedAnimation(0.0),
        builder: (_, _) => Stack(
          fit: StackFit.passthrough,
          children: [
            IgnorePointer(
              ignoring: controller.presenting,
              child: ExcludeFocus(
                excluding: controller.presenting,
                child: Opacity(
                  key: const ValueKey('composer-compact-visibility'),
                  opacity:
                      1 -
                      const Interval(
                        0,
                        .32,
                        curve: Curves.easeOut,
                      ).transform(controller.animation?.value ?? 0),
                  child: child,
                ),
              ),
            ),
            if (controller.presenting)
              Positioned.fill(
                child: AnimatedBuilder(
                  animation:
                      controller.animation ??
                      const AlwaysStoppedAnimation(1.0),
                  builder: (_, child) {
                    // 与格式按钮错开淡入淡出，收起时先让出自定义入口。
                    final opacity = const Interval(
                      .8,
                      1,
                      curve: Curves.easeInCubic,
                    ).transform(controller.animation?.value ?? 1);
                    final interactive = controller.expanded && opacity == 1;
                    return IgnorePointer(
                      ignoring: !interactive,
                      child: ExcludeFocus(
                        excluding: !interactive,
                        child: Opacity(
                          key: const ValueKey(
                            'composer-customize-visibility',
                          ),
                          opacity: opacity,
                          child: child,
                        ),
                      ),
                    );
                  },
                  child: controller.searching
                      ? _InlineToolsSearchField(anchor: controller)
                      : Row(
                          children: [
                            TextButton.icon(
                              onPressed: controller.toggleCustomizing,
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 34),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              icon: Icon(
                                controller.customizing
                                    ? Icons.check
                                    : Icons.edit_outlined,
                                size: 16,
                              ),
                              label: Text(
                                controller.customizing
                                    ? S.current.common_done
                                    : S.current.toolPanel_customize,
                              ),
                            ),
                            if (controller.customizing &&
                                onResetPinned != null)
                              TextButton(
                                onPressed: onResetPinned,
                                style: TextButton.styleFrom(
                                  minimumSize: const Size(0, 34),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                child: Text(S.current.common_reset),
                              ),
                            const Spacer(),
                            if (!controller.customizing && onSearch != null)
                              IconButton(
                                key: const ValueKey(
                                  'composer-tools-quick-search',
                                ),
                                tooltip: S.current.composer_searchTools,
                                onPressed: () => controller.setSearching(true),
                                icon: const Icon(
                                  Symbols.search_rounded,
                                  size: 19,
                                ),
                              ),
                          ],
                        ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 手机上下滑的明确入口，也可点按，键盘和读屏不依赖手势。
class ComposerToolsHandle extends StatefulWidget {
  const ComposerToolsHandle({
    super.key,
    required this.label,
    required this.onActivate,
    this.expanded = false,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onDragCancel,
  });
  final String label;
  final VoidCallback onActivate;
  final bool expanded;
  final GestureDragStartCallback? onDragStart;
  final GestureDragUpdateCallback? onDragUpdate;
  final GestureDragEndCallback? onDragEnd;
  final VoidCallback? onDragCancel;
  // 整个工具栏也可竖向拖动；横杠偏上放置，下方自然留出呼吸区避免压顶网格。
  static const height = 16.0;
  @override
  State<ComposerToolsHandle> createState() => _ComposerToolsHandleState();
}

class _InlineToolsSearchField extends StatefulWidget {
  const _InlineToolsSearchField({required this.anchor});

  final ComposerToolsAnchor anchor;

  @override
  State<_InlineToolsSearchField> createState() =>
      _InlineToolsSearchFieldState();
}

class _InlineToolsSearchFieldState extends State<_InlineToolsSearchField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.anchor.searchQuery,
  );
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.anchor._attachSearchFocus(_focusNode);
    // 编辑器正文本身仍持有焦点，autofocus 不会跨节点抢焦点，需在挂载后显式聚焦并唤起键盘。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusNode.requestFocus();
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    });
  }

  @override
  void didUpdateWidget(covariant _InlineToolsSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.anchor != widget.anchor) {
      oldWidget.anchor._detachSearchFocus(_focusNode);
      widget.anchor._attachSearchFocus(_focusNode);
    }
  }

  @override
  void dispose() {
    widget.anchor._detachSearchFocus(_focusNode);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: 0.48),
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(11),
          ),
        ),
        child: Row(
          children: [
            const SizedBox(width: 10),
            Icon(
              Symbols.search_rounded,
              size: 16,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: TextField(
                key: const ValueKey('composer-tools-inline-search'),
                controller: _controller,
                focusNode: _focusNode,
                autofocus: true,
                textAlignVertical: TextAlignVertical.center,
                style: theme.textTheme.bodySmall,
                decoration: InputDecoration(
                  hintText: S.current.composer_searchTools,
                  hintStyle: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                  isDense: true,
                  filled: false,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                ).withoutBorder(),
                onChanged: widget.anchor.setSearchQuery,
              ),
            ),
            IconButton(
              tooltip: S.current.common_cancel,
              style: IconButton.styleFrom(
                minimumSize: const Size(32, 32),
                maximumSize: const Size(32, 32),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () {
                _controller.clear();
                widget.anchor.setSearching(false);
                _focusNode.unfocus();
              },
              icon: Icon(
                Symbols.close_rounded,
                size: 16,
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ComposerToolsHandleState extends State<ComposerToolsHandle> {
  double _travel = 0;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.label,
    onTap: widget.onActivate,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: (details) {
        _travel = 0;
        widget.onDragStart?.call(details);
      },
      onVerticalDragUpdate: (details) {
        _travel += details.delta.dy;
        widget.onDragUpdate?.call(details);
      },
      onVerticalDragCancel: widget.onDragCancel,
      onVerticalDragEnd: (details) {
        if (widget.onDragEnd != null) {
          widget.onDragEnd!(details);
          return;
        }
        final sign = widget.expanded ? 1 : -1;
        if (_travel * sign > 20 ||
            (details.primaryVelocity ?? 0) * sign > 240) {
          widget.onActivate();
        }
      },
      child: InkWell(
        onTap: widget.onActivate,
        customBorder: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
        ),
        child: SizedBox(
          height: ComposerToolsHandle.height,
          width: double.infinity,
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Container(
                width: 28,
                height: 3,
                decoration: ShapeDecoration(
                  color: Theme.of(context).colorScheme.onSurfaceVariant
                      .withValues(alpha: .35),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(2),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
