#include "inappwebview_texture.h"

#include <cstring>

#include "../utils/log.h"
#include "in_app_webview.h"

// Private structure
struct _InAppWebViewTexture {
  FlPixelBufferTexture parent_instance;
  flutter_inappwebview_plugin::WebViewType* webview;
  gboolean retired;
  GMutex mutex;
  // Default buffer for when no content is available（内嵌于对象，活到 finalize）
  uint8_t default_buffer[4];  // 1x1 RGBA pixel

  // 生产侧暂存缓冲（仅在 GTK/生产侧持锁写入，供 copy_pixels 拷贝）
  uint8_t* staging_buffer;
  size_t staging_buffer_capacity;
  size_t staging_data_size;
  uint32_t staging_width;
  uint32_t staging_height;
  gboolean staging_valid;

  // 光栅线程上传缓冲（仅在光栅线程 copy_pixels 内持锁从 staging_buffer 拷贝并交出指针；
  // GTK 线程绝不修改，retire/dispose 绝不清空，仅在 finalize 释放，以保障 Flutter Engine
  // 在 copy_pixels 解锁返回后的纹理上传窗口内指针持续有效且无数据竞争）
  uint8_t* upload_buffer;
  size_t upload_buffer_capacity;
};

G_DEFINE_TYPE(InAppWebViewTexture, inappwebview_texture, fl_pixel_buffer_texture_get_type())

static gboolean inappwebview_texture_copy_pixels(FlPixelBufferTexture* texture,
                                                 const uint8_t** out_buffer, uint32_t* width,
                                                 uint32_t* height, GError** error) {
  (void)error;
  InAppWebViewTexture* self = INAPPWEBVIEW_TEXTURE(texture);

  g_mutex_lock(&self->mutex);

  if (self->retired) {
    // 已退役时绝不解引用 webview，也不修改/释放 upload_buffer，直接返回 1x1 透明默认像素
    *out_buffer = self->default_buffer;
    *width = 1;
    *height = 1;
    g_mutex_unlock(&self->mutex);
    return TRUE;
  }

  // 优先从 staging_buffer 拷贝至光栅线程独占的 upload_buffer
  if (self->staging_valid && self->staging_buffer != nullptr && self->staging_data_size > 0 &&
      self->staging_width > 0 && self->staging_height > 0) {
    if (self->upload_buffer_capacity < self->staging_data_size) {
      uint8_t* resized =
          static_cast<uint8_t*>(g_realloc(self->upload_buffer, self->staging_data_size));
      if (resized == nullptr) {
        *out_buffer = self->default_buffer;
        *width = 1;
        *height = 1;
        g_mutex_unlock(&self->mutex);
        return TRUE;
      }
      self->upload_buffer = resized;
      self->upload_buffer_capacity = self->staging_data_size;
    }

    memcpy(self->upload_buffer, self->staging_buffer, self->staging_data_size);
    *out_buffer = self->upload_buffer;
    *width = self->staging_width;
    *height = self->staging_height;
    g_mutex_unlock(&self->mutex);
    return TRUE;
  }

  // 兜底：若尚未通过 update_from_webview 推帧且 webview 存活，直接拷入光栅线程独占的 upload_buffer
  if (self->webview != nullptr) {
    uint32_t buf_width = 0;
    uint32_t buf_height = 0;
    size_t required_size = self->webview->GetPixelBufferSize(&buf_width, &buf_height);

    if (required_size > 0 && buf_width > 0 && buf_height > 0) {
      if (self->upload_buffer_capacity < required_size) {
        uint8_t* resized = static_cast<uint8_t*>(g_realloc(self->upload_buffer, required_size));
        if (resized != nullptr) {
          self->upload_buffer = resized;
          self->upload_buffer_capacity = required_size;
        }
      }

      if (self->upload_buffer != nullptr && self->upload_buffer_capacity >= required_size &&
          self->webview->CopyPixelBufferTo(self->upload_buffer, self->upload_buffer_capacity,
                                           &buf_width, &buf_height)) {
        *out_buffer = self->upload_buffer;
        *width = buf_width;
        *height = buf_height;
        g_mutex_unlock(&self->mutex);
        return TRUE;
      }
    }
  }

  *out_buffer = self->default_buffer;
  *width = 1;
  *height = 1;
  g_mutex_unlock(&self->mutex);
  return TRUE;
}

static void inappwebview_texture_dispose(GObject* object) {
  InAppWebViewTexture* self = INAPPWEBVIEW_TEXTURE(object);
  g_mutex_lock(&self->mutex);
  // 仅标记退役并摘除 webview 指针；绝不在 dispose 清空或释放 upload_buffer
  self->retired = TRUE;
  self->webview = nullptr;
  g_mutex_unlock(&self->mutex);
  G_OBJECT_CLASS(inappwebview_texture_parent_class)->dispose(object);
}

