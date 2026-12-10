#include <DispatcherQueue.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shlobj.h>
#include <wil/resource.h>
#include <windows.graphics.capture.h>

#include "../in_app_webview/in_app_webview_settings.h"
#include "../types/size_2d.h"
#include "../types/url_request.h"
#include "../types/user_script.h"
#include "../utils/flutter.h"
#include "../utils/log.h"
#include "../utils/map.h"
#include "../utils/string.h"
#include "../utils/vector.h"
#include "../webview_environment/webview_environment_manager.h"
#include "headless_in_app_webview_manager.h"

namespace flutter_inappwebview_plugin
{
  HeadlessInAppWebViewManager::HeadlessInAppWebViewManager(const FlutterInappwebviewWindowsPlugin* plugin)
    : plugin(plugin),
    ChannelDelegate(plugin->registrar->messenger(), HeadlessInAppWebViewManager::METHOD_CHANNEL_NAME)
  {
    windowClass_.lpszClassName = HeadlessInAppWebView::CLASS_NAME;
    windowClass_.lpfnWndProc = &DefWindowProc;

    RegisterClass(&windowClass_);
  }

  void HeadlessInAppWebViewManager::HandleMethodCall(const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    auto* arguments = std::get_if<flutter::EncodableMap>(method_call.arguments());
    auto& methodName = method_call.method_name();

    if (string_equals(methodName, "run")) {
      run(arguments, std::move(result));
    }
    else {
      result->NotImplemented();
    }
  }

