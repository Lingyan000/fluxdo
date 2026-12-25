#pragma once

#include "channel.h"
#include <wpe/webkit.h>

#ifdef HAVE_WPE_PLATFORM
#include <wpe/wpe-platform.h>
#include <wpe/headless/wpe-headless.h>
#else
#include <wpe/fdo-egl.h>
#include <wpe/fdo.h>
#endif

namespace flux {
struct EglReader;
// 两种 WPE 后端都由同一个页面持有，纹理绝不反向持有 WebView。
class Surface {
 public:
  explicit Surface(FlTextureRegistrar* textures);
  ~Surface();
  bool create(WebKitWebContext* context,
              WebKitNetworkSession* session,
              WebKitWebView* related = nullptr);
  int64_t attach();
  void active(bool visible);
  void input(const std::string& op, Value args);
  void capture(Value args, Call call);
  int64_t revision() const { return revision_; }
  WebKitWebView* web = nullptr;

 private:
  FlTextureRegistrar* textures_;
  FlTexture* texture_ = nullptr;
  int64_t revision_ = 0;
  std::unique_ptr<EglReader> reader_;
  double scale_ = 1;
  int width_ = 0, height_ = 0;
  bool active_ = false;
  unsigned int buttons_ = 0;
  void resize(int width, int height, double scale);
  void pixels(const uint8_t* data, int width, int height, int stride, bool bgra);
  void image(void* display, void* handle, int width, int height);
  void detach();
  void available();
#ifdef HAVE_WPE_PLATFORM
  WPEView* view_ = nullptr;
  void render(WPEBuffer* buffer);
#else
  std::vector<wpe_input_touch_event_raw> touches_;
  struct wpe_view_backend* view_ = nullptr;
  struct Export;
  Export* backend_ = nullptr;
  void render(struct wpe_fdo_egl_exported_image* image);
  void render(struct wpe_fdo_shm_exported_buffer* buffer);
#endif
};
}  // namespace flux
