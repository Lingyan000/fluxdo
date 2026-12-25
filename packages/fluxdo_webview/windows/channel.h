#pragma once

#include <windows.h>
#include <wrl.h>
#include <WebView2.h>
#include <winrt/base.h>
#include <flutter/method_channel.h>
#include <flutter/method_result_functions.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cmath>
#include <functional>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <utility>
#include <vector>

namespace flux {
using V = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using List = flutter::EncodableList;
using Bytes = std::vector<uint8_t>;
using Channel = flutter::MethodChannel<V>;
// 渲染进程退出时 WebView2 可能直接释放完成回调。Flutter 的响应句柄只有
// 实际回复后才会回收，因此由最后一个持有者结束未完成的调用。
class Response final {
 public:
  explicit Response(std::unique_ptr<flutter::MethodResult<V>> result)
      : result_(std::move(result)) {}
  ~Response() {
    if (result_) result_->Error("interrupted", "浏览器已中断调用");
  }
  void Success(const V& value = V()) {
    if (auto result = std::move(result_)) result->Success(value);
  }
  void Error(const std::string& code, const std::string& message) {
    if (auto result = std::move(result_)) result->Error(code, message);
  }
  void NotImplemented() {
    if (auto result = std::move(result_)) result->NotImplemented();
  }

 private:
  std::unique_ptr<flutter::MethodResult<V>> result_;
};
using Reply = std::shared_ptr<Response>;
using Registrar = flutter::PluginRegistrarWindows;
using Web = ICoreWebView2;
using Controller = ICoreWebView2Controller;
using Composition = ICoreWebView2CompositionController;
using Environment = ICoreWebView2Environment;
using Microsoft::WRL::Callback;
using winrt::check_hresult;
using winrt::com_ptr;
using winrt::to_hstring;
using winrt::to_string;

template <class T>
com_ptr<T> hold(T* object) {
  com_ptr<T> result;
  result.copy_from(object);
  return result;
}

struct Wide {
  LPWSTR value = nullptr;
  ~Wide() { CoTaskMemFree(value); }
  std::string str() const { return value ? to_string(value) : ""; }
};

inline const V& get(const Map& args, const char* key) {
  static const V empty;
  auto it = args.find(V(key));
  return it == args.end() ? empty : it->second;
}
inline const Map& map(const V& value) {
  static const Map empty;
  auto args = std::get_if<Map>(&value);
  return args ? *args : empty;
}
inline std::string text(const V& value) {
  auto s = std::get_if<std::string>(&value);
  return s ? *s : "";
}
inline double number(const V& value, double fallback = 0) {
  if (auto n = std::get_if<double>(&value)) return *n;
  if (auto n = std::get_if<int32_t>(&value)) return *n;
  if (auto n = std::get_if<int64_t>(&value)) return static_cast<double>(*n);
  return fallback;
}
inline int integer(const V& value) {
  return static_cast<int>(number(value));
}
inline bool flag(const V& value) {
  auto b = std::get_if<bool>(&value);
  return b && *b;
}
inline bool flag(const Map& args, const char* key) {
  return flag(get(args, key));
}
inline auto wide(const Map& args, const char* key) {
  return to_hstring(text(get(args, key)));
}

inline void fail(const Reply& result, HRESULT hr, const char* operation) {
  result->Error("webview", std::string(operation) + " (" + std::to_string(hr) + ")");
}
inline void finish(const Reply& result, HRESULT hr, const char* operation) {
  if (SUCCEEDED(hr))
    result->Success();
  else
    fail(result, hr, operation);
}
inline void send(Channel& channel, const std::string& method, V data = V()) {
  channel.InvokeMethod(method, std::make_unique<V>(std::move(data)));
}

// Value 是通道上的唯一数据表示。仅传输脚本结果或 DevTools 数据时使用 JSON。
inline std::string headers(const V& source) {
  std::string result;
  for (auto& [key, value] : map(source)) {
    auto name = text(key);
    auto data = text(value);
    if (name.find_first_of("\r\n:") == name.npos && data.find_first_of("\r\n") == data.npos)
      result += name + ": " + data + "\r\n";
  }
  return result;
}
}  // namespace flux
