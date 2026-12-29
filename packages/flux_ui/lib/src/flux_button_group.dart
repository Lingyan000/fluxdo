import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'adaptive_surface_colors.dart';
import 'button_group_width.dart';
import 'choice_interaction.dart';
import 'flux_motion.dart';
import 'flux_theme.dart';
import 'motion.dart';
import 'single_pointer_drag.dart';

/// 联排按钮的内容。值在组内唯一，排列变化时用于保留对应项的状态。
@immutable
class FluxButtonGroupItem<T> {
  const FluxButtonGroupItem({
    required this.value,
    required this.label,
    this.icon,
    this.enabled = true,
  });

  final T value;
  final Widget label;
  final Widget? icon;
  final bool enabled;
}

typedef FluxGroupButtonBuilder =
    Widget Function(
      BuildContext context,
      int index,
      bool selected,
      VoidCallback onPressed,
    );

/// 自定义底形时同时绘制已合成按压反馈的底色和键盘焦点描边。
typedef FluxSegmentDecoration =
    Decoration Function(
      int index,
      BorderRadius radius,
      Color background,
      BorderSide focus,
    );

/// 互斥选项使用 [FluxButtonGroup.connected]。宿主回传 [selected] 后确认选择。
/// 设计依据见 docs/component-guidelines.md §联排按钮。
class FluxButtonGroup<T> extends StatefulWidget {
  /// 自定义按钮负责自己的外观和激活入口，按值复用组的滚动、按压和确认逻辑。
  const FluxButtonGroup({
    super.key,
    required this.values,
    required this.selected,
    required FutureOr<void> Function(T value) this.onSelected,
    required FluxGroupButtonBuilder this.buttonBuilder,
    this.scrollable = false,
  }) : items = null,
       onPreview = null,
       decorationBuilder = null,
       itemPadding = EdgeInsets.zero,
       minTargetHeight = null;

  /// 选中项两端圆角展开，其余项保留相邻边的小圆角。回调为空时整组禁用。
  FluxButtonGroup.connected({
    super.key,
    required List<FluxButtonGroupItem<T>> items,
    required this.selected,
    required this.onSelected,
    this.scrollable = false,
    this.itemPadding = const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    this.minTargetHeight,
    this.onPreview,
    this.decorationBuilder,
  }) : items = items,
       values = [for (final item in items) item.value],
       buttonBuilder = null,
       assert(minTargetHeight == null || minTargetHeight >= 0);

  final List<T> values;
  final List<FluxButtonGroupItem<T>>? items;
  final T selected;
  final FutureOr<void> Function(T value)? onSelected;
  final FluxGroupButtonBuilder? buttonBuilder;

  /// 悬停、方向键和固定组横向拖动回传候选值，取消或确认前回传 null。
  /// 滚动组的拖动始终用于滚动。选中态与读屏只读取已确认的 selected。
  final ValueChanged<T?>? onPreview;
  final FluxSegmentDecoration? decorationBuilder;
  final bool scrollable;
  final EdgeInsetsGeometry itemPadding;

  /// 默认跟随就近的交互密度。已有紧凑布局可单独约束热区高度。
  final double? minTargetHeight;

  @override
  State<FluxButtonGroup<T>> createState() => _FluxButtonGroupState<T>();
}

class _FluxButtonGroupState<T> extends State<FluxButtonGroup<T>> {
  final _scrollController = ScrollController();
  final _viewportKey = GlobalKey();
  final _itemKeys = <T, GlobalKey>{};
  final _focusNodes = <T, FocusNode>{};
  bool _revealScheduled = false;
  double? _viewportWidth;
  final _confirmation = ChoiceConfirmation<T>();
  int? _preview;
  bool _sliding = false;
  bool get _canSlide =>
      widget.onPreview != null &&
      !widget.scrollable &&
      widget.onSelected != null;

