// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugins.videoplayer;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.*;

import android.view.Surface;
import androidx.media3.common.AudioAttributes;
import androidx.media3.common.C;
import androidx.media3.common.ColorInfo;
import androidx.media3.common.Format;
import androidx.media3.common.PlaybackParameters;
import androidx.media3.common.Player;
import androidx.media3.common.Tracks;
import androidx.media3.common.VideoSize;
import androidx.media3.exoplayer.ExoPlayer;
import io.flutter.plugins.videoplayer.texture.TextureVideoPlayer;
import io.flutter.plugins.videoplayer.texture.VideoSurfaceBridge;
import io.flutter.view.TextureRegistry;
import java.util.ArrayList;
import java.util.List;
import org.junit.Before;
import org.junit.Rule;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.mockito.Captor;
import org.mockito.InOrder;
import org.mockito.Mock;
import org.mockito.MockedConstruction;
import org.mockito.junit.MockitoJUnit;
import org.mockito.junit.MockitoRule;
import org.robolectric.RobolectricTestRunner;

/**
 * Unit tests for {@link TextureVideoPlayer}.
 *
 * <p>This test suite <em>narrowly verifies</em> that {@link TextureVideoPlayer} interfaces with the
 * {@link ExoPlayer} interface <em>exactly</em> as it did when the test suite was created. That is,
 * if the behavior changes, this test will need to change. However, this suite should catch bugs
 * related to <em>"this is a safe refactor with no behavior changes"</em>.
 */
@RunWith(RobolectricTestRunner.class)
public final class TextureVideoPlayerTest {
  private static final String FAKE_ASSET_URL = "https://flutter.dev/movie.mp4";
  private FakeVideoAsset fakeVideoAsset;

  @Mock private VideoPlayerCallbacks mockEvents;
  @Mock private TextureRegistry.SurfaceProducer mockProducer;
  @Mock private ExoPlayer mockExoPlayer;
  @Captor private ArgumentCaptor<AudioAttributes> attributesCaptor;
  @Captor private ArgumentCaptor<TextureRegistry.SurfaceProducer.Callback> callbackCaptor;
  @Captor private ArgumentCaptor<Player.Listener> listenerCaptor;

  @Rule public MockitoRule initRule = MockitoJUnit.rule();

  @Before
  public void setUp() {
    fakeVideoAsset = new FakeVideoAsset(FAKE_ASSET_URL);
    when(mockProducer.getSurface()).thenReturn(mock(Surface.class));
    when(mockProducer.handlesCropAndRotation()).thenReturn(true);
  }

  private VideoPlayer createVideoPlayer() {
    return createVideoPlayer(new VideoPlayerOptions());
  }

  private TextureVideoPlayer createVideoPlayer(VideoPlayerOptions options) {
    return new TextureVideoPlayer(
        mockEvents, mockProducer, fakeVideoAsset.getMediaItem(), options, () -> mockExoPlayer);
  }

  @Test
  public void loadsAndPreparesProvidedMediaEnablesAudioFocusByDefault() {
    VideoPlayer videoPlayer = createVideoPlayer();

    verify(mockExoPlayer).setMediaItem(fakeVideoAsset.getMediaItem());
    verify(mockExoPlayer).prepare();
    verify(mockProducer).getSurface();
    verify(mockExoPlayer).setVideoSurface(any());

    verify(mockExoPlayer).setAudioAttributes(attributesCaptor.capture(), eq(true));
    assertEquals(C.AUDIO_CONTENT_TYPE_MOVIE, attributesCaptor.getValue().contentType);

    videoPlayer.dispose();
  }

  @Test
  public void onSurfaceProducerCleanupAndAvailableRemovesAndRestoresSurface() {
    VideoPlayer videoPlayer = createVideoPlayer();

    verify(mockProducer).setCallback(callbackCaptor.capture());
    verify(mockExoPlayer).setVideoSurface(notNull());
    verify(mockExoPlayer, never()).release();

    when(mockExoPlayer.getCurrentPosition()).thenReturn(10L);
    when(mockExoPlayer.getRepeatMode()).thenReturn(Player.REPEAT_MODE_ALL);
    when(mockExoPlayer.getVolume()).thenReturn(0.5f);
    when(mockExoPlayer.getPlaybackParameters()).thenReturn(new PlaybackParameters(2.5f));

    TextureRegistry.SurfaceProducer.Callback producerLifecycle = callbackCaptor.getValue();
    producerLifecycle.onSurfaceCleanup();

    verify(mockExoPlayer).setVideoSurface(null);

    reset(mockExoPlayer);
    producerLifecycle.onSurfaceAvailable();

    verify(mockExoPlayer).setVideoSurface(notNull());

    videoPlayer.dispose();
  }

