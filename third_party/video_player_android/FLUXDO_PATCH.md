# Android ImageReader 纹理 GLES 裁切/旋转过桥补丁

基线为 pub.dev 官方 `video_player_android` 2.12.4。保留上游 `LICENSE`、`pubspec.yaml`、`lib/`、`android/`、`pigeons/`、`test/`、`README.md`、`CHANGELOG.md`；`UPSTREAM_SHA256.json` 记录复制前的上游文件摘要。

- 来源：https://pub.dev/packages/video_player_android/versions/2.12.4
- 问题：Android API 29+ Impeller Vulkan 路径下，Flutter `ImageReaderSurfaceProducer.handlesCropAndRotation()` 返回 `false`，引擎直接按 `AHardwareBuffer` 整缓冲采样并忽略 `Image.getCropRect()`，导致非宏块对齐的压缩/旋转视频边缘出现填充异常；若绕道 `VideoViewType.platformView`（`SurfaceView`），又会在叠加全屏 `BackdropFilter` 模糊弹框与 HCPP 合成时穿透模糊并截断相交弹框内容。
- 补丁：
  - 新增 `VideoSurfaceBridge` 与 `CroppedSurfaceBridge`：当 `!surfaceProducer.handlesCropAndRotation()` 时，在专用 GLES 2.0 线程创建内部 `SurfaceTexture` 作为 `ExoPlayer` 输入表面，收到帧后经 `SurfaceTexture.getTransformMatrix()`（自动应用解码器 `cropRect` 与旋转）绘制全屏四边形至按显示逻辑尺寸配置的 `EGLWindowSurface(surfaceProducer.getSurface())`；
  - `TextureVideoPlayer` 监听 `onVideoSizeChanged` 在主线程同步 `surfaceProducer.setSize(width, height)` 与输出表面，告知 `TextureExoPlayerEventListener` 已处理旋转（`rotationCorrection = 0`），并在 `onSurfaceCleanup` / `onSurfaceAvailable` / `dispose` 严格保序解绑与重建 `EGLWindowSurface`（且保留最新帧重绘，避免切后台返回黑屏）；
  - 当设备已走 `SurfaceTextureSurfaceProducer`（`handlesCropAndRotation() == true`）或运行环境不支持 EGL 时，透明回退上游直连路径。
- 升级上游时先移除 `pubspec.yaml` 中的 `video_player_android` 覆盖，核对 Flutter 引擎 `ImageReaderSurfaceProducer` 是否已消费 `cropRect` 与旋转，再决定是否保留本补丁。
