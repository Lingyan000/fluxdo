import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';

import 'flux_theme.dart';

/// 给每个页面提供不透明的页面背景（自定义背景图、主题纹理等），画在路由
/// 转场之内。阅读内容通过 [contentColor] 透出背景，覆盖内容的栏用
/// [PageBackdrop] 遮挡滚动内容，弹层使用自己的表面色。
class PageBackgroundScope extends InheritedWidget {
  const PageBackgroundScope({
    super.key,
    required this.backgroundBuilder,
    this.transparentContent = true,
    required super.child,
  });

  /// 为 null 时不铺背景，切换时不会重建页面内容。
  final WidgetBuilder? backgroundBuilder;

  /// 通铺的背景从阅读内容透出。只装饰边缘的背景保留卡片、正文的原有底色。
  final bool transparentContent;

  static PageBackgroundScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PageBackgroundScope>();

  /// 当前是否铺着页面背景（栏、标题栏据此决定透明还是不透明）。
  static bool isActive(BuildContext context) =>
      maybeOf(context)?.backgroundBuilder != null;

  /// 卡片及其骨架屏需要透出通铺背景时才设为透明。
  static bool isContentTransparent(BuildContext context) {
    final scope = maybeOf(context);
    return scope != null &&
        scope.backgroundBuilder != null &&
        scope.transparentContent;
  }

  /// 阅读内容的基础填充色。只为需要通铺的背景让出底色。
  /// 选中、高亮等状态色在此基础上叠加，遮挡层通过 [PageBackdrop] 绘制。
  static Color contentColor(BuildContext context, Color fallback) =>
      isContentTransparent(context) ? const Color(0x00000000) : fallback;

  @override
  bool updateShouldNotify(PageBackgroundScope oldWidget) =>
      backgroundBuilder != oldWidget.backgroundBuilder ||
      transparentContent != oldWidget.transparentContent;
}

class RoutePageBackground extends StatefulWidget {
  const RoutePageBackground({
    super.key,
    required this.child,
    this.independent = false,
  });
  final Widget child;

  /// 独立移动的整页前景以自身为原点，普通分栏仍与外层共用一幅背景。
  final bool independent;

  @override
  State<RoutePageBackground> createState() => _RoutePageBackgroundState();
}

class _RoutePageBackgroundState extends State<RoutePageBackground> {
  final _pageKey = GlobalKey();
  late final _local = _PageSpace(_pageKey);

  @override
  Widget build(BuildContext context) {
    final scope = PageBackgroundScope.maybeOf(context);
    final builder = scope?.backgroundBuilder;
    final shared = builder != null && !scope!.transparentContent;
    final parent = shared && !widget.independent
        ? context.dependOnInheritedWidgetOfExactType<_PageBackgroundHost>()
        : null;
    final viewport = shared ? Overlay.maybeOf(context) : null;
    return _PageBackgroundHost(
      viewport: viewport,
      space: parent == null
          ? _local
          : viewport == null || viewport == parent.viewport
          ? parent.space
          : _PageSpace(
              _pageKey,
              outer: (space: parent.space, viewport: viewport),
            ),
      child: Stack(
        key: _pageKey,
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: RepaintBoundary(
                  child: builder == null
                      ? const SizedBox.shrink()
                      : parent != null
                      ? const PageBackdrop()
                      : Builder(builder: builder),
                ),
              ),
            ),
          ),
          widget.child,
        ],
      ),
    );
  }
}

/// 分栏共用整页的图案，但每个路由的背景和吸顶条都要随本页一起移动。
/// 以导航器的固定视口衔接两套坐标，跳过视口与页面之间的转场变换。
class _PageSpace {
  const _PageSpace(this.pageKey, {this.outer});

  final GlobalKey pageKey;
  final ({_PageSpace space, OverlayState viewport})? outer;

