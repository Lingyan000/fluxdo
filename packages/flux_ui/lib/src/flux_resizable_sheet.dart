import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/widgets.dart';

import 'flux_sheet_corners.dart';
import 'flux_bar_surface.dart';
import 'flux_platform_view_clip.dart';
import 'flux_sheet_header.dart';
import 'flux_sheet_scaffold.dart';
import 'flux_theme.dart';
import 'motion.dart';
import 'sheet_scroll_edge.dart';

/// 面板自身滑到关闭位置后，交由最近的弹层宿主退出。
class FluxSheetDismissNotification extends Notification {
  const FluxSheetDismissNotification({this.restore});

  /// 宿主拦截关闭时让已被拖至零高度的面板回到预览档。
  final VoidCallback? restore;
}

/// 直接打开到大档的面板。由路由负责下滑关闭，内容自行避让键盘和底部手势区。
/// 将 [builder] 收到的圆角交给 [FluxSheetScaffold.borderRadius]。
class FluxExpandedSheet extends StatelessWidget {
  const FluxExpandedSheet({super.key, required this.builder});

  final Widget Function(BuildContext context, BorderRadius radius) builder;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final top = FluxSheetCorners.topInsetOf(context);
      final corners = FluxSheetCorners.of(context, width: bounds.maxWidth);
      return Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: SizedBox(
          height: math.max(0, bounds.maxHeight - top),
          child: builder(context, corners.expanded),
        ),
      );
    },
  );
}

/// 列表加载、为空或出错时仍接住滚动控制器，保留拖动与点击切换高度的能力。
class FluxSheetPlaceholder extends StatelessWidget {
  const FluxSheetPlaceholder({
    super.key,
    required this.controller,
    this.topInset = 0,
    required this.child,
  });

  final ScrollController controller;
  final double topInset;
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomScrollView(
    controller: controller,
    slivers: [
      if (topInset > 0) PinnedHeaderSliver(child: SizedBox(height: topInset)),
      SliverFillRemaining(hasScrollBody: false, child: Center(child: child)),
    ],
  );
}

/// 视口延伸到面板顶部。将实际遮挡高度留在列表开头，包含拖柄、标题与固定工具行。
typedef FluxSheetScrollBodyBuilder = Widget Function(
  BuildContext context,
  ScrollController controller,
  double topInset,
);

/// 子页独立持有标题、操作和正文。外壳只保留高度、拖柄和安全区。
typedef FluxSheetPageBuilder =
    Widget Function({
      required String title,
      required List<Widget> actions,
      required VoidCallback onBack,
      required Widget child,
    });

abstract interface class FluxSheetNavigation {
  bool get canGoBack;
  Widget buildPages(
    Widget root,
    FluxSheetPageBuilder buildPage, {
    required BorderRadius borderRadius,
  });
}

/// 两档可拖动的模态面板。由外层路由处理安全区顶部、遮罩与最终关闭。
/// 正文直接提供内容，拖柄和滚动视口共用同一个面板高度。
/// 外层弹窗应允许内容撑满并关闭自身的拖拽手势。见 docs/component-guidelines.md「弹层标题与退出」。
class FluxResizableSheet extends StatefulWidget {
  const FluxResizableSheet({
    super.key,
    required String this.title,
    required Widget Function(BuildContext, VoidCallback) this.builder,
    this.headerBackground = FluxBarBackground.blur,
    this.actions = const [],
    this.navigation,
    this.onClose,
    this.onRevealChanged,
    this.footer,
    this.minInitialHeight = 0,
    this.initiallyExpanded = false,
  }) : initialSize = .5,
       showTitleDivider = false,
       contentPadding = EdgeInsets.zero,
       _titleWidget = null,
       headerBottom = null,
       scrollBody = null,
       _scrollableBuilder = null,
       assert(minInitialHeight >= 0);

  /// 长列表直接使用面板提供的滚动控制器，保留惰性构建、索引定位和滚动位置。
  const FluxResizableSheet.scrollable({
    super.key,
    Widget? title,
    ScrollableWidgetBuilder? builder,
    this.scrollBody,
    this.headerBottom,
    this.headerBackground = FluxBarBackground.blur,
    this.actions = const [],
    this.initialSize = .5,
    this.showTitleDivider = false,
    this.contentPadding = EdgeInsets.zero,
    this.footer,
    this.navigation,
    this.onClose,
    this.onRevealChanged,
    this.minInitialHeight = 0,
    this.initiallyExpanded = false,
  }) : _titleWidget = title,
       _scrollableBuilder = builder,
       title = null,
       builder = null,
       assert((builder == null) != (scrollBody == null)),
       assert(headerBottom == null || scrollBody != null),
       assert(scrollBody == null || !showTitleDivider),
       assert(initialSize > 0 && initialSize <= 1),
       assert(minInitialHeight >= 0);

