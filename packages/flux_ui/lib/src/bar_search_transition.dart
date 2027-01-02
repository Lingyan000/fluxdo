import 'package:flutter/widgets.dart';

import 'blur_transition.dart';
import 'flux_motion.dart';
import 'flux_search_bar.dart';
import 'flux_theme.dart';
import 'motion.dart';

const _duration = Duration(milliseconds: 340);
final _curve = FluxMotion.slowEffects.curveFor(_duration);

/// 搜索区首次跟随输入框渐显，输入、翻页和刷新只更新内容，不重复播放入场。
class FluxSearchResultsTransition extends StatelessWidget {
  const FluxSearchResultsTransition({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: isReducedMotionEnabled(context) ? Duration.zero : _duration,
    curve: _curve,
    child: child,
    builder: (context, t, child) => IgnorePointer(
      ignoring: t < .5,
      child: Opacity(
        opacity: const Interval(.32, 1).transform(t),
        child: child,
      ),
    ),
  );
}

/// 标在顶栏中打开页内搜索的操作上。以实际图标位置为起点，允许两侧增减操作。
class FluxSearchAnchor extends StatelessWidget {
  const FluxSearchAnchor({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final host = context
        .findAncestorStateOfType<_SearchToolbarTransitionState>();
    if (host == null) return child;
    return FadeTransition(
      key: host._anchor,
      opacity: host._sourceOpacity,
      child: child,
    );
  }
}

/// 只交接工具行，滚动状态、顶栏材质和安全区继续由同一份页面顶栏持有。
class SearchToolbarTransition extends StatefulWidget {
  const SearchToolbarTransition({
    super.key,
    required this.field,
    required this.child,
  });

  final FluxSearchBar? field;
  bool get searching => field != null;
  final Widget child;

  @override
  State<SearchToolbarTransition> createState() =>
      _SearchToolbarTransitionState();
}

class _SearchToolbarTransitionState extends State<SearchToolbarTransition>
    with SingleTickerProviderStateMixin {
  final _anchor = GlobalKey();
  late final _progress = AnimationController(
    vsync: this,
    duration: _duration,
    value: widget.searching ? 1 : 0,
  );
  late final _sourceOpacity = ReverseAnimation(
    _progress.drive(CurveTween(curve: const Interval(0, .09))),
  );
  late final _titleOpacity = ReverseAnimation(
    _progress.drive(
      CurveTween(curve: const Interval(0, .54, curve: Curves.easeInOut)),
    ),
  );
  double? _origin;
  Widget? _previous;
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = isReducedMotionEnabled(context);
    if (_reduced && _previous != null) {
      _previous = null;
      _progress.value = widget.searching ? 1 : 0;
    }
  }

  void _measureOrigin() {
    final button = _anchor.currentContext?.findRenderObject() as RenderBox?;
    final bar = context.findRenderObject() as RenderBox?;
    if (button == null || !button.hasSize || bar == null || !bar.hasSize) {
      _origin = null;
      return;
    }
    final center = button.localToGlobal(
      button.size.center(Offset.zero),
      ancestor: bar,
    );
    _origin = Directionality.of(context) == TextDirection.rtl
        ? bar.size.width - center.dx
        : center.dx;
  }

