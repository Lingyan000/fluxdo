#include "plugin.h"

namespace flux {
void Page::devtools(const std::string& method, const V& value, const Reply& result) {
  const bool direct = method == "cdp";
  const bool add = method == "subscribe";
  const auto name = direct ? text(get(map(value), "method")) : text(value);
  const auto domain = name.substr(0, name.find('.'));
  if (domain.empty() || name == domain) return result->Error("cdp", "无效的调试方法");
  std::string command = name;
  std::string params = "{}";
  if (direct) {
    params = text(get(map(value), "params"));
    if (name == domain + ".enable") manualDomains_.insert(domain);
    if (name == domain + ".disable") manualDomains_.erase(domain);
  } else {
    auto subscribed = [&] {
      auto it = subscriptions_.lower_bound(domain + ".");
      return it != subscriptions_.end() && it->first.rfind(domain + ".", 0) == 0;
    };
    bool recording = subscribed();
    if (add) {
      if (subscriptions_.count(name)) return result->Success();
      Subscription sub;
      check_hresult(
          web_->GetDevToolsProtocolEventReceiver(to_hstring(name).c_str(), sub.receiver.put()));
      auto listener = watch<ICoreWebView2DevToolsProtocolEventReceivedEventHandler>(
          [name](Page& p, auto* args) {
            Wide json;
            if (SUCCEEDED(args->get_ParameterObjectAsJson(&json.value)))
              p.emit("devtools", V(Map{{V("name"), V(name)}, {V("data"), V(json.str())}}));
          });
      check_hresult(sub.receiver->add_DevToolsProtocolEventReceived(listener.Get(), &sub.token));
      subscriptions_.emplace(name, std::move(sub));
    } else {
      auto entry = subscriptions_.extract(name);
      if (entry.empty()) return result->Success();
      auto& sub = entry.mapped();
      sub.receiver->remove_DevToolsProtocolEventReceived(sub.token);
    }
    // 首个自动订阅开启记录，最后一个关闭记录。显式开启的域由调用方管理。
    if (manualDomains_.count(domain) || recording == subscribed()) return result->Success();
    command = domain + (add ? ".enable" : ".disable");
  }
  auto done = [weak = weak_from_this(), engine = owner_.weak_from_this(), result, direct, add,
               name](HRESULT hr, PCWSTR json) -> HRESULT {
    if (engine.expired()) return S_OK;
    if (FAILED(hr)) {
      if (auto page = weak.lock(); page && add) {
        auto entry = page->subscriptions_.extract(name);
        if (!entry.empty()) {
          auto& sub = entry.mapped();
          sub.receiver->remove_DevToolsProtocolEventReceived(sub.token);
        }
      }
      fail(result, hr, "DevTools");
    } else if (direct && json)
      result->Success(V(to_string(json)));
    else
      result->Success();
    return S_OK;
  };
  auto hr = web_->CallDevToolsProtocolMethod(
      to_hstring(command).c_str(), to_hstring(params).c_str(),
      Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(done).Get());
  if (FAILED(hr)) done(hr, nullptr);
}

void Page::matches() {
  if (!find_) return;
  INT32 index = -1, count = 0;
  find_->get_ActiveMatchIndex(&index);
  find_->get_MatchCount(&count);
  emit("found",
       V(Map{{V("index"), V(std::max(0, index))}, {V("count"), V(count)}, {V("done"), V(true)}}));
}

void Page::search(const std::string& method, const V& value, const Reply& result) {
  if (method == "clearFind") {
    if (find_) find_->Stop();
    return result->Success();
  }
  if (!find_) {
    auto web = web_.try_as<ICoreWebView2_28>();
    if (!web) return fail(result, E_NOINTERFACE, "Find");
    check_hresult(web->get_Find(find_.put()));
    auto changed = [](Page& page, auto*) { page.matches(); };
    EventRegistrationToken token{};
    find_->add_MatchCountChanged(
        watch<ICoreWebView2FindMatchCountChangedEventHandler>(changed).Get(), &token);
    find_->add_ActiveMatchIndexChanged(
        watch<ICoreWebView2FindActiveMatchIndexChangedEventHandler>(changed).Get(), &token);
  }
  if (method == "findNext")
    return finish(result, flag(value) ? find_->FindNext() : find_->FindPrevious(), "FindNext");
  auto env = profile_->env.try_as<ICoreWebView2Environment15>();
  if (!env) return fail(result, E_NOINTERFACE, "Find");
  com_ptr<ICoreWebView2FindOptions> options;
  check_hresult(env->CreateFindOptions(options.put()));
  options->put_ShouldHighlightAllMatches(TRUE);
  options->put_SuppressDefaultFindDialog(TRUE);
  options->put_FindTerm(to_hstring(text(value)).c_str());
  auto hr = find_->Start(
      options.get(),
      Callback<ICoreWebView2FindStartCompletedHandler>([weak = weak_from_this(),
                                                        engine = owner_.weak_from_this(),
                                                        result](HRESULT status) -> HRESULT {
        if (engine.expired()) return S_OK;
        if (auto page = weak.lock(); page && SUCCEEDED(status)) page->matches();
        finish(result, status, "Find");
        return S_OK;
      }).Get());
  if (FAILED(hr)) fail(result, hr, "Find");
}
}  // namespace flux
