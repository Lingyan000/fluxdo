#include <algorithm>
#include <cctype>
#include <ctime>
#include <map>
#include <memory>
#include <nlohmann/json.hpp>
#include <vector>

#include "cookie_manager.h"
#include "headless_in_app_webview/headless_in_app_webview_manager.h"
#include "in_app_browser/in_app_browser_manager.h"
#include "in_app_webview/in_app_webview_manager.h"
#include "utils/flutter.h"
#include "utils/log.h"
#include "utils/timer.h"
#include "utils/uri.h"


namespace flutter_inappwebview_plugin
{
  using namespace Microsoft::WRL;

  // 在创建 STA 线程上以单一 trackedControllers 节点表管理所有临时 ICoreWebView2Controller
  // （InFlight / PendingFallbackClose / ScheduledTimer 三态原地切换，零转移分配）。
  // 异步完成路径保留延迟 1 秒关闭语义，绝不在 CDP 回调返回前同步 Close；
  // 若 Timer::setTimeout 失败或抛异常，节点原地保留为 PendingFallbackClose 等 STA 排空或 shutdown 关闭一次；
  // 插件退出时 shutdown() 与 drainFallbackControllers() 均全程零堆分配，在宿主 HWND 销毁前统一收尾。
  struct CookieTempControllerCloseQueue
    : public std::enable_shared_from_this<CookieTempControllerCloseQueue>
  {
    enum class TrackedState {
      InFlight,
      PendingFallbackClose,
      ScheduledTimer,
    };

    struct TrackedController {
      TrackedState state = TrackedState::InFlight;
      UINT_PTR timerId = 0;
      wil::com_ptr<ICoreWebView2Controller> controller;
    };

    std::function<bool(std::function<void()>)> postToSta;
    bool disposed = false;
    bool fallbackDrainScheduled = false;
    uint64_t nextToken = 0;
    std::map<uint64_t, TrackedController> trackedControllers;

    bool isDisposed() const
    {
      return disposed;
    }

    // 临时控制器从 useTempWebView 取得起即分配唯一节点登记为 InFlight，后续状态流转不再分配新节点
    uint64_t registerInFlight(wil::com_ptr<ICoreWebView2Controller> controller)
    {
      if (!controller) {
        return 0;
      }
      if (disposed) {
        scheduleLateControllerClose(std::move(controller));
        return 0;
      }
      try {
        const uint64_t token = ++nextToken;
        trackedControllers.emplace(token, TrackedController{ TrackedState::InFlight, 0, std::move(controller) });
        return token;
      } catch (...) {
        OutputDebugStringA("[CookieManager] OOM registering in-flight temp controller\n");
        if (controller) {
          static_cast<void>(controller->Close());
        }
        return 0;
      }
    }

    void finishInFlightAndScheduleClose(uint64_t token) noexcept
    {
      if (token == 0) {
        return;
      }
      auto it = trackedControllers.find(token);
      if (it == trackedControllers.end() || it->second.state != TrackedState::InFlight) {
        // 已被 shutdown() 在宿主 HWND 存活期间同步关闭移除，或已进入关闭流转，直接返回
        return;
      }

      // 第一步（零内存分配、noexcept）：原地切换为 PendingFallbackClose，保证后续任何失败/OOM
      // 绝不丢失所有权、绝不重复关闭、也绝不在 CDP 回调栈同步触发 Close()。
      it->second.state = TrackedState::PendingFallbackClose;

      if (disposed) {
        return;
      }

      UINT_PTR timerId = 0;
      try {
        auto self = shared_from_this();
        // 保留在创建 STA 上延迟 1 秒关闭的既有语义，避免在 CDP 回调栈返回前同步 Close 崩溃
        timerId = Timer::setTimeout([self, token]()
          {
            auto found = self->trackedControllers.find(token);
            if (found != self->trackedControllers.end() &&
                found->second.state == TrackedState::ScheduledTimer) {
              auto ctrl = std::move(found->second.controller);
              self->trackedControllers.erase(found);
              if (ctrl) {
                failedLog(ctrl->Close());
              }
            }
            self->drainFallbackControllers();
          }, 1000);
      } catch (...) {
        OutputDebugStringA("[CookieManager] Exception scheduling temp controller timer\n");
        timerId = 0;
      }

      if (timerId != 0) {
        // 定时器登记成功：以 noexcept 原地更新为 ScheduledTimer
        it->second.timerId = timerId;
        it->second.state = TrackedState::ScheduledTimer;
        return;
      }

      // Timer::setTimeout 返回 0 或抛异常：节点已原地处于 PendingFallbackClose，
      // 尝试投递到同一 STA 消息循环排空，若投递失败则等下次操作/定时器/shutdown 兜底关闭一次。
      try {
        requestFallbackDrain();
      } catch (...) {
        OutputDebugStringA("[CookieManager] Exception requesting STA fallback drain\n");
      }
    }

    bool hasPendingFallback() const noexcept
    {
      for (const auto& entry : trackedControllers) {
        if (entry.second.state == TrackedState::PendingFallbackClose) {
          return true;
        }
      }
      return false;
    }

    void requestFallbackDrain()
    {
      if (!hasPendingFallback() || fallbackDrainScheduled || !postToSta) {
        return;
      }
      fallbackDrainScheduled = true;
      bool posted = false;
      try {
        auto self = shared_from_this();
        posted = postToSta([self]()
          {
            self->fallbackDrainScheduled = false;
            self->drainFallbackControllers();
          });
      } catch (...) {
        fallbackDrainScheduled = false;
        throw;
      }
      if (!posted) {
        fallbackDrainScheduled = false;
      }
    }

    // 全程零堆分配：逐个摘除 PendingFallbackClose 节点再关闭，防止 Close() 重入引起迭代器失效或双关
    void drainFallbackControllers() noexcept
    {
      for (;;) {
        wil::com_ptr<ICoreWebView2Controller> ctrl;
        for (auto it = trackedControllers.begin(); it != trackedControllers.end(); ++it) {
          if (it->second.state == TrackedState::PendingFallbackClose) {
            ctrl = std::move(it->second.controller);
            trackedControllers.erase(it);
            break;
          }
        }
        if (!ctrl) {
          break;
        }
        static_cast<void>(ctrl->Close());
      }
    }

    // 全程零堆分配：同步收尾所有 ScheduledTimer / PendingFallbackClose / InFlight 临时控制器
    // （此时在 ~FlutterInappwebviewWindowsPlugin 中，WebViewEnvironmentManager 宿主 HWND 仍存活）
    void shutdown() noexcept
    {
      disposed = true;
      fallbackDrainScheduled = false;
      while (!trackedControllers.empty()) {
        auto it = trackedControllers.begin();
        const UINT_PTR timerId = (it->second.state == TrackedState::ScheduledTimer) ? it->second.timerId : 0;
        auto ctrl = std::move(it->second.controller);
        trackedControllers.erase(it);
        if (timerId != 0) {
          Timer::clearTimeout(timerId);
        }
        if (ctrl) {
          static_cast<void>(ctrl->Close());
        }
      }
      postToSta = nullptr;
    }

    // 队列已关闭后的迟到临时控制器（尚未入表）：优先经 STA 延迟关闭，仅当消息循环不可达时直接关闭兜底
    void scheduleLateControllerClose(wil::com_ptr<ICoreWebView2Controller> controller) noexcept
    {
      if (!controller) {
        return;
      }
      try {
        if (postToSta) {
          bool posted = postToSta([ctrl = controller]()
            {
              if (ctrl) {
                failedLog(ctrl->Close());
              }
            });
          if (posted) {
            return;
          }
        }
        UINT_PTR timerId = Timer::setTimeout([ctrl = controller]()
          {
            if (ctrl) {
              failedLog(ctrl->Close());
            }
          }, 1000);
        if (timerId != 0) {
          return;
        }
      } catch (...) {
        OutputDebugStringA("[CookieManager] Exception in scheduleLateControllerClose\n");
      }
      static_cast<void>(controller->Close());
    }
  };

