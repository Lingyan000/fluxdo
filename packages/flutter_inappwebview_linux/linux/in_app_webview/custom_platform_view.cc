#include "custom_platform_view.h"

#include <gdk/gdk.h>

#include <cstring>
#include <exception>
#include <memory>
#include <mutex>
#include <vector>

#include "../utils/flutter.h"
#include "../utils/log.h"
#include "inappwebview_egl_texture.h"
#include "inappwebview_texture.h"

namespace flutter_inappwebview_plugin {

namespace {

// Per-Engine（按 FlTextureRegistrar 隔离）外部纹理弱引用复用池：
// 1. 池内只保存 GWeakRef（零额外强引用！）：纹理归池并释放 CustomPlatformView 强引用后，
//    仅由 FlTextureRegistrar 内部表持有唯一强引用（refcount == 1）；
// 2. 在 fl_engine_dispose() 中顺序为：Shutdown(停光栅线程) -> fl_texture_registrar_shutdown()
//    -> g_clear_object(&opengl_manager) -> g_clear_object(&texture_registrar)。
//    因为池子不持有强引用，所有池中纹理会在 fl_texture_registrar_shutdown() 时（光栅已停且
//    opengl_manager 仍有效）精确归零析构，绝不晚于 opengl_manager 释放！
// 3. 归池与取出复用时均调用 fl_texture_registrar_mark_texture_frame_available 强制清空
//    EmbedderExternalTextureGL::last_image_，彻底杜绝上一页面旧画面闪现。
constexpr const char* kEngineTexturePoolDataKey = "fluxdo_inappwebview_texture_pool";

struct WeakTextureSlot {
  GWeakRef ref;

  explicit WeakTextureSlot(gpointer obj) { g_weak_ref_init(&ref, obj); }
  ~WeakTextureSlot() { g_weak_ref_clear(&ref); }

