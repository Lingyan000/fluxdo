#include "../surface.h"

#include <gtk/gtk.h>

// 每次都要等网页完成加载。在 WPEPlatform 上，未显示第一帧就关页无法覆盖帧缓冲的生命周期。
namespace {
template <class Condition>
bool waitFor(Condition done) {
  auto deadline = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
  while (!done()) {
    if (g_get_monotonic_time() >= deadline) return false;
    if (!g_main_context_iteration(nullptr, false)) g_usleep(1000);
  }
  return true;
}

void watch(void* object, int& alive) {
  ++alive;
  g_object_weak_ref(
      G_OBJECT(object), [](gpointer data, GObject*) { --*static_cast<int*>(data); }, &alive);
}
}  // namespace

int main(int argc, char** argv) {
  gtk_init(&argc, &argv);
  static int alive = 0;
  for (int i = 0; i < 3; ++i) {
    bool loaded = false, painted = true;
    {
      g_autoptr(WebKitWebContext) context = webkit_web_context_new();
      g_autoptr(WebKitNetworkSession) session = webkit_network_session_new_ephemeral();
      flux::Surface surface(nullptr);
      if (!surface.create(context, session)) g_error("创建测试网页失败");
      watch(context, alive);
      watch(surface.web, alive);
      g_signal_connect(surface.web, "load-changed",
                       G_CALLBACK(+[](WebKitWebView*, WebKitLoadEvent event, bool* done) {
                         *done = event == WEBKIT_LOAD_FINISHED;
                       }),
                       &loaded);
#ifdef HAVE_WPE_PLATFORM
      auto* view = webkit_web_view_get_wpe_view(surface.web);
      watch(view, alive);
      watch(wpe_view_get_display(view), alive);
      painted = false;
      g_signal_connect(view, "buffer-rendered",
                       G_CALLBACK(+[](WPEView*, WPEBuffer*, bool* done) { *done = true; }),
                       &painted);
#endif
      surface.active(true);
      webkit_web_view_load_html(surface.web, "<body style='background:green'>test</body>", nullptr);
      if (!waitFor([&] { return loaded && painted; })) g_error("网页未完成加载或绘制");
    }
    if (!waitFor([] { return !alive; })) {
      g_printerr("关页后仍有 %d 个原生对象未释放\n", alive);
      return 1;
    }
  }
  return 0;
}
