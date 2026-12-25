#pragma once

#include "channel.h"

namespace flux {
// 合成器属于窗口线程。Flutter 纹理的 GPU 引用可以活到光栅线程注销回调结束。
class Graphics;
class Surface {
 public:
  static std::unique_ptr<Surface> create(std::shared_ptr<Graphics>& graphics,
                                         flutter::TextureRegistrar* textures,
                                         Composition* controller);
  virtual ~Surface() = default;
  virtual int64_t id() const = 0;
  virtual int64_t revision() const = 0;
  virtual void resize(LONG width, LONG height) = 0;
  virtual void active(bool visible) = 0;
  virtual void detachRegistrar() = 0;
};
}  // namespace flux
