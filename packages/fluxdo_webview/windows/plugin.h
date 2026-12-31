#pragma once

#include "surface.h"

namespace flux {
class Page;
struct Engine;
using Cookies = ICoreWebView2CookieManager;
using Call = flutter::MethodCall<V>;

void captureScreenshot(Web* web, double scale, const Map& args, const Reply& reply);

// 同一份环境的并发 Cookie 请求共用一个入口，有可借用的业务页面时不另开网页。
struct Profile : std::enable_shared_from_this<Profile> {
  explicit Profile(std::weak_ptr<Engine> owner) : owner_(std::move(owner)) {}
  using Ready = std::function<void(HRESULT, const std::shared_ptr<Profile>&)>;
  com_ptr<Environment> env;
  std::vector<Ready> waiting;
  bool retired = false;

  ~Profile();
  void initialize(const Map& args);
  void storage(const std::string& method, const Map& args, Reply reply, HWND owner, Web* borrowed);
  void retire();
  void idle();

 private:
  using Action = std::function<void(Web*)>;
  std::weak_ptr<Engine> owner_;
  std::vector<Action> operations_;
  com_ptr<Controller> temporary_;
  com_ptr<Web> store_;
  size_t running_ = 0;
  HWND window_ = nullptr;
  void release();
  void perform(Web* web, const std::string& method, const Map& args, Reply reply);
};

struct Popup {
  int parent;
  com_ptr<ICoreWebView2NewWindowRequestedEventArgs> request;
  com_ptr<ICoreWebView2Deferral> deferral;
};

struct Engine : std::enable_shared_from_this<Engine> {
  explicit Engine(Registrar* registrar);
  ~Engine();
  Registrar* registrar;
  Channel channel;
  std::shared_ptr<Graphics> graphics;
  std::map<int, std::shared_ptr<Page>> pages;
  std::map<int, std::shared_ptr<Profile>> profiles;
  std::map<int, Popup> popups;
  int nextWindow = 0;

  HWND parent() const;
  void handle(const Call& call, Reply result);
  HRESULT adopt(int id, Web* child);
  void cancelWindows(int parent);
};

class Page : public std::enable_shared_from_this<Page> {
 public:
  Page(Engine& owner, std::shared_ptr<Profile> profile, int id, const Map& params);
  ~Page();
  void create(const Map& params, const Reply& reply);
  void close(bool engineShutdown = false);
  Web* borrow(const std::shared_ptr<Profile>& profile) const {
    return profile_ == profile && !flag(options_, "incognito") ? web_.get() : nullptr;
  }
  void expire(UINT_PTR token);

 private:
  Engine& owner_;
  std::shared_ptr<Profile> profile_;
  int id_;
  bool headless_, closed_ = false;
  Map options_;
  HWND window_ = nullptr;
  Channel channel_;
  com_ptr<Controller> controller_;
  com_ptr<Composition> composition_;
  com_ptr<Web> web_;
  std::unique_ptr<Surface> surface_;
  double scale_ = 1;
  double wheelX_ = 0, wheelY_ = 0;
  LONG width_ = 0, height_ = 0;
  int progress_ = 0;
  std::string location_;
  std::string virtualUri_, virtualBody_;
  bool gesture_ = false;
  uint64_t navigation_ = 0, document_ = 0, domReadyNavigation_ = 0;
  com_ptr<ICoreWebView2Find> find_;
  struct Subscription {
    com_ptr<ICoreWebView2DevToolsProtocolEventReceiver> receiver;
    EventRegistrationToken token{};
  };
  std::map<std::string, Subscription> subscriptions_;
  std::set<std::string> manualDomains_;
  using Decision = std::function<void(const V&)>;
  std::map<UINT_PTR, Decision> pending_;
  UINT_PTR nextDecision_ = 0;

  // WebView2 持有事件处理器，所有长期回调只弱引用页面。
  template <class Event, class F>
  auto watch(F callback) {
    return Callback<Event>([weak = weak_from_this(), callback](auto*, auto* args) -> HRESULT {
      auto page = weak.lock();
      if (!page || page->closed_) return S_OK;
      try {
        callback(*page, args);
      } catch (...) {
        return winrt::to_hresult();
      }
      return S_OK;
    });
  }

  void setup(const std::string& scripts, const Reply& reply);
  void creationFailed(const Reply& reply, HRESULT hr);
  void ready(const Reply& reply);
  void handle(const Call& call, const Reply& reply);
  void listen();
  template <class Event>
  auto messages();
  void decide(const char* method, Map data, Decision done);
  void answer(UINT_PTR id, const V& response);
  void emit(const char* event, V data = V()) {
    if (!closed_) send(channel_, event, std::move(data));
  }
  std::string source() const;
  void progress(int value);
  HRESULT load(const Map& args);
  HRESULT input(const std::string& method, const Map& args);
  void devtools(const std::string& method, const V& value, const Reply& result);
  void search(const std::string& method, const V& value, const Reply& result);
  void matches();
  void navigation(ICoreWebView2NavigationStartingEventArgs* event);
  void beginDocument();
  void cancelNavigation(uint64_t id);
  void resource(ICoreWebView2WebResourceRequestedEventArgs* event);
  void response(ICoreWebView2WebResourceResponseReceivedEventArgs* event);
  void trust(ICoreWebView2ServerCertificateErrorDetectedEventArgs* event);
};
}  // namespace flux
