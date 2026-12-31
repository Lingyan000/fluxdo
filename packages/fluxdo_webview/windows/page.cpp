#include "plugin.h"
#include <commctrl.h>
#include <shlwapi.h>
#include <windowsx.h>

namespace flux {
std::string userAgent(Web* web);

namespace {
LRESULT CALLBACK pageTimer(HWND window, UINT msg, WPARAM id, LPARAM arg, UINT_PTR, DWORD_PTR data) {
  if (msg == WM_TIMER) {
    reinterpret_cast<Page*>(data)->expire(id);
    return 0;
  }
  return DefSubclassProc(window, msg, id, arg);
}

// WebView2 的键盘窗口属于 Flutter 纹理视图。内部交接若也通知引擎失焦，
// Flutter 会挂起焦点节点，把焦点抢回后又恢复节点，形成无限循环。
// 只在焦点离开这棵子树时通知引擎，仍让 WebView2 自己处理键盘和输入法。
LRESULT CALLBACK pageFocus(HWND window, UINT msg, WPARAM wparam, LPARAM lparam,
                           UINT_PTR host, DWORD_PTR data) {
  auto view = reinterpret_cast<HWND>(data);
  if (msg == WM_KILLFOCUS) {
    auto next = reinterpret_cast<HWND>(wparam);
    if (window == view) {
      if (IsChild(reinterpret_cast<HWND>(host), next) &&
          SetWindowSubclass(next, pageFocus, host, data)) {
        DestroyCaret();
        return 0;
      }
    } else {
      RemoveWindowSubclass(window, pageFocus, host);
      if (next != view && IsChild(view, window)) SendMessageW(view, msg, wparam, lparam);
    }
  } else if (msg == WM_DESTROY && window == view) {
    // 引擎可能先销毁 Flutter 视图，再释放插件。此时若焦点还在网页内，
    // 子窗口销毁会把焦点还给已在析构的视图，触发输入法查询已释放的无障碍对象。
    auto focused = GetFocus();
    if (IsChild(reinterpret_cast<HWND>(host), focused)) {
      RemoveWindowSubclass(focused, pageFocus, host);
      SetFocus(nullptr);
    }
  } else if (msg == WM_NCDESTROY) {
    RemoveWindowSubclass(window, pageFocus, host);
  }
  return DefSubclassProc(window, msg, wparam, lparam);
}

// 每个页面一次注册，按配置顺序注入。某段脚本异常不能阻止后续脚本安装。
std::string documentScript(const V& value) {
  std::string code;
  auto scripts = std::get_if<List>(&value);
  if (!scripts) return code;
  for (auto& item : *scripts) {
    const auto& args = map(item);
    std::string body = "try {\n" + text(get(args, "source")) + "\n} catch(e) {console.error(e)}\n";
    if (!flag(args, "start"))
      body = "addEventListener('DOMContentLoaded',()=>{\n" + body + "},{once:true});\n";
    if (flag(args, "main")) body = "if(window===top){\n" + body + "}\n";
    code += body;
  }
  return code;
}
}  // namespace

Page::Page(Engine& owner, std::shared_ptr<Profile> profile, int id, const Map& params)
    : owner_(owner),
      profile_(std::move(profile)),
      id_(id),
      headless_(flag(params, "headless")),
      options_(map(get(params, "options"))),
      channel_(owner.registrar->messenger(),
               "fluxdo/webview/" + std::to_string(id),
               &flutter::StandardMethodCodec::GetInstance()) {}

Page::~Page() {
  close();
}

void Page::create(const Map& params, const Reply& reply) {
  // 挂在对应的 Flutter 视图下，输入焦点不能让隐藏宿主成为应用的活动窗口。
  auto parent = owner_.parent();
  window_ = CreateWindowExW(0, L"STATIC", L"", parent ? WS_CHILD : WS_POPUP, 0, 0, 1280, 720,
                            parent, nullptr, nullptr, nullptr);
  if (!window_ || !SetWindowSubclass(window_, pageTimer, 1, reinterpret_cast<DWORD_PTR>(this)))
    return creationFailed(reply, E_FAIL);
  if (!headless_ && parent &&
      !SetWindowSubclass(parent, pageFocus, reinterpret_cast<UINT_PTR>(window_),
                         reinterpret_cast<DWORD_PTR>(parent)))
    return creationFailed(reply, E_FAIL);

  auto done = [weak = weak_from_this(), reply, scripts = documentScript(get(params, "scripts"))](
                  HRESULT hr, Controller* controller, Composition* composition) -> HRESULT {
    auto page = weak.lock();
    // 失败回调也可能带非空接口，此时不能访问控制器或拆卸合成树。
    if (FAILED(hr) || !controller) {
      if (page && !page->closed_) page->creationFailed(reply, FAILED(hr) ? hr : E_FAIL);
      return S_OK;
    }
    if (!page || page->closed_) {
      controller->Close();
      return S_OK;
    }
    page->controller_ = hold(controller);
    page->composition_ = hold(composition);
    if (page->profile_->retired) {
      page->creationFailed(reply, E_ABORT);
      return S_OK;
    }
    try {
      page->setup(scripts, reply);
    } catch (...) {
      page->creationFailed(reply, winrt::to_hresult());
    }
    return S_OK;
  };
  auto env = profile_->env;
  auto modern = env.try_as<ICoreWebView2Environment10>();
  com_ptr<ICoreWebView2ControllerOptions> options;
  if (flag(options_, "incognito")) {
    if (!modern || FAILED(modern->CreateCoreWebView2ControllerOptions(options.put())) ||
        FAILED(options->put_IsInPrivateModeEnabled(TRUE)))
      return creationFailed(reply, E_NOINTERFACE);
  }
  HRESULT hr;
  if (headless_) {
    auto callback = Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
        [done](HRESULT status, Controller* view) { return done(status, view, nullptr); });
    hr = options ? modern->CreateCoreWebView2ControllerWithOptions(window_, options.get(),
                                                                   callback.Get())
                 : env->CreateCoreWebView2Controller(window_, callback.Get());
  } else {
    auto env3 = env.try_as<ICoreWebView2Environment3>();
    if (!env3) return creationFailed(reply, E_NOINTERFACE);
    auto callback = Callback<ICoreWebView2CreateCoreWebView2CompositionControllerCompletedHandler>(
        [done](HRESULT status, Composition* view) {
          if (FAILED(status) || !view) return done(status, nullptr, nullptr);
          auto controller = hold(view).try_as<Controller>();
          return done(status, controller.get(), view);
        });
    hr = options ? modern->CreateCoreWebView2CompositionControllerWithOptions(
                       window_, options.get(), callback.Get())
                 : env3->CreateCoreWebView2CompositionController(window_, callback.Get());
  }
  if (FAILED(hr)) creationFailed(reply, hr);
}

