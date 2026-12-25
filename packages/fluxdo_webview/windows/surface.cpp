// 沿用原 Windows 纹理桥的共享 DXGI 表面及线程隔离策略，见 NOTICE。
#include "surface.h"

#include <DispatcherQueue.h>
#include <d3d11.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/Windows.Foundation.Numerics.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>
#include <winrt/Windows.System.h>
#include <winrt/Windows.UI.Composition.h>
#include <mutex>

namespace flux {
using namespace winrt::Windows::Graphics::Capture;
using namespace winrt::Windows::Graphics::DirectX;
using namespace winrt::Windows::UI::Composition;
using winrt::Windows::System::DispatcherQueue;
using winrt::Windows::System::DispatcherQueueController;

class Graphics {
 public:
  DispatcherQueueController queue{nullptr};
  Compositor compositor{nullptr};
  Direct3D11::IDirect3DDevice captureDevice{nullptr};
  com_ptr<ID3D11Device> device;
  com_ptr<ID3D11DeviceContext> context;

  Graphics() {
    if (!DispatcherQueue::GetForCurrentThread()) {
      DispatcherQueueOptions options{sizeof(options), DQTYPE_THREAD_CURRENT, DQTAT_COM_STA};
      check_hresult(CreateDispatcherQueueController(
          options, reinterpret_cast<ABI::Windows::System::IDispatcherQueueController**>(
                       winrt::put_abi(queue))));
    }
    compositor = Compositor();
    auto init = [this](D3D_DRIVER_TYPE driver) {
      return D3D11CreateDevice(nullptr, driver, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr,
                               0, D3D11_SDK_VERSION, device.put(), nullptr, context.put());
    };
    if (FAILED(init(D3D_DRIVER_TYPE_HARDWARE))) check_hresult(init(D3D_DRIVER_TYPE_WARP));
    check_hresult(CreateDirect3D11DeviceFromDXGIDevice(
        device.as<IDXGIDevice>().get(),
        reinterpret_cast<IInspectable**>(winrt::put_abi(captureDevice))));
  }

  ~Graphics() {
    try {
      if (compositor) compositor.Close();
      if (queue) queue.ShutdownQueueAsync();
    } catch (...) {
    }
  }
};

namespace {
// 窗口线程只交接最新一帧。显卡驱动可能长时间阻塞 CopyResource，
// 复制与 Flush 放在光栅线程，期间不持有窗口线程需要的锁。
class Frames {
 public:
  explicit Frames(const Graphics& graphics) : device_(graphics.device), context_(graphics.context) {
    descriptor_.struct_size = sizeof(descriptor_);
    descriptor_.format = kFlutterDesktopPixelFormatNone;
    descriptor_.release_callback = [](void* p) { static_cast<ID3D11Texture2D*>(p)->Release(); };
  }

  void update(Direct3D11CaptureFrame frame) {
    Direct3D11CaptureFrame old{nullptr};
    {
      std::lock_guard lock(mutex_);
      old = std::move(frame_);
      frame_ = std::move(frame);
      if (!frame_) ++generation_;
      ++revision_;
    }
    if (old) old.Close();
  }

  int64_t revision() {
    std::lock_guard lock(mutex_);
    return revision_;
  }

  const FlutterDesktopGpuSurfaceDescriptor* read() noexcept {
    try {
      Direct3D11CaptureFrame frame{nullptr};
      uint64_t generation;
      {
        std::lock_guard lock(mutex_);
        generation = generation_;
        frame = std::move(frame_);
      }
      if (rendered_ != generation) {
        shared_ = nullptr;
        rendered_ = generation;
      }
      if (frame) {
        auto access =
            frame.Surface()
                .as<::Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess>();
        com_ptr<ID3D11Texture2D> source;
        check_hresult(access->GetInterface(__uuidof(ID3D11Texture2D), source.put_void()));
        D3D11_TEXTURE2D_DESC desc{};
        source->GetDesc(&desc);
        if (!shared_ || descriptor_.width != desc.Width || descriptor_.height != desc.Height)
          allocate(desc);
        context_->CopyResource(shared_.get(), source.get());
        context_->Flush();
        frame.Close();
      }
      {
        std::lock_guard lock(mutex_);
        if (!shared_ || generation != generation_) return nullptr;
      }
      shared_->AddRef();
      return &descriptor_;
    } catch (...) {
      return nullptr;
    }
  }

