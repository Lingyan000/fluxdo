import 'package:flutter/widgets.dart';

import 'flux_divider.dart';
import 'flux_list_group_style.dart';
import 'flux_list_item.dart';
import 'flux_surface.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 给一行包上与当前位置匹配的表面。退场行沿用退场前的位置。
typedef FluxListItemBuilder =
    Widget Function(BuildContext context, int index, int count, Widget child);

/// 有限行列表的布局和显隐。大量数据使用 ListView.builder 按需创建
/// [FluxListItemSurface]，避免提前构建整份列表。
class FluxListGroup extends StatefulWidget {
  const FluxListGroup({
    super.key,
    required this.children,
    this.gap = defaultGap,
    this.dividerInsets = defaultDividerInsets,
    this.color,
    this.outerRadius = FluxListItemShapes.defaultOuterRadius,
    this.innerRadius = FluxListItemShapes.defaultInnerRadius,
    this.mainAxisSize = MainAxisSize.min,
    this.animateChanges = true,
    this.itemBuilder,
  }) : assert(gap >= 0);

  static const double defaultGap = 2;
  static const defaultDividerInsets = EdgeInsetsDirectional.symmetric(
    horizontal: FluxSpacing.medium,
  );

  /// 头像或图标独占一列时，分隔线从正文起笔，末端仍与同组其他行对齐。
  static EdgeInsetsDirectional dividerAfterLeading(
    double leadingWidth, {
    double gap = FluxSpacing.medium,
    double start = FluxSpacing.medium,
  }) => EdgeInsetsDirectional.only(
    start: start + leadingWidth + gap,
    end: defaultDividerInsets.end,
  );

  final List<Widget> children;
  final double gap;

  /// 平铺或描边模式下，组内线段与内容的起止位置对齐。
  final EdgeInsetsDirectional dividerInsets;
  final double outerRadius;
  final double innerRadius;
  final Color? color;
  final MainAxisSize mainAxisSize;

  /// 全部条目有稳定且唯一的 key 时才为增删播放动效。
  final bool animateChanges;

  /// 自定义条目接管表面和分隔线。未指定时遵循 [FluxListGroupStyle]。
  final FluxListItemBuilder? itemBuilder;

  @override
  State<FluxListGroup> createState() => _FluxListGroupState();
}

class _RowEntry {
  _RowEntry(this.key, this.child, {this.entering = false});
  final Key key;
  Widget child;
  bool entering;
  bool leaving = false;
  int index = 0;
  int count = 1;
}

class _FluxListGroupState extends State<FluxListGroup> {
  List<_RowEntry> _entries = [];
  bool _keyed = false;
  bool _motionEnabled = false;
  bool get _animate => widget.animateChanges && _keyed && _motionEnabled;

  bool _hasKeys() {
    final keys = <Key>{};
    for (final child in widget.children) {
      if (child.key == null || !keys.add(child.key!)) return false;
    }
    return true;
  }

  void _replace() {
    _entries = [
      if (_keyed)
        for (final (index, child) in widget.children.indexed)
          _RowEntry(child.key!, child)
            ..index = index
            ..count = widget.children.length,
    ];
  }

  @override
  void initState() {
    super.initState();
    _keyed = _hasKeys();
    _replace();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = !isReducedMotionEnabled(context);
    if (_motionEnabled && !enabled) _replace();
    _motionEnabled = enabled;
  }

  @override
  void didUpdateWidget(FluxListGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasKeyed = _keyed;
    _keyed = _hasKeys();
    if (!_animate ||
        !wasKeyed ||
        (widget.children.length - oldWidget.children.length).abs() > 20) {
      _replace();
      return;
    }
    final old = {for (final entry in _entries) entry.key: entry};
    final wanted = widget.children.map((child) => child.key).toSet();
    // 退场行留在原有相邻行之前，收起过程不会先跳到列表尾部。
    final before = <Key, List<_RowEntry>>{};
    var pending = <_RowEntry>[];
    for (final entry in _entries) {
      if (wanted.contains(entry.key)) {
        before[entry.key] = pending;
        pending = [];
      } else {
        entry.leaving = true;
        pending.add(entry);
      }
    }
    final next = <_RowEntry>[];
    for (final (index, child) in widget.children.indexed) {
      final key = child.key!;
      next.addAll(before[key] ?? []);
      final entry = old[key] ?? _RowEntry(key, child, entering: true);
      entry
        ..child = child
        ..leaving = false
        ..index = index
        ..count = widget.children.length;
      next.add(entry);
    }
    _entries = [...next, ...pending];
  }