void Page::setup(const std::string& scripts, const Reply& reply) {
  check_hresult(controller_->get_CoreWebView2(web_.put()));
  if (!web_) winrt::throw_hresult(E_FAIL);
  controller_->put_IsVisible(FALSE);
  if (auto ctrl = controller_.try_as<ICoreWebView2Controller3>()) {
    ctrl->put_ShouldDetectMonitorScaleChanges(FALSE);
    ctrl->put_BoundsMode(COREWEBVIEW2_BOUNDS_MODE_USE_RAW_PIXELS);
  }
  if (flag(options_, "transparent")) {
    if (auto ctrl = controller_.try_as<ICoreWebView2Controller2>())
      ctrl->put_DefaultBackgroundColor({0, 0, 0, 0});
  }
  if (headless_)
    controller_->put_Bounds({0, 0, 1280, 720});
  else
    surface_ =
        Surface::create(owner_.graphics, owner_.registrar->texture_registrar(), composition_.get());

  com_ptr<ICoreWebView2Settings> settings;
  check_hresult(web_->get_Settings(settings.put()));
  settings->put_IsScriptEnabled(flag(options_, "javascript"));
  settings->put_AreHostObjectsAllowed(FALSE);
  settings->put_AreDevToolsEnabled(flag(options_, "inspectable"));
  settings->put_AreDefaultContextMenusEnabled(!flag(options_, "noMenu"));
  settings->put_IsZoomControlEnabled(flag(options_, "zoom"));
  settings->put_IsStatusBarEnabled(FALSE);
  auto agent = wide(options_, "userAgent");
  if (!agent.empty()) {
    if (auto s = settings.try_as<ICoreWebView2Settings2>()) s->put_UserAgent(agent.c_str());
  }
  listen();
  if (scripts.empty()) return ready(reply);
  check_hresult(web_->AddScriptToExecuteOnDocumentCreated(
      to_hstring(scripts).c_str(),
      Callback<ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler>(
          [weak = weak_from_this(), reply](HRESULT hr, PCWSTR) -> HRESULT {
            if (auto page = weak.lock(); page && !page->closed_) {
              if (FAILED(hr))
                page->creationFailed(reply, hr);
              else
                page->ready(reply);
            }
            return S_OK;
          })
          .Get()));
}

