# Android 视频纹理裁切与旋转兼容

样本：原片 1200×2608、无旋转；Android 压缩输出 HEVC 720×330、90° 旋转，显示为 330×720。同机系统播放器正常，直接走上游 `video_player_android` 纹理路径时出现侧边填充异常。

## 源码依据

核查 Flutter 3.50.0 引擎与 `video_player_android` 2.12.4：

- `FlutterRenderer.createSurfaceProducer` 在 Android API 29+ Impeller Vulkan 下使用 `ImageReaderSurfaceProducer`，其 `handlesCropAndRotation()` 返回 `false`。
- 上游 `TextureVideoPlayer` 直接把 `surfaceProducer.getSurface()` 传给 `ExoPlayer`，Flutter `image_external_texture.cc` 按完整 `AHardwareBuffer` 尺寸创建 Vulkan 纹理且忽略 `Image.getCropRect()`，导致非宏块对齐视频露出解码器对齐填充。
- 若改用 `VideoViewType.platformView`（`SurfaceView`）绕开纹理路径，原生 `SurfaceView` 脱离 Flutter 画布合成，在叠加全屏 `BackdropFilter` 模糊弹框与 HCPP 合成时会穿透模糊层，并截断与平台视图相交的底部弹框内容。

## 处理

全平台统一使用 `VideoViewType.textureView`（Flutter `TextureLayer`），通过 `dependency_overrides` 指向本地补丁 `third_party/video_player_android`（基于 2.12.4，详见 `third_party/video_player_android/FLUXDO_PATCH.md`）：

- 当 `!surfaceProducer.handlesCropAndRotation()` 时，`TextureVideoPlayer` 在 `ExoPlayer` 与 `SurfaceProducer` 之间接入 `CroppedSurfaceBridge`（专用 GLES 2.0 线程）：
  - `ExoPlayer` 解码输出到内部 `SurfaceTexture`；
  - 帧到达时经 `SurfaceTexture.getTransformMatrix()`（由 Android 驱动自动应用解码器 `cropRect` 与旋转变换）绘制全屏四边形到按显示逻辑尺寸配置的 `EGLWindowSurface(surfaceProducer.getSurface())`；
  - 主线程在 `onVideoSizeChanged` 时调用 `surfaceProducer.setSize(width, height)` 并切换输出表面，同时通知 `TextureExoPlayerEventListener` 已处理旋转（`rotationCorrection = 0`）；
  - `onSurfaceCleanup` / `onSurfaceAvailable` 仅解绑和重建输出 `EGLWindowSurface`，保留解码器输入表面并在重绑时重绘最近一帧；`dispose` 按 `exoPlayer.release() → 释放 EGL 表面 → surfaceProducer.release()` 严格保序。
- 当 `surfaceProducer.handlesCropAndRotation()` 为 `true`（如 GLES 后端）或运行环境不支持 EGL 时，自动回退上游直连路径。

边界：不启用 Vulkan 下行为未定义的 `debugForceSurfaceProducerGlTextures`；不引入 `media_kit` Android 原生库增量。GLES 2.0 过桥当前走标准 RGBA8888 纹理路径，HDR/宽色域视频色彩表现需在真机关注。

## 验证

- Android 单元测试：`third_party/video_player_android` 的 `TextureVideoPlayerTest` 覆盖上游直连行为、`ImageReader` 桥接下的尺寸同步/零重复旋转/后台清理重绑/释放顺序以及 EGL 不可用回退。
- Flutter 测试：`test/widgets/media_player/` 覆盖全平台纹理选择与 `VideoPlaybackSurface` 行为；`test/services/media_compressor_test.dart` 覆盖站点附件上限预算。
- 真机验收：需在 Android 真机检查旋转压缩样本（边缘/方向/比例）、有视频时点击外链弹框的毛玻璃模糊与弹框内容完整性、滚出滚回、切后台恢复及全屏切换。