  Widget _item(
    BuildContext context,
    int index,
    int count,
    Widget child,
    FluxListGroupStyle style,
  ) {
    final builder = widget.itemBuilder;
    final segmented = style.mode == FluxListMode.segmented;
    final Widget item;
    if (builder != null) {
      item = builder(context, index, count, child);
    } else if (segmented) {
      item = FluxListItem(
        index: index,
        count: count,
        color: widget.color,
        outerRadius: widget.outerRadius,
        innerRadius: widget.innerRadius,
        child: child,
      );
    } else {
      item = CustomPaint(
        foregroundPainter: index == 0
            ? null
            : _LinedSegmentPainter(
                divider: FluxDivider.listSideOf(
                  context,
                  color: style.dividerColor,
                ),
                insets: widget.dividerInsets.resolve(
                  Directionality.of(context),
                ),
              ),
        child: FluxSurface(kind: FluxSurfaceKind.clear, child: child),
      );
    }
    return Padding(
      padding: EdgeInsets.only(
        top: index > 0 && (segmented || builder != null) ? widget.gap : 0,
      ),
      child: item,
    );
  }

  Widget _staticItem(
    BuildContext context,
    int index,
    Widget child,
    FluxListGroupStyle style,
  ) {
    final item = _item(context, index, widget.children.length, child, style);
    final key = child.key;
    // 混排时保留有标识的行，插入临时说明不会丢失原有的焦点和草稿。
    if (key == null) return item;
    return _RowPresence(key: ValueKey(key), child: item);
  }

  @override
  Widget build(BuildContext context) {
    final style = FluxListGroupStyle.of(context);
    final column = Column(
      mainAxisSize: widget.mainAxisSize,
      children: [
        if (!_keyed)
          for (final (index, child) in widget.children.indexed)
            _staticItem(context, index, child, style)
        else
          for (final entry in _entries)
            _RowPresence(
              key: ValueKey(entry.key),
              visible: !entry.leaving,
              enter: entry.entering,
              animate: _animate,
              onHidden: () {
                if (mounted && entry.leaving) {
                  setState(() => _entries.remove(entry));
                }
              },
              child: _item(
                context,
                entry.index,
                entry.count,
                entry.child,
                style,
              ),
            ),
      ],
    );
    if (widget.itemBuilder != null || style.mode == FluxListMode.segmented) {
      return column;
    }
    final rows = FluxListItemSurface.independent(child: column);
    if (style.mode == FluxListMode.flat) return rows;
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    return FluxSurface(
      color: widget.color ?? style.background ?? scheme.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedSuperellipseBorder(
        borderRadius: theme.shapes.borderRadius(widget.outerRadius),
        side: BorderSide(color: style.borderColor ?? scheme.outlineVariant),
      ),
      child: rows,
    );
  }
}

class _RowPresence extends StatefulWidget {
  const _RowPresence({
    super.key,
    this.visible = true,
    this.enter = false,
    this.animate = false,
    this.onHidden,
    required this.child,
  });
  final bool visible;
  final bool enter;
  final bool animate;
  final VoidCallback? onHidden;
  final Widget child;
  @override
  State<_RowPresence> createState() => _RowPresenceState();
}

class _RowPresenceState extends State<_RowPresence>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Animation<double> _curve = const AlwaysStoppedAnimation(1);

  // 保持子树层级稳定，首次实际增删时才申请逐帧回调。
  AnimationController _create(double value) {
    final controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      value: value,
    );
    _curve = controller.drive(CurveTween(curve: Curves.easeInOutCubic));
    controller.addStatusListener((status) {
      if (status == AnimationStatus.dismissed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !widget.visible) widget.onHidden?.call();
        });
      }
    });
    return controller;
  }

  @override
  void initState() {
    super.initState();
    if (widget.enter && widget.animate) _controller = _create(0)..forward();
  }

  @override
  void didUpdateWidget(_RowPresence oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.animate) {
      _controller?.value = widget.visible ? 1 : 0;
    } else if (widget.visible != oldWidget.visible) {
      final controller = _controller ??= _create(1);
      widget.visible ? controller.forward() : controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: !widget.visible,
    child: ExcludeFocus(
      excluding: !widget.visible,
      child: ExcludeSemantics(
        excluding: !widget.visible,
        child: SizeTransition(
          sizeFactor: _curve,
          alignment: Alignment.topCenter,
          child: FadeTransition(opacity: _curve, child: widget.child),
        ),
      ),
    ),
  );
}

/// 分段卡片组中的单个条目块
///
/// 根据 [index] / [count] 决定上下圆角，并按主题的 [FluxListGroupStyle]
/// 呈现：分段模式为独立色块，描边模式为整组细线框里的一段，平铺模式不画
/// 容器。[FluxListGroup] 内部使用它；懒加载列表（ListView.builder）
/// 中也可直接按索引使用，各模式的外观与 [FluxListGroup] 一致。
class FluxListItem extends StatelessWidget {
  final int index;
  final int count;
  final double outerRadius;
  final double innerRadius;

  /// 底色（含选中、高亮等状态色）。缺省时分段模式取 cardTheme，描边模式
  /// 取 [FluxListGroupStyle.background]，平铺模式透明。
  final Color? color;

  /// 分段模式下与下一项的间距，画在条目下方；懒加载列表逐项使用时传入。
  /// 描边、平铺模式条目之间以细线分隔，不留缝（实际值见 [gapOf]）。
  final double gap;