  namespace {
    // 每次 Cookie 原生操作的共享请求状态：
    // 1. 仅登记并归还本次新建的临时 ICoreWebView2Controller（由关闭队列统一追踪），页面 WebView 始终借用；
    // 2. 所有出口（正常完成、命中、未命中、同步/异步错误、JSON 异常）统一汇入 complete()；
    // 3. 完成标志在通知 Dart 前置位，保证每个 MethodResult 精确完成一次且不漏关临时控制器。
    template <typename T>
    struct CookieOperationState {
      std::shared_ptr<CookieTempControllerCloseQueue> closeQueue;
      std::function<void(const T&)> completionHandler;
      T defaultFailureValue;
      uint64_t inFlightControllerToken = 0;
      bool completed = false;

      CookieOperationState(
        std::shared_ptr<CookieTempControllerCloseQueue> queue,
        std::function<void(const T&)> handler,
        T failureValue)
        : closeQueue(std::move(queue)),
          completionHandler(std::move(handler)),
          defaultFailureValue(std::move(failureValue))
      {}

      ~CookieOperationState()
      {
        if (!completed) {
          complete(defaultFailureValue);
        }
        else if (inFlightControllerToken != 0 && closeQueue) {
          const uint64_t token = inFlightControllerToken;
          inFlightControllerToken = 0;
          closeQueue->finishInFlightAndScheduleClose(token);
        }
      }

      // 将新创建的临时 controller 立即登记至关闭队列在途表；
      // 返回 false 表示队列已退出或本操作已完成（此时 controller 已被安全安排关闭，调用方不得继续发起 CDP）。
      bool attachTempController(wil::com_ptr<ICoreWebView2Controller> controller)
      {
        if (!controller) {
          return false;
        }
        if (completed || !closeQueue || closeQueue->isDisposed()) {
          if (closeQueue) {
            closeQueue->scheduleLateControllerClose(std::move(controller));
          }
          else {
            static_cast<void>(controller->Close());
          }
          return false;
        }
        if (inFlightControllerToken != 0) {
          const uint64_t prevToken = inFlightControllerToken;
          inFlightControllerToken = 0;
          closeQueue->finishInFlightAndScheduleClose(prevToken);
        }
        inFlightControllerToken = closeQueue->registerInFlight(std::move(controller));
        return inFlightControllerToken != 0;
      }

      void complete(const T& value) noexcept
      {
        if (completed) {
          return;
        }
        // 在通知调用方前置位，防止重入导致重复回复或重复释放
        completed = true;

        auto handler = std::move(completionHandler);
        const uint64_t token = inFlightControllerToken;
        inFlightControllerToken = 0;

        if (handler) {
          try {
            handler(value);
          } catch (...) {
            OutputDebugStringA("[CookieManager] Exception thrown in completionHandler\n");
          }
        }

        if (token != 0 && closeQueue) {
          closeQueue->finishInFlightAndScheduleClose(token);
        }
      }
    };

