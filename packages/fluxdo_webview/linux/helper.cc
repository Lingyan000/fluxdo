#include "plugin.h"

#include <fcntl.h>
#include <unistd.h>

namespace flux {
WebKitNetworkSession* Engine::defaultSession() {
  if (session) return session;
  session = webkit_network_session_get_default();
  prepareSession(session);
  return session;
}

void Engine::prepareSession(WebKitNetworkSession* target) {
  if (proxy) applyProxy(target);
  // 一个会话只监听一次下载，按发起网页分派，避免页面数量放大通知。
  g_signal_connect(target, "download-started",
                   G_CALLBACK(+[](WebKitNetworkSession*, WebKitDownload* download, Engine* owner) {
                     auto* view = webkit_download_get_web_view(download);
                     for (const auto& item : owner->pages) {
                       if (item.second->web() != view) continue;
                       item.second->download(download);
                       break;
                     }
                     webkit_download_cancel(download);
                   }),
                   this);
}

Engine::~Engine() {
  if (session) g_signal_handlers_disconnect_by_data(session, this);
  for (auto& [id, page] : pages) page->close();
  pages.clear();
  popups.clear();
  for (auto& [name, display] : displays) gdk_display_close(display);
}

// GDK 的连接和原生输入法随并发显示位置复用，不复用窗口、文档或脚本环境。
GdkDisplay* Engine::display(const char* socket) {
  auto& output = displays[socket];
  if (!output) output = gdk_display_open(socket);
  return output;
}

void Engine::dropWindows(int parent) {
  for (auto it = popups.begin(); it != popups.end();) {
    if (it->second->parent == parent)
      it = popups.erase(it);
    else
      ++it;
  }
}

void Engine::handle(Call call, int id, const std::string& method, Value args) {
  if (!id) return storage(method, call, args);
  if (method == "close") {
    auto entry = pages.extract(id);
    if (!entry.empty()) entry.mapped()->close();
    return success(call);
  }
  if (method == "create") {
    if (pages.count(id)) return error(call, "网页编号重复");
    auto page = std::make_shared<Page>(*this, id, args);
    pages.emplace(id, page);
    return page->create(call, args);
  }
  auto it = pages.find(id);
  if (it == pages.end()) return error(call, "网页已关闭");
  it->second->handle(call, method, args);
}

Popup::Popup(int parent, WebKitWebView* related)
    : parent(parent), surface(std::make_unique<Surface>(nullptr, related)) {}

void Popup::resume(bool allow) {
  if (!waiting) return;
  if (allow)
    webkit_policy_decision_use(waiting);
  else
    webkit_policy_decision_ignore(waiting);
  g_clear_object(&waiting);
}

Popup::~Popup() {
  if (expiry) g_source_remove(expiry);
  if (surface && surface->web) g_signal_handlers_disconnect_by_data(surface->web, this);
  resume(false);
}

}  // namespace flux

int main() {
  constexpr int fd = 3;
  // 通道不能由 WebKit 的网络或内容进程继承。
  if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || !gtk_init_check()) return 1;
  g_set_application_name("FluxDO");
  g_autoptr(GMainLoop) loop = g_main_loop_new(nullptr, FALSE);
  flux::Engine engine;
  g_autoptr(GError) failure = nullptr;
  if (!engine.channel.open(
          fd, [&engine](auto... args) { engine.handle(args...); },
          [loop] { g_main_loop_quit(loop); }, &failure)) {
    g_warning("无法连接网页宿主: %s", failure->message);
    return 1;
  }
  g_main_loop_run(loop);
  return 0;
}
