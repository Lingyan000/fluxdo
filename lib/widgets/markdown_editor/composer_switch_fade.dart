import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/preloaded_data_service.dart';
import 'composer_shortcuts.dart' show composerDirectionActivator;
import 'composer_target.dart';

/// 切换模式瞬间用于承接平台输入连接的极简保活客户端。
///
/// 在销毁旧编辑器之前先调用 `TextInput.attach` 接管 `_currentConnection`，
/// 使旧编辑器 `dispose()` 调用 `close()` 时因不再是活跃连接而跳过
/// `TextInput.clearClient` / `_scheduleHide()`，避免移动端软键盘闪退下滑再弹起。
class _SwitchImeKeepAliveClient with TextInputClient {
  @override
  TextEditingValue? get currentTextEditingValue => null;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {}

  @override
  void performAction(TextInputAction action) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void insertTextPlaceholder(Size size) {}

  @override
  void removeTextPlaceholder() {}

  @override
  void showToolbar() {}
}

/// 驱动富文本 ↔ 源码模式「局部正文快照定格 + 清透失焦→对焦过渡 + 软键盘保活接棒」的控制器。
class ComposerSwitchTransitionController {
  _ComposerSwitchFadeState? _state;
  int _epoch = 0;

  void _attach(_ComposerSwitchFadeState state) {
    _state = state;
  }

  void _detach(_ComposerSwitchFadeState state) {
    if (identical(_state, state)) {
      _state = null;
    }
  }

  /// 当前是否正处于模式切换的异步等待期（如源码切富文本导入中）。
  bool get isWaitingForReady => _state?._waitingForReady ?? false;

  /// 在宿主 `setState` 切换编辑器前调用：
  /// 1. 同步抓取正文视口画面及精确标题裁切线（排除顶部标题、字数、工具岛与键盘）；
  /// 2. 若 [keepKeyboardAlive] 为 true，提前用保活客户端接管 TextInput 连接，
  ///    防止旧编辑器 `dispose()` 触发 `TextInput.clearClient` 把软键盘踹下去。
  int captureBeforeSwitch({
    bool waitForReady = false,
    bool keepKeyboardAlive = false,
  }) {
    final token = ++_epoch;
    _state?._captureBeforeSwitch(
      token: token,
      waitForReady: waitForReady,
      keepKeyboardAlive: keepKeyboardAlive,
    );
    return token;
  }

  /// 通知当前等待中的目标编辑器已首帧就绪，可以开始淡出旧快照并合焦新正文。
  void markReady([int? token]) {
    if (token != null && token != _epoch) return;
    _state?._markReady(token ?? _epoch);
  }

  /// 取消仍在等待的过渡（如切入预览或放弃切换），避免残留快照、计时器与保活连接。
  void cancelPending() {
    ++_epoch;
    _state?._cancelPending();
  }

  void dispose() {
    _state?._cancelPending();
    _state = null;
  }
}

/// 临界阻尼弹簧（dampingRatio = 1.0）：起手迅速响应、收尾顺滑无过冲。
SpringDescription _criticallyDampedSpring(double responseSeconds) {
  final omega = 2 * math.pi / responseSeconds;
  return SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: omega * omega,
    ratio: 1.0,
  );
}

const Tolerance _kSpringTolerance = Tolerance(distance: 0.001, velocity: 0.001);

/// 双模切换的局部光学失焦→对焦过渡协调作用域。
///
/// 托管临界阻尼弹簧、1:1 原尺寸局部快照与软键盘保活接棒：
/// - 标题栏、字数统计、工具岛圆角外壳与软键盘占位全程保持 100% 锐利不动；
/// - 正文区采用清透交替柔焦（旧正文前段快散淡出，新正文错拍柔和浮现合焦），
///   杜绝双层叠加发黑或拉伸错位双影；
/// - 静止态关闭 [ImageFiltered]（零离屏开销），并尊重“减弱动态效果”无障碍设置。
class ComposerSwitchFade extends StatefulWidget {
  const ComposerSwitchFade({
    super.key,
    required this.child,
    this.target = const ComposerTarget(),
    this.controller,
    this.duration = const Duration(milliseconds: 260),
    this.maxBlurSigma = 3.0,
    this.enterInitialScale = 0.99,
    this.exitTargetScale = 1.004,
    this.slowIndicatorDelay = const Duration(milliseconds: 260),
    this.maxWaitDuration = const Duration(milliseconds: 2500),
  });

