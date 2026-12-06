/// 全局页面转场动画风格。
///
/// 每种风格均内置手势跟手支持（`linearTransition`）与配套下层联动，确保全屏侧滑与
/// 预测式返回跟随模式下 1:1 线性跟手、无跳帧与无黑边。
enum PageTransitionStyle {
  /// 横向视差（默认）：新页右侧滑入 + 左侧柔影，下层线性 `-1/3` 视差左移（零 saveLayer）。
  slideParallax,

  /// 景深卡片：新页右侧滑入覆盖，下层原地微缩（`1.0 → 0.94`）+ 独立暗幕（零 saveLayer）。
  depthCard,

  /// 静止覆盖：新页右侧滑入 + 柔影，下层完全静止 + 轻暗幕（零 saveLayer）。
  coverSlide,

  /// 缩放淡入：新页轻缩放淡入，下层轻微放大 + 独立暗幕，拖动期线性缩放淡出。
  zoomFade,

  /// 无动画：常规导航瞬间直切；全屏侧滑/预测返回拖动期仍保留线性平移跟手反馈。
  none;

  static PageTransitionStyle fromStorage(String? value) {
    return PageTransitionStyle.values.firstWhere(
      (e) => e.name == value,
      orElse: () => PageTransitionStyle.slideParallax,
    );
  }
}

/// Android 预测式返回工作模式。
enum PredictiveBackMode {
  /// 原生微缩圆角卡片预演 + 暗幕 + 弹框 M3 原生微缩（默认）。
  nativeCard,

  /// 直接 1:1 线性跟手驱动当前所选的页面转场动画（松手无缝滑出、零重播）。
  followTransition,

  /// 关闭预测式返回（含应用内页面/弹框/浮层及首页退回桌面的系统缩放预演）。
  off;

  bool get isEnabled => this != PredictiveBackMode.off;

  static PredictiveBackMode fromStorage(String? value) {
    return PredictiveBackMode.values.firstWhere(
      (e) => e.name == value,
      orElse: () => PredictiveBackMode.nativeCard,
    );
  }
}
