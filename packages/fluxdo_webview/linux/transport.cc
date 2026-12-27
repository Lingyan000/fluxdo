#include "transport.h"
#include <unistd.h>

namespace wire {
namespace {
constexpr char kPath[] = "/org/fluxdo/WebView";
constexpr char kName[] = "org.fluxdo.WebView";
constexpr char kInterface[] = R"(<node><interface name="org.fluxdo.WebView">
  <method name="Call">
    <arg type="i" direction="in"/><arg type="s" direction="in"/>
    <arg type="v" direction="in"/><arg type="v" direction="out"/>
  </method>
</interface></node>)";

void replied(GObject* source, GAsyncResult* result, gpointer data) {
  std::unique_ptr<Reply> done(static_cast<Reply*>(data));
  g_autoptr(GError) failure = nullptr;
  auto response = own(g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &failure));
  if (failure) {
    g_dbus_error_strip_remote_error(failure);
    return (*done)(nullptr, failure->message);
  }
  GVariant* value;
  g_variant_get(response.get(), "(v)", &value);
  (*done)(own(value), nullptr);
}
}  // namespace

Channel::~Channel() { close(); }

bool Channel::open(int fd, Handler receive, std::function<void()> disconnected, GError** error) {
  g_autoptr(GSocket) socket = g_socket_new_from_fd(fd, error);
  if (!socket) {
    ::close(fd);
    return false;
  }
  // socketpair 仅由父子进程继承，不注册到桌面会话总线，也不开放监听端口。
  g_autoptr(GSocketConnection) stream = g_socket_connection_factory_create_connection(socket);
  connection_ = g_dbus_connection_new_sync(G_IO_STREAM(stream), nullptr,
                                           G_DBUS_CONNECTION_FLAGS_DELAY_MESSAGE_PROCESSING,
                                           nullptr, nullptr, error);
  if (!connection_) return false;
  g_dbus_connection_set_exit_on_close(connection_, FALSE);
  static const GDBusInterfaceVTable handlers = {
      [](GDBusConnection*, const gchar*, const gchar*, const gchar*, const gchar*, GVariant* params,
         Call call, gpointer data) {
        int id;
        const char* name;
        GVariant* args;
        g_variant_get(params, "(i&sv)", &id, &name, &args);
        static_cast<Channel*>(data)->receive_(call, id, name, own(args));
      },
      nullptr,
      nullptr,
      {}};
  g_autoptr(GDBusNodeInfo) info = g_dbus_node_info_new_for_xml(kInterface, nullptr);
  registration_ = g_dbus_connection_register_object(connection_, kPath, info->interfaces[0],
                                                    &handlers, this, nullptr, error);
  if (!registration_) {
    close();
    return false;
  }
  receive_ = std::move(receive);
  disconnected_ = std::move(disconnected);
  g_signal_connect(connection_, "closed",
                   G_CALLBACK(+[](GDBusConnection*, gboolean, GError*, Channel* self) {
                     auto notify = self->disconnected_;
                     notify();
                   }),
                   this);
  g_dbus_connection_start_message_processing(connection_);
  return true;
}

void Channel::close() {
  if (!connection_) return;
  g_signal_handlers_disconnect_by_data(connection_, this);
  if (registration_) g_dbus_connection_unregister_object(connection_, registration_);
  registration_ = 0;
  g_dbus_connection_close(connection_, nullptr, nullptr, nullptr);
  g_clear_object(&connection_);
}

void Channel::send(int page, const char* method, const Value& args, Reply done,
                   GCancellable* cancel) const {
  if (!connected()) {
    if (done) done(nullptr, "网页进程已退出");
    return;
  }
  auto* reply = done ? new Reply(std::move(done)) : nullptr;
  g_dbus_connection_call(connection_, nullptr, kPath, kName, "Call",
                         g_variant_new("(isv)", page, method, raw(args)), G_VARIANT_TYPE("(v)"),
                         G_DBUS_CALL_FLAGS_NONE, 60000, cancel, reply ? replied : nullptr, reply);
}
}  // namespace wire
