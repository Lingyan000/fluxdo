#include "surface.h"
#include <epoxy/gl.h>
#include <mutex>

namespace flux {
namespace {
// Flutter 的 Linux 纹理查询返回借用指针，注销与渲染线程可能并发。
// 每个引擎复用空槽，数量只跟同时显示的页面数有关，槽内不持有页面。
struct Frame {
  std::mutex lock;
  GdkPixbuf* pixels = nullptr;
  bool used = false, dirty = true;
  GLuint name = 0;
  int width = 0, height = 0;
  ~Frame() { g_clear_object(&pixels); }
};
struct FluxTexture {
  FlTextureGL parent;
  Frame* frame;
};
struct FluxTextureClass {
  FlTextureGLClass parent;
};
G_DEFINE_TYPE(FluxTexture, flux_texture, fl_texture_gl_get_type())

Frame& frame(FlTexture* texture) {
  return *reinterpret_cast<FluxTexture*>(texture)->frame;
}
void flux_texture_init(FluxTexture* texture) {
  texture->frame = new Frame();
}
void flux_texture_class_init(FluxTextureClass* klass) {
  G_OBJECT_CLASS(klass)->finalize = [](GObject* object) {
    delete reinterpret_cast<FluxTexture*>(object)->frame;
    G_OBJECT_CLASS(flux_texture_parent_class)->finalize(object);
  };
  FL_TEXTURE_GL_CLASS(klass)->populate = [](FlTextureGL* texture, uint32_t* target, uint32_t* name,
                                            uint32_t* width, uint32_t* height,
                                            GError**) -> gboolean {
    auto& f = frame(FL_TEXTURE(texture));
    std::lock_guard<std::mutex> guard(f.lock);
    if (f.dirty) {
      GLint previous = 0;
      glGetIntegerv(GL_TEXTURE_BINDING_2D, &previous);
      if (!f.name) glGenTextures(1, &f.name);
      glBindTexture(GL_TEXTURE_2D, f.name);
      uint32_t clear = 0;
      int w = f.pixels ? gdk_pixbuf_get_width(f.pixels) : 1;
      int h = f.pixels ? gdk_pixbuf_get_height(f.pixels) : 1;
      const void* data = f.pixels ? static_cast<void*>(gdk_pixbuf_get_pixels(f.pixels)) : &clear;
      if (w != f.width || h != f.height) {
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, data);
        f.width = w;
        f.height = h;
      } else {
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, data);
      }
      glBindTexture(GL_TEXTURE_2D, previous);
      f.dirty = false;
    }
    *target = GL_TEXTURE_2D;
    *name = f.name;
    *width = f.width;
    *height = f.height;
    return TRUE;
  };
}

// 截图只在主线程取得快照，缩放和编码不占用网页或 Flutter 的主循环。
void encode(GTask* task, gpointer source, gpointer data, GCancellable*) {
  auto* image = GDK_PIXBUF(data);
  auto args = fl_method_call_get_args(FL_METHOD_CALL(source));
  int width = gdk_pixbuf_get_width(image), height = gdk_pixbuf_get_height(image);
  int target = std::lround(number(args, "snapshotWidth"));
  g_autoptr(GdkPixbuf) scaled = nullptr;
  if (target > 0 && target != width) {
    int rows =
        std::max(1, static_cast<int>(std::lround(height * static_cast<double>(target) / width)));
    if (target > 16384 || rows > 16384) return g_task_return_pointer(task, nullptr, nullptr);
    scaled = gdk_pixbuf_scale_simple(image, target, rows, GDK_INTERP_BILINEAR);
    if (!scaled) return g_task_return_pointer(task, nullptr, nullptr);
    image = scaled;
  }
  bool jpeg = flag(args, "jpeg");
  auto quality = std::to_string(integer(get(args, "quality")));
  char* bytes = nullptr;
  gsize length = 0;
  if (!gdk_pixbuf_save_to_buffer(image, &bytes, &length, jpeg ? "jpeg" : "png", nullptr,
                                 jpeg ? "quality" : "compression", jpeg ? quality.c_str() : "2",
                                 nullptr))
    return g_task_return_pointer(task, nullptr, nullptr);
  g_task_return_pointer(task, g_bytes_new_take(bytes, length),
                        [](gpointer p) { g_bytes_unref(static_cast<GBytes*>(p)); });
}
}  // namespace

