// 跨平台高跟手页面转场实现（5 档风格 + 配套 delegatedTransition）。
//
// 统一保证：
// 1. 全程保持恒定子树拓扑，状态切换不卸载重建页面 Element；
// 2. 监听 Navigator.userGestureInProgressNotifier，手势拖动与甩出收尾期间
//    自动切入 linearTransition（1:1 严格线性跟手，零曲线跳帧）；
// 3. 每种风格提供对应静态 delegatedTransition，搜索页等非同构下层路由同步
//    退让且在原生预测返回卡片期间锁止零位移，彻底杜绝黑边与松手跳变；
// 4. 除 zoomFade 新页局部透明度外，其余风格全程零整页 saveLayer，保障 120Hz。

import 'package:flutter/widgets.dart';
import 'package:flutter/physics.dart';
import 'package:flux_ui/flux_ui.dart';

import 'interaction_sheet_navigator.dart';
import 'page_transition_style.dart';
import 'predictive_back_coordinator.dart';
import 'ui_shapes.dart';

part 'parallax_transition.dart';

/// 根据 [PageTransitionStyle] 返回对应的正向入场时长。
Duration pageTransitionDurationFor(PageTransitionStyle style) =>
    switch (style) {
      PageTransitionStyle.slideParallax => _parallaxDuration,
      PageTransitionStyle.depthCard => const Duration(milliseconds: 340),
      PageTransitionStyle.coverSlide => const Duration(milliseconds: 320),
      PageTransitionStyle.zoomFade => const Duration(milliseconds: 280),
      PageTransitionStyle.none => Duration.zero,
    };

/// 根据 [PageTransitionStyle] 返回对应的反向退场时长。
Duration pageReverseTransitionDurationFor(PageTransitionStyle style) =>
    switch (style) {
      PageTransitionStyle.slideParallax => _parallaxDuration,
      PageTransitionStyle.depthCard => const Duration(milliseconds: 300),
      PageTransitionStyle.coverSlide => const Duration(milliseconds: 280),
      PageTransitionStyle.zoomFade => const Duration(milliseconds: 240),
      PageTransitionStyle.none => Duration.zero,
    };

/// 返回各转场风格对应的静态 [DelegatedTransitionBuilder]。
///
/// 使用顶层/静态函数 tear-off 保证相同风格的同构路由间 `delegatedTransition ==`
/// 成立（零额外包裹），跨路由类型（如搜索页）才启用对应委派动画。
DelegatedTransitionBuilder? delegatedTransitionFor(PageTransitionStyle style) =>
    switch (style) {
      PageTransitionStyle.slideParallax => _delegatedSlideParallax,
      PageTransitionStyle.depthCard => _delegatedDepthCard,
      PageTransitionStyle.coverSlide => _delegatedStationary,
      PageTransitionStyle.zoomFade => _delegatedZoomFade,
      PageTransitionStyle.none => _delegatedStationary,
    };

Widget? _delegatedSlideParallax(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  bool allowSnapshotting,
  Widget? child,
) => _DelegatedSecondaryTransition(
  route: ModalRoute.of(context),
  style: PageTransitionStyle.slideParallax,
  secondaryAnimation: secondaryAnimation,
  child: child ?? const SizedBox.shrink(),
);

Widget? _delegatedDepthCard(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  bool allowSnapshotting,
  Widget? child,
) => _DelegatedSecondaryTransition(
  route: ModalRoute.of(context),
  style: PageTransitionStyle.depthCard,
  secondaryAnimation: secondaryAnimation,
  child: child ?? const SizedBox.shrink(),
);

Widget? _delegatedZoomFade(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  bool allowSnapshotting,
  Widget? child,
) => _DelegatedSecondaryTransition(
  route: ModalRoute.of(context),
  style: PageTransitionStyle.zoomFade,
  secondaryAnimation: secondaryAnimation,
  child: child ?? const SizedBox.shrink(),
);

Widget? _delegatedStationary(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  bool allowSnapshotting,
  Widget? child,
) => child ?? const SizedBox.shrink();

