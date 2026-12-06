// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugins.videoplayer.platformview;

import android.content.Context;
import android.os.Build;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.OptIn;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.ExoPlayer;
import io.flutter.plugin.platform.PlatformView;
import io.flutter.plugins.videoplayer.VideoPlayer;

/**
 * A class used to create a native video view that can be embedded in a Flutter app. It wraps an
 * {@link ExoPlayer} instance and displays its video content.
 */
public final class PlatformVideoView implements PlatformView {
  @NonNull private final SurfaceView surfaceView;
  @NonNull private final ExoPlayer exoPlayer;
  @Nullable private final VideoPlayer videoPlayer;
  private boolean disposed = false;

  /**
   * Constructs a new PlatformVideoView.
   *
   * @param context The context in which the view is running.
   * @param exoPlayer The ExoPlayer instance used to play the video.
   */
  @OptIn(markerClass = UnstableApi.class)
  public PlatformVideoView(@NonNull Context context, @NonNull ExoPlayer exoPlayer) {
    this(context, exoPlayer, null);
  }

  /**
   * Constructs a new PlatformVideoView coordinated with its owning {@link VideoPlayer}.
   *
   * <p>When attached to a {@code TextureVideoPlayer} (e.g. fullscreen HDR playback), surface
   * attachment and detachment are routed through {@link VideoPlayer#attachPlatformSurface(Surface)}
   * and {@link VideoPlayer#detachPlatformSurface(Surface)} so the player seamlessly hands off and
   * restores its texture surface without rebuffering.
   */
  @OptIn(markerClass = UnstableApi.class)
  public PlatformVideoView(
      @NonNull Context context,
      @NonNull ExoPlayer exoPlayer,
      @Nullable VideoPlayer videoPlayer) {
    this.exoPlayer = exoPlayer;
    this.videoPlayer = videoPlayer;
    this.surfaceView = new VideoSurfaceView(context, this);

    setupSurfaceWithCallback();

    if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.N_MR1) {
      // Avoid blank space instead of a video on Android versions below 8 by adjusting video's
      // z-layer within the Android view hierarchy:
      surfaceView.setZOrderMediaOverlay(true);
    }
  }

  private void setupSurfaceWithCallback() {
    surfaceView
        .getHolder()
        .addCallback(
            new SurfaceHolder.Callback() {
              @Override
              public void surfaceCreated(@NonNull SurfaceHolder holder) {
                if (disposed) {
                  return;
                }
                attachSurface(holder.getSurface());
                forceFirstFrameForAndroid9(exoPlayer);
              }

              @Override
              public void surfaceChanged(
                  @NonNull SurfaceHolder holder, int format, int width, int height) {}

              @Override
              public void surfaceDestroyed(@NonNull SurfaceHolder holder) {
                detachSurface(holder.getSurface());
              }
            });
  }

  private void attachSurface(@Nullable Surface surface) {
    if (disposed || surface == null || !surface.isValid()) {
      return;
    }
    if (videoPlayer != null) {
      videoPlayer.attachPlatformSurface(surface);
    } else {
      bindPlayerToSurface(exoPlayer, surface);
    }
  }

  private void detachSurface(@Nullable Surface surface) {
    if (surface == null) {
      return;
    }
    if (videoPlayer != null) {
      videoPlayer.detachPlatformSurface(surface);
    } else {
      // Use clearVideoSurface to ensure we only unbind if this surface is currently active.
      exoPlayer.clearVideoSurface(surface);
    }
  }

  /** Binds the ExoPlayer to the provided surface. */
  static void bindPlayerToSurface(@NonNull ExoPlayer exoPlayer, @NonNull Surface surface) {
    if (surface.isValid()) {
      exoPlayer.setVideoSurface(surface);
    }
  }

  /**
   * Workaround for a rendering bug on Android 9 (API 28) where the decoder does not flush its
   * output buffer when a new surface is attached while the player is paused.
   */
  static void forceFirstFrameForAndroid9(@NonNull ExoPlayer exoPlayer) {
    if (Build.VERSION.SDK_INT == Build.VERSION_CODES.P && !exoPlayer.getPlayWhenReady()) {
      long position = exoPlayer.getCurrentPosition();
      exoPlayer.seekTo(position == 0 ? 1 : position);
    }
  }

  /**
   * A custom SurfaceView that re-attaches the player surface when the view becomes visible again,
   * such as after returning from a full-screen route transition.
   */
  private static class VideoSurfaceView extends SurfaceView {
    private final PlatformVideoView owner;

    public VideoSurfaceView(Context context, PlatformVideoView owner) {
      super(context);
      this.owner = owner;
    }

    @Override
    protected void onVisibilityChanged(@NonNull View changedView, int visibility) {
      super.onVisibilityChanged(changedView, visibility);
      // When the view becomes visible again, re-attach the current surface.
      if (!owner.disposed && visibility == View.VISIBLE && isShown()) {
        owner.attachSurface(getHolder().getSurface());
      }
    }
  }

  /**
   * Returns the view associated with this PlatformView.
   *
   * @return The SurfaceView used to display the video.
   */
  @NonNull
  @Override
  public View getView() {
    return surfaceView;
  }

  /** Disposes of the resources used by this PlatformView. */
  @Override
  public void dispose() {
    if (disposed) {
      return;
    }
    disposed = true;
    Surface surface = surfaceView.getHolder().getSurface();
    // 先于 Surface.release() 幂等解绑，避免 dispose 早于 surfaceDestroyed 时解码器继续写入已释放表面。
    detachSurface(surface);
    if (surface != null) {
      surface.release();
    }
  }
}
