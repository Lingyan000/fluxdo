#pragma once

#include "channel.h"
#include "transport.h"
#include "wnv_compositor.h"
#include "wnv_renderer.h"

namespace flux {
wire::Value pack(Value value);
Value unpack(const wire::Value& value);

struct Tab;

// 一个槽位对应一条 GDK 显示连接。网页关闭后原生窗口销毁，槽位才可交给下一页。
struct Output {
  std::unique_ptr<wnv::Compositor> compositor;
  Tab* owner = nullptr;
  bool open(std::string* reason);
};

struct Displays {
  std::unique_ptr<wnv::Compositor> anchor;
  std::vector<std::shared_ptr<Output>> slots;
};

class Host : public std::enable_shared_from_this<Host> {
 public:
  static std::shared_ptr<Host> shared();
  ~Host();
  int nextId() { return ++serial_; }
  std::map<int, Tab*> tabs;
  std::shared_ptr<Output> acquire(std::string* reason);
  void request(int id, std::string method, wire::Value args, wire::Reply reply);
  void idle();

 private:
  int serial_ = 0;
  unsigned pending_ = 0;
  unsigned generation_ = 0;
  guint timer_ = 0;
  wire::Channel channel_;
  std::shared_ptr<Displays> displays_;
  GSubprocess* process_ = nullptr;
  wire::Value cookies_, proxy_;
  std::vector<std::function<void(const char*)>> waiting_;
  bool restoring_ = false;
  bool start(std::string* reason);
  void ready(const char* failure);
  void stop();
  void disconnected();
  void checkpoint();
  void receive(wire::Call call, int id, const std::string& method, wire::Value args);
};

struct Engine {
  std::shared_ptr<Host> host = Host::shared();
  FlBinaryMessenger* messenger;
  FlTextureRegistrar* textures;
  GWeakRef view;
  std::map<int, std::unique_ptr<Tab>> pages;
  explicit Engine(FlPluginRegistrar* registrar);
  ~Engine();
  void handle(Call call);
};

struct Tab {
  Engine& engine;
  const int id;
  std::string name;
  FlMethodChannel* channel = nullptr;
  GCancellable* cancel = g_cancellable_new();
  std::shared_ptr<Output> output;
  WnvTexture* texture = nullptr;
  uint64_t revision = 0;
  bool active = false;
  bool focused = false;
  bool mapped = false;
  bool closed = false;
  std::vector<Reply> waiting;
  GtkWidget* panel = nullptr;
  std::function<void(int)> panelReply;
  GtkClipboard* clipboard = nullptr;
  GWeakRef parent;
  explicit Tab(Engine& engine, int local);
  ~Tab();
  void create(Call call, Value args);
  void close(Call call, bool shutdown = false);
  void terminated();
  void handle(Call call);
  void forward(Call call);
  void event(wire::Call call, const std::string& method, const wire::Value& value);
  GtkWindow* panelParent();
  void present(GtkWidget* widget, std::function<void(int)> reply);
  void dismiss(int response = GTK_RESPONSE_CANCEL);
  void dialog(wire::Call call, const wire::Value& args);
  void chooseFiles(wire::Call call, const wire::Value& args);
  int64_t attach();
  void detach(bool shutdown = false);
  void frame();
  void cursor(const wnv::CursorImage* cursor);
  void selection(const std::vector<std::string>& types);
  void input(const std::string& method, Value args);
  void bindWindow();
  void focus(bool value);
  void offerSelection();
};
}  // namespace flux
