#pragma once

#include <flutter_linux/flutter_linux.h>

G_BEGIN_DECLS

#if defined(FLUTTER_PLUGIN_IMPL)
#define FLUXDO_EXPORT __attribute__((visibility("default")))
#else
#define FLUXDO_EXPORT
#endif

FLUXDO_EXPORT void fluxdo_webview_plugin_register_with_registrar(FlPluginRegistrar* registrar);

G_END_DECLS
