#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_WEB_VIEW_TRANSPORT_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_WEB_VIEW_TRANSPORT_H_

#include <wpe/webkit.h>

#include <functional>
#include <memory>
#include <optional>
#include <string>

namespace flutter_inappwebview_plugin {

class InAppWebView;

/**
 * Holds a WebView created for a new window (via onCreateWindow)
 * along with the initial URL request that triggered it.
 */
struct WebViewTransport {
  // The InAppWebView wrapper that owns the WebKitWebView（采用 shared_ptr 支持两段式事务认领与回滚）
  std::shared_ptr<InAppWebView> inAppWebView;

  // The initial URL request that triggered the window creation
  std::optional<std::string> url;

  // 当平台视图创建入口实际取走并接管该 WebView 时触发，用于从父视图待清理集合摘除 windowId
  std::function<void()> on_claimed;

  WebViewTransport(std::shared_ptr<InAppWebView> webView, const std::optional<std::string>& url,
                   std::function<void()> onClaimed = nullptr)
      : inAppWebView(std::move(webView)), url(url), on_claimed(std::move(onClaimed)) {}

  // Get the internal WebKitWebView* (for returning to WebKit create signal)
  WebKitWebView* getWebKitWebView() const;

  ~WebViewTransport() = default;
};

}  // namespace flutter_inappwebview_plugin

#endif  // FLUTTER_INAPPWEBVIEW_PLUGIN_WEB_VIEW_TRANSPORT_H_
