import 'dart:math' as math;
import 'dart:ui' show clampDouble, lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_control_labels.dart';
import 'flux_list_row.dart';
import 'flux_menu.dart';
import 'flux_presentation.dart';
import 'flux_preview_backdrop.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';
import 'interaction_gate.dart';
import 'motion.dart';

/// 与预览内容关联的操作。
class FluxContextMenuAction {
  const FluxContextMenuAction({
    this.icon,
    this.destructive = false,
    required this.label,
    required this.onTap,
  });

  final Widget? icon;
  final bool destructive;
  final String label;

  /// 菜单移除后才执行，无需自行关菜单。
  final VoidCallback onTap;
}

/// 记录实际按下的位置，供折叠屏选区和鼠标菜单定位。无障碍长按没有坐标。
class FluxContextMenuPress {
  const FluxContextMenuPress.longPress([this.position]) : secondary = false;
  const FluxContextMenuPress.secondaryTap(Offset point)
    : position = point,
      secondary = true;

  final Offset? position;
  final bool secondary;
}

/// 浮层持有控制器。宿主可在挂载时接入预测式返回和全局快捷键。
abstract interface class FluxContextMenuController {
  bool get isEnabled;
  void startBack();
  void updateBack(double progress);
  void cancelBack();
  void dismiss();
}

/// 长按或右键调用 [onShowMenu]。短按仍由内容处理，列表可以正常滚动。
class FluxContextMenuSource extends StatelessWidget {
  const FluxContextMenuSource({
    super.key,
    required this.onShowMenu,
    required this.child,
  });

  final void Function(BuildContext source, FluxContextMenuPress press)
  onShowMenu;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
    return Semantics(
      onLongPress: () =>
          onShowMenu(context, const FluxContextMenuPress.longPress()),
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        gestures: {
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(
                  duration: const Duration(milliseconds: 350),
                  debugOwner: this,
                ),
                (recognizer) {
                  // 长按比系统默认更早成立，慢滑尚未越过列表的拖动阈值时
                  // 也应退出竞争。保留设备上更小的阈值，成立后的滑选不受限。
                  recognizer.gestureSettings = DeviceGestureSettings(
                    touchSlop: math.min(
                      gestureSettings?.touchSlop ?? kTouchSlop,
                      10,
                    ),
                  );
                  recognizer.onLongPressStart = (event) => onShowMenu(
                    context,
                    FluxContextMenuPress.longPress(event.globalPosition),
                  );
                  recognizer.onLongPressMoveUpdate = (event) =>
                      FluxContextMenu._viewFor(context)?._trackPress(event);
                  recognizer.onLongPressEnd = (event) =>
                      FluxContextMenu._viewFor(
                        context,
                      )?._finishPress(event.globalPosition);
                  recognizer.onLongPressCancel = () {
                    FluxContextMenu._viewFor(context)?._highlight.value = null;
                  };
                },
              ),
          TapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                TapGestureRecognizer.new,
                (recognizer) => recognizer
                  ..gestureSettings = gestureSettings
                  ..onSecondaryTapUp = (event) => onShowMenu(
                    context,
                    FluxContextMenuPress.secondaryTap(event.globalPosition),
                  ),
              ),
        },
        child: ValueListenableBuilder<BuildContext?>(
          valueListenable: FluxContextMenu.activeSource,
          builder: (_, source, child) => FadeTransition(
            opacity: identical(context, source)
                ? FluxContextMenu._sourceOpacity
                : kAlwaysCompleteAnimation,
            child: child,
          ),
          child: child,
        ),
      ),
    );
  }
}

typedef _LiftOrigin = ({Rect bounds, Rect visible});

/// 源内容和祖先裁切都换算到根浮层坐标，保留滚出视口前的完整预览尺寸。
_LiftOrigin? _readOrigin(BuildContext source, RenderBox overlay) {
  if (!source.mounted || !overlay.attached || !overlay.hasSize) return null;
  RenderObject? box;
  try {
    box = source.findRenderObject();
  } on FlutterError {
    // 列表回收时，元素可能已停用但尚未卸载。
    return null;
  }
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  final bounds = MatrixUtils.transformRect(
    box.getTransformTo(overlay),
    Offset.zero & box.size,
  );
  if (!bounds.isFinite || bounds.isEmpty) return null;
  var visible = bounds.intersect(Offset.zero & overlay.size);
  RenderObject descendant = box;
  while (descendant != overlay && descendant.parent != null) {
    final parent = descendant.parent!;
    final clip = parent.describeApproximatePaintClip(descendant);
    if (clip != null) {
      visible = visible.intersect(
        MatrixUtils.transformRect(parent.getTransformTo(overlay), clip),
      );
    }
    descendant = parent;
  }
  return visible.isEmpty ? null : (bounds: bounds, visible: visible);
}

/// 在操作列表和安全区以外，预览如何使用剩余空间。
enum FluxContextMenuPreviewFit {
  /// 保持来源尺寸，空间不足时等比缩小。
  source,

  /// 按来源比例放大或缩小到可用区域。
  contain,

  /// 预览自行绘制卡片，宽度尽量沿用来源，最大为 420。
  /// 子树按自然高度排版，超长时由预览提供纵向滚动。
  content,
}

