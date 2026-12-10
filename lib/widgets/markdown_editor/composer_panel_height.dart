import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart' show Orientation;

bool isComposerDockedKeyboardHeight(double height) => height >= 200;

/// 自定义面板与正常软键盘等高；浮动/外接键盘的底部栏高度不可用作面板高度。
///
/// 插件也会缓存这些非零小高度。低于 200 的回报不足以容纳表情内容和
/// 底部切换栏，按未获得可用键盘高度处理，恢复宿主指定的默认高度。
double resolveComposerPanelHeight({
  required double keyboardHeight,
  required double fallbackHeight,
  required double safeBottom,
}) => math.max(
  isComposerDockedKeyboardHeight(keyboardHeight)
      ? keyboardHeight
      : fallbackHeight,
  safeBottom,
);

/// 追踪软键盘稳态高度，屏蔽开关键盘动画期间经过 200dp 阈值的过渡帧污染。
///
/// - 面板占底（表情/工具抽屉）或返键盘过渡期不采集过渡帧；
/// - 横竖屏切换立即重置，避免两方向串高度；
/// - 高于或等于已观测稳态的停靠高度立即生效，低值经 [settleDelay] 站稳后再收敛，
///   既避免关闭动画尾帧（如 202~215dp）把表情面板压成超矮高度，也支持切换更矮键盘。
class ComposerKeyboardHeightTracker {
  ComposerKeyboardHeightTracker({
    this.settleDelay = const Duration(milliseconds: 180),
  });

  final Duration settleDelay;
  double? _height;
  Orientation? _orientation;
  Timer? _settleTimer;
  double? _pendingHeight;
  double? _pendingReference;

  double? get observedHeight => _height;

  void cancelPending() {
    _settleTimer?.cancel();
    _settleTimer = null;
    _pendingHeight = null;
    _pendingReference = null;
  }

  /// 外部已确认真实稳态高度（返键盘到位、900ms 兜底结束或插件终态回报）时直接写入。
  void commitSettled(double height, {required Orientation orientation}) {
    cancelPending();
    _orientation = orientation;
    if (isComposerDockedKeyboardHeight(height)) {
      _height = height;
    }
  }

  /// 每次 `didChangeDependencies` 喂入最新 `viewInsets.bottom`。
  /// 返回本次是否发生了横竖屏方向切换，便于宿主同步作废旧方向锁高。
  bool observe({
    required double insetBottom,
    required Orientation orientation,
    required bool panelActive,
    required bool returningToKeyboard,
    required double Function() readLiveInset,
    required bool Function() isActiveForCommit,
    double? pluginKeyboardHeight,
    double? referenceHeight,
  }) {
    final orientationChanged =
        _orientation != null && _orientation != orientation;
    if (orientationChanged) {
      cancelPending();
      _height = null;
    }
    _orientation = orientation;

    if (panelActive ||
        returningToKeyboard ||
        !isComposerDockedKeyboardHeight(insetBottom)) {
      cancelPending();
      return orientationChanged;
    }

    final trustedPlugin =
        pluginKeyboardHeight != null &&
            isComposerDockedKeyboardHeight(pluginKeyboardHeight)
        ? pluginKeyboardHeight
        : null;
    final fallbackReference =
        referenceHeight != null &&
            isComposerDockedKeyboardHeight(referenceHeight)
        ? referenceHeight
        : null;
    final retainedReference = fallbackReference ?? _pendingReference;
    final reference = _height ?? trustedPlugin ?? retainedReference;
    if (reference == null || insetBottom >= reference - 0.5) {
      cancelPending();
      _height = insetBottom;
      return orientationChanged;
    }

    if (_pendingHeight != null && (insetBottom - _pendingHeight!).abs() <= 0.5) {
      _pendingReference = retainedReference;
      return orientationChanged;
    }
    cancelPending();
    _pendingHeight = insetBottom;
    _pendingReference = retainedReference;
    final expectedOrientation = orientation;
    _settleTimer = Timer(settleDelay, () {
      _settleTimer = null;
      final candidate = _pendingHeight;
      _pendingHeight = null;
      _pendingReference = null;
      if (candidate == null ||
          _orientation != expectedOrientation ||
          !isActiveForCommit()) {
        return;
      }
      final live = readLiveInset();
      if (isComposerDockedKeyboardHeight(live) &&
          (live - candidate).abs() <= 1.0) {
        _height = live;
      }
    });
    return orientationChanged;
  }

  /// 计算当前可用于表情面板的基准高度：
  /// 若实时高度低于已确认稳态或当前方向可信插件缓存（说明尚未通过稳态确认，多为升降过渡帧），
  /// 沿用参考高度，避免把半程 200~220dp 锁给表情面板。
  double resolvePanelHeight({
    required double liveInset,
    required double? pluginKeyboardHeight,
    required double fallbackHeight,
    required double safeBottom,
  }) {
    final trustedPlugin =
        pluginKeyboardHeight != null &&
            isComposerDockedKeyboardHeight(pluginKeyboardHeight)
        ? pluginKeyboardHeight
        : null;
    final rawKeyboardHeight = isComposerDockedKeyboardHeight(liveInset)
        ? math.max(
            liveInset,
            _height ?? trustedPlugin ?? _pendingReference ?? 0.0,
          )
        : (_height ?? (pluginKeyboardHeight ?? 0.0));
    return resolveComposerPanelHeight(
      keyboardHeight: rawKeyboardHeight,
      fallbackHeight: fallbackHeight,
      safeBottom: safeBottom,
    );
  }

  void dispose() => cancelPending();
}
