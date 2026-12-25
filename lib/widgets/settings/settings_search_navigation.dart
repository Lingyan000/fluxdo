import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:scroll_to_index/scroll_to_index.dart';

import '../../utils/platform_utils.dart';
import '../../utils/scroll_jump.dart';

/// 目录搜索和页内搜索共用。焦点始终留在输入框，方向键只更新结果列表。
class SettingsSearchNavigation {
  final controller = TextEditingController();
  final focusNode = FocusNode();
  final _selection = ValueNotifier(0);
  final _scroll = AutoScrollController(keepScrollOffset: false);

  String get query => controller.text.trim();

  void clear() {
    controller.clear();
    focusNode.unfocus();
    reset();
  }

  void dispose() {
    controller.dispose();
    focusNode.dispose();
    _selection.dispose();
    _scroll.dispose();
  }

  void reset() {
    _selection.value = 0;
    if (_scroll.hasClients && _scroll.offset != 0) _scroll.jumpTo(0);
  }

  // 连按时只在越过可视边缘后移动列表，避免为每次按键排队播放滚动动画。
  void _reveal(int index) {
    if (!_scroll.hasClients) return;
    final top = _scroll.topAlignOffsetForScrollIndex(index);
    final bottom = _scroll.topAlignOffsetForScrollIndex(index, alignment: 1);
    if (top == null || bottom == null) {
      // 鼠标滚远后，目标行可能已经离开懒加载范围。
      _scroll.jumpToRenderedScrollIndex(index, alignment: .5);
    } else if (_scroll.offset > top) {
      _scroll.jumpTo(top);
    } else if (_scroll.offset < bottom) {
      _scroll.jumpTo(bottom);
    }
  }

  Widget field<T>({
    required List<T>? results,
    required ValueChanged<T> onSelect,
    required Widget Function(ValueChanged<String> submit) builder,
  }) {
    final count = results?.length ?? 0;
    void submit(String _) {
      if (results == null || results.isEmpty) return;
      onSelect(results[_selection.value.clamp(0, count - 1)]);
    }

    if (!PlatformUtils.isDesktop) return builder(submit);
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (!focusNode.hasPrimaryFocus || count == 0 || event is KeyUpEvent) {
          return KeyEventResult.ignored;
        }
        final composing = controller.value.composing;
        final keyboard = HardwareKeyboard.instance;
        if ((composing.isValid && !composing.isCollapsed) ||
            keyboard.isShiftPressed ||
            keyboard.isControlPressed ||
            keyboard.isAltPressed ||
            keyboard.isMetaPressed) {
          return KeyEventResult.ignored;
        }
        switch (event.logicalKey) {
          case LogicalKeyboardKey.arrowDown:
          case LogicalKeyboardKey.arrowUp:
            final step = event.logicalKey == LogicalKeyboardKey.arrowDown
                ? 1
                : -1;
            _selection.value = (_selection.value + step).clamp(0, count - 1);
            _reveal(_selection.value);
          case LogicalKeyboardKey.enter:
          case LogicalKeyboardKey.numpadEnter:
            if (event is KeyDownEvent) submit(controller.text);
          default:
            return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      },
      child: builder(submit),
    );
  }

  Widget list({
    required int count,
    required Widget Function(int index, bool selected) itemBuilder,
    bool shrinkWrap = false,
    EdgeInsetsGeometry? padding,
  }) {
    final desktop = PlatformUtils.isDesktop;
    return ListView.builder(
      controller: desktop ? _scroll : null,
      shrinkWrap: shrinkWrap,
      padding: padding,
      itemCount: count,
      itemBuilder: (context, index) {
        if (!desktop) return itemBuilder(index, false);
        return AutoScrollTag(
          key: ValueKey(index),
          controller: _scroll,
          index: index,
          child: ValueListenableBuilder(
            valueListenable: _selection,
            builder: (_, active, _) => itemBuilder(index, index == active),
          ),
        );
      },
    );
  }
}
