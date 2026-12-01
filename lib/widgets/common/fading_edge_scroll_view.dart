import 'package:material_ui/material_ui.dart';

/// 为可滚动子组件添加边缘渐变遮罩
///
/// 自动监听子组件的滚动位置，在未到达边缘的方向显示渐隐效果。
/// 水平方向使用 [fadeLeft]/[fadeRight]；垂直方向使用 [scrollDirection]: [Axis.vertical]
/// 时，[fadeLeft] 对应顶部渐隐，[fadeRight] 对应底部渐隐。
class FadingEdgeScrollView extends StatefulWidget {
  final Widget child;

  /// 是否启用起始边渐变（水平=左，垂直=上，默认关闭）
  final bool fadeLeft;

  /// 是否启用结束边渐变（水平=右，垂直=下，默认开启）
  final bool fadeRight;

  /// 渐变区域占比（0.0 ~ 1.0），默认 0.15；设置 [fadePixels] 时优先按像素计算
  final double fadeExtent;

  /// 固定像素渐隐宽度（非 null 时优先于 [fadeExtent]，避免宽区或窄区吃掉完整按钮）
  final double? fadePixels;

  /// 滚动方向（默认水平）
  final Axis scrollDirection;

  const FadingEdgeScrollView({
    super.key,
    required this.child,
    this.fadeLeft = false,
    this.fadeRight = true,
    this.fadeExtent = 0.15,
    this.fadePixels,
    this.scrollDirection = Axis.horizontal,
  });

  @override
  State<FadingEdgeScrollView> createState() => _FadingEdgeScrollViewState();
}

class _FadingEdgeScrollViewState extends State<FadingEdgeScrollView> {
  bool _showLeftFade = false;
  bool _showRightFade = false;

  void _updateFadeState(ScrollMetrics metrics) {
    if (metrics.axis != widget.scrollDirection) return;
    final before = metrics.extentBefore > 1;
    final after = metrics.extentAfter > 1;
    final reversed =
        metrics.axisDirection == AxisDirection.left ||
        metrics.axisDirection == AxisDirection.up;
    final newShowLeft = reversed ? after : before;
    final newShowRight = reversed ? before : after;
    if (newShowLeft != _showLeftFade || newShowRight != _showRightFade) {
      setState(() {
        _showLeftFade = newShowLeft;
        _showRightFade = newShowRight;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final showStart = widget.fadeLeft && _showLeftFade;
    final showEnd = widget.fadeRight && _showRightFade;
    final vertical = widget.scrollDirection == Axis.vertical;

    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 &&
            notification.metrics.axis == widget.scrollDirection) {
          _updateFadeState(notification.metrics);
        }
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 &&
              notification.metrics.axis == widget.scrollDirection) {
            _updateFadeState(notification.metrics);
          }
          return false;
        },
        child: ShaderMask(
          shaderCallback: (Rect bounds) {
            if (!showStart && !showEnd) {
              return const LinearGradient(
                colors: [Colors.white, Colors.white],
              ).createShader(bounds);
            }
            final span = vertical ? bounds.height : bounds.width;
            final extent = widget.fadePixels != null && span > 0
                ? (widget.fadePixels! / span).clamp(0.0, 0.35)
                : widget.fadeExtent.clamp(0.0, 0.5);
            return LinearGradient(
              begin: vertical ? Alignment.topCenter : Alignment.centerLeft,
              end: vertical ? Alignment.bottomCenter : Alignment.centerRight,
              colors: [
                if (showStart) Colors.white.withValues(alpha: 0),
                Colors.white,
                Colors.white,
                if (showEnd) Colors.white.withValues(alpha: 0),
              ],
              stops: [
                if (showStart) 0.0,
                showStart ? extent : 0.0,
                showEnd ? 1.0 - extent : 1.0,
                if (showEnd) 1.0,
              ],
            ).createShader(bounds);
          },
          blendMode: BlendMode.dstIn,
          child: widget.child,
        ),
      ),
    );
  }
}
