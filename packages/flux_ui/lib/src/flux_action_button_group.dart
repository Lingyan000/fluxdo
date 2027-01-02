part of 'flux_button.dart';

const _actionSpacing = 12.0;

/// 一排独立动作。等分可用宽度，按下时只在相邻按钮之间转移可见留白。
/// 每个 [FluxButton] 保留自己的回调、禁用条件、焦点和语义。
/// 只有需要保留选择状态的选项才使用联排单选组。
class FluxActionButtonGroup extends StatefulWidget {
  const FluxActionButtonGroup({super.key, required this.children});

  /// 需要给动作留足说明文字的宽度。空间不足时由宿主决定哪些动作移入菜单。
  final List<FluxButton> children;

  @override
  State<FluxActionButtonGroup> createState() => _FluxActionButtonGroupState();
}

class _FluxActionButtonGroupState extends State<FluxActionButtonGroup>
    with TickerProviderStateMixin {
  List<_ButtonPress> _presses = const [];

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(FluxActionButtonGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final count = widget.children.length;
    assert(!debugChildrenHaveDuplicateKeys(widget, widget.children));
    final old = {for (final press in _presses) press.key: press};
    _presses = List.generate(count, (i) {
      final button = widget.children[i];
      final key = button.key ?? i;
      final press = old.remove(key) ?? _ButtonPress(this, key);
      if (count == 1 ||
          button.onPressed == null && button.onLongPress == null) {
        press.reset();
      }
      press.share = i == 0 || i == count - 1 ? 1 : .5;
      return press;
    });
    for (final press in old.values) {
      // 子项卸载时手势识别器还会发出取消，留到该帧结束后再释放状态。
      press.retire();
    }
  }

  @override
  void dispose() {
    for (final press in _presses) {
      press.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final children = widget.children;
    if (children.isEmpty) return const SizedBox.shrink();
    if (children.length == 1) return children.single;
    final reduced = isReducedMotionEnabled(context);
    for (final press in _presses) {
      press.reduced = reduced;
    }
    return RepaintBoundary(
      child: ButtonGroupWidth(
        child: Row(
          spacing: _actionSpacing,
          children: [
            for (final (i, button) in children.indexed)
              Expanded(
                key: button.key == null ? null : ValueKey(button.key),
                child: _ActionSlot(
                  previous: i > 0 ? _presses[i - 1] : null,
                  current: _presses[i],
                  next: i + 1 < children.length ? _presses[i + 1] : null,
                  child: button,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ButtonPress extends ControlPress {
  _ButtonPress(super.vsync, this.key) {
    states.addListener(_changed);
  }

  final states = WidgetStatesController();
  final Object key;
  double limit = 0;
  // 轮廓可借用分隔留白，不能进入相邻按钮的点击范围。
  void setInsets(EdgeInsets padding) {
    limit = (math.min(padding.left, padding.right) - FluxSpacing.small).clamp(
      0.0,
      _actionSpacing,
    );
  }

  double share = 1;
  double get expansion => motion.value * share;

  void _changed() => setPressed(states.value.contains(WidgetState.pressed));

  void retire() {
    states.removeListener(_changed);
    super.dispose();
    WidgetsBinding.instance.addPostFrameCallback((_) => states.dispose());
  }

  @override
  void dispose() {
    states.dispose();
    super.dispose();
  }
}

class _ActionSlot extends InheritedWidget {
  _ActionSlot({
    required this.previous,
    required this.current,
    required this.next,
    required super.child,
  }) : changes = Listenable.merge([
         previous?.motion,
         current.motion,
         next?.motion,
       ]);

  final _ButtonPress? previous, next;
  final _ButtonPress current;
  final Listenable changes;

  @override
  bool updateShouldNotify(_ActionSlot oldWidget) =>
      oldWidget.previous != previous ||
      oldWidget.current != current ||
      oldWidget.next != next;

  // 每条公共边只有一个位移。中间按钮向两侧各扩展一半，边缘只向内。
  // 多指同时按住相邻项时，两边的位移相抵。文字和命中矩形不跟着变。
  OutlinedBorder outline(OutlinedBorder base, TextDirection direction) {
    final value = current.expansion;
    double delta(_ButtonPress? other) =>
        other == null ? 0 : value - other.expansion;
    final start = delta(previous);
    final end = delta(next);
    if (start == 0 && end == 0) return base;
    final rtl = direction == TextDirection.rtl;
    final leftLimit = (rtl ? next : previous)?.limit ?? 0.0;
    final rightLimit = (rtl ? previous : next)?.limit ?? 0.0;
    final limit = current.limit;
    return ActionGroupOutline(base, (r) {
      double offset(double fraction, double neighborLimit) =>
          (r.width * .15 * fraction).clamp(-limit, neighborLimit);
      return Rect.fromLTRB(
        r.left - offset(rtl ? end : start, leftLimit),
        r.top,
        r.right + offset(rtl ? start : end, rightLimit),
        r.bottom,
      );
    });
  }
}
