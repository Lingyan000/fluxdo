import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'flux_adaptive.dart';
import 'flux_bar_surface.dart';
import 'flux_divider.dart';
import 'flux_motion.dart';
import 'flux_navigation_bar.dart';
import 'flux_shapes.dart';
import 'flux_swatch.dart';
import 'flux_tab_controller.dart';
import 'flux_theme.dart';
import 'flux_theme_extension.dart';
import 'motion.dart';
import 'segment_track.dart';

enum FluxTabAlignment { start, fill }

enum FluxTabIndicatorSize { tab, label }

@immutable
class FluxTabStyle extends FluxThemeExtension<FluxTabStyle> {
  const FluxTabStyle({
    this.indicator,
    this.indicatorSize,
    this.labelColor,
    this.unselectedLabelColor,
    this.dividerColor,
    this.labelStyle,
  });
  final Decoration? indicator;
  final FluxTabIndicatorSize? indicatorSize;
  final Color? labelColor;
  final Color? unselectedLabelColor;
  final Color? dividerColor;
  final TextStyle? labelStyle;

  @override
  FluxTabStyle copyWith({
    Decoration? indicator,
    FluxTabIndicatorSize? indicatorSize,
    Color? labelColor,
    Color? unselectedLabelColor,
    Color? dividerColor,
    TextStyle? labelStyle,
  }) => FluxTabStyle(
    indicator: indicator ?? this.indicator,
    indicatorSize: indicatorSize ?? this.indicatorSize,
    labelColor: labelColor ?? this.labelColor,
    unselectedLabelColor: unselectedLabelColor ?? this.unselectedLabelColor,
    dividerColor: dividerColor ?? this.dividerColor,
    labelStyle: labelStyle ?? this.labelStyle,
  );

  @override
  FluxTabStyle lerp(covariant FluxTabStyle? other, double t) => other == null
      ? this
      : FluxTabStyle(
          indicator: t < .5 ? indicator : other.indicator,
          indicatorSize: t < .5 ? indicatorSize : other.indicatorSize,
          labelColor: Color.lerp(labelColor, other.labelColor, t),
          unselectedLabelColor: Color.lerp(
            unselectedLabelColor,
            other.unselectedLabelColor,
            t,
          ),
          dividerColor: Color.lerp(dividerColor, other.dividerColor, t),
          labelStyle: TextStyle.lerp(labelStyle, other.labelStyle, t),
        );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxTabStyle &&
          indicator == other.indicator &&
          indicatorSize == other.indicatorSize &&
          labelColor == other.labelColor &&
          unselectedLabelColor == other.unselectedLabelColor &&
          dividerColor == other.dividerColor &&
          labelStyle == other.labelStyle;

  @override
  int get hashCode => Object.hash(
    indicator,
    indicatorSize,
    labelColor,
    unselectedLabelColor,
    dividerColor,
    labelStyle,
  );
}

extension FluxTabStyleDefaults on FluxThemeData {
  FluxTabStyle get tabBarTheme =>
      extension<FluxTabStyle>() ?? const FluxTabStyle();
}

class FluxTab extends StatelessWidget implements PreferredSizeWidget {
  const FluxTab({super.key, this.text, this.icon, this.child, this.height = 48})
    : assert((text == null) != (child == null)),
      assert(icon == null || text != null);

  static const _iconSize = 18.0;
  static const _gap = 8.0;
  final String? text;
  final Widget? icon;
  final Widget? child;
  final double height;

  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    final label =
        child ?? Text(text!, overflow: TextOverflow.ellipsis, maxLines: 1);
    return SizedBox(
      height: height,
      child: Center(
        widthFactor: 1,
        child: icon == null
            ? label
            : Row(
                mainAxisSize: MainAxisSize.min,
                spacing: _gap,
                children: [
                  ExcludeSemantics(
                    child: IconTheme.merge(
                      data: const IconThemeData(size: _iconSize),
                      child: icon!,
                    ),
                  ),
                  Flexible(child: label),
                ],
              ),
      ),
    );
  }
}

