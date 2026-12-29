#include "plugin.h"
#include <shlwapi.h>

namespace flux {
namespace {
constexpr UINT_PTR kPopup = UINT_PTR(1) << 31;

bool isHttpErrorResponse(ICoreWebView2NavigationCompletedEventArgs* args) {
  auto response = hold(args).try_as<ICoreWebView2NavigationCompletedEventArgs2>();
  int status = 0;
  if (!response || FAILED(response->get_HttpStatusCode(&status))) return false;
  return status >= 400 && status < 600;
}

const char* errorName(COREWEBVIEW2_WEB_ERROR_STATUS status) {
  if (status >= COREWEBVIEW2_WEB_ERROR_STATUS_CERTIFICATE_COMMON_NAME_IS_INCORRECT &&
      status <= COREWEBVIEW2_WEB_ERROR_STATUS_CERTIFICATE_IS_INVALID)
    return "certificate";
  switch (status) {
    case COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED:
      return "cancelled";
    case COREWEBVIEW2_WEB_ERROR_STATUS_HOST_NAME_NOT_RESOLVED:
      return "hostLookup";
    case COREWEBVIEW2_WEB_ERROR_STATUS_TIMEOUT:
      return "timeout";
    case COREWEBVIEW2_WEB_ERROR_STATUS_CONNECTION_ABORTED:
    case COREWEBVIEW2_WEB_ERROR_STATUS_CONNECTION_RESET:
      return "connectionAborted";
    default:
      return "unknown";
  }
}

const char* cursorName(UINT cursor) {
  switch (cursor) {
    case 32649:
      return "pointer";
    case 32513:
      return "text";
    case 32514:
      return "wait";
    case 32515:
      return "crosshair";
    case 32644:
      return "ew-resize";
    case 32645:
      return "ns-resize";
    case 32646:
      return "move";
    case 32648:
      return "not-allowed";
    case 32650:
      return "progress";
    case 32651:
      return "help";
    default:
      return "basic";
  }
}
}  // namespace

// WebView2 的 deferral 必须恰好完成一次。Dart 抛错、超时和关页统一走空结果。
void Page::decide(const char* method, Map data, Decision done) {
  if (closed_) return done(V());
  auto id = ++nextDecision_;
  if (!SetTimer(window_, id, 15000, nullptr)) return done(V());
  pending_.emplace(id, std::move(done));
  auto complete = [weak = weak_from_this(), id](const V* answer) {
    if (auto page = weak.lock()) page->answer(id, answer ? *answer : V());
  };
  channel_.InvokeMethod(method, std::make_unique<V>(std::move(data)),
                        std::make_unique<flutter::MethodResultFunctions<V>>(
                            complete, [complete](auto&, auto&, auto*) { complete(nullptr); },
                            [complete] { complete(nullptr); }));
}

void Page::answer(UINT_PTR id, const V& response) {
  auto entry = pending_.extract(id);
  if (entry.empty()) return;
  KillTimer(window_, id);
  entry.mapped()(response);
}

void Page::expire(UINT_PTR token) {
  if (token & kPopup) {
    KillTimer(window_, token);
    owner_.adopt(static_cast<int>(token & ~kPopup), nullptr);
  } else
    answer(token, V());
}

void Page::progress(int value) {
  if (progress_ == value) return;
  progress_ = value;
  emit("progress", V(value));
}

void Page::navigation(ICoreWebView2NavigationStartingEventArgs* args) {
  Wide url;
  BOOL gesture = FALSE;
  args->get_Uri(&url.value);
  args->get_IsUserInitiated(&gesture);
  args->get_NavigationId(&navigation_);
  location_ = url.str();
  gesture_ = gesture != FALSE;
}

// NavigationStarting 早于应用的放行决策，同一次跳转还可能多次重定向。
// 确认换了文档再清理旧页面的桥、通知开始加载。
void Page::beginDocument() {
  if (document_ == navigation_) return;
  document_ = navigation_;
  emit("start", V(location_));
  progress(5);
}

void Page::cancelNavigation(uint64_t id) {
  if (closed_ || id != navigation_ || id == document_) return;
  // 仅忽略本次主动取消产生的 NavigationCompleted，原页面仍可继续完成加载。
  navigation_ = document_;
  location_ = source();
  gesture_ = false;
}

template <class Event>
auto Page::messages() {
  return Callback<Event>([weak = weak_from_this()](
                             auto* sender,
                             ICoreWebView2WebMessageReceivedEventArgs* args) -> HRESULT {
    auto page = weak.lock();
    if (!page || page->closed_) return S_OK;
    Wide body, url;
    if (FAILED(args->TryGetWebMessageAsString(&body.value)) || FAILED(args->get_Source(&url.value)))
      return S_OK;
    constexpr bool main = std::is_same_v<decltype(sender), Web*>;
    com_ptr<ICoreWebView2Frame2> frame;
    if constexpr (!main) {
      frame = hold(sender).try_as<ICoreWebView2Frame2>();
      if (!frame) return S_OK;
    }
    Map packet{{V("main"), V(main)}, {V("url"), V(url.str())}, {V("body"), V(body.str())}};
    auto respond = [weak, frame, id = page->document_](const V* result) {
      auto current = weak.lock();
      auto data = result ? std::get_if<std::string>(result) : nullptr;
      if (!data || !current || current->closed_ || id != current->document_) return;
      auto message = to_hstring(*data);
      if (frame)
        frame->PostWebMessageAsString(message.c_str());
      else
        current->web_->PostWebMessageAsString(message.c_str());
    };
    page->channel_.InvokeMethod(
        "message", std::make_unique<V>(std::move(packet)),
        std::make_unique<flutter::MethodResultFunctions<V>>(respond, nullptr, nullptr));
    return S_OK;
  });
}

void Page::listen() {
  EventRegistrationToken token{};
  check_hresult(web_->add_WebMessageReceived(
      messages<ICoreWebView2WebMessageReceivedEventHandler>().Get(), &token));
  web_->add_NavigationStarting(
      watch<ICoreWebView2NavigationStartingEventHandler>([](Page& p, auto* a) {
        p.navigation(a);
      }).Get(),
      &token);
  web_->add_ContentLoading(watch<ICoreWebView2ContentLoadingEventHandler>([](Page& p, auto* a) {
                             UINT64 id = 0;
                             a->get_NavigationId(&id);
                             if (id != p.navigation_) return;
                             p.beginDocument();
                             p.progress(35);
                             p.emit("commit", V(p.source()));
                           }).Get(),
                           &token);
  web_->add_SourceChanged(watch<ICoreWebView2SourceChangedEventHandler>([](Page& p, auto* a) {
                            BOOL changed = FALSE;
                            a->get_IsNewDocument(&changed);
                            if (changed) p.beginDocument();
                            p.emit("history", V(Map{{V("url"), V(p.source())}}));
                          }).Get(),
                          &token);
  web_->add_DocumentTitleChanged(
      watch<ICoreWebView2DocumentTitleChangedEventHandler>([](Page& p, auto*) {
        Wide title;
        p.web_->get_DocumentTitle(&title.value);
        p.emit("title", V(title.str()));
      }).Get(),
      &token);
  web_->add_NavigationCompleted(
      watch<ICoreWebView2NavigationCompletedEventHandler>([](Page& p, auto* a) {
        UINT64 id = 0;
        a->get_NavigationId(&id);
        if (id != p.navigation_) return;
        BOOL loaded = FALSE;
        a->get_IsSuccess(&loaded);
        COREWEBVIEW2_WEB_ERROR_STATUS status{};
        // HTTP 错误页和正文传输中断都可能返回 IsSuccess=false、错误码 0。
        // 当前文档已解析时，4xx/5xx 由 Page::response 上报，不再重复报网络错误。
        if (!loaded && SUCCEEDED(a->get_WebErrorStatus(&status)) &&
            status == COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN && p.domReadyNavigation_ == id)
          loaded = isHttpErrorResponse(a);
        if (loaded) p.beginDocument();
        p.progress(100);
        if (loaded) return p.emit("stop", V(p.source()));
        p.emit("error", V(Map{{V("main"), V(true)},
                              {V("url"), V(p.location_)},
                              {V("type"), V(errorName(status))},
                              {V("description"), V("WebView2 " + std::to_string(status))}}));
      }).Get(),
      &token);
  web_->add_ProcessFailed(watch<ICoreWebView2ProcessFailedEventHandler>([](Page& p, auto* a) {
                            COREWEBVIEW2_PROCESS_FAILED_KIND kind{};
                            a->get_ProcessFailedKind(&kind);
                            if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED ||
                                kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED)
                              p.emit("terminated");
                          }).Get(),
                          &token);
  web_->add_PermissionRequested(
      watch<ICoreWebView2PermissionRequestedEventHandler>([](Page&, auto* a) {
        a->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
      }).Get(),
      &token);
  web_->add_WindowCloseRequested(
      watch<ICoreWebView2WindowCloseRequestedEventHandler>([](Page& p, auto*) {
        p.emit("closed");
      }).Get(),
      &token);
  web_->add_NewWindowRequested(
      watch<ICoreWebView2NewWindowRequestedEventHandler>([](Page& p, auto* a) {
        a->put_Handled(TRUE);
        if (!flag(p.options_, "popup")) return;
        Wide url;
        BOOL gesture = FALSE;
        a->get_Uri(&url.value);
        a->get_IsUserInitiated(&gesture);
        com_ptr<ICoreWebView2Deferral> deferral;
        if (FAILED(a->GetDeferral(deferral.put()))) return;
        int id = ++p.owner_.nextWindow;
        p.owner_.popups.emplace(id, Popup{p.id_, hold(a), deferral});
        p.decide(
            "popup",
            {{V("windowId"), V(id)}, {V("url"), V(url.str())}, {V("gesture"), V(gesture != FALSE)}},
            [&p, id](const V& answer) {
              if (!p.owner_.popups.count(id)) return;
              if (!flag(answer) || !SetTimer(p.window_, kPopup | id, 30000, nullptr))
                p.owner_.adopt(id, nullptr);
            });
      }).Get(),
      &token);

