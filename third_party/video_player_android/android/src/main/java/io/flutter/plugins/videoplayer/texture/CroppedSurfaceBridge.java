// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugins.videoplayer.texture;

import android.graphics.SurfaceTexture;
import android.opengl.EGL14;
import android.opengl.EGLConfig;
import android.opengl.EGLContext;
import android.opengl.EGLDisplay;
import android.opengl.EGLExt;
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
import androidx.media3.common.C;
import androidx.media3.common.ColorInfo;
import androidx.media3.common.Format;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * GLES 表面过桥：在 ExoPlayer 解码器与 Flutter {@code ImageReaderSurfaceProducer} 之间消费
 * {@link SurfaceTexture#getTransformMatrix(float[])} 中的 crop 与旋转变换，并在遇到 HDR10/HLG
 * 视频时于纹理路径内完成 HDR → SDR 色调映射。
 *
 * <p>Android API 29+ Impeller Vulkan 路径下，Flutter 的 {@code ImageReaderSurfaceProducer} 直接采样
 * 整个 {@code AHardwareBuffer} 且忽略 {@code Image.getCropRect()}，导致非宏块对齐的旋转/压缩视频边缘
 * 出现解码器填充异常。通过内部 {@link SurfaceTexture} 经一次全屏四边形 GLES 渲染输出精确逻辑尺寸的
 * RGBA 帧，既避免边缘异常，又保留 Flutter {@code Texture} 原生合成（可被模糊遮罩与弹框正常覆盖）。
 */
final class CroppedSurfaceBridge implements VideoSurfaceBridge {
  private static final String TAG = "CroppedSurfaceBridge";
  private static final long SYNC_WAIT_TIMEOUT_MS = 200L;

  private static final int TRANSFER_SDR = 0;
  private static final int TRANSFER_PQ = 1;
  private static final int TRANSFER_HLG = 2;

  private static final int RANGE_LIMITED = 0;
  private static final int RANGE_FULL = 1;

  private static final String VERTEX_SHADER_ES2 =
      "attribute vec4 aPosition;\n"
          + "attribute vec4 aTexCoord;\n"
          + "uniform mat4 uTexMatrix;\n"
          + "varying vec2 vTexCoord;\n"
          + "void main() {\n"
          + "  gl_Position = aPosition;\n"
          + "  vTexCoord = (uTexMatrix * aTexCoord).xy;\n"
          + "}\n";

  private static final String FRAGMENT_SHADER_SDR_ES2 =
      "#extension GL_OES_EGL_image_external : require\n"
          + "precision mediump float;\n"
          + "varying vec2 vTexCoord;\n"
          + "uniform samplerExternalOES uTexture;\n"
          + "void main() {\n"
          + "  gl_FragColor = texture2D(uTexture, vTexCoord);\n"
          + "}\n";

  // 共享的 HDR -> SDR 线性光变换与色调映射函数（GLES 2.0 / 3.0 均兼容，强制 highp 防 PQ 精度带状）
  private static final String GLSL_HDR_TONE_MAP_HELPERS =
      "vec3 pqToLinearNitsRatio(vec3 pq) {\n"
          + "  vec3 v = clamp(pq, 0.0, 1.0);\n"
          + "  const float m1 = 0.1593017578125;\n"
          + "  const float m2 = 78.84375;\n"
          + "  const float c1 = 0.8359375;\n"
          + "  const float c2 = 18.8515625;\n"
          + "  const float c3 = 18.6875;\n"
          + "  vec3 p = pow(v, vec3(1.0 / m2));\n"
          + "  vec3 num = max(p - c1, vec3(0.0));\n"
          + "  vec3 den = max(c2 - c3 * p, vec3(1e-6));\n"
          + "  vec3 nits = 10000.0 * pow(num / den, vec3(1.0 / m1));\n"
          + "  return nits / 203.0;\n"
          + "}\n"
          + "float hlgInvOetfChannel(float v) {\n"
          + "  if (v <= 0.5) {\n"
          + "    return (v * v) / 3.0;\n"
          + "  }\n"
          + "  return (exp((v - 0.55991073) / 0.17883277) + 0.28466892) / 12.0;\n"
          + "}\n"
          + "vec3 hlgToLinearNitsRatio(vec3 hlg) {\n"
          + "  vec3 v = clamp(hlg, 0.0, 1.0);\n"
          + "  vec3 scene = vec3(\n"
          + "      hlgInvOetfChannel(v.r),\n"
          + "      hlgInvOetfChannel(v.g),\n"
          + "      hlgInvOetfChannel(v.b));\n"
          + "  float ys = dot(scene, vec3(0.2627, 0.6780, 0.0593));\n"
          + "  vec3 display = scene * pow(max(ys, 1e-6), 0.2);\n"
          + "  return display * (1000.0 / 203.0);\n"
          + "}\n"
          + "vec3 toneMapMaxRgb(vec3 linear) {\n"
          + "  float peak = max(linear.r, max(linear.g, linear.b));\n"
          + "  const float knee = 0.75;\n"
          + "  const float headroom = 0.25;\n"
          + "  if (peak <= knee) {\n"
          + "    return linear;\n"
          + "  }\n"
          + "  float excess = peak - knee;\n"
          + "  float mappedPeak = knee + (headroom * excess) / (excess + headroom);\n"
          + "  return linear * (mappedPeak / max(peak, 1e-6));\n"
          + "}\n"
          + "vec3 bt2020ToBt709(vec3 c) {\n"
          + "  return vec3(\n"
          + "      1.6604910 * c.r - 0.5876411 * c.g - 0.0728499 * c.b,\n"
          + "     -0.1245505 * c.r + 1.1328999 * c.g - 0.0083494 * c.b,\n"
          + "     -0.0181508 * c.r - 0.1005789 * c.g + 1.1187297 * c.b);\n"
          + "}\n"
          + "float linearToSrgbChannel(float v) {\n"
          + "  float c = clamp(v, 0.0, 1.0);\n"
          + "  return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1.0 / 2.4) - 0.055;\n"
          + "}\n"
          + "vec3 hdrRgbToSrgb(vec3 nonlinearRgb, int transferMode, int isBt2020) {\n"
          + "  vec3 linear = transferMode == 2\n"
          + "      ? hlgToLinearNitsRatio(nonlinearRgb)\n"
          + "      : pqToLinearNitsRatio(nonlinearRgb);\n"
          + "  vec3 mapped = toneMapMaxRgb(linear);\n"
          + "  vec3 rgb709 = isBt2020 == 1 ? bt2020ToBt709(mapped) : mapped;\n"
          + "  return vec3(\n"
          + "      linearToSrgbChannel(rgb709.r),\n"
          + "      linearToSrgbChannel(rgb709.g),\n"
          + "      linearToSrgbChannel(rgb709.b));\n"
          + "}\n";

  // 首选 HDR 管线（GLES 3.0 + GL_EXT_YUV_target）：读取原始规范化 YUV 并按精确 BT.2020 矩阵转 R'G'B'，
  // 绕开部分 GPU 驱动在 samplerExternalOES 中误用 BT.601 矩阵造成的色偏。
  private static final String VERTEX_SHADER_ES3 =
      "#version 300 es\n"
          + "in vec4 aPosition;\n"
          + "in vec4 aTexCoord;\n"
          + "uniform mat4 uTexMatrix;\n"
          + "out vec2 vTexCoord;\n"
          + "void main() {\n"
          + "  gl_Position = aPosition;\n"
          + "  vTexCoord = (uTexMatrix * aTexCoord).xy;\n"
          + "}\n";

  private static final String FRAGMENT_SHADER_HDR_YUV_ES3 =
      "#version 300 es\n"
          + "#extension GL_OES_EGL_image_external_essl3 : enable\n"
          + "#extension GL_EXT_YUV_target : require\n"
          + "precision highp float;\n"
          + "in vec2 vTexCoord;\n"
          + "uniform __samplerExternal2DY2YEXT uTexture;\n"
          + "uniform int uTransferMode;\n"
          + "uniform int uColorRange;\n"
          + "uniform int uIsBt2020;\n"
          + "out vec4 fragColor;\n"
          + GLSL_HDR_TONE_MAP_HELPERS
          + "vec3 yuvToNonlinearRgb(vec3 yuv, int colorRange, int isBt2020) {\n"
          + "  float y;\n"
          + "  float cb;\n"
          + "  float cr;\n"
          + "  if (colorRange == 1) {\n"
          + "    y = yuv.r;\n"
          + "    cb = yuv.g - 0.5;\n"
          + "    cr = yuv.b - 0.5;\n"
          + "  } else {\n"
          + "    y = (yuv.r - 0.0625) * 1.168932;\n"
          + "    cb = (yuv.g - 0.5) * 1.142840;\n"
          + "    cr = (yuv.b - 0.5) * 1.142840;\n"
          + "  }\n"
          + "  if (isBt2020 == 1) {\n"
          + "    return vec3(\n"
          + "        y + 1.474600 * cr,\n"
          + "        y - 0.164553 * cb - 0.571353 * cr,\n"
          + "        y + 1.881400 * cb);\n"
          + "  }\n"
          + "  return vec3(\n"
          + "      y + 1.574800 * cr,\n"
          + "      y - 0.187324 * cb - 0.468124 * cr,\n"
          + "      y + 1.855600 * cb);\n"
          + "}\n"
          + "void main() {\n"
          + "  vec3 yuv = texture(uTexture, vTexCoord).rgb;\n"
          + "  vec3 nonlinearRgb = yuvToNonlinearRgb(yuv, uColorRange, uIsBt2020);\n"
          + "  vec3 srgb = hdrRgbToSrgb(nonlinearRgb, uTransferMode, uIsBt2020);\n"
          + "  fragColor = vec4(srgb, 1.0);\n"
          + "}\n";

  // 降级 HDR 管线（GLES 2.0 或缺少 GL_EXT_YUV_target）：基于 samplerExternalOES 执行 PQ/HLG 色调映射。
  private static final String FRAGMENT_SHADER_HDR_OES_ES2 =
      "#extension GL_OES_EGL_image_external : require\n"
          + "precision highp float;\n"
          + "varying vec2 vTexCoord;\n"
          + "uniform samplerExternalOES uTexture;\n"
          + "uniform int uTransferMode;\n"
          + "uniform int uIsBt2020;\n"
          + GLSL_HDR_TONE_MAP_HELPERS
          + "void main() {\n"
          + "  vec3 nonlinearRgb = texture2D(uTexture, vTexCoord).rgb;\n"
          + "  vec3 srgb = hdrRgbToSrgb(nonlinearRgb, uTransferMode, uIsBt2020);\n"
          + "  gl_FragColor = vec4(srgb, 1.0);\n"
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

  private static final class ShaderProgram {
    final int programId;
    final int positionAttrLoc;
    final int texCoordAttrLoc;
    final int texMatrixUniformLoc;
    final int textureUniformLoc;
    final int transferModeUniformLoc;
    final int colorRangeUniformLoc;
    final int isBt2020UniformLoc;

    ShaderProgram(
        int programId,
        int positionAttrLoc,
        int texCoordAttrLoc,
        int texMatrixUniformLoc,
        int textureUniformLoc,
        int transferModeUniformLoc,
        int colorRangeUniformLoc,
        int isBt2020UniformLoc) {
      this.programId = programId;
      this.positionAttrLoc = positionAttrLoc;
      this.texCoordAttrLoc = texCoordAttrLoc;
      this.texMatrixUniformLoc = texMatrixUniformLoc;
      this.textureUniformLoc = textureUniformLoc;
      this.transferModeUniformLoc = transferModeUniformLoc;
      this.colorRangeUniformLoc = colorRangeUniformLoc;
      this.isBt2020UniformLoc = isBt2020UniformLoc;
    }
  }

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

  private int glesMajorVersion = 2;
  private boolean supportsExternalYuvTarget = false;

  @Nullable private ShaderProgram sdrProgram;
  @Nullable private ShaderProgram hdrProgram;
  private boolean hdrProgramAttempted = false;
  private int oesTextureId = 0;

  @Nullable private SurfaceTexture inputSurfaceTexture;
  @Nullable private Surface inputSurface;

  private int outputWidth = 0;
  private int outputHeight = 0;
  private int transferMode = TRANSFER_SDR;
  private int colorRange = RANGE_LIMITED;
  private boolean isBt2020 = false;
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

    // 优先创建 GLES 3.0 上下文以便 HDR 视频使用 GL_EXT_YUV_target；失败自动回退 GLES 2.0。
    if (!tryCreateEglContextOnThread(3)) {
      if (!tryCreateEglContextOnThread(2)) {
        releaseGlOnThread();
        return false;
      }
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

    String extensions = GLES20.glGetString(GLES20.GL_EXTENSIONS);
    supportsExternalYuvTarget =
        glesMajorVersion >= 3 && extensions != null && extensions.contains("GL_EXT_YUV_target");

    sdrProgram = createShaderProgram(VERTEX_SHADER_ES2, FRAGMENT_SHADER_SDR_ES2);
    if (sdrProgram == null) {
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

  private boolean tryCreateEglContextOnThread(int requestedMajorVersion) {
    int renderableBit =
        requestedMajorVersion >= 3 ? EGLExt.EGL_OPENGL_ES3_BIT_KHR : EGL14.EGL_OPENGL_ES2_BIT;
    int[] configAttribs = {
      EGL14.EGL_RED_SIZE, 8,
      EGL14.EGL_GREEN_SIZE, 8,
      EGL14.EGL_BLUE_SIZE, 8,
      EGL14.EGL_ALPHA_SIZE, 8,
      EGL14.EGL_RENDERABLE_TYPE, renderableBit,
      EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT | EGL14.EGL_PBUFFER_BIT,
      EGL14.EGL_NONE,
    };
    EGLConfig[] configs = new EGLConfig[1];
    int[] numConfigs = new int[1];
    if (!EGL14.eglChooseConfig(eglDisplay, configAttribs, 0, configs, 0, 1, numConfigs, 0)
        || numConfigs[0] <= 0
        || configs[0] == null) {
      return false;
    }
    int[] contextAttribs = {
      EGL14.EGL_CONTEXT_CLIENT_VERSION, requestedMajorVersion, EGL14.EGL_NONE
    };
    EGLContext context =
        EGL14.eglCreateContext(eglDisplay, configs[0], EGL14.EGL_NO_CONTEXT, contextAttribs, 0);
    if (context == null || context == EGL14.EGL_NO_CONTEXT) {
      return false;
    }
    eglConfig = configs[0];
    eglContext = context;
    glesMajorVersion = requestedMajorVersion;
    return true;
  }

  @Nullable
  private ShaderProgram ensureHdrProgramOnThread() {
    if (hdrProgramAttempted) {
      return hdrProgram;
    }
    hdrProgramAttempted = true;
    if (supportsExternalYuvTarget) {
      hdrProgram = createShaderProgram(VERTEX_SHADER_ES3, FRAGMENT_SHADER_HDR_YUV_ES3);
    }
    if (hdrProgram == null) {
      hdrProgram = createShaderProgram(VERTEX_SHADER_ES2, FRAGMENT_SHADER_HDR_OES_ES2);
    }
    if (hdrProgram == null) {
      Log.w(TAG, "HDR tone-mapping shader unavailable; falling back to passthrough shader");
    }
    return hdrProgram;
  }

  @Nullable
  private static ShaderProgram createShaderProgram(String vertexSource, String fragmentSource) {
    int program = createProgram(vertexSource, fragmentSource);
    if (program == 0) {
      return null;
    }
    int positionAttrLoc = GLES20.glGetAttribLocation(program, "aPosition");
    int texCoordAttrLoc = GLES20.glGetAttribLocation(program, "aTexCoord");
    int texMatrixUniformLoc = GLES20.glGetUniformLocation(program, "uTexMatrix");
    int textureUniformLoc = GLES20.glGetUniformLocation(program, "uTexture");
    if (positionAttrLoc < 0
        || texCoordAttrLoc < 0
        || texMatrixUniformLoc < 0
        || textureUniformLoc < 0) {
      GLES20.glDeleteProgram(program);
      return null;
    }
    int transferModeUniformLoc = GLES20.glGetUniformLocation(program, "uTransferMode");
    int colorRangeUniformLoc = GLES20.glGetUniformLocation(program, "uColorRange");
    int isBt2020UniformLoc = GLES20.glGetUniformLocation(program, "uIsBt2020");
    return new ShaderProgram(
        program,
        positionAttrLoc,
        texCoordAttrLoc,
        texMatrixUniformLoc,
        textureUniformLoc,
        transferModeUniformLoc,
        colorRangeUniformLoc,
        isBt2020UniformLoc);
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
  public void setColorInfo(@Nullable ColorInfo colorInfo) {
    if (released) {
      return;
    }
    int nextTransferMode = TRANSFER_SDR;
    int nextColorRange = RANGE_LIMITED;
    boolean nextIsBt2020 = false;
    if (colorInfo != null) {
      if (colorInfo.colorTransfer == C.COLOR_TRANSFER_ST2084) {
        nextTransferMode = TRANSFER_PQ;
      } else if (colorInfo.colorTransfer == C.COLOR_TRANSFER_HLG) {
        nextTransferMode = TRANSFER_HLG;
      }
      if (colorInfo.colorRange == C.COLOR_RANGE_FULL) {
        nextColorRange = RANGE_FULL;
      }
      // HDR10/HLG 缺省色域按 BT.2020 处理，除非流明确声明非 BT.2020。
      nextIsBt2020 =
          colorInfo.colorSpace == C.COLOR_SPACE_BT2020
              || (nextTransferMode != TRANSFER_SDR && colorInfo.colorSpace == Format.NO_VALUE);
    }
    final int resolvedTransfer = nextTransferMode;
    final int resolvedRange = nextColorRange;
    final boolean resolvedBt2020 = nextIsBt2020;
    glHandler.post(() -> setColorInfoOnThread(resolvedTransfer, resolvedRange, resolvedBt2020));
  }

  private void setColorInfoOnThread(int nextTransferMode, int nextColorRange, boolean nextIsBt2020) {
    if (released) {
      return;
    }
    boolean changed =
        transferMode != nextTransferMode
            || colorRange != nextColorRange
            || isBt2020 != nextIsBt2020;
    transferMode = nextTransferMode;
    colorRange = nextColorRange;
    isBt2020 = nextIsBt2020;
    if (changed
        && hasFrame
        && outputEglSurface != EGL14.EGL_NO_SURFACE
        && outputWidth > 0
        && outputHeight > 0
        && eglDisplay != EGL14.EGL_NO_DISPLAY
        && eglContext != EGL14.EGL_NO_CONTEXT) {
      if (EGL14.eglMakeCurrent(eglDisplay, outputEglSurface, outputEglSurface, eglContext)) {
        renderCurrentFrameOnThread();
      }
    }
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
    ShaderProgram activeProgram = sdrProgram;
    if (transferMode != TRANSFER_SDR) {
      ShaderProgram compiledHdr = ensureHdrProgramOnThread();
      if (compiledHdr != null) {
        activeProgram = compiledHdr;
      }
    }
    if (activeProgram == null) {
      return;
    }

    GLES20.glViewport(0, 0, outputWidth, outputHeight);
    GLES20.glClearColor(0f, 0f, 0f, 1f);
    GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT);

    GLES20.glUseProgram(activeProgram.programId);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
    GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTextureId);
    GLES20.glUniform1i(activeProgram.textureUniformLoc, 0);
    GLES20.glUniformMatrix4fv(activeProgram.texMatrixUniformLoc, 1, false, texMatrix, 0);
    if (activeProgram.transferModeUniformLoc >= 0) {
      GLES20.glUniform1i(activeProgram.transferModeUniformLoc, transferMode);
    }
    if (activeProgram.colorRangeUniformLoc >= 0) {
      GLES20.glUniform1i(activeProgram.colorRangeUniformLoc, colorRange);
    }
    if (activeProgram.isBt2020UniformLoc >= 0) {
      GLES20.glUniform1i(activeProgram.isBt2020UniformLoc, isBt2020 ? 1 : 0);
    }

    vertexBuffer.position(0);
    GLES20.glEnableVertexAttribArray(activeProgram.positionAttrLoc);
    GLES20.glVertexAttribPointer(
        activeProgram.positionAttrLoc, 2, GLES20.GL_FLOAT, false, VERTEX_STRIDE_BYTES, vertexBuffer);

    vertexBuffer.position(2);
    GLES20.glEnableVertexAttribArray(activeProgram.texCoordAttrLoc);
    GLES20.glVertexAttribPointer(
        activeProgram.texCoordAttrLoc, 2, GLES20.GL_FLOAT, false, VERTEX_STRIDE_BYTES, vertexBuffer);

    GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4);

    GLES20.glDisableVertexAttribArray(activeProgram.positionAttrLoc);
    GLES20.glDisableVertexAttribArray(activeProgram.texCoordAttrLoc);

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
      if (hdrProgram != null) {
        GLES20.glDeleteProgram(hdrProgram.programId);
        hdrProgram = null;
      }
      if (sdrProgram != null) {
        GLES20.glDeleteProgram(sdrProgram.programId);
        sdrProgram = null;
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