/// 标签栏的几何信息来自排版后的热区和文字。指示条按页面位置插值，滚动不触发整栏布局。
class FluxTabBar extends StatefulWidget implements PreferredSizeWidget {
  const FluxTabBar({
    super.key,
    required this.tabs,
    this.controller,
    this.isScrollable = false,
    this.tabAlignment,
    this.labelPadding,
    this.labelColor,
    this.unselectedLabelColor,
    this.labelStyle,
    this.unselectedLabelStyle,
    this.feedbackRadius,
    this.indicator,
    this.indicatorSize,
    this.dividerColor,
    double? dividerHeight,
  }) : _dividerHeight = dividerHeight,
       _segmented = false,
       _sliding = null,
       onReselect = null,
       minimumSegmentWidths = null,
       tabActionBuilder = null,
       trackPadding = EdgeInsets.zero;

  /// 少量同级视图共用一个轨道，选中块和横向分页共用进度。
  /// 热区占满整行，轨道与滑块向内收，和相邻工具、列表留出间距。
  const FluxTabBar.segmented({
    super.key,
    required this.tabs,
    this.controller,
    this.trackPadding = const EdgeInsets.symmetric(horizontal: 12),
    this.minimumSegmentWidths,
    this.tabActionBuilder,
    this.labelColor,
    this.unselectedLabelColor,
    this.labelStyle,
    this.unselectedLabelStyle,
  }) : _segmented = true,
       _sliding = null,
       onReselect = null,
       isScrollable = false,
       tabAlignment = FluxTabAlignment.fill,
       labelPadding = minimumSegmentWidths == null
           ? const EdgeInsets.symmetric(horizontal: 12)
           : EdgeInsets.zero,
       feedbackRadius = null,
       indicator = null,
       indicatorSize = FluxTabIndicatorSize.tab,
       dividerColor = null,
       _dividerHeight = 0;

  /// 内容宽度不一的文字栏目。只画一块随分页滑动的底色，横拖留给栏目滚动。
  FluxTabBar.sliding({
    super.key,
    required List<String> labels,
    required Color indicatorColor,
    required RoundedSuperellipseBorder indicatorShape,
    this.controller,
    this.onReselect,
    this.trackPadding = const EdgeInsets.symmetric(horizontal: 12),
    this.labelColor,
    this.unselectedLabelColor,
    this.labelStyle = const TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w600,
    ),
    this.unselectedLabelStyle = const TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w500,
    ),
  }) : _segmented = false,
       _sliding = (color: indicatorColor, shape: indicatorShape),
       tabs = [
         for (final label in labels)
           FluxTab(text: label, height: slidingHeight),
       ],
       minimumSegmentWidths = null,
       tabActionBuilder = null,
       isScrollable = true,
       tabAlignment = FluxTabAlignment.start,
       labelPadding = const EdgeInsets.symmetric(horizontal: 14),
       feedbackRadius = indicatorShape.borderRadius,
       indicator = null,
       indicatorSize = FluxTabIndicatorSize.tab,
       dividerColor = null,
       _dividerHeight = 0;

  static const slidingHeight = 40.0;
  static const _slidingInset = EdgeInsets.symmetric(vertical: 4);
  final ({Color color, RoundedSuperellipseBorder shape})? _sliding;
  final VoidCallback? onReselect;
  final bool _segmented;

  /// 自定义内容的最小热区宽度（含留白）。能等分时仍等分，否则按内容分配。
  final List<double>? minimumSegmentWidths;

  /// 自定义整格操作，复用默认切页回调，避免同一格出现两个焦点和读屏操作。
  final Widget? Function(
    int index,
    bool selected,
    VoidCallback activate,
    Widget child,
  )?
  tabActionBuilder;
  final EdgeInsetsGeometry trackPadding;
  final List<Widget> tabs;
  final FluxTabController? controller;
  final bool isScrollable;
  final FluxTabAlignment? tabAlignment;
  final EdgeInsetsGeometry? labelPadding;
  final Color? labelColor;
  final Color? unselectedLabelColor;
  final TextStyle? labelStyle;
  final TextStyle? unselectedLabelStyle;
  final BorderRadiusGeometry? feedbackRadius;
  final Decoration? indicator;
  final FluxTabIndicatorSize? indicatorSize;
  final Color? dividerColor;
  final double? _dividerHeight;

  /// 沿用默认的 1dp 分隔区。独立使用时绘制区域细线，嵌入顶栏时由顶栏负责。
  /// 显式传入宽度时优先使用该值，传 0 隐藏。
  double get dividerHeight => _dividerHeight ?? 1;

  @override
  Size get preferredSize => Size.fromHeight(
    tabs.fold<double>(
      _sliding == null ? 48 : slidingHeight,
      (height, tab) => tab is PreferredSizeWidget
          ? math.max(height, tab.preferredSize.height)
          : height,
    ),
  );

  @override
  State<FluxTabBar> createState() => _FluxTabBarState();
}