/// 在预览上方构建一行附加操作。通过 select 提交的回调在菜单退场后执行。
typedef FluxContextMenuAccessoryBuilder =
    Widget Function(BuildContext context, ValueChanged<VoidCallback> select);

/// 从来源浮起的上下文预览。一个预览与一组操作共用一次打开和关闭。
/// 设计依据见 docs/component-guidelines.md §选择菜单与上下文预览。
abstract final class FluxContextMenu {
  static GlobalKey<_ContextMenuViewState>? _activeView;
  // 只有当前来源跟随浮层动画，其余列表行不订阅逐帧变化。
  static final _sourceOpacity = ProxyAnimation();

  static _ContextMenuViewState? _viewFor(BuildContext context) =>
      identical(_activeSource.value, context)
      ? _activeView?.currentState
      : null;

  /// 浮层接管绘制的来源，关闭后交还给原位的 [FluxContextMenuSource]。
  static final ValueNotifier<BuildContext?> _activeSource =
      ValueNotifier<BuildContext?>(null);

  static ValueListenable<BuildContext?> get activeSource => _activeSource;

  /// 页面自己拦截返回时，优先收起本路由上的菜单，不影响其他导航栈。
  static bool dismissForRoute(BuildContext context) {
    final view = _activeView?.currentState;
    if (view == null ||
        view.widget.route == null ||
        view.widget.route != ModalRoute.of(context)) {
      return false;
    }
    view.dismiss();
    return true;
  }

  /// 从可见来源打开操作菜单。无操作、来源已离屏、已有菜单或右键空间不足时返回 false。
  ///
  /// [previewFit] 决定预览尺寸，默认沿用来源大小。
  /// [minPreviewWidth] 只作用于按内容排版的预览，仍受可用宽度限制。
  /// [onCancel] 在已打开的菜单未交付操作就结束时调用一次，包括退场中宿主被销毁。
  /// [onAttach] 返回宿主的解绑回调。
  static bool show({
    required BuildContext context,
    required WidgetBuilder previewBuilder,
    required List<FluxContextMenuAction> actions,
    double sourceRadius = 0,
    FluxContextMenuPreviewFit previewFit = FluxContextMenuPreviewFit.source,
    double minPreviewWidth = 0,
    FluxContextMenuAccessoryBuilder? accessoryBuilder,
    VoidCallback? onCancel,
    VoidCallback Function(FluxContextMenuController controller)? onAttach,
    VoidCallback? onPreviewTap,
    FluxContextMenuPress press = const FluxContextMenuPress.longPress(),
  }) {
    assert(minPreviewWidth.isFinite && minPreviewWidth >= 0);
    if (!context.mounted || actions.isEmpty) return false;
    // 遮罩独占输入，同一时刻只允许一个预览。
    if (_activeSource.value != null) return false;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return false;
    final overlayBox = overlay.context.findRenderObject();
    if (overlayBox is! RenderBox) return false;
    final origin = _readOrigin(context, overlayBox);
    if (origin == null) return false;

    // 右键优先让操作列表贴近指针，空间不足时交还普通指针菜单。
    Alignment? pressAnchor;
    if (press.position case final position?) {
      final point = overlayBox.globalToLocal(position);
      if (press.secondary &&
          !_LiftViewport(
            overlayBox.size,
            MediaQuery.of(overlay.context),
            point,
          ).wide) {
        return false;
      }
      final bounds = origin.bounds;
      pressAnchor = Alignment(
        2 * (point.dx - bounds.left) / bounds.width - 1,
        2 * (point.dy - bounds.top) / bounds.height - 1,
      );
    }

    final themes = InheritedTheme.capture(from: context, to: overlay.context);
    final reduced = isReducedMotionEnabled(context);
    final route = ModalRoute.of(context);
    final viewKey = GlobalKey<_ContextMenuViewState>();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => themes.wrap(
        _ContextMenuView(
          reduced: reduced,
          previewFit: previewFit,
          minPreviewWidth: minPreviewWidth,
          accessoryBuilder: accessoryBuilder,
          onCancel: onCancel,
          onAttach: onAttach,
          key: viewKey,
          sourceContext: context,
          route: route,
          origin: origin,
          pressAnchor: pressAnchor,
          secondary: press.secondary,
          overlayBox: overlayBox,
          sourceRadius: sourceRadius,
          previewBuilder: previewBuilder,
          actions: actions,
          onPreviewTap: onPreviewTap,
          onDismissed: () {
            entry.remove();
            entry.dispose();
          },
        ),
      ),
    );
    // 图片由预览原样接管。内容卡会增减文字和附件，先保留原位的来源。
    _activeView = viewKey;
    _sourceOpacity.parent = previewFit == FluxContextMenuPreviewFit.content
        ? kAlwaysCompleteAnimation
        : kAlwaysDismissedAnimation;
    _activeSource.value = context;
    overlay.insert(entry);
    // 插入成功后，若整个宿主在首帧前被替换，菜单状态没有机会挂载和清理。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (overlay.mounted || !identical(_activeView, viewKey)) return;
      _activeView = null;
      _activeSource.value = null;
      onCancel?.call();
    });
    if (!press.secondary) HapticFeedback.mediumImpact();
    return true;
  }
}

