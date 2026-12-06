import 'package:common_ui/common_ui.dart'
    show
        PredictiveBackCoordinator,
        PredictiveBackParticipant,
        PredictiveBackPriority;
import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter/widgets.dart';

/// 让非路由的嵌入式浮层（分类抽屉 / 通知侧栏 / 二楼广场 / 投影层等）
/// 统一接入 [PredictiveBackCoordinator] 消费 Android 预测式返回手势。
///
/// 特性：
/// - 通过全局仲裁器严格单认领，按 [priority] 与 [order] 自动处理层级互斥；
/// - 内置 start 重入防护（延续同一手势不重复触发 [onStart]，避免重置起点）；
/// - 同步传递首帧非零进度；
/// - App 进后台/锁屏或浮层中途 [dispose] 时自动代打 [onCancel] 防止卡半开；
/// - 仅在 Android 平台向仲裁器注册，其它平台零监听开销。
class PredictiveBackOverlayHandler {
  PredictiveBackOverlayHandler({
    required this.isEnabled,
    required this.onStart,
    required this.onUpdate,
    required this.onCancel,
    required this.onCommit,
    this.priority = PredictiveBackPriority.overlay,
    this.order = 0,
  });

  final bool Function() isEnabled;
  final VoidCallback onStart;
  final ValueChanged<double> onUpdate;
  final VoidCallback onCancel;
  final VoidCallback onCommit;
  final PredictiveBackPriority priority;
  final int order;

  bool _gestureActive = false;
  bool _attached = false;

  late final PredictiveBackParticipant _participant = PredictiveBackParticipant(
    priority: priority,
    order: order,
    canResume: (event) => _gestureActive && !event.isButtonEvent,
    canClaim: (event) => !event.isButtonEvent && isEnabled(),
    onStart: handleStartBackGesture,
    onUpdate: handleUpdateBackGestureProgress,
    onCancel: handleCancelBackGesture,
    onCommit: handleCommitBackGesture,
    onForceCancel: _forceCancel,
  );

  bool get isGestureActive => _gestureActive;

  void attach() {
    if (_attached || !PredictiveBackCoordinator.isSupportedPlatform) return;
    _attached = true;
    PredictiveBackCoordinator.instance.register(_participant);
  }

  void dispose() {
    if (_attached) {
      PredictiveBackCoordinator.instance.unregister(_participant);
      _attached = false;
    }
    if (_gestureActive) {
      _gestureActive = false;
      onCancel();
    }
  }

  /// 启动或延续一次预测式返回手势（保留公开签名便于单测直接驱动）。
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent) {
      _forceCancel();
      return false;
    }
    // 同一次按压重发 startBackGesture（未先 cancel/commit）：
    // 延续当前会话并按新进度同步，不重复触发 onStart 破坏起点基准。
    if (_gestureActive) {
      onUpdate(backEvent.progress.clamp(0.0, 1.0));
      return true;
    }
    if (!isEnabled()) return false;
    _gestureActive = true;
    onStart();
    if (backEvent.progress > 0) {
      onUpdate(backEvent.progress.clamp(0.0, 1.0));
    }
    return true;
  }

  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_gestureActive) return;
    onUpdate(backEvent.progress.clamp(0.0, 1.0));
  }

  void handleCancelBackGesture() {
    if (!_gestureActive) return;
    _gestureActive = false;
    onCancel();
  }

  void handleCommitBackGesture() {
    if (!_gestureActive) return;
    _gestureActive = false;
    onCommit();
  }

  /// 兼容直接调用生命周期回调的测试场景；实际运行时由仲裁器统一分发。
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused) {
      return;
    }
    _forceCancel();
  }

  void _forceCancel() {
    if (!_gestureActive) return;
    _gestureActive = false;
    onCancel();
  }
}