class _FluxTabBarState extends State<FluxTabBar> {
  final _scroll = ScrollController();
  final _track = GlobalKey();
  final _slots = <GlobalKey>[];
  final _labels = <GlobalKey>[];
  FluxTabController? _tabs;
  int _selected = -1;
  bool get _scrollable =>
      widget.isScrollable && widget.tabAlignment != FluxTabAlignment.fill;

  void _bind() {
    final tabs = widget.controller ?? FluxDefaultTabController.of(context);
    assert(tabs.length == widget.tabs.length);
    if (tabs == _tabs && widget.tabs.length == _slots.length) return;
    _tabs?.removeListener(_onChange);
    _tabs = tabs..addListener(_onChange);
    _selected = tabs.index;
    for (final list in [_slots, _labels]) {
      if (list.length > tabs.length) list.removeRange(tabs.length, list.length);
      while (list.length < tabs.length) {
        list.add(GlobalKey());
      }
    }
    _reveal(jump: true);
  }

  void _onChange() {
    final index = _tabs!.index;
    if (_selected == index) return;
    setState(() => _selected = index);
    _reveal();
  }

  void _reveal({bool jump = false}) {
    // 滑动栏目由 _SegmentViewport 直接跟随分页位置，避免两次滚动。
    if (widget._sliding != null) return;
    if (!_scrollable && !_scroll.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || _selected >= _slots.length) return;
      final item = _slots[_selected].currentContext?.findRenderObject();
      if (item == null || !item.attached) return;
      _scroll.position.ensureVisible(
        item,
        alignment: .5,
        duration: jump || isReducedMotionEnabled(context)
            ? Duration.zero
            : FluxMotion.controlDuration,
        curve: FluxMotion.controlCurve,
      );
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(FluxTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bind();
    if (widget.isScrollable != oldWidget.isScrollable) _reveal(jump: true);
  }

  @override
  void dispose() {
    _tabs?.removeListener(_onChange);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final defaults = theme.tabBarTheme;
    final tabs = _tabs!;
    final segmented = widget._segmented;
    final selected =
        widget.labelColor ?? defaults.labelColor ?? theme.colors.selectedForeground;
    final normal =
        widget.unselectedLabelColor ??
        defaults.unselectedLabelColor ??
        theme.colors.secondary;
    final baseStyle =
        widget.labelStyle ??
        defaults.labelStyle ??
        (segmented ? theme.textTheme.titleSmall : null);
    final label = theme.text.label.merge(baseStyle);
    final idle = theme.text.label.merge(
      widget.unselectedLabelStyle ?? baseStyle,
    );
    final reduced = isReducedMotionEnabled(context);
    final selectedText = label.copyWith(
      color: selected,
      fontWeight: segmented && widget.labelStyle == null
          ? FontWeight.w600
          : null,
    );
    final normalText = idle.copyWith(color: normal);
    final size =
        widget.indicatorSize ??
        defaults.indicatorSize ??
        FluxTabIndicatorSize.label;
    final height = widget.preferredSize.height;
    final radius =
        widget.feedbackRadius ??
        theme.shapes.borderRadius(segmented ? FluxShapes.fullThreshold : 10);

    void activate(int index) {
      if (index == tabs.index) {
        widget.onReselect?.call();
        return;
      }
      tabs.animateTo(index, duration: reduced ? Duration.zero : null);
    }

    Widget slot(int index, List<double>? edges) {
      final active = _selected == index;
      final content = Padding(
        padding:
            widget.labelPadding ??
            EdgeInsets.symmetric(horizontal: _scrollable ? 16 : 8),
        child: Center(
          widthFactor: _scrollable ? 1 : null,
          child: ValueListenableBuilder<double>(
            valueListenable: tabs.selectionAt(index),
            child: KeyedSubtree(key: _labels[index], child: widget.tabs[index]),
            builder: (context, progress, child) {
              final visual = segmented
                  ? SegmentTrack.previewOf(context, index) ?? progress
                  : progress;
              final text = TextStyle.lerp(normalText, selectedText, visual)!;
              return IconTheme.merge(
                data: IconThemeData(color: text.color, fill: visual),
                child: DefaultTextStyle(
                  style: text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  child: segmented
                      ? SegmentTrack.pressContent(context, index, child!)
                      : child!,
                ),
              );
            },
          ),
        ),
      );
      final action = widget.tabActionBuilder?.call(
        index,
        active,
        () => activate(index),
        content,
      );
      final item = action != null
          ? MergeSemantics(
              key: _slots[index],
              child: Semantics(selected: active, child: action),
            )
          : FluxActionSurface(
              key: _slots[index],
              selected: active,
              onTap: () => activate(index),
              feedbackBuilder: (states, child) {
                if (segmented) {
                  return SegmentTrack.feedback(states, radius, child);
                }
                final layer = FluxStateLayer(
                  shape: RoundedSuperellipseBorder(borderRadius: radius),
                  states: states,
                  child: child,
                );
                if (widget._sliding != null) {
                  return Padding(
                    padding: FluxTabBar._slidingInset,
                    child: layer,
                  );
                }
                return layer;
              },
              child: content,
            );
      if (edges != null) {
        return SizedBox(width: edges[index + 1] - edges[index], child: item);
      }
      return _scrollable ? item : Expanded(child: item);
    }

    Widget row([List<double>? edges]) => Row(
      mainAxisSize: _scrollable ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (var i = 0; i < widget.tabs.length; i++) slot(i, edges)],
    );
    if (widget._sliding case final slide?) {
      final widths = _labelWidths(context, selectedText, normalText);
      return SizedBox(
        height: height,
        child: Padding(
          padding: widget.trackPadding,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final edges = [0.0];
              for (final w in widths) {
                edges.add(edges.last + math.min(width, math.max(60.0, w)));
              }
              final content = CustomPaint(
                painter: SegmentIndicatorPainter(
                  count: widths.length,
                  edges: edges,
                  position: tabs.animation!,
                  direction: Directionality.of(context),
                  color: slide.color,
                  shape: slide.shape,
                  inset: FluxTabBar._slidingInset,
                ),
                child: row(edges),
              );
              if (edges.last <= width) {
                return Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: content,
                );
              }
              return _SegmentViewport(
                tabs: tabs,
                width: width,
                edges: edges,
                child: content,
              );
            },
          ),
        ),
      );
    }
    if (segmented) {
      final indicator = theme.navigationBarTheme.selection(radius);
      final widths = widget.minimumSegmentWidths;
      assert(widths == null || widths.length == widget.tabs.length);
      final minWidth = widths == null
          ? _labelWidths(
                  context,
                  selectedText,
                  normalText,
                ).fold<double>(theme.density.minTarget, math.max) *
                widget.tabs.length
          : 0.0;
      final count = widget.tabs.length;
      final desktop = FluxAdaptive.of(context).platform.isDesktopPlatform;
      // 桌面短栏目收在内容中心。给计数、菜单箭头和放大的文字留出实测宽度，
      // 父栏更窄时仍按原来的规则分配或横滚。
      final preferredWidth = desktop
          ? math.max(288.0, 112.0 * count)
          : 220.0 * count;
      final requiredWidth = widths == null
          ? minWidth
          : widths.fold<double>(0, (sum, width) => sum + width);
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth:
                (desktop
                    ? math.max(preferredWidth, requiredWidth)
                    : preferredWidth) +
                widget.trackPadding.horizontal,
          ),
          child: Padding(
            padding: widget.trackPadding,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final edges = widths == null
                    ? null
                    : _segmentEdges(widths, width);
                if (edges != null && edges.last > width) {
                  return SegmentTrack(
                    count: widget.tabs.length,
                    edges: edges,
                    position: tabs.animation!,
                    height: height,
                    radius: radius,
                    selectedColor: selected,
                    indicator: indicator,
                    viewport: (child) => _SegmentViewport(
                      tabs: tabs,
                      width: width,
                      edges: edges,
                      child: child,
                    ),
                    child: row(edges),
                  );
                }
                if (minWidth > constraints.maxWidth) {
                  // 横拖交给滚动容器。点击和正文翻页仍驱动同一条滑块。
                  return NotificationListener<ScrollMetricsNotification>(
                    onNotification: (event) {
                      if (event.depth == 0) _reveal(jump: true);
                      return false;
                    },
                    child: SingleChildScrollView(
                      controller: _scroll,
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: minWidth,
                        child: SegmentTrack(
                          count: widget.tabs.length,
                          position: tabs.animation!,
                          height: height,
                          radius: radius,
                          selectedColor: selected,
                          indicator: indicator,
                          child: row(),
                        ),
                      ),
                    ),
                  );
                }
                return SegmentTrack.draggable(
                  edges: edges,
                  values: [
                    for (final (index, tab) in widget.tabs.indexed)
                      (
                        tabs,
                        tab.key ??
                            (tab is FluxTab ? tab.text : null) ??
                            _slots[index],
                      ),
                  ],
                  selectedIndex: _selected,
                  onSelected: activate,
                  height: height,
                  tabs: tabs,
                  radius: radius,
                  selectedColor: selected,
                  indicator: indicator,
                  child: row(edges),
                );
              },
            ),
          ),
        ),
      );
    }
    final track = CustomPaint(
      key: _track,
      foregroundPainter: _TabPainter(
        controller: tabs,
        track: _track,
        anchors: size == FluxTabIndicatorSize.tab ? _slots : _labels,
        indicator: widget.indicator ?? defaults.indicator,
        direction: Directionality.of(context),
        radius: theme.shapes.radius(3),
        color: selected,
      ),
      child: row(),
    );
    final divider = FluxDivider.regionSideOf(context);
    final width =
        widget._dividerHeight ??
        (FluxBarSurface.containsBar(context) ? 0.0 : divider.width);
    return SizedBox(
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: width <= 0
              ? null
              : Border(
                  bottom: divider.copyWith(
                    color: widget.dividerColor ?? defaults.dividerColor,
                    width: width,
                  ),
                ),
        ),
        child: _scrollable
            ? SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                controller: _scroll,
                child: track,
              )
            : track,
      ),
    );
  }

  // 先尝试等分，其次按内容分配剩余宽度。需要横滚时让首屏停在完整栏目边界。
  List<double>? _segmentEdges(List<double> widths, double width) {
    if (widths.every((w) => w <= width / widths.length)) return null;
    var used = 0.0;
    var visible = 0;
    for (final w in widths) {
      if (used + w > width) break;
      used += w;
      visible++;
    }
    var extra = visible == 0 ? 0.0 : (width - used) / visible;
    if (visible < widths.length) {
      // 长译文可能独占一屏，不能把前一屏的留白也加到它身上。
      extra = math.min(extra, math.max(0.0, width - widths.reduce(math.max)));
    }
    final edges = [0.0];
    for (final w in widths) {
      edges.add(edges.last + w + extra);
    }
    if (visible == widths.length) edges.last = width;
    return edges;
  }

  // 两种字重都预留足够的宽度，切页过程中不会反复切换横滚与等分。
  List<double> _labelWidths(
    BuildContext context,
    TextStyle active,
    TextStyle idle,
  ) {
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    );
    final bold = MediaQuery.boldTextOf(context);
    final padding =
        widget.labelPadding!.horizontal +
        (widget._segmented ? SegmentTrack.inset.horizontal : 0);
    final widths = <double>[];
    try {
      for (final tab in widget.tabs.whereType<FluxTab>()) {
        if (tab.text == null) continue;
        var width = 0.0;
        final icon = tab.icon == null ? 0.0 : FluxTab._iconSize + FluxTab._gap;
        for (final style in [active, idle]) {
          painter.text = TextSpan(
            text: tab.text,
            style: bold ? style.copyWith(fontWeight: FontWeight.bold) : style,
          );
          painter.layout();
          width = math.max(
            width,
            painter.width.ceilToDouble() + icon + padding,
          );
        }
        widths.add(width);
      }
    } finally {
      painter.dispose();
    }
    return widths;
  }
}

