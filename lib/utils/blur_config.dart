import 'dart:ui';

/// 登录面板的局部背景模糊半径。
const blurSigma = 25.0;

/// 创建模糊滤镜
///
/// 不叠加饱和度增强 —— `ColorFilter.matrix` 在低精度像素上运算
/// 会放大量化噪声，导致模糊画面出现可见噪点。
ImageFilter createBlurFilter(double sigma) {
  return ImageFilter.blur(
    sigmaX: sigma,
    sigmaY: sigma,
    tileMode: TileMode.mirror,
  );
}
