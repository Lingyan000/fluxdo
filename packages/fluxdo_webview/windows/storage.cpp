#include "plugin.h"
#include <commctrl.h>

namespace flux {
namespace {
LRESULT CALLBACK
storeTimer(HWND window, UINT message, WPARAM id, LPARAM param, UINT_PTR, DWORD_PTR data) {
  if (message == WM_TIMER && id == 1) {
    static_cast<Profile*>(reinterpret_cast<void*>(data))->idle();
    return 0;
  }
  return DefSubclassProc(window, message, id, param);
}

Map encode(ICoreWebView2Cookie* cookie) {
  Wide name, value, domain, path;
  BOOL secure = FALSE, httpOnly = FALSE, session = TRUE;
  double expiration = 0;
  COREWEBVIEW2_COOKIE_SAME_SITE_KIND policy{};
  cookie->get_Name(&name.value);
  cookie->get_Value(&value.value);
  cookie->get_Domain(&domain.value);
  cookie->get_Path(&path.value);
  cookie->get_IsSecure(&secure);
  cookie->get_IsHttpOnly(&httpOnly);
  cookie->get_IsSession(&session);
  cookie->get_Expires(&expiration);
  cookie->get_SameSite(&policy);
  return {{V("name"), V(name.str())},
          {V("value"), V(value.str())},
          {V("domain"), V(domain.str())},
          {V("path"), V(path.str())},
          {V("isSecure"), V(secure != FALSE)},
          {V("isHttpOnly"), V(httpOnly != FALSE)},
          {V("expiresMillis"), session ? V() : V(static_cast<int64_t>(expiration * 1000))},
          {V("sameSite"), V(policy == COREWEBVIEW2_COOKIE_SAME_SITE_KIND_STRICT ? "Strict"
                            : policy == COREWEBVIEW2_COOKIE_SAME_SITE_KIND_LAX  ? "Lax"
                                                                                : "None")}};
}

HRESULT write(Cookies* manager, const std::string& method, const Map& args) {
  if (method == "clearCookies") return manager->DeleteAllCookies();
  auto domain = wide(args, "domain");
  if (domain.empty()) domain = wide(args, "host");
  auto name = wide(args, "name");
  auto path = wide(args, "path");
  if (method == "deleteCookie")
    return manager->DeleteCookiesWithDomainAndPath(name.c_str(), domain.c_str(), path.c_str());

  com_ptr<ICoreWebView2Cookie> cookie;
  auto hr = manager->CreateCookie(name.c_str(), wide(args, "value").c_str(), domain.c_str(),
                                  path.c_str(), cookie.put());
  if (FAILED(hr) || !cookie) return FAILED(hr) ? hr : E_FAIL;
  cookie->put_IsHttpOnly(flag(args, "isHttpOnly"));
  cookie->put_IsSecure(flag(args, "isSecure"));
  auto policy = text(get(args, "sameSite"));
  if (!policy.empty())
    cookie->put_SameSite(policy == "None"     ? COREWEBVIEW2_COOKIE_SAME_SITE_KIND_NONE
                         : policy == "Strict" ? COREWEBVIEW2_COOKIE_SAME_SITE_KIND_STRICT
                                              : COREWEBVIEW2_COOKIE_SAME_SITE_KIND_LAX);
  if (!get(args, "expiresMillis").IsNull())
    cookie->put_Expires(number(get(args, "expiresMillis")) / 1000.);
  return manager->AddOrUpdateCookie(cookie.get());
}
}  // namespace

std::string userAgent(Web* web) {
  com_ptr<ICoreWebView2Settings> settings;
  Wide ua;
  if (SUCCEEDED(web->get_Settings(settings.put()))) {
    if (auto s = settings.try_as<ICoreWebView2Settings2>()) s->get_UserAgent(&ua.value);
  }
  return ua.str();
}

Profile::~Profile() {
  release();
}

void Profile::release() {
  store_ = nullptr;
  if (temporary_) {
    temporary_->Close();
    temporary_ = nullptr;
  }
  if (window_) {
    KillTimer(window_, 1);
    RemoveWindowSubclass(window_, storeTimer, 1);
    DestroyWindow(window_);
    window_ = nullptr;
  }
}

void Profile::retire() {
  retired = true;
  auto pending = std::move(waiting);
  for (auto& ready : pending) ready(E_ABORT, shared_from_this());
  auto operations = std::move(operations_);
  for (auto& operation : operations) operation(nullptr);
  release();
}

void Profile::idle() {
  if (!running_) release();
}

void Profile::storage(
    const std::string& method, const Map& args, Reply result, HWND parent, Web* borrowed) {
  if (borrowed) return perform(borrowed, method, args, result);
  if (store_) return perform(store_.get(), method, args, result);

  // 仅在网页尚未打开时临时创建，合并并发请求，最后一条操作完成后在下一轮消息泵释放。
  operations_.emplace_back([this, method, args, result](Web* web) {
    if (!web) return fail(result, E_ABORT, "CreateCookieManager");
    perform(web, method, args, result);
  });
  if (operations_.size() > 1) return;
  window_ = CreateWindowExW(0, L"STATIC", L"", parent ? WS_CHILD : WS_POPUP, 0, 0, 1, 1, parent,
                            nullptr, nullptr, nullptr);
  auto done = [weak = weak_from_this()](HRESULT hr, Controller* controller) -> HRESULT {
    if (FAILED(hr)) controller = nullptr;
    auto self = weak.lock();
    if (!self || self->retired) {
      if (controller) controller->Close();
      return S_OK;
    }
    if (controller) {
      controller->put_IsVisible(FALSE);
      self->temporary_ = hold(controller);
      controller->get_CoreWebView2(self->store_.put());
    }
    auto operations = std::move(self->operations_);
    for (auto& operation : operations) operation(self->store_.get());
    if (!self->store_) self->release();
    return S_OK;
  };
  if (!window_ || !SetWindowSubclass(window_, storeTimer, 1, reinterpret_cast<DWORD_PTR>(this))) {
    done(E_FAIL, nullptr);
    return;
  }
  auto hr = env->CreateCoreWebView2Controller(
      window_, Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(done).Get());
  if (FAILED(hr)) done(hr, nullptr);
}

void Profile::perform(Web* web, const std::string& method, const Map& args, Reply reply) {
  const bool temporary = web == store_.get();
  if (temporary) ++running_;
  auto result = [weak = weak_from_this(), owner = owner_, reply, temporary](HRESULT hr, V value) {
    if (owner.expired()) return;
    auto self = weak.lock();
    if (self && temporary && --self->running_ == 0 && self->window_) {
      if (!SetTimer(self->window_, 1, 350, nullptr)) self->release();
    }
    if (FAILED(hr))
      fail(reply, hr, "CookieManager");
    else
      reply->Success(value);
  };
  if (method == "userAgent") return result(S_OK, V(userAgent(web)));
  auto extended = hold(web).try_as<ICoreWebView2_2>();
  com_ptr<Cookies> manager;
  if (!extended || FAILED(extended->get_CookieManager(manager.put())) || !manager)
    return result(E_NOINTERFACE, V());
  if (method != "cookies") return result(write(manager.get(), method, args), V(true));

  auto uri = wide(args, "url");
  auto hr = manager->GetCookies(
      uri.empty() ? nullptr : uri.c_str(),
      Callback<ICoreWebView2GetCookiesCompletedHandler>([result](HRESULT status,
                                                                 ICoreWebView2CookieList* cookies)
                                                            -> HRESULT {
        List values;
        UINT size = 0;
        if (cookies) cookies->get_Count(&size);
        for (UINT i = 0; i < size; ++i) {
          com_ptr<ICoreWebView2Cookie> cookie;
          if (SUCCEEDED(cookies->GetValueAtIndex(i, cookie.put())) && cookie)
            values.emplace_back(encode(cookie.get()));
        }
        result(status, V(std::move(values)));
        return S_OK;
      }).Get());
  if (FAILED(hr)) result(hr, V());
}
}  // namespace flux
