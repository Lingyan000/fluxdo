#include "../types/channel_delegate.h"
#include "../utils/log.h"
#include "custom_platform_view.h"

#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_result_functions.h>
#include <mutex>

#ifdef HAVE_FLUTTER_D3D_TEXTURE
#include "texture_bridge_gpu.h"
#else
#include "texture_bridge_fallback.h"
#endif

namespace flutter_inappwebview_plugin
{
  constexpr auto kErrorInvalidArgs = "invalidArguments";

  constexpr auto kMethodSetSize = "setSize";
  constexpr auto kMethodSetPosition = "setPosition";
  constexpr auto kMethodSetCursorPos = "setCursorPos";
  constexpr auto kMethodSetPointerUpdate = "setPointerUpdate";
  constexpr auto kMethodSetPointerButton = "setPointerButton";
  constexpr auto kMethodSetScrollDelta = "setScrollDelta";
  constexpr auto kMethodSetFpsLimit = "setFpsLimit";

  constexpr auto kEventType = "type";
  constexpr auto kEventValue = "value";

  static const std::optional<std::pair<double, double>> GetPointFromArgs(
    const flutter::EncodableValue* args)
  {
    const flutter::EncodableList* list =
      std::get_if<flutter::EncodableList>(args);
    if (!list || list->size() != 2) {
      return std::nullopt;
    }
    const auto x = std::get_if<double>(&(*list)[0]);
    const auto y = std::get_if<double>(&(*list)[1]);
    if (!x || !y) {
      return std::nullopt;
    }
    return std::make_pair(*x, *y);
  }

  static const std::optional<std::tuple<double, double, double>>
    GetPointAndScaleFactorFromArgs(const flutter::EncodableValue* args)
  {
    const flutter::EncodableList* list =
      std::get_if<flutter::EncodableList>(args);
    if (!list || list->size() != 3) {
      return std::nullopt;
    }
    const auto x = std::get_if<double>(&(*list)[0]);
    const auto y = std::get_if<double>(&(*list)[1]);
    const auto z = std::get_if<double>(&(*list)[2]);
    if (!x || !y || !z) {
      return std::nullopt;
    }
    return std::make_tuple(*x, *y, *z);
  }

  static const std::string& GetCursorName(const HCURSOR cursor)
  {
    // The cursor names correspond to the Flutter Engine names:
    // in shell/platform/windows/flutter_window_win32.cc
    static const std::string kDefaultCursorName = "basic";
    static const std::pair<std::string, const wchar_t*> mappings[] = {
        {"allScroll", IDC_SIZEALL},
        {kDefaultCursorName, IDC_ARROW},
        {"click", IDC_HAND},
        {"forbidden", IDC_NO},
        {"help", IDC_HELP},
        {"move", IDC_SIZEALL},
        {"none", nullptr},
        {"noDrop", IDC_NO},
        {"precise", IDC_CROSS},
        {"progress", IDC_APPSTARTING},
        {"text", IDC_IBEAM},
        {"resizeColumn", IDC_SIZEWE},
        {"resizeDown", IDC_SIZENS},
        {"resizeDownLeft", IDC_SIZENESW},
        {"resizeDownRight", IDC_SIZENWSE},
        {"resizeLeft", IDC_SIZEWE},
        {"resizeLeftRight", IDC_SIZEWE},
        {"resizeRight", IDC_SIZEWE},
        {"resizeRow", IDC_SIZENS},
        {"resizeUp", IDC_SIZENS},
        {"resizeUpDown", IDC_SIZENS},
        {"resizeUpLeft", IDC_SIZENWSE},
        {"resizeUpRight", IDC_SIZENESW},
        {"resizeUpLeftDownRight", IDC_SIZENWSE},
        {"resizeUpRightDownLeft", IDC_SIZENESW},
        {"wait", IDC_WAIT},
    };

    static std::map<HCURSOR, std::string> cursors;
    static bool initialized = false;

    if (!initialized) {
      initialized = true;
      for (const auto& pair : mappings) {
        HCURSOR cursor_handle = LoadCursor(nullptr, pair.second);
        if (cursor_handle) {
          cursors[cursor_handle] = pair.first;
        }
      }
    }

    const auto it = cursors.find(cursor);
    if (it != cursors.end()) {
      return it->second;
    }
    return kDefaultCursorName;
  }

