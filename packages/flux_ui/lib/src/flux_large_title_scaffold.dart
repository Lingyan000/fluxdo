import 'package:flutter/widgets.dart';

import 'blur_transition.dart';
import 'flux_bar_surface.dart';
import 'flux_motion.dart';
import 'flux_page_bar.dart';
import 'flux_scaffold.dart';
import 'flux_scroll_metrics.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 大标题随正文滚动，工具和可选的分段栏固定在顶部。
/// [scrollBody] 由页面将实测遮挡高度加入滚动内容的顶部留白。
class FluxLargeTitleScaffold extends StatefulWidget {
  const FluxLargeTitleScaffold({
    super.key,
    required this.title,
    this.actions = const [],
    this.centerTitle,
    this.maxContentWidth,
    this.bottom,
    this.body,
    this.scrollBody,
  }) : assert((body == null) != (scrollBody == null));

  final String title;
  final List<Widget> actions;
  final bool? centerTitle;

  /// 大标题与限宽后的设置列表使用相同的起点。
  final double? maxContentWidth;
  final PreferredSizeWidget? bottom;
  final Widget? body;
  final Widget Function(double topInset)? scrollBody;

  @override
  State<FluxLargeTitleScaffold> createState() => _FluxLargeTitleScaffoldState();
}

class _FluxLargeTitleScaffoldState extends State<FluxLargeTitleScaffold>
    with TickerProviderStateMixin {
  late final _heading = FluxLargeTitleController(this);
  final _nested = GlobalKey<NestedScrollViewState>();

  // 只读取内层正文的位置。翻页过程中两侧都可能在屏幕上，停稳后只剩当前页。
  bool _syncUnderlay(Notification event) {
    // 筛选和窗口变大可能直接缩短列表，此时只有尺寸通知，没有滚动手势。
    if (event is ScrollUpdateNotification ||
        event is ScrollEndNotification ||
        event is ScrollMetricsNotification) {
      final inner = _nested.currentState?.innerController;
      _heading.scrolledUnder.value =
          inner != null &&
          inner.positions.any((p) => p.extentAboveViewport > 0);
    }
    return false;
  }

  @override
  void dispose() {
    _heading.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.bottom case final tabs?) {
      return _withTabs(context, tabs);
    }
    return FluxScaffold(
      appBar: FluxPageBar(
        title: _heading.compactTitle(context, widget.title),
        scrolledUnder: _heading.scrolledUnder,
        actions: widget.actions,
        centerTitle: widget.centerTitle,
      ),
      body: widget.body == null ? null : _directory(0),
      scrollBody: widget.scrollBody == null ? null : _directory,
    );
  }

  Widget _limitWidth(Widget child) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: widget.maxContentWidth ?? double.infinity,
      ),
      child: SizedBox(width: double.infinity, child: child),
    ),
  );

  // 工具行、大标题和分段始终由同一个栏面绘制，仅中间的标题区收起。
  Widget _withTabs(BuildContext context, PreferredSizeWidget tabs) {
    final style = FluxBarTheme.of(context);
    final mode =
        style.backgroundMode ??
        (widget.scrollBody != null
            ? FluxBarBackground.blur
            : FluxBarBackground.solid);
    final under = widget.scrollBody != null && mode.showsContentBehind(context);
    final safe = MediaQuery.paddingOf(context);
    final toolbar =
        safe.top + (style.toolbarHeight ?? FluxPageBar.standardHeight);
    final pinned = toolbar + tabs.preferredSize.height;
    final compact = _heading.compactTitle(context, widget.title);
    final strip = Column(
      children: [
        Expanded(
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.bottomCenter,
              maxHeight: double.infinity,
              child: _heading.largeTitle(context, widget.title),
            ),
          ),
        ),
        SizedBox(height: tabs.preferredSize.height, child: tabs),
      ],
    );

    // 以同样的宽度和字号测量展开高度，折叠时只改变标题的可见区域。
    final header = SliverResizingHeader(
      minExtentPrototype: SizedBox(height: pinned),
      maxExtentPrototype: ExcludeSemantics(
        child: Padding(
          padding: EdgeInsets.fromLTRB(safe.left, pinned, safe.right, 0),
          child: _limitWidth(_heading._titleMeasure(context, widget.title)),
        ),
      ),
      child: FluxBarTheme(
        data: style.copyWith(backgroundMode: mode),
        child: LayoutBuilder(
          builder: (context, bounds) => FluxPageBar(
            title: compact,
            scrolledUnder: _heading.scrolledUnder,
            actions: widget.actions,
            centerTitle: widget.centerTitle,
            bottom: PreferredSize(
              preferredSize: Size.fromHeight(bounds.maxHeight - toolbar),
              child: _limitWidth(strip),
            ),
          ),
        ),
      ),
    );
    final content = widget.body ?? widget.scrollBody!(under ? pinned : 0);
    return FluxScaffold(
      body: _nestedView(
        (context, _) => [
          SliverOverlapAbsorber(
            handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
            sliver: header,
          ),
        ],
        Builder(
          builder: (context) => MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: Padding(
              padding: EdgeInsets.only(top: under ? 0 : pinned),
              child: content,
            ),
          ),
        ),
      ),
    );
  }

  Widget _directory(double topInset) => _nestedView(
    (context, _) => [
      SliverToBoxAdapter(
        child: Transform.translate(
          offset: Offset(0, topInset),
          child: _limitWidth(_heading.largeTitle(context, widget.title)),
        ),
      ),
    ],
    widget.body ?? widget.scrollBody!(topInset),
  );

  Widget _nestedView(
    NestedScrollViewHeaderSliversBuilder header,
    Widget content,
  ) {
    // 外层只消费标题高度。正文继续使用自己的顶栏留白，短列表也能折叠，
    // 分页共用同一个标题，滚回首行后才展开。
    return NestedScrollView(
      key: _nested,
      controller: _heading,
      physics: _heading.physics,
      // 外层只负责折叠标题。快速松手时，即使没有越界，外层也会收到
      // 带速度的结束通知。只让内层正文响应拉伸，避免连同吸顶工具栏一起变形。
      scrollBehavior: ScrollConfiguration.of(
        context,
      ).copyWith(scrollbars: false, overscroll: false),
      headerSliverBuilder: header,
      body: NotificationListener<Notification>(
        onNotification: _syncUnderlay,
        child: content,
      ),
    );
  }
}

