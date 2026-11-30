import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/platform_utils.dart';
import 'composer_tool_action.dart';

/// 快捷键专用搜索入口，和底栏的工具展开共用动作注册表。
Future<bool> showComposerQuickPanel(
  BuildContext context,
  List<ComposerToolAction> actions,
) async {
  List<ComposerToolAction> flatten(List<ComposerToolAction> items) => [
    for (final item in items)
      if (item.children.isEmpty) item else ...flatten(item.children),
  ];
  final picked = await showAppDialog<ComposerToolAction>(
    context: context,
    blur: false,
    builder: (context) {
      final colors = Theme.of(context).colorScheme;
      return Dialog(
        alignment: const Alignment(0, -.45),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        clipBehavior: Clip.antiAlias,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(16),
          side: BorderSide(
            color: colors.outlineVariant.withValues(alpha: 0.38),
            width: 0.8,
          ),
        ),
        child: _ComposerQuickPanel(actions: flatten(actions)),
      );
    },
  );
  if (!context.mounted || picked == null || !picked.enabled) return false;
  picked.run();
  return true;
}

class _ComposerQuickPanel extends StatefulWidget {
  const _ComposerQuickPanel({required this.actions});
  final List<ComposerToolAction> actions;
  @override
  State<_ComposerQuickPanel> createState() => _ComposerQuickPanelState();
}