  void _suggest(int? index) {
    if (index == _preview) return;
    setState(() => _preview = index);
    widget.onPreview?.call(index == null ? null : widget.values[index]);
  }

  // 只有显式开启试选的固定组需要定位候选项，间隙归较近的一侧。
  int? _slideIndexAt(Offset point) {
    final row = _viewportKey.currentContext?.findRenderObject();
    if (row is! RenderFlex || !(Offset.zero & row.size).contains(point)) {
      return null;
    }
    var index = 0;
    for (var item = row.firstChild; item != null; item = row.childAfter(item)) {
      final left = (item.parentData! as FlexParentData).offset.dx;
      if (point.dx >= left - row.spacing / 2 &&
          point.dx < left + item.size.width + row.spacing / 2) {
        return index;
      }
      index++;
    }
    return null;
  }

  void _updateSlide(Offset local) {
    if (!_sliding) return;
    final index = _slideIndexAt(local);
    _suggest(index != null && _enabled(index) ? index : null);
  }

  void _endSlide({bool cancel = false}) {
    if (!_sliding) return;
    _sliding = false;
    final index = _preview;
    _suggest(null);
    if (!cancel && index != null && _enabled(index)) {
      _select(widget.values[index]);
    }
  }

  void _dismissPreview() {
    _sliding = false;
    _suggest(null);
  }

  bool _enabled(int index) =>
      widget.onSelected != null && (widget.items?[index].enabled ?? true);

  Future<void> _select(T value) async {
    final onSelected = widget.onSelected;
    if (onSelected == null) return;
    if (_preview != null) _dismissPreview();
    await _confirmation.request(value, widget.selected, onSelected);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleReveal();
  }

