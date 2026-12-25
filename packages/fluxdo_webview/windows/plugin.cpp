#include "plugin.h"
#include <WebView2EnvironmentOptions.h>
#include <fluxdo_webview/fluxdo_webview_plugin_c_api.h>

namespace flux {
void Profile::initialize(const Map& args) {
  auto done = [weak = weak_from_this()](HRESULT status, Environment* value) -> HRESULT {
    auto self = weak.lock();
    if (!self || self->retired) return S_OK;
    self->env = hold(value);
    if (!value && SUCCEEDED(status)) status = E_FAIL;
    auto queue = std::move(self->waiting);
    for (auto& task : queue) task(status, self);
    return S_OK;
  };
  auto options = Microsoft::WRL::Make<CoreWebView2EnvironmentOptions>();
  auto folder = wide(args, "folder");
  auto flags = wide(args, "arguments");
  if (!flags.empty()) options->put_AdditionalBrowserArguments(flags.c_str());
  HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(
      nullptr, folder.empty() ? nullptr : folder.c_str(), options.Get(),
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(done).Get());
  if (FAILED(hr)) done(hr, nullptr);
}

Engine::Engine(Registrar* registrar)
    : registrar(registrar),
      channel(
          registrar->messenger(), "fluxdo/webview", &flutter::StandardMethodCodec::GetInstance()) {}

HWND Engine::parent() const {
  auto view = registrar->GetView();
  return view ? view->GetNativeWindow() : nullptr;
}

Engine::~Engine() {
  // Flutter 已开始销毁消息分发器和纹理注册表。这里只关闭我们拥有的原生资源。
  for (auto& [id, page] : pages) page->close(true);
  pages.clear();
  profiles.clear();
}

HRESULT Engine::adopt(int id, Web* child) {
  auto item = popups.extract(id);
  if (item.empty()) return E_INVALIDARG;
  auto& popup = item.mapped();
  HRESULT hr = child ? popup.request->put_NewWindow(child) : S_OK;
  popup.request->put_Handled(TRUE);
  popup.deferral->Complete();
  return hr;
}

void Engine::cancelWindows(int parent) {
  for (auto it = popups.begin(); it != popups.end();) {
    auto current = it++;
    if (current->second.parent == parent) adopt(current->first, nullptr);
  }
}

void Engine::handle(const Call& call, Reply reply) {
  const auto& method = call.method_name();
  static const V none;
  const V& input = call.arguments() ? *call.arguments() : none;
  if (method == "version") {
    Wide version;
    GetAvailableCoreWebView2BrowserVersionString(nullptr, &version.value);
    return reply->Success(version.value ? V(version.str()) : V());
  }
  if (method == "close") {
    auto entry = pages.extract(integer(input));
    if (!entry.empty()) entry.mapped()->close();
    return reply->Success();
  }
  if (method == "disposeEnvironment") {
    auto entry = profiles.extract(integer(input));
    if (!entry.empty()) entry.mapped()->retire();
    return reply->Success();
  }
  if (method == "supports") return reply->Success(V(false));
  if (method != "create" && method != "createEnvironment" && method != "userAgent" &&
      method != "cookies" && method != "setCookie" && method != "deleteCookie" &&
      method != "clearCookies")
    return reply->NotImplemented();

  const auto& args = map(input);
  const bool createEnv = method == "createEnvironment";
  const int envId = integer(get(args, createEnv ? "id" : "env"));
  auto existing = profiles.find(envId);
  const bool fresh = existing == profiles.end();
  // 指定目录被销毁后绝不自动借用默认用户的 Cookie。
  if (envId && fresh && !createEnv) return reply->Error("environment", "网页环境不可用");
  if (!fresh && createEnv) return reply->Error("environment", "网页环境已存在");
  auto profile = fresh ? std::make_shared<Profile>(weak_from_this()) : existing->second;
  Profile::Ready task = [weak = weak_from_this(), args, method, envId, reply](
                            HRESULT status, const std::shared_ptr<Profile>& profile) {
    auto engine = weak.lock();
    if (!engine) return;
    if (FAILED(status) || profile->retired) {
      engine->profiles.erase(envId);
      return fail(reply, FAILED(status) ? status : E_ABORT, "CreateEnvironment");
    }
    try {
      if (method == "createEnvironment") return reply->Success();
      if (method == "create") {
        int id = integer(get(args, "id"));
        if (engine->pages.count(id)) return reply->Error("view", "网页编号已存在");
        auto page = std::make_shared<Page>(*engine, profile, id, args);
        engine->pages.emplace(id, page);
        page->create(args, reply);
        return;
      }
      Web* borrowed = nullptr;
      for (auto& item : engine->pages) {
        if ((borrowed = item.second->borrow(profile))) break;
      }
      profile->storage(method, args, reply, engine->parent(), borrowed);
    } catch (...) {
      fail(reply, winrt::to_hresult(), "WebView");
    }
  };
  if (fresh) profiles.emplace(envId, profile);
  if (profile->env)
    task(S_OK, profile);
  else {
    profile->waiting.emplace_back(std::move(task));
    if (fresh) profile->initialize(createEnv ? args : Map{});
  }
}

class Plugin final : public flutter::Plugin {
 public:
  explicit Plugin(Registrar* registrar) : engine_(std::make_shared<Engine>(registrar)) {
    engine_->channel.SetMethodCallHandler(
        [weak = std::weak_ptr<Engine>(engine_)](const Call& call, auto result) {
          auto reply = std::make_shared<Response>(std::move(result));
          if (auto engine = weak.lock()) engine->handle(call, reply);
        });
  }

 private:
  std::shared_ptr<Engine> engine_;
};
}  // namespace flux

void FluxdoWebviewPluginCApiRegisterWithRegistrar(FlutterDesktopPluginRegistrarRef handle) {
  auto registrar =
      flutter::PluginRegistrarManager::GetInstance()->GetRegistrar<flux::Registrar>(handle);
  registrar->AddPlugin(std::make_unique<flux::Plugin>(registrar));
}
