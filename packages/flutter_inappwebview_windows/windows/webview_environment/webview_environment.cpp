#include <WebView2EnvironmentOptions.h>
#include <wil/wrl.h>

#include "../utils/log.h"
#include "webview_environment.h"

#include "webview_environment_manager.h"

namespace flutter_inappwebview_plugin
{
  using namespace Microsoft::WRL;

  WebViewEnvironment::WebViewEnvironment(const FlutterInappwebviewWindowsPlugin* plugin, const std::string& id, uint64_t generation, bool registerChannel)
    : plugin(plugin), id(id),
    channelDelegate((registerChannel && plugin && plugin->registrar)
      ? std::make_unique<WebViewEnvironmentChannelDelegate>(this, plugin->registrar->messenger())
      : nullptr),
    generation_(generation)
  {}

  void WebViewEnvironment::create(const std::unique_ptr<WebViewEnvironmentSettings> settings, const std::function<void(HRESULT)> completionHandler)
  {
    if (!plugin || !plugin->webViewEnvironmentManager) {
      if (completionHandler) {
        completionHandler(E_FAIL);
      }
      return;
    }

    auto hwnd = plugin->webViewEnvironmentManager->getHWND();
    if (!hwnd) {
      if (completionHandler) {
        completionHandler(E_FAIL);
      }
      return;
    }

    auto options = Make<CoreWebView2EnvironmentOptions>();
    if (!options) {
      if (completionHandler) {
        completionHandler(E_OUTOFMEMORY);
      }
      return;
    }
    if (settings) {
      if (settings->additionalBrowserArguments.has_value()) {
        options->put_AdditionalBrowserArguments(utf8_to_wide(settings->additionalBrowserArguments.value()).c_str());
      }
      if (settings->allowSingleSignOnUsingOSPrimaryAccount.has_value()) {
        options->put_AllowSingleSignOnUsingOSPrimaryAccount(settings->allowSingleSignOnUsingOSPrimaryAccount.value());
      }
      if (settings->language.has_value()) {
        options->put_Language(utf8_to_wide(settings->language.value()).c_str());
      }
      if (settings->targetCompatibleBrowserVersion.has_value()) {
        options->put_TargetCompatibleBrowserVersion(utf8_to_wide(settings->targetCompatibleBrowserVersion.value()).c_str());
      }
      wil::com_ptr<ICoreWebView2EnvironmentOptions2> options2;
      if (succeededOrLog(options->QueryInterface(IID_PPV_ARGS(&options2))) && settings->exclusiveUserDataFolderAccess.has_value()) {
        options2->put_ExclusiveUserDataFolderAccess(settings->exclusiveUserDataFolderAccess.value());
      }
      wil::com_ptr<ICoreWebView2EnvironmentOptions3> options3;
      if (succeededOrLog(options->QueryInterface(IID_PPV_ARGS(&options3))) && settings->isCustomCrashReportingEnabled.has_value()) {
        options3->put_IsCustomCrashReportingEnabled(settings->isCustomCrashReportingEnabled.value());
      }
      wil::com_ptr<ICoreWebView2EnvironmentOptions4> options4;
      if (succeededOrLog(options->QueryInterface(IID_PPV_ARGS(&options4))) && settings->customSchemeRegistrations.has_value()) {
        // ownedRegistrations 持有 COM 所有权，rawRegistrations 仅在 SetCustomSchemeRegistrations 调用期间借出裸指针
        std::vector<Microsoft::WRL::ComPtr<ICoreWebView2CustomSchemeRegistration>> ownedRegistrations;
        std::vector<ICoreWebView2CustomSchemeRegistration*> rawRegistrations;
        ownedRegistrations.reserve(settings->customSchemeRegistrations.value().size());
        rawRegistrations.reserve(settings->customSchemeRegistrations.value().size());
        for (const auto& customSchemeRegistration : settings->customSchemeRegistrations.value()) {
          if (!customSchemeRegistration) {
            continue;
          }
          auto registration = customSchemeRegistration->toWebView2CustomSchemeRegistration();
          if (registration) {
            rawRegistrations.push_back(registration.Get());
            ownedRegistrations.push_back(std::move(registration));
          }
        }
        failedLog(options4->SetCustomSchemeRegistrations(
          static_cast<UINT32>(rawRegistrations.size()),
          rawRegistrations.data()));
      }
      wil::com_ptr<ICoreWebView2EnvironmentOptions5> options5;
      if (succeededOrLog(options->QueryInterface(IID_PPV_ARGS(&options5))) && settings->enableTrackingPrevention.has_value()) {
        options5->put_EnableTrackingPrevention(settings->enableTrackingPrevention.value());
      }
      wil::com_ptr<ICoreWebView2EnvironmentOptions6> options6;
      if (succeededOrLog(options->QueryInterface(IID_PPV_ARGS(&options6))) && settings->areBrowserExtensionsEnabled.has_value()) {
        options6->put_AreBrowserExtensionsEnabled(settings->areBrowserExtensionsEnabled.value());
      }
      wil::com_ptr<ICoreWebView2EnvironmentOptions7> options7;
      if (succeededOrLog(options->QueryInterface(IID_PPV_ARGS(&options7)))) {
        if (settings->channelSearchKind.has_value()) {
          options7->put_ChannelSearchKind(static_cast<COREWEBVIEW2_CHANNEL_SEARCH_KIND>(settings->channelSearchKind.value()));
        }
        if (settings->releaseChannels.has_value()) {
          options7->put_ReleaseChannels(static_cast<COREWEBVIEW2_RELEASE_CHANNELS>(settings->releaseChannels.value()));
        }
      }
      wil::com_ptr<ICoreWebView2EnvironmentOptions8> options8;
      if (succeededOrLog(options->QueryInterface(IID_PPV_ARGS(&options8))) && settings->scrollbarStyle.has_value()) {
        options8->put_ScrollBarStyle(static_cast<COREWEBVIEW2_SCROLLBAR_STYLE>(settings->scrollbarStyle.value()));
      }
    }

    auto completed = std::make_shared<bool>(false);
    auto notifyCompletion = [completed, completionHandler](HRESULT hrResult)
    {
      if (*completed) {
        return;
      }
      *completed = true;
      if (completionHandler) {
        try {
          completionHandler(hrResult);
        } catch (...) {
          OutputDebugStringA("[WebViewEnvironment] Exception in create completionHandler\n");
        }
      }
    };

    auto envAliveGuard = aliveGuard_;
    auto hr = CreateCoreWebView2EnvironmentWithOptions(
      settings && settings->browserExecutableFolder.has_value() ? utf8_to_wide(settings->browserExecutableFolder.value()).c_str() : nullptr,
      settings && settings->userDataFolder.has_value() ? utf8_to_wide(settings->userDataFolder.value()).c_str() : nullptr,
      options.Get(),
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
        [this, envAliveGuard, notifyCompletion](HRESULT result, wil::com_ptr<ICoreWebView2Environment> environment) -> HRESULT
        {
          try {
            if (!*envAliveGuard) {
              notifyCompletion(E_ABORT);
              return S_OK;
            }

            if (succeededOrLog(result) && environment) {
              environment_ = std::move(environment);

              auto add_NewBrowserVersionAvailable_HResult = environment_->add_NewBrowserVersionAvailable(Callback<ICoreWebView2NewBrowserVersionAvailableEventHandler>(
                [this, envAliveGuard](ICoreWebView2Environment* /*sender*/, IUnknown* /*args*/) -> HRESULT
                {
                  try {
                    if (*envAliveGuard && channelDelegate) {
                      channelDelegate->onNewBrowserVersionAvailable();
                    }
                  } catch (...) {
                    OutputDebugStringA("[WebViewEnvironment] Exception in NewBrowserVersionAvailable callback\n");
                  }
                  return S_OK;
                }
              ).Get(), &newBrowserVersionAvailableToken_);
              failedLog(add_NewBrowserVersionAvailable_HResult);

              if (auto environment5 = environment_.try_query<ICoreWebView2Environment5>()) {
                auto add_BrowserProcessExited_HResult = environment5->add_BrowserProcessExited(Callback<ICoreWebView2BrowserProcessExitedEventHandler>(
                  [this, envAliveGuard](ICoreWebView2Environment* /*sender*/, ICoreWebView2BrowserProcessExitedEventArgs* args) -> HRESULT
                  {
                    try {
                      if (*envAliveGuard && channelDelegate && args) {
                        COREWEBVIEW2_BROWSER_PROCESS_EXIT_KIND exitKind;
                        std::optional<int64_t> kind = SUCCEEDED(args->get_BrowserProcessExitKind(&exitKind)) ? static_cast<int64_t>(exitKind) : std::optional<int64_t>{};

                        UINT32 pid;
                        std::optional<int64_t> processId = SUCCEEDED(args->get_BrowserProcessId(&pid)) ? static_cast<int64_t>(pid) : std::optional<int64_t>{};

                        auto browserProcessExitedDetail = std::make_shared<BrowserProcessExitedDetail>(kind, processId);
                        channelDelegate->onBrowserProcessExited(std::move(browserProcessExitedDetail));
                      }
                    } catch (...) {
                      OutputDebugStringA("[WebViewEnvironment] Exception in BrowserProcessExited callback\n");
                    }
                    return S_OK;
                  }
                ).Get(), &browserProcessExitedToken_);
                failedLog(add_BrowserProcessExited_HResult);
              }

              if (auto environment8 = environment_.try_query<ICoreWebView2Environment8>()) {
                auto add_ProcessInfosChanged_HResult = environment8->add_ProcessInfosChanged(Callback<ICoreWebView2ProcessInfosChangedEventHandler>(
                  [this, envAliveGuard, environment8](ICoreWebView2Environment* /*sender*/, IUnknown* /*args*/) -> HRESULT
                  {
                    try {
                      if (!*envAliveGuard || !environment_) {
                        return S_OK;
                      }
                      if (auto environment13 = environment_.try_query<ICoreWebView2Environment13>()) {
                        auto getHr = environment13->GetProcessExtendedInfos(Callback<ICoreWebView2GetProcessExtendedInfosCompletedHandler>(
                          [this, envAliveGuard](HRESULT error, wil::com_ptr<ICoreWebView2ProcessExtendedInfoCollection> processCollection) -> HRESULT
                          {
                            try {
                              if (*envAliveGuard && channelDelegate && succeededOrLog(error) && processCollection) {
                                auto browserProcessInfosChangedDetail = BrowserProcessInfosChangedDetail::fromICoreWebView2ProcessExtendedInfoCollection(processCollection);
                                channelDelegate->onProcessInfosChanged(std::move(browserProcessInfosChangedDetail));
                              }
                            } catch (...) {
                              OutputDebugStringA("[WebViewEnvironment] Exception in GetProcessExtendedInfos callback\n");
                            }
                            return S_OK;
                          }).Get());

                        if (succeededOrLog(getHr)) {
                          return S_OK;
                        }
                      }
                      wil::com_ptr<ICoreWebView2ProcessInfoCollection> processCollection;
                      if (*envAliveGuard && channelDelegate && succeededOrLog(environment8->GetProcessInfos(&processCollection))) {
                        auto browserProcessInfosChangedDetail = BrowserProcessInfosChangedDetail::fromICoreWebView2ProcessInfoCollection(processCollection);
                        channelDelegate->onProcessInfosChanged(std::move(browserProcessInfosChangedDetail));
                      }
                    } catch (...) {
                      OutputDebugStringA("[WebViewEnvironment] Exception in ProcessInfosChanged callback\n");
                    }
                    return S_OK;
                  }
                ).Get(), &processInfosChangedToken_);
                failedLog(add_ProcessInfosChanged_HResult);
              }

              notifyCompletion(S_OK);
            }
            else {
              notifyCompletion(FAILED(result) ? result : E_FAIL);
            }
          } catch (...) {
            OutputDebugStringA("[WebViewEnvironment] Exception in CreateCoreWebView2EnvironmentCompletedHandler\n");
            notifyCompletion(E_FAIL);
          }
          return S_OK;
        }).Get());

