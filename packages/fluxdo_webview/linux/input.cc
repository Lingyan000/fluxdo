#include "host.h"

#include <gio/gunixoutputstream.h>
#include <unistd.h>

namespace flux {
namespace {
// 纹理在 Flutter 栅格线程上仍可能被借用。注册表保留稳定入口，关页即释放实际渲染器。
constexpr char kSlots[] = "fluxdo-webview-textures";
constexpr char kUsed[] = "fluxdo-webview-attached";

const std::vector<std::string> kTextTypes = {"text/plain;charset=utf-8", "UTF8_STRING",
                                             "text/plain"};

void sendText(GtkClipboard*, const gchar* text, gpointer data) {
  g_autoptr(GOutputStream) stream = G_OUTPUT_STREAM(data);
  if (!text || !*text) return;
  auto* bytes = g_bytes_new(text, strlen(text));
  g_output_stream_write_all_async(
      stream, g_bytes_get_data(bytes, nullptr), g_bytes_get_size(bytes), G_PRIORITY_DEFAULT,
      nullptr,
      [](GObject* source, GAsyncResult* result, gpointer data) {
        g_output_stream_write_all_finish(G_OUTPUT_STREAM(source), result, nullptr, nullptr);
        g_bytes_unref(static_cast<GBytes*>(data));
      },
      bytes);
}

double axis(double delta) {
  // Wayland 一格为 10，Flutter 一格为 53。WebKit 将连续轴值乘 2.5，轴精度为 1/256。
  return std::copysign(std::ceil(std::abs(delta) * 256 / 2.5) / 256, -delta) * 53 / 10;
}
}  // namespace

bool Output::open(std::string* reason) {
  wnv::CompositorCallbacks callbacks;
  callbacks.frame_available = [this] {
    if (owner) owner->frame();
  };
  callbacks.cursor = [this](auto* cursor) {
    if (owner) owner->cursor(cursor);
  };
  callbacks.selection = [this](const auto& types) {
    if (owner) owner->selection(types);
  };
  compositor = wnv::Compositor::Create({}, std::move(callbacks), reason);
  return compositor != nullptr;
}

int64_t Tab::attach() {
  auto* registrar = engine.textures;
  auto* pool = static_cast<GPtrArray*>(g_object_get_data(G_OBJECT(registrar), kSlots));
  if (!pool) {
    pool = g_ptr_array_new_with_free_func(g_object_unref);
    g_object_set_data_full(G_OBJECT(registrar), kSlots, pool,
                           [](gpointer p) { g_ptr_array_unref(static_cast<GPtrArray*>(p)); });
  }
  for (guint i = 0; i < pool->len; ++i) {
    auto* slot = static_cast<WnvTexture*>(g_ptr_array_index(pool, i));
    if (g_object_get_data(G_OBJECT(slot), kUsed)) continue;
    texture = slot;
    wnv_texture_set_bridge(texture, output->compositor->bridge());
    break;
  }
  if (!texture) {
    texture = wnv_texture_new(output->compositor->bridge(), registrar);
    if (!fl_texture_registrar_register_texture(registrar, FL_TEXTURE(texture))) {
      g_clear_object(&texture);
      return -1;
    }
    g_ptr_array_add(pool, texture);
  }
  g_object_set_data(G_OBJECT(texture), kUsed, this);
  return fl_texture_get_id(FL_TEXTURE(texture));
}

void Tab::detach(bool shutdown) {
  if (!output) return;
  output->owner = nullptr;
  focus(false);
  output->compositor->SetInputEnabled(false);
  g_autoptr(GObject) window = G_OBJECT(g_weak_ref_get(&parent));
  if (window) g_signal_handlers_disconnect_by_data(window, this);
  if (clipboard) g_signal_handlers_disconnect_by_data(clipboard, this);
  if (!texture) return;
  wnv_texture_set_bridge(texture, nullptr);
  g_object_set_data(G_OBJECT(texture), kUsed, nullptr);
  // 引擎先停止渲染，再释放消息处理器。此时不能再通知已销毁的引擎刷新纹理。
  if (!shutdown)
    fl_texture_registrar_mark_texture_frame_available(engine.textures, FL_TEXTURE(texture));
  texture = nullptr;
}

void Tab::frame() {
  if (!texture || !mapped || !active) return;
  ++revision;
  fl_texture_registrar_mark_texture_frame_available(engine.textures, FL_TEXTURE(texture));
}

void Tab::cursor(const wnv::CursorImage* image) {
  if (!texture || !active) return;
  using Kind = wnv::CursorImage::Kind;
  const char* name = !image                         ? "default"
                     : image->kind == Kind::kHidden ? "none"
                                                    : image->name.c_str();
  g_autoptr(FlValue) value = str(name);
  fl_method_channel_invoke_method(channel, "cursor", value, cancel, nullptr, nullptr);
}

void Tab::bindWindow() {
  g_autoptr(FlView) view = static_cast<FlView*>(g_weak_ref_get(&engine.view));
  if (!view) return;
  auto* window = gtk_widget_get_toplevel(GTK_WIDGET(view));
  if (!GTK_IS_WINDOW(window)) return;
  g_weak_ref_set(&parent, window);
  g_signal_connect(window, "notify::is-active",
                   G_CALLBACK(+[](GtkWindow* window, GParamSpec*, Tab* self) {
                     self->output->compositor->SetHostActive(gtk_window_is_active(window));
                   }),
                   this);
  output->compositor->SetHostActive(true);
  clipboard = gtk_widget_get_clipboard(window, GDK_SELECTION_CLIPBOARD);
  g_signal_connect(clipboard, "owner-change",
                   G_CALLBACK(+[](GtkClipboard*, GdkEventOwnerChange*, Tab* self) {
                     if (self->focused) self->offerSelection();
                   }),
                   this);
}

void Tab::focus(bool value) {
  if (focused == value) return;
  focused = value;
  output->compositor->SetFocus(focused, {});
  offerSelection();
}

void Tab::offerSelection() {
  if (!focused || !clipboard) return output->compositor->SetHostSelection({}, nullptr);
  // 粘贴时才读取宿主文本。非焦点页面和无界面的验证页面不会同步剪贴板。
  output->compositor->SetHostSelection(kTextTypes, [clipboard = clipboard](const auto&, int fd) {
    gtk_clipboard_request_text(clipboard, sendText, g_unix_output_stream_new(fd, TRUE));
  });
}

void Tab::selection(const std::vector<std::string>& types) {
  if (!focused || !clipboard) return;
  for (const auto& mime : kTextTypes) {
    if (std::find(types.begin(), types.end(), mime) == types.end()) continue;
    output->compositor->ReadSelection(
        mime, [weak = std::weak_ptr<Output>(output), token = id](bool ok, std::string text) {
          auto slot = weak.lock();
          auto* tab = slot ? slot->owner : nullptr;
          if (!ok || !tab || tab->id != token || !tab->focused || text.empty()) return;
          if (g_utf8_validate(text.data(), text.size(), nullptr))
            gtk_clipboard_set_text(tab->clipboard, text.data(), text.size());
        });
    break;
  }
}

void Tab::input(const std::string& method, Value args) {
  if (method == "focus") return focus(flag(args));
  auto& view = *output->compositor;
  uint32_t time = g_get_monotonic_time() / 1000;
  if (method == "key") {
    int scan = integer(get(args, "scan"));
    int type = integer(get(args, "type"));
    // 按键重复由 Wayland 的键盘设置驱动。
    if (scan > 0 && type != 2) view.KeyEvent(scan, type == 0, time);
    return;
  }
  double x = number(args, "x"), y = number(args, "y");
  if (method == "wheel")
    return view.ScrollEvent(x, y, axis(number(args, "dx")), axis(number(args, "dy")), time,
                            wnv::ScrollSource::kContinuous, false);
  std::string type = text(args, "type");
  if (is(get(args, "id"), FL_VALUE_TYPE_INT)) {
    using Phase = wnv::TouchPhase;
    auto phase = type == "down"     ? Phase::kDown
                 : type == "cancel" ? Phase::kCancel
                 : type == "up"     ? Phase::kUp
                                    : Phase::kMove;
    return view.TouchEvent(phase, integer(get(args, "id")), x, y, time);
  }
  using Phase = wnv::PointerPhase;
  auto phase = type == "down"     ? Phase::kDown
               : type == "up"     ? Phase::kUp
               : type == "cancel" ? Phase::kCancel
               : type == "leave"  ? Phase::kLeave
                                  : Phase::kMove;
  auto buttons = phase == Phase::kUp || phase == Phase::kCancel ? 0 : integer(get(args, "button"));
  view.PointerEvent(phase, x, y, buttons, time);
}
}  // namespace flux