static void inappwebview_texture_finalize(GObject* object) {
  InAppWebViewTexture* self = INAPPWEBVIEW_TEXTURE(object);
  if (self->staging_buffer != nullptr) {
    g_free(self->staging_buffer);
    self->staging_buffer = nullptr;
    self->staging_buffer_capacity = 0;
    self->staging_data_size = 0;
    self->staging_width = 0;
    self->staging_height = 0;
    self->staging_valid = FALSE;
  }
  if (self->upload_buffer != nullptr) {
    g_free(self->upload_buffer);
    self->upload_buffer = nullptr;
    self->upload_buffer_capacity = 0;
  }
  g_mutex_clear(&self->mutex);
  G_OBJECT_CLASS(inappwebview_texture_parent_class)->finalize(object);
}

static void inappwebview_texture_class_init(InAppWebViewTextureClass* klass) {
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels = inappwebview_texture_copy_pixels;

  GObjectClass* object_class = G_OBJECT_CLASS(klass);
  object_class->dispose = inappwebview_texture_dispose;
  object_class->finalize = inappwebview_texture_finalize;
}

static void inappwebview_texture_init(InAppWebViewTexture* self) {
  self->webview = nullptr;
  self->retired = FALSE;
  g_mutex_init(&self->mutex);
  // Initialize default buffer to transparent pixel (RGBA)
  self->default_buffer[0] = 0;
  self->default_buffer[1] = 0;
  self->default_buffer[2] = 0;
  self->default_buffer[3] = 0;

  self->staging_buffer = nullptr;
  self->staging_buffer_capacity = 0;
  self->staging_data_size = 0;
  self->staging_width = 0;
  self->staging_height = 0;
  self->staging_valid = FALSE;

  self->upload_buffer = nullptr;
  self->upload_buffer_capacity = 0;
}

InAppWebViewTexture* inappwebview_texture_new(flutter_inappwebview_plugin::WebViewType* webview) {
  InAppWebViewTexture* self =
      INAPPWEBVIEW_TEXTURE(g_object_new(INAPPWEBVIEW_TYPE_TEXTURE, nullptr));
  self->webview = webview;
  flutter_inappwebview_plugin::debugLog("InAppWebViewTexture: created");
  return self;
}

void inappwebview_texture_update_from_webview(InAppWebViewTexture* self) {
  if (self == nullptr) {
    return;
  }

  g_mutex_lock(&self->mutex);
  if (self->retired || self->webview == nullptr) {
    g_mutex_unlock(&self->mutex);
    return;
  }

  uint32_t buf_width = 0;
  uint32_t buf_height = 0;
  size_t required_size = self->webview->GetPixelBufferSize(&buf_width, &buf_height);
  if (required_size == 0 || buf_width == 0 || buf_height == 0) {
    g_mutex_unlock(&self->mutex);
    return;
  }

  if (self->staging_buffer_capacity < required_size) {
    uint8_t* resized = static_cast<uint8_t*>(g_realloc(self->staging_buffer, required_size));
    if (resized == nullptr) {
      g_mutex_unlock(&self->mutex);
      return;
    }
    self->staging_buffer = resized;
    self->staging_buffer_capacity = required_size;
  }

  if (self->webview->CopyPixelBufferTo(self->staging_buffer, self->staging_buffer_capacity,
                                       &buf_width, &buf_height)) {
    const size_t copied_size =
        static_cast<size_t>(buf_width) * static_cast<size_t>(buf_height) * 4;
    if (copied_size > 0 && copied_size <= self->staging_buffer_capacity) {
      self->staging_data_size = copied_size;
      self->staging_width = buf_width;
      self->staging_height = buf_height;
      self->staging_valid = TRUE;
    }
  }
  g_mutex_unlock(&self->mutex);
}

void inappwebview_texture_retire(InAppWebViewTexture* self) {
  if (self == nullptr) {
    return;
  }
  g_mutex_lock(&self->mutex);
  // 摘除 webview 并标记退役，同时将生产侧 staging_buffer 清空缩容为 1x1 透明 4 字节以释放大内存；
  // 绝不清空/释放光栅线程独占的 upload_buffer，防止在途像素上传 UAF。
  self->retired = TRUE;
  self->webview = nullptr;
  self->staging_valid = FALSE;
  self->staging_width = 0;
  self->staging_height = 0;
  uint8_t* shrunk = static_cast<uint8_t*>(g_realloc(self->staging_buffer, 4));
  if (shrunk != nullptr) {
    memset(shrunk, 0, 4);
    self->staging_buffer = shrunk;
    self->staging_buffer_capacity = 4;
    self->staging_data_size = 4;
  } else if (self->staging_buffer != nullptr) {
    g_free(self->staging_buffer);
    self->staging_buffer = nullptr;
    self->staging_buffer_capacity = 0;
    self->staging_data_size = 0;
  }
  g_mutex_unlock(&self->mutex);
}

void inappwebview_texture_reattach(InAppWebViewTexture* self,
                                   flutter_inappwebview_plugin::WebViewType* webview) {
  if (self == nullptr) {
    return;
  }
  g_mutex_lock(&self->mutex);
  // 复用时绑定新 webview 并保持 1x1 透明初始态（staging_valid=FALSE），绝不泄露上一页面画面，
  // 且绝不触碰光栅线程独占的 upload_buffer。
  self->webview = webview;
  self->staging_valid = FALSE;
  self->staging_width = 0;
  self->staging_height = 0;
  self->staging_data_size = 0;
  self->retired = FALSE;
  g_mutex_unlock(&self->mutex);
}
