#include "../utils/log.h"
#include "headless_in_app_webview.h"

namespace flutter_inappwebview_plugin
{
  using namespace Microsoft::WRL;

  HeadlessInAppWebView::HeadlessInAppWebView(const FlutterInappwebviewWindowsPlugin* plugin, const HeadlessInAppWebViewCreationParams& params, const HWND parentWindow, std::unique_ptr<InAppWebView> webView)
    : plugin(plugin), id(params.id),
    webView(std::move(webView)),
    channelDelegate(std::make_unique<HeadlessWebViewChannelDelegate>(this, plugin->registrar->messenger()))
  {
    prepare(params);
    ShowWindow(parentWindow, SW_HIDE);
  }

  void HeadlessInAppWebView::prepare(const HeadlessInAppWebViewCreationParams& params)
  {
    if (!webView) {
      return;
    }
  }

  void HeadlessInAppWebView::setSize(const std::shared_ptr<Size2D> size) const
  {
    if (!webView || !webView->webViewController) {
      return;
    }
    RECT rect = {
      0, 0, (LONG)size->width, (LONG)size->height
    };
    webView->webViewController->put_Bounds(rect);
  }

  std::shared_ptr<Size2D> HeadlessInAppWebView::getSize() const
  {
    if (!webView || !webView->webViewController) {
      return std::make_shared<Size2D>(-1.0, -1.0);
    }
    RECT rect = {};
    webView->webViewController->get_Bounds(&rect);
    auto width = rect.right - rect.left;
    auto height = rect.bottom - rect.top;
    return std::make_shared<Size2D>((double)width, (double)height);
  }

  HeadlessInAppWebView::~HeadlessInAppWebView()
  {
    debugLog("dealloc HeadlessInAppWebView");
    // 幂等注销自身通道 handler（受 ShutdownScope 保护），确保插表失败或早退析构不留悬空回调
    if (channelDelegate) {
      channelDelegate->UnregisterMethodCallHandler();
    }
    // 专用宿主 HWND 所有权已唯一移交至 InAppWebView，在 ~InAppWebView() 中先关闭
    // controller 后销毁；此处严禁再通过 get_ParentWindow() 重复 DestroyWindow。
    webView = nullptr;
  }
}