#include "host.h"

#include <sys/socket.h>
#include <unistd.h>

namespace flux {
namespace {
// 等待进程真正退出后再关 Wayland 连接。正常关页无需阻塞 GTK 线程。
struct Retiring {
  std::shared_ptr<Displays> displays;
  guint timeout;
};

void retire(GSubprocess* process, std::shared_ptr<Displays> displays) {
  auto* state = new Retiring{std::move(displays), 0};
  state->timeout = g_timeout_add_seconds(
      4,
      [](gpointer p) -> gboolean {
        auto* worker = G_SUBPROCESS(p);
        g_subprocess_force_exit(worker);
        return G_SOURCE_REMOVE;
      },
      process);
  g_subprocess_wait_async(
      process, nullptr,
      [](GObject* source, GAsyncResult* result, gpointer p) {
        std::unique_ptr<Retiring> state(static_cast<Retiring*>(p));
        g_subprocess_wait_finish(G_SUBPROCESS(source), result, nullptr);
        if (g_main_context_find_source_by_id(nullptr, state->timeout))
          g_source_remove(state->timeout);
      },
      state);
  g_object_unref(process);
}

GSubprocess* launch(const wnv::Compositor& anchor, int fd, GError** failure) {
  g_autoptr(GSubprocessLauncher) launcher = g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_NONE);
  g_subprocess_launcher_take_fd(launcher, fd, 3);
  g_autofree char* exe = g_file_read_link("/proc/self/exe", failure);
  if (!exe) return nullptr;
  g_autofree char* dir = g_path_get_dirname(exe);
  g_autofree char* path = g_build_filename(dir, "libexec", "fluxdo-webview", nullptr);
  auto set = [&](const char* key, const char* value) {
    g_subprocess_launcher_setenv(launcher, key, value, TRUE);
  };
  for (auto key : {"DISPLAY", "WAYLAND_SOCKET", "GDK_SCALE", "GDK_DPI_SCALE"})
    g_subprocess_launcher_unsetenv(launcher, key);
  set("WAYLAND_DISPLAY", anchor.socket_name().c_str());
  set("GDK_BACKEND", "wayland");
  set("XDG_SESSION_TYPE", "wayland");
  if (!anchor.dmabuf_enabled()) {
    // 无法交换显存缓冲时，仅让网页进程走共享内存，宿主仍保留自己的 GPU 驱动。
    set("GSK_RENDERER", "cairo");
    set("LIBGL_ALWAYS_SOFTWARE", "1");
    g_subprocess_launcher_unsetenv(launcher, "GALLIUM_DRIVER");
    g_subprocess_launcher_unsetenv(launcher, "MESA_LOADER_DRIVER_OVERRIDE");
  }
  g_autoptr(FlValue) env = wnv_input_method_environment();
  for (size_t i = 0; i < count(env); ++i)
    set(text(fl_value_get_map_key(env, i)), text(fl_value_get_map_value(env, i)));
  return g_subprocess_launcher_spawn(launcher, failure, path, nullptr);
}
}  // namespace

// 多窗口分别有自己的 Flutter 编号和纹理注册表，同一应用内共享网页会话。
std::shared_ptr<Host> Host::shared() {
  static std::weak_ptr<Host> current;
  auto host = current.lock();
  if (!host) current = host = std::make_shared<Host>();
  return host;
}

Host::~Host() { stop(); }

