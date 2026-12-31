cmake_minimum_required(VERSION 3.14)
project(fluxdo_webview LANGUAGES CXX)

set(PLUGIN_NAME fluxdo_webview_plugin)
set(WEBVIEW_VERSION "1.0.3650.58")
set(WEBVIEW_ROOT "${CMAKE_BINARY_DIR}/packages/Microsoft.Web.WebView2.${WEBVIEW_VERSION}/build/native")
if(NOT EXISTS "${WEBVIEW_ROOT}/include/WebView2.h")
  find_program(NUGET nuget REQUIRED)
  execute_process(
    COMMAND ${NUGET} install Microsoft.Web.WebView2 -Version ${WEBVIEW_VERSION}
            -NonInteractive -OutputDirectory "${CMAKE_BINARY_DIR}/packages"
    RESULT_VARIABLE status)
  if(NOT status EQUAL 0)
    message(FATAL_ERROR "Unable to restore Microsoft.Web.WebView2 ${WEBVIEW_VERSION}")
  endif()
endif()

add_library(${PLUGIN_NAME} SHARED plugin.cpp page.cpp events.cpp requests.cpp actions.cpp
  surface.cpp snapshot.cpp storage.cpp)
target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_17)
target_compile_options(${PLUGIN_NAME} PRIVATE /utf-8 /W4 /wd4100 /bigobj /EHsc)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN)
target_include_directories(${PLUGIN_NAME} PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} SYSTEM PRIVATE "${WEBVIEW_ROOT}/include")
set(arch "${CMAKE_VS_PLATFORM_NAME}")
if(arch STREQUAL "Win32")
  set(arch x86)
endif()
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin
  "${WEBVIEW_ROOT}/${arch}/WebView2LoaderStatic.lib"
  windowsapp d3d11 dxgi CoreMessaging shlwapi windowscodecs crypt32 version comctl32 urlmon)
set(fluxdo_webview_bundled_libraries "" PARENT_SCOPE)