  CustomPlatformView::CustomPlatformView(flutter::BinaryMessenger* messenger,
    flutter::TextureRegistrar* texture_registrar,
    GraphicsContext* graphics_context,
    std::shared_ptr<flutter_inappwebview_plugin::InAppWebView> webView)
    : view(std::move(webView)),
      messenger_(messenger),
      graphics_context_(graphics_context),
      texture_registrar_(texture_registrar)
  {}

  bool CustomPlatformView::Initialize()
  {
    if (valid_) {
      return true;
    }
    if (!messenger_ || !texture_registrar_ || !graphics_context_ || !view || !view->surface()) {
      return false;
    }

    try {
      auto keep_alive = std::make_shared<TextureKeepAlive>();
#ifdef HAVE_FLUTTER_D3D_TEXTURE
      auto texture_bridge =
        std::make_shared<TextureBridgeGpu>(graphics_context_, view->surface());
      if (!texture_bridge || !texture_bridge->IsValid()) {
        return false;
      }
      keep_alive->texture_bridge = texture_bridge;

      keep_alive->flutter_texture =
        std::make_shared<flutter::TextureVariant>(flutter::GpuSurfaceTexture(
          kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
          [bridge = std::move(texture_bridge)](
            size_t width,
            size_t height) -> const FlutterDesktopGpuSurfaceDescriptor*
          {
            return bridge->GetSurfaceDescriptor(width, height);
          }));
#else
      auto texture_bridge = std::make_shared<TextureBridgeFallback>(
        graphics_context_, view->surface());
      if (!texture_bridge || !texture_bridge->IsValid()) {
        return false;
      }
      keep_alive->texture_bridge = texture_bridge;

      keep_alive->flutter_texture =
        std::make_shared<flutter::TextureVariant>(flutter::PixelBufferTexture(
          [bridge = std::move(texture_bridge)](
            size_t width, size_t height) -> const FlutterDesktopPixelBuffer*
          {
            return bridge->CopyPixelBuffer(width, height);
          }));
#endif

      // 在 RegisterTexture 前完成独立保活盒构造与挂接
      texture_keep_alive_ = std::move(keep_alive);

      texture_id_ = texture_registrar_->RegisterTexture(texture_keep_alive_->flutter_texture.get());
      if (texture_id_ < 0) {
        texture_keep_alive_->texture_bridge->Shutdown();
        texture_keep_alive_.reset();
        return false;
      }
      texture_registered_ = true;

      texture_keep_alive_->texture_bridge->SetOnFrameAvailable(
        [this]() { texture_registrar_->MarkTextureFrameAvailable(texture_id_); });

      const auto method_channel_name = "com.pichillilorenzo/custom_platform_view_" + std::to_string(texture_id_);
      method_channel_ =
        std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger_, method_channel_name,
          &flutter::StandardMethodCodec::GetInstance());
      method_channel_->SetMethodCallHandler([this](const auto& call, auto result)
        {
          HandleMethodCall(call, std::move(result));
        });
      method_handler_registered_ = true;

      const auto event_channel_name = "com.pichillilorenzo/custom_platform_view_" + std::to_string(texture_id_) + "_events";
      event_channel_ =
        std::make_unique<flutter::EventChannel<flutter::EncodableValue>>(
          messenger_, event_channel_name,
          &flutter::StandardMethodCodec::GetInstance());

      auto handler = std::make_unique<
        flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
          [this](const flutter::EncodableValue* /*arguments*/,
            std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&&
            events)
          {
            event_sink_ = std::move(events);
            RegisterEventHandlers();
            return nullptr;
          },
          [this](const flutter::EncodableValue* /*arguments*/)
          {
            event_sink_ = nullptr;
            return nullptr;
          });

