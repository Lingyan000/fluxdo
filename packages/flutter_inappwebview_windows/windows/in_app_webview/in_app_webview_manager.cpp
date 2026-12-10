#include <DispatcherQueue.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shlobj.h>
#include <wil/resource.h>
#include <windows.graphics.capture.h>

#include "../in_app_webview/in_app_webview_settings.h"
#include "../plugin_scripts_js/javascript_bridge_js.h"
#include "../types/url_request.h"
#include "../types/user_script.h"
#include "../utils/flutter.h"
#include "../utils/log.h"
#include "../utils/string.h"
#include "../utils/vector.h"
#include "../webview_environment/webview_environment_manager.h"
#include "in_app_webview_manager.h"

namespace flutter_inappwebview_plugin
{
  InAppWebViewManager::InAppWebViewManager(const FlutterInappwebviewWindowsPlugin* plugin)
    : plugin(plugin),
    ChannelDelegate(plugin->registrar->messenger(), InAppWebViewManager::METHOD_CHANNEL_NAME)
  {
    if (!rohelper_) {
      rohelper_ = std::make_unique<rx::RoHelper>(RO_INIT_SINGLETHREADED);

      if (rohelper_->WinRtAvailable()) {
        DispatcherQueueOptions options{ sizeof(DispatcherQueueOptions),
                                       DQTYPE_THREAD_CURRENT, DQTAT_COM_STA };

        if (FAILED(rohelper_->CreateDispatcherQueueController(
          options, dispatcher_queue_controller_.put()))) {
          std::cerr << "Creating DispatcherQueueController failed." << std::endl;
          return;
        }

        if (!isGraphicsCaptureSessionSupported()) {
          std::cerr << "Windows::Graphics::Capture::GraphicsCaptureSession is not "
            "supported."
            << std::endl;
          return;
        }

        graphics_context_ = std::make_unique<GraphicsContext>(rohelper_.get());
        compositor_ = graphics_context_->CreateCompositor();
        if (compositor_) {
          // fix for KernelBase.dll RaiseFailFastException
          // when app is closing
          compositor_->AddRef();
        }
        valid_ = graphics_context_->IsValid();
      }
    }

    windowClass_.lpszClassName = CustomPlatformView::CLASS_NAME;
    windowClass_.lpfnWndProc = &DefWindowProc;
    windowClass_.style |= CS_NOCLOSE;

    RegisterClass(&windowClass_);
  }

  void InAppWebViewManager::HandleMethodCall(const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    auto* arguments = std::get_if<flutter::EncodableMap>(method_call.arguments());
    auto& methodName = method_call.method_name();

    if (string_equals(methodName, "createInAppWebView")) {
      if (isSupported()) {
        createInAppWebView(arguments, std::move(result));
      }
      else {
        result->Error("0", "Creating an InAppWebView instance is not supported! Graphics Context is not valid!");
      }
    }
    else if (string_equals(methodName, "dispose")) {
      auto id = get_fl_map_value<int64_t>(*arguments, "id");
      if (map_contains(webViews, (uint64_t)id)) {
        auto platformView = webViews.at(id).get();
        if (platformView) {
          platformView->UnregisterMethodCallHandler();
        }
        webViews.erase(id);
      }
      result->Success();
    }
    else if (string_equals(methodName, "disposeKeepAlive")) {
      auto keepAliveId = get_fl_map_value<std::string>(*arguments, "keepAliveId");
      disposeKeepAlive(keepAliveId);
      result->Success();
    }
    else if (string_equals(methodName, "setJavaScriptBridgeName")) {
      auto bridgeName = get_fl_map_value<std::string>(*arguments, "bridgeName");
      JavaScriptBridgeJS::set_JAVASCRIPT_BRIDGE_NAME(bridgeName);
      result->Success();
    }
    else if (string_equals(methodName, "getJavaScriptBridgeName")) {
      result->Success(JavaScriptBridgeJS::get_JAVASCRIPT_BRIDGE_NAME());
    }
    else {
      result->NotImplemented();
    }
  }

