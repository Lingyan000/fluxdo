#include <combaseapi.h>
#include <cstring>
#include <cwchar>
#include <new>
#include <string>
#include <vector>
#include <wrl/implements.h>

#include "../utils/flutter.h"
#include "../utils/log.h"
#include "../utils/strconv.h"
#include "custom_scheme_registration.h"

namespace flutter_inappwebview_plugin
{
  namespace {
    LPWSTR copyWideStringToCoTaskMem(const std::wstring& value)
    {
      const size_t charCount = value.size() + 1;
      if (charCount > (static_cast<size_t>(-1) / sizeof(wchar_t))) {
        return nullptr;
      }
      auto* buffer = static_cast<LPWSTR>(CoTaskMemAlloc(charCount * sizeof(wchar_t)));
      if (!buffer) {
        return nullptr;
      }
      std::wmemcpy(buffer, value.c_str(), charCount);
      return buffer;
    }

    // 本地安全 COM 实现：绕开 WebView2EnvironmentOptions.h 中
    // CoreWebView2CustomSchemeRegistrationBase::SetAllowedOrigins 在分配失败路径
    // delete[] m_allowedOrigins 后未置空指针导致析构 double-delete 的 SDK 缺陷。
    class SafeCustomSchemeRegistration final
      : public Microsoft::WRL::RuntimeClass<
          Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
          ICoreWebView2CustomSchemeRegistration>
    {
    public:
      explicit SafeCustomSchemeRegistration(std::wstring schemeName)
        : schemeName_(std::move(schemeName))
      {}

      HRESULT STDMETHODCALLTYPE get_SchemeName(LPWSTR* schemeName) override
      {
        if (!schemeName) {
          return E_POINTER;
        }
        *schemeName = copyWideStringToCoTaskMem(schemeName_);
        if (!*schemeName) {
          return E_OUTOFMEMORY;
        }
        return S_OK;
      }

      HRESULT STDMETHODCALLTYPE get_TreatAsSecure(BOOL* treatAsSecure) override
      {
        if (!treatAsSecure) {
          return E_POINTER;
        }
        *treatAsSecure = treatAsSecure_;
        return S_OK;
      }

      HRESULT STDMETHODCALLTYPE put_TreatAsSecure(BOOL treatAsSecure) override
      {
        treatAsSecure_ = treatAsSecure ? TRUE : FALSE;
        return S_OK;
      }

      HRESULT STDMETHODCALLTYPE GetAllowedOrigins(UINT32* allowedOriginsCount, LPWSTR** allowedOrigins) override
      {
        if (!allowedOriginsCount || !allowedOrigins) {
          return E_POINTER;
        }
        *allowedOriginsCount = 0;
        *allowedOrigins = nullptr;

        if (allowedOrigins_.empty()) {
          return S_OK;
        }

        const size_t count = allowedOrigins_.size();
        if (count > (static_cast<size_t>(-1) / sizeof(LPWSTR))) {
          return E_OUTOFMEMORY;
        }

        auto* outArray = static_cast<LPWSTR*>(CoTaskMemAlloc(count * sizeof(LPWSTR)));
        if (!outArray) {
          return E_OUTOFMEMORY;
        }
        std::memset(outArray, 0, count * sizeof(LPWSTR));

        for (size_t i = 0; i < count; ++i) {
          outArray[i] = copyWideStringToCoTaskMem(allowedOrigins_[i]);
          if (!outArray[i]) {
            for (size_t j = 0; j < i; ++j) {
              CoTaskMemFree(outArray[j]);
            }
            CoTaskMemFree(outArray);
            return E_OUTOFMEMORY;
          }
        }

        *allowedOriginsCount = static_cast<UINT32>(count);
        *allowedOrigins = outArray;
        return S_OK;
      }

      HRESULT STDMETHODCALLTYPE SetAllowedOrigins(UINT32 allowedOriginsCount, LPCWSTR* allowedOrigins) override
      {
        if (allowedOriginsCount > 0 && !allowedOrigins) {
          return E_POINTER;
        }
        try {
          std::vector<std::wstring> nextOrigins;
          nextOrigins.reserve(allowedOriginsCount);
          for (UINT32 i = 0; i < allowedOriginsCount; ++i) {
            if (!allowedOrigins[i]) {
              return E_POINTER;
            }
            nextOrigins.emplace_back(allowedOrigins[i]);
          }
          allowedOrigins_ = std::move(nextOrigins);
          return S_OK;
        } catch (const std::bad_alloc&) {
          return E_OUTOFMEMORY;
        } catch (...) {
          return E_FAIL;
        }
      }

      HRESULT STDMETHODCALLTYPE get_HasAuthorityComponent(BOOL* hasAuthorityComponent) override
      {
        if (!hasAuthorityComponent) {
          return E_POINTER;
        }
        *hasAuthorityComponent = hasAuthorityComponent_;
        return S_OK;
      }

      HRESULT STDMETHODCALLTYPE put_HasAuthorityComponent(BOOL hasAuthorityComponent) override
      {
        hasAuthorityComponent_ = hasAuthorityComponent ? TRUE : FALSE;
        return S_OK;
      }

    private:
      std::wstring schemeName_;
      std::vector<std::wstring> allowedOrigins_;
      BOOL treatAsSecure_ = FALSE;
      BOOL hasAuthorityComponent_ = FALSE;
    };
  }

