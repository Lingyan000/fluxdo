import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'paced_scroll_drag.dart';

/// 复用应用已有的手势和滚轮处理。业务列表保留自己的控制器与滚动物理。
/// 接入边界与升级验证见 docs/development.md「Flutter SDK、工具链与 UI 包」。
const appScrollBehavior = DesktopScrollInteractionBehavior(
  delegate: FluxScrollBehavior(),
  scrollViewDragFactory: _startListDrag,
);

// Android 慢拖平滑和中速衔接默认开启，快甩衔接不依赖此开关。
const _enableDragPacing = bool.fromEnvironment(
  'FLUXDO_ANDROID_DRAG_PACING',
  defaultValue: true,
);

Drag _startListDrag(
  ScrollPosition position,
  DragStartDetails details,
  VoidCallback onCanceled,
) {
  if (kIsWeb ||
      defaultTargetPlatform != TargetPlatform.android ||
      details.kind != PointerDeviceKind.touch ||
      position.axis != Axis.vertical ||
      timeDilation != 1 ||
      GestureBinding.instance.resamplingEnabled ||
      !position.hasPixels ||
      !position.hasContentDimensions ||
      !position.hasViewportDimension ||
      position.viewportDimension <= 0) {
    return position.drag(details, onCanceled);
  }

  // 可拖拽弹层、图片菜单等自定义位置会在列表和面板间分配同一次位移。
  // 标准控制器（含索引、分页加载等扩展）仍创建普通的单上下文位置。
  if (position is ScrollPositionWithSingleContext &&
      position.runtimeType != ScrollPositionWithSingleContext) {
    return position.drag(details, onCanceled);
  }

  return startVerticalListDrag(
    position,
    details,
    onCanceled,
    pace: _enableDragPacing,
    refreshRate: View.of(position.context.storageContext).display.refreshRate,
  );
}