      event_channel_->SetStreamHandler(std::move(handler));
      stream_handler_registered_ = true;
      valid_ = true;
      return true;
    } catch (...) {
      OutputDebugStringA("[CustomPlatformView] Exception thrown in Initialize\n");
      DetachWrapperHandlers();
      method_channel_.reset();
      event_channel_.reset();
      UnregisterTextureSafely();
      texture_id_ = -1;
      valid_ = false;
      return false;
    }
  }

  void CustomPlatformView::UnregisterTextureSafely() noexcept
  {
    if (texture_keep_alive_ && texture_keep_alive_->texture_bridge) {
      texture_keep_alive_->texture_bridge->SetOnFrameAvailable(nullptr);
      // 在当前 STA 平台线程停止捕获并释放 capture_item_，避免跨线程析构 WinRT STA 对象
      texture_keep_alive_->texture_bridge->Shutdown();
    }

    if (texture_registered_ && texture_registrar_ && texture_keep_alive_) {
      // 不提前 std::move 掏空成员保活盒，改为拷贝传入回调；仅当 UnregisterTexture 正常返回后
      // 才清空本对象上的 texture_keep_alive_，防止 UnregisterTexture 内部 Captures 分配抛 bad_alloc
      // 时提前释放 TextureVariant 造成光栅线程 UAF。
      auto keep_alive_copy = texture_keep_alive_;
      try {
        texture_registrar_->UnregisterTexture(
          texture_id_,
          [keep_alive_copy]() mutable
          {
            keep_alive_copy.reset();
          });
        texture_registered_ = false;
        texture_keep_alive_.reset();
        return;
      } catch (...) {
        OutputDebugStringA("[CustomPlatformView] UnregisterTexture callback allocation failed; retaining TextureVariant\n");
        try {
          texture_registrar_->UnregisterTexture(texture_id_, nullptr);
        } catch (...) {
        }
        // 以侵入式静态链表零分配保活，确保引擎彻底退出前绝不释放悬空的 TextureVariant 指针
        static std::mutex leaked_mutex;
        static std::shared_ptr<TextureKeepAlive> leaked_head;
        {
          const std::lock_guard<std::mutex> lock(leaked_mutex);
          texture_keep_alive_->leaked_next = std::move(leaked_head);
          leaked_head = std::move(texture_keep_alive_);
        }
        texture_registered_ = false;
        return;
      }
    }

    texture_registered_ = false;
    texture_keep_alive_.reset();
  }

  void CustomPlatformView::DetachWrapperHandlers()
  {
    if (method_handler_registered_) {
      method_handler_registered_ = false;
      if (method_channel_ && !ChannelDelegate::IsMessengerShuttingDown(messenger_)) {
        method_channel_->SetMethodCallHandler(nullptr);
      }
    }
    if (stream_handler_registered_) {
      stream_handler_registered_ = false;
      if (event_channel_ && !ChannelDelegate::IsMessengerShuttingDown(messenger_)) {
        event_channel_->SetStreamHandler(nullptr);
      }
    }
    event_sink_ = nullptr;
    // 仅当本 wrapper 实际安装过视图回调时才清空，避免失败的新 wrapper 误清旧 wrapper 回调
    if (callbacks_attached_ && view) {
      view->onSurfaceSizeChanged(nullptr);
      view->onCursorChanged(nullptr);
    }
    callbacks_attached_ = false;
  }

  void CustomPlatformView::UnregisterMethodCallHandler()
  {
    DetachWrapperHandlers();
    if (view && view->channelDelegate) {
      view->channelDelegate->UnregisterMethodCallHandler();
    }
  }

  CustomPlatformView::~CustomPlatformView()
  {
    debugLog("dealloc CustomPlatformView");
    // 幂等解绑已安装的 method/event handler（受 ShutdownScope 保护）及本 wrapper 挂载的视图回调，
    // 确保插表失败或早退析构时绝不在 messenger 残留悬空 this 回调。
    DetachWrapperHandlers();
    UnregisterTextureSafely();
  }

  void CustomPlatformView::RegisterEventHandlers()
  {
    auto* bridge = texture_bridge();
    if (!view || !bridge) {
      return;
    }

    view->onSurfaceSizeChanged([this](size_t /*width*/, size_t /*height*/)
      {
        if (auto* active_bridge = texture_bridge()) {
          active_bridge->NotifySurfaceSizeChanged();
        }
      });

    view->onCursorChanged([this](const HCURSOR cursor)
      {
        const auto& name = GetCursorName(cursor);
        const auto event = flutter::EncodableValue(
          flutter::EncodableMap { {
              flutter::EncodableValue(kEventType),
                flutter::EncodableValue("cursorChanged")
            },
          { flutter::EncodableValue(kEventValue), name }});
        EmitEvent(event);
      });

    callbacks_attached_ = true;
  }

  void CustomPlatformView::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    const auto& method_name = method_call.method_name();

    // setCursorPos: [double x, double y]
    if (method_name.compare(kMethodSetCursorPos) == 0) {
      const auto point = GetPointFromArgs(method_call.arguments());
      if (point && view) {
        view->setCursorPos(point->first, point->second);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    // setPointerUpdate:
    // [int pointer, int event, double x, double y, double size, double pressure]
    if (method_name.compare(kMethodSetPointerUpdate) == 0) {
      const flutter::EncodableList* list =
        std::get_if<flutter::EncodableList>(method_call.arguments());
      if (!list || list->size() != 6) {
        return result->Error(kErrorInvalidArgs);
      }

      const auto pointer = std::get_if<int32_t>(&(*list)[0]);
      const auto event = std::get_if<int32_t>(&(*list)[1]);
      const auto x = std::get_if<double>(&(*list)[2]);
      const auto y = std::get_if<double>(&(*list)[3]);
      const auto size = std::get_if<double>(&(*list)[4]);
      const auto pressure = std::get_if<double>(&(*list)[5]);

      if (pointer && event && x && y && size && pressure && view) {
        view->setPointerUpdate(*pointer,
          static_cast<flutter_inappwebview_plugin::InAppWebViewPointerEventKind>(*event),
          *x, *y, *size, *pressure);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    // setScrollDelta: [double dx, double dy]
    if (method_name.compare(kMethodSetScrollDelta) == 0) {
      const auto delta = GetPointFromArgs(method_call.arguments());
      if (delta && view) {
        view->setScrollDelta(delta->first, delta->second);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    // setPointerButton: {"button": int, "isDown": bool}
    if (method_name.compare(kMethodSetPointerButton) == 0) {
      const auto& map = std::get<flutter::EncodableMap>(*method_call.arguments());

      const auto kind = map.find(flutter::EncodableValue("kind"));
      const auto button = map.find(flutter::EncodableValue("button"));
      if (kind != map.end() && button != map.end()) {
        const auto kindValue = std::get_if<int32_t>(&kind->second);
        const auto buttonValue = std::get_if<int32_t>(&button->second);
        if (kindValue && buttonValue && view) {
          view->setPointerButtonState(
            static_cast<InAppWebViewPointerEventKind>(*kindValue),
            static_cast<InAppWebViewPointerButton>(*buttonValue));
          return result->Success();
        }
      }
      return result->Error(kErrorInvalidArgs);
    }

    // setSize: [double width, double height, double scale_factor]
    if (method_name.compare(kMethodSetSize) == 0) {
      auto size = GetPointAndScaleFactorFromArgs(method_call.arguments());
      if (auto* bridge = texture_bridge(); size && view && bridge) {
        const auto [width, height, scale_factor] = size.value();

        view->setSurfaceSize(static_cast<size_t>(width),
          static_cast<size_t>(height),
          static_cast<float>(scale_factor));

        if (!bridge->Start()) {
          return result->Error("textureStartFailed", "Failed to start texture capture.");
        }
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }
    else if (method_name.compare(kMethodSetPosition) == 0) {
      auto position = GetPointAndScaleFactorFromArgs(method_call.arguments());
      if (position && view) {
        const auto [x, y, scale_factor] = position.value();

        view->setPosition(static_cast<size_t>(x),
          static_cast<size_t>(y),
          static_cast<float>(scale_factor));

        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }
    else if (method_name.compare(kMethodSetFpsLimit) == 0) {
      if (const auto value = std::get_if<int32_t>(method_call.arguments())) {
        if (auto* bridge = texture_bridge()) {
          bridge->SetFpsLimit(*value == 0 ? std::nullopt
            : std::make_optional(*value));
        }
        return result->Success();
      }
    }

    result->NotImplemented();
  }
}
