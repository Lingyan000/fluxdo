#include "plugin_instance.h"

#include "flutter_inappwebview_linux_plugin_private.h"

namespace flutter_inappwebview_plugin {

PluginInstance::PluginInstance(FlPluginRegistrar* registrar)
    : registrar_(registrar) {
  // 首次取得父 GTK 窗口即通过 GWeakRef 保存，避免窗口提前销毁后传播悬空指针
  GtkWindow* window = flutter_inappwebview_linux_plugin_get_window(registrar);
  g_weak_ref_init(&gtk_window_ref_, window);
  fl_view_ = flutter_inappwebview_linux_plugin_get_view(registrar);
}

PluginInstance::~PluginInstance() {
  g_weak_ref_clear(&gtk_window_ref_);
}

GtkWindow* PluginInstance::getGtkWindowRef() const {
  return static_cast<GtkWindow*>(g_weak_ref_get(&gtk_window_ref_));
}

GtkWindow* PluginInstance::gtkWindow() const {
  GtkWindow* window = getGtkWindowRef();
  if (window != nullptr) {
    g_object_unref(window);
  }
  return window;
}

FlBinaryMessenger* PluginInstance::messenger() const {
  return fl_plugin_registrar_get_messenger(registrar_);
}

FlTextureRegistrar* PluginInstance::textureRegistrar() const {
  return fl_plugin_registrar_get_texture_registrar(registrar_);
}

}  // namespace flutter_inappwebview_plugin