bool Host::start(std::string* reason) {
  if (process_ && !channel_.connected()) disconnected();
  if (process_) return true;
  auto displays = std::make_shared<Displays>();
  displays->anchor = wnv::Compositor::Create({}, {}, reason);
  if (!displays->anchor) return false;
  displays->anchor->Resize(4, 4, 1);
  int sockets[2];
  if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sockets) < 0) {
    *reason = g_strerror(errno);
    return false;
  }
  g_autoptr(GError) failure = nullptr;
  auto* process = launch(*displays->anchor, sockets[1], &failure);
  if (!process) {
    ::close(sockets[0]);
    *reason = failure->message;
    return false;
  }
  if (!channel_.open(
          sockets[0], [this](auto... args) { receive(args...); }, [this] { disconnected(); },
          &failure)) {
    *reason = failure->message;
    retire(process, std::move(displays));
    return false;
  }
  process_ = process;
  displays_ = std::move(displays);
  if (proxy_) channel_.send(0, "proxy", proxy_);
  if (wire::count(cookies_)) {
    restoring_ = true;
    auto token = hold(process_);
    channel_.send(0, "restore", cookies_,
                  [weak = weak_from_this(), token](auto, const char* failure) {
                    auto host = weak.lock();
                    if (!host || host->process_ != token.get()) return;
                    if (failure) return host->disconnected();
                    host->cookies_.reset();
                    host->ready(nullptr);
                  });
  }
  return true;
}

void Host::ready(const char* failure) {
  restoring_ = false;
  auto calls = std::exchange(waiting_, {});
  for (auto& callback : calls) callback(failure);
}

void Host::stop() {
  if (timer_) g_source_remove(std::exchange(timer_, 0u));
  channel_.close();
  if (process_) retire(std::exchange(process_, nullptr), std::move(displays_));
}

void Host::disconnected() {
  stop();
  auto victims = std::exchange(tabs, {});
  for (auto& [id, tab] : victims) tab->terminated();
  ready("网页进程已退出");
}

std::shared_ptr<Output> Host::acquire(std::string* reason) {
  if (!start(reason)) return nullptr;
  for (const auto& slot : displays_->slots) {
    if (slot.use_count() == 1) return slot;
  }
  auto slot = std::make_shared<Output>();
  if (!slot->open(reason)) {
    idle();
    return nullptr;
  }
  displays_->slots.push_back(slot);
  return slot;
}

void Host::request(int id, std::string method, wire::Value args, wire::Reply reply) {
  std::string reason;
  if (!id && !start(&reason)) return reply(nullptr, reason.c_str());
  if (!process_) return reply(nullptr, "网页进程已退出");
  if (timer_) g_source_remove(std::exchange(timer_, 0u));
  if (!id && method == "proxy") {
    reply = [this, args, reply = std::move(reply)](wire::Value result, const char* failure) {
      if (!failure) proxy_ = args;
      reply(result, failure);
    };
  }
  ++generation_;
  ++pending_;
  auto done = [weak = weak_from_this(), reply = std::move(reply)](wire::Value result,
                                                                  const char* failure) {
    if (auto host = weak.lock()) {
      --host->pending_;
      reply(result, failure);
      host->idle();
    }
  };
  if (!restoring_) return channel_.send(id, method.c_str(), args, std::move(done));
  waiting_.push_back(
      [this, id, method = std::move(method), args, done = std::move(done)](const char* error) {
        if (error) return done(nullptr, error);
        channel_.send(id, method.c_str(), args, done);
      });
}

void Host::idle() {
  if (timer_ || !process_ || !tabs.empty() || pending_) return;
  // 连续的 Cookie 同步只启动一次进程。空闲后留在宿主内存里的只有会话数据。
  timer_ = g_timeout_add(
      1000,
      [](gpointer data) -> gboolean {
        auto* host = static_cast<Host*>(data);
        host->timer_ = 0;
        host->checkpoint();
        return G_SOURCE_REMOVE;
      },
      this);
}

void Host::checkpoint() {
  if (!process_ || !tabs.empty() || pending_) return;
  auto worker = hold(process_);
  channel_.send(0, "cookies", nullptr,
                [weak = weak_from_this(), worker, revision = generation_](wire::Value data,
                                                                          const char* failure) {
                  auto host = weak.lock();
                  if (!host || host->process_ != worker.get() || revision != host->generation_ ||
                      !host->tabs.empty())
                    return;
                  if (failure)
                    g_warning("无法保存网页会话: %s", failure);
                  else
                    host->cookies_ = data;
                  host->stop();
                });
}

void Host::receive(wire::Call call, int id, const std::string& method, wire::Value value) {
  auto it = tabs.find(id);
  if (it == tabs.end()) return wire::success(call);
  it->second->event(call, method, value);
}
}  // namespace flux