  final FluxSheetNavigation? navigation;
  final FluxBarBackground headerBackground;

  /// 内嵌宿主可接管关闭按钮和下拉退出。默认交给面板路由。
  final VoidCallback? onClose;
  final String? title;
  final Widget? _titleWidget;
  final ScrollableWidgetBuilder? _scrollableBuilder;

  /// 与普通 builder 二选一。列表使用内部留白，滚动时可经过顶栏后方。
  final FluxSheetScrollBodyBuilder? scrollBody;

  /// 分段器等固定工具与标题共享同一块背景。
  final PreferredSizeWidget? headerBottom;
  final List<Widget> actions;

  /// 预览高度占比。设为 1 时只保留展开档和下拉关闭，列表仍可交接滚动。
  final double initialSize;
  final bool showTitleDivider;
  final EdgeInsetsGeometry contentPadding;

  /// 多拉出一行时显示后续内容，退回预览时收起，期间的小幅反向不触发切换。
  final ValueChanged<bool>? onRevealChanged;
  final Widget? footer;

  /// 预览时希望容纳的高度，含标题和操作区，不含系统安全区。
  final double minInitialHeight;
  final bool initiallyExpanded;

  /// 正文可以在展开详情时请求更多空间。改变面板高度不会重建正文。
  final Widget Function(BuildContext context, VoidCallback expand)? builder;

  @override
  State<FluxResizableSheet> createState() => _FluxResizableSheetState();
}

