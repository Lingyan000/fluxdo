#include "host.h"
#include <utility>

namespace flux {
GtkWindow* Tab::panelParent() {
  if (closed || panel || !active || !texture) return nullptr;
  g_autoptr(FlView) view = static_cast<FlView*>(g_weak_ref_get(&engine.view));
  if (!view || !gtk_widget_get_mapped(GTK_WIDGET(view))) return nullptr;
  auto* parent = gtk_widget_get_toplevel(GTK_WIDGET(view));
  return GTK_IS_WINDOW(parent) ? GTK_WINDOW(parent) : nullptr;
}

// 不进入 gtk_dialog_run 的嵌套消息循环，收起、关页和窗口销毁都能结束等待。
void Tab::present(GtkWidget* widget, std::function<void(int)> reply) {
  panel = widget;
  panelReply = std::move(reply);
  g_signal_connect(
      panel, "response",
      G_CALLBACK(+[](GtkDialog*, gint response, Tab* self) { self->dismiss(response); }), this);
  g_signal_connect(panel, "destroy",
                   G_CALLBACK(+[](GtkWidget*, Tab* self) { self->dismiss(GTK_RESPONSE_NONE); }),
                   this);
  gtk_widget_show_all(panel);
}

void Tab::dismiss(int response) {
  if (!panel) return;
  // 回复网页时可能同步关闭父窗口，保留面板直到本次收尾结束。
  g_autoptr(GtkWidget) held = GTK_WIDGET(g_object_ref(std::exchange(panel, nullptr)));
  g_signal_handlers_disconnect_by_data(held, this);
  auto reply = std::move(panelReply);
  reply(response);
  if (response != GTK_RESPONSE_NONE) gtk_widget_destroy(held);
}

void Tab::dialog(wire::Call call, const wire::Value& args) {
  auto* parent = panelParent();
  if (!parent) return wire::success(call);
  bool alert = wire::flag(args, "alert");
  auto* panel = gtk_message_dialog_new(
      parent, static_cast<GtkDialogFlags>(GTK_DIALOG_MODAL | GTK_DIALOG_DESTROY_WITH_PARENT),
      alert ? GTK_MESSAGE_INFO : GTK_MESSAGE_QUESTION,
      alert ? GTK_BUTTONS_OK : GTK_BUTTONS_OK_CANCEL, "%s", wire::text(args, "message"));
  g_autoptr(GUri) origin = g_uri_parse(wire::text(args, "url"), G_URI_FLAGS_NONE, nullptr);
  if (origin && g_uri_get_host(origin))
    gtk_window_set_title(GTK_WINDOW(panel), g_uri_get_host(origin));
  GtkWidget* entry = nullptr;
  if (wire::flag(args, "prompt")) {
    entry = gtk_entry_new();
    gtk_entry_set_text(GTK_ENTRY(entry), wire::text(args, "initial"));
    gtk_entry_set_activates_default(GTK_ENTRY(entry), TRUE);
    gtk_dialog_set_default_response(GTK_DIALOG(panel), GTK_RESPONSE_OK);
    auto* box = gtk_message_dialog_get_message_area(GTK_MESSAGE_DIALOG(panel));
    gtk_container_add(GTK_CONTAINER(box), entry);
    gtk_widget_grab_focus(entry);
  }
  present(panel, [call, entry](int response) {
    if (entry && response == GTK_RESPONSE_OK)
      return wire::success(call, wire::str(gtk_entry_get_text(GTK_ENTRY(entry))));
    wire::success(call, wire::boolean(response == GTK_RESPONSE_OK));
  });
}

void Tab::chooseFiles(wire::Call call, const wire::Value& args) {
  auto* parent = panelParent();
  auto* confirm = wire::text(args, "confirm");
  auto* cancelLabel = wire::text(args, "cancel");
  if (!parent || !*confirm || !*cancelLabel) return wire::success(call);
  auto* panel =
      gtk_file_chooser_dialog_new(nullptr, parent, GTK_FILE_CHOOSER_ACTION_OPEN, cancelLabel,
                                  GTK_RESPONSE_CANCEL, confirm, GTK_RESPONSE_ACCEPT, nullptr);
  gtk_window_set_modal(GTK_WINDOW(panel), TRUE);
  gtk_window_set_destroy_with_parent(GTK_WINDOW(panel), TRUE);
  auto* chooser = GTK_FILE_CHOOSER(panel);
  gtk_file_chooser_set_select_multiple(chooser, wire::flag(args, "multiple"));
  auto types = wire::get(args, "types");
  if (wire::count(types)) {
    auto* filter = gtk_file_filter_new();
    for (size_t i = 0; i < wire::count(types); ++i)
      gtk_file_filter_add_mime_type(filter, wire::text(wire::at(types, i)));
    gtk_file_chooser_add_filter(chooser, filter);
  }
  present(panel, [call, chooser](int response) {
    auto* files =
        response == GTK_RESPONSE_ACCEPT ? gtk_file_chooser_get_filenames(chooser) : nullptr;
    std::vector<wire::Value> paths;
    for (auto* it = files; it; it = it->next)
      paths.push_back(wire::str(static_cast<char*>(it->data)));
    wire::success(call, wire::array(paths));
    g_slist_free_full(files, g_free);
  });
}
}  // namespace flux