 private:
  void allocate(D3D11_TEXTURE2D_DESC desc) {
    desc.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    desc.CPUAccessFlags = 0;
    desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED;
    desc.Usage = D3D11_USAGE_DEFAULT;
    com_ptr<ID3D11Texture2D> texture;
    check_hresult(device_->CreateTexture2D(&desc, nullptr, texture.put()));
    HANDLE handle = nullptr;
    check_hresult(texture.as<IDXGIResource>()->GetSharedHandle(&handle));
    descriptor_.width = descriptor_.visible_width = desc.Width;
    descriptor_.height = descriptor_.visible_height = desc.Height;
    descriptor_.handle = handle;
    descriptor_.release_context = texture.get();
    shared_ = std::move(texture);
  }
  std::mutex mutex_;
  int64_t revision_ = 0;
  uint64_t generation_ = 0, rendered_ = 0;
  Direct3D11CaptureFrame frame_{nullptr};
  com_ptr<ID3D11Device> device_;
  com_ptr<ID3D11DeviceContext> context_;
  com_ptr<ID3D11Texture2D> shared_;
  FlutterDesktopGpuSurfaceDescriptor descriptor_{};
};

class CaptureSurface final : public Surface {
 public:
  CaptureSurface(const std::shared_ptr<Graphics>& graphics,
                 flutter::TextureRegistrar* textures,
                 Composition* controller)
      : graphics_(graphics), textures_(textures), frames_(std::make_shared<Frames>(*graphics)) {
    root_ = graphics->compositor.CreateContainerVisual();
    root_.Size({1, 1});
    auto child = graphics->compositor.CreateContainerVisual();
    child.RelativeSizeAdjustment({1, 1});
    root_.Children().InsertAtTop(child);
    check_hresult(controller->put_RootVisualTarget(winrt::get_unknown(child)));
    item_ = GraphicsCaptureItem::CreateFromVisual(root_);
    texture_ = std::make_shared<flutter::TextureVariant>(
        flutter::GpuSurfaceTexture(kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
                                   [frames = frames_](size_t, size_t) { return frames->read(); }));
    id_ = textures->RegisterTexture(texture_.get());
    if (id_ < 0) winrt::throw_hresult(E_FAIL);
  }

  ~CaptureSurface() override {
    stop();
    // Flutter 持有 TextureVariant 的裸地址直到异步注销完成。
    if (id_ >= 0) textures_->UnregisterTexture(id_, [texture = std::move(texture_)] {});
  }

  int64_t id() const override { return id_; }
  int64_t revision() const override { return frames_->revision(); }
  void detachRegistrar() override { id_ = -1; }

  void resize(LONG width, LONG height) override {
    if (width <= 0 || height <= 0 || (width == size_.Width && height == size_.Height)) return;
    size_ = {width, height};
    root_.Size({static_cast<float>(width), static_cast<float>(height)});
    if (pool_) {
      frames_->update(nullptr);
      pool_.Recreate(graphics_->captureDevice, format_, 2, size_);
    } else if (active_) {
      start();
    }
  }

  void active(bool visible) override {
    active_ = visible;
    if (!visible)
      stop();
    else if (!pool_ && size_.Width > 0)
      start();
  }

 private:
  void start() {
    auto pool = Direct3D11CaptureFramePool::Create(graphics_->captureDevice, format_, 2, size_);
    auto session = pool.CreateCaptureSession(item_);
    // 纹理可能晚于视图注销。旧采集回调只能访问它所属的那次采集。
    auto live = std::make_shared<int>(0);
    auto token = pool.FrameArrived(
        [weak = std::weak_ptr<Frames>(frames_), running = std::weak_ptr<int>(live), id = id_,
         textures = textures_](const Direct3D11CaptureFramePool& sender, const auto&) noexcept {
          try {
            auto frames = weak.lock();
            if (!frames || running.expired()) return;
            auto next = sender.TryGetNextFrame();
            if (!next) return;
            frames->update(std::move(next));
            textures->MarkTextureFrameAvailable(id);
          } catch (...) {
          }
        });
    running_ = std::move(live);
    pool_ = std::move(pool);
    session_ = std::move(session);
    token_ = token;
    session_.StartCapture();
  }

  void stop() noexcept {
    if (!pool_) return;
    running_.reset();
    try {
      pool_.FrameArrived(token_);
    } catch (...) {
    }
    try {
      frames_->update(nullptr);
    } catch (...) {
    }
    try {
      session_.Close();
    } catch (...) {
    }
    try {
      pool_.Close();
    } catch (...) {
    }
    session_ = nullptr;
    pool_ = nullptr;
  }

  static constexpr auto format_ = DirectXPixelFormat::B8G8R8A8UIntNormalized;
  std::shared_ptr<Graphics> graphics_;
  flutter::TextureRegistrar* textures_;
  std::shared_ptr<Frames> frames_;
  std::shared_ptr<int> running_;
  std::shared_ptr<flutter::TextureVariant> texture_;
  int64_t id_ = -1;
  bool active_ = false;
  winrt::Windows::Graphics::SizeInt32 size_{};
  ContainerVisual root_{nullptr};
  GraphicsCaptureItem item_{nullptr};
  Direct3D11CaptureFramePool pool_{nullptr};
  GraphicsCaptureSession session_{nullptr};
  winrt::event_token token_{};
};
}  // namespace

std::unique_ptr<Surface> Surface::create(std::shared_ptr<Graphics>& graphics,
                                         flutter::TextureRegistrar* textures,
                                         Composition* controller) {
  // 同一 UI 线程的多个小程序窗口共用合成器和 D3D 设备。
  static thread_local std::weak_ptr<Graphics> shared;
  if (!graphics) {
    graphics = shared.lock();
    if (!graphics) {
      graphics = std::make_shared<Graphics>();
      shared = graphics;
    }
  }
  return std::make_unique<CaptureSurface>(graphics, textures, controller);
}
}  // namespace flux
