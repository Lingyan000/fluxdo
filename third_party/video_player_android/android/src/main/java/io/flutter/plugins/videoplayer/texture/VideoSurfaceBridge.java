// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugins.videoplayer.texture;

import android.view.Surface;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.media3.common.ColorInfo;

/** 抽象解码器输入表面到 Flutter {@code SurfaceProducer} 输出表面的过桥契约，便于单测替换。 */
public interface VideoSurfaceBridge {
  /** 提供给 {@link androidx.media3.exoplayer.ExoPlayer#setVideoSurface(Surface)} 的输入表面。 */
  @NonNull
  Surface getInputSurface();

  /** 绑定或切换目标输出表面及其像素尺寸。 */
  void setOutputSurface(@Nullable Surface outputSurface, int width, int height);

  /** 更新视频色彩元数据，供纹理过桥按需启用 HDR → SDR 色调映射。 */
  default void setColorInfo(@Nullable ColorInfo colorInfo) {}

  /** 同步解绑目标输出表面，确保先于 {@code ImageReader} 关闭完成 {@code eglDestroySurface}。 */
  void detachOutputSurfaceBlocking();

  /** 释放桥资源并在输出表面彻底解绑后回调 {@code onOutputDetached}。 */
  void release(@NonNull Runnable onOutputDetached);

  /** 工厂接口。EGL 不可用时返回 {@code null}，由调用方回退到直连表面。 */
  interface Factory {
    @Nullable
    VideoSurfaceBridge create();
  }
}
