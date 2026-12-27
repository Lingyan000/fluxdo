cmake_minimum_required(VERSION 3.14)
project(fluxdo_webview LANGUAGES CXX)

find_package(PkgConfig REQUIRED)
pkg_check_modules(GIO_UNIX REQUIRED IMPORTED_TARGET gio-unix-2.0)
pkg_check_modules(WEBKIT REQUIRED IMPORTED_TARGET webkitgtk-6.0>=2.42)

# GTK 3 仅承载 Flutter 和纹理，GTK 4 仅在网页进程中加载。
set(PLUGIN_NAME fluxdo_webview_plugin)
add_library(${PLUGIN_NAME} SHARED plugin.cc host.cc input.cc panels.cc transport.cc)
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter PkgConfig::GTK PkgConfig::GIO_UNIX wayland_native_view_plugin)

add_executable(fluxdo_webview_helper helper.cc page.cc events.cc storage.cc surface.cc snapshot.cc transport.cc)
set_target_properties(fluxdo_webview_helper PROPERTIES OUTPUT_NAME fluxdo-webview)
target_link_libraries(fluxdo_webview_helper PRIVATE PkgConfig::WEBKIT)
add_dependencies(${PLUGIN_NAME} fluxdo_webview_helper)

add_executable(fluxdo_webview_lifetime_test EXCLUDE_FROM_ALL test/lifetime.cc surface.cc)
target_link_libraries(fluxdo_webview_lifetime_test PRIVATE PkgConfig::WEBKIT)
foreach(target IN ITEMS ${PLUGIN_NAME} fluxdo_webview_helper fluxdo_webview_lifetime_test)
  target_compile_features(${target} PRIVATE cxx_std_17)
  target_compile_options(${target} PRIVATE -Wall -Wextra -Wno-unused-parameter)
endforeach()

set(fluxdo_webview_bundled_libraries "" PARENT_SCOPE)