  @override
  void didUpdateWidget(SearchToolbarTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.searching == oldWidget.searching) return;
    final target = widget.searching ? 1.0 : 0.0;
    if (_reduced) {
      _progress.value = target;
      return;
    }
    // 在旧行还没有缩放时测量一次。反向途中沿用同一起点，避免再次测量缩小的按钮。
    if (_previous == null && widget.searching) {
      _measureOrigin();
    } else if (_previous == null) {
      // 搜索期间可能旋转屏幕、切换操作组或读过命中楼层。复用正常栏重新布局的结果。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !widget.searching) _measureOrigin();
      });
    } else if (widget.searching) {
      // 中途重开时编辑器没卸载；等退场层释放焦点限制后再激活。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.field?.autofocus == true) {
          widget.field?.focusNode?.requestFocus();
        }
      });
    }
    _previous = oldWidget.child;
    _progress.animateTo(target, curve: _curve).then((_) {
      if (mounted) setState(() => _previous = null);
    });
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  Widget _entry(Widget child, {required bool search}) {
    final inactive = widget.searching != search;
    final blur = !search && isBlurTransitionEnabled(context);
    return ExcludeSemantics(
      key: ValueKey(search),
      excluding: inactive,
      child: ExcludeFocus(
        excluding: inactive,
        child: IgnorePointer(
          ignoring: inactive,
          child: search
              ? child
              : AnimatedBuilder(
                  animation: _titleOpacity,
                  child: child,
                  builder: (context, toolbar) {
                    final t = _titleOpacity.value;
                    return IgnorePointer(
                      ignoring: t < .5,
                      child: BlurFadeTransition.frame(
                        opacity: t,
                        scale: t == 0 ? 1 : .93 + .07 * t,
                        sigma: blur && t > 0
                            ? BlurTransitionPreset.content.maxSigma * (1 - t)
                            : 0,
                        tileMode: TileMode.decal,
                        child: toolbar!,
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final normal = widget.searching ? _previous : widget.child;
    final search = widget.searching ? widget.child : _previous;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (normal != null) _entry(normal, search: false),
        if (search != null) _entry(search, search: true),
      ],
    );
  }
}

/// 输入控件从第一帧就按最终宽度排版，只改变绘制范围，避免挤压光标和选区。
class SearchToolbarField extends StatelessWidget {
  const SearchToolbarField({
    super.key,
    required this.inset,
    required this.child,
  });

  final double inset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final host = context
        .findAncestorStateOfType<_SearchToolbarTransitionState>()!;
    final direction = Directionality.of(context);
    final radius = FluxTheme.of(
      context,
    ).shapes.borderRadius(999).resolve(direction);
    final rtl = direction == TextDirection.rtl;
    return AnimatedBuilder(
      animation: host._progress,
      child: child,
      builder: (context, child) {
        final t = host._progress.value;
        final origin = host._origin;
        final dx = origin == null
            ? 0.0
            : (origin - inset - FluxSearchBar.iconCenter) * (rtl ? -1 : 1);
        return Opacity(
          opacity: origin == null ? t : const Interval(0, .09).transform(t),
          child: Transform.translate(
            offset: Offset(dx * (1 - t), 0),
            child: ClipRSuperellipse(
              clipBehavior: t == 1 || origin == null
                  ? Clip.none
                  : Clip.antiAlias,
              clipper: _SearchClip(t, rtl, radius),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

class _SearchClip extends CustomClipper<RSuperellipse> {
  const _SearchClip(this.t, this.rtl, this.radius);
  final double t;
  final bool rtl;
  final BorderRadius radius;

  @override
  RSuperellipse getClip(Size size) {
    final width = size.height + (size.width - size.height) * t;
    return radius.toRSuperellipse(
      Rect.fromLTWH(rtl ? size.width - width : 0, 0, width, size.height),
    );
  }

  @override
  bool shouldReclip(_SearchClip oldClipper) =>
      t != oldClipper.t || rtl != oldClipper.rtl || radius != oldClipper.radius;
}

/// 等搜索框让出位置，再显现完整的关闭按钮与底色。
class SearchToolbarClose extends StatelessWidget {
  const SearchToolbarClose({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final host = context
        .findAncestorStateOfType<_SearchToolbarTransitionState>()!;
    final visible = host._progress.drive(
      CurveTween(curve: const Interval(.60, .97, curve: Curves.easeInOut)),
    );
    return SlideTransition(
      position: Tween(
        begin: const Offset(1.1, 0),
        end: Offset.zero,
      ).animate(host._progress),
      textDirection: Directionality.of(context),
      child: BlurFadeTransition(
        preset: BlurTransitionPreset.micro,
        animation: visible,
        initialScale: .78,
        child: AnimatedBuilder(
          animation: visible,
          child: child,
          builder: (context, button) =>
              IgnorePointer(ignoring: visible.value < .5, child: button),
        ),
      ),
    );
  }
}
