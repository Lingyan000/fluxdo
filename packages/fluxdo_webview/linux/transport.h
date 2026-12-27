#pragma once

#include <gio/gio.h>

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <utility>
#include <vector>

// 两侧只共享 GLib 和消息格式。GTK 3 和 GTK 4 的类型、对象和事件循环各自留在自己的进程。
namespace wire {
using Value = std::shared_ptr<GVariant>;
using Call = GDBusMethodInvocation*;
using Reply = std::function<void(Value, const char*)>;

inline Value own(GVariant* v) {
  return v ? Value(g_variant_take_ref(v), g_variant_unref) : nullptr;
}
inline const char* string(const char* s) { return s ? s : ""; }
inline Value str(const char* s) {
  if (!s || g_utf8_validate(s, -1, nullptr)) return own(g_variant_new_string(string(s)));
  return own(g_variant_new_take_string(g_utf8_make_valid(s, -1)));
}
inline Value num(int64_t n) { return own(g_variant_new_int64(n)); }
inline Value boolean(bool b) { return own(g_variant_new_boolean(b)); }
inline Value bytes(const void* data, size_t length) {
  return own(g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, data, length, 1));
}
// D-Bus 的 variant 不能装空元组。单个字节表示 null，字节数组仍然是 ay。
inline GVariant* raw(const Value& v) { return v ? v.get() : g_variant_new_byte(0); }
inline bool is(const Value& v, const GVariantType* t) {
  return v && g_variant_is_of_type(v.get(), t);
}
inline Value get(const Value& v, const char* key) {
  return is(v, G_VARIANT_TYPE_VARDICT) ? own(g_variant_lookup_value(v.get(), key, nullptr))
                                       : nullptr;
}
inline const char* text(const Value& v) {
  return is(v, G_VARIANT_TYPE_STRING) ? g_variant_get_string(v.get(), nullptr) : "";
}
inline const char* text(const Value& v, const char* key) {
  const char* s;
  return is(v, G_VARIANT_TYPE_VARDICT) && g_variant_lookup(v.get(), key, "&s", &s) ? s : "";
}
inline bool flag(const Value& v) {
  return is(v, G_VARIANT_TYPE_BOOLEAN) && g_variant_get_boolean(v.get());
}
inline bool flag(const Value& v, const char* key) { return flag(get(v, key)); }
inline int64_t integer(const Value& v) {
  return is(v, G_VARIANT_TYPE_INT64) ? g_variant_get_int64(v.get()) : 0;
}
inline size_t count(const Value& v) {
  return v && g_variant_is_container(v.get()) ? g_variant_n_children(v.get()) : 0;
}
inline Value at(const Value& v, size_t i) {
  GVariant* item = nullptr;
  if (is(v, G_VARIANT_TYPE("av")) && i < count(v)) g_variant_get_child(v.get(), i, "v", &item);
  return own(item);
}
inline Value array(const std::vector<Value>& list) {
  GVariantBuilder builder;
  g_variant_builder_init(&builder, G_VARIANT_TYPE("av"));
  for (auto& item : list) g_variant_builder_add(&builder, "v", raw(item));
  return own(g_variant_builder_end(&builder));
}
inline Value object(std::initializer_list<std::pair<const char*, Value>> fields) {
  GVariantBuilder builder;
  g_variant_builder_init(&builder, G_VARIANT_TYPE_VARDICT);
  for (auto& [key, value] : fields) g_variant_builder_add(&builder, "{sv}", key, raw(value));
  return own(g_variant_builder_end(&builder));
}
inline void put(Value& map, const char* key, const Value& value) {
  GVariantDict dict;
  g_variant_dict_init(&dict, map.get());
  g_variant_dict_insert_value(&dict, key, raw(value));
  map = own(g_variant_dict_end(&dict));
}
inline Value arguments(Call call) {
  GVariant* args;
  g_variant_get_child(g_dbus_method_invocation_get_parameters(call), 2, "v", &args);
  return own(args);
}
inline const char* methodName(Call call) {
  const char* name;
  g_variant_get_child(g_dbus_method_invocation_get_parameters(call), 1, "&s", &name);
  return name;
}
inline double number(const Value& v, const char* key) {
  auto value = get(v, key);
  return is(value, G_VARIANT_TYPE_DOUBLE) ? g_variant_get_double(value.get()) : integer(value);
}
inline void success(Call call, const Value& result = nullptr) {
  g_dbus_method_invocation_return_value(call, g_variant_new("(v)", raw(result)));
}
inline void error(Call call, const char* message) {
  g_dbus_method_invocation_return_dbus_error(call, "org.fluxdo.WebView.Error", message);
}

class Channel {
 public:
  using Handler = std::function<void(Call, int, const std::string&, Value)>;
  ~Channel();
  bool open(int fd, Handler receive, std::function<void()> disconnected, GError** error);
  void close();
  void send(int page, const char* method, const Value& args = nullptr, Reply done = nullptr,
            GCancellable* cancel = nullptr) const;
  bool connected() const { return connection_ && !g_dbus_connection_is_closed(connection_); }

 private:
  GDBusConnection* connection_ = nullptr;
  guint registration_ = 0;
  Handler receive_;
  std::function<void()> disconnected_;
};
}  // namespace wire