/// 长栏目列表可独立横滚。翻页时按同一进度平移，尽量让末端标签完整可见。
class _SegmentViewport extends StatefulWidget {
  const _SegmentViewport({
    required this.tabs,
    required this.edges,
    required this.width,
    required this.child,
  });

  final FluxTabController tabs;
  final List<double> edges;
  final double width;
  final Widget child;

  @override
  State<_SegmentViewport> createState() => _SegmentViewportState();
}

class _SegmentViewportState extends State<_SegmentViewport> {
  late final _scroll = ScrollController(
    keepScrollOffset: false,
    initialScrollOffset: _offset,
  );
  bool _following = false;
  int? _manualIndex;
  double _manualOffset = 0;

  double get _max => widget.edges.last - widget.width;

  double _target(int index) {
    final edges = widget.edges;
    final center = (edges[index] + edges[index + 1] - widget.width) / 2;
    final ideal = center.clamp(0.0, _max);
    var nearest = 0.0;
    for (final edge in edges) {
      final x = edge - widget.width;
      if ((x - ideal).abs() < (nearest - ideal).abs()) nearest = x;
    }
    // 视口比两项还窄时，优先保证当前项本身不被裁掉。
    if (nearest > edges[index] || nearest + widget.width < edges[index + 1]) {
      return ideal;
    }
    return nearest;
  }