  @override
  void didUpdateWidget(FluxButtonGroup<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final valuesChanged = !listEquals(oldWidget.values, widget.values);
    if ((_preview != null || _sliding) &&
        (valuesChanged ||
            widget.onPreview == null ||
            widget.onSelected == null ||
            widget.scrollable != oldWidget.scrollable ||
            widget.selected != oldWidget.selected ||
            (_preview != null && !_enabled(_preview!)))) {
      final notify = _preview != null;
      _preview = null;
      _sliding = false;
      if (notify) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _preview == null) {
            (widget.onPreview ?? oldWidget.onPreview)?.call(null);
          }
        });
      }
    }
    if (valuesChanged || (oldWidget.items == null) != (widget.items == null)) {
      final current = widget.values.toSet();
      _itemKeys.removeWhere((value, _) => !current.contains(value));
      _focusNodes.removeWhere((value, node) {
        if (widget.items != null && current.contains(value)) return false;
        node.dispose();
        return true;
      });
    }
    if (oldWidget.selected != widget.selected) {
      _confirmation.confirm(widget.selected);
    }
    if (oldWidget.selected != widget.selected ||
        oldWidget.scrollable != widget.scrollable ||
        valuesChanged) {
      _scheduleReveal();
    }
  }

  void _scheduleReveal() {
    if (!widget.scrollable || _revealScheduled) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      if (mounted && widget.scrollable) _reveal(widget.selected);
    });
  }

  void _reveal(T value) {
    if (!_scrollController.hasClients ||
        _scrollController.position.isScrollingNotifier.value) {
      return;
    }
    final target = _itemKeys[value]?.currentContext?.findRenderObject();
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (target is! RenderBox ||
        viewport is! RenderBox ||
        !target.attached ||
        !viewport.attached) {
      return;
    }
    final bounds = MatrixUtils.transformRect(
      target.getTransformTo(viewport),
      target.paintBounds,
    );
    if (bounds.left >= 0 && bounds.right <= viewport.size.width) return;
    // 仅移动本组件的横向视口，不改变外层设置页的纵向位置。
    _scrollController.position.ensureVisible(target, alignment: 0.5);
  }

  @override
  void dispose() {
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  Widget _trackItem(T value, Widget child) => widget.scrollable
      ? KeyedSubtree(
          key: _itemKeys.putIfAbsent(value, GlobalKey.new),
          child: child,
        )
      : child;

  @override
  Widget build(BuildContext context) {
    assert(widget.values.toSet().length == widget.values.length, '联排按钮的值必须唯一。');
    final group = ButtonGroupWidth(child: _buildGroup(context));
    if (!widget.scrollable) return group;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (_viewportWidth != constraints.maxWidth) {
          _viewportWidth = constraints.maxWidth;
          _scheduleReveal();
        }
        return SingleChildScrollView(
          key: _viewportKey,
          controller: _scrollController,
          scrollDirection: Axis.horizontal,
          // 保留滚动边缘的留白和焦点轮廓。
          padding: const EdgeInsets.all(8),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: constraints.hasBoundedWidth
                  ? math.max(0, constraints.maxWidth - 16)
                  : 0,
            ),
            child: group,
          ),
        );
      },
    );
  }

  Widget _buildGroup(BuildContext context) {
    Widget group = _ConnectedRow(
      key: _canSlide ? _viewportKey : null,
      children: [
        for (final (index, value) in widget.values.indexed)
          Expanded(
            key: ValueKey(value),
            child: _buildItem(context, index, value),
          ),
      ],
    );
    if (widget.items == null) return group;
    if (_canSlide) {
      final gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
      group = RawGestureDetector(
        excludeFromSemantics: true,
        gestures: {
          SinglePointerDrag:
              GestureRecognizerFactoryWithHandlers<SinglePointerDrag>(
                SinglePointerDrag.new,
                (drag) => drag
                  ..gestureSettings = gestureSettings
                  ..canStart = (position) {
                    final index = _slideIndexAt(position);
                    return index != null && _enabled(index);
                  }
                  ..onStart = (details) {
                    _sliding = true;
                    _updateSlide(details.localPosition);
                  }
                  ..onUpdate = (details) {
                    _updateSlide(details.localPosition);
                  }
                  ..onCancel = () {
                    _endSlide(cancel: true);
                  }
                  ..onEnd = (_) => _endSlide(),
              ),
        },
        child: group,
      );
    }
    if (widget.onPreview != null) {
      group = Focus(
        canRequestFocus: false,
        onFocusChange: (focused) {
          if (!focused && !_sliding) _suggest(null);
        },
        child: group,
      );
    }
    return ChoiceNavigation<T>(
      values: widget.values,
      nodes: _focusNodes,
      enabled: _enabled,
      onEscape: _preview == null ? null : _dismissPreview,
      onMove: (index) {
        if (widget.onPreview != null) _suggest(index);
        if (widget.scrollable) _reveal(widget.values[index]);
      },
      child: group,
    );
  }

  Widget _buildItem(BuildContext context, int index, T value) {
    final enabled = _enabled(index);
    final selected = value == widget.selected;
    void activate() => _select(value);
    final item = widget.items?[index];
    final button = item == null
        ? widget.buttonBuilder!(context, index, selected, activate)
        : _ConnectedButton(
            index: index,
            previewed: _preview == index,
            decorationBuilder: widget.decorationBuilder,
            first: index == 0,
            last: index == widget.values.length - 1,
            selected: selected,
            label: item.label,
            icon: item.icon,
            padding: widget.itemPadding,
            minTargetHeight: widget.minTargetHeight,
            focusNode: _focusNodes.putIfAbsent(value, FocusNode.new),
            onPressed: enabled ? activate : null,
          );
    Widget action = MergeSemantics(
      child: Semantics(
        button: true,
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: button,
      ),
    );
    if (widget.onPreview != null && enabled) {
      action = MouseRegion(
        onEnter: (event) {
          if (!_sliding && event.buttons == 0) _suggest(index);
        },
        onExit: (_) {
          if (!_sliding && _preview == index) _suggest(null);
        },
        child: action,
      );
    }
    return _trackItem(value, RepaintBoundary(child: action));
  }
}