void Page::ready(const Reply& reply) {
  channel_.SetMethodCallHandler([weak = weak_from_this()](const Call& call, auto result) {
    auto shared = std::make_shared<Response>(std::move(result));
    auto self = weak.lock();
    if (!self || self->closed_) return shared->Success();
    try {
      self->handle(call, shared);
    } catch (...) {
      fail(shared, winrt::to_hresult(), call.method_name().c_str());
    }
  });
  reply->Success(V(surface_ ? surface_->id() : int64_t(0)));
}

void Page::creationFailed(const Reply& reply, HRESULT hr) {
  close();
  owner_.pages.erase(id_);
  fail(reply, hr, "CreateController");
}

void Page::close(bool engineShutdown) {
  if (closed_) return;
  closed_ = true;
  if (window_ && !headless_) {
    if (auto parent = GetParent(window_)) {
      auto id = reinterpret_cast<UINT_PTR>(window_);
      if (IsChild(window_, GetFocus())) {
        RemoveWindowSubclass(GetFocus(), pageFocus, id);
        if (!engineShutdown) SetFocus(parent);
      }
      RemoveWindowSubclass(parent, pageFocus, id);
    }
  }
  // 保活页可能在组件卸载前就被关闭。先交回焦点，再隐藏控制器，
  // 否则 WebView2 会在宿主内留下已经退出的渲染进程句柄。
  if (controller_) controller_->put_IsVisible(FALSE);
  if (!engineShutdown) channel_.SetMethodCallHandler(nullptr);
  while (!pending_.empty()) answer(pending_.begin()->first, V());
  owner_.cancelWindows(id_);
  for (auto& [_, sub] : subscriptions_)
    sub.receiver->remove_DevToolsProtocolEventReceived(sub.token);
  subscriptions_.clear();
  find_ = nullptr;
  if (engineShutdown && surface_) surface_->detachRegistrar();
  surface_.reset();
  if (composition_) composition_->put_RootVisualTarget(nullptr);
  if (controller_) controller_->Close();
  web_ = nullptr;
  composition_ = nullptr;
  controller_ = nullptr;
  if (window_) {
    RemoveWindowSubclass(window_, pageTimer, 1);
    DestroyWindow(window_);
    window_ = nullptr;
  }
}

std::string Page::source() const {
  Wide url;
  if (web_) web_->get_Source(&url.value);
  return url.str();
}

HRESULT Page::load(const Map& args) {
  virtualUri_.clear();
  virtualBody_.clear();
  auto url = wide(args, "url");
  auto extra = to_hstring(headers(get(args, "headers")));
  const auto* body = std::get_if<Bytes>(&get(args, "body"));
  bool post = body || text(get(args, "method")) == "POST";
  if (extra.empty() && !post) return web_->Navigate(url.c_str());
  auto env = profile_->env.try_as<ICoreWebView2Environment2>();
  auto web = web_.try_as<ICoreWebView2_2>();
  if (!web || !env) return E_NOINTERFACE;
  com_ptr<IStream> content;
  if (body) content.attach(SHCreateMemStream(body->data(), static_cast<UINT>(body->size())));
  com_ptr<ICoreWebView2WebResourceRequest> request;
  auto hr = env->CreateWebResourceRequest(url.c_str(), post ? L"POST" : L"GET", content.get(),
                                          extra.c_str(), request.put());
  if (FAILED(hr)) return hr;
  return web->NavigateWithWebResourceRequest(request.get());
}

