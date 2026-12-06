# Android 视频纹理裁切、旋转与 HDR 兼容

样本：原片 1200×2608、无旋转；Android 压缩输出 HEVC 720×330、90° 旋转，显示为 330×720。同机系统播放器正常，直接走上游 `video_player_android` 纹理路径时出现侧边填充异常。

## 源码依据

核查 Flutter 3.50 引擎与 `video_player_android` 2.12.4：

- `FlutterRenderer.createSurfaceProducer` 在 Android API 29+ Impeller Vulkan 下使用 `ImageReaderSurfaceProducer`，其 `handlesCropAndRotation()` 返回 `false`。
- 上游 `TextureVideoPlayer` 直接把 `surfaceProducer.getSurface()` 传给 `ExoPlayer`，Flutter `image_external_texture.cc` 按完整 `AHardwareBuffer` 尺寸创建 Vulkan 纹理且忽略 `Image.getCropRect()`，导致非宏块对齐视频露出解码器对齐填充。
- 若全局改用 `VideoViewType.platformView`（`SurfaceView`）绕开纹理路径，原生 `SurfaceView` 脱离 Flutter 画布合成，在叠加全屏 `BackdropFilter` 模糊弹框与 HCPP 合成时会穿透模糊层，并截断与平台视图相交的底部弹框内容。
- 在纹理路径上，Media3 默认不请求解码器硬件 SDR 色调映射，直接将 10-bit PQ/HLG 画面喂进 8-bit 纹理会导致部分机型画面发灰；同时 Flutter 8-bit 纹理画布本身无法像独立 `SurfaceView` 那样直通 SurfaceFlinger 触发硬件 HDR 峰值提亮。

## 处理

全平台默认使用 `VideoViewType.textureView`（Flutter `TextureLayer`），通过 `dependency_overrides` 指向本地补丁 `third_party/video_player_android`（基于 2.12.4，详见 `third_party/video_player_android/FLUXDO_PATCH.md`）：

- **帖内及常规纹理路径（`CroppedSurfaceBridge`）**：
  - 当 `!surfaceProducer.handlesCropAndRotation()` 时，`TextureVideoPlayer` 在 `ExoPlayer` 与 `SurfaceProducer` 之间接入专用 GLES 线程（优先 GLES 3.0，回退 GLES 2.0）；
  - `ExoPlayer` 解码输出到内部 `SurfaceTexture`，帧到达时经 `SurfaceTexture.getTransformMatrix()` 自动消费解码器 `cropRect` 与旋转，按显示逻辑尺寸渲染至 `EGLWindowSurface(surfaceProducer.getSurface())`，并上报 `rotationCorrection = 0`；
  - 普通 SDR 视频走 `GL_OES_EGL_image_external` 零开销直采；检测到 HDR10 (PQ) / HLG 视频时，优先通过 GLES 3.0 `GL_EXT_YUV_target`（`__samplerExternal2DY2YEXT`）按标准 BT.2020 Full/Limited 矩阵解码 YUV 并执行 PQ/HLG EOTF → max-RGB Tone Mapping → BT.2020→BT.709 → sRGB 输出（不支持 `GL_EXT_YUV_target` 时降级 `samplerExternalOES` 色调映射）；
  - `onSurfaceCleanup` / `onSurfaceAvailable` 仅解绑和重建输出 `EGLWindowSurface`，`dispose` 按 `exoPlayer.release() → 释放 EGL 表面 → surfaceProducer.release()` 严格保序；`handlesCropAndRotation() == true` 或不支持 EGL 时自动回退直连路径。
- **全屏 HDR 自动升级（`AndroidHdrSurfaceScope`）**：
  - `FullscreenVideoPage`（纯黑底路由，控制条与倍速菜单均不使用 `BackdropFilter`）用 `AndroidHdrSurfaceScope` 包裹播放表面；
  - 仅在 Android 且视频为 HDR（且 `rotationCorrection == 0`）时，全屏页渲染绑定同一 `playerId` 的 `PlatformViewPlayer`（`SurfaceView`），原生通过 `attachPlatformSurface` / `detachPlatformSurface` 将同一 `ExoPlayer` 无缝切换至 `SurfaceView`（零重新缓冲，直连 SurfaceFlinger 触发真 HDR 屏幕提亮），退出全屏后无缝切回纹理桥并在暂停态原位刷新当前帧；
  - 帖内流、LivePhoto 以及全屏下的普通 SDR 视频始终保持 `Texture` 渲染。

边界：不启用 Vulkan 下行为未定义的 `debugForceSurfaceProducerGlTextures`；不引入 `media_kit` Android 原生库增量。HDR 纹理色调映射覆盖标准 HDR10 / HDR10+ (PQ)、HLG 与兼容层 Dolby Vision Profile 8.1/8.4；私有色彩空间的 Dolby Vision Profile 5 仅依赖全屏设备原生硬解支持。

## 验证

- Android 单元测试：`third_party/video_player_android` 的 `TextureVideoPlayerTest` 与 `PlatformVideoViewTest` 覆盖上游直连行为、`ImageReader` 桥接下的尺寸/旋转/生命周期、HDR `ColorInfo` 同步、全屏同实例表面无缝交接与暂停态刷新帧、以及旋转回退防双转。
- 插件与主工程 Flutter 测试：`third_party/video_player_android/test/android_video_player_test.dart` 覆盖 `AndroidHdrSurfaceScope` 作用域内外的 SDR/HDR 视图切换；`test/widgets/media_player/` 覆盖全平台纹理选择与 `VideoPlaybackSurface` 行为；`test/services/media_compressor_test.dart` 覆盖站点附件上限预算。
- 真机验收：需在 Android 真机检查旋转压缩样本（边缘/方向/比例）、有视频时点击外链弹框的毛玻璃模糊与弹框内容完整性、HDR10/HLG 视频帖内色彩是否自然不发灰、进全屏是否触发屏幕 HDR 提亮及退回帖内（播放态与暂停态）是否无缝同步。
