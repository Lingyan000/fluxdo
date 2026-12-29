import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'paced_scroll_drag.dart';

/// 复用应用已有的手势和滚轮处理。业务列表保留自己的控制器与滚动物理。
/// 接入边界与升级验证见 docs/development.md「Flutter SDK、工具链与 UI 包」。
const appScrollBehavior = DesktopScrollInteractionBehavior(
  delegate: _AppScrollBehavior(),
  scrollViewDragFactory: _startListDrag,
);

class _AppScrollBehavior extends FluxScrollBehavior {
  const _AppScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final indicator = super.buildOverscrollIndicator(context, child, details);
    final owner = context is StatefulElement ? context.state : null;
    if (indicator is! StretchingOverscrollIndicator ||
        owner is! ScrollableState) {
      return indicator;
    }

    // 收缩视口可能让内层通知以 depth == 0 冒泡。只让发出通知的列表
    // 播放拉伸，通知仍可交给刷新、滚动监测等上层监听器。
    return StretchingOverscrollIndicator(
      axisDirection: indicator.axisDirection,
      clipBehavior: indicator.clipBehavior,
      notificationPredicate: (event) =>
          indicator.notificationPredicate(event) &&
          identical(event.context, owner.notificationContext),
      child: indicator.child,
    );
  }
}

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