/// 大标题跟随滚动，栏内标题只在跨过交接点时启动弹簧。
class FluxLargeTitleController extends ScrollController {
  FluxLargeTitleController(TickerProvider vsync)
    : _large = AnimationController(vsync: vsync, value: 1),
      _small = FluxCompactTitleController(vsync: vsync),
      super(keepScrollOffset: false) {
    addListener(_syncTitle);
  }

  static const _padding = EdgeInsets.fromLTRB(28, 4, 28, 12);

  final _label = GlobalKey();
  final AnimationController _large;
  final FluxCompactTitleController _small;
  final scrolledUnder = ValueNotifier(false);
  bool _compact = false;
  double _extent = 0;
  double get headingExtent => _extent;
  late final ScrollPhysics physics = _HeadingPhysics(() => _extent);

  void resetTitle() {
    _compact = false;
    scrolledUnder.value = false;
    _small.value = 0;
    _large.value = 1;
  }

  void _syncTitle() {
    final context = _label.currentContext;
    final box = context?.findRenderObject();
    if (context == null || box is! RenderBox || !box.hasSize || !hasClients) {
      return;
    }
    final height = box.size.height;
    if (height <= 0) return;
    _extent = height + _padding.vertical;
    // 交接按文字实际行高计算，不计上下留白和搜索框高度。
    final fade = (position.extentAboveViewport * 3 / height).clamp(0.0, 1.0);
    final compact = fade >= 1;
    final reduced = isReducedMotionEnabled(context);
    final large = reduced ? (compact ? 0.0 : 1.0) : 1 - fade;
    if (_large.value != large) _large.value = large;
    if (_compact == compact) return;
    _compact = compact;
    _small.setVisible(compact, reduced: reduced);
  }

  Widget compactTitle(BuildContext context, String title) =>
      _small.transition(context, Text(title));

  Widget _text(BuildContext context, String title) {
    final theme = FluxTheme.of(context);
    return Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: (theme.textTheme.headlineMedium ?? theme.text.title).copyWith(
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _titleMeasure(BuildContext context, String title) =>
      Padding(padding: _padding, child: _text(context, title));

  Widget largeTitle(BuildContext context, String title) {
    return Padding(
      padding: _padding,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: BlurFadeTransition(
          animation: _large,
          initialScale: 1,
          maxSigma: 8,
          blurEnabled: FluxCompactTitleController.blurEnabledOf(context),
          tileMode: TileMode.decal,
          child: Semantics(
            key: _label,
            header: true,
            child: _text(context, title),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    scrolledUnder.dispose();
    _small.dispose();
    _large.dispose();
    super.dispose();
  }
}

/// 先让平台处理惯性与越界回弹。惯性结束后，仅在标题行程内就近吸附。
class _HeadingPhysics extends ScrollPhysics {
  const _HeadingPhysics(this.extent, {super.parent});

  final ValueGetter<double> extent;

  @override
  _HeadingPhysics applyTo(ScrollPhysics? ancestor) =>
      _HeadingPhysics(extent, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final motion = super.createBallisticSimulation(position, velocity);
    if (motion != null || position.outOfRange) return motion;
    final height = extent();
    final offset = position.pixels - position.minScrollExtent;
    if (offset <= 0 || offset >= height) return null;
    final end = position.minScrollExtent + (offset < height / 2 ? 0 : height);
    if (end > position.maxScrollExtent) return null;
    return ScrollSpringSimulation(
      const FluxSpring(dampingRatio: 1, stiffness: 2500).description,
      position.pixels,
      end,
      0,
      tolerance: toleranceFor(position),
    );
  }
}

/// 页面决定大小标题的交接时机，顶栏标题共用上移、对焦和退场动效。
class FluxCompactTitleController extends AnimationController {
  FluxCompactTitleController({required super.vsync, bool visible = false})
    : super(value: visible ? 1 : 0);

  // 临界阻尼，进入响应 300ms，反向退出 150ms。刚度为 (2π / 响应秒数)²。
  static const _show = FluxSpring(dampingRatio: 1, stiffness: 438.65);
  static const _hide = FluxSpring(dampingRatio: 1, stiffness: 1754.6);

  void setVisible(bool visible, {required bool reduced}) {
    final target = visible ? 1.0 : 0.0;
    if (reduced) {
      value = target;
    } else {
      (visible ? _show : _hide).animateTo(this, target);
    }
  }

  static bool blurEnabledOf(BuildContext context) =>
      (FluxBarTheme.of(context).backgroundMode ?? FluxBarBackground.blur) ==
      FluxBarBackground.blur;

  Widget transition(BuildContext context, Widget child) => BlurFadeTransition(
    animation: this,
    initialScale: 1,
    maxSigma: 4,
    blurEnabled: blurEnabledOf(context),
    tileMode: TileMode.decal,
    slideOffset: Offset(0, 20 / MediaQuery.devicePixelRatioOf(context)),
    child: child,
  );
}
