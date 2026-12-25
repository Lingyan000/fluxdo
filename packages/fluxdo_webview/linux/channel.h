#pragma once

#include <flutter_linux/flutter_linux.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

namespace flux {
using Value = FlValue*;
using Call = FlMethodCall*;
using Reply = std::shared_ptr<FlMethodCall>;

template <class T>
auto hold(T* object) {
  return std::shared_ptr<T>(static_cast<T*>(g_object_ref(object)), g_object_unref);
}
inline const char* string(const char* value) {
  return value ? value : "";
}
inline bool is(Value v, FlValueType type) {
  return v && fl_value_get_type(v) == type;
}
inline Value get(Value v, const char* name) {
  return is(v, FL_VALUE_TYPE_MAP) ? fl_value_lookup_string(v, name) : nullptr;
}
inline const char* text(Value v) {
  return is(v, FL_VALUE_TYPE_STRING) ? fl_value_get_string(v) : "";
}
inline const char* text(Value v, const char* key) {
  return text(get(v, key));
}
inline bool flag(Value v) {
  return is(v, FL_VALUE_TYPE_BOOL) && fl_value_get_bool(v);
}
inline bool flag(Value v, const char* key) {
  return flag(get(v, key));
}
inline int64_t integer(Value v) {
  return is(v, FL_VALUE_TYPE_INT) ? fl_value_get_int(v) : 0;
}
inline double number(Value v) {
  return is(v, FL_VALUE_TYPE_FLOAT) ? fl_value_get_float(v) : integer(v);
}
inline double number(Value v, const char* key) {
  return number(get(v, key));
}
inline size_t count(Value v) {
  return is(v, FL_VALUE_TYPE_LIST) || is(v, FL_VALUE_TYPE_MAP) ? fl_value_get_length(v) : 0;
}

inline Value str(const char* s) {
  return fl_value_new_string(string(s));
}
inline Value num(int64_t n) {
  return fl_value_new_int(n);
}
inline Value boolean(bool value) {
  return fl_value_new_bool(value);
}
inline void put(Value map, const char* key, Value value) {
  fl_value_set_string_take(map, key, value ? value : fl_value_new_null());
}
inline Value object(std::initializer_list<std::pair<const char*, Value>> fields) {
  auto data = fl_value_new_map();
  for (auto& [key, value] : fields) put(data, key, value);
  return data;
}
inline void success(Call call, Value value = nullptr) {
  g_autoptr(FlValue) owned = value;
  fl_method_call_respond_success(call, owned, nullptr);
}
inline void error(Call call, const char* message) {
  fl_method_call_respond_error(call, "webview", message, nullptr, nullptr);
}
inline FlMethodChannel* channel(FlBinaryMessenger* messenger, const char* name) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  return fl_method_channel_new(messenger, name, FL_METHOD_CODEC(codec));
}
}  // namespace flux