/// 跨平台通用页面转场构建器（非 Android 平台可直接使用，Android 由
/// `PredictiveBackCupertinoPageTransitionsBuilder` 在外层追加预测返回能力）。
class AppPageTransitionsBuilder extends PageTransitionsBuilder {
  const AppPageTransitionsBuilder({
    this.style = PageTransitionStyle.slideParallax,
  });

  final PageTransitionStyle style;

  @override
  Duration get transitionDuration => pageTransitionDurationFor(style);

  @override
  Duration get reverseTransitionDuration =>
      pageReverseTransitionDurationFor(style);

  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      delegatedTransitionFor(style);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (route.fullscreenDialog) {
      return AppFullscreenTransition(
        primaryRouteAnimation: animation,
        secondaryRouteAnimation: secondaryAnimation,
        linearTransition: route.popGestureInProgress,
        child: child,
      );
    }
    return AppPageTransitionShell(
      route: route,
      style: style,
      primaryAnimation: animation,
      secondaryAnimation: secondaryAnimation,
      suppressPrimary: false,
      suppressSecondary: false,
      child: child,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppPageTransitionsBuilder && other.style == style;

  @override
  int get hashCode => style.hashCode;
}

/// 全屏弹页从底部进入。手势期间直接使用路由的进度，避免叠加缓动。
class AppFullscreenTransition extends StatelessWidget {
  const AppFullscreenTransition({
    super.key,
    required this.primaryRouteAnimation,
    required this.secondaryRouteAnimation,
    required this.linearTransition,
    required this.child,
  });
  final Animation<double> primaryRouteAnimation;
  final Animation<double> secondaryRouteAnimation;
  final bool linearTransition;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    Animation<double> progress(Animation<double> value) => linearTransition
        ? value
        : value.drive(CurveTween(curve: _parallaxCurve));
    return SlideTransition(
      position: progress(
        secondaryRouteAnimation,
      ).drive(Tween(begin: Offset.zero, end: Offset((rtl ? 1 : -1) / 3, 0))),
      transformHitTests: false,
      child: SlideTransition(
        position: progress(
          primaryRouteAnimation,
        ).drive(Tween(begin: const Offset(0, 1), end: Offset.zero)),
        child: child,
      ),
    );
  }
}

