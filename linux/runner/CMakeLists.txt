cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "plugin_file_activation.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Flutter 导出部分 _Unwind_* 符号。与系统库混用会让插件本可捕获的
# C++ 异常直接终止进程，例如无声卡时音量插件初始化失败。
target_link_options(${BINARY_NAME} PRIVATE "LINKER:--push-state,--no-as-needed,-lgcc_s,--pop-state")
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)
pkg_check_modules(EGL REQUIRED IMPORTED_TARGET egl)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::EGL)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
