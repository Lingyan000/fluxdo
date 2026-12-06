# Android ImageReader 纹理 GLES 裁切/旋转过桥与 HDR 兼容补丁

基线为 pub.dev 官方 `video_player_android` 2.12.4。保留上游 `LICENSE`、`pubspec.yaml`、`lib/`、`android/`、`pigeons/`、`test/`、`README.md`、`CHANGELOG.md`；`UPSTREAM_SHA256.json` 记录复制前的上游文件摘要。

- 来源：https://pub.dev/packages/video_player_android/versions/2.12.4
- 问题：
  - Android API 29+ Impeller Vulkan 路径下，Flutter `ImageReaderSurfaceProducer.handlesCropAndRotation()` 返回 `false`，引擎直接按 `AHardwareBuffer` 整缓冲采样并忽略 `Image.getCropRect()`，导致非宏块对齐的压缩/旋转视频边缘出现填充异常；
  - 若绕道全局 `VideoViewType.platformView`（`SurfaceView`），又会在叠加全屏 `BackdropFilter` 模糊弹框与 HCPP 合成时穿透模糊并截断相交弹框内容；
  - 而在纹理路径上直接采样 10-bit HDR10 (PQ) / HLG 视频时，缺少色调映射容易发灰，且 Flutter 8-bit 纹理画布无法像独立 `SurfaceView` 那样触发系统真 HDR 屏幕提亮。
- 补丁：
  - **纹理裁切/旋转与 HDR → SDR 色调映射**（`VideoSurfaceBridge` / `CroppedSurfaceBridge`）：
    - 当 `!surfaceProducer.handlesCropAndRotation()` 时，在专用 GLES 线程（优先 GLES 3.0，回退 GLES 2.0）创建内部 `SurfaceTexture` 作为 `ExoPlayer` 输入表面，经 `SurfaceTexture.getTransformMatrix()` 自动应用解码器 `cropRect` 与旋转，输出精确逻辑尺寸至 `EGLWindowSurface(surfaceProducer.getSurface())`；
    - 普通 SDR 视频走零开销 `GL_OES_EGL_image_external` 直采；遇到 HDR10 (PQ) / HLG 视频时，优先通过 GLES 3.0 `GL_EXT_YUV_target`（`__samplerExternal2DY2YEXT`）按标准 BT.2020 Full/Limited 矩阵解码 YUV，并执行 PQ/HLG EOTF → max-RGB 亮度保持型 Tone Mapping → BT.2020→BT.709 → sRGB OETF（无 `GL_EXT_YUV_target` 时降级 `samplerExternalOES` 色调映射）；
    - 当设备已走 `SurfaceTextureSurfaceProducer`（`handlesCropAndRotation() == true`）或运行环境不支持 EGL 时，透明回退上游直连路径。
  - **全屏 HDR 同实例无缝升级 `SurfaceView`**（`VideoPlayer` / `TextureVideoPlayer` / `PlatformVideoView` / `VideoPlayerPlugin` / `AndroidHdrSurfaceScope`）：
    - `TextureVideoPlayer` 监听视频轨道与格式变化同步 `ColorInfo`，并在无二次旋转风险（`rotationCorrection == 0`）时经 `plugins.flutter.dev/video_player_android/hdr` 通道推送各 `playerId` 的 HDR 升级资格；
    - Dart 侧导出 `AndroidHdrSurfaceScope`；仅当播放器位于启用该作用域的子树（如独立全屏播放页）且当前为 HDR 视频时，渲染绑定同一 `playerId` 的 `PlatformViewPlayer`（`SurfaceView`），原生通过 `attachPlatformSurface` / `detachPlatformSurface` 将同一 `ExoPlayer` 无缝切到 `SurfaceView`（直连 SurfaceFlinger 触发硬件真 HDR 峰值提亮）并在退出时切回纹理桥（暂停态自动原位刷新帧），零重新缓冲；
    - 帖内流、LivePhoto 及全屏 SDR 视频全部保持 `Texture` 渲染。
- 升级上游时先移除 `pubspec.yaml` 中的 `video_player_android` 覆盖，核对 Flutter 引擎 `ImageReaderSurfaceProducer` 是否已消费 `cropRect` 与旋转以及是否原生支持 HDR 纹理/色调映射，再决定是否保留本补丁。