  @Test
  public void onSurfaceProducerCleanupDoesNotStopOrPauseVideo() {
    VideoPlayer videoPlayer = createVideoPlayer();

    verify(mockProducer).setCallback(callbackCaptor.capture());
    TextureRegistry.SurfaceProducer.Callback producerLifecycle = callbackCaptor.getValue();
    producerLifecycle.onSurfaceCleanup();

    verify(mockExoPlayer, never()).stop();
    verify(mockExoPlayer, never()).pause();
    verify(mockExoPlayer, never()).setPlayWhenReady(anyBoolean());

    videoPlayer.dispose();
  }

  @Test
  public void onInitializedCalledWhenVideoPlayerInitiallyCreated() {
    VideoPlayer videoPlayer = createVideoPlayer();

    // Pretend we have a video, and capture the registered event listener.
    when(mockExoPlayer.getVideoSize()).thenReturn(new VideoSize(300, 200));
    verify(mockExoPlayer).addListener(listenerCaptor.capture());
    Player.Listener listener = listenerCaptor.getValue();

    // Trigger an event that would trigger onInitialized.
    listener.onPlaybackStateChanged(Player.STATE_READY);
    verify(mockEvents).onInitialized(anyInt(), anyInt(), anyLong(), anyInt());

    videoPlayer.dispose();
  }

  @Test
  public void onSurfaceAvailableDoesNotSendInitializeEventAgain() {
    // The VideoPlayer contract assumes that the event "initialized" is sent exactly once
    // (duplicate events cause an error to be thrown at the shared Dart layer). This test verifies
    // that the onInitialized event is sent exactly once per player.
    //
    // Regression test for https://github.com/flutter/flutter/issues/154602.
    VideoPlayer videoPlayer = createVideoPlayer();
    when(mockExoPlayer.getVideoSize()).thenReturn(new VideoSize(300, 200));

    // Capture the lifecycle events so we can simulate onSurfaceAvailable/Cleanup.
    verify(mockProducer).setCallback(callbackCaptor.capture());
    TextureRegistry.SurfaceProducer.Callback producerLifecycle = callbackCaptor.getValue();

    verify(mockExoPlayer).addListener(listenerCaptor.capture());
    Player.Listener listener = listenerCaptor.getValue();

    // Trigger ready state, which should trigger initialization.
    listener.onPlaybackStateChanged(Player.STATE_READY);
    verify(mockEvents).onInitialized(anyInt(), anyInt(), anyLong(), anyInt());

    // Trigger cleanup/available.
    producerLifecycle.onSurfaceCleanup();
    producerLifecycle.onSurfaceAvailable();

    // It should still only have been called the one time.
    verify(mockEvents).onInitialized(anyInt(), anyInt(), anyLong(), anyInt());

    videoPlayer.dispose();
  }

  @Test
  public void onSurfaceAvailableWithoutCleanupDoesNotRecreate() {
    // Initially create the video player, which creates the initial surface.
    VideoPlayer videoPlayer = createVideoPlayer();
    verify(mockProducer).getSurface();
    verify(mockProducer).handlesCropAndRotation();

    // Capture the lifecycle events so we can simulate onSurfaceAvailable/Cleanup.
    verify(mockProducer).setCallback(callbackCaptor.capture());
    TextureRegistry.SurfaceProducer.Callback producerLifecycle = callbackCaptor.getValue();

    // Calling onSurfaceAvailable does not do anything, since the surface was never cleaned up.
    producerLifecycle.onSurfaceAvailable();
    verifyNoMoreInteractions(mockProducer);

    videoPlayer.dispose();
  }

