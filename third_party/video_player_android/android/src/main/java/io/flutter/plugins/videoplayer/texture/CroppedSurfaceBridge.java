// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugins.videoplayer.texture;

import android.graphics.SurfaceTexture;
import android.opengl.EGL14;
import android.opengl.EGLConfig;
import android.opengl.EGLContext;
import android.opengl.EGLDisplay;
import android.opengl.EGLSurface;
import android.opengl.GLES11Ext;
import android.opengl.GLES20;
import android.opengl.Matrix;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;
import android.os.Process;
import android.util.Log;
import android.view.Surface;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * GLES 2.0 表面过桥：在 ExoPlayer 解码器与 Flutter {@code ImageReaderSurfaceProducer} 之间消费
 * {@link SurfaceTexture#getTransformMatrix(float[])} 中的 crop 与旋转变换。
 *
 * <p>Android API 29+ Impeller Vulkan 路径下，Flutter 的 {@code ImageReaderSurfaceProducer} 直接采样
 * 整个 {@code AHardwareBuffer} 且忽略 {@code Image.getCropRect()}，导致非宏块对齐的旋转/压缩视频边缘
 * 出现解码器填充异常。通过内部 {@link SurfaceTexture} 经一次全屏四边形 GLES 渲染输出精确逻辑尺寸的
 * RGBA 帧，既避免边缘异常，又保留 Flutter {@code Texture} 原生合成（可被模糊遮罩与弹框正常覆盖）。
 */
final class CroppedSurfaceBridge implements VideoSurfaceBridge {
  private static final String TAG = "CroppedSurfaceBridge";
  private static final long SYNC_WAIT_TIMEOUT_MS = 200L;

  private static final String VERTEX_SHADER =
      "attribute vec4 aPosition;\n"
          + "attribute vec4 aTexCoord;\n"
          + "uniform mat4 uTexMatrix;\n"
          + "varying vec2 vTexCoord;\n"
          + "void main() {\n"
          + "  gl_Position = aPosition;\n"
          + "  vTexCoord = (uTexMatrix * aTexCoord).xy;\n"
          + "}\n";

  private static final String FRAGMENT_SHADER =
      "#extension GL_OES_EGL_image_external : require\n"
          + "precision mediump float;\n"
          + "varying vec2 vTexCoord;\n"
          + "uniform samplerExternalOES uTexture;\n"
          + "void main() {\n"
          + "  gl_FragColor = texture2D(uTexture, vTexCoord);\n"
          + "}\n";

  // 全屏三角形带：(posX, posY, texU, texV)。
  // SurfaceTexture.getTransformMatrix 已内置 Y 翻转、cropRect 与解码器旋转。
  private static final float[] FULL_QUAD_VERTICES = {
    -1.0f, -1.0f, 0.0f, 0.0f,
     1.0f, -1.0f, 1.0f, 0.0f,
    -1.0f,  1.0f, 0.0f, 1.0f,
     1.0f,  1.0f, 1.0f, 1.0f,
  };

  private static final int FLOATS_PER_VERTEX = 4;
  private static final int BYTES_PER_FLOAT = 4;
  private static final int VERTEX_STRIDE_BYTES = FLOATS_PER_VERTEX * BYTES_PER_FLOAT;

  private final HandlerThread glThread;
  private final Handler glHandler;
  private final Handler mainHandler = new Handler(Looper.getMainLooper());
  private final FloatBuffer vertexBuffer;
  private final float[] texMatrix = new float[16];

  private EGLDisplay eglDisplay = EGL14.EGL_NO_DISPLAY;
  private EGLConfig eglConfig;
  private EGLContext eglContext = EGL14.EGL_NO_CONTEXT;
  private EGLSurface pbufferSurface = EGL14.EGL_NO_SURFACE;
  private EGLSurface outputEglSurface = EGL14.EGL_NO_SURFACE;

  private int programId = 0;
  private int positionAttrLoc = -1;
  private int texCoordAttrLoc = -1;
  private int texMatrixUniformLoc = -1;
  private int textureUniformLoc = -1;
  private int oesTextureId = 0;

  @Nullable private SurfaceTexture inputSurfaceTexture;
  @Nullable private Surface inputSurface;

  private int outputWidth = 0;
  private int outputHeight = 0;
  private boolean hasFrame = false;
  private volatile boolean released = false;

  @Nullable
  static CroppedSurfaceBridge create() {
    CroppedSurfaceBridge bridge = new CroppedSurfaceBridge();
    if (!bridge.initializeBlocking()) {
      return null;
    }
    return bridge;
  }

  private CroppedSurfaceBridge() {
    glThread = new HandlerThread("FluxdoVideoSurfaceBridge", Process.THREAD_PRIORITY_DISPLAY);
    glThread.start();
    glHandler = new Handler(glThread.getLooper());
    vertexBuffer =
        ByteBuffer.allocateDirect(FULL_QUAD_VERTICES.length * BYTES_PER_FLOAT)
            .order(ByteOrder.nativeOrder())
            .asFloatBuffer();
    vertexBuffer.put(FULL_QUAD_VERTICES);
    vertexBuffer.position(0);
    Matrix.setIdentityM(texMatrix, 0);
  }

  private boolean initializeBlocking() {
    CountDownLatch latch = new CountDownLatch(1);
    AtomicBoolean success = new AtomicBoolean(false);
    glHandler.post(
        () -> {
          try {
            success.set(initGlOnThread());
          } catch (Throwable error) {
            Log.w(TAG, "GLES bridge init failed; falling back to direct surface", error);
            releaseGlOnThread();
          } finally {
            latch.countDown();
          }
        });
    try {
      if (!latch.await(2000L, TimeUnit.MILLISECONDS) || !success.get()) {
        release(() -> {});
        return false;
      }
      return inputSurface != null;
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      release(() -> {});
      return false;
    }
  }

  private boolean initGlOnThread() {
    eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY);
    if (eglDisplay == null || eglDisplay == EGL14.EGL_NO_DISPLAY) {
      return false;
    }
    int[] version = new int[2];
    if (!EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) {
      eglDisplay = EGL14.EGL_NO_DISPLAY;
      return false;
    }

    int[] configAttribs = {
      EGL14.EGL_RED_SIZE, 8,
      EGL14.EGL_GREEN_SIZE, 8,
      EGL14.EGL_BLUE_SIZE, 8,
      EGL14.EGL_ALPHA_SIZE, 8,
      EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
      EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT | EGL14.EGL_PBUFFER_BIT,
      EGL14.EGL_NONE,
    };
    EGLConfig[] configs = new EGLConfig[1];
    int[] numConfigs = new int[1];
    if (!EGL14.eglChooseConfig(eglDisplay, configAttribs, 0, configs, 0, 1, numConfigs, 0)
        || numConfigs[0] <= 0
        || configs[0] == null) {
      releaseGlOnThread();
      return false;
    }
    eglConfig = configs[0];

    int[] contextAttribs = {EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE};
    eglContext =
        EGL14.eglCreateContext(eglDisplay, eglConfig, EGL14.EGL_NO_CONTEXT, contextAttribs, 0);
    if (eglContext == null || eglContext == EGL14.EGL_NO_CONTEXT) {
      releaseGlOnThread();
      return false;
    }

    int[] pbufferAttribs = {EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE};
    pbufferSurface = EGL14.eglCreatePbufferSurface(eglDisplay, eglConfig, pbufferAttribs, 0);
    if (pbufferSurface == null || pbufferSurface == EGL14.EGL_NO_SURFACE) {
      releaseGlOnThread();
      return false;
    }

    if (!EGL14.eglMakeCurrent(eglDisplay, pbufferSurface, pbufferSurface, eglContext)) {
      releaseGlOnThread();
      return false;
    }

    programId = createProgram(VERTEX_SHADER, FRAGMENT_SHADER);
    if (programId == 0) {
      releaseGlOnThread();
      return false;
    }
    positionAttrLoc = GLES20.glGetAttribLocation(programId, "aPosition");
    texCoordAttrLoc = GLES20.glGetAttribLocation(programId, "aTexCoord");
    texMatrixUniformLoc = GLES20.glGetUniformLocation(programId, "uTexMatrix");
    textureUniformLoc = GLES20.glGetUniformLocation(programId, "uTexture");
    if (positionAttrLoc < 0
        || texCoordAttrLoc < 0
        || texMatrixUniformLoc < 0
        || textureUniformLoc < 0) {
      releaseGlOnThread();
      return false;
    }

    int[] textures = new int[1];
    GLES20.glGenTextures(1, textures, 0);
    oesTextureId = textures[0];
    if (oesTextureId == 0) {
      releaseGlOnThread();
      return false;
    }
    GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTextureId);
    GLES20.glTexParameteri(
        GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR);
    GLES20.glTexParameteri(
        GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR);
    GLES20.glTexParameteri(
        GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE);
    GLES20.glTexParameteri(
        GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE);

    inputSurfaceTexture = new SurfaceTexture(oesTextureId);
    inputSurfaceTexture.setOnFrameAvailableListener(st -> onFrameAvailableOnThread(), glHandler);
    inputSurface = new Surface(inputSurfaceTexture);
    return true;
  }

  private static int createProgram(String vertexSource, String fragmentSource) {
    int vertexShader = compileShader(GLES20.GL_VERTEX_SHADER, vertexSource);
    if (vertexShader == 0) {
      return 0;
    }
    int fragmentShader = compileShader(GLES20.GL_FRAGMENT_SHADER, fragmentSource);
    if (fragmentShader == 0) {
      GLES20.glDeleteShader(vertexShader);
      return 0;
    }
    int program = GLES20.glCreateProgram();
    if (program == 0) {
      GLES20.glDeleteShader(vertexShader);
      GLES20.glDeleteShader(fragmentShader);
      return 0;
    }
    GLES20.glAttachShader(program, vertexShader);
    GLES20.glAttachShader(program, fragmentShader);
    GLES20.glLinkProgram(program);
    int[] linked = new int[1];
    GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, linked, 0);
    GLES20.glDeleteShader(vertexShader);
    GLES20.glDeleteShader(fragmentShader);
    if (linked[0] != GLES20.GL_TRUE) {
      Log.w(TAG, "Could not link GLES program: " + GLES20.glGetProgramInfoLog(program));
      GLES20.glDeleteProgram(program);
      return 0;
    }
    return program;
  }

  private static int compileShader(int type, String source) {
    int shader = GLES20.glCreateShader(type);
    if (shader == 0) {
      return 0;
    }
    GLES20.glShaderSource(shader, source);
    GLES20.glCompileShader(shader);
    int[] compiled = new int[1];
    GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, compiled, 0);
    if (compiled[0] == 0) {
      Log.w(TAG, "Could not compile shader " + type + ": " + GLES20.glGetShaderInfoLog(shader));
      GLES20.glDeleteShader(shader);
      return 0;
    }
    return shader;
  }

  @NonNull
  @Override
  public Surface getInputSurface() {
    Surface surface = inputSurface;
    if (surface == null) {
      throw new IllegalStateException("CroppedSurfaceBridge has no active input surface.");
    }
    return surface;
  }

  @Override
  public void setOutputSurface(@Nullable Surface outputSurface, int width, int height) {
    if (released) {
      return;
    }
    glHandler.post(() -> setOutputSurfaceOnThread(outputSurface, width, height));
  }

  @Override
  public void detachOutputSurfaceBlocking() {
    if (released) {
      return;
    }
    CountDownLatch latch = new CountDownLatch(1);
    boolean posted =
        glHandler.post(
            () -> {
              try {
                destroyOutputSurfaceOnThread();
              } finally {
                latch.countDown();
              }
            });
    if (!posted) {
      return;
    }
    try {
      latch.await(SYNC_WAIT_TIMEOUT_MS, TimeUnit.MILLISECONDS);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }

  @Override
  public void release(@NonNull Runnable onOutputDetached) {
    if (released) {
      onOutputDetached.run();
      return;
    }
    released = true;
    AtomicBoolean callbackFired = new AtomicBoolean(false);
    CountDownLatch latch = new CountDownLatch(1);
    boolean posted =
        glHandler.post(
            () -> {
              try {
                releaseGlOnThread();
              } finally {
                glThread.quitSafely();
                latch.countDown();
                if (callbackFired.compareAndSet(false, true)) {
                  mainHandler.post(onOutputDetached);
                }
              }
            });
    if (!posted) {
      glThread.quitSafely();
      if (callbackFired.compareAndSet(false, true)) {
        onOutputDetached.run();
      }
      return;
    }
    try {
      if (latch.await(SYNC_WAIT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
          && callbackFired.compareAndSet(false, true)) {
        onOutputDetached.run();
      }
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }

  private void setOutputSurfaceOnThread(@Nullable Surface outputSurface, int width, int height) {
    if (released || eglDisplay == EGL14.EGL_NO_DISPLAY || eglContext == EGL14.EGL_NO_CONTEXT) {
      return;
    }
    destroyOutputSurfaceOnThread();
    if (outputSurface == null || !outputSurface.isValid() || width <= 0 || height <= 0) {
      return;
    }
    int[] surfaceAttribs = {EGL14.EGL_NONE};
    EGLSurface created;
    try {
      created =
          EGL14.eglCreateWindowSurface(eglDisplay, eglConfig, outputSurface, surfaceAttribs, 0);
    } catch (IllegalArgumentException error) {
      Log.w(TAG, "Output surface became invalid before EGL attach", error);
      return;
    }
    if (created == null || created == EGL14.EGL_NO_SURFACE) {
      Log.w(TAG, "eglCreateWindowSurface failed: 0x" + Integer.toHexString(EGL14.eglGetError()));
      return;
    }
    outputEglSurface = created;
    outputWidth = width;
    outputHeight = height;
    if (!EGL14.eglMakeCurrent(eglDisplay, outputEglSurface, outputEglSurface, eglContext)) {
      Log.w(TAG, "eglMakeCurrent(output) failed: 0x" + Integer.toHexString(EGL14.eglGetError()));
      destroyOutputSurfaceOnThread();
      return;
    }
    if (hasFrame) {
      renderCurrentFrameOnThread();
    }
  }

  private void destroyOutputSurfaceOnThread() {
    outputWidth = 0;
    outputHeight = 0;
    if (eglDisplay == EGL14.EGL_NO_DISPLAY || outputEglSurface == EGL14.EGL_NO_SURFACE) {
      outputEglSurface = EGL14.EGL_NO_SURFACE;
      return;
    }
    if (pbufferSurface != EGL14.EGL_NO_SURFACE && eglContext != EGL14.EGL_NO_CONTEXT) {
      EGL14.eglMakeCurrent(eglDisplay, pbufferSurface, pbufferSurface, eglContext);
    } else {
      EGL14.eglMakeCurrent(
          eglDisplay, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT);
    }
    EGL14.eglDestroySurface(eglDisplay, outputEglSurface);
    outputEglSurface = EGL14.EGL_NO_SURFACE;
  }

  private void onFrameAvailableOnThread() {
    if (released || inputSurfaceTexture == null || eglDisplay == EGL14.EGL_NO_DISPLAY) {
      return;
    }
    EGLSurface targetSurface =
        outputEglSurface != EGL14.EGL_NO_SURFACE ? outputEglSurface : pbufferSurface;
    if (targetSurface == EGL14.EGL_NO_SURFACE || eglContext == EGL14.EGL_NO_CONTEXT) {
      return;
    }
    if (!EGL14.eglMakeCurrent(eglDisplay, targetSurface, targetSurface, eglContext)) {
      if (targetSurface == outputEglSurface) {
        destroyOutputSurfaceOnThread();
      }
      return;
    }
    try {
      inputSurfaceTexture.updateTexImage();
      inputSurfaceTexture.getTransformMatrix(texMatrix);
      hasFrame = true;
    } catch (RuntimeException error) {
      Log.w(TAG, "Failed to update video texture frame", error);
      return;
    }
    if (outputEglSurface != EGL14.EGL_NO_SURFACE && outputWidth > 0 && outputHeight > 0) {
      renderCurrentFrameOnThread();
    }
  }

  private void renderCurrentFrameOnThread() {
    if (outputEglSurface == EGL14.EGL_NO_SURFACE
        || outputWidth <= 0
        || outputHeight <= 0
        || !hasFrame) {
      return;
    }
    GLES20.glViewport(0, 0, outputWidth, outputHeight);
    GLES20.glClearColor(0f, 0f, 0f, 1f);
    GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT);

    GLES20.glUseProgram(programId);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
    GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTextureId);
    GLES20.glUniform1i(textureUniformLoc, 0);
    GLES20.glUniformMatrix4fv(texMatrixUniformLoc, 1, false, texMatrix, 0);

    vertexBuffer.position(0);
    GLES20.glEnableVertexAttribArray(positionAttrLoc);
    GLES20.glVertexAttribPointer(
        positionAttrLoc, 2, GLES20.GL_FLOAT, false, VERTEX_STRIDE_BYTES, vertexBuffer);

    vertexBuffer.position(2);
    GLES20.glEnableVertexAttribArray(texCoordAttrLoc);
    GLES20.glVertexAttribPointer(
        texCoordAttrLoc, 2, GLES20.GL_FLOAT, false, VERTEX_STRIDE_BYTES, vertexBuffer);

    GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4);

    GLES20.glDisableVertexAttribArray(positionAttrLoc);
    GLES20.glDisableVertexAttribArray(texCoordAttrLoc);

    if (!EGL14.eglSwapBuffers(eglDisplay, outputEglSurface)) {
      int error = EGL14.eglGetError();
      Log.w(TAG, "eglSwapBuffers failed: 0x" + Integer.toHexString(error));
      destroyOutputSurfaceOnThread();
    }
  }

  private void releaseGlOnThread() {
    if (inputSurfaceTexture != null) {
      inputSurfaceTexture.setOnFrameAvailableListener(null);
    }
    if (inputSurface != null) {
      inputSurface.release();
      inputSurface = null;
    }
    if (inputSurfaceTexture != null) {
      inputSurfaceTexture.release();
      inputSurfaceTexture = null;
    }

    destroyOutputSurfaceOnThread();

    if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
      if (pbufferSurface != EGL14.EGL_NO_SURFACE && eglContext != EGL14.EGL_NO_CONTEXT) {
        EGL14.eglMakeCurrent(eglDisplay, pbufferSurface, pbufferSurface, eglContext);
      }
      if (oesTextureId != 0) {
        GLES20.glDeleteTextures(1, new int[] {oesTextureId}, 0);
        oesTextureId = 0;
      }
      if (programId != 0) {
        GLES20.glDeleteProgram(programId);
        programId = 0;
      }
      EGL14.eglMakeCurrent(
          eglDisplay, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT);
      if (pbufferSurface != EGL14.EGL_NO_SURFACE) {
        EGL14.eglDestroySurface(eglDisplay, pbufferSurface);
        pbufferSurface = EGL14.EGL_NO_SURFACE;
      }
      if (eglContext != EGL14.EGL_NO_CONTEXT) {
        EGL14.eglDestroyContext(eglDisplay, eglContext);
        eglContext = EGL14.EGL_NO_CONTEXT;
      }
      EGL14.eglReleaseThread();
      EGL14.eglTerminate(eglDisplay);
      eglDisplay = EGL14.EGL_NO_DISPLAY;
    }
    eglConfig = null;
  }
}
