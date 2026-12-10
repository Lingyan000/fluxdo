#pragma once

#include <flutter/event_channel.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter/texture_registrar.h>

#include <memory>

#include "../in_app_webview/in_app_webview.h"
#include "graphics_context.h"
#include "texture_bridge.h"

namespace flutter_inappwebview_plugin
{
  class CustomPlatformView {
  public:
    static inline const wchar_t* CLASS_NAME = L"CustomPlatformView";

    std::shared_ptr<flutter_inappwebview_plugin::InAppWebView> view;

    CustomPlatformView(flutter::BinaryMessenger* messenger,
      flutter::TextureRegistrar* texture_registrar,
      GraphicsContext* graphics_context,
      std::shared_ptr<flutter_inappwebview_plugin::InAppWebView> webView);
    ~CustomPlatformView();

    // 在对象完整构造后执行纹理注册与通道初始化；任何步骤失败或抛异常时内部完成回滚，
    // 确保不会出现构造函数中途抛异常跳过析构而导致 TextureVariant 裸指针悬空。
    bool Initialize();

    bool IsValid() const { return valid_; }

    TextureBridge* texture_bridge() const
    {
      return texture_keep_alive_ ? texture_keep_alive_->texture_bridge.get() : nullptr;
    }

    int64_t texture_id() const { return texture_id_; }

    // 仅解绑 wrapper 自身的 method/event 通道和挂载在 view 上的回调，不注销 WebView 本体通道（用于 keepAlive 复用转移）
    void DetachWrapperHandlers();
    void UnregisterMethodCallHandler();
  private:
    // 独立保活盒：在 RegisterTexture 前构造完成，供 UnregisterTexture 异步回调按拷贝保活；
    // 即使 UnregisterTexture 内部 Captures 分配抛 bad_alloc，也可零分配挂入兜底链表避免 TextureVariant 悬空。
    struct TextureKeepAlive {
      std::shared_ptr<flutter::TextureVariant> flutter_texture;
      std::shared_ptr<TextureBridge> texture_bridge;
      std::shared_ptr<TextureKeepAlive> leaked_next;
    };

    void UnregisterTextureSafely() noexcept;

    flutter::BinaryMessenger* messenger_ = nullptr;
    GraphicsContext* graphics_context_ = nullptr;
    bool valid_ = false;
    bool texture_registered_ = false;
    bool method_handler_registered_ = false;
    bool stream_handler_registered_ = false;
    bool callbacks_attached_ = false;
    std::shared_ptr<TextureKeepAlive> texture_keep_alive_;
    std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> event_sink_;
    std::unique_ptr<flutter::EventChannel<flutter::EncodableValue>>
      event_channel_;
    std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      method_channel_;

    flutter::TextureRegistrar* texture_registrar_;
    int64_t texture_id_ = -1;

    void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
    void RegisterEventHandlers();

    template <typename T>
    void EmitEvent(const T& value)
    {
      if (event_sink_) {
        event_sink_->Success(value);
      }
    }
  };
}