  @Test
  public void disposeReleasesExoPlayerBeforeTexture() {
    VideoPlayer videoPlayer = createVideoPlayer();

    videoPlayer.dispose();

    // Regression test for https://github.com/flutter/flutter/issues/156158.
    // The player must be destroyed before the surface it is writing to.
    InOrder inOrder = inOrder(mockExoPlayer, mockProducer);
    inOrder.verify(mockExoPlayer).release();
    inOrder.verify(mockProducer).release();
  }

  @Test
  public void create_withBackBufferDuration_setsLoadControl() {
    android.content.Context mockContext = mock(android.content.Context.class);
    VideoPlayerOptions options = new VideoPlayerOptions();
    options.backBufferDurationMs = 20000L;

    try (MockedConstruction<ExoPlayer.Builder> mockedBuilder =
        mockConstruction(
            ExoPlayer.Builder.class,
            (mock, context) -> {
              when(mock.setLoadControl(any())).thenReturn(mock);
              when(mock.setTrackSelector(any())).thenReturn(mock);
              when(mock.setMediaSourceFactory(any())).thenReturn(mock);
              when(mock.build()).thenReturn(mockExoPlayer);
            })) {

      TextureVideoPlayer player =
          TextureVideoPlayer.create(mockContext, mockEvents, mockProducer, fakeVideoAsset, options);

      assertEquals(1, mockedBuilder.constructed().size());
      ExoPlayer.Builder builderMock = mockedBuilder.constructed().get(0);
      verify(builderMock).setLoadControl(any());
      player.dispose();
    }
  }

  @Test
  public void imageReaderProducer_usesSurfaceBridge_andReportsZeroRotationCorrection() {
    when(mockProducer.handlesCropAndRotation()).thenReturn(false);
    Surface inputSurface = mock(Surface.class);
    Surface outputSurface = mock(Surface.class);
    when(mockProducer.getSurface()).thenReturn(outputSurface);
    VideoSurfaceBridge mockBridge = mock(VideoSurfaceBridge.class);
    when(mockBridge.getInputSurface()).thenReturn(inputSurface);
    doAnswer(
            invocation -> {
              ((Runnable) invocation.getArgument(0)).run();
              return null;
            })
        .when(mockBridge)
        .release(any());

    TextureVideoPlayer videoPlayer =
        new TextureVideoPlayer(
            mockEvents,
            mockProducer,
            fakeVideoAsset.getMediaItem(),
            new VideoPlayerOptions(),
            () -> mockExoPlayer,
            () -> mockBridge);

    verify(mockExoPlayer).setVideoSurface(inputSurface);
    verify(mockProducer, never()).getSurface();

    verify(mockExoPlayer).addListener(listenerCaptor.capture());
    Player.Listener listener = listenerCaptor.getValue();

    VideoSize rotatedSize = new VideoSize(330, 720);
    when(mockExoPlayer.getVideoSize()).thenReturn(rotatedSize);
    when(mockExoPlayer.getDuration()).thenReturn(1000L);
    when(mockExoPlayer.getVideoFormat())
        .thenReturn(new Format.Builder().setRotationDegrees(90).build());

    listener.onVideoSizeChanged(rotatedSize);
    listener.onPlaybackStateChanged(Player.STATE_READY);

    verify(mockProducer).setSize(330, 720);
    verify(mockProducer).getSurface();
    verify(mockBridge).setOutputSurface(outputSurface, 330, 720);
    // 桥接消费了旋转与 crop，上报给 Dart 的 rotationCorrection 必须为 0。
    verify(mockEvents).onInitialized(330, 720, 1000L, 0);

    // 后台清理只解绑输出表面，不断开解码器输入表面；回到前台按原尺寸重绑输出表面。
    verify(mockProducer).setCallback(callbackCaptor.capture());
    TextureRegistry.SurfaceProducer.Callback lifecycle = callbackCaptor.getValue();
    lifecycle.onSurfaceCleanup();
    verify(mockBridge).detachOutputSurfaceBlocking();
    verify(mockExoPlayer, never()).setVideoSurface(null);

    Surface recreatedOutput = mock(Surface.class);
    when(mockProducer.getSurface()).thenReturn(recreatedOutput);
    lifecycle.onSurfaceAvailable();
    verify(mockProducer, times(2)).setSize(330, 720);
    verify(mockBridge).setOutputSurface(recreatedOutput, 330, 720);

    videoPlayer.dispose();
    InOrder inOrder = inOrder(mockExoPlayer, mockBridge, mockProducer);
    inOrder.verify(mockExoPlayer).setVideoSurface(null);
    inOrder.verify(mockExoPlayer).release();
    inOrder.verify(mockBridge).release(any());
    inOrder.verify(mockProducer).release();
  }