/// 独立开关共用联排轮廓。每次只切换一项，允许全部关闭。
/// 宿主决定是否接受新集合，键盘导航只移动焦点。
class FluxMultiButtonGroup<T> extends StatefulWidget {
  const FluxMultiButtonGroup({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
    this.itemPadding = const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
  });

  final List<FluxButtonGroupItem<T>> items;
  final Set<T> selected;
  final ValueChanged<Set<T>>? onChanged;
  final EdgeInsetsGeometry itemPadding;

  @override
  State<FluxMultiButtonGroup<T>> createState() =>
      _FluxMultiButtonGroupState<T>();
}

class _FluxMultiButtonGroupState<T> extends State<FluxMultiButtonGroup<T>> {
  final _nodes = <T, FocusNode>{};

  @override
  void didUpdateWidget(FluxMultiButtonGroup<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final live = widget.items.map((item) => item.value).toSet();
    _nodes.removeWhere((value, node) {
      if (live.contains(value)) return false;
      node.dispose();
      return true;
    });
  }

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _toggle(T value) {
    final result = {...widget.selected};
    if (!result.remove(value)) result.add(value);
    widget.onChanged?.call(Set<T>.unmodifiable(result));
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    assert(
      items.map((e) => e.value).toSet().length == items.length,
      '多选组的值必须唯一。',
    );
    if (items.isEmpty) return const SizedBox.shrink();
    return ChoiceNavigation<T>(
      values: [for (final item in items) item.value],
      nodes: _nodes,
      enabled: (i) => widget.onChanged != null && items[i].enabled,
      child: ButtonGroupWidth(
        child: _ConnectedRow(
          children: [
            for (final (i, item) in items.indexed)
              Expanded(
                key: ValueKey(item.value),
                child: _ConnectedButton(
                  index: i,
                  first: i == 0,
                  last: i == items.length - 1,
                  selected: widget.selected.contains(item.value),
                  toggle: true,
                  previewed: false,
                  decorationBuilder: null,
                  label: item.label,
                  icon: item.icon,
                  padding: widget.itemPadding,
                  minTargetHeight: null,
                  focusNode: _nodes.putIfAbsent(item.value, FocusNode.new),
                  onPressed: widget.onChanged != null && item.enabled
                      ? () => _toggle(item.value)
                      : null,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// 轮廓与已确认的选择共用一个时钟。按下时只改内角，松手可从当前值转向新的选择。
typedef _Face = ({double inner, double selection});

class _FaceTween extends Tween<_Face> {
  _FaceTween({required super.end});

  @override
  _Face lerp(double t) {
    final a = begin!;
    final b = end!;
    return (
      inner: a.inner + (b.inner - a.inner) * t,
      selection: a.selection + (b.selection - a.selection) * t,
    );
  }
}

/// 选中动画只更新当前项的轮廓、文字和图标。手势与焦点留在动画外。
class _ConnectedButton extends StatelessWidget {
  const _ConnectedButton({
    this.toggle = false,
    required this.index,
    required this.previewed,
    required this.decorationBuilder,
    required this.first,
    required this.last,
    required this.selected,
    required this.label,
    required this.icon,
    required this.padding,
    required this.minTargetHeight,
    required this.focusNode,
    required this.onPressed,
  });

  final int index;
  final bool first, last, selected, previewed, toggle;
  final FluxSegmentDecoration? decorationBuilder;
  final Widget label;
  final Widget? icon;
  final EdgeInsetsGeometry padding;
  final double? minTargetHeight;
  final FocusNode focusNode;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final direction = Directionality.of(context);
    final reduced = isReducedMotionEnabled(context);
    final outer = math.max(
      24.0,
      (MediaQuery.textScalerOf(context).scale(20) +
              padding.resolve(direction).vertical) /
          2,
    );
    return FluxActionSurface(
      onTap: onPressed,
      focusNode: focusNode,
      toggled: toggle ? selected : null,
      feedbackBuilder: (states, content) => ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: minTargetHeight ?? theme.density.minTarget,
        ),
        child: Center(
          heightFactor: 1,
          child: TweenAnimationBuilder<_Face>(
            key: ValueKey(reduced),
            tween: _FaceTween(
              end: (
                inner: previewed
                    ? outer
                    : states.contains(WidgetState.pressed)
                    ? 4.0
                    : selected
                    ? outer
                    : 8.0,
                selection: selected ? 1.0 : 0.0,
              ),
            ),
            duration: reduced ? Duration.zero : FluxMotion.controlDuration,
            curve: FluxMotion.controlCurve,
            child: content,
            builder: (context, face, child) =>
                _face(context, theme, states, direction, outer, face, child!),
          ),
        ),
      ),
      child: label,
    );
  }

  Widget _face(
    BuildContext context,
    FluxThemeData theme,
    Set<WidgetState> states,
    TextDirection direction,
    double outer,
    _Face face,
    Widget content,
  ) {
    final colors = theme.colors;
    final enabled = onPressed != null;
    final (:inner, selection: amount) = face;
    final radius = BorderRadiusDirectional.horizontal(
      start: theme.shapes.radius(first ? outer : inner),
      end: theme.shapes.radius(last ? outer : inner),
    ).resolve(direction);
    final background = Color.lerp(
      previewed ? colors.tonal : colors.panelHigh,
      enabled ? colors.selected : colors.foreground.withValues(alpha: .12),
      amount,
    )!;
    final foreground = !enabled
        ? colors.disabled
        : previewed && amount == 0
        ? colors.onTonal
        : _foreground(colors, background, amount);
    final label = ClipRSuperellipse(
      borderRadius: radius,
      child: Padding(
        padding: padding,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              IconTheme.merge(
                data: IconThemeData(size: 18, color: foreground, fill: amount),
                child: icon!,
              ),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: DefaultTextStyle(
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.text.body.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.lerp(
                    FontWeight.w500,
                    FontWeight.w600,
                    amount,
                  ),
                  color: foreground,
                ),
                child: toggle && icon == null
                    ? IconTheme.merge(
                        data: IconThemeData(color: foreground, fill: amount),
                        child: content,
                      )
                    : content,
              ),
            ),
          ],
        ),
      ),
    );
    if (decorationBuilder case final buildDecoration?) {
      // 不在定制轮廓上叠加默认的圆角状态层。
      final feedback = FluxStateLayer.resolve(context, states, ink: foreground);
      return DecoratedBox(
        decoration: buildDecoration(
          index,
          radius,
          Color.alphaBlend(feedback.fill, background),
          feedback.side,
        ),
        child: label,
      );
    }
    final shape = RoundedSuperellipseBorder(borderRadius: radius);
    return FluxStateLayer(
      states: states,
      shape: shape,
      ink: foreground,
      child: DecoratedBox(
        decoration: ShapeDecoration(color: background, shape: shape),
        child: label,
      ),
    );
  }

  // 深浅两端同时插值会在中途同色。只在过渡期间按底色选择更清晰的主题前景。
  static Color _foreground(FluxColors colors, Color background, double amount) {
    if (amount == 0) return colors.secondary;
    if (amount == 1) return colors.onSelected;
    final normal = Color.lerp(
      colors.secondary,
      colors.foreground,
      math.min(1, amount * 2),
    )!;
    return AdaptiveSurfaceColors.contrast(normal, background) >
            AdaptiveSurfaceColors.contrast(colors.onSelected, background)
        ? normal
        : colors.onSelected;
  }
}

class _ConnectedRow extends Row {
  const _ConnectedRow({super.key, required super.children}) : super(spacing: 3);
}
