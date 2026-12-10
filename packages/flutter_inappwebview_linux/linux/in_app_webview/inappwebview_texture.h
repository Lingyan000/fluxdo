#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_INAPPWEBVIEW_TEXTURE_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_INAPPWEBVIEW_TEXTURE_H_

#include <flutter_linux/flutter_linux.h>

G_BEGIN_DECLS

// Declare the custom texture type
#define INAPPWEBVIEW_TYPE_TEXTURE (inappwebview_texture_get_type())

G_DECLARE_FINAL_TYPE(InAppWebViewTexture, inappwebview_texture, INAPPWEBVIEW, TEXTURE,
                     FlPixelBufferTexture)

// Forward declaration
namespace flutter_inappwebview_plugin {
class InAppWebView;
using WebViewType = InAppWebView;
}  // namespace flutter_inappwebview_plugin

// Create a new InAppWebViewTexture
InAppWebViewTexture* inappwebview_texture_new(flutter_inappwebview_plugin::WebViewType* webview);

// 在 GTK/生产侧将最新像素帧同步写入 staging_buffer_（绝不修改光栅线程独占的 upload_buffer_）
void inappwebview_texture_update_from_webview(InAppWebViewTexture* self);

// 退役该像素缓冲纹理：在锁下标记已退役、摘除裸 webview 指针并将生产侧 staging_buffer 清空缩容为
// 1x1 透明 4 字节（绝不碰光栅线程独占的 upload_buffer），准备归还至引擎级复用池。
void inappwebview_texture_retire(InAppWebViewTexture* self);

// 重新绑定该像素缓冲纹理到新的 WebView 实例（用于 Per-Engine 纹理复用池复用）：
// 在锁下重设 retired=FALSE、保持 1x1 透明初始态直至首帧到达（绝不碰 upload_buffer）。
void inappwebview_texture_reattach(InAppWebViewTexture* self,
                                   flutter_inappwebview_plugin::WebViewType* webview);

G_END_DECLS

#endif  // FLUTTER_INAPPWEBVIEW_PLUGIN_INAPPWEBVIEW_TEXTURE_H_