    flutter::EncodableMap buildCookieEncodableMap(const nlohmann::json& jsonCookie)
    {
      return flutter::EncodableMap{
        {"name", jsonCookie.at("name").get<std::string>()},
        {"value", jsonCookie.at("value").get<std::string>()},
        {"domain", jsonCookie.at("domain").get<std::string>()},
        {"path", jsonCookie.at("path").get<std::string>()},
        {"expiresDate", jsonCookie.at("expires").get<int64_t>()},
        {"isHttpOnly", jsonCookie.at("httpOnly").get<bool>()},
        {"isSecure", jsonCookie.at("secure").get<bool>()},
        {"isSessionOnly", jsonCookie.at("session").get<bool>()},
        {"sameSite", jsonCookie.contains("sameSite") && jsonCookie.at("sameSite").is_string()
          ? make_fl_value(jsonCookie.at("sameSite").get<std::string>())
          : make_fl_value()}
      };
    }

    bool tryParseHttpsUrlContext(const std::string& url, std::string& hostOut, int& portOut)
    {
      try {
        winrt::Windows::Foundation::Uri const uri{ utf8_to_wide(url) };
        auto scheme = winrt::to_string(uri.SchemeName());
        std::transform(scheme.begin(), scheme.end(), scheme.begin(), [](unsigned char c) {
          return static_cast<char>(std::tolower(c));
        });
        if (scheme != "https") {
          return false;
        }
        auto host = winrt::to_string(uri.Host());
        if (host.empty()) {
          return false;
        }
        hostOut = std::move(host);
        portOut = uri.Port();
        return true;
      } catch (...) {
      }

      auto schemeEnd = url.find("://");
      if (schemeEnd == std::string::npos) {
        return false;
      }
      auto scheme = url.substr(0, schemeEnd);
      std::transform(scheme.begin(), scheme.end(), scheme.begin(), [](unsigned char c) {
        return static_cast<char>(std::tolower(c));
      });
      if (scheme != "https") {
        return false;
      }

      auto authorityStart = schemeEnd + 3;
      auto authorityEnd = url.find_first_of("/?#", authorityStart);
      auto authority = authorityEnd == std::string::npos
          ? url.substr(authorityStart)
          : url.substr(authorityStart, authorityEnd - authorityStart);
      auto atPos = authority.rfind('@');
      if (atPos != std::string::npos) {
        authority = authority.substr(atPos + 1);
      }
      if (authority.empty()) {
        return false;
      }

      portOut = 443;
      if (authority.front() == '[') {
        auto closeBracket = authority.find(']');
        if (closeBracket == std::string::npos) {
          return false;
        }
        hostOut = authority.substr(0, closeBracket + 1);
        if (closeBracket + 1 < authority.size() && authority[closeBracket + 1] == ':') {
          try {
            portOut = std::stoi(authority.substr(closeBracket + 2));
          } catch (...) {
            portOut = 443;
          }
        }
      } else {
        auto colonPos = authority.rfind(':');
        if (colonPos != std::string::npos) {
          hostOut = authority.substr(0, colonPos);
          try {
            portOut = std::stoi(authority.substr(colonPos + 1));
          } catch (...) {
            portOut = 443;
          }
        } else {
          hostOut = authority;
        }
      }
      return !hostOut.empty();
    }

    template <typename T, typename RunFn>
    void executeWithCookieWebView(
      std::shared_ptr<CookieOperationState<T>> state,
      WebViewEnvironment* webViewEnvironment,
      wil::com_ptr<ICoreWebView2> borrowedWebView,
      RunFn runWithWebView)
    {
      if (state->closeQueue && state->closeQueue->isDisposed()) {
        state->complete(state->defaultFailureValue);
        return;
      }

      if (borrowedWebView) {
        // 借用页面 WebView，不拥有其 controller，绝不关闭页面控制器
        try {
          runWithWebView(std::move(borrowedWebView));
        } catch (...) {
          OutputDebugStringA("[CookieManager] Exception dispatching CDP on borrowed WebView\n");
          state->complete(state->defaultFailureValue);
        }
        return;
      }

      if (!webViewEnvironment) {
        state->complete(state->defaultFailureValue);
        return;
      }

      webViewEnvironment->useTempWebView(
        [state, runWithWebView = std::move(runWithWebView)](
          wil::com_ptr<ICoreWebView2Controller> webViewController,
          wil::com_ptr<ICoreWebView2> webView)
        {
          try {
            // 立即将临时 controller 登记进关闭队列在途表；若队列已关闭则不再发起新 CDP
            if (!state->attachTempController(std::move(webViewController)) || !webView) {
              state->complete(state->defaultFailureValue);
              return;
            }
            runWithWebView(std::move(webView));
          } catch (...) {
            OutputDebugStringA("[CookieManager] Exception dispatching CDP on temp WebView\n");
            state->complete(state->defaultFailureValue);
          }
        });
    }