/// 统一承载 5 套页面转场（含主入场/退场与下层退让）的核心壳组件。
class AppPageTransitionShell extends StatefulWidget {
  const AppPageTransitionShell({
    super.key,
    required this.route,
    required this.style,
    required this.primaryAnimation,
    required this.secondaryAnimation,
    required this.suppressPrimary,
    required this.suppressSecondary,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final PageTransitionStyle style;
  final Animation<double> primaryAnimation;
  final Animation<double> secondaryAnimation;

  /// 上层预测返回原生卡片激活时抑制常规主入场位移，由外层卡片壳全权接管。
  final bool suppressPrimary;

  /// 作为下层页且上方处于原生预测返回卡片周期时抑制下层位移/缩放，防止黑边。
  final bool suppressSecondary;

  final Widget child;

  @override
  State<AppPageTransitionShell> createState() => _AppPageTransitionShellState();
}

class _AppPageTransitionShellState extends State<AppPageTransitionShell> {
  static final Animatable<Offset> _kSlideInTween = Tween<Offset>(
    begin: const Offset(1.0, 0.0),
    end: Offset.zero,
  );

  CurvedAnimation? _primaryCurve;
  CurvedAnimation? _secondaryCurve;

  @override
  void initState() {
    super.initState();
    _setupCurves();
  }

  @override
  void didUpdateWidget(AppPageTransitionShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.primaryAnimation != widget.primaryAnimation ||
        oldWidget.secondaryAnimation != widget.secondaryAnimation ||
        oldWidget.style != widget.style) {
      _disposeCurves();
      _setupCurves();
    }
  }

  @override
  void dispose() {
    _disposeCurves();
    super.dispose();
  }

  void _setupCurves() {
    final Curve primaryForward;
    final Curve primaryReverse;
    switch (widget.style) {
      case PageTransitionStyle.zoomFade:
        primaryForward = Curves.easeOutCubic;
        primaryReverse = Curves.easeInCubic;
      case PageTransitionStyle.slideParallax:
        primaryForward = _parallaxCurve;
        primaryReverse = _parallaxCurve.flipped;
      case PageTransitionStyle.depthCard:
      case PageTransitionStyle.coverSlide:
      case PageTransitionStyle.none:
        primaryForward = Curves.fastEaseInToSlowEaseOut;
        primaryReverse = Curves.fastEaseInToSlowEaseOut.flipped;
    }
    _primaryCurve = CurvedAnimation(
      parent: widget.primaryAnimation,
      curve: primaryForward,
      reverseCurve: primaryReverse,
    );
    _secondaryCurve = _buildSecondaryCurve(
      widget.style,
      widget.secondaryAnimation,
    );
  }

  void _disposeCurves() {
    _primaryCurve?.dispose();
    _secondaryCurve?.dispose();
    _primaryCurve = null;
    _secondaryCurve = null;
  }

  @override
  Widget build(BuildContext context) {
    final gestureNotifier =
        widget.route.navigator?.userGestureInProgressNotifier;
    if (gestureNotifier == null) {
      return _buildForGesture(context, widget.route.popGestureInProgress);
    }
    return ValueListenableBuilder<bool>(
      valueListenable: gestureNotifier,
      child: widget.child,
      builder: (context, inGesture, content) =>
          _buildForGesture(context, inGesture, content: content!),
    );
  }

  Widget _buildForGesture(
    BuildContext context,
    bool inGesture, {
    Widget? content,
  }) {
    final innerChild = content ?? widget.child;

    final primary = widget.suppressPrimary
        ? kAlwaysCompleteAnimation
        : (inGesture ? widget.primaryAnimation : _primaryCurve!);
    final secondary = widget.suppressSecondary
        ? kAlwaysDismissedAnimation
        : (inGesture ? widget.secondaryAnimation : _secondaryCurve!);

    final sheet = InteractionSheetNavigator.transitionCornersOf(
      context,
      widget.route,
    );
    if (widget.style == PageTransitionStyle.slideParallax) {
      return _ParallaxTransition(
        sheet: sheet,
        route: widget.route,
        primary: primary,
        secondary: secondary,
        child: innerChild,
      );
    }

    final Widget withSecondary = _buildSecondaryLayer(
      context: context,
      style: widget.style,
      secondary: secondary,
      child: innerChild,
    );

    return _buildPrimaryLayer(
      context: context,
      style: widget.style,
      primary: primary,
      inGesture: inGesture,
      sheet: sheet,
      child: withSecondary,
    );
  }

  Widget _buildPrimaryLayer({
    required BuildContext context,
    required PageTransitionStyle style,
    required Animation<double> primary,
    required bool inGesture,
    required BorderRadius? sheet,
    required Widget child,
  }) {
    final isDark = FluxTheme.of(context).brightness == Brightness.dark;
    final textDirection = Directionality.of(context);

    switch (style) {
      case PageTransitionStyle.depthCard:
      case PageTransitionStyle.coverSlide:
        final maxScrim = style == PageTransitionStyle.depthCard
            ? (isDark ? 0.34 : 0.22)
            : (isDark ? 0.30 : 0.20);
        return _SlideWithScrim(
          sheet: sheet,
          animation: primary,
          positionTween: _kSlideInTween,
          textDirection: textDirection,
          maxScrimAlpha: maxScrim,
          active: !widget.suppressPrimary,
          child: child,
        );

      case PageTransitionStyle.zoomFade:
        final maxScrim = isDark ? 0.24 : 0.14;
        return AnimatedBuilder(
          animation: widget.suppressPrimary
              ? kAlwaysCompleteAnimation
              : primary,
          child: child,
          builder: (context, inner) {
            final t = widget.suppressPrimary
                ? 1.0
                : primary.value.clamp(0.0, 1.0);
            final scrimAlpha = (t < 0.999 && t > 0.001) ? maxScrim * t : 0.0;
            final scale = 0.92 + 0.08 * t;
            // 始终保留 Opacity 节点以维持恒定子树拓扑（零卸载重建）；
            // opacity == 1.0 时 RenderOpacity 自动短路跳过 saveLayer，静止态零开销。
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                scrimAlpha > 0.001
                    ? IgnorePointer(
                        child: ColoredBox(
                          color: FluxSwatches.black.withValues(
                            alpha: scrimAlpha,
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
                Opacity(
                  opacity: t >= 0.999 ? 1.0 : t,
                  child: Transform.scale(
                    scale: scale,
                    child: sheet == null
                        ? inner
                        : _clipPage(_sheetPageRadius(sheet, t), inner!),
                  ),
                ),
              ],
            );
          },
        );

      case PageTransitionStyle.none:
        // 常规导航瞬间切换（Duration.zero）；全屏侧滑或跟随模式预测返回拖动期间
        // 保持 1:1 线性平移 + 轻暗幕，确保任何转场风格下都有即时跟手反馈。
        final maxScrim = isDark ? 0.24 : 0.14;
        return _SlideWithScrim(
          sheet: sheet,
          animation: inGesture ? primary : kAlwaysCompleteAnimation,
          positionTween: _kSlideInTween,
          textDirection: textDirection,
          maxScrimAlpha: maxScrim,
          active: !widget.suppressPrimary && inGesture,
          child: child,
        );

      case PageTransitionStyle.slideParallax:
        return child;
    }
  }
}

/// 顶层右侧滑入 + 柔和左侧边缘阴影 + 卡片背后独立全屏暗幕（零 saveLayer）。
class _SlideWithScrim extends StatelessWidget {
  const _SlideWithScrim({
    required this.sheet,
    required this.animation,
    required this.positionTween,
    required this.textDirection,
    required this.maxScrimAlpha,
    required this.active,
    required this.child,
  });

  final Animation<double> animation;
  final BorderRadius? sheet;
  final Animatable<Offset> positionTween;
  final TextDirection textDirection;
  final double maxScrimAlpha;
  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: active ? animation : kAlwaysCompleteAnimation,
      child: child,
      builder: (context, inner) {
        final t = active ? animation.value.clamp(0.0, 1.0) : 1.0;
        final isMoving = active && t > 0.001 && t < 0.999;
        final scrimAlpha = isMoving ? maxScrimAlpha * t : 0.0;
        final radius = sheet == null ? null : _sheetPageRadius(sheet!, t);
        final offset = active ? positionTween.transform(t) : Offset.zero;
        final effectiveOffset = textDirection == TextDirection.rtl
            ? Offset(-offset.dx, offset.dy)
            : offset;

        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            scrimAlpha > 0.001
                ? IgnorePointer(
                    child: ColoredBox(
                      color: FluxSwatches.black.withValues(alpha: scrimAlpha),
                    ),
                  )
                : const SizedBox.shrink(),
            FractionalTranslation(
              translation: effectiveOffset,
              child: DecoratedBox(
                decoration: isMoving
                    ? BoxDecoration(
                        borderRadius: radius,
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: FluxSwatches.black.withValues(
                              alpha: 0.14 * t,
                            ),
                            blurRadius: 20,
                            offset: Offset(
                              textDirection == TextDirection.rtl ? 6 : -6,
                              0,
                            ),
                          ),
                        ],
                      )
                    : const BoxDecoration(),
                child: radius == null ? inner : _clipPage(radius, inner!),
              ),
            ),
          ],
        );
      },
    );
  }
}