int64_t Surface::attach() {
  const char* key = "fluxdo-webview-textures";
  auto* pool = static_cast<GPtrArray*>(g_object_get_data(G_OBJECT(textures_), key));
  if (!pool) {
    pool = g_ptr_array_new_with_free_func(g_object_unref);
    g_object_set_data_full(G_OBJECT(textures_), key, pool,
                           [](gpointer p) { g_ptr_array_unref(static_cast<GPtrArray*>(p)); });
  }
  for (guint i = 0; i < pool->len; ++i) {
    auto* slot = FL_TEXTURE(g_ptr_array_index(pool, i));
    if (!frame(slot).used) {
      texture_ = slot;
      break;
    }
  }
  if (!texture_) {
    auto* slot = FL_TEXTURE(g_object_new(flux_texture_get_type(), nullptr));
    if (!fl_texture_registrar_register_texture(textures_, slot)) {
      g_object_unref(slot);
      return -1;
    }
    g_ptr_array_add(pool, slot);
    texture_ = slot;
  }
  frame(texture_).used = true;
  return fl_texture_get_id(texture_);
}

void Surface::detach() {
  if (!texture_) return;
  auto& f = frame(texture_);
  {
    std::lock_guard<std::mutex> guard(f.lock);
    g_clear_object(&f.pixels);
    f.dirty = true;
    f.used = false;
  }
  available();
  texture_ = nullptr;
}

void Surface::available() {
  ++revision_;
  fl_texture_registrar_mark_texture_frame_available(textures_, texture_);
}

void Surface::pixels(const uint8_t* data, int width, int height, int stride, bool bgra) {
  if (!texture_ || !data || width <= 0 || height <= 0 || width > 16384 || height > 16384 ||
      stride < width * 4)
    return;
  auto& f = frame(texture_);
  {
    std::lock_guard<std::mutex> guard(f.lock);
    if (!f.pixels || gdk_pixbuf_get_width(f.pixels) != width ||
        gdk_pixbuf_get_height(f.pixels) != height) {
      g_clear_object(&f.pixels);
      f.pixels = gdk_pixbuf_new(GDK_COLORSPACE_RGB, TRUE, 8, width, height);
      if (!f.pixels) return;
    }
    auto* dest = gdk_pixbuf_get_pixels(f.pixels);
    int row = gdk_pixbuf_get_rowstride(f.pixels);
    for (int y = 0; y < height; ++y, data += stride, dest += row) {
      if (!bgra) {
        memcpy(dest, data, width * 4);
        continue;
      }
      // 在拷贝至自有缓冲的同一次遍历中交换红蓝通道，保留预乘透明度。
      for (int x = 0; x < width * 4; x += 4) {
        dest[x] = data[x + 2];
        dest[x + 1] = data[x + 1];
        dest[x + 2] = data[x];
        dest[x + 3] = data[x + 3];
      }
    }
    f.dirty = true;
  }
  available();
}

void Surface::capture(Value args, Call call) {
  if (!texture_) return success(call);
  auto& f = frame(texture_);
  GdkPixbuf* copy = nullptr;
  {
    std::lock_guard<std::mutex> guard(f.lock);
    if (!f.pixels) return success(call);
    int w = gdk_pixbuf_get_width(f.pixels), h = gdk_pixbuf_get_height(f.pixels);
    auto physical = [&](const char* key) {
      return static_cast<int>(std::lround(number(args, key) * scale_));
    };
    if (get(args, "width")) {
      int x = physical("x"), y = physical("y");
      int right = std::min(w, x + physical("width")), bottom = std::min(h, y + physical("height"));
      x = std::max(0, x);
      y = std::max(0, y);
      if (right <= x || bottom <= y) return success(call);
      g_autoptr(GdkPixbuf) region = gdk_pixbuf_new_subpixbuf(f.pixels, x, y, right - x, bottom - y);
      copy = gdk_pixbuf_copy(region);
    } else
      copy = gdk_pixbuf_copy(f.pixels);
  }
  if (!copy) return success(call);
  g_autoptr(GTask) task = g_task_new(
      call, nullptr,
      [](GObject* source, GAsyncResult* result, gpointer) {
        g_autoptr(GBytes) bytes =
            static_cast<GBytes*>(g_task_propagate_pointer(G_TASK(result), nullptr));
        success(FL_METHOD_CALL(source),
                bytes ? fl_value_new_uint8_list_from_bytes(bytes) : nullptr);
      },
      nullptr);
  g_task_set_task_data(task, copy, g_object_unref);
  g_task_run_in_thread(task, encode);
}
}  // namespace flux
