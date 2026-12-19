import 'dart:ui' as ui show Image;

import 'package:flutter/widgets.dart';

import 'utils.dart';

/// 将图片当前绘制范围转换到指定覆盖层的局部坐标。
typedef ImageRectResolver = Rect? Function(RenderBox target);

/// 高清局部和它在原图中的相对矩形，各边取值在 0 到 1 之间。
typedef GestureImageDetail = ({ui.Image image, Rect fraction});

/// 双击缩放动画的驱动目标。
///
/// 动画本体由手势层持有并驱动(与其他动画同受指针打断管理,避免
/// mixin 侧 controller 在新手势开始后继续回灌、清掉拖拽会话锚点);
/// 主工程 mixin 只负责算目标倍率后调用 [animateDoubleTapZoom]。
abstract class DoubleTapTarget {
  Offset? get pointerDownPosition;
  GestureDetails? get gestureDetails;
  void handleDoubleTap({double? scale, Offset? doubleTapPosition});

  /// 弹簧动画缩放到 [targetScale](快起慢收,可被新手势无缝打断)
  void animateDoubleTapZoom({
    required double targetScale,
    Offset? doubleTapPosition,
  });
}

/// GesturePageView 的仲裁对象:翻页手势需要读取当前图片的手势状态
/// (能否让渡拖拽给翻页)并在滚动中广播 scale 事件。
abstract class GesturePageViewArbiter {
  GestureDetails? get gestureDetails;
  set gestureDetails(GestureDetails? value);
  bool get mounted;
  void handleScaleStart(ScaleStartDetails details);
  void handleScaleUpdate(ScaleUpdateDetails details);
  void handleScaleEnd(ScaleEndDetails details);
}

/// 图片手势状态控制器 —— 查看器会话级的单一真相。
///
/// 缩放/平移([details])与下滑关闭位移([slideOffset]/[slideScale])
/// 从 Widget State 外提到此对象,生命周期由页面持有:loading→completed
/// 等树切换只更换绘制载体,状态与进行中的交互不再随载体销毁。
///
/// 消费方:
/// - RenderRawGestureImage 监听并在每次通知时 markNeedsPaint(绘制);
/// - GestureSurface 写入手势结果、按 slide 状态构建位移变换(交互);
/// - ExtendedImageSlidePageState 在滑动/回弹每 tick 调 [updateSlide]。
class ImageGestureController extends ChangeNotifier {
  ImageGestureController({GestureConfig? config})
    : _config = config ?? GestureConfig() {
    _details = GestureDetails(
      totalScale: _config.initialScale,
      offset: Offset.zero,
      initialAlignment: _config.initialAlignment,
    );
  }

  GestureConfig _config;
  GestureConfig get config => _config;
  set config(GestureConfig value) {
    final bool needReset =
        _config.initialScale != value.initialScale ||
        _config.initialAlignment != value.initialAlignment;
    _config = value;
    if (needReset) {
      reset();
    }
  }

  GestureDetails? _details;
  GestureDetails? get details => _details;
  set details(GestureDetails? value) {
    _details = value;
    _config.gestureDetailsIsChanged?.call(value);
    notifyListeners();
  }

  final List<ImageRectResolver> _imageRectResolvers = [];

  /// 双击动画的落点。局部高清图可提前准备，绘制和命中测试仍使用实时手势。
  GestureDetails? _doubleTapTarget;
  GestureDetails? get doubleTapTarget => _doubleTapTarget;

  void beginDoubleTapZoom(double scale, Offset position) {
    final current = details;
    final layout = current?.layoutRect;
    final raw = current?.rawDestinationRect;
    if (current == null || layout == null || raw == null) return;

    // 与手势更新共用锚点和边界算法。在副本上计算，不能改动当前帧的 offset。
    final anchor = (position - current.offset!) / current.totalScale!;
    _doubleTapTarget = GestureDetails(
      gestureDetails: current,
      totalScale: scale,
      offset: position - anchor * scale,
      actionType: ActionType.zoom,
    )..calculateFinalDestinationRect(layout, raw);
    notifyListeners();
  }

