#include <DispatcherQueue.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include "../in_app_webview/in_app_webview_settings.h"
#include "../utils/flutter.h"
#include "../utils/log.h"
#include "../utils/string.h"
#include "../utils/vector.h"
#include "webview_environment_manager.h"

namespace flutter_inappwebview_plugin
{
  WebViewEnvironmentManager::WebViewEnvironmentManager(const FlutterInappwebviewWindowsPlugin* plugin)
    : plugin(plugin),
    ChannelDelegate(plugin->registrar->messenger(), WebViewEnvironmentManager::METHOD_CHANNEL_NAME)
  {
    windowClass_.lpszClassName = WebViewEnvironmentManager::CLASS_NAME;
    windowClass_.lpfnWndProc = &WebViewEnvironmentManager::WndProc;

    RegisterClass(&windowClass_);

    hwnd_ = CreateWindowEx(0, windowClass_.lpszClassName, L"", 0, 0,
      0, 0, 0,
      plugin->registrar->GetView()->GetNativeWindow(),
      nullptr,
      windowClass_.hInstance, nullptr);
    if (hwnd_) {
      SetWindowLongPtr(hwnd_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
    }
  }

  LRESULT CALLBACK WebViewEnvironmentManager::WndProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) noexcept
  {
    if (message == kDrainCallbacksMessage) {
      auto* self = reinterpret_cast<WebViewEnvironmentManager*>(GetWindowLongPtr(hwnd, GWLP_USERDATA));
      if (self) {
        self->drainDeferredStaCallbacks();
      }
      return 0;
    }
    return DefWindowProc(hwnd, message, wparam, lparam);
  }

  bool WebViewEnvironmentManager::postToSta(std::function<void()> callback)
  {
    if (!hwnd_ || !callback) {
      return false;
    }
    deferredStaCallbacks_.push_back(std::move(callback));
    if (PostMessage(hwnd_, kDrainCallbacksMessage, 0, 0) == FALSE) {
      // 投递失败时立即撤回刚加入队列的闭包，避免连续失败时积累重复闭包
      deferredStaCallbacks_.pop_back();
      return false;
    }
    return true;
  }

  void WebViewEnvironmentManager::drainDeferredStaCallbacks()
  {
    auto callbacks = std::move(deferredStaCallbacks_);
    deferredStaCallbacks_.clear();
    for (auto& cb : callbacks) {
      if (cb) {
        try {
          cb();
        } catch (...) {
          OutputDebugStringA("[WebViewEnvironmentManager] Exception in deferred STA callback\n");
        }
      }
    }
  }

  void WebViewEnvironmentManager::HandleMethodCall(const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    auto* arguments = std::get_if<flutter::EncodableMap>(method_call.arguments());
    auto& methodName = method_call.method_name();

    if (string_equals(methodName, "create")) {
      if (!arguments) {
        result->Error("0", "Invalid arguments for WebViewEnvironment create!");
        return;
      }
      auto id = get_fl_map_value<std::string>(*arguments, "id");
      auto settingsMap = get_optional_fl_map_value<flutter::EncodableMap>(*arguments, "settings");
      auto settings = settingsMap.has_value() ? std::make_unique<WebViewEnvironmentSettings>(settingsMap.value()) : nullptr;
      createWebViewEnvironment(id, std::move(settings), std::move(result));
    }
    else if (string_equals(methodName, "getAvailableVersion")) {
      auto browserExecutableFolder = get_optional_fl_map_value<std::string>(*arguments, "browserExecutableFolder");
      result->Success(make_fl_value(getAvailableVersion(browserExecutableFolder)));
    }
    else if (string_equals(methodName, "compareBrowserVersions")) {
      auto version1 = get_fl_map_value<std::string>(*arguments, "version1");
      auto version2 = get_fl_map_value<std::string>(*arguments, "version2");
      result->Success(make_fl_value(compareBrowserVersions(version1, version2)));
    }
    else {
      result->NotImplemented();
    }
  }

  void WebViewEnvironmentManager::createWebViewEnvironment(const std::string& id, std::unique_ptr<WebViewEnvironmentSettings> settings, std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    auto result_ = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(std::move(result));

    if (!plugin || !plugin->registrar) {
      result_->Error("0", "Cannot create WebViewEnvironment!");
      return;
    }

    // 显式拒绝内部默认环境保留 ID "-1"（同时内部默认环境不注册对外通道，双保险隔离）
    if (id == WebViewEnvironment::DEFAULT_ENVIRONMENT_ID) {
      result_->Error("0", "Reserved WebViewEnvironment id is not allowed: " + id);
      return;
    }

    // 必须在构造 WebViewEnvironment（其内部会注册同名通道）前判重，
    // 防止重复 ID 覆盖已有有效环境的 MethodCallHandler。
    if (map_contains(webViewEnvironments, id)) {
      result_->Error("0", "WebViewEnvironment already exists: " + id);
      return;
    }

    const uint64_t expectedGeneration = ++nextEnvGeneration_;
    auto webViewEnvironment = std::make_unique<WebViewEnvironment>(plugin, id, expectedGeneration);
    auto [it, inserted] = webViewEnvironments.emplace(id, std::move(webViewEnvironment));
    if (!inserted) {
      result_->Error("0", "WebViewEnvironment already exists: " + id);
      return;
    }
    auto* expectedEnvironment = it->second.get();

    auto managerAliveGuard = aliveGuard_;
    expectedEnvironment->create(std::move(settings),
      [this, managerAliveGuard, id, expectedEnvironment, expectedGeneration, result_](HRESULT errorCode)
      {
        if (!*managerAliveGuard) {
          result_->Error("0", "WebViewEnvironmentManager has been disposed");
          return;
        }
        if (succeededOrLog(errorCode)) {
          result_->Success(true);
        }
        else {
          result_->Error("0", "Cannot create WebViewEnvironment: " + getHRMessage(errorCode));
          // 按实例指针与代次双重核对，仅当 map 中仍是本代失败实例时才注销通道并擦除，绝不误删同名新环境
          auto found = webViewEnvironments.find(id);
          if (found != webViewEnvironments.end() &&
              found->second.get() == expectedEnvironment &&
              found->second->generation() == expectedGeneration) {
            if (found->second->channelDelegate) {
              found->second->channelDelegate->UnregisterMethodCallHandler();
            }
            webViewEnvironments.erase(found);
          }
        }
      });
  }

