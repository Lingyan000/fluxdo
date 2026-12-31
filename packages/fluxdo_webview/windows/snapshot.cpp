#include "plugin.h"

#include <shlwapi.h>
#include <wincodec.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.System.Threading.h>

namespace flux {
namespace {
com_ptr<IStream> memoryStream() {
  com_ptr<IStream> stream;
  stream.attach(SHCreateMemStream(nullptr, 0));
  if (!stream) winrt::throw_hresult(E_OUTOFMEMORY);
  return stream;
}

V bytes(IStream* stream) {
  STATSTG stat{};
  check_hresult(stream->Stat(&stat, STATFLAG_NONAME));
  if (stat.cbSize.HighPart || !stat.cbSize.LowPart) return {};
  Bytes data(stat.cbSize.LowPart);
  check_hresult(stream->Seek({}, STREAM_SEEK_SET, nullptr));
  ULONG read = 0;
  check_hresult(stream->Read(data.data(), stat.cbSize.LowPart, &read));
  if (read != data.size()) winrt::throw_hresult(STG_E_READFAULT);
  return V(std::move(data));
}

V encode(IStream* input, double scale, const Map& args) {
  const bool crop = !get(args, "width").IsNull();
  const bool resize = !get(args, "snapshotWidth").IsNull();
  const bool jpeg = flag(args, "jpeg");
  if (!crop && !resize && !jpeg) return bytes(input);

  auto factory = winrt::create_instance<IWICImagingFactory>(CLSID_WICImagingFactory);
  com_ptr<IWICBitmapDecoder> decoder;
  check_hresult(input->Seek({}, STREAM_SEEK_SET, nullptr));
  check_hresult(factory->CreateDecoderFromStream(input, nullptr, WICDecodeMetadataCacheOnDemand,
                                                  decoder.put()));
  com_ptr<IWICBitmapFrameDecode> frame;
  check_hresult(decoder->GetFrame(0, frame.put()));
  auto source = frame.as<IWICBitmapSource>();
  UINT width, height;
  check_hresult(source->GetSize(&width, &height));

  // CapturePreview 已经是当前可见区域。按截图时的 DPI 换算两条边，不再叠加滚动偏移。
  if (crop) {
    auto edge = [scale](double value, UINT limit) {
      return std::lround(std::clamp(value * scale, 0.0, static_cast<double>(limit)));
    };
    const auto x = number(get(args, "x")), y = number(get(args, "y"));
    const auto w = number(get(args, "width")), h = number(get(args, "height"));
    if (!std::isfinite(x) || !std::isfinite(y) || !(w > 0 && h > 0)) return {};
    const auto left = edge(x, width), top = edge(y, height);
    const auto right = edge(x + w, width), bottom = edge(y + h, height);
    if (right <= left || bottom <= top) return {};
    WICRect rect{left, top, right - left, bottom - top};
    com_ptr<IWICBitmapClipper> clip;
    check_hresult(factory->CreateBitmapClipper(clip.put()));
    check_hresult(clip->Initialize(source.get(), &rect));
    source = std::move(clip);
    width = rect.Width;
    height = rect.Height;
  }
  if (resize) {
    const auto target = std::round(number(get(args, "snapshotWidth")) * scale);
    const auto rows = std::max(1.0, std::round(height * target / width));
    if (!(target >= 1 && target <= 16384 && rows <= 16384)) return {};
    if (target != width) {
      com_ptr<IWICBitmapScaler> scaler;
      check_hresult(factory->CreateBitmapScaler(scaler.put()));
      check_hresult(scaler->Initialize(source.get(), static_cast<UINT>(target),
                                       static_cast<UINT>(rows), WICBitmapInterpolationModeFant));
      source = std::move(scaler);
    }
  }

  auto output = memoryStream();
  com_ptr<IWICBitmapEncoder> encoder;
  check_hresult(factory->CreateEncoder(jpeg ? GUID_ContainerFormatJpeg : GUID_ContainerFormatPng,
                                        nullptr, encoder.put()));
  check_hresult(encoder->Initialize(output.get(), WICBitmapEncoderNoCache));
  com_ptr<IWICBitmapFrameEncode> dest;
  com_ptr<IPropertyBag2> options;
  check_hresult(encoder->CreateNewFrame(dest.put(), options.put()));
  if (jpeg) {
    PROPBAG2 key{};
    key.pstrName = const_cast<wchar_t*>(L"ImageQuality");
    VARIANT quality{};
    quality.vt = VT_R4;
    quality.fltVal = std::clamp(integer(get(args, "quality")), 0, 100) / 100.0f;
    check_hresult(options->Write(1, &key, &quality));
  }
  check_hresult(dest->Initialize(options.get()));
  check_hresult(dest->WriteSource(source.get(), nullptr));
  check_hresult(dest->Commit());
  check_hresult(encoder->Commit());
  return bytes(output.get());
}
}  // namespace

void captureScreenshot(Web* web, double scale, const Map& args, const Reply& reply) {
  using namespace winrt::Windows::System::Threading;
  // CDP 带 clip 的截图会暂时改变合成视口，缩略图会被采集进正在显示的纹理。
  // 只让 WebView2 输出原尺寸 PNG，后台线程只持有截图、参数和回执。
  auto stream = memoryStream();
  WorkItemHandler encodePreview([stream, scale, args, reply](const auto&) {
    try {
      reply->Success(encode(stream.get(), scale, args));
    } catch (...) {
      fail(reply, winrt::to_hresult(), "EncodePreview");
    }
  });
  auto done = Callback<ICoreWebView2CapturePreviewCompletedHandler>(
      [encodePreview, reply](HRESULT status) -> HRESULT {
        try {
          check_hresult(status);
          ThreadPool::RunAsync(encodePreview);
        } catch (...) {
          fail(reply, winrt::to_hresult(), "CapturePreview");
        }
        return S_OK;
      });
  check_hresult(web->CapturePreview(COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG, stream.get(),
                                    done.Get()));
}
}  // namespace flux
