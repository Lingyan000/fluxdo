#pragma once

#include <webkit/webkit.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <map>

#include "transport.h"

namespace flux {
using namespace wire;
template <class T>
auto hold(T* object) {
  return std::shared_ptr<T>(static_cast<T*>(g_object_ref(object)), g_object_unref);
}

struct Surface {
  WebKitWebView* web;
  GtkWindow* window = nullptr;
  explicit Surface(WebKitNetworkSession* session, WebKitWebView* related = nullptr);
  ~Surface();
  void configureOverscroll(bool disallow);
  void attach(GdkDisplay* display);
  void resize(int width, int height);
  void active(bool visible);
  void capture(Call call, GCancellable* cancel);
};

struct Engine;
class Page;
struct Popup {
  int parent;
  std::unique_ptr<Surface> surface;
  WebKitPolicyDecision* waiting = nullptr;
  guint expiry = 0;
  std::function<void()> show;
  Popup(int parent, WebKitWebView* related);
  ~Popup();
  void resume(bool allow);
};

struct Engine {
  Channel channel;
  WebKitNetworkSession* session = nullptr;
  std::unique_ptr<WebKitNetworkProxySettings, decltype(&webkit_network_proxy_settings_free)> proxy{
      nullptr, webkit_network_proxy_settings_free};
  std::map<std::string, GdkDisplay*> displays;
  std::map<int, std::shared_ptr<Page>> pages;
  std::map<int, std::unique_ptr<Popup>> popups;
  int nextWindow = 0;
  GdkDisplay* display(const char* socket);
  ~Engine();
  WebKitNetworkSession* defaultSession();
  void prepareSession(WebKitNetworkSession* target);
  void applyProxy(WebKitNetworkSession* target);
  void handle(Call call, int id, const std::string& method, Value args);
  void storage(const std::string& method, Call call, Value args);
  void dropWindows(int parent);
};

class Page : public std::enable_shared_from_this<Page> {
 public:
  Page(Engine& engine, int id, Value args);
  ~Page();
  void create(Call call, Value args);
  void close();
  void handle(Call call, const std::string& method, Value args);
  WebKitWebView* web() const { return surface_ ? surface_->web : nullptr; }
  void download(WebKitDownload* download);

 private:
  Engine& engine_;
  const int id_;
  Value options_;
  GCancellable* cancel_ = g_cancellable_new();
  std::unique_ptr<Surface> surface_;
  std::unique_ptr<Popup> popup_;
  std::string document_;
  std::string windowToken_;
  Value windowScripts_ = nullptr;
  void inject(bool start);
  unsigned navigation_ = 0;
  bool closed_ = false;
  bool visible_ = false;
  int findIndex_ = 0, findCount_ = 0;
  using Decision = std::function<void(Value)>;
  unsigned serial_ = 0;
  std::map<unsigned, Decision> pending_;
  void listen();
  void emit(const char* event, Value data = nullptr);
  void decide(const char* event, Value args, Decision done);
  void answer(unsigned id, Value result);
  gboolean message(JSCValue* value, WebKitScriptMessageReply* reply);
  gboolean policy(WebKitPolicyDecision* decision, WebKitPolicyDecisionType type);
  WebKitWebView* window(WebKitNavigationAction* action);
  gboolean trust(const char* uri, GTlsCertificate* certificate);
  void matches();
  void eventError(const char* uri, GError* cause);
  gboolean dialog(WebKitScriptDialog* request);
  gboolean chooseFiles(WebKitFileChooserRequest* request);
};

}  // namespace flux