  void WebViewEnvironmentManager::createOrGetDefaultWebViewEnvironment(const std::function<void(WebViewEnvironment*)> completionHandler)
  {
    // 只有默认环境完成异步初始化并持有有效 COM 环境后才直接复用，避免并发竞态拿到空环境
    if (defaultEnvironment_ && defaultEnvironment_->getEnvironment()) {
      if (completionHandler) {
        completionHandler(defaultEnvironment_.get());
      }
      return;
    }

    if (!plugin || !hwnd_) {
      if (completionHandler) {
        completionHandler(nullptr);
      }
      return;
    }

    if (completionHandler) {
      pendingDefaultEnvCallbacks_.push_back(completionHandler);
    }

    if (creatingDefaultEnvironment_) {
      return;
    }

    creatingDefaultEnvironment_ = true;
    // 内部默认环境仅用于 CookieManager 等内部复用，不注册对外实例通道，避免与命名环境通道冲突
    pendingDefaultEnvironment_ = std::make_unique<WebViewEnvironment>(
      plugin, WebViewEnvironment::DEFAULT_ENVIRONMENT_ID, 0, false);
    auto* creatingEnv = pendingDefaultEnvironment_.get();
    auto managerAliveGuard = aliveGuard_;

    creatingEnv->create(nullptr, [this, managerAliveGuard](HRESULT errorCode)
      {
        if (!*managerAliveGuard) {
          return;
        }

        creatingDefaultEnvironment_ = false;
        auto callbacks = std::move(pendingDefaultEnvCallbacks_);
        pendingDefaultEnvCallbacks_.clear();

        WebViewEnvironment* readyEnv = nullptr;
        if (succeededOrLog(errorCode) && pendingDefaultEnvironment_ && pendingDefaultEnvironment_->getEnvironment()) {
          defaultEnvironment_ = std::move(pendingDefaultEnvironment_);
          readyEnv = defaultEnvironment_.get();
        }
        else {
          // 失败时清空状态，保证后续请求可重试初始化
          pendingDefaultEnvironment_.reset();
          defaultEnvironment_.reset();
        }

        for (auto& cb : callbacks) {
          if (cb) {
            try {
              cb(*managerAliveGuard ? readyEnv : nullptr);
            } catch (...) {
              OutputDebugStringA("[WebViewEnvironmentManager] Exception in createOrGetDefaultWebViewEnvironment callback\n");
            }
          }
        }
      });
  }

  std::optional<std::string> WebViewEnvironmentManager::getAvailableVersion(std::optional<std::string> browserExecutableFolder)
  {
    wil::unique_cotaskmem_string versionInfo;
    if (succeededOrLog(GetAvailableCoreWebView2BrowserVersionString(browserExecutableFolder.has_value() ? utf8_to_wide(browserExecutableFolder.value()).c_str() : nullptr, &versionInfo))) {
      return wide_to_utf8(versionInfo.get());
    }
    return std::nullopt;
  }

  std::optional<int> WebViewEnvironmentManager::compareBrowserVersions(std::string version1, std::string version2)
  {
    int result = 0;
    if (succeededOrLog(CompareBrowserVersions(utf8_to_wide(version1).c_str(), utf8_to_wide(version2).c_str(), &result))) {
      return result;
    }
    return std::nullopt;
  }

  WebViewEnvironmentManager::~WebViewEnvironmentManager()
  {
    debugLog("dealloc WebViewEnvironmentManager");
    *aliveGuard_ = false;
    creatingDefaultEnvironment_ = false;
    if (hwnd_) {
      SetWindowLongPtr(hwnd_, GWLP_USERDATA, 0);
    }
    drainDeferredStaCallbacks();
    auto pendingCallbacks = std::move(pendingDefaultEnvCallbacks_);
    pendingDefaultEnvCallbacks_.clear();
    pendingDefaultEnvironment_.reset();
    defaultEnvironment_.reset();
    webViewEnvironments.clear();
    plugin = nullptr;
    for (auto& cb : pendingCallbacks) {
      if (cb) {
        try {
          cb(nullptr);
        } catch (...) {
          OutputDebugStringA("[WebViewEnvironmentManager] Exception in pending default environment callback during shutdown\n");
        }
      }
    }
    if (hwnd_) {
      DestroyWindow(hwnd_);
      hwnd_ = nullptr;
    }
  }
}