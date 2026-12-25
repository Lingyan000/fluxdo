#include "include/fluxdo_webview/fluxdo_webview_plugin.h"
#include "plugin.h"

namespace flux {
Engine::Engine(FlPluginRegistrar* registrar)
    : messenger(fl_plugin_registrar_get_messenger(registrar)),
      textures(fl_plugin_registrar_get_texture_registrar(registrar)) {
  g_object_ref(textures);
  g_weak_ref_init(&context, nullptr);
}

WebKitNetworkSession* Engine::defaultSession() {
  if (session) return session;
  session = webkit_network_session_get_default();
  // 一个会话只监听一次下载，按发起网页分派，避免页面数量放大通知。
  g_signal_connect(session, "download-started",
                   G_CALLBACK(+[](WebKitNetworkSession*, WebKitDownload* download, Engine* owner) {
                     auto* view = webkit_download_get_web_view(download);
                     for (const auto& item : owner->pages) {
                       if (item.second->web() != view) continue;
                       item.second->download(download);
                       webkit_download_cancel(download);
                       break;
                     }
                   }),
                   this);
  return session;
}

Engine::~Engine() {
  if (session) g_signal_handlers_disconnect_by_data(session, this);
  for (const auto& [id, page] : pages) page->close(true);
  pages.clear();
  popups.clear();
  g_weak_ref_clear(&context);
  g_clear_object(&textures);
}

void Engine::dropWindows(int parent) {
  for (auto it = popups.begin(); it != popups.end();) {
    if (it->second->parent == parent)
      it = popups.erase(it);
    else
      ++it;
  }
}

void Engine::handle(Call call) {
  std::string method = fl_method_call_get_name(call);
  auto args = fl_method_call_get_args(call);
  if (method == "close") {
    auto entry = pages.extract(static_cast<int>(integer(args)));
    if (!entry.empty()) entry.mapped()->close();
    return success(call);
  }
  if (method == "create") {
    int id = static_cast<int>(integer(get(args, "id")));
    if (!id || pages.count(id) || !is(get(args, "options"), FL_VALUE_TYPE_MAP))
      return error(call, "无效的网页编号或配置");
    if (is(get(args, "env"), FL_VALUE_TYPE_INT)) return error(call, "WPE 不使用 WebView2 数据目录");
    auto page = std::make_shared<Page>(*this, id, args);
    pages.emplace(id, page);
    page->create(call, args);
    return;
  }
  storage(method, call, args);
}

Popup::Popup(int parent, FlTextureRegistrar* textures)
    : parent(parent), surface(std::make_unique<Surface>(textures)) {}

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

void fluxdo_webview_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  auto* engine = new flux::Engine(registrar);
  g_autoptr(FlMethodChannel) channel = flux::channel(engine->messenger, "fluxdo/webview");
  fl_method_channel_set_method_call_handler(
      channel,
      [](FlMethodChannel*, FlMethodCall* call, gpointer p) {
        static_cast<flux::Engine*>(p)->handle(call);
      },
      engine, [](gpointer p) { delete static_cast<flux::Engine*>(p); });
}