  void endDoubleTapZoom() {
    if (_doubleTapTarget == null) return;
    _doubleTapTarget = null;
    notifyListeners();
  }

  GestureImageDetail? _detail;
  GestureImageDetail? get detail => _detail;

  /// 接管局部纹理的所有权，只触发重绘，不改变缩放、位移或图片边界。
  void replaceDetail(GestureImageDetail? value) {
    if (value == _detail) return;
    if (!identical(_detail?.image, value?.image)) _detail?.image.dispose();
    _detail = value;
    notifyListeners();
  }

  /// 图片绘制节点挂载时注册，支持缩略图与原图交接时同时存在多个节点。
  void attachImageRectResolver(ImageRectResolver resolver) {
    _imageRectResolvers.add(resolver);
  }

  /// 图片绘制节点卸载或更换控制器时解除注册。
  void detachImageRectResolver(ImageRectResolver resolver) {
    _imageRectResolvers.remove(resolver);
  }

  /// 优先使用最上层可见图片，包含画廊滚动和下滑关闭的祖先变换。
  Rect? imageRectIn(RenderBox target) {
    for (final resolver in _imageRectResolvers.reversed) {
      final rect = resolver(target);
      if (rect != null) return rect;
    }
    return null;
  }

  Offset _slideOffset = Offset.zero;

  /// 下滑关闭当前位移(SlidePageState 每 tick 同步)
  Offset get slideOffset => _slideOffset;

  double _slideScale = 1.0;

  /// 下滑关闭当前缩放
  double get slideScale => _slideScale;

  /// SlidePageState 滑动/回弹每 tick 同步位移与缩放
  /// (替代旧的「每 tick 通知载体 State setState」驱动回环)。
  void updateSlide(Offset offset, double scale) {
    _slideOffset = offset;
    _slideScale = scale;
    // 与旧载体 slide() 行为一致:slidePageOffset 参与 paint 时的
    // 反向平移,保证图片随 Transform 位移而 clip 区域钉在视口上
    _details?.slidePageOffset = offset;
    notifyListeners();
  }

  /// 缩放到指定倍率（桌面端快捷键、缩放按钮用），保持视口当前焦点位置不跳变。
  void zoomTo(double targetScale, {Offset? focalPoint}) {
    final current = _details;
    final clamped = targetScale.clamp(_config.minScale, _config.maxScale);
    if (clamped <= _config.initialScale + 0.01) {
      details = GestureDetails(
        offset: Offset.zero,
        totalScale: _config.initialScale,
        gestureDetails: current,
        actionType: ActionType.pan,
        userOffset: false,
      );
      return;
    }
    final rawCenter =
        current?.rawDestinationRect?.center ??
        current?.layoutRect?.center ??
        Offset.zero;
    final oldScale = current?.totalScale ?? _config.initialScale;
    final oldOffset = current?.offset ?? Offset.zero;
    final oldCenter = rawCenter * oldScale + oldOffset;
    final anchor = focalPoint ?? current?.layoutRect?.center ?? rawCenter;
    final ratio = oldScale > 0 ? clamped / oldScale : 1.0;
    final newCenter = anchor + (oldCenter - anchor) * ratio;
    final nextOffset = newCenter - rawCenter * clamped;
    details = GestureDetails(
      offset: nextOffset,
      totalScale: clamped,
      gestureDetails: current,
      actionType: ActionType.zoom,
      userOffset: false,
    );
  }

  /// 重置回初始状态(如画廊翻页离场时,与旧行为「离页即重置缩放」一致)
  void reset() {
    _doubleTapTarget = null;
    _detail?.image.dispose();
    _detail = null;
    _slideOffset = Offset.zero;
    _slideScale = 1.0;
    details = GestureDetails(
      totalScale: _config.initialScale,
      offset: Offset.zero,
      initialAlignment: _config.initialAlignment,
    );
  }

  @override
  void dispose() {
    _detail?.image.dispose();
    _detail = null;
    super.dispose();
  }
}
