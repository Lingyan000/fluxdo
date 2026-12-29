import 'package:flutter/widgets.dart';

/// 呈现方式只看可用空间和输入方式，不识别业务页面或操作系统。
/// 设计依据见 docs/component-guidelines.md §桌面布局与输入。
@immutable
final class FluxPresentation {
  const FluxPresentation({required this.available, required this.preciseInput});

  final Size available;
  final bool preciseInput;

  static const wideWidth = 600.0;

  /// 浮层至少能容纳一个可读的短说明和退出操作。
  bool get useAnchoredPanel =>
      preciseInput && available.width >= 320 && available.height >= 240;

  /// 窄桌面也保留键盘和页面返回行为，由就近的导航器决定是单栏还是分栏。
  bool get useDetailPage => preciseInput || available.width >= wideWidth;
  bool get useDialog =>
      useDetailPage ||
      (available.width > available.height && available.height < 400);
}