    void setCookieInternal(
      std::shared_ptr<CookieTempControllerCloseQueue> closeQueue,
      WebViewEnvironment* webViewEnvironment,
      wil::com_ptr<ICoreWebView2> borrowedWebView,
      const flutter::EncodableMap& map,
      std::function<void(const bool&)> completionHandler)
    {
      auto state = std::make_shared<CookieOperationState<bool>>(
        std::move(closeQueue), std::move(completionHandler), false);

      std::string parametersJson;
      try {
        auto url = get_fl_map_value<std::string>(map, "url");
        auto name = get_fl_map_value<std::string>(map, "name");
        auto value = get_fl_map_value<std::string>(map, "value");
        auto path = get_fl_map_value<std::string>(map, "path");
        auto domain = get_optional_fl_map_value<std::string>(map, "domain");
        auto expiresDate = get_optional_fl_map_value<int64_t>(map, "expiresDate");
        auto maxAge = get_optional_fl_map_value<int64_t>(map, "maxAge");
        auto isSecure = get_optional_fl_map_value<bool>(map, "isSecure");
        auto isHttpOnly = get_optional_fl_map_value<bool>(map, "isHttpOnly");
        auto sameSite = get_optional_fl_map_value<std::string>(map, "sameSite");

        nlohmann::json parameters = {
          {"name", name},
          {"value", value},
          {"path", path}
        };
        // Chromium 的 Network.setCookie 在收到 https:// 的 url 时会强制执行
        // secure = secure || source_url.SchemeIsCryptographic()，导致显式
        // isSecure=false 的 Cookie 被改写成 Secure=true。此时省略 url、改传
        // 显式 domain（带前导点为域 Cookie，无前导点为 host-only）与
        // sourceScheme=Secure，保留来源安全上下文且不改写 Secure 属性。
        bool omittedHttpsUrlForNonSecure = false;
        if (isSecure.has_value() && !isSecure.value()) {
          std::string urlHost;
          int urlPort = 0;
          if (tryParseHttpsUrlContext(url, urlHost, urlPort)) {
            const std::string effectiveDomain =
                (domain.has_value() && !domain->empty()) ? domain.value() : urlHost;
            if (!effectiveDomain.empty()) {
              parameters["domain"] = effectiveDomain;
              parameters["sourceScheme"] = "Secure";
              if (urlPort > 0) {
                parameters["sourcePort"] = urlPort;
              }
              omittedHttpsUrlForNonSecure = true;
            }
          }
        }
        if (!omittedHttpsUrlForNonSecure) {
          parameters["url"] = url;
          if (domain.has_value()) {
            parameters["domain"] = domain.value();
          }
        }
        if (expiresDate.has_value()) {
          parameters["expires"] = expiresDate.value() / 1000;
        }
        if (maxAge.has_value()) {
          // time(NULL) represents the current unix timestamp in seconds
          parameters["expires"] = time(NULL) + maxAge.value();
        }
        if (isSecure.has_value()) {
          parameters["secure"] = isSecure.value();
        }
        if (isHttpOnly.has_value()) {
          parameters["httpOnly"] = isHttpOnly.value();
        }
        if (sameSite.has_value()) {
          parameters["sameSite"] = sameSite.value();
        }
        parametersJson = parameters.dump();
      } catch (...) {
        OutputDebugStringA("[CookieManager] setCookie failed to build parameters\n");
        state->complete(false);
        return;
      }

      executeWithCookieWebView(state, webViewEnvironment, std::move(borrowedWebView),
        [state, parametersJson = std::move(parametersJson)](wil::com_ptr<ICoreWebView2> webView)
        {
          auto hr = webView->CallDevToolsProtocolMethod(
            L"Network.setCookie",
            utf8_to_wide(parametersJson).c_str(),
            Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
              [state](HRESULT errorCode, LPCWSTR returnObjectAsJson) -> HRESULT
              {
                bool success = false;
                try {
                  success = succeededOrLog(errorCode);
                  if (success && returnObjectAsJson != nullptr) {
                    nlohmann::json json = nlohmann::json::parse(wide_to_utf8(returnObjectAsJson));
                    if (json.is_object() && json.contains("success") && json["success"].is_boolean()) {
                      success = json["success"].get<bool>();
                      if (!success) {
                        debugLog("Network.setCookie returned success=false");
                      }
                    }
                  }
                } catch (...) {
                  success = false;
                  OutputDebugStringA("[CookieManager] Network.setCookie failed to parse response JSON\n");
                }
                state->complete(success);
                return S_OK;
              }).Get());

          if (failedAndLog(hr)) {
            state->complete(false);
          }
        });
    }