const _openDuration = Duration(milliseconds: 270);
const _closeDuration = Duration(milliseconds: 230);
const _fadeDuration = Duration(milliseconds: 150);
const _panelStart = 0.22;
// 预览盖住原文后再隐藏来源。回落时先在模糊层下接回原文，再让预览淡出，
// 避免两份文字同时接近透明。拖动和中途反向沿用同一段交接。
const _sourceExit = Interval(.23, .52, curve: Curves.easeInOut);
const _contentEnter = Interval(.07, .44, curve: Curves.easeInOut);
double _contentScale(double t) => .92 + .08 * t;
const _menuWidth = 248.0;
const _sideGap = 16.0;

/// 根浮层中的可用区域。跨铰链的窗口选取触点所在的一侧。
class _LiftViewport {
  _LiftViewport(Size size, MediaQueryData media, Offset anchor) {
    final window = Offset.zero & size;
    var section = window;
    if (media.displayFeatures.isNotEmpty) {
      final screens = DisplayFeatureSubScreen.subScreensInBounds(
        window,
        DisplayFeatureSubScreen.avoidBounds(media),
      );
      double distance(Rect rect) =>
          (anchor - _inside(rect, anchor)).distanceSquared;
      section = screens.reduce((a, b) => distance(a) <= distance(b) ? a : b);
    }
    bounds = section;
    final visible = section.intersect(
      (media.padding + media.viewInsets).deflateRect(window),
    );
    safe = visible.isEmpty ? section : visible;
  }

  late final Rect bounds;
  late final Rect safe;
  bool get wide => safe.width >= FluxPresentation.wideWidth && safe.height > 0;
}

Offset _inside(Rect rect, Offset point) => Offset(
  clampDouble(point.dx, rect.left, rect.right),
  clampDouble(point.dy, rect.top, rect.bottom),
);

/// 预览先离开原位，面板随后入场。拖动时位移和手指保持同步。
double _panelProgress(double lift) =>
    ((lift - _panelStart) / (1 - _panelStart)).clamp(0.0, 1.0);

class _ContextMenuView extends StatefulWidget {
  const _ContextMenuView({
    super.key,
    required this.reduced,
    required this.previewFit,
    required this.minPreviewWidth,
    required this.accessoryBuilder,
    required this.onCancel,
    required this.onAttach,
    required this.sourceContext,
    required this.route,
    required this.origin,
    required this.pressAnchor,
    required this.secondary,
    required this.overlayBox,
    required this.sourceRadius,
    required this.previewBuilder,
    required this.actions,
    required this.onPreviewTap,
    required this.onDismissed,
  });

  final bool reduced;
  final FluxContextMenuPreviewFit previewFit;
  final double minPreviewWidth;
  final FluxContextMenuAccessoryBuilder? accessoryBuilder;
  final VoidCallback? onCancel;
  final VoidCallback Function(FluxContextMenuController controller)? onAttach;
  final BuildContext sourceContext;
  final ModalRoute<dynamic>? route;
  final _LiftOrigin origin;
  final Alignment? pressAnchor;
  final bool secondary;
  final RenderBox overlayBox;
  final double sourceRadius;
  final WidgetBuilder previewBuilder;
  final List<FluxContextMenuAction> actions;
  final VoidCallback? onPreviewTap;
  final VoidCallback onDismissed;

  @override
  State<_ContextMenuView> createState() => _ContextMenuViewState();
}