  const bool all = flag(options_, "intercept");
  auto filter = [&](COREWEBVIEW2_WEB_RESOURCE_CONTEXT context) {
    if (auto latest = web_.try_as<ICoreWebView2_22>())
      return latest->AddWebResourceRequestedFilterWithRequestSourceKinds(
          L"*", context, COREWEBVIEW2_WEB_RESOURCE_REQUEST_SOURCE_KINDS_DOCUMENT);
    return web_->AddWebResourceRequestedFilter(L"*", context);
  };
  check_hresult(filter(all ? COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL
                           : COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT));
  if (!all && flag(options_, "blockImages")) filter(COREWEBVIEW2_WEB_RESOURCE_CONTEXT_IMAGE);
  check_hresult(web_->add_WebResourceRequested(
      watch<ICoreWebView2WebResourceRequestedEventHandler>([](Page& p, auto* a) {
        p.resource(a);
      }).Get(),
      &token));
  if (auto web = web_.try_as<ICoreWebView2_2>()) {
    web->add_DOMContentLoaded(
        watch<ICoreWebView2DOMContentLoadedEventHandler>([](Page& p, auto* a) {
          UINT64 id = 0;
          a->get_NavigationId(&id);
          if (id != p.navigation_) return;
          p.domReadyNavigation_ = id;
          p.progress(75);
        }).Get(),
        &token);
    if (flag(options_, "response") || flag(options_, "httpError"))
      web->add_WebResourceResponseReceived(
          watch<ICoreWebView2WebResourceResponseReceivedEventHandler>([](Page& p, auto* a) {
            p.response(a);
          }).Get(),
          &token);
  }
  if (auto web = web_.try_as<ICoreWebView2_4>()) {
    if (!flag(options_, "mainFrameBridge"))
      web->add_FrameCreated(
          watch<ICoreWebView2FrameCreatedEventHandler>([](Page& p, auto* a) {
            com_ptr<ICoreWebView2Frame> base;
            if (FAILED(a->get_Frame(base.put()))) return;
            if (auto frame = base.try_as<ICoreWebView2Frame2>()) {
              EventRegistrationToken token{};
              frame->add_WebMessageReceived(
                  p.messages<ICoreWebView2FrameWebMessageReceivedEventHandler>().Get(), &token);
            }
          }).Get(),
          &token);
    web->add_DownloadStarting(
        watch<ICoreWebView2DownloadStartingEventHandler>([](Page& p, auto* a) {
          a->put_Cancel(TRUE);
          a->put_Handled(TRUE);
          if (!flag(p.options_, "download")) return;
          com_ptr<ICoreWebView2DownloadOperation> op;
          if (FAILED(a->get_DownloadOperation(op.put()))) return;
          Wide url, mime, path;
          INT64 length = -1;
          op->get_Uri(&url.value);
          op->get_MimeType(&mime.value);
          op->get_TotalBytesToReceive(&length);
          a->get_ResultFilePath(&path.value);
          p.emit("download",
                 V(Map{{V("url"), V(url.str())},
                       {V("mimeType"), V(mime.str())},
                       {V("length"), V(length)},
                       {V("filename"),
                        path.value ? V(to_string(PathFindFileNameW(path.value))) : V()}}));
        }).Get(),
        &token);
  }
  if (auto web = web_.try_as<ICoreWebView2_14>(); web && flag(options_, "trust"))
    web->add_ServerCertificateErrorDetected(
        watch<ICoreWebView2ServerCertificateErrorDetectedEventHandler>([](Page& p, auto* a) {
          p.trust(a);
        }).Get(),
        &token);
  if (auto web = web_.try_as<ICoreWebView2_18>())
    web->add_LaunchingExternalUriScheme(
        watch<ICoreWebView2LaunchingExternalUriSchemeEventHandler>([](Page& p, auto* a) {
          // 自定义协议一律由应用决定如何打开，不交给系统再次启动。
          a->put_Cancel(TRUE);
          if (!flag(p.options_, "navigation")) return;
          Wide url;
          BOOL gesture = FALSE;
          a->get_Uri(&url.value);
          a->get_IsUserInitiated(&gesture);
          p.emit("navigate", V(Map{{V("url"), V(url.str())},
                                   {V("main"), V(true)},
                                   {V("gesture"), V(gesture != FALSE)}}));
        }).Get(),
        &token);
  if (composition_)
    composition_->add_CursorChanged(
        watch<ICoreWebView2CursorChangedEventHandler>([](Page& p, auto*) {
          UINT id = 0;
          p.composition_->get_SystemCursorId(&id);
          p.emit("cursor", V(cursorName(id)));
        }).Get(),
        &token);
}
}  // namespace flux
