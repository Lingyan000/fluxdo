import 'package:flutter/widgets.dart';

/// 是否处于系统减弱动态效果状态（同时检查 Android/桌面与 iOS/macOS 信号）。
bool isReducedMotionEnabled(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ||
    MediaQuery.reduceMotionOf(context);