class _ContextMenuViewState extends State<_ContextMenuView>
    with TickerProviderStateMixin
    implements FluxContextMenuController {
  late final _lift = AnimationController(vsync: this, duration: _openDuration);
  late final _opacity = AnimationController(
    vsync: this,
    value: 1,
    duration: widget.reduced ? Duration.zero : _fadeDuration,
  );
  final _acceptsInput = ValueNotifier(true);
  final _panelKey = GlobalKey();
  final _highlight = ValueNotifier<int?>(null);
  late final _rows = List.generate(widget.actions.length, (_) => GlobalKey());
  late final _scroll = _PanelScrollController(this);
  final _floatingScroll = ScrollController();
  final _menuFocus = FocusScopeNode(debugLabel: 'Context menu');
  FocusNode? _previousFocus;
  (Size, Rect, Rect)? _lastViewport;
  late _LiftOrigin _origin = widget.origin;
  double? _backStart;
  double? _panelExitRatio;
  bool _draggingPanel = false;
  bool _sourceRestored = false;

  LocalHistoryEntry? _history;
  VoidCallback? _detach;
  VoidCallback? _pendingCancel;
  bool _pullTransition = false;
  bool get _isContent => widget.previewFit == FluxContextMenuPreviewFit.content;

  @override
  void initState() {
    super.initState();
    _pendingCancel = widget.onCancel;
    if (_isContent) {
      FluxContextMenu._sourceOpacity.parent = ReverseAnimation(
        _lift.drive(CurveTween(curve: _sourceExit)),
      );
    }
    _open();
    _detach = widget.onAttach?.call(this);
    final route = widget.route;
    if (route == null) return;
    _history = LocalHistoryEntry(
      onRemove: () {
        _history = null;
        if (_acceptsInput.value) dismiss();
      },
    );
    route.addLocalHistoryEntry(_history!);
  }

  @override
  bool get isEnabled =>
      mounted && _acceptsInput.value && (widget.route?.isCurrent ?? true);

  @override
  void startBack() {
    if (!isEnabled || _backStart != null) return;
    _lift.stop();
    _refreshOrigin();
    _highlight.value = null;
    _backStart = _lift.value;
  }

  @override
  void updateBack(double progress) {
    final start = _backStart;
    if (start != null && isEnabled && !widget.reduced) {
      _lift.value = start * (1 - progress.clamp(0.0, 1.0));
    }
  }

  @override
  void cancelBack() {
    _backStart = null;
    if (isEnabled) _open();
  }

  // 原长按手势仍归来源所有。移动到可见行并在同一行松开才触发操作。
  int? _rowAt(Offset position) {
    bool contains(GlobalKey key) {
      final box = key.currentContext?.findRenderObject();
      return box is RenderBox &&
          box.attached &&
          box.hasSize &&
          (Offset.zero & box.size).contains(box.globalToLocal(position));
    }

    if (!contains(_panelKey)) return null;
    for (var index = 0; index < _rows.length; index++) {
      if (contains(_rows[index])) return index;
    }
    return null;
  }

  void _trackPress(LongPressMoveUpdateDetails event) {
    if (!isEnabled || _backStart != null || _panelProgress(_lift.value) < .8) {
      return;
    }
    final index = event.offsetFromOrigin.distance < kTouchSlop
        ? null
        : _rowAt(event.globalPosition);
    if (index != null && _highlight.value != index) {
      HapticFeedback.selectionClick();
    }
    _highlight.value = index;
  }

  void _finishPress(Offset position) {
    final index = _highlight.value;
    _highlight.value = null;
    if (index != null &&
        isEnabled &&
        _backStart == null &&
        index == _rowAt(position)) {
      _dismiss(action: widget.actions[index].onTap);
    }
  }

  void _open() {
    _lift
        .animateTo(
          1,
          duration: widget.reduced
              ? Duration.zero
              : _openDuration * (1 - _lift.value),
          curve: Curves.fastOutSlowIn,
        )
        .then((_) => _pullTransition = false);
  }

  bool _refreshOrigin() {
    final origin = _readOrigin(widget.sourceContext, widget.overlayBox);
    if (origin == null) return false;
    if (origin != _origin) setState(() => _origin = origin);
    return true;
  }

  void _restoreSource() {
    if (_sourceRestored) return;
    _sourceRestored = true;
    if (identical(FluxContextMenu._activeSource.value, widget.sourceContext)) {
      FluxContextMenu._sourceOpacity.parent = kAlwaysCompleteAnimation;
      FluxContextMenu._activeView = null;
      FluxContextMenu._activeSource.value = null;
    }
  }

  @override
  void dismiss() => _dismiss();

  void _dismiss({VoidCallback? action, double flingSpeed = 0}) {
    if (!_acceptsInput.value) return;
    _acceptsInput.value = false;
    _lift.stop();
    final returnToSource = (action == null || _isContent) && _refreshOrigin();
    if (action != null && !widget.secondary) {
      HapticFeedback.selectionClick();
    }
    if (!returnToSource) _restoreSource();
    final exit = returnToSource
        ? _returnToSource(flingSpeed, action != null)
        : _opacity.animateBack(0, curve: Curves.easeOut);
    exit.then((_) {
      if (!mounted) return;
      _restoreSource();
      _history?.remove();
      if (_menuFocus.hasFocus &&
          (_previousFocus?.canRequestFocus ?? false) &&
          _previousFocus?.context?.mounted == true) {
        _previousFocus!.requestFocus();
      }
      _detach?.call();
      _detach = null;
      widget.onDismissed();
      final result = action ?? _pendingCancel;
      _pendingCancel = null;
      result?.call();
    });
  }

  TickerFuture _returnToSource(double flingSpeed, bool selected) {
    final distance = _lift.value;
    // 入场门槛只控制展开和拖动。收起时承接当前可见度，随预览减速到零，
    // 不在越过门槛时切断菜单和快捷操作，也不让已拖走的面板重新出现。
    _panelExitRatio = distance > 0 ? _panelProgress(distance) / distance : 0;
    // 交接集中在靠近来源的一段。拖到菜单刚好消失时，仍要给预览留出落位时间。
    final fraction = math.sqrt(distance);
    var duration = (selected ? _fadeDuration : _closeDuration) * fraction;
    Curve curve = Curves.fastOutSlowIn;
    if (flingSpeed > 0) {
      // 匀减速到零，平均速度为松手速度的一半。
      final seconds = 2 * distance / flingSpeed;
      final coast = Duration(
        microseconds: (seconds * Duration.microsecondsPerSecond).round(),
      );
      if (coast < duration) {
        final minimum = _fadeDuration * fraction;
        duration = coast < minimum ? minimum : coast;
      }
      curve = Curves.decelerate;
    }
    return _lift.animateBack(
      0,
      duration: widget.reduced ? Duration.zero : duration,
      curve: curve,
    );
  }

  double get _panelOpacity => _panelExitRatio == null
      ? _panelProgress(_lift.value)
      : _lift.value * _panelExitRatio!;

  // 列表到顶后把余下的位移交给面板。手指反向时先把面板推回，再继续滚列表。
  double _consumePanelDrag(double delta) {
    if (!_acceptsInput.value || _backStart != null) return delta;
    if (!_draggingPanel && (delta <= 0 || _lift.value <= _panelStart)) {
      return delta;
    }
    final height = _panelHeight;
    if (height <= 0) return delta;
    final before = _panelProgress(_lift.value);
    final after = (before - delta / height).clamp(0.0, 1.0);
    if (before == after) return delta;
    if (!_draggingPanel) _refreshOrigin();
    _draggingPanel = true;
    _pullTransition = true;
    _lift.value = _panelStart + after * (1 - _panelStart);
    return delta - (before - after) * height;
  }

  double get _panelHeight => _panelKey.currentContext?.size?.height ?? 0;

  bool _releasePanel(double velocity) {
    if (!_draggingPanel) return false;
    _draggingPanel = false;
    if (_acceptsInput.value && _backStart == null) {
      final fling = velocity > 700 && _panelHeight > 0;
      if (_panelProgress(_lift.value) < 0.68 || fling) {
        // 把手指的像素速度换成浮起进度的速度，让快速甩出的面板继续减速滑走。
        _dismiss(
          flingSpeed: fling ? velocity * (1 - _panelStart) / _panelHeight : 0,
        );
      } else {
        _open();
      }
    }
    return _lift.value < 1;
  }

  @override
  void dispose() {
    _acceptsInput.value = false;
    _detach?.call();
    _highlight.dispose();
    _history?.remove();
    _restoreSource();
    _menuFocus.dispose();
    _floatingScroll.dispose();
    _scroll.dispose();
    _lift.dispose();
    _opacity.dispose();
    _acceptsInput.dispose();
    final cancel = _pendingCancel;
    _pendingCancel = null;
    if (cancel != null) {
      // 宿主在收回动画结束前卸载，等本帧组件树解锁再通知。
      WidgetsBinding.instance.addPostFrameCallback((_) => cancel());
    }
    super.dispose();
  }

  Widget _buildScrim(BuildContext context) {
    return Semantics(
      label:
          FluxControlLabels.maybeOf(context)?.dismissMenu ??
          FluxControlLabels.maybeOf(context)?.close,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: dismiss,
        child: AnimatedBuilder(
          animation: Listenable.merge([_lift, _opacity]),
          builder: (_, _) =>
              FluxPreviewBackdrop(progress: _lift.value * _opacity.value),
        ),
      ),
    );
  }

  Widget _buildPreview(BuildContext context) {
    final content = IgnorePointer(
      child: Builder(builder: widget.previewBuilder),
    );
    final theme = FluxTheme.of(context);
    final natural = _isContent;
    final sourceRadius = theme.shapes.resolve(widget.sourceRadius);
    final previewRadius = widget.previewFit == FluxContextMenuPreviewFit.source
        ? sourceRadius
        : theme.shapes.resolve(16);
    return AnimatedBuilder(
      animation: _lift,
      child: natural
          ? SingleChildScrollView(primary: false, child: content)
          : content,
      builder: (_, child) {
        final t = _lift.value;
        final radius = BorderRadius.circular(
          lerpDouble(sourceRadius, previewRadius, t)!,
        );
        final (:bounds, :visible) = _origin;
        final preview = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _dismiss(action: widget.onPreviewTap),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: widget.previewFit == FluxContextMenuPreviewFit.contain
                  ? theme.colors.surface.withValues(alpha: t)
                  : null,
              shape: RoundedSuperellipseBorder(borderRadius: radius),
              shadows: [
                BoxShadow(
                  color: theme.colors.shadow.withValues(alpha: 0.16 * t),
                  blurRadius: 16 * t,
                  offset: Offset(0, 4 * t),
                ),
              ],
            ),
            child: ClipRSuperellipse(
              borderRadius: radius,
              // 展开裁切窗口，保留长内容首帧露在视口里的那一段。
              child: natural
                  ? child
                  : Stack(
                      children: [
                        Positioned(
                          left: (bounds.left - visible.left) * (1 - t),
                          top: (bounds.top - visible.top) * (1 - t),
                          right: (visible.right - bounds.right) * (1 - t),
                          bottom: (visible.bottom - bounds.bottom) * (1 - t),
                          child: child!,
                        ),
                      ],
                    ),
            ),
          ),
        );
        if (!natural) return preview;
        // 内容已经按最终尺寸排好。短消息也只做轻量缩放，避免把整张卡
        // 压进几字宽的来源，再放大文字和头像。
        final opacity = _contentEnter.transform(t);
        return IgnorePointer(
          ignoring: opacity < .8,
          child: Opacity(
            opacity: opacity,
            child: Transform.scale(scale: _contentScale(t), child: preview),
          ),
        );
      },
    );
  }

  Widget _buildPanel(BuildContext context, bool wide) {
    final theme = FluxTheme.of(context);
    final popup = FluxMenuStyle.of(context);
    Widget row(int index) {
      final action = widget.actions[index];
      final color = action.destructive
          ? theme.colors.danger
          : theme.colors.foreground;
      final shape = RoundedSuperellipseBorder(
        borderRadius: theme.shapes.borderRadius(FluxMenuStyle.rowRadius),
      );
      return ValueListenableBuilder<int?>(
        key: _rows[index],
        valueListenable: _highlight,
        child: ClipRSuperellipse(
          borderRadius: theme.shapes.borderRadius(FluxMenuStyle.rowRadius),
          child: FluxListRow(
            autofocus: wide && index == 0,
            minHeight: FluxSpacing.touchTarget,
            gap: 12,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: FluxMenuStyle.contentInset - FluxMenuStyle.rowInset,
            ),
            leading: action.icon == null
                ? null
                : IconTheme.merge(
                    data: IconThemeData(
                      color: color,
                      size: popup.iconSize ?? 20,
                    ),
                    child: action.icon!,
                  ),
            title: Text(action.label, style: FluxMenuStyle.label(theme, color)),
            onTap: () => _dismiss(action: action.onTap),
          ),
        ),
        builder: (_, active, child) => DecoratedBox(
          decoration: ShapeDecoration(
            shape: shape,
            color: active == index
                ? theme.colors.foreground.withValues(alpha: .1)
                : null,
          ),
          child: child,
        ),
      );
    }

    final list = SingleChildScrollView(
      controller: wide ? _floatingScroll : _scroll,
      physics: wide
          ? null
          : const ClampingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
      padding: const EdgeInsets.symmetric(
        horizontal: FluxMenuStyle.rowInset,
        vertical: FluxMenuStyle.verticalInset,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: List.generate(widget.actions.length, row),
      ),
    );
    final panelColor = popup.color ?? theme.colorScheme.surfaceContainerLow;
    final menu = FluxSurface(
      kind: FluxSurfaceKind.panel,
      color: panelColor,
      elevation: popup.panelElevation,
      shadowColor: popup.shadowColor,
      surfaceTintColor: popup.surfaceTintColor,
      shape: popup.panelShape(context, panelColor),
      clipBehavior: Clip.antiAlias,
      child: list,
    );
    return FocusScope(
      node: _menuFocus,
      autofocus: true,
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
          SingleActivator(LogicalKeyboardKey.arrowDown): NextFocusIntent(),
          SingleActivator(LogicalKeyboardKey.arrowUp): PreviousFocusIntent(),
        },
        child: Actions(
          actions: {
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) => dismiss(),
            ),
          },
          child: AnimatedBuilder(
            animation: _lift,
            child: RepaintBoundary(key: _panelKey, child: menu),
            builder: (_, child) {
              final progress = _panelProgress(_lift.value);
              return IgnorePointer(
                ignoring: progress == 0,
                child: Opacity(
                  opacity: _panelOpacity,
                  child: _pullTransition
                      ? FractionalTranslation(
                          translation: Offset(0, 1 - progress),
                          child: child,
                        )
                      : Transform.scale(
                          scale: .92 + .08 * progress,
                          child: child,
                        ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildAccessory(FluxContextMenuAccessoryBuilder builder) {
    return AnimatedBuilder(
      animation: _lift,
      child: Builder(
        builder: (context) => builder(context, (action) {
          if (isEnabled) _dismiss(action: action);
        }),
      ),
      builder: (_, child) {
        final progress = _panelProgress(_lift.value);
        return IgnorePointer(
          ignoring: progress == 0,
          child: Opacity(
            opacity: _panelOpacity,
            child: Transform.scale(
              scale: .92 + .08 * progress,
              alignment: Alignment.bottomCenter,
              child: child,
            ),
          ),
        );
      },
    );
  }

  void _observeViewport(Size size, _LiftViewport viewport) {
    final metrics = (size, viewport.bounds, viewport.safe);
    final previous = _lastViewport;
    if (previous == metrics) return;
    _lastViewport = metrics;
    if (previous == null) return;
    // 窗口切换到并排布局时结束下拉，继续展开。
    final settleDrag = viewport.wide && _draggingPanel;
    if (settleDrag) _draggingPanel = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_acceptsInput.value) return;
      _refreshOrigin();
      if (settleDrag && _backStart == null) _open();
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return InteractionGate(
      enabled: _acceptsInput,
      child: BlockSemantics(
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildScrim(context),
            FadeTransition(
              opacity: _opacity,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final size = constraints.biggest;
                  final press = widget.pressAnchor?.withinRect(_origin.bounds);
                  final anchor = press == null
                      ? _origin.visible.center
                      : _inside(_origin.visible, press);
                  final viewport = _LiftViewport(size, media, anchor);
                  _observeViewport(size, viewport);
                  if (!_menuFocus.hasFocus) {
                    _previousFocus ??= FocusManager.instance.primaryFocus;
                  }
                  return CustomMultiChildLayout(
                    delegate: _LiftLayout(
                      origin: _origin,
                      previewFit: widget.previewFit,
                      minPreviewWidth: widget.minPreviewWidth,
                      anchor: anchor,
                      lift: _lift,
                      viewport: viewport,
                      pointer: widget.secondary ? anchor : null,
                    ),
                    children: [
                      LayoutId(
                        id: _LiftPart.preview,
                        child: _buildPreview(context),
                      ),
                      if (widget.accessoryBuilder case final builder?)
                        LayoutId(
                          id: _LiftPart.accessory,
                          child: _buildAccessory(builder),
                        ),
                      LayoutId(
                        id: _LiftPart.panel,
                        child: _buildPanel(context, viewport.wide),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _LiftPart { preview, accessory, panel }

typedef _PreviewGroup = ({Size preview, Size accessory, double above});

/// 同一轮布局先量操作列表，再给预览分配空间。
class _LiftLayout extends MultiChildLayoutDelegate {
  _LiftLayout({
    required this.origin,
    required this.lift,
    required this.previewFit,
    required this.minPreviewWidth,
    required this.anchor,
    required this.viewport,
    required this.pointer,
  }) : super(relayout: lift);

  final _LiftOrigin origin;
  final Animation<double> lift;
  final FluxContextMenuPreviewFit previewFit;
  final double minPreviewWidth;
  final Offset anchor;
  final _LiftViewport viewport;
  final Offset? pointer;

  // 附件按实际高度占位。极矮窗口仍为可滚动的正文留出空间。
  _PreviewGroup _measurePreview(Size available) {
    final gap = math.min(FluxSpacing.small, available.height / 8);
    final accessory = hasChild(_LiftPart.accessory)
        ? layoutChild(
            _LiftPart.accessory,
            BoxConstraints(
              maxWidth: available.width,
              maxHeight: (available.height - gap) * 2 / 3,
            ),
          )
        : Size.zero;
    final above = accessory.height > 0 ? accessory.height + gap : 0.0;
    final preview = _previewSize(
      Size(available.width, available.height - above),
    );
    return (preview: preview, accessory: accessory, above: above);
  }

  Rect _placePreview(_PreviewGroup group, Offset position, Rect area) {
    final target = position & group.preview;
    if (!hasChild(_LiftPart.accessory)) return target;
    // 附件可比预览更宽，沿预览中心移动，靠边时单独避让。
    final centerX = lerpDouble(
      origin.visible.center.dx,
      target.center.dx,
      Curves.easeOutCubic.transform(lift.value),
    )!;
    final left = clampDouble(
      centerX - group.accessory.width / 2,
      area.left,
      math.max(area.left, area.right - group.accessory.width),
    );
    // 快捷操作跟随正在绘制的卡片上沿，避免与短消息展开后的正文重叠。
    final t = lift.value;
    final top = previewFit == FluxContextMenuPreviewFit.content
        ? lerpDouble(origin.visible.center.dy, target.center.dy, t)! -
              target.height * _contentScale(t) / 2
        : lerpDouble(origin.visible.top, target.top, t)!;
    positionChild(
      _LiftPart.accessory,
      Offset(left, math.max(area.top, top - group.above)),
    );
    return target;
  }

  Size _previewSize(Size available) {
    if (previewFit == FluxContextMenuPreviewFit.content) {
      final width = math.min(
        420.0,
        math.min(
          math.max(origin.bounds.width, minPreviewWidth),
          available.width,
        ),
      );
      return layoutChild(
        _LiftPart.preview,
        BoxConstraints(
          minWidth: width,
          maxWidth: width,
          maxHeight: available.height,
        ),
      );
    }
    return applyBoxFit(
      previewFit == FluxContextMenuPreviewFit.contain
          ? BoxFit.contain
          : BoxFit.scaleDown,
      origin.bounds.size,
      available,
    ).destination;
  }

  // 窄窗按实际行高给菜单留位。优先放在预览下方，空间不足时
  // 选择离原位置更近的一侧，只有超出安全区的部分需要平移。
  Rect _layoutStacked() {
    final safe = viewport.safe;
    final area = EdgeInsets.symmetric(
      horizontal: math.min(16.0, safe.width / 8),
      vertical: math.min(FluxMenuStyle.safeMargin, safe.height / 8),
    ).deflateRect(safe);
    final width = math.min(area.width, _menuWidth);
    final gap = math.min(10.0, area.height / 8);
    final panel = layoutChild(
      _LiftPart.panel,
      BoxConstraints(
        minWidth: width,
        maxWidth: width,
        maxHeight: area.height * .52,
      ),
    );
    final group = _measurePreview(
      Size(
        math.min(480.0, area.width),
        math.max(0.0, area.height - panel.height - gap),
      ),
    );
    final preview = group.preview;
    final source = origin.visible.center;
    final left = clampDouble(
      source.dx - preview.width / 2,
      area.left,
      math.max(area.left, area.right - preview.width),
    );
    final reserved = panel.height + gap;
    final desired = source.dy - preview.height / 2;
    final below =
        desired + preview.height + reserved <= area.bottom ||
        source.dy <= area.center.dy;
    final minY = area.top + group.above + (below ? 0 : reserved);
    final maxY = area.bottom - preview.height - (below ? reserved : 0);
    final top = clampDouble(desired, minY, math.max(minY, maxY));
    final alignRight = anchor.dx > area.center.dx;
    final x = alignRight ? left + preview.width - panel.width : left;
    final y = below ? top + preview.height + gap : top - group.above - reserved;
    positionChild(
      _LiftPart.panel,
      Offset(
        clampDouble(
          x,
          area.left,
          math.max(area.left, area.right - panel.width),
        ),
        y,
      ),
    );
    return _placePreview(group, Offset(left, top), area);
  }

  Rect _layoutBesideSource() {
    // 极矮的横窗也保留可滚动的列表空间。
    final safe = viewport.safe;
    final verticalMargin = math.min(24.0, math.max(0.0, safe.height / 8));
    final area = EdgeInsets.symmetric(
      horizontal: 24,
      vertical: verticalMargin,
    ).deflateRect(safe);
    final panelWidth = clampDouble(area.width * 0.26, 200, 264);
    final panel = layoutChild(
      _LiftPart.panel,
      BoxConstraints(
        minWidth: panelWidth,
        maxWidth: panelWidth,
        maxHeight: math.max(0, area.height),
      ),
    );
    final source = _inside(area, origin.visible.center);
    final click = pointer;
    // 触摸时优先让预览留在来源一侧；右键时优先让首项落在指针旁。
    final menuOnRight = click == null
        ? source.dx <= area.center.dx
        : click.dx >= area.center.dx;
    final pointerX = click == null
        ? null
        : clampDouble(
            menuOnRight ? click.dx - 12 : click.dx - panel.width + 12,
            area.left,
            area.right - panel.width,
          );
    final minX = menuOnRight
        ? area.left
        : (pointerX ?? area.left) + panel.width + _sideGap;
    final maxX = menuOnRight
        ? (pointerX ?? area.right - panel.width) - _sideGap
        : area.right;
    final group = _measurePreview(
      Size(
        math.min(800.0, math.max(0.0, maxX - minX)),
        math.max(0.0, area.height),
      ),
    );
    final previewSize = group.preview;
    final width = math.max(group.accessory.width, previewSize.width);
    final groupX = pointerX == null
        ? clampDouble(source.dx - width / 2, minX, math.max(minX, maxX - width))
        : menuOnRight
        ? maxX - width
        : minX;
    final panelX =
        pointerX ??
        (menuOnRight
            ? groupX + width + _sideGap
            : groupX - panel.width - _sideGap);
    final previewX = groupX + (width - previewSize.width) / 2;
    final previewY = clampDouble(
      source.dy - previewSize.height / 2,
      area.top + group.above,
      area.top + math.max(group.above, area.height - previewSize.height),
    );
    final panelY = clampDouble(
      click == null
          ? source.dy - panel.height / 2
          : click.dy - 8 - FluxSpacing.touchTarget / 2,
      area.top,
      area.top + math.max(0.0, area.height - panel.height),
    );
    final reveal = _panelProgress(lift.value);
    positionChild(
      _LiftPart.panel,
      Offset(panelX + (menuOnRight ? -10 : 10) * (1 - reveal), panelY),
    );
    return _placePreview(group, Offset(previewX, previewY), area);
  }

  @override
  void performLayout(Size size) {
    final target = viewport.wide ? _layoutBesideSource() : _layoutStacked();
    final t = lift.value;
    // 先向屏幕中央靠拢，再完成放大。侧边来源浮起时因此有一条浅弧线。
    final centerX = lerpDouble(
      origin.visible.center.dx,
      target.center.dx,
      Curves.easeOutCubic.transform(t),
    )!;
    if (previewFit == FluxContextMenuPreviewFit.content) {
      final centerY = lerpDouble(
        origin.visible.center.dy,
        target.center.dy,
        t,
      )!;
      positionChild(
        _LiftPart.preview,
        Offset(centerX - target.width / 2, centerY - target.height / 2),
      );
      return;
    }
    final preview = Rect.lerp(origin.visible, target, t)!;
    final double left = clampDouble(
      centerX - preview.width / 2,
      0.0,
      math.max(0.0, size.width - preview.width),
    );
    layoutChild(_LiftPart.preview, BoxConstraints.tight(preview.size));
    positionChild(_LiftPart.preview, Offset(left, preview.top));
  }

  @override
  bool shouldRelayout(_LiftLayout oldDelegate) =>
      origin != oldDelegate.origin ||
      viewport.bounds != oldDelegate.viewport.bounds ||
      viewport.safe != oldDelegate.viewport.safe ||
      previewFit != oldDelegate.previewFit ||
      minPreviewWidth != oldDelegate.minPreviewWidth ||
      anchor != oldDelegate.anchor ||
      pointer != oldDelegate.pointer ||
      lift != oldDelegate.lift;
}

class _PanelScrollController extends ScrollController {
  _PanelScrollController(this.menu);
  final _ContextMenuViewState menu;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _PanelScrollPosition(
    menu: menu,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _PanelScrollPosition extends ScrollPositionWithSingleContext {
  _PanelScrollPosition({
    required this.menu,
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  final _ContextMenuViewState menu;

  @override
  void applyUserOffset(double delta) {
    if (delta > 0 && pixels > minScrollExtent) {
      final contentDelta = math.min(delta, pixels - minScrollExtent);
      super.applyUserOffset(contentDelta);
      delta -= contentDelta;
    }
    final remaining = menu._consumePanelDrag(delta);
    if (remaining != 0) super.applyUserOffset(remaining);
  }

  @override
  void goBallistic(double velocity) {
    final handled = menu._releasePanel(-velocity);
    super.goBallistic(handled ? 0 : velocity);
  }
}
