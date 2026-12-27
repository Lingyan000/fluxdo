# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "fluxdo")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "com.github.lingyan000.fluxdo")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# 在插件配置前固定默认安装目录，避免子项目改写安装前缀。
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "Flutter bundle" FORCE)
endif()

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

# Allow offline Flatpak builds to provide a vendored nlohmann_json checkout.
set(FLUXDO_VENDORED_NLOHMANN_JSON_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/nlohmann_json")
if(EXISTS "${FLUXDO_VENDORED_NLOHMANN_JSON_DIR}/CMakeLists.txt")
  set(
    FETCHCONTENT_SOURCE_DIR_NLOHMANN_JSON
    "${FLUXDO_VENDORED_NLOHMANN_JSON_DIR}"
    CACHE PATH "Vendored nlohmann_json source for Linux plugin builds" FORCE
  )
endif()

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# 不链接 media_kit 的可选分配器，避免配置阶段额外下载源码。
set(MIMALLOC_USE_STATIC_LIBS OFF CACHE BOOL "Use system allocator")
include(flutter/generated_plugins.cmake)

# Flutter 按文件复制插件，CMake 不会替它们改写构建目录中的 RUNPATH。
# 同目录的插件相互依赖，安装后应从库所在目录解析。
foreach(plugin IN LISTS FLUTTER_PLUGIN_LIST)
  set_target_properties(${plugin}_plugin PROPERTIES
    BUILD_WITH_INSTALL_RPATH TRUE INSTALL_RPATH "$ORIGIN")
endforeach()

# quickjs_engine 0.1.1 的 linux 头用了 FLUTTER_PLUGIN_EXPORT 却没带
# 标准的 #ifdef FLUTTER_PLUGIN_IMPL 宏定义块(上游漏抄插件模板),
# 其插件库自身(定义了 IMPL,预期 visibility 宏)与 runner 的
# registrant(预期空宏)编译都会 unknown type name。为两个消费端
# 分别补上与官方模板 else/if 分支等价的定义;上游修正后可删。
if(TARGET quickjs_engine_plugin)
  target_compile_definitions(quickjs_engine_plugin PRIVATE
    "FLUTTER_PLUGIN_EXPORT=__attribute__((visibility(\"default\")))")
endif()
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_PLUGIN_EXPORT=")


# === Installation ===
# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

# 插件子目录的安装规则早于上面的清理操作，网页进程需要在这里随主程序一起安装。
install(TARGETS fluxdo_webview_helper RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}/libexec"
  COMPONENT Runtime)
install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/runner/native/"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/native"
  COMPONENT Runtime
  PATTERN ".keep" EXCLUDE)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
# 依赖包里只供 Web 端加载的资源（wasm 解码器、web worker、hls.js 等）也会被
# 打进原生包。剔除 flutter_assets/packages/<包>/ 下名为 web 的目录；
# Android 见 android/app/build.gradle.kts，iOS/macOS 见 scripts/strip_web_assets.sh。
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime
  REGEX "/${FLUTTER_ASSET_DIR_NAME}/packages/[^/]+/(.+/)?web$" EXCLUDE)

# Install the AOT library on non-Debug builds only.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Install .desktop file for URL scheme handling
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/runner/com.github.lingyan000.fluxdo.xml"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/share/mime/packages"
  COMPONENT Runtime)
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/runner/fluxdo.desktop"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/share/applications"
  COMPONENT Runtime)

# 原生系统包声明 ffmpeg 依赖，Flatpak 在清单中单独提供。
if("$ENV{FLUXDO_SYSTEM_FFMPEG}" STREQUAL "1")
  return()
endif()

# === 媒体压缩:随包分发 ffmpeg(构建期下载,开发机缓存一次)===
# 系统未装 ffmpeg 的用户开箱可用;Dart 侧随包版优先、系统 PATH 兜底。
if(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
  set(FFMPEG_STATIC_ARCH "linux-arm64")
else()
  set(FFMPEG_STATIC_ARCH "linux-x64")
endif()
set(FFMPEG_CACHE_BIN "${CMAKE_CURRENT_SOURCE_DIR}/.ffmpeg-cache/ffmpeg-${FFMPEG_STATIC_ARCH}")
if(NOT EXISTS "${FFMPEG_CACHE_BIN}")
  message(STATUS "Downloading bundled ffmpeg (~78MB, one-time, cached at linux/.ffmpeg-cache)")
  file(DOWNLOAD
    "https://npmmirror.com/mirrors/ffmpeg-static/b6.0/ffmpeg-${FFMPEG_STATIC_ARCH}"
    "${FFMPEG_CACHE_BIN}.part"
    SHOW_PROGRESS
    TLS_VERIFY ON
    # 可选下载不能无限阻塞开发构建；失败后使用下方系统 ffmpeg 回退。
    TIMEOUT 120
    INACTIVITY_TIMEOUT 20
    STATUS FFMPEG_DL_STATUS)
  list(GET FFMPEG_DL_STATUS 0 FFMPEG_DL_CODE)
  if(NOT FFMPEG_DL_CODE EQUAL 0)
    file(REMOVE "${FFMPEG_CACHE_BIN}.part")
    # 可选组件不阻塞构建，下载失败后运行时从 PATH 查找 ffmpeg。
    message(WARNING "bundled ffmpeg download failed (${FFMPEG_DL_STATUS}). "
      "Build continues WITHOUT bundled ffmpeg (runtime falls back to system "
      "PATH). To include it, pre-place the file at ${FFMPEG_CACHE_BIN} "
      "(e.g. as a source in your packaging manifest), then rebuild.")
  else()
    file(RENAME "${FFMPEG_CACHE_BIN}.part" "${FFMPEG_CACHE_BIN}")
  endif()
endif()
if(EXISTS "${FFMPEG_CACHE_BIN}")
  install(PROGRAMS "${FFMPEG_CACHE_BIN}" DESTINATION "${CMAKE_INSTALL_PREFIX}"
    RENAME "ffmpeg" COMPONENT Runtime)
endif()