CurvedAnimation _buildSecondaryCurve(
  PageTransitionStyle style,
  Animation<double> parent,
) {
  final parallax = style == PageTransitionStyle.slideParallax;
  return CurvedAnimation(
    parent: parent,
    curve: parallax ? _parallaxCurve : Curves.linearToEaseOut,
    reverseCurve: parallax ? _parallaxCurve.flipped : Curves.easeInToLinear,
  );
}

/// 根据风格渲染下层页面退让视觉（被 [AppPageTransitionShell] 与
/// [_DelegatedSecondaryTransition] 共用，保证同构与非同构下层页完全一致）。
Widget _buildSecondaryLayer({
  required BuildContext context,
  required PageTransitionStyle style,
  required Animation<double> secondary,
  required Widget child,
}) {
  switch (style) {
    case PageTransitionStyle.depthCard:
      return AnimatedBuilder(
        animation: secondary,
        child: child,
        builder: (context, inner) {
          final t = secondary.value.clamp(0.0, 1.0);
          final active = t > 0.001;
          final scale = 1.0 - 0.055 * t; // 1.0 → 0.945
          final radius = active
              ? BorderRadius.circular(18.0 * t)
              : BorderRadius.zero;
          return ColoredBox(
            color: active ? FluxSwatches.black : FluxSwatches.transparent,
            child: Transform.scale(
              scale: scale,
              child: ClipRRect(
                borderRadius: radius,
                clipBehavior: active ? Clip.antiAlias : Clip.none,
                child: inner,
              ),
            ),
          );
        },
      );

    case PageTransitionStyle.zoomFade:
      return AnimatedBuilder(
        animation: secondary,
        child: child,
        builder: (context, inner) {
          final t = secondary.value.clamp(0.0, 1.0);
          final scale = 1.0 + 0.04 * t; // 1.0 → 1.04（满屏溢出裁切，零黑边）
          return ClipRect(
            clipBehavior: t > 0.001 ? Clip.hardEdge : Clip.none,
            child: Transform.scale(scale: scale, child: inner),
          );
        },
      );

    case PageTransitionStyle.slideParallax:
      return _ParallaxTransition(
        primary: kAlwaysCompleteAnimation,
        secondary: secondary,
        child: child,
      );

    case PageTransitionStyle.coverSlide:
    case PageTransitionStyle.none:
      return child;
  }
}

