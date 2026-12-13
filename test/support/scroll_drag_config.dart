// 独立于应用实现，确保无编译参数时的测试能发现默认值回退。
const expectAndroidDragPacing = bool.fromEnvironment(
  'FLUXDO_ANDROID_DRAG_PACING',
  defaultValue: true,
);
