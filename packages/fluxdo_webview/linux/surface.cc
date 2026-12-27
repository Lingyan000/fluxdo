#include "plugin.h"

#include <tuple>

namespace flux {
Surface::Surface(WebKitNetworkSession* session, WebKitWebView* related) {
  web = WEBKIT_WEB_VIEW(
      related ? g_object_new(WEBKIT_TYPE_WEB_VIEW, "related-view", related, "user-content-manager",
                             webkit_web_view_get_user_content_manager(related), nullptr)
              : g_object_new(WEBKIT_TYPE_WEB_VIEW, "network-session", session, nullptr));
  // 尚待接管的 window.open 没有父窗口，也由 Surface 持有。
  g_object_ref_sink(web);
}

Surface::~Surface() {
  if (window) {
    auto* display = gtk_widget_get_display(GTK_WIDGET(window));
    // GTK 4.21.5 之前，Cairo 上下文销毁后收到的缓冲区归还事件会漏掉一次释放。
    // 只在旧版软件渲染关窗时等嵌入合成器归还最后一帧，常规绘制无需等待。
    if (gtk_check_version(4, 21, 5) &&
        GSK_IS_CAIRO_RENDERER(gtk_native_get_renderer(GTK_NATIVE(window))))
      gdk_display_sync(display);
    gtk_window_destroy(window);
    gdk_display_flush(display);
  }
  g_object_unref(web);
}

void Surface::attach(GdkDisplay* display) {
  window = GTK_WINDOW(gtk_window_new());
  gtk_window_set_display(window, display);
  gtk_window_set_decorated(window, FALSE);
  gtk_window_set_child(window, GTK_WIDGET(web));
}

void Surface::resize(int width, int height) { gtk_window_set_default_size(window, width, height); }

void Surface::active(bool visible) {
  if (visible) {
    gtk_window_present(window);
    gtk_widget_grab_focus(GTK_WIDGET(web));
  } else {
    gtk_widget_set_visible(GTK_WIDGET(window), FALSE);
  }
}

void Surface::configureOverscroll(bool disallow) {
  if (!disallow) return;
  // WebKit 2.48.2 启用该属性后，监听滚轮的页面会在正常滚动前就拦截事件。
  // 2.53.90 已修正处理顺序。旧版只覆盖顶层页面的规则，保留内部滚动区域的设置。
  const auto version = std::tuple{webkit_get_major_version(), webkit_get_minor_version(),
                                  webkit_get_micro_version()};
  if (version < std::tuple{2u, 48u, 2u} || version >= std::tuple{2u, 53u, 90u}) return;
  auto* style = webkit_user_style_sheet_new("html{overscroll-behavior:auto!important}",
                                            WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
                                            WEBKIT_USER_STYLE_LEVEL_USER, nullptr, nullptr);
  webkit_user_content_manager_add_style_sheet(webkit_web_view_get_user_content_manager(web), style);
  webkit_user_style_sheet_unref(style);
}

}  // namespace flux
