cmake_minimum_required(VERSION 3.14)
project(fluxdo_webview LANGUAGES CXX)

set(PLUGIN_NAME fluxdo_webview_plugin)
find_package(PkgConfig REQUIRED)
pkg_check_modules(WPE REQUIRED IMPORTED_TARGET wpe-webkit-2.0)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0 epoxy)
option(FLUXDO_FORCE_WPE_FDO "Use the legacy WPEBackend-FDO backend" OFF)

if(NOT FLUXDO_FORCE_WPE_FDO)
  pkg_check_modules(PLATFORM QUIET IMPORTED_TARGET wpe-platform-2.0 wpe-platform-headless-2.0)
  if(PLATFORM_FOUND)
    include(CheckCXXSourceCompiles)
    set(CMAKE_REQUIRED_LIBRARIES PkgConfig::WPE PkgConfig::PLATFORM)
    # 早期 Headless 保留最后一帧，WPEBuffer 又强持有 WPEView，关页后整组无法释放。
    # 仅选用缓冲区已改为弱引用显示设备的接口，旧接口走 FDO。
    check_cxx_source_compiles("#include <wpe/webkit.h>
      #include <wpe/wpe-platform.h>
      int main() { return !webkit_web_view_get_wpe_view(nullptr) || !wpe_buffer_get_display(nullptr); }"
      HAVE_WPE_BUFFER_DISPLAY)
    unset(CMAKE_REQUIRED_LIBRARIES)
  endif()
endif()

if(PLATFORM_FOUND AND HAVE_WPE_BUFFER_DISPLAY AND NOT FLUXDO_FORCE_WPE_FDO)
  set(WPE_BACKEND PkgConfig::PLATFORM)
else()
  pkg_check_modules(FDO REQUIRED IMPORTED_TARGET wpebackend-fdo-1.0 wpe-1.0 wayland-server)
  set(WPE_BACKEND PkgConfig::FDO)
endif()

add_library(${PLUGIN_NAME} SHARED plugin.cc page.cc events.cc input.cc storage.cc)
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")

# 只在显式构建该目标时编译回归用例，使用和应用一致的图形后端。
add_executable(fluxdo_webview_lifetime_test EXCLUDE_FROM_ALL test/lifetime.cc)
foreach(target IN ITEMS ${PLUGIN_NAME} fluxdo_webview_lifetime_test)
  target_sources(${target} PRIVATE surface.cc texture.cc)
  target_compile_features(${target} PRIVATE cxx_std_17)
  target_compile_options(${target} PRIVATE -Wall -Wextra -Wno-unused-parameter)
  target_link_libraries(${target} PRIVATE flutter PkgConfig::GTK PkgConfig::WPE ${WPE_BACKEND})
  if(WPE_BACKEND STREQUAL "PkgConfig::PLATFORM")
    target_compile_definitions(${target} PRIVATE HAVE_WPE_PLATFORM)
  endif()
endforeach()

# WPE 的库和子进程与发行运行时一起提供，打包由 scripts/ci/linux 统一处理。
set(fluxdo_webview_bundled_libraries "" PARENT_SCOPE)
