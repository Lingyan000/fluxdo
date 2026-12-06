// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugins.videoplayer.texture;

import android.content.Context;
import android.view.Surface;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.RestrictTo;
import androidx.annotation.VisibleForTesting;
import androidx.media3.common.MediaItem;
import androidx.media3.common.Player;
import androidx.media3.common.VideoSize;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.DefaultLoadControl;
import androidx.media3.exoplayer.ExoPlayer;
import io.flutter.plugins.videoplayer.ExoPlayerEventListener;
import io.flutter.plugins.videoplayer.VideoAsset;
import io.flutter.plugins.videoplayer.VideoPlayer;
import io.flutter.plugins.videoplayer.VideoPlayerCallbacks;
import io.flutter.plugins.videoplayer.VideoPlayerOptions;
import io.flutter.view.TextureRegistry.SurfaceProducer;

/**
 * A subclass of {@link VideoPlayer} that adds functionality related to texture view as a way of
 * displaying the video in the app.
 *
 * <p>It manages the lifecycle of the texture and ensures that the video is properly displayed on
 * the texture.
 */
public final class TextureVideoPlayer extends VideoPlayer implements SurfaceProducer.Callback {
  // True when the ExoPlayer instance has a null surface (direct mode) or the bridge output surface
  // needs to be (re-)attached to the SurfaceProducer.
  private boolean needsSurface = true;
  private boolean surfaceCleanedUp = false;
  private int bridgeOutputWidth = 0;
  private int bridgeOutputHeight = 0;
  @Nullable private TextureExoPlayerEventListener textureEventListener;
  @Nullable private final VideoSurfaceBridge surfaceBridge;
  @Nullable private final Player.Listener bridgeVideoSizeListener;