  WeakTextureSlot(const WeakTextureSlot&) = delete;
  WeakTextureSlot& operator=(const WeakTextureSlot&) = delete;
};

struct EngineTexturePool {
  std::mutex mutex;
  std::vector<std::unique_ptr<WeakTextureSlot>> idle_egl_textures;
  std::vector<std::unique_ptr<WeakTextureSlot>> idle_pixel_textures;
};

void DestroyEngineTexturePool(gpointer data) {
  auto* pool = static_cast<EngineTexturePool*>(data);
  if (pool == nullptr) {
    return;
  }
  {
    std::lock_guard<std::mutex> lock(pool->mutex);
    pool->idle_egl_textures.clear();
    pool->idle_pixel_textures.clear();
  }
  delete pool;
}

EngineTexturePool* GetOrCreateEngineTexturePool(FlTextureRegistrar* registrar) {
  if (registrar == nullptr) {
    return nullptr;
  }
  auto* pool = static_cast<EngineTexturePool*>(
      g_object_get_data(G_OBJECT(registrar), kEngineTexturePoolDataKey));
  if (pool == nullptr) {
    pool = new EngineTexturePool();
    // 池内仅存 GWeakRef，既不持有 FlTextureRegistrar 引用，也不延长已注册纹理超过 registrar_shutdown
    g_object_set_data_full(G_OBJECT(registrar), kEngineTexturePoolDataKey, pool,
                           DestroyEngineTexturePool);
  }
  return pool;
}

InAppWebViewEGLTexture* PopIdleEglTexture(FlTextureRegistrar* registrar) {
  auto* pool = GetOrCreateEngineTexturePool(registrar);
  if (pool == nullptr) {
    return nullptr;
  }
  std::lock_guard<std::mutex> lock(pool->mutex);
  while (!pool->idle_egl_textures.empty()) {
    auto slot = std::move(pool->idle_egl_textures.back());
    pool->idle_egl_textures.pop_back();
    if (!slot) {
      continue;
    }
    gpointer obj = g_weak_ref_get(&slot->ref);
    if (obj != nullptr) {
      return INAPPWEBVIEW_EGL_TEXTURE(obj);
    }
  }
  return nullptr;
}

void PushIdleEglTexture(FlTextureRegistrar* registrar, InAppWebViewEGLTexture* tex) {
  if (tex == nullptr || registrar == nullptr) {
    return;
  }
  auto* pool = GetOrCreateEngineTexturePool(registrar);
  if (pool == nullptr) {
    return;
  }
  auto slot = std::make_unique<WeakTextureSlot>(tex);
  std::lock_guard<std::mutex> lock(pool->mutex);
  pool->idle_egl_textures.push_back(std::move(slot));
}

InAppWebViewTexture* PopIdlePixelTexture(FlTextureRegistrar* registrar) {
  auto* pool = GetOrCreateEngineTexturePool(registrar);
  if (pool == nullptr) {
    return nullptr;
  }
  std::lock_guard<std::mutex> lock(pool->mutex);
  while (!pool->idle_pixel_textures.empty()) {
    auto slot = std::move(pool->idle_pixel_textures.back());
    pool->idle_pixel_textures.pop_back();
    if (!slot) {
      continue;
    }
    gpointer obj = g_weak_ref_get(&slot->ref);
    if (obj != nullptr) {
      return INAPPWEBVIEW_TEXTURE(obj);
    }
  }
  return nullptr;
}

void PushIdlePixelTexture(FlTextureRegistrar* registrar, InAppWebViewTexture* tex) {
  if (tex == nullptr || registrar == nullptr) {
    return;
  }
  auto* pool = GetOrCreateEngineTexturePool(registrar);
  if (pool == nullptr) {
    return;
  }
  auto slot = std::make_unique<WeakTextureSlot>(tex);
  std::lock_guard<std::mutex> lock(pool->mutex);
  pool->idle_pixel_textures.push_back(std::move(slot));
}

// Check if GL textures should be used (enabled by default, can be disabled)
// Disable with FLUTTER_INAPPWEBVIEW_LINUX_DISABLE_GL=1 to force software rendering.
bool UseGLTextureEnvOverride() {
  if (g_getenv("FLUTTER_INAPPWEBVIEW_LINUX_DISABLE_GL") != nullptr) {
    return false;
  }
  return true;
}

// Check if OpenGL is actually available in the current GDK backend
bool IsOpenGLAvailable() {
  static bool checked = false;
  static bool available = false;

  if (checked) {
    return available;
  }
  checked = true;

  GdkDisplay* display = gdk_display_get_default();
  if (display == nullptr) {
    debugLog("CustomPlatformView: No GDK display available");
    return false;
  }

  // Try to create a temporary window to test GL support
  GdkWindowAttr attrs;
  memset(&attrs, 0, sizeof(attrs));
  attrs.width = 1;
  attrs.height = 1;
  attrs.wclass = GDK_INPUT_OUTPUT;
  attrs.window_type = GDK_WINDOW_TOPLEVEL;

  GdkWindow* test_window = gdk_window_new(nullptr, &attrs, 0);
  if (test_window == nullptr) {
    debugLog("CustomPlatformView: Failed to create test window for GL check");
    return false;
  }

  GError* error = nullptr;
  GdkGLContext* gl_context = gdk_window_create_gl_context(test_window, &error);

  if (gl_context != nullptr) {
    available = true;
    g_object_unref(gl_context);
    debugLog("CustomPlatformView: OpenGL is available");
  } else {
    debugLog(std::string("CustomPlatformView: OpenGL not available: ") +
             (error ? error->message : "unknown error"));
    if (error) {
      g_error_free(error);
    }
  }

  gdk_window_destroy(test_window);

  return available;
}

bool UseGLTexture() {
  if (!UseGLTextureEnvOverride()) {
    return false;
  }
  return IsOpenGLAvailable();
}
}  // namespace

CustomPlatformView::CustomPlatformView(FlBinaryMessenger* messenger,
                                       FlTextureRegistrar* texture_registrar,
                                       std::shared_ptr<WebViewType> webview)
    : messenger_(messenger),
      webview_(std::move(webview)),
      texture_registrar_(texture_registrar) {}

bool CustomPlatformView::Initialize() {
  if (is_valid_) {
    return true;
  }

  if (messenger_ == nullptr) {
    errorLog("CustomPlatformView: messenger is null");
    return false;
  }

  if (texture_registrar_ == nullptr) {
    errorLog("CustomPlatformView: texture_registrar is null");
    return false;
  }

  if (webview_ == nullptr) {
    errorLog("CustomPlatformView: webview is null");
    return false;
  }

  try {
    // 1. 优先从挂在当前 engine FlTextureRegistrar 上的弱引用复用池取出已注册同类纹理；
    // 池空时再新建并注册（g_weak_ref_get 返回已增加 ref 的对象，与新建对象持有计数一致）
    if (UseGLTexture()) {
      InAppWebViewEGLTexture* pooled = PopIdleEglTexture(texture_registrar_);
      if (pooled != nullptr) {
        // 取出复用对象后即刻通知引擎失效可能残留的 last_image_ 缓存，再重绑新视图
        fl_texture_registrar_mark_texture_frame_available(texture_registrar_,
                                                          FL_TEXTURE(pooled));
        inappwebview_egl_texture_reattach(pooled, webview_.get());
        egl_texture_ = pooled;
        texture_ = FL_TEXTURE(pooled);
        texture_registered_ = true;
        debugLog("CustomPlatformView: reused pooled GL texture");
      } else {
        InAppWebViewEGLTexture* created = inappwebview_egl_texture_new(webview_.get());
        if (created != nullptr) {
          if (!fl_texture_registrar_register_texture(texture_registrar_, FL_TEXTURE(created))) {
            errorLog("CustomPlatformView: failed to register GL texture");
            inappwebview_egl_texture_retire(created);
            g_object_unref(created);
            return false;
          }
          egl_texture_ = created;
          texture_ = FL_TEXTURE(created);
          texture_registered_ = true;
          debugLog("CustomPlatformView: using newly registered GL texture (hardware accelerated)");
        }
      }
    } else {
      InAppWebViewTexture* pooled = PopIdlePixelTexture(texture_registrar_);
      if (pooled != nullptr) {
        // 取出复用对象后即刻通知引擎失效可能残留的 last_image_ 缓存，再重绑新视图
        fl_texture_registrar_mark_texture_frame_available(texture_registrar_,
                                                          FL_TEXTURE(pooled));
        inappwebview_texture_reattach(pooled, webview_.get());
        pixel_texture_ = pooled;
        texture_ = FL_TEXTURE(pooled);
        texture_registered_ = true;
        debugLog("CustomPlatformView: reused pooled pixel buffer texture");
      } else {
        InAppWebViewTexture* created = inappwebview_texture_new(webview_.get());
        if (created != nullptr) {
          if (!fl_texture_registrar_register_texture(texture_registrar_, FL_TEXTURE(created))) {
            errorLog("CustomPlatformView: failed to register pixel buffer texture");
            inappwebview_texture_retire(created);
            g_object_unref(created);
            return false;
          }
          pixel_texture_ = created;
          texture_ = FL_TEXTURE(created);
          texture_registered_ = true;
          debugLog("CustomPlatformView: using newly registered pixel buffer texture (software)");
        }
      }
    }

    if (texture_ == nullptr) {
      errorLog("CustomPlatformView: failed to acquire texture");
      Cleanup();
      return false;
    }

    const int64_t tid = fl_texture_get_id(texture_);
    if (tid < 0) {
      errorLog("CustomPlatformView: acquired texture has invalid id");
      Cleanup();
      return false;
    }

    // 2. 创建并安装 method/event channel（立即赋给成员，确保后续任一步抛异常时 Cleanup 可精确撤销 handler）
    std::string method_channel_name =
        "com.pichillilorenzo/custom_platform_view_" + std::to_string(tid);
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    method_channel_ =
        fl_method_channel_new(messenger_, method_channel_name.c_str(), FL_METHOD_CODEC(codec));
    if (method_channel_ == nullptr) {
      errorLog("CustomPlatformView: failed to create method channel");
      Cleanup();
      return false;
    }

    std::string event_channel_name =
        "com.pichillilorenzo/custom_platform_view_" + std::to_string(tid) + "_events";
    g_autoptr(FlStandardMethodCodec) event_codec = fl_standard_method_codec_new();
    event_channel_ =
        fl_event_channel_new(messenger_, event_channel_name.c_str(), FL_METHOD_CODEC(event_codec));
    if (event_channel_ == nullptr) {
      errorLog("CustomPlatformView: failed to create event channel");
      Cleanup();
      return false;
    }

    fl_method_channel_set_method_call_handler(method_channel_, HandleMethodCall, this, nullptr);
    fl_event_channel_set_stream_handlers(event_channel_, OnListen, OnCancel, this, nullptr);

    if (egl_texture_ != nullptr) {
      // Zero-copy EGL mode skips CPU pixel readback on legacy FDO backend
      webview_->SetSkipPixelReadback(true);
    }

    // 3. 挂载帧与光标回调（SetOnFrameAvailable 内部先完成堆分配再存回调；
    // 紧接设置 callbacks_attached_ 确保后续任意步骤抛异常时 Cleanup 必能解绑）
    webview_->SetOnFrameAvailable([this]() {
      if (webview_ != nullptr) {
        if (egl_texture_ != nullptr) {
          // 同步当前借用 EGLImage 引用（导入失败或像素复制路径下传 nullptr 以立即摘除旧借用帧）
          uint32_t width = 0;
          uint32_t height = 0;
          void* egl_image = webview_->GetCurrentEglImage(&width, &height);
          inappwebview_egl_texture_set_egl_image(egl_texture_, egl_image, width, height);
        } else if (pixel_texture_ != nullptr) {
          // 软件像素纹理：在生产侧仅写入 staging_buffer_，光栅线程独占 upload_buffer_
          inappwebview_texture_update_from_webview(pixel_texture_);
        }
      }
      MarkTextureFrameAvailable();
    });
    callbacks_attached_ = true;

    webview_->SetOnCursorChanged(
        [this](const std::string& cursor_name) { EmitCursorChanged(cursor_name); });

    // 4. 最后绑定 WebView 主通道与查找通道（AttachChannel 内部自带分段失败回滚）；
    // 此步之后无抛异常操作，保证任何初始化失败均不会在认领的 WebView 上残留半安装通道。
    webview_->AttachChannel(messenger_, tid);

    // 5. 返回 textureId 给 Dart 前再次确保向光栅 FIFO 队列投递新帧通知，清空 last_image_ 缓存。
    fl_texture_registrar_mark_texture_frame_available(texture_registrar_, texture_);

    texture_id_ = tid;
    is_valid_ = true;
    return true;
  } catch (const std::exception& e) {
    g_warning("CustomPlatformView::Initialize failed: %s",
              e.what() != nullptr ? e.what() : "unknown");
    Cleanup();
    return false;
  } catch (...) {
    g_warning("CustomPlatformView::Initialize failed: unknown exception");
    Cleanup();
    return false;
  }
}

void CustomPlatformView::Cleanup() {
  // 1. 仅当本实例实际安装了回调时才停止帧/光标生产回调，避免初始化失败的 wrapper 误清旧回调
  if (callbacks_attached_ && webview_ != nullptr) {
    webview_->SetOnFrameAvailable(nullptr);
    webview_->SetOnCursorChanged(nullptr);
    callbacks_attached_ = false;
  }

  if (method_channel_ != nullptr) {
    fl_method_channel_set_method_call_handler(method_channel_, nullptr, nullptr, nullptr);
    g_object_unref(method_channel_);
    method_channel_ = nullptr;
  }

  if (event_channel_ != nullptr) {
    fl_event_channel_set_stream_handlers(event_channel_, nullptr, nullptr, nullptr, nullptr);
    g_object_unref(event_channel_);
    event_channel_ = nullptr;
  }

  // 2. 退役纹理、强制清空 Engine 缓存旧图、以 GWeakRef 登记回池并释放本实例强引用：
  // 归池后仅由 FlTextureRegistrar 持有唯一强引用（refcount == 1），在 fl_engine_dispose()
  // 调用 fl_texture_registrar_shutdown()（光栅已停且 opengl_manager 仍存活）时精确归零析构。
  if (egl_texture_ != nullptr) {
    inappwebview_egl_texture_retire(egl_texture_);
    InAppWebViewEGLTexture* returningEgl = egl_texture_;
    egl_texture_ = nullptr;
    texture_ = nullptr;
    if (texture_registered_ && texture_registrar_ != nullptr) {
      fl_texture_registrar_mark_texture_frame_available(texture_registrar_,
                                                        FL_TEXTURE(returningEgl));
      try {
        PushIdleEglTexture(texture_registrar_, returningEgl);
      } catch (...) {
      }
    }
    g_object_unref(returningEgl);
  } else if (pixel_texture_ != nullptr) {
    inappwebview_texture_retire(pixel_texture_);
    InAppWebViewTexture* returningPixel = pixel_texture_;
    pixel_texture_ = nullptr;
    texture_ = nullptr;
    if (texture_registered_ && texture_registrar_ != nullptr) {
      fl_texture_registrar_mark_texture_frame_available(texture_registrar_,
                                                        FL_TEXTURE(returningPixel));
      try {
        PushIdlePixelTexture(texture_registrar_, returningPixel);
      } catch (...) {
      }
    }
    g_object_unref(returningPixel);
  }

  texture_registered_ = false;
  texture_id_ = -1;
  is_valid_ = false;
}

CustomPlatformView::~CustomPlatformView() {
  debugLog("dealloc CustomPlatformView");
  Cleanup();
}

void CustomPlatformView::MarkTextureFrameAvailable() {
  if (texture_registrar_ != nullptr && texture_ != nullptr) {
    fl_texture_registrar_mark_texture_frame_available(texture_registrar_, texture_);
  }
}

void CustomPlatformView::HandleMethodCall(FlMethodChannel* channel, FlMethodCall* method_call,
                                          gpointer user_data) {
  auto* self = static_cast<CustomPlatformView*>(user_data);
  self->HandleMethodCallImpl(method_call);
}

void CustomPlatformView::HandleMethodCallImpl(FlMethodCall* method_call) {
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  // setSize: [double width, double height, double scaleFactor]
  if (strcmp(method, "setSize") == 0) {
    if (fl_value_get_type(args) == FL_VALUE_TYPE_LIST && fl_value_get_length(args) >= 2) {
      FlValue* width_value = fl_value_get_list_value(args, 0);
      FlValue* height_value = fl_value_get_list_value(args, 1);
      double width = 0, height = 0;
      double scale_factor = 1.0;

      if (fl_value_get_type(width_value) == FL_VALUE_TYPE_FLOAT) {
        width = fl_value_get_float(width_value);
      } else if (fl_value_get_type(width_value) == FL_VALUE_TYPE_INT) {
        width = static_cast<double>(fl_value_get_int(width_value));
      }

      if (fl_value_get_type(height_value) == FL_VALUE_TYPE_FLOAT) {
        height = fl_value_get_float(height_value);
      } else if (fl_value_get_type(height_value) == FL_VALUE_TYPE_INT) {
        height = static_cast<double>(fl_value_get_int(height_value));
      }

      if (webview_ && width > 0 && height > 0) {
        if (fl_value_get_length(args) >= 3) {
          FlValue* scale_value = fl_value_get_list_value(args, 2);
          if (scale_value != nullptr) {
            if (fl_value_get_type(scale_value) == FL_VALUE_TYPE_FLOAT) {
              scale_factor = fl_value_get_float(scale_value);
            } else if (fl_value_get_type(scale_value) == FL_VALUE_TYPE_INT) {
              scale_factor = static_cast<double>(fl_value_get_int(scale_value));
            }
          }
        }
        webview_->setScaleFactor(scale_factor);
        // IMPORTANT: GTK/WebKit may already apply the monitor scale factor to
        // offscreen rendering. Passing physical pixels here can double-scale
        // the snapshot size. Keep the widget size in logical pixels and use
        // scaleFactor only for input coordinate conversion.
        webview_->setSize(static_cast<int>(width), static_cast<int>(height));
      }
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // setTextureOffset: [double x, double y]
  if (strcmp(method, "setTextureOffset") == 0) {
    if (fl_value_get_type(args) == FL_VALUE_TYPE_LIST && fl_value_get_length(args) >= 2) {
      FlValue* x_value = fl_value_get_list_value(args, 0);
      FlValue* y_value = fl_value_get_list_value(args, 1);
      double x = 0, y = 0;

      if (fl_value_get_type(x_value) == FL_VALUE_TYPE_FLOAT) {
        x = fl_value_get_float(x_value);
      } else if (fl_value_get_type(x_value) == FL_VALUE_TYPE_INT) {
        x = static_cast<double>(fl_value_get_int(x_value));
      }

      if (fl_value_get_type(y_value) == FL_VALUE_TYPE_FLOAT) {
        y = fl_value_get_float(y_value);
      } else if (fl_value_get_type(y_value) == FL_VALUE_TYPE_INT) {
        y = static_cast<double>(fl_value_get_int(y_value));
      }

      if (webview_) {
        webview_->SetTextureOffset(x, y);
      }
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // setCursorPos: [double x, double y]
  if (strcmp(method, "setCursorPos") == 0) {
    if (fl_value_get_type(args) == FL_VALUE_TYPE_LIST && fl_value_get_length(args) >= 2) {
      FlValue* x_value = fl_value_get_list_value(args, 0);
      FlValue* y_value = fl_value_get_list_value(args, 1);
      double x = 0, y = 0;

      if (fl_value_get_type(x_value) == FL_VALUE_TYPE_FLOAT) {
        x = fl_value_get_float(x_value);
      } else if (fl_value_get_type(x_value) == FL_VALUE_TYPE_INT) {
        x = static_cast<double>(fl_value_get_int(x_value));
      }

      if (fl_value_get_type(y_value) == FL_VALUE_TYPE_FLOAT) {
        y = fl_value_get_float(y_value);
      } else if (fl_value_get_type(y_value) == FL_VALUE_TYPE_INT) {
        y = static_cast<double>(fl_value_get_int(y_value));
      }

      if (webview_) {
        webview_->SetCursorPos(x, y);
      }
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // setPointerButton: {"kind": int, "button": int, "clickCount": int}
  if (strcmp(method, "setPointerButton") == 0) {
    if (fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* kind_value = fl_value_lookup_string(args, "kind");
      FlValue* button_value = fl_value_lookup_string(args, "button");
      FlValue* click_count_value = fl_value_lookup_string(args, "clickCount");

      if (kind_value != nullptr && button_value != nullptr) {
        int kind = 0, button = 0, clickCount = 1;

        if (fl_value_get_type(kind_value) == FL_VALUE_TYPE_INT) {
          kind = static_cast<int>(fl_value_get_int(kind_value));
        }
        if (fl_value_get_type(button_value) == FL_VALUE_TYPE_INT) {
          button = static_cast<int>(fl_value_get_int(button_value));
        }
        if (click_count_value != nullptr &&
            fl_value_get_type(click_count_value) == FL_VALUE_TYPE_INT) {
          clickCount = static_cast<int>(fl_value_get_int(click_count_value));
        }

        if (webview_) {
          webview_->SetPointerButton(kind, button, clickCount);
        }
      }
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // setScrollDelta: [double dx, double dy]
  if (strcmp(method, "setScrollDelta") == 0) {
    if (fl_value_get_type(args) == FL_VALUE_TYPE_LIST && fl_value_get_length(args) >= 2) {
      FlValue* dx_value = fl_value_get_list_value(args, 0);
      FlValue* dy_value = fl_value_get_list_value(args, 1);
      double dx = 0, dy = 0;

      if (fl_value_get_type(dx_value) == FL_VALUE_TYPE_FLOAT) {
        dx = fl_value_get_float(dx_value);
      } else if (fl_value_get_type(dx_value) == FL_VALUE_TYPE_INT) {
        dx = static_cast<double>(fl_value_get_int(dx_value));
      }

      if (fl_value_get_type(dy_value) == FL_VALUE_TYPE_FLOAT) {
        dy = fl_value_get_float(dy_value);
      } else if (fl_value_get_type(dy_value) == FL_VALUE_TYPE_INT) {
        dy = static_cast<double>(fl_value_get_int(dy_value));
      }

      if (webview_) {
        webview_->SetScrollDelta(dx, dy);
      }
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // sendKeyEvent: {"type": int, "keyCode": int64, "scanCode": int, "modifiers": int, "characters":
  // string}
  if (strcmp(method, "sendKeyEvent") == 0) {
    if (fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* type_value = fl_value_lookup_string(args, "type");
      FlValue* keyCode_value = fl_value_lookup_string(args, "keyCode");
      FlValue* scanCode_value = fl_value_lookup_string(args, "scanCode");
      FlValue* modifiers_value = fl_value_lookup_string(args, "modifiers");
      FlValue* characters_value = fl_value_lookup_string(args, "characters");

      int type = 0, scanCode = 0, modifiers = 0;
      int64_t keyCode = 0;
      std::string characters;

      if (type_value != nullptr && fl_value_get_type(type_value) == FL_VALUE_TYPE_INT) {
        type = static_cast<int>(fl_value_get_int(type_value));
      }
      if (keyCode_value != nullptr && fl_value_get_type(keyCode_value) == FL_VALUE_TYPE_INT) {
        keyCode = fl_value_get_int(keyCode_value);
      }
      if (scanCode_value != nullptr && fl_value_get_type(scanCode_value) == FL_VALUE_TYPE_INT) {
        scanCode = static_cast<int>(fl_value_get_int(scanCode_value));
      }
      if (modifiers_value != nullptr && fl_value_get_type(modifiers_value) == FL_VALUE_TYPE_INT) {
        modifiers = static_cast<int>(fl_value_get_int(modifiers_value));
      }
      if (characters_value != nullptr &&
          fl_value_get_type(characters_value) == FL_VALUE_TYPE_STRING) {
        characters = fl_value_get_string(characters_value);
      }

      if (webview_) {
        webview_->SendKeyEvent(type, keyCode, scanCode, modifiers, characters);
      }
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // sendTouchEvent: {"type": int, "id": int, "x": double, "y": double, "touchPoints": list}
  if (strcmp(method, "sendTouchEvent") == 0) {
    if (fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* type_value = fl_value_lookup_string(args, "type");
      FlValue* id_value = fl_value_lookup_string(args, "id");
      FlValue* x_value = fl_value_lookup_string(args, "x");
      FlValue* y_value = fl_value_lookup_string(args, "y");
      FlValue* touchPoints_value = fl_value_lookup_string(args, "touchPoints");

      int type = 0, id = 0;
      double x = 0, y = 0;
      std::vector<std::tuple<int, double, double, int>> touchPoints;

      if (type_value != nullptr && fl_value_get_type(type_value) == FL_VALUE_TYPE_INT) {
        type = static_cast<int>(fl_value_get_int(type_value));
      }
      if (id_value != nullptr && fl_value_get_type(id_value) == FL_VALUE_TYPE_INT) {
        id = static_cast<int>(fl_value_get_int(id_value));
      }
      if (x_value != nullptr && fl_value_get_type(x_value) == FL_VALUE_TYPE_FLOAT) {
        x = fl_value_get_float(x_value);
      }
      if (y_value != nullptr && fl_value_get_type(y_value) == FL_VALUE_TYPE_FLOAT) {
        y = fl_value_get_float(y_value);
      }

      // Parse touch points list
      if (touchPoints_value != nullptr &&
          fl_value_get_type(touchPoints_value) == FL_VALUE_TYPE_LIST) {
        size_t len = fl_value_get_length(touchPoints_value);
        for (size_t i = 0; i < len; i++) {
          FlValue* point = fl_value_get_list_value(touchPoints_value, i);
          if (fl_value_get_type(point) == FL_VALUE_TYPE_MAP) {
            int point_id = 0, point_type = 0;
            double point_x = 0, point_y = 0;

            FlValue* pid = fl_value_lookup_string(point, "id");
            FlValue* px = fl_value_lookup_string(point, "x");
            FlValue* py = fl_value_lookup_string(point, "y");
            FlValue* ptype = fl_value_lookup_string(point, "type");

            if (pid && fl_value_get_type(pid) == FL_VALUE_TYPE_INT) {
              point_id = static_cast<int>(fl_value_get_int(pid));
            }
            if (px && fl_value_get_type(px) == FL_VALUE_TYPE_FLOAT) {
              point_x = fl_value_get_float(px);
            }
            if (py && fl_value_get_type(py) == FL_VALUE_TYPE_FLOAT) {
              point_y = fl_value_get_float(py);
            }
            if (ptype && fl_value_get_type(ptype) == FL_VALUE_TYPE_INT) {
              point_type = static_cast<int>(fl_value_get_int(ptype));
            }

            touchPoints.emplace_back(point_id, point_x, point_y, point_type);
          }
        }
      }

      if (webview_) {
        webview_->SendTouchEvent(type, id, x, y, touchPoints);
      }
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // setFocused: bool focused
  if (strcmp(method, "setFocused") == 0) {
    bool focused = false;
    if (fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      focused = fl_value_get_bool(args);
    } else if (fl_value_get_type(args) == FL_VALUE_TYPE_INT) {
      focused = fl_value_get_int(args) != 0;
    }

    if (webview_) {
      webview_->setFocused(focused);
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // setVisible: bool visible
  if (strcmp(method, "setVisible") == 0) {
    bool visible = true;
    if (fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      visible = fl_value_get_bool(args);
    } else if (fl_value_get_type(args) == FL_VALUE_TYPE_INT) {
      visible = fl_value_get_int(args) != 0;
    }

    if (webview_) {
      webview_->setVisible(visible);
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // getActivityState: returns uint32
  if (strcmp(method, "getActivityState") == 0) {
    uint32_t state = 0;
    if (webview_) {
      state = webview_->getActivityState();
    }
    g_autoptr(FlValue) result = fl_value_new_int(static_cast<int64_t>(state));
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }

  // setTargetRefreshRate: int rate
  if (strcmp(method, "setTargetRefreshRate") == 0) {
    uint32_t rate = 0;
    if (fl_value_get_type(args) == FL_VALUE_TYPE_INT) {
      rate = static_cast<uint32_t>(fl_value_get_int(args));
    }

    if (webview_) {
      webview_->setTargetRefreshRate(rate);
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // getTargetRefreshRate: returns uint32
  if (strcmp(method, "getTargetRefreshRate") == 0) {
    uint32_t rate = 0;
    if (webview_) {
      rate = webview_->getTargetRefreshRate();
    }
    g_autoptr(FlValue) result = fl_value_new_int(static_cast<int64_t>(rate));
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }

  // requestEnterFullscreen
  if (strcmp(method, "requestEnterFullscreen") == 0) {
    if (webview_) {
      webview_->requestEnterFullscreen();
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // requestExitFullscreen
  if (strcmp(method, "requestExitFullscreen") == 0) {
    if (webview_) {
      webview_->requestExitFullscreen();
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  // isInFullscreen: returns bool
  if (strcmp(method, "isInFullscreen") == 0) {
    bool fullscreen = false;
    if (webview_) {
      fullscreen = webview_->isInFullscreen();
    }
    g_autoptr(FlValue) result = fl_value_new_bool(fullscreen);
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }

  // requestPointerLock: returns bool
  if (strcmp(method, "requestPointerLock") == 0) {
    bool success = false;
    if (webview_) {
      success = webview_->requestPointerLock();
    }
    g_autoptr(FlValue) result = fl_value_new_bool(success);
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }

  // requestPointerUnlock: returns bool
  if (strcmp(method, "requestPointerUnlock") == 0) {
    bool success = false;
    if (webview_) {
      success = webview_->requestPointerUnlock();
    }
    g_autoptr(FlValue) result = fl_value_new_bool(success);
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }

  fl_method_call_respond_not_implemented(method_call, nullptr);
}

FlMethodErrorResponse* CustomPlatformView::OnListen(FlEventChannel* channel, FlValue* args,
                                                    gpointer user_data) {
  auto* self = static_cast<CustomPlatformView*>(user_data);
  self->event_sink_active_ = true;
  return nullptr;
}

FlMethodErrorResponse* CustomPlatformView::OnCancel(FlEventChannel* channel, FlValue* args,
                                                    gpointer user_data) {
  auto* self = static_cast<CustomPlatformView*>(user_data);
  self->event_sink_active_ = false;
  return nullptr;
}

void CustomPlatformView::EmitCursorChanged(const std::string& cursor_name) {
  if (!event_sink_active_ || event_channel_ == nullptr) {
    return;
  }

  g_autoptr(FlValue) event = to_fl_map({
      {"type", make_fl_value(std::string("cursorChanged"))},
      {"value", make_fl_value(cursor_name)},
  });

  fl_event_channel_send(event_channel_, event, nullptr, nullptr);
}

}  // namespace flutter_inappwebview_plugin