  @Test
  public void imageReaderProducer_whenBridgeUnavailable_fallsBackToDirectSurface() {
    when(mockProducer.handlesCropAndRotation()).thenReturn(false);
    Surface directSurface = mock(Surface.class);
    when(mockProducer.getSurface()).thenReturn(directSurface);

    TextureVideoPlayer videoPlayer =
        new TextureVideoPlayer(
            mockEvents,
            mockProducer,
            fakeVideoAsset.getMediaItem(),
            new VideoPlayerOptions(),
            () -> mockExoPlayer,
            () -> null);

    verify(mockProducer).getSurface();
    verify(mockExoPlayer).setVideoSurface(directSurface);

    verify(mockExoPlayer).addListener(listenerCaptor.capture());
    when(mockExoPlayer.getVideoSize()).thenReturn(new VideoSize(330, 720));
    when(mockExoPlayer.getDuration()).thenReturn(1000L);
    when(mockExoPlayer.getVideoFormat())
        .thenReturn(new Format.Builder().setRotationDegrees(90).build());
    listenerCaptor.getValue().onPlaybackStateChanged(Player.STATE_READY);

    // 回退直连模式时保留上游 rotationCorrection 逻辑。
    verify(mockEvents).onInitialized(330, 720, 1000L, 90);
    videoPlayer.dispose();
  }

  @Test
  public void hdrVideo_syncsColorInfoToBridge_andNotifiesHdrUpgradeEligibility() {
    when(mockProducer.handlesCropAndRotation()).thenReturn(false);
    Surface inputSurface = mock(Surface.class);
    VideoSurfaceBridge mockBridge = mock(VideoSurfaceBridge.class);
    when(mockBridge.getInputSurface()).thenReturn(inputSurface);
    doAnswer(
            invocation -> {
              ((Runnable) invocation.getArgument(0)).run();
              return null;
            })
        .when(mockBridge)
        .release(any());

    TextureVideoPlayer videoPlayer =
        new TextureVideoPlayer(
            mockEvents,
            mockProducer,
            fakeVideoAsset.getMediaItem(),
            new VideoPlayerOptions(),
            () -> mockExoPlayer,
            () -> mockBridge);

    List<Boolean> hdrNotifications = new ArrayList<>();
    videoPlayer.setHdrStateListener(hdrNotifications::add);
    assertFalse(videoPlayer.isHdrUpgradeEligible());

    verify(mockExoPlayer).addListener(listenerCaptor.capture());
    Player.Listener listener = listenerCaptor.getValue();

    ColorInfo hdr10Color =
        new ColorInfo.Builder()
            .setColorSpace(C.COLOR_SPACE_BT2020)
            .setColorRange(C.COLOR_RANGE_LIMITED)
            .setColorTransfer(C.COLOR_TRANSFER_ST2084)
            .build();
    when(mockExoPlayer.getVideoFormat())
        .thenReturn(new Format.Builder().setColorInfo(hdr10Color).setRotationDegrees(90).build());

    listener.onTracksChanged(Tracks.EMPTY);

    verify(mockBridge).setColorInfo(hdr10Color);
    assertTrue(videoPlayer.isHdrUpgradeEligible());
    assertEquals(List.of(true), hdrNotifications);

    // 切回 SDR 时同步更新桥接色彩与全屏 HDR 升级资格。
    when(mockExoPlayer.getVideoFormat())
        .thenReturn(new Format.Builder().setColorInfo(ColorInfo.SDR_BT709_LIMITED).build());
    listener.onTracksChanged(Tracks.EMPTY);

    verify(mockBridge).setColorInfo(ColorInfo.SDR_BT709_LIMITED);
    assertFalse(videoPlayer.isHdrUpgradeEligible());
    assertEquals(List.of(true, false), hdrNotifications);

    videoPlayer.dispose();
  }