void Page::handle(const Call& call, const Reply& reply) {
  const std::string& op = call.method_name();
  static const V none;
  const V& value = call.arguments() ? *call.arguments() : none;
  const Map& args = map(value);
  HRESULT hr = S_OK;
  if (op == "active") {
    auto visible = flag(value);
    if (!visible && IsChild(window_, GetFocus())) SetFocus(GetParent(window_));
    if (surface_) surface_->active(visible);
    hr = controller_->put_IsVisible(visible);
  } else if (op == "bounds" || op == "focus" || op == "pointer" || op == "wheel") {
    if (op == "focus") {
      auto parent = GetParent(window_);
      auto focused = GetFocus();
      if (parent && flag(value)) {
        if (!IsChild(window_, focused) && (focused == parent || IsChild(parent, focused)))
          controller_->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
      } else if (parent && IsChild(window_, focused)) {
        SetFocus(parent);
      }
    } else {
      hr = input(op, args);
      if (FAILED(hr) && op == "pointer")
        return fail(reply, hr, ("pointer " + text(get(args, "type"))).c_str());
    }
  } else if (op == "adopt")
    hr = owner_.adopt(integer(value), web_.get());
  else if (op == "frameRevision")
    return reply->Success(surface_ ? V(surface_->revision()) : V());
  else if (op == "screenshot")
    return captureScreenshot(web_.get(), scale_, args, reply);
  else if (op == "url")
    return reply->Success(V(source()));
  else if (op == "userAgent")
    return reply->Success(V(userAgent(web_.get())));
  else if (op == "title") {
    Wide title;
    web_->get_DocumentTitle(&title.value);
    return reply->Success(V(title.str()));
  } else if (op == "progress")
    return reply->Success(V(progress_));
  else if (op == "canBack" || op == "canForward") {
    BOOL yes = FALSE;
    if (op == "canBack")
      web_->get_CanGoBack(&yes);
    else
      web_->get_CanGoForward(&yes);
    return reply->Success(V(yes != FALSE));
  } else if (op == "back")
    hr = web_->GoBack();
  else if (op == "forward")
    hr = web_->GoForward();
  else if (op == "stop")
    hr = web_->Stop();
  else if (op == "reload")
    hr = web_->Reload();
  else if (op == "loadUrl")
    hr = load(args);
  else if (op == "loadData") {
    auto base = text(get(args, "baseUrl"));
    if (base.rfind("https://", 0) == 0 || base.rfind("http://", 0) == 0) {
      auto path = base.find_first_of("/?#", base.find("://") + 3);
      if (path == base.npos)
        base += "/";
      else if (base[path] != '/')
        base.insert(path, "/");
      virtualUri_ = base;
      virtualBody_ = text(get(args, "data"));
      hr = web_->Navigate(to_hstring(base).c_str());
      if (FAILED(hr)) {
        virtualUri_.clear();
        virtualBody_.clear();
      }
    } else
      hr = web_->NavigateToString(wide(args, "data").c_str());
  } else if (op == "eval" || op == "waitForInitialDocument") {
    bool wait = op != "eval";
    if (wait) {
      auto current = source();
      if (!current.empty() && current != "about:blank") return reply->Success();
    }
    // WebView2 的 ExecuteScript 在异常越过脚本边界后仍会持有该对象。
    // 在页面内完成异常处理，保持同步求值失败时返回 null 的语义。
    auto script =
        wait ? winrt::hstring(L"void 0") : to_hstring("try {\n" + text(value) + "\n} catch {null}");
    hr = web_->ExecuteScript(
        script.c_str(),
        Callback<ICoreWebView2ExecuteScriptCompletedHandler>([reply, wait,
                                                              engine = owner_.weak_from_this()](
                                                                 HRESULT status,
                                                                 PCWSTR json) -> HRESULT {
          if (engine.expired()) return S_OK;
          if (wait)
            reply->Success();
          else if (FAILED(status))
            fail(reply, status, "ExecuteScript");
          else
            reply->Success(json ? V(to_string(json)) : V());
          return S_OK;
        }).Get());
    if (SUCCEEDED(hr)) return;
  } else if (op == "lowMemory") {
    if (auto web = web_.try_as<ICoreWebView2_19>())
      hr = web->put_MemoryUsageTargetLevel(COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_LOW);
  } else if (op == "mute") {
    if (auto web = web_.try_as<ICoreWebView2_8>()) hr = web->put_IsMuted(flag(value));
  } else if (op == "find" || op == "findNext" || op == "clearFind")
    return search(op, value, reply);
  else if (op == "cdp" || op == "subscribe" || op == "unsubscribe")
    return devtools(op, value, reply);
  else
    return reply->NotImplemented();
  finish(reply, hr, op.c_str());
}

