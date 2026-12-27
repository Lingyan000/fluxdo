#include "include/fluxdo_webview/fluxdo_webview_plugin.h"
#include "host.h"

namespace flux {
wire::Value pack(Value v) {
  if (!v) return nullptr;
  switch (fl_value_get_type(v)) {
    case FL_VALUE_TYPE_BOOL:
      return wire::boolean(flag(v));
    case FL_VALUE_TYPE_INT:
      return wire::num(integer(v));
    case FL_VALUE_TYPE_FLOAT:
      return wire::own(g_variant_new_double(number(v)));
    case FL_VALUE_TYPE_STRING:
      return wire::str(text(v));
    case FL_VALUE_TYPE_UINT8_LIST:
      return wire::bytes(fl_value_get_uint8_list(v), fl_value_get_length(v));
    case FL_VALUE_TYPE_LIST: {
      std::vector<wire::Value> list;
      for (size_t i = 0; i < count(v); ++i) list.push_back(pack(fl_value_get_list_value(v, i)));
      return wire::array(list);
    }
    case FL_VALUE_TYPE_MAP: {
      GVariantBuilder builder;
      g_variant_builder_init(&builder, G_VARIANT_TYPE_VARDICT);
      for (size_t i = 0; i < count(v); ++i) {
        auto value = pack(fl_value_get_map_value(v, i));
        g_variant_builder_add(&builder, "{sv}", text(fl_value_get_map_key(v, i)), wire::raw(value));
      }
      return wire::own(g_variant_builder_end(&builder));
    }
    default:
      return nullptr;
  }
}

Value unpack(const wire::Value& v) {
  if (!v) return fl_value_new_null();
  if (wire::is(v, G_VARIANT_TYPE_STRING)) return str(wire::text(v));
  if (wire::is(v, G_VARIANT_TYPE_BOOLEAN)) return boolean(wire::flag(v));
  if (wire::is(v, G_VARIANT_TYPE_INT64)) return num(wire::integer(v));
  if (wire::is(v, G_VARIANT_TYPE_DOUBLE)) return fl_value_new_float(g_variant_get_double(v.get()));
  if (wire::is(v, G_VARIANT_TYPE_BYTESTRING)) {
    g_autoptr(GBytes) data = g_variant_get_data_as_bytes(v.get());
    return fl_value_new_uint8_list_from_bytes(data);
  }
  if (wire::is(v, G_VARIANT_TYPE("av"))) {
    auto result = fl_value_new_list();
    for (size_t i = 0; i < wire::count(v); ++i)
      fl_value_append_take(result, unpack(wire::at(v, i)));
    return result;
  }
  if (wire::is(v, G_VARIANT_TYPE_VARDICT)) {
    auto result = fl_value_new_map();
    GVariantIter iter;
    g_variant_iter_init(&iter, v.get());
    const char* key;
    GVariant* item;
    while (g_variant_iter_next(&iter, "{&sv}", &key, &item))
      put(result, key, unpack(wire::own(item)));
    return result;
  }
  return fl_value_new_null();
}

namespace {
wire::Reply response(Call call) {
  return [reply = hold(call)](wire::Value result, const char* failure) {
    if (failure) return error(reply.get(), failure);
    success(reply.get(), unpack(result));
  };
}

void answered(GObject* source, GAsyncResult* result, gpointer data) {
  g_autoptr(FlMethodResponse) response =
      fl_method_channel_invoke_method_finish(FL_METHOD_CHANNEL(source), result, nullptr);
  auto* value = response && FL_IS_METHOD_SUCCESS_RESPONSE(response)
                    ? fl_method_success_response_get_result(FL_METHOD_SUCCESS_RESPONSE(response))
                    : nullptr;
  wire::success(static_cast<wire::Call>(data), pack(value));
}
}  // namespace

Engine::Engine(FlPluginRegistrar* registrar)
    : messenger(fl_plugin_registrar_get_messenger(registrar)),
      textures(fl_plugin_registrar_get_texture_registrar(registrar)) {
  g_object_ref(textures);
  g_weak_ref_init(&view, fl_plugin_registrar_get_view(registrar));
}

Engine::~Engine() {
  for (auto& [id, tab] : pages) tab->close(nullptr, true);
  pages.clear();
  g_weak_ref_clear(&view);
  g_clear_object(&textures);
}

void Engine::handle(Call call) {
  std::string method = fl_method_call_get_name(call);
  auto args = fl_method_call_get_args(call);
  if (method == "close") {
    auto entry = pages.extract(static_cast<int>(integer(args)));
    if (entry.empty()) return success(call);
    return entry.mapped()->close(call);
  }
  if (method == "supports") return success(call, boolean(g_str_equal(text(args), "proxyOverride")));
  if (method == "debug") return success(call);
  if (is(get(args, "env"), FL_VALUE_TYPE_INT)) return error(call, "Linux 不使用 WebView2 数据目录");
  if (method == "create") {
    int id = integer(get(args, "id"));
    if (!id || pages.count(id) || !is(get(args, "options"), FL_VALUE_TYPE_MAP))
      return error(call, "无效的网页编号或配置");
    auto& tab = pages[id];
    tab = std::make_unique<Tab>(*this, id);
    return tab->create(call, args);
  }
  host->request(0, method, pack(args), response(call));
}

Tab::Tab(Engine& engine, int local)
    : engine(engine), id(engine.host->nextId()), name("fluxdo/webview/" + std::to_string(local)) {
  g_weak_ref_init(&parent, nullptr);
}

Tab::~Tab() {
  g_weak_ref_clear(&parent);
  g_clear_object(&cancel);
}

void Tab::create(Call call, Value args) {
  std::string reason;
  output = engine.host->acquire(&reason);
  if (!output) return error(call, reason.c_str());
  output->owner = this;
  bool headless = flag(args, "headless");
  int64_t textureId = headless ? 0 : attach();
  if (textureId < 0) {
    detach();
    output.reset();
    engine.host->idle();
    return error(call, "无法注册网页纹理");
  }
  if (headless) {
    output->compositor->Resize(640, 480, 1);
    mapped = active = true;
  }
  channel = flux::channel(engine.messenger, name.c_str());
  fl_method_channel_set_method_call_handler(
      channel,
      [](FlMethodChannel*, Call call, gpointer owner) { static_cast<Tab*>(owner)->handle(call); },
      this, nullptr);
  engine.host->tabs.emplace(id, this);
  auto data = pack(args);
  wire::put(data, "socket", wire::str(output->compositor->socket_name().c_str()));
  wire::put(data, "accelerated", wire::boolean(output->compositor->dmabuf_enabled()));
  engine.host->request(id, "create", data,
                       [reply = hold(call), textureId](auto, const char* failure) {
                         if (failure) return error(reply.get(), failure);
                         success(reply.get(), num(textureId));
                       });
}

void Tab::close(Call call, bool shutdown) {
  closed = true;
  dismiss();
  g_cancellable_cancel(cancel);
  if (!shutdown) {
    for (auto& reply : waiting) success(reply.get());
  }
  waiting.clear();
  if (channel) {
    if (!shutdown)
      fl_binary_messenger_set_message_handler_on_channel(engine.messenger, name.c_str(), nullptr,
                                                         nullptr, nullptr);
    g_clear_object(&channel);
  }
  detach(shutdown);
  if (!engine.host->tabs.erase(id)) {
    if (call) success(call);
    return;
  }
  // 先释放 Flutter 栅格线程的引用，等网页进程确认销毁窗口后再复用输出。
  engine.host->request(
      id, "close", nullptr,
      [slot = std::move(output), reply = call ? hold(call) : nullptr](auto, const char*) {
        if (reply) success(reply.get());
      });
}

void Tab::terminated() {
  dismiss();
  detach();
  output.reset();
  for (auto& reply : waiting) success(reply.get());
  waiting.clear();
  if (channel)
    fl_method_channel_invoke_method(channel, "terminated", nullptr, nullptr, nullptr, nullptr);
}

void Tab::forward(Call call) {
  engine.host->request(id, fl_method_call_get_name(call), pack(fl_method_call_get_args(call)),
                       response(call));
}

void Tab::handle(Call call) {
  if (closed || !output) return success(call);
  auto args = fl_method_call_get_args(call);
  std::string method = fl_method_call_get_name(call);
  if (method == "frameRevision") return success(call, num(revision));
  if (method == "bounds") {
    int width = std::clamp<int>(std::lround(number(args, "width")), 1, 16384);
    int height = std::clamp<int>(std::lround(number(args, "height")), 1, 16384);
    output->compositor->Resize(width, height, std::clamp(number(args, "scale"), 0.5, 8.0));
    engine.host->request(id, method,
                         wire::object({{"width", wire::num(width)}, {"height", wire::num(height)}}),
                         response(call));
    if (!mapped) {
      mapped = true;
      bindWindow();
      for (auto& reply : std::exchange(waiting, {})) forward(reply.get());
    }
    return;
  }
  if (method == "pointer" || method == "wheel" || method == "focus" || method == "key") {
    if (active) input(method, args);
    return success(call);
  }
  if (method == "active") {
    active = flag(args);
    if (!active) {
      focus(false);
      dismiss();
    }
    output->compositor->SetInputEnabled(active);
  }
  // Flutter 拿到纹理号才能布局。首帧尺寸送达前先保留调用顺序，关页时一并取消。
  if (!mapped && (active || !waiting.empty())) {
    waiting.push_back(hold(call));
    return;
  }
  forward(call);
}

void Tab::event(wire::Call call, const std::string& method, const wire::Value& value) {
  if (method == "dialog") return dialog(call, value);
  if (method == "files") return chooseFiles(call, value);
  if (method == "dismiss") {
    dismiss();
    return wire::success(call);
  }
  g_autoptr(FlValue) args = unpack(value);
  bool notify = g_dbus_message_get_flags(g_dbus_method_invocation_get_message(call)) &
                G_DBUS_MESSAGE_FLAGS_NO_REPLY_EXPECTED;
  fl_method_channel_invoke_method(channel, method.c_str(), args, cancel,
                                  notify ? nullptr : answered, notify ? nullptr : call);
  if (notify) wire::success(call);
}
}  // namespace flux

void fluxdo_webview_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  auto* engine = new flux::Engine(registrar);
  g_autoptr(FlMethodChannel) channel = flux::channel(engine->messenger, "fluxdo/webview");
  fl_method_channel_set_method_call_handler(
      channel,
      [](FlMethodChannel*, FlMethodCall* call, gpointer p) {
        static_cast<flux::Engine*>(p)->handle(call);
      },
      engine, [](gpointer p) { delete static_cast<flux::Engine*>(p); });
}