  @Test
  public void fullscreenHdrHandoff_switchesSurfaceWithoutRebuffering_andRefreshesPausedFrame() {
    when(mockProducer.handlesCropAndRotation()).thenReturn(false);
    Surface bridgeInputSurface = mock(Surface.class);
    Surface bridgeOutputSurface = mock(Surface.class);
    when(mockProducer.getSurface()).thenReturn(bridgeOutputSurface);
    VideoSurfaceBridge mockBridge = mock(VideoSurfaceBridge.class);
    when(mockBridge.getInputSurface()).thenReturn(bridgeInputSurface);
    doAnswer(
            invocation -> {
              ((Runnable) invocation.getArgument(0)).run();
              return null;
            })
        .when(mockBridge)
        .release(any());

    TextureVideoPlayer videoPlayer =
        new TextureVideoPlayer(
            mockEvents,
            mockProducer,
            fakeVideoAsset.getMediaItem(),
            new VideoPlayerOptions(),
            () -> mockExoPlayer,
            () -> mockBridge);

    Surface fullscreenSurface = mock(Surface.class);
    when(fullscreenSurface.isValid()).thenReturn(true);

    // 进入全屏 HDR：复用同一 ExoPlayer 切换到外部 SurfaceView。
    videoPlayer.attachPlatformSurface(fullscreenSurface);
    verify(mockExoPlayer).setVideoSurface(fullscreenSurface);

    // 全屏期间底层纹理清理/恢复不影响全屏表面。
    verify(mockProducer).setCallback(callbackCaptor.capture());
    callbackCaptor.getValue().onSurfaceCleanup();
    verify(mockBridge).detachOutputSurfaceBlocking();
    verify(mockExoPlayer, never()).setVideoSurface(null);

    // 暂停态退出全屏：切回桥输入表面并原位刷新当前暂停帧。
    when(mockExoPlayer.isPlaying()).thenReturn(false);
    when(mockExoPlayer.getPlaybackState()).thenReturn(Player.STATE_READY);
    when(mockExoPlayer.getCurrentPosition()).thenReturn(4200L);
    videoPlayer.detachPlatformSurface(fullscreenSurface);

    verify(mockExoPlayer, times(2)).setVideoSurface(bridgeInputSurface);
    verify(mockExoPlayer).seekTo(4200L);

    // 播放态再次进出全屏：切回桥输入表面且不触发多余 seekTo。
    videoPlayer.attachPlatformSurface(fullscreenSurface);
    when(mockExoPlayer.isPlaying()).thenReturn(true);
    videoPlayer.detachPlatformSurface(fullscreenSurface);

    verify(mockExoPlayer, times(3)).setVideoSurface(bridgeInputSurface);
    verify(mockExoPlayer, times(1)).seekTo(anyLong());

    videoPlayer.dispose();
  }

  @Test
  public void rotatedHdrVideo_withoutBridge_doesNotEnableHdrPlatformViewUpgrade() {
    when(mockProducer.handlesCropAndRotation()).thenReturn(false);
    when(mockProducer.getSurface()).thenReturn(mock(Surface.class));

    TextureVideoPlayer videoPlayer =
        new TextureVideoPlayer(
            mockEvents,
            mockProducer,
            fakeVideoAsset.getMediaItem(),
            new VideoPlayerOptions(),
            () -> mockExoPlayer,
            () -> null);

    verify(mockExoPlayer).addListener(listenerCaptor.capture());
    ColorInfo hlgColor =
        new ColorInfo.Builder()
            .setColorSpace(C.COLOR_SPACE_BT2020)
            .setColorRange(C.COLOR_RANGE_LIMITED)
            .setColorTransfer(C.COLOR_TRANSFER_HLG)
            .build();
    when(mockExoPlayer.getVideoFormat())
        .thenReturn(new Format.Builder().setColorInfo(hlgColor).setRotationDegrees(90).build());

    listenerCaptor.getValue().onTracksChanged(Tracks.EMPTY);

    // 直连回退且存在 90° 旋转时，外层 Dart 仍挂 RotatedBox，不能升级到原生 SurfaceView 防止双旋转。
    assertFalse(videoPlayer.isHdrUpgradeEligible());
    videoPlayer.dispose();
  }
}
