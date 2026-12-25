#include "surface.h"
#include <epoxy/egl.h>
#include <epoxy/gl.h>
#ifndef HAVE_WPE_PLATFORM
#include <wayland-server.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#endif

namespace flux {
// 只在驱动无法直接提供像素时创建，避免将 WPE 借出的 EGLImage 传到另一线程。
struct EglReader {
  EGLDisplay display;
  EGLContext context = EGL_NO_CONTEXT;
  EGLSurface surface = EGL_NO_SURFACE;
  std::vector<uint8_t> bytes;
  explicit EglReader(EGLDisplay d) : display(d) {
    const EGLint attrs[] = {EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE,
                            EGL_OPENGL_ES2_BIT, EGL_NONE};
    EGLConfig config;
    EGLint count = 0;
    if (!eglChooseConfig(display, attrs, &config, 1, &count) || !count) return;
    const EGLint size[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
    const EGLint version[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    EGLenum api = eglQueryAPI();
    if (!eglBindAPI(EGL_OPENGL_ES_API)) return;
    surface = eglCreatePbufferSurface(display, config, size);
    context = eglCreateContext(display, config, EGL_NO_CONTEXT, version);
    eglBindAPI(api);
  }
  ~EglReader() {
    if (context) eglDestroyContext(display, context);
    if (surface) eglDestroySurface(display, surface);
  }
  bool read(void* handle, int w, int h) {
    if (!context) return false;
    auto old = eglGetCurrentContext();
    auto d = eglGetCurrentDisplay();
    auto draw = eglGetCurrentSurface(EGL_DRAW), read = eglGetCurrentSurface(EGL_READ);
    if (!eglMakeCurrent(display, surface, surface, context)) return false;
    bool ok = false;
    if (epoxy_has_gl_extension("GL_OES_EGL_image")) {
      GLuint tex = 0, fbo = 0;
      glGenTextures(1, &tex);
      glBindTexture(GL_TEXTURE_2D, tex);
      glEGLImageTargetTexture2DOES(GL_TEXTURE_2D, handle);
      glGenFramebuffers(1, &fbo);
      glBindFramebuffer(GL_FRAMEBUFFER, fbo);
      glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
      if (glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE) {
        bytes.resize(static_cast<size_t>(w) * h * 4);
        glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, bytes.data());
        ok = glGetError() == GL_NO_ERROR;
      }
      glDeleteFramebuffers(1, &fbo);
      glDeleteTextures(1, &tex);
    }
    eglMakeCurrent(old ? d : display, draw, read, old);
    return ok;
  }
};

void Surface::image(void* display, void* handle, int w, int h) {
  if (!display || !handle || w < 1 || h < 1 || w > 16384 || h > 16384) return;
  if (!reader_) reader_ = std::make_unique<EglReader>(display);
  if (reader_->read(handle, w, h)) pixels(reader_->bytes.data(), w, h, w * 4, false);
}

Surface::Surface(FlTextureRegistrar* textures) : textures_(textures) {}

#ifdef HAVE_WPE_PLATFORM
bool Surface::create(WebKitWebContext* context,
                     WebKitNetworkSession* session,
                     WebKitWebView* related) {
  if (related) {
    web = WEBKIT_WEB_VIEW(g_object_new(WEBKIT_TYPE_WEB_VIEW, "related-view", related,
                                       "user-content-manager",
                                       webkit_web_view_get_user_content_manager(related), nullptr));
  } else {
    g_autoptr(WPEDisplay) display = wpe_display_headless_new();
    if (!display || !wpe_display_connect(display, nullptr)) return false;
    web = WEBKIT_WEB_VIEW(g_object_new(WEBKIT_TYPE_WEB_VIEW, "display", display, "web-context",
                                       context, "network-session", session, nullptr));
  }
  if (!web) return false;
  view_ = webkit_web_view_get_wpe_view(web);
  if (!view_) return false;
  g_signal_connect(view_, "buffer-rendered",
                   G_CALLBACK(+[](WPEView*, WPEBuffer* buffer, Surface* self) {
                     if (self->texture_ && self->active_) self->render(buffer);
                   }),
                   this);
  resize(800, 600, 1);
  return true;
}

void Surface::render(WPEBuffer* buffer) {
  // 两个导入接口返回的 GBytes 都归 WPE 所有。Headless 会自行归还上一帧。
  int w = wpe_buffer_get_width(buffer), h = wpe_buffer_get_height(buffer);
  bool shm = WPE_IS_BUFFER_SHM(buffer);
  auto* bytes = shm ? wpe_buffer_shm_get_data(WPE_BUFFER_SHM(buffer))
                    : wpe_buffer_import_to_pixels(buffer, nullptr);
  if (bytes) {
    int stride = shm ? static_cast<int>(wpe_buffer_shm_get_stride(WPE_BUFFER_SHM(buffer))) : w * 4;
    gsize size = 0;
    auto* src = static_cast<const uint8_t*>(g_bytes_get_data(bytes, &size));
    if (h > 0 && w > 0 && stride >= w * 4 && size >= static_cast<size_t>(h - 1) * stride + w * 4)
      pixels(src, w, h, stride, true);
  } else if (!shm) {
    image(wpe_display_get_egl_display(wpe_view_get_display(view_), nullptr),
          wpe_buffer_import_to_egl_image(buffer, nullptr), w, h);
  }
}
#else
namespace {
EGLDisplay initialize() {
  if (!wpe_loader_init("libWPEBackend-fdo-1.0.so.1") &&
      !wpe_loader_get_loaded_implementation_library_name())
    return EGL_NO_DISPLAY;
  auto* gdk = gdk_display_get_default();
  EGLNativeDisplayType native = EGL_DEFAULT_DISPLAY;
#ifdef GDK_WINDOWING_WAYLAND
  if (gdk && GDK_IS_WAYLAND_DISPLAY(gdk))
    native = reinterpret_cast<EGLNativeDisplayType>(gdk_wayland_display_get_wl_display(gdk));
#endif
#ifdef GDK_WINDOWING_X11
  if (gdk && GDK_IS_X11_DISPLAY(gdk))
    native = reinterpret_cast<EGLNativeDisplayType>(gdk_x11_display_get_xdisplay(gdk));
#endif
  auto display = eglGetDisplay(native);
  if (!display || !eglInitialize(display, nullptr, nullptr) ||
      !wpe_fdo_initialize_for_egl_display(display))
    return EGL_NO_DISPLAY;
  return display;
}
}  // namespace

// WebKit 可以在最后一次异步求值结束后才销毁后端。期间继续归还帧，不再访问页面。
struct Surface::Export {
  Surface* owner;
  wpe_view_backend_exportable_fdo* handle;
  EGLDisplay display;
};

bool Surface::create(WebKitWebContext* context,
                     WebKitNetworkSession* session,
                     WebKitWebView* related) {
  static auto display = initialize();
  if (!display) return false;
  static const wpe_view_backend_exportable_fdo_egl_client client = {
      nullptr,
      [](void* p, wpe_fdo_egl_exported_image* image) {
        auto* backend = static_cast<Export*>(p);
        if (backend->owner) backend->owner->render(image);
        wpe_view_backend_exportable_fdo_egl_dispatch_release_exported_image(backend->handle, image);
        wpe_view_backend_exportable_fdo_dispatch_frame_complete(backend->handle);
      },
      [](void* p, wpe_fdo_shm_exported_buffer* buffer) {
        auto* backend = static_cast<Export*>(p);
        if (backend->owner) backend->owner->render(buffer);
        wpe_view_backend_exportable_fdo_egl_dispatch_release_shm_exported_buffer(backend->handle,
                                                                                 buffer);
        wpe_view_backend_exportable_fdo_dispatch_frame_complete(backend->handle);
      },
      nullptr, nullptr};
  backend_ = new Export{this, nullptr, display};
  backend_->handle = wpe_view_backend_exportable_fdo_egl_create(&client, backend_, 800, 600);
  if (!backend_->handle) {
    delete backend_;
    backend_ = nullptr;
    return false;
  }
  view_ = wpe_view_backend_exportable_fdo_get_view_backend(backend_->handle);
  auto* backend = webkit_web_view_backend_new(
      view_,
      [](gpointer p) {
        auto* backend = static_cast<Export*>(p);
        wpe_view_backend_exportable_fdo_destroy(backend->handle);
        delete backend;
      },
      backend_);
  web = WEBKIT_WEB_VIEW(
      g_object_new(WEBKIT_TYPE_WEB_VIEW, "backend", backend, "related-view", related,
                   "network-session", session, "web-context", context, "user-content-manager",
                   related ? webkit_web_view_get_user_content_manager(related) : nullptr, nullptr));
  if (!web) return false;
  resize(800, 600, 1);
  return true;
}

void Surface::render(wpe_fdo_egl_exported_image* frame) {
  if (!texture_ || !active_) return;
  image(backend_->display, wpe_fdo_egl_exported_image_get_egl_image(frame),
        wpe_fdo_egl_exported_image_get_width(frame), wpe_fdo_egl_exported_image_get_height(frame));
}

void Surface::render(wpe_fdo_shm_exported_buffer* buffer) {
  if (!texture_ || !active_) return;
  auto* shm = wpe_fdo_shm_exported_buffer_get_shm_buffer(buffer);
  if (!shm) return;
  wl_shm_buffer_begin_access(shm);
  pixels(static_cast<const uint8_t*>(wl_shm_buffer_get_data(shm)), wl_shm_buffer_get_width(shm),
         wl_shm_buffer_get_height(shm), wl_shm_buffer_get_stride(shm), true);
  wl_shm_buffer_end_access(shm);
}
#endif

void Surface::resize(int width, int height, double scale) {
  if (width_ == width && height_ == height && scale_ == scale) return;
#ifdef HAVE_WPE_PLATFORM
  auto* top = wpe_view_get_toplevel(view_);
  if (!top) return;
  if (scale_ != scale) wpe_toplevel_scale_changed(top, scale);
  wpe_toplevel_resize(top, width, height);
#else
  wpe_view_backend_dispatch_set_device_scale_factor(view_, scale);
  wpe_view_backend_dispatch_set_size(view_, std::lround(width * scale),
                                     std::lround(height * scale));
#endif
  width_ = width;
  height_ = height;
  scale_ = scale;
}

void Surface::active(bool visible) {
  if (visible == active_ || !view_) return;
  active_ = visible;
  if (!visible) buttons_ = 0;
#ifdef HAVE_WPE_PLATFORM
  if (visible)
    wpe_view_map(view_);
  else {
    wpe_view_focus_out(view_);
    wpe_view_unmap(view_);
  }
#else
  auto state = wpe_view_activity_state_visible | wpe_view_activity_state_in_window;
  if (visible)
    wpe_view_backend_add_activity_state(view_, state);
  else {
    touches_.clear();
    wpe_view_backend_remove_activity_state(view_, state | wpe_view_activity_state_focused);
  }
#endif
}

Surface::~Surface() {
#ifdef HAVE_WPE_PLATFORM
  if (view_) g_signal_handlers_disconnect_by_data(view_, this);
#else
  if (backend_) backend_->owner = nullptr;
#endif
  active(false);
  detach();
  reader_.reset();
  g_clear_object(&web);
}
}  // namespace flux
