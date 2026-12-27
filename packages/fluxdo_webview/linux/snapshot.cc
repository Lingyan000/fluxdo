#include "plugin.h"

namespace flux {
namespace {
void encode(GTask* task, gpointer source, gpointer data, GCancellable*) {
  auto* image = GDK_PIXBUF(data);
  auto args = arguments(G_DBUS_METHOD_INVOCATION(source));
  int width = gdk_pixbuf_get_width(image), height = gdk_pixbuf_get_height(image);
  g_autoptr(GdkPixbuf) region = nullptr;
  if (get(args, "width")) {
    // WebKit 快照按网页视口返回，使用实际快照比例，避免分数缩放时重复放大。
    double ratio = static_cast<double>(width) /
                   GPOINTER_TO_INT(g_object_get_data(G_OBJECT(source), "viewport"));
    auto physical = [&](const char* key) {
      return static_cast<int>(std::lround(number(args, key) * ratio));
    };
    int x = physical("x"), y = physical("y");
    int right = std::min(width, x + physical("width"));
    int bottom = std::min(height, y + physical("height"));
    x = std::max(0, x);
    y = std::max(0, y);
    if (right <= x || bottom <= y) return g_task_return_pointer(task, nullptr, nullptr);
    width = right - x;
    height = bottom - y;
    region = gdk_pixbuf_new_subpixbuf(image, x, y, width, height);
    image = region;
  }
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

GdkPixbuf* readback(GdkTexture* texture) {
#if GTK_CHECK_VERSION(4, 10, 0)
  auto* download = gdk_texture_downloader_new(texture);
  gdk_texture_downloader_set_format(download, GDK_MEMORY_R8G8B8A8);
  gsize stride = 0;
  g_autoptr(GBytes) rgba = gdk_texture_downloader_download_bytes(download, &stride);
  gdk_texture_downloader_free(download);
  return gdk_pixbuf_new_from_bytes(rgba, GDK_COLORSPACE_RGB, TRUE, 8,
                                   gdk_texture_get_width(texture), gdk_texture_get_height(texture),
                                   stride);
#else
  return gdk_pixbuf_get_from_texture(texture);
#endif
}

void captured(GObject* source, GAsyncResult* result, gpointer data) {
  auto call = static_cast<Call>(data);
  g_autoptr(GdkTexture) texture =
      webkit_web_view_get_snapshot_finish(WEBKIT_WEB_VIEW(source), result, nullptr);
  if (!texture) return success(call);
  auto* pixels = readback(texture);
  if (!pixels) return success(call);
  g_autoptr(GTask) task = g_task_new(
      call, nullptr,
      [](GObject* source, GAsyncResult* result, gpointer) {
        g_autoptr(GBytes) encoded =
            static_cast<GBytes*>(g_task_propagate_pointer(G_TASK(result), nullptr));
        success(G_DBUS_METHOD_INVOCATION(source),
                encoded ? own(g_variant_new_from_bytes(G_VARIANT_TYPE_BYTESTRING, encoded, TRUE))
                        : nullptr);
      },
      nullptr);
  g_task_set_task_data(task, pixels, g_object_unref);
  g_task_run_in_thread(task, encode);
}
}  // namespace

void Surface::capture(Call call, GCancellable* cancel) {
  auto width = gtk_widget_get_width(GTK_WIDGET(web));
  if (!width || !gtk_widget_get_mapped(GTK_WIDGET(web))) return success(call);
  g_object_set_data(G_OBJECT(call), "viewport", GINT_TO_POINTER(width));
  webkit_web_view_get_snapshot(web, WEBKIT_SNAPSHOT_REGION_VISIBLE, WEBKIT_SNAPSHOT_OPTIONS_NONE,
                               cancel, captured, call);
}
}  // namespace flux
