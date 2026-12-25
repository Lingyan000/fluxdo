#pragma once

#include "surface.h"

namespace flux {
struct Engine;
class Page;
struct Popup {
  int parent;
  std::unique_ptr<Surface> surface;
  WebKitPolicyDecision* waiting = nullptr;
  guint expiry = 0;
  explicit Popup(int parent, FlTextureRegistrar* textures);
  ~Popup();
  void resume(bool allow);
};

struct Engine {
  FlBinaryMessenger* messenger;
  FlTextureRegistrar* textures;
  WebKitNetworkSession* session = nullptr;
  GWeakRef context;
  std::map<int, std::shared_ptr<Page>> pages;
  std::map<int, std::unique_ptr<Popup>> popups;
  int nextWindow = 0;
  explicit Engine(FlPluginRegistrar* registrar);
  ~Engine();
  WebKitNetworkSession* defaultSession();
  void handle(Call call);
  void storage(const std::string& method, Call call, Value args);
  void dropWindows(int parent);
};

class Page : public std::enable_shared_from_this<Page> {
 public:
  Page(Engine& engine, int id, Value args);
  ~Page();
  void create(Call call, Value args);
  void close(bool shutdown = false);
  void handle(Call call);
  WebKitWebView* web() const { return surface_ ? surface_->web : nullptr; }
  void download(WebKitDownload* download);

 private:
  Engine& engine_;
  const int id_;
  std::string name_;
  FlMethodChannel* channel_ = nullptr;
  FlValue* options_;
  GCancellable* cancel_ = g_cancellable_new();
  std::unique_ptr<Surface> surface_;
  std::unique_ptr<Popup> popup_;
  std::string document_;
  std::string windowToken_;
  FlValue* windowScripts_ = nullptr;
  void inject(bool start);
  unsigned navigation_ = 0;
  bool closed_ = false;
  int findIndex_ = 0, findCount_ = 0;
  using Decision = std::function<void(Value)>;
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
};

}  // namespace flux