  /**
   * Creates a texture video player.
   *
   * @param context application context.
   * @param events event callbacks.
   * @param surfaceProducer produces a texture to render to.
   * @param asset asset to play.
   * @param options options for playback.
   * @return a video player instance.
   */
  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @NonNull
  public static TextureVideoPlayer create(
      @NonNull Context context,
      @NonNull VideoPlayerCallbacks events,
      @NonNull SurfaceProducer surfaceProducer,
      @NonNull VideoAsset asset,
      @NonNull VideoPlayerOptions options) {
    return new TextureVideoPlayer(
        events,
        surfaceProducer,
        asset.getMediaItem(),
        options,
        () -> {
          ExoPlayer.Builder builder = new ExoPlayer.Builder(context);
          if (options.backBufferDurationMs != null) {
            if (options.backBufferDurationMs < 0) {
              throw new IllegalArgumentException("backBufferDurationMs must be at least 0");
            }
            if (options.backBufferDurationMs > 0) {
              // Clamp the value to ensure it fits within the int range expected by
              // DefaultLoadControl.
              int backBufferInt =
                  (int) Math.min(options.backBufferDurationMs.longValue(), Integer.MAX_VALUE);
              DefaultLoadControl loadControl =
                  new DefaultLoadControl.Builder()
                      .setBackBuffer(backBufferInt, /* retainBackBufferFromKeyframe= */ true)
                      .build();
              builder.setLoadControl(loadControl);
            }
          }
          androidx.media3.exoplayer.trackselection.DefaultTrackSelector trackSelector =
              new androidx.media3.exoplayer.trackselection.DefaultTrackSelector(context);
          builder
              .setTrackSelector(trackSelector)
              .setMediaSourceFactory(asset.getMediaSourceFactory(context));
          return builder.build();
        });
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @UnstableApi
  @VisibleForTesting
  public TextureVideoPlayer(
      @NonNull VideoPlayerCallbacks events,
      @NonNull SurfaceProducer surfaceProducer,
      @NonNull MediaItem mediaItem,
      @NonNull VideoPlayerOptions options,
      @NonNull ExoPlayerProvider exoPlayerProvider) {
    this(
        events,
        surfaceProducer,
        mediaItem,
        options,
        exoPlayerProvider,
        CroppedSurfaceBridge::create);
  }

  @UnstableApi
  @VisibleForTesting
  public TextureVideoPlayer(
      @NonNull VideoPlayerCallbacks events,
      @NonNull SurfaceProducer surfaceProducer,
      @NonNull MediaItem mediaItem,
      @NonNull VideoPlayerOptions options,
      @NonNull ExoPlayerProvider exoPlayerProvider,
      @NonNull VideoSurfaceBridge.Factory surfaceBridgeFactory) {
    super(events, mediaItem, options, surfaceProducer, exoPlayerProvider);

    surfaceProducer.setCallback(this);

    boolean producerHandlesCropAndRotation =
        textureEventListener != null && textureEventListener.handlesCropAndRotation();
    VideoSurfaceBridge bridge =
        producerHandlesCropAndRotation ? null : surfaceBridgeFactory.create();
    this.surfaceBridge = bridge;

    if (bridge != null) {
      if (textureEventListener != null) {
        textureEventListener.setSurfaceProducerHandlesCropAndRotation(true);
      }
      this.bridgeVideoSizeListener =
          new Player.Listener() {
            @Override
            public void onVideoSizeChanged(@NonNull VideoSize videoSize) {
              syncBridgeOutputSize(videoSize);
            }

            @Override
            public void onPlaybackStateChanged(int playbackState) {
              if (playbackState == Player.STATE_READY) {
                syncBridgeOutputSize(exoPlayer.getVideoSize());
              }
            }
          };
      this.exoPlayer.addListener(this.bridgeVideoSizeListener);
      this.exoPlayer.setVideoSurface(bridge.getInputSurface());
      syncBridgeOutputSize(this.exoPlayer.getVideoSize());
    } else {
      this.bridgeVideoSizeListener = null;
      Surface surface = surfaceProducer.getSurface();
      this.exoPlayer.setVideoSurface(surface);
      needsSurface = surface == null;
    }
  }

  private void syncBridgeOutputSize(@Nullable VideoSize videoSize) {
    if (surfaceBridge == null || surfaceProducer == null || videoSize == null) {
      return;
    }
    int width = videoSize.width;
    int height = videoSize.height;
    if (width <= 0 || height <= 0) {
      return;
    }
    boolean sizeChanged = width != bridgeOutputWidth || height != bridgeOutputHeight;
    if (!sizeChanged && !needsSurface) {
      return;
    }
    bridgeOutputWidth = width;
    bridgeOutputHeight = height;
    if (surfaceCleanedUp) {
      needsSurface = true;
      return;
    }
    surfaceProducer.setSize(width, height);
    Surface outputSurface = surfaceProducer.getSurface();
    if (outputSurface != null) {
      surfaceBridge.setOutputSurface(outputSurface, width, height);
      needsSurface = false;
    } else {
      needsSurface = true;
    }
  }

  @NonNull
  @Override
  protected ExoPlayerEventListener createExoPlayerEventListener(
      @NonNull ExoPlayer exoPlayer, @Nullable SurfaceProducer surfaceProducer) {
    if (surfaceProducer == null) {
      throw new IllegalArgumentException(
          "surfaceProducer cannot be null to create an ExoPlayerEventListener for"
              + " TextureVideoPlayer.");
    }
    boolean surfaceProducerHandlesCropAndRotation = surfaceProducer.handlesCropAndRotation();
    TextureExoPlayerEventListener listener =
        new TextureExoPlayerEventListener(
            exoPlayer, videoPlayerEvents, surfaceProducerHandlesCropAndRotation);
    this.textureEventListener = listener;
    return listener;
  }

  @RestrictTo(RestrictTo.Scope.LIBRARY)
  public void onSurfaceAvailable() {
    surfaceCleanedUp = false;
    if (surfaceBridge != null) {
      if (needsSurface && bridgeOutputWidth > 0 && bridgeOutputHeight > 0) {
        assert surfaceProducer != null;
        surfaceProducer.setSize(bridgeOutputWidth, bridgeOutputHeight);
        Surface outputSurface = surfaceProducer.getSurface();
        if (outputSurface != null) {
          surfaceBridge.setOutputSurface(outputSurface, bridgeOutputWidth, bridgeOutputHeight);
          needsSurface = false;
        }
      }
      return;
    }
    if (needsSurface) {
      // TextureVideoPlayer must always set a surfaceProducer.
      assert surfaceProducer != null;
      exoPlayer.setVideoSurface(surfaceProducer.getSurface());
      needsSurface = false;
    }
  }

  @RestrictTo(RestrictTo.Scope.LIBRARY)
  public void onSurfaceCleanup() {
    surfaceCleanedUp = true;
    needsSurface = true;
    if (surfaceBridge != null) {
      surfaceBridge.detachOutputSurfaceBlocking();
      return;
    }
    exoPlayer.setVideoSurface(null);
  }

  public void dispose() {
    if (bridgeVideoSizeListener != null) {
      exoPlayer.removeListener(bridgeVideoSizeListener);
    }
    if (surfaceBridge != null) {
      exoPlayer.setVideoSurface(null);
    }
    // Super must be called first to ensure the player is released before the surface.
    super.dispose();

    // TextureVideoPlayer must always set a surfaceProducer.
    assert surfaceProducer != null;
    if (surfaceBridge != null) {
      surfaceBridge.release(surfaceProducer::release);
    } else {
      surfaceProducer.release();
    }
  }
}