  double get _offset {
    final page = widget.tabs.animation!.value.clamp(
      0.0,
      widget.tabs.length - 1.0,
    );
    final start = _manualIndex;
    final end = widget.tabs.index;
    // 手动横滚后点按远处的栏目，从当前视口直接到落点，避免先滚回旧页。
    if (start != null && start != end && widget.tabs.indexIsChanging) {
      final t = ((page - start) / (end - start)).clamp(0.0, 1.0);
      return _manualOffset + (_target(end) - _manualOffset) * t;
    }
    final a = start == page.floor() ? _manualOffset : _target(page.floor());
    final b = start == page.ceil() ? _manualOffset : _target(page.ceil());
    return a + (b - a) * (page - page.floor());
  }

  void _follow() {
    if (!_scroll.hasClients) return;
    final page = widget.tabs.animation!.value;
    if (_manualIndex != null &&
        (widget.tabs.indexIsChanging
            ? page == widget.tabs.index
            : (page - _manualIndex!).abs() >= 1)) {
      _manualIndex = null;
    }
    final offset = _offset;
    if (_scroll.offset == offset) return;
    _following = true;
    _scroll.jumpTo(offset);
    _following = false;
  }

  @override
  void initState() {
    super.initState();
    widget.tabs.animation!.addListener(_follow);
  }