class _FluxResizableSheetState extends State<FluxResizableSheet>
    with SingleTickerProviderStateMixin {
  final _sheet = DraggableScrollableController();
  AnimationController? _pageMotion;
  double _rest = .5;
  double? _origin;
  List<double>? _stops;
  late final bool _initiallyExpanded = widget.initiallyExpanded;
  bool _reduceMotion = false;
  late bool _followPreview = !_initiallyExpanded;
  late bool _revealed = _initiallyExpanded;

  static const _duration = Duration(milliseconds: 260);

  @override
  void initState() {
    super.initState();
    _sheet.addListener(_onExtent);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = isReducedMotionEnabled(context);
  }

  @override
  void dispose() {
    _pageMotion?.dispose();
    _sheet.dispose();
    super.dispose();
  }

  void _onExtent() {
    if (!_sheet.isAttached) return;
    // 列表可能位于分页视口内，列表发出的滚动通知深度与面板层级无关。
    // 只有这个面板的控制器到达零高度时才交给宿主关闭。
    if (_sheet.size == 0) {
      if (widget.onClose case final close?) {
        close();
      } else {
        FluxSheetDismissNotification(
          restore: () => _settle(_rest),
        ).dispatch(context);
      }
      return;
    }
    if (widget.onRevealChanged == null || _rest == 1) {
      return;
    }
    final abovePreview = _sheet.size > _rest;
    if (abovePreview == _revealed) return;
    if (abovePreview &&
        _sheet.size < 1 &&
        _sheet.sizeToPixels(_sheet.size - _rest) < FluxSpacing.touchTarget) {
      return;
    }
    _revealed = abovePreview;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _revealed == abovePreview) {
        widget.onRevealChanged?.call(abovePreview);
      }
    });
  }

  // 用户拖动过后，视口保留的是上一次的比例。键盘改变可用高度时，
  // 预览仍需完整露出操作栏，已展开的面板则保持在顶部。
  void _updatePreview(double next) {
    if (_rest == next) return;
    final previous = _rest;
    _rest = next;
    if (!_sheet.isAttached || _origin != null) return;
    if (previous < 1) {
      _followPreview = (_sheet.size - previous).abs() < 1e-6;
    }
    if (_followPreview) _sheet.jumpTo(next);
  }

  void _settle(double target) {
    if (!_sheet.isAttached) return;
    _pageMotion?.stop();
    if (_reduceMotion || target == _sheet.size) {
      _sheet.jumpTo(target);
    } else if (widget.navigation?.canGoBack == true) {
      // animateTo 的时钟来自根页的滚动视口。子页覆盖它后，导航器会暂停
      // 根页动画，因此由始终可见的面板驱动归位，保留两个页面各自的滚动位置。
      final motion = _pageMotion ??= AnimationController(vsync: this)
        ..addListener(_movePage);
      motion.value = _sheet.size;
      motion.animateTo(target, duration: _duration, curve: Curves.easeOutCubic);
    } else {
      _sheet.animateTo(target, duration: _duration, curve: Curves.easeOutCubic);
    }
  }

  void _movePage() {
    if (_sheet.isAttached) _sheet.jumpTo(_pageMotion!.value);
  }

  void _expand() => _settle(1);

  void _start(DragStartDetails details) {
    if (!_sheet.isAttached) return;
    _pageMotion?.stop();
    _origin = _sheet.size > (1 + _rest) / 2 ? 1 : _rest;
    _sheet.jumpTo(_sheet.size);
  }

  void _move(DragUpdateDetails details) {
    if (!_sheet.isAttached) return;
    final offset = _sheet.pixelsToSize(details.delta.dy);
    final min = _origin == 1 && _rest < 1 ? _rest : .001;
    _sheet.jumpTo((_sheet.size - offset).clamp(min, 1.0));
  }

  void _cancel() {
    final origin = _origin;
    _origin = null;
    if (origin != null) _settle(origin);
  }

  void _release(DragEndDetails details) {
    final origin = _origin;
    _origin = null;
    if (origin == null || !_sheet.isAttached) return;
    final size = _sheet.size;
    final speed = details.primaryVelocity ?? 0;
    // 从大档下拉先回到预览，只有从预览明确下拉才关闭。
    if (origin == _rest &&
        (size < _rest * .6 || (speed > 700 && size < _rest))) {
      _settle(0);
    } else {
      final raise = speed.abs() > 420 ? speed < 0 : size > (1 + _rest) / 2;
      _settle(raise ? 1 : _rest);
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final safe = MediaQuery.paddingOf(context).bottom;
    final halfPixel = .5 / MediaQuery.devicePixelRatioOf(context);
    final content = widget.builder;
    final body = content == null
        ? null
        : Builder(builder: (context) => content(context, _expand));
    return Padding(
      // 大尺寸面板也与安全区顶部留开距离，保留当前页面的层级线索。
      padding: EdgeInsets.only(
        top: FluxSheetCorners.topInsetOf(context),
        bottom: keyboard,
      ),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final height = bounds.maxHeight;
          if (height <= 0) return const SizedBox.shrink();
          final corners = FluxSheetCorners.of(context, width: bounds.maxWidth);
          // 至少给顶栏、正文和操作区留出可点击的空间。横屏软键盘压缩
          // 视口时，把底部操作移入滚动区。两档相距不足一个热区时合并。
          const target = FluxSpacing.touchTarget;
          final pinnedHeight = (widget.footer == null ? 3 : 5) * target;
          // 自带滚动视口的列表不能再包一层滚动区，操作栏始终独立保留。
          final scrollFooter =
              body != null &&
              widget.footer != null &&
              height - safe < pinnedHeight;
          final preview = math.max(
            math.max(widget.minInitialHeight, pinnedHeight) + safe,
            height * widget.initialSize,
          );
          _updatePreview(height - preview < target ? 1 : preview / height);
          final travel = height * (1 - _rest);
          // 只有一个高度时仍可下拉关闭。键盘挤压空间时只压缩标题外部留白。
          final compact = height - safe < pinnedHeight;
          final bottom = widget.headerBottom;
          final headerInset = body == null && widget.scrollBody == null
              ? 0.0
              : FluxSheetHeader.heightOf(
                      context,
                      showDragHandle: true,
                      compact: compact,
                      hasRow:
                          widget.title != null ||
                          widget._titleWidget != null ||
                          widget.actions.isNotEmpty,
                    ) +
                    (bottom?.preferredSize.height ?? 0);
          final navigation = widget.navigation;
          final largeHeader = _header(expanded: true, compact: compact);
          final previewHeader = _rest < 1
              ? _header(expanded: false, compact: compact)
              : largeHeader;
          if (_stops?.first != _rest) _stops = _rest < 1 ? [_rest] : null;
          return DraggableScrollableSheet(
            controller: _sheet,
            initialChildSize: _initiallyExpanded ? 1 : _rest,
            minChildSize: 0,
            shouldCloseOnMinExtent: false,
            expand: false,
            snap: true,
            snapSizes: _stops,
            snapAnimationDuration: _reduceMotion
                ? const Duration(milliseconds: 1)
                : null,
            builder: (context, scroll) {
              final viewport =
                  widget.scrollBody?.call(context, scroll, headerInset) ??
                  widget._scrollableBuilder?.call(context, scroll) ??
                  CustomScrollView(
                    controller: scroll,
                    slivers: [
                      // 将实际遮挡高度交给视口，键盘聚焦与 ensureVisible 都停在栏下。
                      if (headerInset > 0)
                        PinnedHeaderSliver(
                          child: SizedBox(height: headerInset),
                        ),
                      SliverToBoxAdapter(
                        child: scrollFooter
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [body, widget.footer!],
                              )
                            : body,
                      ),
                    ],
                  );
              return LayoutBuilder(
                builder: (context, area) {
                  final room = height - area.maxHeight;
                  final fraction = travel > 0
                      ? (room / travel).clamp(0.0, 1.0)
                      : 0.0;
                  final gap = fraction * FluxSpacing.small;
                  final header = room == 0 ? largeHeader : previewHeader;
                  // 下拉关闭的最后一段只移动整块面板，避免标题、正文和底栏互相挤压。
                  final shellHeight = math.max(area.maxHeight, height * _rest);
                  final radius = corners.panel(
                    gap: gap,
                    // 仅到达大档才补底，不在靠近底边前逐帧削小圆角。
                    fillsBottom: room <= halfPixel,
                  );
                  return ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.topCenter,
                      minHeight: shellHeight,
                      maxHeight: shellHeight,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(gap, 0, gap, gap),
                        child: FluxSheetScaffold(
                          expandToFill: true,
                          pageHost: navigation == null
                              ? null
                              : (context, root) => _pages(
                                  context,
                                  navigation,
                                  root,
                                  borderRadius: radius,
                                  expanded: room == 0,
                                  compact: compact,
                                ),
                          overlayHeader: headerInset > 0,
                          headerBackground: widget.headerBackground,
                          borderRadius: radius,
                          // 列表自行处理行内边距，拖动时保持可用宽度不变。
                          showTitleDivider: widget.showTitleDivider,
                          contentPadding: widget.contentPadding.add(
                            EdgeInsets.symmetric(
                              horizontal:
                                  (body == null ? FluxSpacing.small : 22.0) -
                                  gap,
                            ),
                          ),
                          header: bottom == null
                              ? header
                              : Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    header,
                                    Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: FluxSpacing.small - gap,
                                      ),
                                      child: bottom,
                                    ),
                                  ],
                                ),
                          footer: scrollFooter ? null : widget.footer,
                          child: FluxPlatformViewRegion(
                            insets: EdgeInsets.only(top: headerInset),
                            child: viewport,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }

  VoidCallback? _toggle(bool expanded) => _rest == 1
      ? null
      : expanded
      ? () => _settle(_rest)
      : _expand;

  Widget _pages(
    BuildContext context,
    FluxSheetNavigation navigation,
    Widget root, {
    required BorderRadius borderRadius,
    required bool expanded,
    required bool compact,
  }) {
    final color = FluxTheme.of(context).colorScheme.surface;
    return Stack(
      fit: StackFit.expand,
      children: [
        navigation.buildPages(
          ColoredBox(color: color, child: root),
          ({
            required title,
            required actions,
            required onBack,
            required child,
          }) => ColoredBox(
            color: color,
            child: Column(
              children: [
                _header(
                  expanded: expanded,
                  compact: compact,
                  pageTitle: title,
                  actions: actions,
                  onBack: onBack,
                ),
                Expanded(
                  child: SheetScrollEdge(
                    mode: widget.headerBackground,
                    enabled: !widget.showTitleDivider,
                    color: color,
                    child: child,
                  ),
                ),
              ],
            ),
          ),
          borderRadius: borderRadius,
        ),
        // 拖柄属于整张面板，不随水平切页移动，也不重复创建手势区。
        Positioned(
          top: FluxSheetHeader.gripTop(compact),
          left: FluxBarActionGroup.inset,
          right: FluxBarActionGroup.inset,
          child: _dragTarget(
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: _toggle(expanded),
              child: const FluxSheetGrip(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _header({
    required bool expanded,
    required bool compact,
    String? pageTitle,
    List<Widget>? actions,
    VoidCallback? onBack,
  }) {
    final title = pageTitle ?? widget.title;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: FluxBarActionGroup.inset),
      child: _dragTarget(
        FluxSheetHeader(
          title: pageTitle != null
              ? Text(pageTitle)
              : widget._titleWidget ?? (title == null ? null : Text(title)),
          actions: actions ?? widget.actions,
          showCloseButton: true,
          // 根页也位于内层导航器中。关闭操作必须回到面板宿主。
          onClose: widget.onClose ?? () => Navigator.of(context).maybePop(),
          onBack: onBack,
          showDragHandle: true,
          externalDragHandle: widget.navigation != null,
          compact: compact,
          expanded: _rest < 1 ? expanded : null,
          onToggle: _toggle(expanded),
        ),
      ),
    );
  }

  Widget _dragTarget(Widget child) {
    // 拖动胜出后，系统取消指针也可能触发 onVerticalDragEnd。先恢复起始档，
    // 使随后的结束回调不会把这次取消当成甩动或关闭。
    return Listener(
      onPointerCancel: (_) => _cancel(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragStart: _start,
        onVerticalDragUpdate: _move,
        onVerticalDragEnd: _release,
        onVerticalDragCancel: _cancel,
        child: child,
      ),
    );
  }
}