  final Widget child;
  final ComposerTarget target;
  final ComposerSwitchTransitionController? controller;

  /// 临界阻尼弹簧响应周期（设为 [Duration.zero] 时直接瞬切）。
  final Duration duration;

  /// 正文区柔焦过渡的高斯模糊峰值（逻辑像素 sigma）。
  final double maxBlurSigma;

  /// 新正文进入对焦前的轻微起始缩放比例。
  final double enterInitialScale;

  /// 旧正文快照散焦淡出时的极微外扩比例。
  final double exitTargetScale;

  /// 等待富文本异步导入超过该阈值时，在正文顶缘显示极轻的细进度条提示并轻度柔焦。
  final Duration slowIndicatorDelay;

  /// 兜底超时：防止异常路径漏调 [ComposerSwitchTransitionController.markReady] 导致快照长期停留。
  final Duration maxWaitDuration;

  @override
  State<ComposerSwitchFade> createState() => _ComposerSwitchFadeState();
}

class _ComposerSwitchFadeState extends State<ComposerSwitchFade>
    with SingleTickerProviderStateMixin {
  static const double _kSnapshotFadePortion = 0.42;
  static const double _kEnterFadeStart = 0.14;
  static const double _kEnterFadeEnd = 0.65;
  static const double _kFallbackFadePortion = 0.45;
  static const double _kSlowWaitBlurSigma = 1.8;

  final GlobalKey _fallbackBoundaryKey = GlobalKey();

  // 仅影响本次撰写的正文排版，切换编辑器时保留，不写进帖子内容。
  TextDirection? _direction;
  void _toggleDirection() {
    final current = _direction ?? Directionality.of(context);
    setState(() {
      _direction = current == TextDirection.ltr
          ? TextDirection.rtl
          : TextDirection.ltr;
    });
  }

  /// 当前挂载的正文视口抓拍槽位；存在时仅过渡正文区，不动外层 Chrome。
  _ComposerBodyTransitionViewportState? _registeredViewport;
  bool _useScopedSlots = false;

  late final AnimationController _anim = AnimationController.unbounded(
    vsync: this,
    value: 1.0, // 首挂载处于完成态，打开页面无闪烁
  )..addStatusListener(_onAnimStatusChanged);

  /// 通知内部槽位响应快照创建/释放/慢导入提示变化。
  final ValueNotifier<int> _stateVersion = ValueNotifier<int>(0);

  ui.Image? _snapshot;
  Size? _snapshotLogicalSize;
  double _snapshotClipTop = 0.0;
  int _activeToken = 0;
  bool _waitingForReady = false;
  bool _showSlowIndicator = false;
  bool _didCaptureForCurrentUpdate = false;
  bool _isModeSwitchTransition = false;
  Timer? _slowIndicatorTimer;
  Timer? _maxWaitTimer;

  // 软键盘保活接棒连接（仅在移动端切模式期间短暂占住活跃 TextInputClient，
  // 待新编辑器聚焦自动顶替或超时安全关闭）。
  final _SwitchImeKeepAliveClient _imeKeepAliveClient =
      _SwitchImeKeepAliveClient();
  TextInputConnection? _imeKeepAliveConnection;
  Timer? _imeKeepAliveTimer;

  bool get isWaitingForReady => _waitingForReady;
  bool get showSlowIndicator => _showSlowIndicator;
  ui.Image? get snapshot => _snapshot;
  Size? get snapshotLogicalSize => _snapshotLogicalSize;
  double get snapshotClipTop => _snapshotClipTop;
  bool get hasActiveSnapshot => _snapshot != null;
  bool get isModeSwitchSettling =>
      _isModeSwitchTransition && _anim.value < 0.999;

  void _registerViewport(_ComposerBodyTransitionViewportState viewport) {
    _registeredViewport = viewport;
  }

  void _unregisterViewport(_ComposerBodyTransitionViewportState viewport) {
    if (identical(_registeredViewport, viewport)) {
      _registeredViewport = null;
    }
  }

  void _bumpStateVersion() {
    _stateVersion.value++;
  }

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
  }

  @override
  void didUpdateWidget(covariant ComposerSwitchFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }

    final childReplaced = !Widget.canUpdate(oldWidget.child, widget.child);
    if (!childReplaced) return;

    final capturedThisTurn = _didCaptureForCurrentUpdate;
    _didCaptureForCurrentUpdate = false;

    if (capturedThisTurn && _snapshot != null) {
      if (!_waitingForReady) {
        _startRefocusAnimation();
      }
      return;
    }

    // 兜底路径（未主动抓拍或首帧由占位切入真实编辑器）：轻柔对焦淡入。
    _clearWaitTimers();
    _waitingForReady = false;
    _showSlowIndicator = false;
    _isModeSwitchTransition = false;
    _useScopedSlots = false;
    _disposeSnapshot();
    _bumpStateVersion();
    _startRefocusAnimation();
  }

  bool get _animationsDisabled =>
      widget.duration == Duration.zero ||
      (mounted && isReducedMotionEnabled(context));

  double get _springResponseSeconds =>
      (widget.duration.inMicroseconds / 1000000.0).clamp(0.12, 1.0);

  void _acquireImeKeepAlive({required bool waitForReady}) {
    _releaseImeKeepAlive();
    try {
      final viewId = View.maybeOf(context)?.viewId;
      final brightness = Theme.of(context).brightness;
      final connection = TextInput.attach(
        _imeKeepAliveClient,
        TextInputConfiguration(
          viewId: viewId,
          inputType: TextInputType.multiline,
          inputAction: TextInputAction.newline,
          keyboardAppearance: brightness,
        ),
      );
      _imeKeepAliveConnection = connection;
      final timeout = waitForReady
          ? widget.maxWaitDuration + widget.duration
          : const Duration(milliseconds: 450);
      _imeKeepAliveTimer = Timer(timeout, _releaseImeKeepAlive);
    } catch (_) {
      _imeKeepAliveConnection = null;
    }
  }

  void _releaseImeKeepAlive() {
    _imeKeepAliveTimer?.cancel();
    _imeKeepAliveTimer = null;
    final conn = _imeKeepAliveConnection;
    _imeKeepAliveConnection = null;
    if (conn != null && conn.attached) {
      conn.close();
    }
  }

  void _captureBeforeSwitch({
    required int token,
    required bool waitForReady,
    required bool keepKeyboardAlive,
  }) {
    if (!mounted) return;
    _clearWaitTimers();
    _activeToken = token;
    _showSlowIndicator = false;
    _isModeSwitchTransition = true;

    if (keepKeyboardAlive) {
      _acquireImeKeepAlive(waitForReady: waitForReady);
    }

    ui.Image? image;
    Size? logicalSize;
    var clipTop = 0.0;
    final viewport = _registeredViewport;
    if (viewport != null && viewport.mounted) {
      final captured = viewport._captureViewportSnapshot();
      image = captured?.image;
      logicalSize = captured?.logicalSize;
      clipTop = captured?.clipTop ?? 0.0;
      _useScopedSlots = true;
    } else {
      final captured = _tryCaptureBoundaryImage(_fallbackBoundaryKey);
      image = captured?.image;
      logicalSize = captured?.logicalSize;
      _useScopedSlots = false;
    }

    _disposeSnapshot();
    _snapshot = image;
    _snapshotLogicalSize = logicalSize;
    _snapshotClipTop = clipTop;
    _didCaptureForCurrentUpdate = image != null;

    if (image == null) {
      _waitingForReady = waitForReady && _useScopedSlots;
      _anim.stop();
      _anim.value = 0.0;
      _bumpStateVersion();
      if (_waitingForReady) {
        _startWaitTimers(token);
      }
      return;
    }

    _waitingForReady = waitForReady;
    _anim.stop();
    _anim.value = 0.0;
    _bumpStateVersion();
    if (!_useScopedSlots) {
      setState(() {});
    }

    if (waitForReady) {
      _startWaitTimers(token);
    }
  }

  void _startWaitTimers(int token) {
    _slowIndicatorTimer = Timer(widget.slowIndicatorDelay, () {
      if (!mounted || !_waitingForReady || _activeToken != token) return;
      _showSlowIndicator = true;
      _bumpStateVersion();
      if (!_useScopedSlots) {
        setState(() {});
      }
    });
    _maxWaitTimer = Timer(widget.maxWaitDuration, () {
      if (!mounted || !_waitingForReady || _activeToken != token) return;
      _markReady(token);
    });
  }

  ({ui.Image image, Size logicalSize})? _tryCaptureBoundaryImage(
    GlobalKey boundaryKey,
  ) {
    final renderObject = boundaryKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) return null;
    if (!renderObject.attached || renderObject.debugNeedsPaint) return null;
    final size = renderObject.size;
    if (size.isEmpty || !size.width.isFinite || !size.height.isFinite) {
      return null;
    }
    try {
      final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
      return (
        image: renderObject.toImageSync(pixelRatio: dpr),
        logicalSize: size,
      );
    } catch (_) {
      return null;
    }
  }

  void _markReady(int token) {
    if (!mounted || _activeToken != token) return;
    _clearWaitTimers();
    final wasWaiting = _waitingForReady;
    final hadIndicator = _showSlowIndicator;
    _waitingForReady = false;
    _showSlowIndicator = false;
    if (wasWaiting || hadIndicator) {
      _bumpStateVersion();
      if (!_useScopedSlots) setState(() {});
    }
    if (wasWaiting || _anim.value <= 0.001) {
      _startRefocusAnimation();
    }
  }

  void _startRefocusAnimation() {
    if (_animationsDisabled) {
      _anim.stop();
      _anim.value = 1.0;
      _isModeSwitchTransition = false;
      final hadSnapshot = _snapshot != null;
      _disposeSnapshot();
      _bumpStateVersion();
      if (hadSnapshot && !_useScopedSlots && mounted) {
        setState(() {});
      }
      return;
    }
    final simulation = SpringSimulation(
      _criticallyDampedSpring(_springResponseSeconds),
      0.0,
      1.0,
      0.0,
      tolerance: _kSpringTolerance,
    );
    _anim.animateWith(simulation);
  }

  void _cancelPending() {
    _clearWaitTimers();
    _releaseImeKeepAlive();
    _didCaptureForCurrentUpdate = false;
    _waitingForReady = false;
    _isModeSwitchTransition = false;
    final needsUpdate = _snapshot != null || _showSlowIndicator;
    _showSlowIndicator = false;
    _disposeSnapshot();
    _anim.stop();
    _anim.value = 1.0;
    if (needsUpdate) {
      _bumpStateVersion();
      if (mounted && !_useScopedSlots) {
        setState(() {});
      }
    }
  }

  void _onAnimStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _anim.value = 1.0;
      _isModeSwitchTransition = false;
      _clearWaitTimers();
      _releaseImeKeepAlive();
      _waitingForReady = false;
      _showSlowIndicator = false;
      final hadSnapshot = _snapshot != null;
      _disposeSnapshot();
      _bumpStateVersion();
      if (hadSnapshot && !_useScopedSlots && mounted) {
        setState(() {});
      }
    }
  }

  void _clearWaitTimers() {
    _slowIndicatorTimer?.cancel();
    _slowIndicatorTimer = null;
    _maxWaitTimer?.cancel();
    _maxWaitTimer = null;
  }

  void _disposeSnapshot() {
    final image = _snapshot;
    _snapshot = null;
    _snapshotLogicalSize = null;
    image?.dispose();
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _clearWaitTimers();
    _releaseImeKeepAlive();
    _disposeSnapshot();
    _stateVersion.dispose();
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 始终保持外层树结构恒定，零 reparent。
    // 当内部挂载了局部正文槽位（_useScopedSlots == true）时，外层不做任何模糊、缩放与快照，
    // 标题栏、字数统计、工具岛外壳与键盘占位区 100% 锐利不动。
    final fallbackSnapshot = _useScopedSlots ? null : _snapshot;
    final reduceMotion = isReducedMotionEnabled(context);
    final allowBlur = isBlurTransitionEnabled(context);
    final hasFallbackSnapshot = fallbackSnapshot != null;
    return _ComposerSwitchScope(
      state: this,
      child: RepaintBoundary(
        key: _fallbackBoundaryKey,
        child: ClipRect(
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              AnimatedBuilder(
                animation: Listenable.merge([_anim, _stateVersion]),
                builder: (context, child) {
                  if (_useScopedSlots) {
                    return Transform.scale(
                      scale: 1.0,
                      child: ImageFiltered(
                        enabled: false,
                        imageFilter: ui.ImageFilter.blur(sigmaX: 0, sigmaY: 0),
                        child: Opacity(opacity: 1.0, child: child),
                      ),
                    );
                  }
                  final p = _anim.value.clamp(0.0, 1.0);
                  final settling = !reduceMotion && p < 0.999;
                  final blurScale = hasFallbackSnapshot ? 1.0 : 0.6;
                  final sigma = allowBlur && settling
                      ? widget.maxBlurSigma * blurScale * (1.0 - p)
                      : 0.0;
                  final scale = settling
                      ? widget.enterInitialScale +
                            (1.0 - widget.enterInitialScale) * p
                      : 1.0;
                  final opacity = !settling
                      ? 1.0
                      : hasFallbackSnapshot
                      ? Curves.easeOut.transform(
                          ((p - _kEnterFadeStart) /
                                  (_kEnterFadeEnd - _kEnterFadeStart))
                              .clamp(0.0, 1.0),
                        )
                      : Curves.easeOut.transform(
                          (p / _kFallbackFadePortion).clamp(0.0, 1.0),
                        );
                  return Transform.scale(
                    scale: scale,
                    filterQuality: settling ? FilterQuality.medium : null,
                    child: ImageFiltered(
                      enabled: sigma > kBlurTransitionDisableThreshold,
                      imageFilter: ui.ImageFilter.blur(
                        sigmaX: sigma,
                        sigmaY: sigma,
                        tileMode: ui.TileMode.clamp,
                      ),
                      child: Opacity(opacity: opacity, child: child),
                    ),
                  );
                },
                child: ComposerTargetScope(
                  target: widget.target,
                  direction: _direction ?? Directionality.of(context),
                  toggleDirection:
                      PreloadedDataService()
                              .siteSettingsSync?['support_mixed_text_direction'] ==
                          true
                      ? _toggleDirection
                      : null,
                  child: widget.child,
                ),
              ),
              if (hasFallbackSnapshot)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: _buildSnapshotOverlay(
                        snapshot: fallbackSnapshot,
                        logicalSize: _snapshotLogicalSize,
                        clipTop: 0.0,
                        reduceMotion: reduceMotion,
                        allowBlur: allowBlur,
                      ),
                    ),
                  ),
                ),
              if (!_useScopedSlots && _showSlowIndicator)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: _buildSlowProgressBar(context),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSnapshotOverlay({
    required ui.Image snapshot,
    required Size? logicalSize,
    required double clipTop,
    required bool reduceMotion,
    required bool allowBlur,
  }) {
    // 按抓拍时的原逻辑尺寸 1:1 锚定在左上角（绝不用满屏 BoxFit.fill 拉伸变形），
    // 即使键盘或输入法工具条高度微变，旧标题区也永远稳稳落在 clipTop 上方被裁掉，零双影错位。
    final rawSnapshot = logicalSize != null
        ? ClipRect(
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: logicalSize.width,
              maxWidth: logicalSize.width,
              minHeight: logicalSize.height,
              maxHeight: logicalSize.height,
              child: RawImage(
                image: snapshot,
                fit: BoxFit.fill,
                filterQuality: FilterQuality.medium,
              ),
            ),
          )
        : RawImage(
            image: snapshot,
            fit: BoxFit.none,
            alignment: Alignment.topLeft,
            filterQuality: FilterQuality.medium,
          );

    final content = AnimatedBuilder(
      animation: Listenable.merge([_anim, _stateVersion]),
      builder: (context, child) {
        final p = _anim.value.clamp(0.0, 1.0);
        final exitT = (p / _kSnapshotFadePortion).clamp(0.0, 1.0);
        final opacity = (1.0 - Curves.easeIn.transform(exitT)).clamp(0.0, 1.0);
        if (opacity <= 0.001) return const SizedBox.shrink();

        final double sigma;
        final double scale;
        if (reduceMotion) {
          sigma = 0.0;
          scale = 1.0;
        } else if (_waitingForReady && _showSlowIndicator) {
          sigma = allowBlur ? _kSlowWaitBlurSigma : 0.0;
          scale = 1.0;
        } else {
          sigma = allowBlur
              ? widget.maxBlurSigma * Curves.easeOut.transform(exitT)
              : 0.0;
          scale = 1.0 + (widget.exitTargetScale - 1.0) * exitT;
        }

        return Transform.scale(
          scale: scale,
          alignment: Alignment.topCenter,
          filterQuality: scale != 1.0 ? FilterQuality.medium : null,
          child: ImageFiltered(
            enabled: sigma > kBlurTransitionDisableThreshold,
            imageFilter: ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: ui.TileMode.clamp,
            ),
            child: Opacity(opacity: opacity, child: child),
          ),
        );
      },
      child: rawSnapshot,
    );
    if (clipTop <= 0.5) return content;
    return ClipRect(clipper: _TopInsetClipper(clipTop), child: content);
  }

  Widget _buildSlowProgressBar(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: LinearProgressIndicator(
        minHeight: 2,
        backgroundColor: Colors.transparent,
        color: Theme.of(context).colorScheme.primary,
      ),
    ),
  );
}

