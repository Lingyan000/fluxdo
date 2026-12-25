#pragma once

#include <flutter_plugin_registrar.h>

#ifdef FLUTTER_PLUGIN_IMPL
#define FLUXDO_WEBVIEW_EXPORT __declspec(dllexport)
#else
#define FLUXDO_WEBVIEW_EXPORT __declspec(dllimport)
#endif

#ifdef __cplusplus
extern "C" {
#endif
FLUXDO_WEBVIEW_EXPORT void FluxdoWebviewPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar);
#ifdef __cplusplus
}
#endif