    void getCookieInternal(
      std::shared_ptr<CookieTempControllerCloseQueue> closeQueue,
      WebViewEnvironment* webViewEnvironment,
      wil::com_ptr<ICoreWebView2> borrowedWebView,
      const std::string& url,
      const std::string& name,
      std::function<void(const flutter::EncodableValue&)> completionHandler)
    {
      auto state = std::make_shared<CookieOperationState<flutter::EncodableValue>>(
        std::move(closeQueue), std::move(completionHandler), make_fl_value());

      nlohmann::json parameters = {
        {"urls", std::vector<std::string>{url}}
      };
      std::string parametersJson = parameters.dump();

      executeWithCookieWebView(state, webViewEnvironment, std::move(borrowedWebView),
        [state, name, parametersJson = std::move(parametersJson)](wil::com_ptr<ICoreWebView2> webView)
        {
          auto hr = webView->CallDevToolsProtocolMethod(
            L"Network.getCookies",
            utf8_to_wide(parametersJson).c_str(),
            Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
              [state, name](HRESULT errorCode, LPCWSTR returnObjectAsJson) -> HRESULT
              {
                flutter::EncodableValue matchedCookie = make_fl_value();
                try {
                  if (succeededOrLog(errorCode) && returnObjectAsJson != nullptr) {
                    nlohmann::json json = nlohmann::json::parse(wide_to_utf8(returnObjectAsJson));
                    if (json.is_object() && json.contains("cookies") && json["cookies"].is_array()) {
                      for (const auto& jsonCookie : json["cookies"]) {
                        if (!jsonCookie.is_object() || !jsonCookie.contains("name") || !jsonCookie["name"].is_string()) {
                          continue;
                        }
                        auto cookieName = jsonCookie["name"].get<std::string>();
                        if (string_equals(name, cookieName)) {
                          matchedCookie = buildCookieEncodableMap(jsonCookie);
                          break;
                        }
                      }
                    }
                  }
                } catch (...) {
                  OutputDebugStringA("[CookieManager] Network.getCookies failed to parse response JSON in getCookie\n");
                  matchedCookie = make_fl_value();
                }
                // 命中、未命中、错误与解析异常统一走一次性完成出口，确保临时控制器延迟关闭不被跳过
                state->complete(matchedCookie);
                return S_OK;
              }).Get());

          if (failedAndLog(hr)) {
            state->complete(make_fl_value());
          }
        });
    }

    void getCookiesInternal(
      std::shared_ptr<CookieTempControllerCloseQueue> closeQueue,
      WebViewEnvironment* webViewEnvironment,
      wil::com_ptr<ICoreWebView2> borrowedWebView,
      const std::string& url,
      std::function<void(const flutter::EncodableList&)> completionHandler)
    {
      auto state = std::make_shared<CookieOperationState<flutter::EncodableList>>(
        std::move(closeQueue), std::move(completionHandler), flutter::EncodableList{});

      nlohmann::json parameters = {
        {"urls", std::vector<std::string>{url}}
      };
      std::string parametersJson = parameters.dump();

      executeWithCookieWebView(state, webViewEnvironment, std::move(borrowedWebView),
        [state, parametersJson = std::move(parametersJson)](wil::com_ptr<ICoreWebView2> webView)
        {
          auto hr = webView->CallDevToolsProtocolMethod(
            L"Network.getCookies",
            utf8_to_wide(parametersJson).c_str(),
            Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
              [state](HRESULT errorCode, LPCWSTR returnObjectAsJson) -> HRESULT
              {
                flutter::EncodableList cookies = {};
                try {
                  if (succeededOrLog(errorCode) && returnObjectAsJson != nullptr) {
                    nlohmann::json json = nlohmann::json::parse(wide_to_utf8(returnObjectAsJson));
                    if (json.is_object() && json.contains("cookies") && json["cookies"].is_array()) {
                      for (const auto& jsonCookie : json["cookies"]) {
                        cookies.push_back(buildCookieEncodableMap(jsonCookie));
                      }
                    }
                  }
                } catch (...) {
                  OutputDebugStringA("[CookieManager] Network.getCookies failed to parse response JSON in getCookies\n");
                  cookies.clear();
                }
                state->complete(cookies);
                return S_OK;
              }).Get());

          if (failedAndLog(hr)) {
            state->complete({});
          }
        });
    }

    void deleteCookieInternal(
      std::shared_ptr<CookieTempControllerCloseQueue> closeQueue,
      WebViewEnvironment* webViewEnvironment,
      wil::com_ptr<ICoreWebView2> borrowedWebView,
      const std::string& url,
      const std::string& name,
      const std::string& path,
      const std::optional<std::string>& domain,
      std::function<void(const bool&)> completionHandler)
    {
      auto state = std::make_shared<CookieOperationState<bool>>(
        std::move(closeQueue), std::move(completionHandler), false);

      nlohmann::json parameters = {
        {"url", url},
        {"name", name},
        {"path", path}
      };
      if (domain.has_value()) {
        parameters["domain"] = domain.value();
      }
      std::string parametersJson = parameters.dump();

      executeWithCookieWebView(state, webViewEnvironment, std::move(borrowedWebView),
        [state, parametersJson = std::move(parametersJson)](wil::com_ptr<ICoreWebView2> webView)
        {
          auto hr = webView->CallDevToolsProtocolMethod(
            L"Network.deleteCookies",
            utf8_to_wide(parametersJson).c_str(),
            Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
              [state](HRESULT errorCode, LPCWSTR /*returnObjectAsJson*/) -> HRESULT
              {
                try {
                  state->complete(succeededOrLog(errorCode));
                } catch (...) {
                  OutputDebugStringA("[CookieManager] Exception in deleteCookie COM callback\n");
                  state->complete(false);
                }
                return S_OK;
              }).Get());

          if (failedAndLog(hr)) {
            state->complete(false);
          }
        });
    }

    void deleteCookiesInternal(
      std::shared_ptr<CookieTempControllerCloseQueue> closeQueue,
      WebViewEnvironment* webViewEnvironment,
      wil::com_ptr<ICoreWebView2> borrowedWebView,
      const std::string& url,
      const std::string& path,
      const std::optional<std::string>& domain,
      std::function<void(const bool&)> completionHandler)
    {
      auto state = std::make_shared<CookieOperationState<bool>>(
        std::move(closeQueue), std::move(completionHandler), false);

      nlohmann::json listParameters = {
        {"urls", std::vector<std::string>{url}}
      };
      std::string listParametersJson = listParameters.dump();

      // 单次批量删除全程复用同一个 WebView（页面借用或仅创建 1 个临时控制器），
      // 先完成枚举，再在同一 WebView 上并发执行全部子删除，批次结束后统一延迟关闭。
      executeWithCookieWebView(state, webViewEnvironment, std::move(borrowedWebView),
        [state, url, path, domain, listParametersJson = std::move(listParametersJson)](wil::com_ptr<ICoreWebView2> webView)
        {
          auto listHr = webView->CallDevToolsProtocolMethod(
            L"Network.getCookies",
            utf8_to_wide(listParametersJson).c_str(),
            Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
              [state, webView, url, path, domain](HRESULT errorCode, LPCWSTR returnObjectAsJson) -> HRESULT
              {
                struct BatchDeleteState {
                  std::shared_ptr<CookieOperationState<bool>> opState;
                  wil::com_ptr<ICoreWebView2> batchWebView;
                  size_t remaining = 0;
                  bool allSucceeded = true;

                  ~BatchDeleteState()
                  {
                    if (remaining > 0 && opState) {
                      batchWebView = nullptr;
                      opState->complete(false);
                    }
                  }

                  void onOneFinished(bool succeeded)
                  {
                    if (!succeeded) {
                      allSucceeded = false;
                    }
                    if (remaining == 0) {
                      return;
                    }
                    --remaining;
                    if (remaining == 0) {
                      batchWebView = nullptr;
                      opState->complete(allSucceeded);
                    }
                  }
                };

                std::shared_ptr<BatchDeleteState> batch;
                size_t totalSubDeletes = 0;
                size_t initiatedSubDeletes = 0;

                try {
                  bool enumSucceeded = false;
                  std::vector<std::string> cookieNames;

                  if (succeededOrLog(errorCode) && returnObjectAsJson != nullptr) {
                    nlohmann::json json = nlohmann::json::parse(wide_to_utf8(returnObjectAsJson));
                    if (json.is_object() && json.contains("cookies") && json["cookies"].is_array()) {
                      cookieNames.reserve(json["cookies"].size());
                      for (const auto& jsonCookie : json["cookies"]) {
                        cookieNames.push_back(jsonCookie.at("name").get<std::string>());
                      }
                      enumSucceeded = true;
                    }
                  }

                  // 区分“枚举失败”与“枚举成功但列表为空”
                  if (!enumSucceeded) {
                    state->complete(false);
                    return S_OK;
                  }
                  if (cookieNames.empty()) {
                    state->complete(true);
                    return S_OK;
                  }

                  batch = std::make_shared<BatchDeleteState>();
                  batch->opState = state;
                  batch->batchWebView = webView;
                  // 先设置全部子操作总数，再启动可能同步失败的逐项删除，防止中途提前完成
                  totalSubDeletes = cookieNames.size();
                  batch->remaining = totalSubDeletes;

                  for (const auto& cookieName : cookieNames) {
                    ++initiatedSubDeletes;
                    try {
                      nlohmann::json deleteParams = {
                        {"url", url},
                        {"name", cookieName},
                        {"path", path}
                      };
                      if (domain.has_value()) {
                        deleteParams["domain"] = domain.value();
                      }
                      const std::wstring wideParams = utf8_to_wide(deleteParams.dump());

                      auto deleteHr = webView->CallDevToolsProtocolMethod(
                        L"Network.deleteCookies",
                        wideParams.c_str(),
                        Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
                          [batch](HRESULT deleteErrorCode, LPCWSTR /*deleteReturnJson*/) -> HRESULT
                          {
                            try {
                              batch->onOneFinished(succeededOrLog(deleteErrorCode));
                            } catch (...) {
                              OutputDebugStringA("[CookieManager] Exception in deleteCookies sub-delete COM callback\n");
                              batch->onOneFinished(false);
                            }
                            return S_OK;
                          }).Get());

                      if (failedAndLog(deleteHr)) {
                        batch->onOneFinished(false);
                      }
                    } catch (...) {
                      OutputDebugStringA("[CookieManager] Exception dispatching sub-delete in deleteCookies\n");
                      batch->onOneFinished(false);
                    }
                  }
                } catch (...) {
                  OutputDebugStringA("[CookieManager] Exception in deleteCookies enumeration COM callback\n");
                  if (!batch) {
                    state->complete(false);
                  }
                  else {
                    // 把尚未派发的子删除全部记为失败；若已无在途子删除则立即完成收尾
                    while (initiatedSubDeletes < totalSubDeletes) {
                      ++initiatedSubDeletes;
                      batch->onOneFinished(false);
                    }
                  }
                }
                return S_OK;
              }).Get());

          if (failedAndLog(listHr)) {
            state->complete(false);
          }
        });
    }

    void deleteAllCookiesInternal(
      std::shared_ptr<CookieTempControllerCloseQueue> closeQueue,
      WebViewEnvironment* webViewEnvironment,
      std::function<void(const bool&)> completionHandler)
    {
      auto state = std::make_shared<CookieOperationState<bool>>(
        std::move(closeQueue), std::move(completionHandler), false);

      executeWithCookieWebView(state, webViewEnvironment, nullptr,
        [state](wil::com_ptr<ICoreWebView2> webView)
        {
          auto hr = webView->CallDevToolsProtocolMethod(
            L"Network.clearBrowserCookies",
            L"{}",
            Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
              [state](HRESULT errorCode, LPCWSTR /*returnObjectAsJson*/) -> HRESULT
              {
                try {
                  state->complete(succeededOrLog(errorCode));
                } catch (...) {
                  OutputDebugStringA("[CookieManager] Exception in deleteAllCookies COM callback\n");
                  state->complete(false);
                }
                return S_OK;
              }).Get());

          if (failedAndLog(hr)) {
            state->complete(false);
          }
        });
    }
  }

  CookieManager::CookieManager(const FlutterInappwebviewWindowsPlugin* plugin)
    : plugin(plugin),
    ChannelDelegate(plugin->registrar->messenger(), CookieManager::METHOD_CHANNEL_NAME_PREFIX),
    tempControllerQueue_(std::make_shared<CookieTempControllerCloseQueue>())
  {
    auto* envManager = (plugin && plugin->webViewEnvironmentManager) ? plugin->webViewEnvironmentManager.get() : nullptr;
    auto envManagerAliveGuard = envManager ? envManager->aliveGuard() : nullptr;
    tempControllerQueue_->postToSta = [envManager, envManagerAliveGuard](std::function<void()> cb) -> bool
    {
      if (!envManager || !envManagerAliveGuard || !*envManagerAliveGuard) {
        return false;
      }
      return envManager->postToSta(std::move(cb));
    };
  }

  void CookieManager::HandleMethodCall(const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    if (tempControllerQueue_) {
      tempControllerQueue_->drainFallbackControllers();
    }

    auto* argumentsPtr = std::get_if<flutter::EncodableMap>(method_call.arguments());
    if (!argumentsPtr) {
      result->Error("0", "Invalid arguments for CookieManager");
      return;
    }

    auto& arguments = *argumentsPtr;
    auto& methodName = method_call.method_name();

    auto webViewEnvironmentId = get_optional_fl_map_value<std::string>(arguments, "webViewEnvironmentId");

    auto webViewEnvironment = plugin && plugin->webViewEnvironmentManager && webViewEnvironmentId.has_value() && map_contains(plugin->webViewEnvironmentManager->webViewEnvironments, webViewEnvironmentId.value())
      ? plugin->webViewEnvironmentManager->webViewEnvironments.at(webViewEnvironmentId.value()).get() : nullptr;

    InAppWebView* webView = nullptr;
    auto webViewIdInt = get_optional_fl_map_value<int64_t>(arguments, "webViewId");
    auto webViewIdString = !webViewIdInt.has_value() ? get_optional_fl_map_value<std::string>(arguments, "webViewId") : std::optional<std::string>{};
    if (plugin) {
      if (webViewIdInt.has_value() && plugin->inAppWebViewManager && map_contains(plugin->inAppWebViewManager->webViews, static_cast<uint64_t>(webViewIdInt.value()))) {
        webView = plugin->inAppWebViewManager->webViews.at(static_cast<uint64_t>(webViewIdInt.value()))->view.get();
      }
      else if (webViewIdString.has_value()) {
        if (plugin->inAppWebViewManager && map_contains(plugin->inAppWebViewManager->keepAliveWebViews, webViewIdString.value())) {
          webView = plugin->inAppWebViewManager->keepAliveWebViews.at(webViewIdString.value())->view.get();
        }
        else if (plugin->headlessInAppWebViewManager && map_contains(plugin->headlessInAppWebViewManager->webViews, webViewIdString.value())) {
          webView = plugin->headlessInAppWebViewManager->webViews.at(webViewIdString.value())->webView.get();
        }
        else if (plugin->inAppBrowserManager && map_contains(plugin->inAppBrowserManager->browsers, webViewIdString.value())) {
          webView = plugin->inAppBrowserManager->browsers.at(webViewIdString.value())->webView.get();
        }
      }
    }

    // 跨异步边界前直接提取所需 COM 强引用与生命周期标记，严禁捕获裸 this 或裸页面指针
    wil::com_ptr<ICoreWebView2> borrowedWebView = (webView && webView->webView) ? webView->webView : nullptr;
    std::shared_ptr<bool> webViewAliveGuard = webView ? webView->aliveGuard : nullptr;
    auto cookieManagerAliveGuard = aliveGuard_;
    auto closeQueue = tempControllerQueue_;

    auto result_ = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(std::move(result));
    auto replied = std::make_shared<bool>(false);
    auto replySuccess = [result_, replied](const flutter::EncodableValue& value)
    {
      if (*replied) {
        return;
      }
      *replied = true;
      result_->Success(value);
    };
    auto replyError = [result_, replied](const std::string& code, const std::string& message)
    {
      if (*replied) {
        return;
      }
      *replied = true;
      result_->Error(code, message);
    };
    auto replyNotImplemented = [result_, replied]()
    {
      if (*replied) {
        return;
      }
      *replied = true;
      result_->NotImplemented();
    };

    auto callback = [cookieManagerAliveGuard, closeQueue, borrowedWebView, webViewAliveGuard, methodName, arguments, replySuccess, replyError, replyNotImplemented](WebViewEnvironment* resolvedEnvironment)
      {
        if (!*cookieManagerAliveGuard) {
          replyError("0", "CookieManager has been disposed!");
          return;
        }
        if (!resolvedEnvironment) {
          replyError("0", "Cannot obtain the WebViewEnvironment!");
          return;
        }

        // 若等待默认环境初始化期间原页面已关闭，放弃借用指针，安全退回临时 WebView
        wil::com_ptr<ICoreWebView2> activeBorrowedWebView =
          (borrowedWebView && (!webViewAliveGuard || *webViewAliveGuard)) ? borrowedWebView : nullptr;

        try {
          if (string_equals(methodName, "setCookie")) {
            setCookieInternal(closeQueue, resolvedEnvironment, std::move(activeBorrowedWebView), arguments,
              [replySuccess](const bool& created)
              {
                replySuccess(created);
              });
          }
          else if (string_equals(methodName, "getCookie")) {
            auto url = get_fl_map_value<std::string>(arguments, "url");
            auto name = get_fl_map_value<std::string>(arguments, "name");
            getCookieInternal(closeQueue, resolvedEnvironment, std::move(activeBorrowedWebView), url, name,
              [replySuccess](const flutter::EncodableValue& cookie)
              {
                replySuccess(cookie);
              });
          }
          else if (string_equals(methodName, "getCookies")) {
            auto url = get_fl_map_value<std::string>(arguments, "url");
            getCookiesInternal(closeQueue, resolvedEnvironment, std::move(activeBorrowedWebView), url,
              [replySuccess](const flutter::EncodableList& cookies)
              {
                replySuccess(cookies);
              });
          }
          else if (string_equals(methodName, "deleteCookie")) {
            auto url = get_fl_map_value<std::string>(arguments, "url");
            auto name = get_fl_map_value<std::string>(arguments, "name");
            auto path = get_fl_map_value<std::string>(arguments, "path");
            auto domain = get_optional_fl_map_value<std::string>(arguments, "domain");
            deleteCookieInternal(closeQueue, resolvedEnvironment, std::move(activeBorrowedWebView), url, name, path, domain,
              [replySuccess](const bool& deleted)
              {
                replySuccess(deleted);
              });
          }
          else if (string_equals(methodName, "deleteCookies")) {
            auto url = get_fl_map_value<std::string>(arguments, "url");
            auto path = get_fl_map_value<std::string>(arguments, "path");
            auto domain = get_optional_fl_map_value<std::string>(arguments, "domain");
            deleteCookiesInternal(closeQueue, resolvedEnvironment, std::move(activeBorrowedWebView), url, path, domain,
              [replySuccess](const bool& deleted)
              {
                replySuccess(deleted);
              });
          }
          else if (string_equals(methodName, "deleteAllCookies")) {
            deleteAllCookiesInternal(closeQueue, resolvedEnvironment,
              [replySuccess](const bool& deleted)
              {
                replySuccess(deleted);
              });
          }
          else {
            replyNotImplemented();
          }
        } catch (...) {
          OutputDebugStringA("[CookieManager] Exception in HandleMethodCall\n");
          try {
            replyError("0", "Invalid CookieManager arguments!");
          } catch (...) {
          }
        }
      };

    if (webViewEnvironment) {
      callback(webViewEnvironment);
    }
    else if (plugin && plugin->webViewEnvironmentManager) {
      plugin->webViewEnvironmentManager->createOrGetDefaultWebViewEnvironment(
        [callback = std::move(callback)](WebViewEnvironment* resolvedEnvironment)
        {
          callback(resolvedEnvironment);
        });
    }
    else {
      replyError("0", "Cannot obtain the WebViewEnvironment!");
    }
  }

  void CookieManager::setCookie(WebViewEnvironment* webViewEnvironment, InAppWebView* inAppWebView, const flutter::EncodableMap& map, std::function<void(const bool&)> completionHandler) const
  {
    if (!plugin || !plugin->webViewEnvironmentManager) {
      if (completionHandler) {
        completionHandler(false);
      }
      return;
    }
    wil::com_ptr<ICoreWebView2> borrowedWebView = (inAppWebView && inAppWebView->webView) ? inAppWebView->webView : nullptr;
    setCookieInternal(tempControllerQueue_, webViewEnvironment, std::move(borrowedWebView), map, std::move(completionHandler));
  }

  void CookieManager::getCookie(WebViewEnvironment* webViewEnvironment, InAppWebView* inAppWebView, const std::string& url, const std::string& name, std::function<void(const flutter::EncodableValue&)> completionHandler) const
  {
    if (!plugin || !plugin->webViewEnvironmentManager) {
      if (completionHandler) {
        completionHandler(make_fl_value());
      }
      return;
    }
    wil::com_ptr<ICoreWebView2> borrowedWebView = (inAppWebView && inAppWebView->webView) ? inAppWebView->webView : nullptr;
    getCookieInternal(tempControllerQueue_, webViewEnvironment, std::move(borrowedWebView), url, name, std::move(completionHandler));
  }

  void CookieManager::getCookies(WebViewEnvironment* webViewEnvironment, InAppWebView* inAppWebView, const std::string& url, std::function<void(const flutter::EncodableList&)> completionHandler) const
  {
    if (!plugin || !plugin->webViewEnvironmentManager) {
      if (completionHandler) {
        completionHandler({});
      }
      return;
    }
    wil::com_ptr<ICoreWebView2> borrowedWebView = (inAppWebView && inAppWebView->webView) ? inAppWebView->webView : nullptr;
    getCookiesInternal(tempControllerQueue_, webViewEnvironment, std::move(borrowedWebView), url, std::move(completionHandler));
  }

  void CookieManager::deleteCookie(WebViewEnvironment* webViewEnvironment, InAppWebView* inAppWebView, const std::string& url, const std::string& name, const std::string& path, const std::optional<std::string>& domain, std::function<void(const bool&)> completionHandler) const
  {
    if (!plugin || !plugin->webViewEnvironmentManager) {
      if (completionHandler) {
        completionHandler(false);
      }
      return;
    }
    wil::com_ptr<ICoreWebView2> borrowedWebView = (inAppWebView && inAppWebView->webView) ? inAppWebView->webView : nullptr;
    deleteCookieInternal(tempControllerQueue_, webViewEnvironment, std::move(borrowedWebView), url, name, path, domain, std::move(completionHandler));
  }

  void CookieManager::deleteCookies(WebViewEnvironment* webViewEnvironment, InAppWebView* inAppWebView, const std::string& url, const std::string& path, const std::optional<std::string>& domain, std::function<void(const bool&)> completionHandler) const
  {
    if (!plugin || !plugin->webViewEnvironmentManager) {
      if (completionHandler) {
        completionHandler(false);
      }
      return;
    }
    wil::com_ptr<ICoreWebView2> borrowedWebView = (inAppWebView && inAppWebView->webView) ? inAppWebView->webView : nullptr;
    deleteCookiesInternal(tempControllerQueue_, webViewEnvironment, std::move(borrowedWebView), url, path, domain, std::move(completionHandler));
  }

  void CookieManager::deleteAllCookies(WebViewEnvironment* webViewEnvironment, std::function<void(const bool&)> completionHandler)
  {
    if (!plugin || !plugin->webViewEnvironmentManager) {
      if (completionHandler) {
        completionHandler(false);
      }
      return;
    }
    deleteAllCookiesInternal(tempControllerQueue_, webViewEnvironment, std::move(completionHandler));
  }

  CookieManager::~CookieManager()
  {
    debugLog("dealloc CookieManager");
    *aliveGuard_ = false;
    if (tempControllerQueue_) {
      tempControllerQueue_->shutdown();
    }
    plugin = nullptr;
  }
}