class _ComposerSwitchScope extends InheritedWidget {
  const _ComposerSwitchScope({required this.state, required super.child});

  final _ComposerSwitchFadeState state;

  static _ComposerSwitchFadeState? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_ComposerSwitchScope>()?.state;

  @override
  bool updateShouldNotify(_ComposerSwitchScope oldWidget) =>
      !identical(state, oldWidget.state);
}

class _TopInsetClipper extends CustomClipper<Rect> {
  const _TopInsetClipper(this.top);

  final double top;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, top.clamp(0.0, size.height), size.width, size.height);

  @override
  bool shouldReclip(covariant _TopInsetClipper oldClipper) =>
      oldClipper.top != top;
}

/// 局部正文视口槽位：包裹编辑区 `CustomScrollView`（不含字数统计、工具岛与键盘占位）。
class ComposerBodyTransitionViewport extends StatefulWidget {
  const ComposerBodyTransitionViewport({
    super.key,
    required this.child,
    this.headerKey,
  });

  final Widget child;
  final GlobalKey? headerKey;

  @override
  State<ComposerBodyTransitionViewport> createState() =>
      _ComposerBodyTransitionViewportState();
}

class _ComposerBodyTransitionViewportState
    extends State<ComposerBodyTransitionViewport> {
  final GlobalKey _boundaryKey = GlobalKey();
  _ComposerSwitchFadeState? _scope;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextScope = _ComposerSwitchScope.maybeOf(context);
    if (!identical(nextScope, _scope)) {
      _scope?._unregisterViewport(this);
      _scope = nextScope;
      _scope?._registerViewport(this);
    }
  }

  @override
  void dispose() {
    _scope?._unregisterViewport(this);
    _scope = null;
    super.dispose();
  }

  ({ui.Image image, Size logicalSize, double clipTop})?
  _captureViewportSnapshot() {
    final renderObject = _boundaryKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) return null;
    if (!renderObject.attached || renderObject.debugNeedsPaint) return null;
    final size = renderObject.size;
    if (size.isEmpty || !size.width.isFinite || !size.height.isFinite) {
      return null;
    }

    var clipTop = 0.0;
    final headerRender = widget.headerKey?.currentContext?.findRenderObject();
    if (headerRender is RenderBox &&
        headerRender.attached &&
        headerRender.hasSize) {
      final viewportTop = renderObject.localToGlobal(Offset.zero).dy;
      final headerBottom = headerRender
          .localToGlobal(Offset(0, headerRender.size.height))
          .dy;
      clipTop = (headerBottom - viewportTop).clamp(0.0, size.height);
    }

    try {
      final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
      final image = renderObject.toImageSync(pixelRatio: dpr);
      return (image: image, logicalSize: size, clipTop: clipTop);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = _scope;
    if (scope == null) return widget.child;

    return Stack(
      fit: StackFit.passthrough,
      children: [
        RepaintBoundary(key: _boundaryKey, child: widget.child),
        Positioned.fill(
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: ValueListenableBuilder<int>(
                valueListenable: scope._stateVersion,
                builder: (context, _, _) {
                  final snapshot = scope.snapshot;
                  final showProgress = scope.showSlowIndicator;
                  if (snapshot == null && !showProgress) {
                    return const SizedBox.shrink();
                  }
                  final clipTop = scope.snapshotClipTop;
                  final reduceMotion = isReducedMotionEnabled(context);
                  final allowBlur = isBlurTransitionEnabled(context);
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      if (snapshot != null)
                        scope._buildSnapshotOverlay(
                          snapshot: snapshot,
                          logicalSize: scope.snapshotLogicalSize,
                          clipTop: clipTop,
                          reduceMotion: reduceMotion,
                          allowBlur: allowBlur,
                        ),
                      if (showProgress)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: clipTop,
                          child: scope._buildSlowProgressBar(context),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 纯正文内容入场对焦包装：只包裹正文编辑控件本身（不含顶部标题与底部工具栏）。
///
/// 采用错拍清透浮现（在旧快照前段快淡后从 `opacity: 0 → 1` 柔焦合焦），避免双层
/// 半透明灰字叠黑成深灰毛边；静止态关闭 [ImageFiltered] 零离屏开销且零 reparent。
class ComposerBodyTransitionContent extends StatelessWidget {
  const ComposerBodyTransitionContent({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = _ComposerSwitchScope.maybeOf(context);
    if (scope == null) return child;
    final target = context
        .dependOnInheritedWidgetOfExactType<ComposerTargetScope>();
    final toggle = target?.toggleDirection;

    final reduceMotion = isReducedMotionEnabled(context);
    final allowBlur = isBlurTransitionEnabled(context);
    return AnimatedBuilder(
      animation: Listenable.merge([scope._anim, scope._stateVersion]),
      builder: (context, child) {
        final p = scope._anim.value.clamp(0.0, 1.0);
        final active = scope._useScopedSlots && !reduceMotion && p < 0.999;
        final hasSnapshot = scope.hasActiveSnapshot;
        final sigma = allowBlur && active
            ? scope.widget.maxBlurSigma * (hasSnapshot ? 1.0 : 0.7) * (1.0 - p)
            : 0.0;
        final scale = active
            ? scope.widget.enterInitialScale +
                  (1.0 - scope.widget.enterInitialScale) * p
            : 1.0;
        final double opacity;
        if (!active) {
          opacity = 1.0;
        } else if (hasSnapshot) {
          opacity = Curves.easeOut.transform(
            ((p - _ComposerSwitchFadeState._kEnterFadeStart) /
                    (_ComposerSwitchFadeState._kEnterFadeEnd -
                        _ComposerSwitchFadeState._kEnterFadeStart))
                .clamp(0.0, 1.0),
          );
        } else {
          opacity = Curves.easeOut.transform(
            (p / _ComposerSwitchFadeState._kFallbackFadePortion).clamp(
              0.0,
              1.0,
            ),
          );
        }
        return Transform.scale(
          scale: scale,
          alignment: Alignment.topCenter,
          filterQuality: active ? FilterQuality.medium : null,
          child: ImageFiltered(
            enabled: sigma > kBlurTransitionDisableThreshold,
            imageFilter: ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: ui.TileMode.clamp,
            ),
            child: Opacity(opacity: opacity, child: child),
          ),
        );
      },
      child: toggle == null
          ? child
          : CallbackShortcuts(
              bindings: {composerDirectionActivator(): toggle},
              child: Directionality(
                textDirection: target!.direction,
                child: child,
              ),
            ),
    );
  }
}

/// 工具岛第二行按钮区轻柔入场过渡：外壳与第一行稳固不动，仅按钮行在切换模式时原地对焦。
class ComposerToolbarToolsTransition extends StatelessWidget {
  const ComposerToolbarToolsTransition({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = _ComposerSwitchScope.maybeOf(context);
    if (scope == null) return child;

    final reduceMotion = isReducedMotionEnabled(context);
    final allowBlur = isBlurTransitionEnabled(context);
    return AnimatedBuilder(
      animation: Listenable.merge([scope._anim, scope._stateVersion]),
      builder: (context, child) {
        if (!scope.isModeSwitchSettling || reduceMotion) {
          return ImageFiltered(
            enabled: false,
            imageFilter: ui.ImageFilter.blur(sigmaX: 0, sigmaY: 0),
            child: Opacity(opacity: 1.0, child: child),
          );
        }
        final p = scope._anim.value.clamp(0.0, 1.0);
        final t = Curves.easeOut.transform((p / 0.6).clamp(0.0, 1.0));
        final sigma = allowBlur ? (1.0 - t) * 2.0 : 0.0;
        return ImageFiltered(
          enabled: sigma > kBlurTransitionDisableThreshold,
          imageFilter: ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: ui.TileMode.decal,
          ),
          child: Opacity(opacity: t, child: child),
        );
      },
      child: child,
    );
  }
}

/// 查询当前上下文是否处于双模切换异步等待期（用于富文本导入中保活外框与键盘占位）。
bool isComposerSwitchWaitingForReady(BuildContext context) =>
    _ComposerSwitchScope.maybeOf(context)?.isWaitingForReady ?? false;