    if (failedAndLog(hr)) {
      notifyCompletion(hr);
    }
  }

  void WebViewEnvironment::useTempWebView(const std::function<void(wil::com_ptr<ICoreWebView2Controller>, wil::com_ptr<ICoreWebView2>)> completionHandler) const
  {
    if (!plugin || !plugin->webViewEnvironmentManager || !environment_) {
      if (completionHandler) {
        completionHandler(nullptr, nullptr);
      }
      return;
    }

    auto hwnd = plugin->webViewEnvironmentManager->getHWND();
    if (!hwnd) {
      if (completionHandler) {
        completionHandler(nullptr, nullptr);
      }
      return;
    }

    auto envManagerAliveGuard = plugin->webViewEnvironmentManager->aliveGuard();
    auto completed = std::make_shared<bool>(false);
    auto notify = [completed, completionHandler](
      wil::com_ptr<ICoreWebView2Controller> controller,
      wil::com_ptr<ICoreWebView2> coreWebView)
    {
      if (*completed) {
        if (controller) {
          failedLog(controller->Close());
        }
        return;
      }
      *completed = true;
      if (completionHandler) {
        try {
          completionHandler(std::move(controller), std::move(coreWebView));
        } catch (...) {
          OutputDebugStringA("[WebViewEnvironment] Exception in useTempWebView completionHandler\n");
        }
      }
      else if (controller) {
        // 无调用方接收所有权时，必须由本处兜底关闭 controller 防止泄漏
        static_cast<void>(controller->Close());
      }
    };

    // 不捕获裸 this；只要已取得 controller，必有唯一关闭责任人，且禁止异常越过 COM 边界
    auto hr = environment_->CreateCoreWebView2Controller(hwnd, Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
      [notify, envManagerAliveGuard](HRESULT result, wil::com_ptr<ICoreWebView2Controller> controller) -> HRESULT
      {
        try {
          if (failedAndLog(result) || !controller) {
            if (controller) {
              failedLog(controller->Close());
            }
            notify(nullptr, nullptr);
            return S_OK;
          }

          // 若环境管理器在 controller 异步创建期间已退出，直接关闭并拒绝再启动新操作
          if (!envManagerAliveGuard || !*envManagerAliveGuard) {
            failedLog(controller->Close());
            notify(nullptr, nullptr);
            return S_OK;
          }

          failedLog(controller->put_IsVisible(false));

          wil::com_ptr<ICoreWebView2> coreWebView;
          HRESULT webViewHr = controller->get_CoreWebView2(&coreWebView);
          if (failedAndLog(webViewHr) || !coreWebView) {
            failedLog(controller->Close());
            notify(nullptr, nullptr);
            return S_OK;
          }

          notify(std::move(controller), std::move(coreWebView));
        } catch (...) {
          OutputDebugStringA("[WebViewEnvironment] Exception in useTempWebView COM callback\n");
          if (controller) {
            static_cast<void>(controller->Close());
          }
          notify(nullptr, nullptr);
        }
        return S_OK;
      }).Get());

    if (failedAndLog(hr)) {
      notify(nullptr, nullptr);
    }
  }

  bool WebViewEnvironment::isInterfaceSupported(const std::string& interfaceName) const
  {
    if (!environment_) {
      return false;
    }

    if (starts_with(interfaceName, std::string{ "ICoreWebView2Environment" })) {
      switch (string_hash(interfaceName)) {
      case string_hash("ICoreWebView2Environment"):
        return environment_.try_query<ICoreWebView2Environment>() != nullptr;
      case string_hash("ICoreWebView2Environment2"):
        return environment_.try_query<ICoreWebView2Environment2>() != nullptr;
      case string_hash("ICoreWebView2Environment3"):
        return environment_.try_query<ICoreWebView2Environment3>() != nullptr;
      case string_hash("ICoreWebView2Environment4"):
        return environment_.try_query<ICoreWebView2Environment4>() != nullptr;
      case string_hash("ICoreWebView2Environment5"):
        return environment_.try_query<ICoreWebView2Environment5>() != nullptr;
      case string_hash("ICoreWebView2Environment6"):
        return environment_.try_query<ICoreWebView2Environment6>() != nullptr;
      case string_hash("ICoreWebView2Environment7"):
        return environment_.try_query<ICoreWebView2Environment7>() != nullptr;
      case string_hash("ICoreWebView2Environment8"):
        return environment_.try_query<ICoreWebView2Environment8>() != nullptr;
      case string_hash("ICoreWebView2Environment9"):
        return environment_.try_query<ICoreWebView2Environment9>() != nullptr;
      case string_hash("ICoreWebView2Environment10"):
        return environment_.try_query<ICoreWebView2Environment10>() != nullptr;
      case string_hash("ICoreWebView2Environment11"):
        return environment_.try_query<ICoreWebView2Environment11>() != nullptr;
      case string_hash("ICoreWebView2Environment12"):
        return environment_.try_query<ICoreWebView2Environment12>() != nullptr;
      case string_hash("ICoreWebView2Environment13"):
        return environment_.try_query<ICoreWebView2Environment13>() != nullptr;
      case string_hash("ICoreWebView2Environment14"):
        return environment_.try_query<ICoreWebView2Environment14>() != nullptr;
      default:
        return false;
      }
    }

    return false;
  }

  void WebViewEnvironment::getProcessInfos(const std::function<void(std::vector<std::shared_ptr<BrowserProcessInfo>>)> completionHandler) const
  {
    if (!environment_) {
      if (completionHandler) {
        completionHandler({});
      }
      return;
    }

    if (auto environment13 = environment_.try_query<ICoreWebView2Environment13>()) {
      auto hr = environment13->GetProcessExtendedInfos(Callback<ICoreWebView2GetProcessExtendedInfosCompletedHandler>(
        [completionHandler](HRESULT error, wil::com_ptr<ICoreWebView2ProcessExtendedInfoCollection> processCollection) -> HRESULT
        {
          std::vector<std::shared_ptr<BrowserProcessInfo>> processInfos = {};
          try {
            if (succeededOrLog(error) && processCollection) {
              auto browserProcessInfosChangedDetail = BrowserProcessInfosChangedDetail::fromICoreWebView2ProcessExtendedInfoCollection(processCollection);
              processInfos = browserProcessInfosChangedDetail->infos;
            }
          } catch (...) {
            OutputDebugStringA("[WebViewEnvironment] Exception in getProcessInfos callback\n");
            processInfos.clear();
          }
          if (completionHandler) {
            try {
              completionHandler(processInfos);
            } catch (...) {
              OutputDebugStringA("[WebViewEnvironment] Exception in getProcessInfos completionHandler\n");
            }
          }
          return S_OK;
        }).Get());

      if (succeededOrLog(hr)) {
        return;
      }
    }
    std::vector<std::shared_ptr<BrowserProcessInfo>> processInfos = {};
    if (auto environment8 = environment_.try_query<ICoreWebView2Environment8>()) {
      wil::com_ptr<ICoreWebView2ProcessInfoCollection> processCollection;
      if (succeededOrLog(environment8->GetProcessInfos(&processCollection))) {
        auto browserProcessInfosChangedDetail = BrowserProcessInfosChangedDetail::fromICoreWebView2ProcessInfoCollection(processCollection);
        processInfos = browserProcessInfosChangedDetail->infos;
      }
    }

    if (completionHandler) {
      completionHandler(processInfos);
    }
  }

  std::optional<std::string> WebViewEnvironment::getFailureReportFolderPath() const
  {
    if (!environment_) {
      return std::optional<std::string>{};
    }

    if (auto environment11 = environment_.try_query<ICoreWebView2Environment11>()) {
      wil::unique_cotaskmem_string failureReportFolderPath;
      if (succeededOrLog(environment11->get_FailureReportFolderPath(&failureReportFolderPath))) {
        return wide_to_utf8(failureReportFolderPath.get());
      }
    }

    return std::optional<std::string>{};
  }

  WebViewEnvironment::~WebViewEnvironment()
  {
    debugLog("dealloc WebViewEnvironment");
    *aliveGuard_ = false;
    // 幂等注销当前实例的通道 handler（ChannelDelegate 仅在自身仍注册时执行，且受 ShutdownScope 保护）
    if (channelDelegate) {
      channelDelegate->UnregisterMethodCallHandler();
    }
    if (environment_) {
      environment_->remove_NewBrowserVersionAvailable(newBrowserVersionAvailableToken_);
      if (auto environment5 = environment_.try_query<ICoreWebView2Environment5>()) {
        environment5->remove_BrowserProcessExited(browserProcessExitedToken_);
      }
      if (auto environment8 = environment_.try_query<ICoreWebView2Environment8>()) {
        environment8->remove_ProcessInfosChanged(processInfosChangedToken_);
      }
    }
    environment_ = nullptr;
  }
}