  void InAppWebViewManager::createInAppWebView(const flutter::EncodableMap* arguments, std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    auto result_ = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(std::move(result));

    if (!arguments || !plugin || !plugin->registrar || !plugin->registrar->GetView()) {
      result_->Error("0", "Cannot create the InAppWebView instance!");
      return;
    }

    // 异步创建前同步校验并解析全部 Encodable 参数，防止畸形参数在 COM 回调中抛异常越界
    std::shared_ptr<InAppWebViewSettings> initialSettings;
    std::optional<std::shared_ptr<URLRequest>> urlRequest;
    std::optional<std::string> initialFile;
    std::optional<std::string> initialData;
    std::optional<std::vector<std::shared_ptr<UserScript>>> initialUserScripts;
    std::optional<std::string> webViewEnvironmentId;
    std::optional<std::string> keepAliveId;
    std::optional<int64_t> windowId;

    try {
      auto settingsMap = get_fl_map_value<flutter::EncodableMap>(*arguments, "initialSettings");
      initialSettings = std::make_shared<InAppWebViewSettings>(settingsMap);

      auto urlRequestMap = get_optional_fl_map_value<flutter::EncodableMap>(*arguments, "initialUrlRequest");
      if (urlRequestMap.has_value()) {
        urlRequest = std::make_shared<URLRequest>(urlRequestMap.value());
      }
      initialFile = get_optional_fl_map_value<std::string>(*arguments, "initialFile");
      auto initialDataMap = get_optional_fl_map_value<flutter::EncodableMap>(*arguments, "initialData");
      if (initialDataMap.has_value()) {
        initialData = get_fl_map_value<std::string>(initialDataMap.value(), "data");
      }
      auto initialUserScriptList = get_optional_fl_map_value<flutter::EncodableList>(*arguments, "initialUserScripts");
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
      webViewEnvironmentId = get_optional_fl_map_value<std::string>(*arguments, "webViewEnvironmentId");
      keepAliveId = get_optional_fl_map_value<std::string>(*arguments, "keepAliveId");
      windowId = get_optional_fl_map_value<int64_t>(*arguments, "windowId");
    } catch (...) {
      OutputDebugStringA("[InAppWebViewManager] Invalid arguments passed to createInAppWebView\n");
      result_->Error("0", "Invalid arguments for createInAppWebView!");
      return;
    }

    // keepAlive 命中时复用原 WebView 与其既有专用宿主窗口，不额外创建 Win32 HWND
    if (keepAliveId.has_value()) {
      auto existingIt = keepAliveWebViews.find(keepAliveId.value());
      if (existingIt != keepAliveWebViews.end()) {
        auto& existingPlatformView = existingIt->second;
        if (existingPlatformView && existingPlatformView->view) {
          auto webView = existingPlatformView->view;
          auto customPlatformView = std::make_unique<CustomPlatformView>(
            plugin->registrar->messenger(),
            plugin->registrar->texture_registrar(),
            graphics_context(),
            webView);
          if (!customPlatformView->Initialize() || !customPlatformView->IsValid()) {
            // 失败的新 wrapper 从未挂载视图回调（callbacks_attached_==false），析构不会影响原保活视图
            customPlatformView.reset();
            result_->Error("0", "Cannot recreate the InAppWebView texture!");
            return;
          }
          // 新 wrapper 初始化有效后，原地替换已有 map 槽位（零节点分配、noexcept），
          // 仅解绑旧 wrapper 自身通道与视图回调，保留 WebView 的 keepAliveId 通道。
          auto textureId = customPlatformView->texture_id();
          existingPlatformView->DetachWrapperHandlers();
          existingPlatformView->view.reset();
          existingIt->second = std::move(customPlatformView);
          result_->Success(textureId);
          return;
        }
        keepAliveWebViews.erase(existingIt);
      }
    }

    // 同一 keepAliveId 已有创建在途时立即拒绝并发重复创建，避免覆写通道或返回已销毁纹理
    if (keepAliveId.has_value() && pendingKeepAliveIds_.find(keepAliveId.value()) != pendingKeepAliveIds_.end()) {
      result_->Error("0", "An InAppWebView with this keepAliveId is already being created!");
      return;
    }

    HWND flutterViewHwnd = plugin->registrar->GetView()->GetNativeWindow();
    RECT bounds = {};
    GetClientRect(flutterViewHwnd, &bounds);

    wil::unique_hwnd hostHwnd(CreateWindowEx(0, windowClass_.lpszClassName, L"", 0, 0,
      0, bounds.right - bounds.left, bounds.bottom - bounds.top,
      flutterViewHwnd,
      nullptr,
      windowClass_.hInstance, nullptr));
    if (!hostHwnd) {
      debugLog("CreateWindowEx failed for InAppWebView");
      result_->Error("0", "Cannot create the InAppWebView instance!");
      return;
    }

    auto webViewEnvironment = plugin->webViewEnvironmentManager && webViewEnvironmentId.has_value() && map_contains(plugin->webViewEnvironmentManager->webViewEnvironments, webViewEnvironmentId.value())
      ? plugin->webViewEnvironmentManager->webViewEnvironments.at(webViewEnvironmentId.value()).get() : nullptr;

    // 共享请求状态在异步创建期间唯一持有专用宿主 HWND、keepAliveId 占位槽位与一次性回复出口；
    // 成功后仅移交一次给 InAppWebView，任何失败/异常或 manager 已销毁时均会先关 controller 再销毁 HWND。
    struct CreateInAppWebViewRequest {
      InAppWebViewManager* manager = nullptr;
      std::shared_ptr<bool> managerAliveGuard;
      std::optional<std::string> reservedKeepAliveId;
      bool keepAliveReserved = false;
      wil::unique_hwnd hwnd;
      std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
      bool completed = false;
      bool replied = false;

      ~CreateInAppWebViewRequest()
      {
        releaseKeepAliveReservation();
        if (!replied && result) {
          replied = true;
          result->Error("0", "Cannot create the InAppWebView instance!");
        }
      }

      void releaseKeepAliveReservation()
      {
        if (keepAliveReserved && reservedKeepAliveId.has_value() && managerAliveGuard && *managerAliveGuard && manager) {
          manager->pendingKeepAliveIds_.erase(*reservedKeepAliveId);
        }
        keepAliveReserved = false;
      }

      void replySuccess(int64_t textureId)
      {
        if (replied) {
          return;
        }
        replied = true;
        if (result) {
          result->Success(textureId);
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

    auto requestState = std::make_shared<CreateInAppWebViewRequest>();
    requestState->manager = this;
    requestState->managerAliveGuard = aliveGuard_;
    requestState->hwnd = std::move(hostHwnd);
    requestState->result = std::move(result_);
    if (keepAliveId.has_value()) {
      // 先在 RAII 守卫中拷贝保存 key 字符串再插入集合，插入成功后仅用 noexcept 布尔置位，防止永久占槽
      requestState->reservedKeepAliveId = keepAliveId;
      if (pendingKeepAliveIds_.insert(*requestState->reservedKeepAliveId).second) {
        requestState->keepAliveReserved = true;
      }
    }

    const HWND rawHostHwnd = requestState->hwnd.get();
    auto managerAliveGuard = aliveGuard_;

    InAppWebView::createInAppWebViewEnv(rawHostHwnd, true, webViewEnvironment, initialSettings,
      [this, managerAliveGuard, requestState, initialSettings, initialUserScripts, urlRequest, initialFile, initialData, keepAliveId, windowId](
        wil::com_ptr<ICoreWebView2Environment> webViewEnv,
        wil::com_ptr<ICoreWebView2Controller> webViewController,
        wil::com_ptr<ICoreWebView2CompositionController> webViewCompositionController)
      {
        CustomPlatformView* insertedPlatformView = nullptr;
        bool insertedKeepAlive = false;
        uint64_t insertedTextureKey = 0;

        auto rollbackInsertedPlatformView = [&]()
        {
          if (!insertedPlatformView || !*managerAliveGuard) {
            return;
          }
          if (insertedKeepAlive && keepAliveId.has_value()) {
            auto found = keepAliveWebViews.find(keepAliveId.value());
            if (found != keepAliveWebViews.end() && found->second.get() == insertedPlatformView) {
              found->second->UnregisterMethodCallHandler();
              keepAliveWebViews.erase(found);
            }
          }
          else {
            auto found = webViews.find(insertedTextureKey);
            if (found != webViews.end() && found->second.get() == insertedPlatformView) {
              found->second->UnregisterMethodCallHandler();
              webViews.erase(found);
            }
          }
          insertedPlatformView = nullptr;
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
            requestState->releaseKeepAliveReservation();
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

          if (!*managerAliveGuard || !plugin || !plugin->registrar || !webViewEnv || !webViewController || !webViewCompositionController || !requestState->hwnd) {
            cleanupAndFail("Cannot create the InAppWebView instance!");
            return;
          }

          InAppWebViewCreationParams params = {
            "",
            initialSettings,
            initialUserScripts
          };

          auto inAppWebView = std::make_unique<InAppWebView>(plugin, params, requestState->hwnd.get(), std::move(webViewEnv), std::move(webViewController), std::move(webViewCompositionController));
          if (!inAppWebView->isInitialized() || !inAppWebView->webView || !inAppWebView->surface()) {
            // 先销毁半初始化对象（内部关闭 controller 并释放 COM），再销毁尚未移交的专用 HWND
            inAppWebView.reset();
            requestState->releaseKeepAliveReservation();
            requestState->hwnd.reset();
            requestState->replyError("Cannot create the InAppWebView instance!");
            return;
          }

          // 校验全部通过后一次性移交专用宿主 HWND 所有权给唯一的 InAppWebView
          inAppWebView->setOwnedHostWindow(std::move(requestState->hwnd));

          auto customPlatformView = std::make_unique<CustomPlatformView>(
            plugin->registrar->messenger(),
            plugin->registrar->texture_registrar(),
            graphics_context(),
            std::move(inAppWebView));
          if (!customPlatformView->Initialize() || !customPlatformView->IsValid()) {
            customPlatformView.reset();
            requestState->releaseKeepAliveReservation();
            requestState->replyError("Cannot create the InAppWebView texture!");
            return;
          }

          auto textureId = customPlatformView->texture_id();
          CustomPlatformView* registeredPlatformView = nullptr;

          // 先成功插入 map 登记所有权，再注册通道与对外暴露；后续初始化若抛异常将由 catch 完整回滚擦除
          if (keepAliveId.has_value()) {
            auto [it, inserted] = keepAliveWebViews.emplace(keepAliveId.value(), std::move(customPlatformView));
            requestState->releaseKeepAliveReservation();
            if (!inserted) {
              customPlatformView.reset();
              requestState->replyError("An InAppWebView with this keepAliveId already exists!");
              return;
            }
            registeredPlatformView = it->second.get();
            insertedPlatformView = registeredPlatformView;
            insertedKeepAlive = true;
            registeredPlatformView->view->initChannel(keepAliveId.value(), std::nullopt);
          }
          else {
            insertedTextureKey = static_cast<uint64_t>(textureId);
            auto [it, inserted] = webViews.emplace(insertedTextureKey, std::move(customPlatformView));
            if (!inserted) {
              customPlatformView.reset();
              requestState->replyError("Cannot register the InAppWebView instance!");
              return;
            }
            registeredPlatformView = it->second.get();
            insertedPlatformView = registeredPlatformView;
            insertedKeepAlive = false;
            registeredPlatformView->view->initChannel(textureId, std::nullopt);
          }

          if (urlRequest.has_value()) {
            registeredPlatformView->view->loadUrl(urlRequest.value());
          }
          else if (initialFile.has_value()) {
            registeredPlatformView->view->loadFile(initialFile.value());
          }
          else if (initialData.has_value()) {
            registeredPlatformView->view->loadData(initialData.value());
          }

          if (windowId.has_value() && map_contains(windowWebViews, windowId.value())) {
            auto windowWebViewArgs = windowWebViews.at(windowId.value()).get();
            windowWebViewArgs->args->put_NewWindow(registeredPlatformView->view->webView.get());
            windowWebViewArgs->args->put_Handled(TRUE);
            windowWebViewArgs->deferral->Complete();
            windowWebViews.erase(windowId.value());
          }

          insertedPlatformView = nullptr;
          requestState->replySuccess(textureId);
        } catch (...) {
          OutputDebugStringA("[InAppWebViewManager] Exception thrown in createInAppWebView callback\n");
          rollbackInsertedPlatformView();
          requestState->releaseKeepAliveReservation();
          if (webViewController) {
            static_cast<void>(webViewController->Close());
          }
          webViewCompositionController = nullptr;
          webViewController = nullptr;
          webViewEnv = nullptr;
          requestState->hwnd.reset();
          try {
            requestState->replyError("Cannot create the InAppWebView instance!");
          } catch (...) {
          }
        }
      }
    );
  }

  void InAppWebViewManager::disposeKeepAlive(const std::string& keepAliveId)
  {
    if (map_contains(keepAliveWebViews, keepAliveId)) {
      auto platformView = keepAliveWebViews.at(keepAliveId).get();
      if (platformView) {
        platformView->UnregisterMethodCallHandler();
      }
      keepAliveWebViews.erase(keepAliveId);
    }
  }

  bool InAppWebViewManager::isGraphicsCaptureSessionSupported()
  {
    HSTRING className;
    HSTRING_HEADER classNameHeader;

    if (FAILED(rohelper_->GetStringReference(
      RuntimeClass_Windows_Graphics_Capture_GraphicsCaptureSession,
      &className, &classNameHeader))) {
      return false;
    }

    winrt::com_ptr<ABI::Windows::Graphics::Capture::IGraphicsCaptureSessionStatics>
      capture_session_statics;
    if (FAILED(rohelper_->GetActivationFactory(
      className,
      __uuidof(
        ABI::Windows::Graphics::Capture::IGraphicsCaptureSessionStatics),
      capture_session_statics.put_void())) || !capture_session_statics) {
      return false;
    }

    boolean is_supported = false;
    if (FAILED(capture_session_statics->IsSupported(&is_supported))) {
      return false;
    }

    return !!is_supported;
  }

  InAppWebViewManager::~InAppWebViewManager()
  {
    debugLog("dealloc InAppWebViewManager");
    *aliveGuard_ = false;
    pendingKeepAliveIds_.clear();
    webViews.clear();
    keepAliveWebViews.clear();
    windowWebViews.clear();
    UnregisterClass(windowClass_.lpszClassName, nullptr);
    plugin = nullptr;
  }
}
