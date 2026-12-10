#ifndef FLUTTER_INAPPWEBVIEW_LINUX_PLUGIN_INSTANCE_H_
#define FLUTTER_INAPPWEBVIEW_LINUX_PLUGIN_INSTANCE_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

namespace flutter_inappwebview_plugin {

// Forward declarations
class InAppWebViewManager;
class HeadlessInAppWebViewManager;
class InAppBrowserManager;
class CookieManager;
class CredentialDatabase;
class ProxyManager;
class WebStorageManager;
class WebViewEnvironment;

/// Plugin instance - provides access to all managers
/// This is the C++ equivalent of FlutterInappwebviewWindowsPlugin
/// 
/// Following the Windows pattern, this class provides a way to pass
/// the plugin instance to all managers and components without using
/// a global variable.
class PluginInstance {
public:
  explicit PluginInstance(FlPluginRegistrar* registrar);
  ~PluginInstance();

  // Prevent copying
  PluginInstance(const PluginInstance&) = delete;
  PluginInstance& operator=(const PluginInstance&) = delete;

  /// Get the Flutter plugin registrar
  FlPluginRegistrar* registrar() const { return registrar_; }

  /// Get the Flutter binary messenger
  FlBinaryMessenger* messenger() const;

  /// Get the Flutter texture registrar
  FlTextureRegistrar* textureRegistrar() const;

  /// 安全获取父 GTK 窗口的临时强引用（须配对 g_object_unref）；窗口已销毁时返回 nullptr
  GtkWindow* getGtkWindowRef() const;

  /// 兼容主线程借用查询（内部经 GWeakRef 校验窗口仍存活，已销毁时返回 nullptr）
  GtkWindow* gtkWindow() const;

  /// Get the Flutter view (may be nullptr for headless scenarios)
  FlView* flView() const { return fl_view_; }

  // Manager accessors - set by the main plugin after creation
  InAppWebViewManager* inAppWebViewManager = nullptr;
  HeadlessInAppWebViewManager* headlessInAppWebViewManager = nullptr;
  InAppBrowserManager* inAppBrowserManager = nullptr;
  CookieManager* cookieManager = nullptr;
  CredentialDatabase* credentialDatabase = nullptr;
  ProxyManager* proxyManager = nullptr;
  WebStorageManager* webStorageManager = nullptr;
  WebViewEnvironment* webViewEnvironment = nullptr;

private:
  FlPluginRegistrar* registrar_ = nullptr;
  mutable GWeakRef gtk_window_ref_;  // 弱引用父 GTK 窗口，防止窗口提前销毁后传递悬空裸指针
  FlView* fl_view_ = nullptr;        // Cached during plugin registration
};

}  // namespace flutter_inappwebview_plugin

#endif  // FLUTTER_INAPPWEBVIEW_LINUX_PLUGIN_INSTANCE_H_
