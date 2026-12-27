#include "../plugin.h"

#include <tuple>

// 在 GTK 4 进程中跟踪真实对象。先等渲染两帧，避免只覆盖尚未绘制的空白窗口。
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

constexpr char kDocument[] = R"HTML(<!doctype html>
<style>html{overscroll-behavior:none!important}body{height:1800px}</style>
<script>
requestAnimationFrame(() => requestAnimationFrame(() => {
  document.title = getComputedStyle(document.documentElement).overscrollBehavior || "unsupported";
}));
</script>)HTML";
}  // namespace

int main() {
  gtk_init();
  static int alive = 0;
  const auto version = std::tuple{webkit_get_major_version(), webkit_get_minor_version(),
                                  webkit_get_micro_version()};
  const bool affected = version >= std::tuple{2u, 48u, 2u} && version < std::tuple{2u, 53u, 90u};
  for (bool disable : {false, true, true, false}) {
    {
      g_autoptr(WebKitNetworkSession) session = webkit_network_session_new_ephemeral();
      flux::Surface surface(session);
      surface.attach(gdk_display_get_default());
      surface.resize(640, 480);
      surface.configureOverscroll(disable);
      webkit_settings_set_hardware_acceleration_policy(webkit_web_view_get_settings(surface.web),
                                                       WEBKIT_HARDWARE_ACCELERATION_POLICY_NEVER);
      watch(session, alive);
      watch(surface.window, alive);
      watch(surface.web, alive);
      surface.active(true);
      webkit_web_view_load_html(surface.web, kDocument, nullptr);
      if (!waitFor([&] { return webkit_web_view_get_title(surface.web) != nullptr; }))
        g_error("网页未完成绘制");
      auto* title = webkit_web_view_get_title(surface.web);
      if (version >= std::tuple{2u, 48u, 2u} &&
          g_strcmp0(title, disable && affected ? "auto" : "none"))
        g_error("网页边缘滚动规则异常，实际为 %s", title);
      flux::Surface pending(nullptr, surface.web);
      watch(pending.web, alive);
      surface.active(false);
    }
    if (!waitFor([] { return !alive; })) {
      g_printerr("关页后仍有 %d 个原生对象未释放\n", alive);
      return 1;
    }
  }
  return 0;
}
