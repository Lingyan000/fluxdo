import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import 'composer_anchored_panel.dart';
import 'composer_shortcuts.dart';
import 'composer_tool_action.dart';
import 'composer_tool_style.dart';

/// 桌面正文菜单与展开工具栏共用命令、可用状态和分组。
class ComposerTextContextMenu extends StatefulWidget {
  const ComposerTextContextMenu({
    super.key,
    required this.position,
    required this.actions,
    required this.hasSelection,
    required this.canSelectAll,
    required this.cut,
    required this.copy,
    required this.paste,
    required this.pastePlainText,
    required this.selectAll,
    required this.dismiss,
  });

  final Offset position;
  final List<ComposerToolAction> actions;
  final bool hasSelection;
  final bool canSelectAll;
  final VoidCallback cut;
  final VoidCallback copy;
  final VoidCallback paste;
  final VoidCallback pastePlainText;
  final VoidCallback selectAll;
  final VoidCallback dismiss;

  @override
  State<ComposerTextContextMenu> createState() =>
      _ComposerTextContextMenuState();
}

class _ComposerTextContextMenuState extends State<ComposerTextContextMenu> {
  static const _width = 244.0;
  static const _inset = 5.0;
  // 放得下时并排展开。没有横向空间的层级在上级面板内显示。
  final _path = <({ComposerToolAction item, int index, Offset? anchor})>[];
  final _highlightKey = GlobalKey();
  Timer? _hoverTimer;
  Size? _viewport;
  int _highlight = -1;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    // 让正文继续绘制选区，键盘操作菜单时也不必转移输入焦点。
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 窗口缩放后主菜单会重新避让边缘，原来各行的屏幕坐标也随之失效。
    final size = MediaQuery.sizeOf(context);
    if (_viewport == size) return;
    _viewport = size;
    _hoverTimer?.cancel();
    _path.clear();
    _highlight = -1;
  }

  @override
  void dispose() {
    _hoverTimer?.cancel();
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    super.dispose();
  }

  void _dismiss() {
    if (_closed) return;
    _hoverTimer?.cancel();
    _closed = true;
    widget.dismiss();
  }

  void _back() => setState(() {
    _hoverTimer?.cancel();
    _highlight = _path.removeLast().index;
  });

  RenderBox get _overlay =>
      Overlay.of(context, rootOverlay: true).context.findRenderObject()
          as RenderBox;

  Offset? _childAnchor(BuildContext row, int depth) {
    final box = row.findRenderObject() as RenderBox;
    final overlay = _overlay;
    final origin = overlay.globalToLocal(box.localToGlobal(Offset.zero));
    final bounds = (origin & box.size).inflate(_inset);
    final padding = MediaQuery.viewPaddingOf(context);
    // 后续层级沿同一方向展开，避免折返盖住祖先菜单。
    final pointerX = overlay.globalToLocal(widget.position).dx;
    final right = bounds.right + 3;
    final left = bounds.left - 3 - _width;
    if ((depth == 0 || bounds.left > pointerX) &&
        right + _width <= overlay.size.width - padding.right - 8) {
      return Offset(right, bounds.top);
    }
    if ((depth == 0 || bounds.right < pointerX) && left >= padding.left + 8) {
      return Offset(left, bounds.top);
    }
    return null;
  }

  void _hover(BuildContext row, int depth, int index, ComposerToolAction item) {
    if (_hoverTimer?.isActive ?? false) return;
    if (depth < _path.length && _path[depth].index == index) return;
    if (_path.length == depth && item.children.isEmpty && _highlight < 0) {
      return;
    }
    // 斜向移入子菜单时允许短暂穿过相邻行。
    _hoverTimer = Timer(const Duration(milliseconds: 160), () {
      if (row.mounted) _open(item, row, depth, index, hover: true);
    });
  }

  void _open(
    ComposerToolAction item,
    BuildContext? row,
    int depth,
    int index, {
    bool hover = false,
  }) {
    _hoverTimer?.cancel();
    if (_closed) return;
    if (!hover && item.children.isEmpty) {
      _run(item);
      return;
    }
    final anchor = item.enabled && item.children.isNotEmpty && row != null
        ? _childAnchor(row, depth)
        : null;
    // 悬停只允许旁开，避免在指针下方直接替换整列内容。
    setState(() {
      _path.length = depth;
      if (anchor != null || !hover) {
        _path.add((item: item, index: index, anchor: anchor));
      }
      _highlight = -1;
    });
  }

  void _run(ComposerToolAction item) {
    if (_closed || !item.enabled) return;
    _dismiss();
    item.run();
  }

  KeyEventResult _onKey(KeyEvent event) {
    if (_closed || event is KeyUpEvent) return KeyEventResult.ignored;
    _hoverTimer?.cancel();
    final key = event.logicalKey;
    final items = _path.isEmpty ? _rootItems : _path.last.item.children;
    if (key == LogicalKeyboardKey.escape) {
      _dismiss();
    } else if (key == LogicalKeyboardKey.arrowLeft && _path.isNotEmpty) {
      _back();
    } else if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      final step = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
      var index = _highlight < 0 && step < 0 ? 0 : _highlight;
      for (var i = 0; i < items.length; i++) {
        index = (index + step) % items.length;
        if (!items[index].enabled) continue;
        setState(() => _highlight = index);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final row = _highlightKey.currentContext;
          if (row != null) Scrollable.ensureVisible(row, alignment: .5);
        });
        break;
      }
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.arrowRight) {
      if (_highlight >= 0 && _highlight < items.length) {
        final item = items[_highlight];
        if (key == LogicalKeyboardKey.enter || item.children.isNotEmpty) {
          _open(item, _highlightKey.currentContext, _path.length, _highlight);
        }
      }
    } else {
      _dismiss();
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  List<ComposerToolAction> get _rootItems {
    final labels = MaterialLocalizations.of(context);
    final history = composerHistoryActivators();
    final groups = <ComposerToolGroup, List<ComposerToolAction>>{};
    for (final action in widget.actions) {
      if (!history.containsKey(action.id)) {
        (groups[action.group] ??= []).add(action);
      }
    }
    ComposerToolAction edit(
      String id,
      String label,
      IconData icon,
      VoidCallback run, {
      bool enabled = true,
    }) => ComposerToolAction(
      id: id,
      label: label,
      icon: Icon(icon),
      shortcut: composerShortcutHint(id),
      enabled: enabled,
      run: run,
    );
    // 格式区统一遵循快捷键帮助里的顺序。
    final formats = groups[ComposerToolGroup.format];
    if (formats != null) {
      final byId = {for (final item in formats) item.id: item};
      groups[ComposerToolGroup.format] = [
        for (final shortcut in buildComposerShortcutSpecs())
          ?byId.remove(shortcut.toolId),
        ...byId.values,
      ];
    }
    final groupsByMenu = <ComposerToolGroup, List<ComposerToolAction>>{};
    for (final group in ComposerToolGroup.values) {
      final items = groups[group];
      if (items == null) continue;
      final parent = switch (group) {
        ComposerToolGroup.typography => ComposerToolGroup.format,
        ComposerToolGroup.media => ComposerToolGroup.insert,
        _ => group,
      };
      (groupsByMenu[parent] ??= []).addAll(items);
    }
    return [
      ...widget.actions.where((a) => history.containsKey(a.id)),
      edit(
        'cut',
        labels.cutButtonLabel,
        AppIcons.cut,
        widget.cut,
        enabled: widget.hasSelection,
      ),
      edit(
        'copy',
        labels.copyButtonLabel,
        AppIcons.copy,
        widget.copy,
        enabled: widget.hasSelection,
      ),
      edit('paste', labels.pasteButtonLabel, AppIcons.paste, widget.paste),
      edit(
        'pastePlainText',
        S.current.editor_shortcutPastePlainText,
        Symbols.content_paste_go_rounded,
        widget.pastePlainText,
      ),
      edit(
        'selectAll',
        labels.selectAllButtonLabel,
        Symbols.select_all_rounded,
        widget.selectAll,
        enabled: widget.canSelectAll,
      ),
      for (final MapEntry(key: group, value: children) in groupsByMenu.entries)
        ComposerToolAction(
          id: 'group.${group.name}',
          label: group.label,
          group: group,
          icon: Icon(switch (group) {
            ComposerToolGroup.format ||
            ComposerToolGroup.typography => Symbols.text_fields_rounded,
            ComposerToolGroup.insert ||
            ComposerToolGroup.media => Symbols.add_circle_rounded,
            ComposerToolGroup.paragraph => Symbols.format_align_left_rounded,
            ComposerToolGroup.blocks => Symbols.layers_rounded,
            ComposerToolGroup.extensions => Symbols.extension_rounded,
            ComposerToolGroup.editing => AppIcons.edit,
          }),
          children: children,
          run: () {},
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    var anchor = _overlay.globalToLocal(widget.position);
    var items = _rootItems;
    final panels = <Widget>[];
    for (final (depth, entry) in _path.indexed) {
      if (entry.anchor case final next?) {
        panels.add(_panel(depth, items, anchor));
        anchor = next;
      }
      items = entry.item.children;
    }
    panels.add(_panel(_path.length, items, anchor));
    // 源码选区浮层的位置在合成阶段才确定。让快捷键提示相对菜单自身定位，
    // 避免布局时跨过选区的 CompositedTransformFollower 计算坐标。
    return Overlay.wrap(
      child: Stack(fit: StackFit.expand, children: panels),
    );
  }

  Widget _panel(int depth, List<ComposerToolAction> items, Offset anchor) {
    final root = depth == 0;
    final historyCount = root
        ? items.indexWhere((item) => item.id == 'cut')
        : 0;
    final needsBack = !root && _path[depth - 1].anchor == null;
    final colors = Theme.of(context).colorScheme;
    final divider = Divider(
      height: 9,
      indent: 7,
      endIndent: 7,
      thickness: .8,
      color: colors.outlineVariant.withValues(alpha: .56),
    );
    final style = TextButton.styleFrom(
      alignment: AlignmentDirectional.centerStart,
      minimumSize: const Size(0, 28),
      visualDensity: VisualDensity.standard,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(7),
      ),
      foregroundColor: colors.onSurface,
      disabledForegroundColor: Theme.of(context).disabledColor,
      textStyle: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(fontSize: 13.5, height: 1.35, letterSpacing: 0),
    );
    return ComposerAnchoredSurface(
      anchor: anchor & Size.zero,
      animation: const AlwaysStoppedAnimation(1),
      atPointer: true,
      fitBesideAnchor: false,
      width: _width,
      maxHeight: 520,
      child: TextFieldTapRegion(
        child: TapRegion(
          groupId: this,
          // 点击文末留白收起菜单时，不把本次点击再交给正文续写。
          consumeOutsideTaps: true,
          onTapOutside: (_) => _dismiss(),
          child: SingleChildScrollView(
            key: ValueKey(root ? 'root' : _path[depth - 1].item.id),
            primary: false,
            padding: const EdgeInsets.all(_inset),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (root) ...[_quickBar(items, historyCount), divider],
                if (needsBack) ...[
                  TextButton.icon(
                    key: const ValueKey('composer-context-back'),
                    onPressed: _back,
                    style: style,
                    icon: const Icon(AppIcons.chevronLeft, size: 17),
                    label: Text(_path[depth - 1].item.label),
                  ),
                  divider,
                ],
                for (var i = historyCount; i < items.length; i++) ...[
                  if (i > historyCount &&
                      (root
                          ? items[i - 1].id == 'selectAll'
                          : items[i - 1].group != items[i].group))
                    divider,
                  _row(items[i], depth, i, style),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _quickBar(List<ComposerToolAction> items, int historyCount) {
    final theme = Theme.of(context);
    final tooltip = TooltipTheme.of(context);
    final formats = items
        .expand((item) => item.children)
        .where(
          (item) =>
              item.group == ComposerToolGroup.format &&
              item.shortcut != null &&
              item.children.isEmpty,
        )
        .take(5);
    Widget button(ComposerToolAction item, {int? index}) {
      final highlighted = index != null && _path.isEmpty && _highlight == index;
      final active = item.active || highlighted;
      return Expanded(
        child: IconButton(
          key: ValueKey(
            'composer-context-${index == null ? 'quick-' : ''}${item.id}',
          ),
          tooltip: '${item.label}${item.shortcut ?? ''}',
          isSelected: item.active,
          onPressed: item.enabled ? () => _run(item) : null,
          style: composerToolButtonStyle(context, active: active, compact: true)
              .copyWith(
                minimumSize: const WidgetStatePropertyAll(Size(0, 30)),
                maximumSize: const WidgetStatePropertyAll(
                  Size(double.infinity, 30),
                ),
                shape: WidgetStatePropertyAll(
                  RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(7),
                  ),
                ),
                foregroundColor: WidgetStatePropertyAll(
                  !item.enabled
                      ? theme.disabledColor
                      : active
                      ? context.emphasis.selected
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
          icon: SizedBox.square(
            key: highlighted ? _highlightKey : null,
            dimension: 19,
            child: _icon(item),
          ),
        ),
      );
    }

    return MouseRegion(
      onHover: (_) {
        _hoverTimer?.cancel();
        if (_path.isNotEmpty || _highlight >= 0) {
          setState(() {
            _path.clear();
            _highlight = -1;
          });
        }
      },
      child: TooltipTheme(
        data: tooltip.copyWith(
          textStyle: theme.textTheme.bodySmall?.copyWith(
            color:
                tooltip.textStyle?.color ?? theme.colorScheme.onInverseSurface,
          ),
          preferBelow: false,
          waitDuration: const Duration(milliseconds: 450),
        ),
        child: Row(
          children: [
            for (final item in formats) button(item),
            if (formats.isNotEmpty && historyCount > 0)
              const ComposerToolbarDivider(),
            for (var i = 0; i < historyCount; i++) button(items[i], index: i),
          ],
        ),
      ),
    );
  }

  Widget _icon(ComposerToolAction item) {
    final icon = item.menuSymbol;
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: icon == null ? item.icon : Icon(icon),
    );
  }

  Widget _row(
    ComposerToolAction item,
    int depth,
    int index,
    ButtonStyle style,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final open = depth < _path.length && _path[depth].index == index;
    final highlighted = depth == _path.length && index == _highlight;
    final accent = context.emphasis.selected;
    final muted = !item.enabled ? theme.disabledColor : colors.onSurfaceVariant;
    final tint = item.active || highlighted || open ? accent : muted;
    return Builder(
      key: highlighted ? _highlightKey : null,
      builder: (row) => MouseRegion(
        onHover: (_) => _hover(row, depth, index, item),
        onExit: (_) => _hoverTimer?.cancel(),
        child: TextButton(
          key: ValueKey('composer-context-${item.keyId}'),
          onPressed: item.enabled ? () => _open(item, row, depth, index) : null,
          style: style.copyWith(
            backgroundColor: open || highlighted
                ? WidgetStatePropertyAll(accent.withValues(alpha: .12))
                : null,
            foregroundColor: open || highlighted
                ? WidgetStatePropertyAll(accent)
                : null,
          ),
          child: Row(
            children: [
              IconTheme.merge(
                data: IconThemeData(size: 17, weight: 350, color: tint),
                child: SizedBox.square(dimension: 17, child: _icon(item)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 6),
              if (item.children.isNotEmpty)
                Icon(AppIcons.chevronRight, size: 16, color: tint)
              else if (item.active)
                Icon(AppIcons.check, size: 16, color: accent)
              else if (item.shortcut case final shortcut?)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 100),
                  child: Text(
                    shortcut.replaceAll(RegExp(r'^ \(|\)$'), ''),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: muted.withValues(alpha: item.enabled ? .74 : .38),
                      fontSize: 12,
                      height: 1.2,
                      letterSpacing: .2,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