  @override
  void didUpdateWidget(_SegmentViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tabs != oldWidget.tabs) {
      oldWidget.tabs.animation?.removeListener(_follow);
      widget.tabs.animation!.addListener(_follow);
    } else if (widget.width == oldWidget.width &&
        listEquals(widget.edges, oldWidget.edges)) {
      return;
    }
    _manualIndex = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _follow();
    });
  }

  @override
  void dispose() {
    widget.tabs.animation?.removeListener(_follow);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    return ListenableBuilder(
      listenable: _scroll,
      builder: (context, child) {
        final offset = _scroll.hasClients ? _scroll.offset : _offset;
        Color edge(double remaining) => FluxSwatches.white.withValues(
          alpha: 1 - (remaining / 24).clamp(0.0, 1.0),
        );
        return ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => LinearGradient(
            begin: AlignmentDirectional.centerStart.resolve(direction),
            end: AlignmentDirectional.centerEnd.resolve(direction),
            colors: [
              edge(offset),
              FluxSwatches.white,
              FluxSwatches.white,
              edge(_max - offset),
            ],
            stops: const [0, .091, .909, 1],
          ).createShader(bounds),
          child: child,
        );
      },
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (event) {
          if (!_following && event.depth == 0) {
            _manualIndex = widget.tabs.index;
            _manualOffset = event.metrics.pixels.clamp(0.0, _max);
          }
          return false;
        },
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          controller: _scroll,
          child: SizedBox(width: widget.edges.last, child: widget.child),
        ),
      ),
    );
  }
}