class _ComposerQuickPanelState extends State<_ComposerQuickPanel> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  final _searchFocus = FocusNode();
  final _panelFocus = FocusNode();
  int _selected = 0;
  static const _rowHeight = 44.0;
  static const _listVerticalPadding = 6.0;

  String _shortcutLabel(String value) => value
      .trim()
      .replaceAll('(', '')
      .replaceAll(')', '')
      .replaceAll('⌘', 'Cmd+')
      .replaceAll('⇧', 'Shift+')
      .replaceAll('⌥', 'Alt+')
      .replaceAll('⌃', 'Ctrl+');

  @override
  void initState() {
    super.initState();
    _selected = _matches.indexWhere((action) => action.enabled);
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _panelFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  int? _score(ComposerToolAction action, String query) {
    if (query.isEmpty) return 0;
    final label = (action.quickLabel ?? action.label).toLowerCase();
    final text = '$label ${action.searchText.toLowerCase()}';
    var score = label == query
        ? -100
        : label.startsWith(query)
        ? -50
        : 0;
    for (final token in query.split(RegExp(r'\s+'))) {
      final index = text.indexOf(token);
      if (index >= 0) {
        score += index;
        continue;
      }
      var cursor = 0;
      for (final rune in token.runes) {
        final char = String.fromCharCode(rune);
        final at = text.indexOf(char, cursor);
        if (at < 0) return null;
        score += 100 + at - cursor;
        cursor = at + char.length;
      }
    }
    return score;
  }

  List<ComposerToolAction> get _matches {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return widget.actions;
    final ranked = <(int, int, ComposerToolAction)>[];
    for (var i = 0; i < widget.actions.length; i++) {
      final score = _score(widget.actions[i], query);
      if (score != null) ranked.add((score, i, widget.actions[i]));
    }
    ranked.sort(
      (a, b) => a.$1 == b.$1 ? a.$2.compareTo(b.$2) : a.$1.compareTo(b.$1),
    );
    return ranked.map((entry) => entry.$3).toList();
  }

  void _revealSelected() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || _selected < 0) return;
      final top = _listVerticalPadding + _selected * _rowHeight;
      final bottom = top + _rowHeight;
      final p = _scroll.position;
      final target = top < p.pixels
          ? top
          : bottom > p.pixels + p.viewportDimension
          ? bottom - p.viewportDimension
          : p.pixels;
      _scroll.jumpTo(target.clamp(p.minScrollExtent, p.maxScrollExtent));
    });
  }

  void _move(int delta) {
    final matches = _matches;
    if (!matches.any((action) => action.enabled)) return;
    var next = _selected;
    do {
      next = (next + delta) % matches.length;
    } while (!matches[next].enabled);
    setState(() => _selected = next);
    _revealSelected();
  }

  void _choose([int? index]) {
    final matches = _matches;
    final selected = index ?? _selected;
    if (selected < 0 ||
        selected >= matches.length ||
        !matches[selected].enabled) {
      return;
    }
    Navigator.of(context).pop(matches[selected]);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // 输入法候选确认不能被当作工具操作。
    if (_search.value.composing.isValid &&
        !_search.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if ((keys.isControlPressed || keys.isMetaPressed) &&
        event.logicalKey == LogicalKeyboardKey.keyF) {
      _searchFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (keys.isMetaPressed || keys.isAltPressed || keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown ||
        (keys.isControlPressed && key == LogicalKeyboardKey.keyN)) {
      _move(1);
    } else if (key == LogicalKeyboardKey.arrowUp ||
        (keys.isControlPressed && key == LogicalKeyboardKey.keyP)) {
      _move(-1);
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _choose();
    } else if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final matches = _matches;
      return Focus(
        focusNode: _panelFocus,
        onKeyEvent: _onKey,
        child: SizedBox(
          key: const ValueKey('composer-quick-panel'),
          width: 480,
          height: math.min(440, bounds.maxHeight),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('composer-tools-search'),
                        controller: _search,
                        focusNode: _searchFocus,
                        autofocus: true,
                        textAlignVertical: TextAlignVertical.center,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _choose(),
                        decoration: InputDecoration(
                          hintText: S.current.composer_searchTools,
                          prefixIcon: Icon(
                            Symbols.search_rounded,
                            size: 19,
                            color: colors.onSurfaceVariant,
                          ),
                          isDense: true,
                          filled: false,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 11,
                          ),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 36,
                            minHeight: 40,
                          ),
                        ).withoutBorder(),
                        onChanged: (_) {
                          setState(
                            () => _selected = _matches.indexWhere(
                              (a) => a.enabled,
                            ),
                          );
                          if (_scroll.hasClients) _scroll.jumpTo(0);
                        },
                      ),
                    ),
                    if (_search.text.isNotEmpty)
                      IconButton(
                        tooltip: S.current.common_reset,
                        style: IconButton.styleFrom(
                          minimumSize: const Size(32, 32),
                          maximumSize: const Size(32, 32),
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () {
                          _search.clear();
                          setState(
                            () => _selected = _matches.indexWhere(
                              (a) => a.enabled,
                            ),
                          );
                        },
                        icon: Icon(
                          Symbols.backspace_rounded,
                          size: 16,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    IconButton(
                      tooltip: S.current.common_cancel,
                      style: IconButton.styleFrom(
                        minimumSize: const Size(34, 34),
                        maximumSize: const Size(34, 34),
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(
                        Symbols.close_rounded,
                        size: 18,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                thickness: 0.6,
                color: colors.outlineVariant.withValues(alpha: 0.35),
              ),
              Expanded(
                child: ClipRect(
                  child: matches.isEmpty
                      ? Center(
                          child: Text(
                            S.current.composer_noTools,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        )
                      : ListView.builder(
                          controller: _scroll,
                          itemCount: matches.length,
                          itemExtent: _rowHeight,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: _listVerticalPadding,
                          ),
                          itemBuilder: (context, index) {
                            final action = matches[index];
                            final selected = index == _selected;
                            return MouseRegion(
                              onEnter: (_) {
                                if (action.enabled) {
                                  setState(() => _selected = index);
                                }
                              },
                              child: Material(
                                color: Colors.transparent,
                                clipBehavior: Clip.antiAlias,
                                shape: RoundedSuperellipseBorder(
                                  borderRadius: context.shapes.borderRadius(10),
                                ),
                                child: ListTile(
                                  key: ObjectKey(action),
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  enabled: action.enabled,
                                  selected: selected,
                                  selectedTileColor: colors.primaryContainer
                                      .withValues(alpha: .42),
                                  leading: IconTheme.merge(
                                    data: IconThemeData(
                                      size: 18,
                                      color: !action.enabled
                                          ? colors.outline
                                          : selected
                                          ? context.emphasis.accent
                                          : colors.onSurfaceVariant,
                                    ),
                                    child: action.icon,
                                  ),
                                  title: Text(
                                    action.quickLabel ?? action.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: action.enabled
                                          ? colors.onSurface
                                          : colors.outline,
                                    ),
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (action.active)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            right: 6,
                                          ),
                                          child: Icon(
                                            Symbols.check_rounded,
                                            size: 16,
                                            color: context.emphasis.accent,
                                          ),
                                        ),
                                      if (action.shortcut != null)
                                        DecoratedBox(
                                          decoration: ShapeDecoration(
                                            color: colors
                                                .surfaceContainerHighest
                                                .withValues(alpha: 0.65),
                                            shape: RoundedSuperellipseBorder(
                                              borderRadius: context.shapes
                                                  .borderRadius(6),
                                            ),
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            child: Text(
                                              _shortcutLabel(action.shortcut!),
                                              style: theme.textTheme.labelSmall
                                                  ?.copyWith(
                                                    color: colors
                                                        .onSurfaceVariant,
                                                    fontSize: 11,
                                                  ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  onTap: () => _choose(index),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ),
              if (bounds.maxHeight > 220) ...[
                Divider(
                  height: 1,
                  thickness: 0.6,
                  color: colors.outlineVariant.withValues(alpha: 0.35),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Text(
                        S.current.composer_quickPanel,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant.withValues(alpha: 0.8),
                        ),
                      ),
                      const Spacer(),
                      if (PlatformUtils.isDesktop) ...[
                        _KeyHint(
                          keys: '↑↓',
                          label: S.current.composer_toolsNavigate,
                        ),
                        const SizedBox(width: 10),
                        _KeyHint(
                          keys: 'Enter',
                          label: S.current.composer_toolsApply,
                        ),
                        const SizedBox(width: 10),
                        _KeyHint(keys: 'Esc', label: S.current.common_cancel),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

class _KeyHint extends StatelessWidget {
  const _KeyHint({required this.keys, required this.label});

  final String keys;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: ShapeDecoration(
            color: colors.surfaceContainerHighest.withValues(alpha: 0.65),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(5),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            child: Text(
              keys,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
                fontSize: 10,
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: colors.onSurfaceVariant,
            fontSize: 11,
          ),
        ),
      ],
    );
  }
}