  void HeadlessInAppWebViewManager::run(const flutter::EncodableMap* arguments, std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    auto result_ = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(std::move(result));

    if (!arguments || !plugin || !plugin->registrar || !plugin->registrar->GetView()) {
      result_->Error("0", "Cannot create the HeadlessInAppWebView instance!");
      return;
    }

    // 异步创建前同步校验并解析全部 Encodable 参数，防止畸形参数在 COM 回调中抛异常越界
    std::string id;
    std::shared_ptr<Size2D> initialSize;
    std::shared_ptr<InAppWebViewSettings> initialSettings;
    std::optional<std::shared_ptr<URLRequest>> urlRequest;
    std::optional<std::string> initialFile;
    std::optional<std::string> initialData;
    std::optional<std::vector<std::shared_ptr<UserScript>>> initialUserScripts;
    std::optional<std::string> webViewEnvironmentId;

    try {
      id = get_fl_map_value<std::string>(*arguments, "id");
      auto params = get_fl_map_value<flutter::EncodableMap>(*arguments, "params");

      initialSize = std::make_shared<Size2D>(get_fl_map_value<flutter::EncodableMap>(params, "initialSize"));
      auto settingsMap = get_fl_map_value<flutter::EncodableMap>(params, "initialSettings");
      initialSettings = std::make_shared<InAppWebViewSettings>(settingsMap);

      auto urlRequestMap = get_optional_fl_map_value<flutter::EncodableMap>(params, "initialUrlRequest");
      if (urlRequestMap.has_value()) {
        urlRequest = std::make_shared<URLRequest>(urlRequestMap.value());
      }
      initialFile = get_optional_fl_map_value<std::string>(params, "initialFile");
      auto initialDataMap = get_optional_fl_map_value<flutter::EncodableMap>(params, "initialData");
      if (initialDataMap.has_value()) {
        initialData = get_fl_map_value<std::string>(initialDataMap.value(), "data");
      }
      auto initialUserScriptList = get_optional_fl_map_value<flutter::EncodableList>(params, "initialUserScripts");
      if (initialUserScriptList.has_value()) {
        std::vector<std::shared_ptr<UserScript>> scripts;
        scripts.reserve(initialUserScriptList.value().size());
        for (const auto& item : initialUserScriptList.value()) {
          const auto* scriptMap = std::get_if<flutter::EncodableMap>(&item);
          if (!scriptMap) {
            result_->Error("0", "Invalid initialUserScripts argument!");
            return;
          }
          scripts.push_back(std::make_shared<UserScript>(*scriptMap));
        }
        initialUserScripts = std::move(scripts);
      }
      webViewEnvironmentId = get_optional_fl_map_value<std::string>(params, "webViewEnvironmentId");
    } catch (...) {
      OutputDebugStringA("[HeadlessInAppWebViewManager] Invalid arguments passed to run\n");
      result_->Error("0", "Invalid arguments for HeadlessInAppWebView!");
      return;
    }

    if (map_contains(webViews, id)) {
      result_->Error("0", "HeadlessInAppWebView already exists: " + id);
      return;
    }

    HWND flutterViewHwnd = plugin->registrar->GetView()->GetNativeWindow();
    RECT bounds = {};
    GetClientRect(flutterViewHwnd, &bounds);

    auto initialWidth = initialSize->width >= 0 ? initialSize->width : bounds.right - bounds.left;
    auto initialHeight = initialSize->height >= 0 ? initialSize->height : bounds.bottom - bounds.top;

    wil::unique_hwnd hostHwnd(CreateWindowEx(0, windowClass_.lpszClassName, L"", 0, 0,
      0, static_cast<int>(initialWidth), static_cast<int>(initialHeight),
      flutterViewHwnd,
      nullptr,
      windowClass_.hInstance, nullptr));
    if (!hostHwnd) {
      debugLog("CreateWindowEx failed for HeadlessInAppWebView");
      result_->Error("0", "Cannot create the HeadlessInAppWebView instance!");
      return;
    }

    auto webViewEnvironment = plugin->webViewEnvironmentManager && webViewEnvironmentId.has_value() && map_contains(plugin->webViewEnvironmentManager->webViewEnvironments, webViewEnvironmentId.value())
      ? plugin->webViewEnvironmentManager->webViewEnvironments.at(webViewEnvironmentId.value()).get() : nullptr;

    // 共享请求状态在异步创建期间唯一持有专用隐藏窗口 HWND 与一次性回复出口；
    // 成功后仅移交一次给 InAppWebView，失败/异常或 manager 已销毁时先关闭 controller 再销毁 HWND。
    struct CreateHeadlessWebViewRequest {
      wil::unique_hwnd hwnd;
      std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
      bool completed = false;
      bool replied = false;

      ~CreateHeadlessWebViewRequest()
      {
        if (!replied && result) {
          replied = true;
          result->Error("0", "Cannot create the HeadlessInAppWebView instance!");
        }
      }

      void replySuccess()
      {
        if (replied) {
          return;
        }
        replied = true;
        if (result) {
          result->Success(true);
        }
      }

      void replyError(const std::string& message)
      {
        if (replied) {
          return;
        }
        replied = true;
        if (result) {
          result->Error("0", message);
        }
      }
    };
    auto requestState = std::make_shared<CreateHeadlessWebViewRequest>();
    requestState->hwnd = std::move(hostHwnd);
    requestState->result = std::move(result_);

    const HWND rawHostHwnd = requestState->hwnd.get();
    auto managerAliveGuard = aliveGuard_;

    InAppWebView::createInAppWebViewEnv(rawHostHwnd, false, webViewEnvironment, initialSettings,
      [this, managerAliveGuard, requestState, id, initialSize, initialSettings, initialUserScripts, urlRequest, initialFile, initialData](
        wil::com_ptr<ICoreWebView2Environment> webViewEnv,
        wil::com_ptr<ICoreWebView2Controller> webViewController,
        wil::com_ptr<ICoreWebView2CompositionController> webViewCompositionController)
      {
        HeadlessInAppWebView* insertedHeadless = nullptr;
        auto rollbackInsertedHeadless = [&]()
        {
          if (!insertedHeadless || !*managerAliveGuard) {
            return;
          }
          auto found = webViews.find(id);
          if (found != webViews.end() && found->second.get() == insertedHeadless) {
            if (found->second->channelDelegate) {
              found->second->channelDelegate->UnregisterMethodCallHandler();
            }
            if (found->second->webView && found->second->webView->channelDelegate) {
              found->second->webView->channelDelegate->UnregisterMethodCallHandler();
            }
            webViews.erase(found);
          }
          insertedHeadless = nullptr;
        };

        try {
          if (requestState->completed) {
            if (webViewController) {
              failedLog(webViewController->Close());
            }
            return;
          }
          requestState->completed = true;

          auto cleanupAndFail = [&](const std::string& message)
          {
            // 先在创建线程关闭已取得的 controller 并释放 COM，再销毁专用宿主 HWND
            if (webViewController) {
              failedLog(webViewController->Close());
            }
            webViewCompositionController = nullptr;
            webViewController = nullptr;
            webViewEnv = nullptr;
            requestState->hwnd.reset();
            requestState->replyError(message);
          };

          if (!*managerAliveGuard || !plugin || !plugin->registrar || !webViewEnv || !webViewController || !requestState->hwnd) {
            cleanupAndFail("Cannot create the HeadlessInAppWebView instance!");
            return;
          }

          if (map_contains(webViews, id)) {
            cleanupAndFail("HeadlessInAppWebView already exists: " + id);
            return;
          }

          InAppWebViewCreationParams webViewParams = {
            id,
            initialSettings,
            initialUserScripts
          };

          const HWND hostWindowHandle = requestState->hwnd.get();
          auto inAppWebView = std::make_unique<InAppWebView>(plugin, webViewParams, hostWindowHandle,
            std::move(webViewEnv), std::move(webViewController), nullptr);
          if (!inAppWebView->isInitialized() || !inAppWebView->webView) {
            inAppWebView.reset();
            requestState->hwnd.reset();
            requestState->replyError("Cannot create the HeadlessInAppWebView instance!");
            return;
          }

          // 唯一移交给 InAppWebView，由 ~InAppWebView() 先 Close controller 后销毁，
          // HeadlessInAppWebView 仅借用句柄执行 ShowWindow(SW_HIDE)，绝不重复销毁。
          inAppWebView->setOwnedHostWindow(std::move(requestState->hwnd));

          HeadlessInAppWebViewCreationParams headlessParams = {
            id,
            initialSize
          };

          auto headlessInAppWebView = std::make_unique<HeadlessInAppWebView>(plugin,
            headlessParams,
            hostWindowHandle,
            std::move(inAppWebView));

          auto [it, inserted] = webViews.emplace(id, std::move(headlessInAppWebView));
          if (!inserted) {
            headlessInAppWebView.reset();
            requestState->replyError("HeadlessInAppWebView already exists: " + id);
            return;
          }

          auto* registered = it->second.get();
          insertedHeadless = registered;
          registered->webView->initChannel(std::nullopt, std::nullopt);

          if (registered->channelDelegate) {
            registered->channelDelegate->onWebViewCreated();
          }

          if (urlRequest.has_value()) {
            registered->webView->loadUrl(urlRequest.value());
          }
          else if (initialFile.has_value()) {
            registered->webView->loadFile(initialFile.value());
          }
          else if (initialData.has_value()) {
            registered->webView->loadData(initialData.value());
          }

          insertedHeadless = nullptr;
          requestState->replySuccess();
        } catch (...) {
          OutputDebugStringA("[HeadlessInAppWebViewManager] Exception thrown in run callback\n");
          rollbackInsertedHeadless();
          if (webViewController) {
            static_cast<void>(webViewController->Close());
          }
          webViewCompositionController = nullptr;
          webViewController = nullptr;
          webViewEnv = nullptr;
          requestState->hwnd.reset();
          try {
            requestState->replyError("Cannot create the HeadlessInAppWebView instance!");
          } catch (...) {
          }
        }
      }
    );
  }

  HeadlessInAppWebViewManager::~HeadlessInAppWebViewManager()
  {
    debugLog("dealloc HeadlessInAppWebViewManager");
    *aliveGuard_ = false;
    webViews.clear();
    UnregisterClass(windowClass_.lpszClassName, nullptr);
    plugin = nullptr;
  }
}