class _TabPainter extends CustomPainter {
  _TabPainter({
    required this.controller,
    required this.track,
    required this.anchors,
    required this.indicator,
    required this.direction,
    required this.color,
    required this.radius,
  }) : super(repaint: controller.animation);
  final FluxTabController controller;
  final GlobalKey track;
  final List<GlobalKey> anchors;
  final Decoration? indicator;
  final TextDirection direction;
  final Color color;
  final Radius radius;

  Rect? _bounds(int i, RenderBox root, Size size) {
    final box = anchors[i].currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return null;
    final origin = box.localToGlobal(Offset.zero, ancestor: root);
    final width = math.max(24.0, box.size.width);
    return Rect.fromLTWH(
      origin.dx + (box.size.width - width) / 2,
      0,
      width,
      size.height,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (anchors.isEmpty || size.isEmpty) return;
    final page = (controller.animation?.value ?? controller.index.toDouble())
        .clamp(0.0, anchors.length - 1.0);
    final root = track.currentContext?.findRenderObject() as RenderBox?;
    if (root == null) return;
    final left = _bounds(page.floor(), root, size);
    if (left == null) return;
    final right = page.ceil() == page.floor()
        ? left
        : _bounds(page.ceil(), root, size) ?? left;
    final rect = Rect.lerp(left, right, page - page.floor())!;
    if (rect.isEmpty) return;
    if (indicator case final decoration?) {
      final painter = decoration.createBoxPainter(() {});
      try {
        painter.paint(
          canvas,
          rect.topLeft,
          ImageConfiguration(size: rect.size, textDirection: direction),
        );
      } finally {
        painter.dispose();
      }
    } else {
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(rect.left, rect.bottom - 3, rect.width, 3),
          topLeft: radius,
          topRight: radius,
        ),
        Paint()..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_TabPainter oldDelegate) =>
      controller != oldDelegate.controller ||
      indicator != oldDelegate.indicator ||
      direction != oldDelegate.direction ||
      anchors != oldDelegate.anchors ||
      color != oldDelegate.color ||
      radius != oldDelegate.radius;
}