  /// 与 [FluxListGroup.dividerInsets] 一致。仅使用起止方向。
  final EdgeInsetsDirectional dividerInsets;

  /// 叠在条目轮廓上的描边（例如选中态）
  final BorderSide side;

  /// 整行表示当前选项时保持选中轮廓。开关值和局部高亮不代表行选择。
  final bool selected;

  final Widget child;

  const FluxListItem({
    super.key,
    required this.index,
    required this.count,
    this.outerRadius = FluxListItemShapes.defaultOuterRadius,
    this.innerRadius = FluxListItemShapes.defaultInnerRadius,
    this.color,
    this.gap = 0,
    this.dividerInsets = FluxListGroup.defaultDividerInsets,
    this.side = BorderSide.none,
    this.selected = false,
    required this.child,
  });

  /// 当前模式下条目之间实际留出的间距。
  static double gapOf(BuildContext context, double gap) =>
      FluxListGroupStyle.of(context).mode == FluxListMode.segmented ? gap : 0;

  /// 条目静止时的圆角。整行操作共用外层的动态裁剪。
  static BorderRadius borderRadiusOf(
    BuildContext context, {
    required int index,
    required int count,
    double outerRadius = FluxListItemShapes.defaultOuterRadius,
    double innerRadius = FluxListItemShapes.defaultInnerRadius,
  }) {
    final theme = FluxTheme.of(context);
    final segmented =
        FluxListGroupStyle.of(context).mode == FluxListMode.segmented;
    return FluxListItemShapes.segmented(
      theme.shapes,
      index: index,
      count: count,
      outerRadius: outerRadius,
      innerRadius: segmented ? innerRadius : 0,
    ).rest;
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    final style = FluxListGroupStyle.of(context);
    if (style.mode == FluxListMode.segmented) {
      final item = FluxListItemSurface(
        shapes: FluxListItemShapes.segmented(
          theme.shapes,
          index: index,
          count: count,
          outerRadius: outerRadius,
          innerRadius: innerRadius,
        ),
        selected: selected,
        side: side,
        child: FluxSurface(
          color: color ?? theme.cardTheme.color ?? scheme.surfaceContainerLow,
          child: child,
        ),
      );
      return index < count - 1 && gap > 0
          ? Padding(
              padding: EdgeInsets.only(bottom: gap),
              child: item,
            )
          : item;
    }

    final outlined = style.mode == FluxListMode.outlined;
    final shape = RoundedSuperellipseBorder(
      borderRadius: borderRadiusOf(
        context,
        index: index,
        count: count,
        outerRadius: outerRadius,
      ),
      side: side,
    );
    return CustomPaint(
      foregroundPainter: _LinedSegmentPainter(
        divider: index > 0
            ? FluxDivider.listSideOf(context, color: style.dividerColor)
            : null,
        insets: dividerInsets.resolve(Directionality.of(context)),
        outline: outlined ? style.borderColor ?? scheme.outlineVariant : null,
        first: index == 0,
        last: index == count - 1,
        radius: theme.shapes.radius(outerRadius),
      ),
      child: FluxSurface(
        color:
            color ??
            (outlined
                ? style.background ?? scheme.surface
                : FluxSwatches.transparent),
        clipBehavior: Clip.antiAlias,
        shape: shape,
        child: FluxListItemSurface.independent(child: child),
      ),
    );
  }
}

/// 描边 / 平铺模式下单个条目的线：顶部分隔线，以及整组外框落在本条目
/// 范围内的那一段（外框按整组形状绘制、裁剪到本条目，逐项拼起来就是
/// 一个连续的框）。
class _LinedSegmentPainter extends CustomPainter {
  _LinedSegmentPainter({
    required this.divider,
    required this.insets,
    this.outline,
    this.first = false,
    this.last = false,
    this.radius = Radius.zero,
  });

  final BorderSide? divider;
  final EdgeInsets insets;
  final Color? outline;
  final bool first;
  final bool last;
  final Radius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final outline = this.outline;
    if (outline != null) {
      // 不是组首 / 组尾的一侧向外延伸一个圆角，圆角就落在本条目之外
      final reach = radius.y * 2 + 1;
      final frame = Rect.fromLTRB(
        0.5,
        first ? 0.5 : -reach,
        size.width - 0.5,
        last ? size.height - 0.5 : size.height + reach,
      );
      canvas
        ..save()
        ..clipRect(bounds)
        ..drawRSuperellipse(
          RSuperellipse.fromRectAndRadius(frame, radius),
          Paint()
            ..color = outline
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        )
        ..restore();
    }
    final divider = this.divider;
    if (divider != null && size.width > insets.horizontal && !size.isEmpty) {
      canvas.drawRect(
        Rect.fromLTRB(insets.left, 0, size.width - insets.right, divider.width),
        Paint()
          ..color = divider.color
          ..isAntiAlias = false,
      );
    }
  }

  @override
  bool shouldRepaint(_LinedSegmentPainter old) =>
      old.divider != divider ||
      old.insets != insets ||
      old.outline != outline ||
      old.first != first ||
      old.last != last ||
      old.radius != radius;
}
