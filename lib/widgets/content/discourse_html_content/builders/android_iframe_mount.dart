import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Android 的原生 WebView 在创建时就会开始导航，页面还可能启动视频解码。
/// 只调度首次挂载，已加载的页面在拖动、惯性滚动时始终保留原来的平台视图。
class AndroidIframeMount extends StatefulWidget {
  const AndroidIframeMount({super.key, required this.builder});

  final WidgetBuilder builder;

  @override
  State<AndroidIframeMount> createState() => _AndroidIframeMountState();
}

class _AndroidIframeMountState extends State<AndroidIframeMount> {
  static bool _createdThisFrame = false;
  bool _admitted = false;
  int? _retry;
  Duration? _sampleTime;
  double _pixels = 0;

  bool _deferForScroll() {
    final position = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (position == null) return false;
    if (position.recommendDeferredLoading(context)) return true;
    if (!position.isScrollingNotifier.value) return false;

    // 手指拖动期间 DragScrollActivity.velocity 为零。新进入缓存区的卡片
    // 采样一帧位移，沿用当前列表的速度阈值。已挂载的卡片不再采样。
    final now = SchedulerBinding.instance.currentFrameTimeStamp;
    final previous = _sampleTime;
    final delta = position.pixels - _pixels;
    _sampleTime = now;
    _pixels = position.pixels;
    if (previous == null) return true;
    final elapsed = (now - previous).inMicroseconds;
    return elapsed > 0 &&
        position.physics.recommendDeferredLoading(
          delta * Duration.microsecondsPerSecond / elapsed,
          position,
          context,
        );
  }

  @override
  void dispose() {
    if (_retry != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_retry!);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_admitted) return widget.builder(context);
    // 与 Flutter 图片加载使用同一快滚判定。速度降下来即可预加载，
    // 不必等到滚动完全停止，也不会为已经划出缓存区的卡片创建实例。
    if (_createdThisFrame || _deferForScroll()) {
      _retry ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
        _retry = null;
        setState(() {});
      });
      return const SizedBox.expand();
    }
    _admitted = true;
    _createdThisFrame = true;
    SchedulerBinding.instance.addPostFrameCallback(
      (_) => _createdThisFrame = false,
    );
    return widget.builder(context);
  }
}