  Offset originOf(RenderBox box) {
    final page = pageKey.currentContext?.findRenderObject();
    if (page is! RenderBox || !page.attached) {
      return box.localToGlobal(Offset.zero);
    }
    final local = box.localToGlobal(Offset.zero, ancestor: page);
    final anchor = outer;
    if (anchor == null || !anchor.viewport.mounted) return local;
    final view = anchor.viewport.context.findRenderObject();
    if (view is! RenderBox || !view.attached) return local;
    return anchor.space.originOf(view) + local;
  }
}

class _PageBackgroundHost extends InheritedWidget {
  const _PageBackgroundHost({
    required this.space,
    required this.viewport,
    required super.child,
  });

  final _PageSpace space;
  final OverlayState? viewport;

  @override
  bool updateShouldNotify(_PageBackgroundHost oldWidget) =>
      space != oldWidget.space || viewport != oldWidget.viewport;
}

/// 「页面底」区域：需要遮住下方滚动内容、又应当看起来就是页面本身的
/// 地方（可收起的标题栏、吸顶标签条、窗格底等）。
///
/// 没有页面背景时填页面底色；有页面背景时画一份与整页对齐的背景副本，
/// 纹理和图片与周围连成一片，同时挡住下面的内容。渐隐带可以把它包在
/// `ShaderMask` 里使用。
class PageBackdrop extends StatelessWidget {
  const PageBackdrop({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final builder = PageBackgroundScope.maybeOf(context)?.backgroundBuilder;
    final Widget fill = builder == null
        ? ColoredBox(color: FluxTheme.of(context).colors.page)
        : IgnorePointer(
            child: ExcludeSemantics(
              child: _AlignedBackdrop(
                space: context
                    .dependOnInheritedWidgetOfExactType<_PageBackgroundHost>()
                    ?.space,
                pageSize: MediaQuery.sizeOf(context),
                child: Builder(builder: builder),
              ),
            ),
          );
    final content = child;
    if (content == null) return fill;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(child: fill),
        content,
      ],
    );
  }
}

class _AlignedBackdrop extends SingleChildRenderObjectWidget {
  const _AlignedBackdrop({
    required this.space,
    required this.pageSize,
    required super.child,
  });

  final _PageSpace? space;
  final Size pageSize;

  @override
  _RenderAlignedBackdrop createRenderObject(BuildContext context) =>
      _RenderAlignedBackdrop(space, pageSize);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderAlignedBackdrop renderObject,
  ) {
    renderObject
      ..space = space
      ..pageSize = pageSize;
  }
}

/// 子节点（页面背景）按整页尺寸布局，绘制时平移到与页面原点对齐，
/// 再裁剪到自身区域。
class _RenderAlignedBackdrop extends RenderProxyBox {
  _RenderAlignedBackdrop(this._space, this._pageSize);

  _PageSpace? _space;
  set space(_PageSpace? value) {
    if (value == _space) return;
    _space = value;
    markNeedsPaint();
  }

  Size _pageSize;
  set pageSize(Size value) {
    if (value == _pageSize) return;
    _pageSize = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    child?.layout(BoxConstraints.tight(_pageSize));
    size = constraints.biggest;
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      false;

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null || size.isEmpty) {
      layer = null;
      return;
    }
    final origin = _space?.originOf(this) ?? localToGlobal(Offset.zero);
    layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      (context, offset) => context.paintChild(child, offset - origin),
      oldLayer: layer as ClipRectLayer?,
    );
  }
}

/// PageRouteBuilder bypasses PageTransitionsTheme. Put the wallpaper in its
/// page as well, so custom clipping/motion also moves the wallpaper correctly.
/// Non-opaque viewers and popups intentionally keep showing the underlying page.
mixin PageBackgroundRoute<T> on PageRoute<T> {
  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final page = super.buildPage(context, animation, secondaryAnimation);
    return opaque ? RoutePageBackground(child: page) : page;
  }
}