  CustomSchemeRegistration::CustomSchemeRegistration(const std::string& scheme, const std::optional<std::vector<std::string>>& allowedOrigins,
    const std::optional<bool>& treatAsSecure, const std::optional<bool>& hasAuthorityComponent)
    : scheme(scheme), allowedOrigins(allowedOrigins), treatAsSecure(treatAsSecure), hasAuthorityComponent(hasAuthorityComponent)
  {}

  CustomSchemeRegistration::CustomSchemeRegistration(const flutter::EncodableMap& map)
    : CustomSchemeRegistration(get_fl_map_value<std::string>(map, "scheme"),
      get_optional_fl_map_value<std::vector<std::string>>(map, "allowedOrigins"),
      get_optional_fl_map_value<bool>(map, "treatAsSecure"),
      get_optional_fl_map_value<bool>(map, "hasAuthorityComponent"))
  {}

  flutter::EncodableMap CustomSchemeRegistration::toEncodableMap() const
  {
    return flutter::EncodableMap{
      {"scheme", make_fl_value(scheme)},
      {"allowedOrigins", make_fl_value(allowedOrigins)},
      {"treatAsSecure", make_fl_value(treatAsSecure)},
      {"hasAuthorityComponent", make_fl_value(hasAuthorityComponent)}
    };
  }

  Microsoft::WRL::ComPtr<ICoreWebView2CustomSchemeRegistration> CustomSchemeRegistration::toWebView2CustomSchemeRegistration() const
  {
    std::wstring wideScheme = utf8_to_wide(scheme);
    auto customSchemeRegistration = Microsoft::WRL::Make<SafeCustomSchemeRegistration>(std::move(wideScheme));
    if (!customSchemeRegistration) {
      debugLog("Failed to allocate SafeCustomSchemeRegistration");
      return nullptr;
    }

    if (allowedOrigins.has_value()) {
      // 先完整构造所有宽字符串并保持容器不重分配，再生成指针数组，
      // 避免临时 std::wstring 析构造成 SetAllowedOrigins 读取悬空指针。
      std::vector<std::wstring> wideAllowedOriginStorage;
      wideAllowedOriginStorage.reserve(allowedOrigins.value().size());
      for (const auto& origin : allowedOrigins.value()) {
        wideAllowedOriginStorage.push_back(utf8_to_wide(origin));
      }

      std::vector<LPCWSTR> wideAllowedOrigins;
      wideAllowedOrigins.reserve(wideAllowedOriginStorage.size());
      for (const auto& wideOrigin : wideAllowedOriginStorage) {
        wideAllowedOrigins.push_back(wideOrigin.c_str());
      }

      if (failedAndLog(customSchemeRegistration->SetAllowedOrigins(
        static_cast<UINT32>(wideAllowedOrigins.size()),
        wideAllowedOrigins.data()))) {
        return nullptr;
      }
    }

    if (treatAsSecure.has_value()) {
      if (failedAndLog(customSchemeRegistration->put_TreatAsSecure(treatAsSecure.value()))) {
        return nullptr;
      }
    }

    if (hasAuthorityComponent.has_value()) {
      if (failedAndLog(customSchemeRegistration->put_HasAuthorityComponent(hasAuthorityComponent.value()))) {
        return nullptr;
      }
    }

    return customSchemeRegistration;
  }

}