/// 委派给非同构下层路由（如 `InteractionPageRouteBuilder` 搜索页）的退让容器。
///
/// 统一处理：
/// - `isUnderPredictiveBack` 期间锁止零偏移/零缩放（杜绝原生预测返回露黑边）；
/// - 监听 `userGestureInProgressNotifier`，拖动期严格走线性联动，杜绝松手跳帧；
/// - 持久化持有 [CurvedAnimation] 并在 dispose 释放。
class _DelegatedSecondaryTransition extends StatefulWidget {
  const _DelegatedSecondaryTransition({
    required this.route,
    required this.style,
    required this.secondaryAnimation,
    required this.child,
  });

  final ModalRoute<dynamic>? route;
  final PageTransitionStyle style;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<_DelegatedSecondaryTransition> createState() =>
      _DelegatedSecondaryTransitionState();
}

class _DelegatedSecondaryTransitionState
    extends State<_DelegatedSecondaryTransition> {
  late CurvedAnimation _curvedSecondary;

  @override
  void initState() {
    super.initState();
    _curvedSecondary = _buildSecondaryCurve(
      widget.style,
      widget.secondaryAnimation,
    );
  }

  @override
  void didUpdateWidget(_DelegatedSecondaryTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.secondaryAnimation != widget.secondaryAnimation ||
        oldWidget.style != widget.style) {
      _curvedSecondary.dispose();
      _curvedSecondary = _buildSecondaryCurve(
        widget.style,
        widget.secondaryAnimation,
      );
    }
  }

  @override
  void dispose() {
    _curvedSecondary.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final coordinator = PredictiveBackCoordinator.instance;
    final route = widget.route;
    final gestureNotifier = route?.navigator?.userGestureInProgressNotifier;

    Widget buildContent(bool inGesture, Widget content) {
      final underPredictiveBack =
          route != null && coordinator.isUnderPredictiveBack(route);

      final Animation<double> effectiveSecondary;
      if (underPredictiveBack) {
        effectiveSecondary = kAlwaysDismissedAnimation;
      } else if (inGesture) {
        effectiveSecondary = widget.secondaryAnimation;
      } else {
        effectiveSecondary = _curvedSecondary;
      }

      return _buildSecondaryLayer(
        context: context,
        style: widget.style,
        secondary: effectiveSecondary,
        child: content,
      );
    }

    return ValueListenableBuilder<int>(
      valueListenable: coordinator.visualListenable,
      child: widget.child,
      builder: (context, _, content) {
        if (gestureNotifier == null) {
          return buildContent(route?.popGestureInProgress == true, content!);
        }
        return ValueListenableBuilder<bool>(
          valueListenable: gestureNotifier,
          child: content,
          builder: (context, inGesture, inner) =>
              buildContent(inGesture, inner!),
        );
      },
    );
  }
}