HRESULT Page::input(const std::string& method, const Map& args) {
  if (!composition_) return E_UNEXPECTED;
  auto px = [&](const char* name) { return std::lround(number(get(args, name)) * scale_); };
  if (method == "bounds") {
    double previous = scale_;
    scale_ = number(get(args, "scale"), 1);
    auto width = px("width"), height = px("height");
    if (width <= 0 || height <= 0) return S_OK;
    POINT offset{px("x"), px("y")};
    SetWindowPos(window_, nullptr, offset.x, offset.y, width, height,
                 SWP_NOZORDER | SWP_NOACTIVATE);
    controller_->NotifyParentWindowPositionChanged();
    if (width_ == width && height_ == height && scale_ == previous) return S_OK;
    width_ = width;
    height_ = height;
    if (auto extended = controller_.try_as<ICoreWebView2Controller3>())
      extended->put_RasterizationScale(scale_);
    surface_->resize(width, height);
    return controller_->put_Bounds({0, 0, width, height});
  }
  POINT point{px("x"), px("y")};
  auto type = text(get(args, "type"));
  if (!get(args, "id").IsNull()) {
    auto env = profile_->env.try_as<ICoreWebView2Environment3>();
    com_ptr<ICoreWebView2PointerInfo> info;
    if (!env || FAILED(env->CreateCoreWebView2PointerInfo(info.put()))) return E_FAIL;
    const bool end = type == "up" || type == "cancel";
    const bool start = type == "down";
    auto kind = end     ? COREWEBVIEW2_POINTER_EVENT_KIND_UP
                : start ? COREWEBVIEW2_POINTER_EVENT_KIND_DOWN
                        : COREWEBVIEW2_POINTER_EVENT_KIND_UPDATE;
    UINT flags = end ? POINTER_FLAG_UP
                     : POINTER_FLAG_INCONTACT | POINTER_FLAG_INRANGE |
                           (start ? POINTER_FLAG_DOWN : POINTER_FLAG_UPDATE);
    if (type == "cancel") flags |= POINTER_FLAG_CANCELED;
    info->put_PointerFlags(flags);
    info->put_PointerId(integer(get(args, "id")));
    info->put_PointerKind(PT_TOUCH);
    info->put_PixelLocation(point);
    info->put_PixelLocationRaw(point);
    info->put_TouchMask(TOUCH_MASK_CONTACTAREA | TOUCH_MASK_PRESSURE);
    auto radius = std::max<LONG>(2, px("size") / 2);
    RECT rect{point.x - radius, point.y - radius, point.x + radius, point.y + radius};
    info->put_TouchContact(rect);
    info->put_TouchContactRaw(rect);
    info->put_TouchPressure(static_cast<UINT>(1024 * number(get(args, "pressure"))));
    return composition_->SendPointerInput(kind, info.get());
  }
  auto buttons = integer(get(args, "button"));
  auto keys = static_cast<COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS>(
      ((GetKeyState(VK_CONTROL) < 0) ? MK_CONTROL : 0) |
      ((GetKeyState(VK_SHIFT) < 0) ? MK_SHIFT : 0) | ((buttons & 1) ? MK_LBUTTON : 0) |
      ((buttons & 2) ? MK_RBUTTON : 0) | ((buttons & 4) ? MK_MBUTTON : 0));
  auto mouse = [&](UINT message, int data = 0) {
    return composition_->SendMouseInput(static_cast<COREWEBVIEW2_MOUSE_EVENT_KIND>(message), keys,
                                        static_cast<UINT>(data), point);
  };
  if (method == "wheel") {
    // Flutter 已转换过滚动量，水平滚轮向右为正。保留触摸板不足一格的余量。
    auto wheel = [&](UINT message, double delta, double& remainder) {
      if (delta == 0) return;
      remainder += delta;
      const auto units = std::lround(remainder);
      remainder -= units;
      if (units) mouse(message, units);
    };
    wheel(WM_MOUSEHWHEEL, -number(get(args, "dx")), wheelX_);
    wheel(WM_MOUSEWHEEL, number(get(args, "dy")), wheelY_);
    return S_OK;
  }
  // 捕获鼠标的元素在视图外抬键也可能触发点击。取消时不抬键，先清除
  // 双击计数，再通知离开，否则下一次单击可能被识别成双击。
  if (type == "cancel") {
    point = {-GetSystemMetrics(SM_CXDOUBLECLK), -GetSystemMetrics(SM_CYDOUBLECLK)};
    keys = COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_NONE;
    mouse(WM_MOUSEMOVE);
  }
  if (type == "leave" || type == "cancel")
    return composition_->SendMouseInput(COREWEBVIEW2_MOUSE_EVENT_KIND_LEAVE,
                                        COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_NONE, 0, {0, 0});
  const bool down = type == "down";
  if (!down && type != "up") return mouse(WM_MOUSEMOVE);
  // 未支持的侧键和组合键不能回退为左键。
  if (buttons != 1 && buttons != 2 && buttons != 4) return S_OK;
  if (down)
    mouse(WM_MOUSEMOVE);
  else
    keys = COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_NONE;
  if (buttons == 2) return mouse(down ? WM_RBUTTONDOWN : WM_RBUTTONUP);
  if (buttons == 4) return mouse(down ? WM_MBUTTONDOWN : WM_MBUTTONUP);
  return mouse(down ? WM_LBUTTONDOWN : WM_LBUTTONUP);
}
}  // namespace flux
