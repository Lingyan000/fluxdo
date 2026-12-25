#include "plugin.h"

namespace flux {
namespace {
void script(WebKitUserContentManager* manager, const char* code, bool main, bool start) {
  auto* source = webkit_user_script_new(
      code, main ? WEBKIT_USER_CONTENT_INJECT_TOP_FRAME : WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES,
      start ? WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START
            : WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_END,
      nullptr, nullptr);
  webkit_user_content_manager_add_script(manager, source);
  webkit_user_script_unref(source);
}

void navigate(WebKitWebView* web, Call call, Value args) {
  const char* method = text(args, "method");
  if ((*method && g_ascii_strcasecmp(method, "GET")) ||
      is(get(args, "body"), FL_VALUE_TYPE_UINT8_LIST))
    return error(call, "WPE 导航仅支持 GET");
  auto* uri = text(args, "url");
  if (!*uri) return error(call, "缺少网页地址");
  g_autoptr(WebKitURIRequest) request = webkit_uri_request_new(uri);
  auto headers = get(args, "headers");
  if (auto* http = webkit_uri_request_get_http_headers(request)) {
    for (size_t i = 0; i < count(headers); ++i) {
      soup_message_headers_replace(http, text(fl_value_get_map_key(headers, i)),
                                   text(fl_value_get_map_value(headers, i)));
    }
  }
  webkit_web_view_load_request(web, request);
  success(call);
}

void loadData(WebKitWebView* web, Value args) {
  const char* base = text(args, "baseUrl");
  const char* history = text(args, "historyUrl");
  const char* mime = text(args, "mimeType");
  const char* data = text(args, "data");
  if (!*base) base = nullptr;
  if (!g_ascii_strcasecmp(mime, "text/html")) {
    if (*history && g_strcmp0(history, base))
      webkit_web_view_load_alternate_html(web, data, history, base);
    else
      webkit_web_view_load_html(web, data, base);
  } else {
    g_autoptr(GBytes) bytes = g_bytes_new(data, strlen(data));
    webkit_web_view_load_bytes(web, bytes, mime, text(args, "encoding"), base);
  }
}

void evaluated(GObject* source, GAsyncResult* result, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  g_autoptr(JSCValue) value =
      webkit_web_view_evaluate_javascript_finish(WEBKIT_WEB_VIEW(source), result, nullptr);
  if (!value || jsc_value_is_undefined(value)) return success(call);
  g_autofree char* json = jsc_value_to_json(value, 0);
  success(call, json ? str(json) : nullptr);
}
}  // namespace

Page::Page(Engine& engine, int id, Value args)
    : engine_(engine),
      id_(id),
      name_("fluxdo/webview/" + std::to_string(id)),
      options_(fl_value_ref(get(args, "options"))) {}

Page::~Page() {
  close();
  fl_value_unref(options_);
  if (windowScripts_) fl_value_unref(windowScripts_);
}

void Page::inject(bool start) {
  for (size_t i = 0; i < count(windowScripts_); ++i) {
    auto item = fl_value_get_list_value(windowScripts_, i);
    if (flag(item, "start") == start)
      webkit_web_view_evaluate_javascript(web(), text(item, "source"), -1, nullptr, nullptr,
                                          cancel_, nullptr, nullptr);
  }
}

void Page::create(Call call, Value args) {
  auto fail = [&](const char* why) {
    close();
    engine_.pages.erase(id_);
    error(call, why);
  };
  if (auto window = integer(get(args, "windowId"))) {
    auto entry = engine_.popups.extract(window);
    if (entry.empty()) return fail("窗口已关闭");
    popup_ = std::move(entry.mapped());
    if (popup_->expiry) g_source_remove(popup_->expiry);
    popup_->expiry = 0;
    g_signal_handlers_disconnect_by_data(popup_->surface->web, popup_.get());
    surface_ = std::move(popup_->surface);
  } else {
    // 同一引擎的存活页面共享进程池，最后一页关闭时自然释放。
    // Cookie 和站点存储属于 network session，不随渲染进程一起清空。
    g_autoptr(WebKitWebContext) context =
        static_cast<WebKitWebContext*>(g_weak_ref_get(&engine_.context));
    if (!context) {
      context = webkit_web_context_new();
      g_weak_ref_set(&engine_.context, context);
    }
    g_autoptr(WebKitNetworkSession) ephemeral =
        flag(options_, "incognito") ? webkit_network_session_new_ephemeral() : nullptr;
    surface_ = std::make_unique<Surface>(engine_.textures);
    if (!surface_->create(context, ephemeral ? ephemeral : engine_.defaultSession()))
      return fail("无法创建 WPE WebView");
  }
  auto* view = web();
  auto* settings = webkit_web_view_get_settings(view);
  if (*text(options_, "userAgent"))
    webkit_settings_set_user_agent(settings, text(options_, "userAgent"));
  webkit_settings_set_enable_javascript(settings, flag(options_, "javascript"));
  webkit_settings_set_javascript_can_open_windows_automatically(settings,
                                                                flag(options_, "scriptWindows"));
  webkit_settings_set_auto_load_images(settings, !flag(options_, "blockImages"));
  webkit_settings_set_enable_page_cache(settings, flag(options_, "cache"));
  webkit_settings_set_enable_developer_extras(settings, flag(options_, "inspectable"));
  webkit_settings_set_media_playback_requires_user_gesture(settings,
                                                           flag(options_, "mediaGesture"));
  webkit_settings_set_media_playback_allows_inline(settings, flag(options_, "inlineMedia"));
  webkit_settings_set_enable_fullscreen(settings, flag(options_, "fullscreen"));
  if (flag(options_, "transparent")) {
    WebKitColor clear{};
    webkit_web_view_set_background_color(view, &clear);
  }

  auto* manager = webkit_web_view_get_user_content_manager(view);
  if (!popup_ && !webkit_user_content_manager_register_script_message_handler_with_reply(
                     manager, "fluxdo", nullptr))
    return fail("无法注册网页消息通道");
  auto scripts = get(args, "scripts");
  if (*text(args, "windowToken")) {
    // window.open 的父子共享内容管理器。共享脚本不含任何窗口凭证，
    // 在原生文档提交时只给对应的顶层页面安装自己的桥和业务脚本。
    windowToken_ = "[\"" + std::string(text(args, "windowToken")) + "\",";
    windowScripts_ = fl_value_ref(scripts);
    if (!popup_)
      script(manager, R"JS((()=>{
      const ready=new Promise(resolve=>addEventListener('flutterInAppWebViewPlatformReady',
        ()=>resolve(window.flutter_inappwebview),{once:true}));
      window.flutter_inappwebview={
        callHandler:(...a)=>ready.then(bridge=>bridge.callHandler(...a)),
        postText:(...a)=>ready.then(bridge=>bridge.postText(...a))
      };
    })())JS",
             true, true);
  } else {
    for (size_t i = 0; i < count(scripts); ++i) {
      auto item = fl_value_get_list_value(scripts, i);
      // WPE 的消息回调没有发件帧信息，桥的凭证只注入顶层文档。
      bool main = flag(item, "main") || (i == 0 && flag(options_, "javascript"));
      script(manager, text(item, "source"), main, flag(item, "start"));
    }
  }
  auto texture = flag(args, "headless") ? 0 : surface_->attach();
  if (texture < 0) return fail("无法注册网页纹理");
  if (flag(args, "headless")) surface_->active(true);
  channel_ = channel(engine_.messenger, name_.c_str());
  fl_method_channel_set_method_call_handler(
      channel_,
      [](FlMethodChannel*, Call call, gpointer data) { static_cast<Page*>(data)->handle(call); },
      this, nullptr);
  listen();
  success(call, num(texture));
}

void Page::close(bool shutdown) {
  if (closed_) return;
  closed_ = true;
  g_cancellable_cancel(cancel_);
  if (channel_) {
    // 正常关页时移除整个通道。引擎退出时消息表已在清理，不可重入修改。
    if (!shutdown)
      fl_binary_messenger_set_message_handler_on_channel(engine_.messenger, name_.c_str(), nullptr,
                                                         nullptr, nullptr);
    g_clear_object(&channel_);
  }
  if (auto* view = web()) {
    auto* manager = webkit_web_view_get_user_content_manager(view);
    g_signal_handlers_disconnect_by_data(view, this);
    g_signal_handlers_disconnect_by_data(webkit_web_view_get_find_controller(view), this);
    g_signal_handlers_disconnect_by_data(manager, this);
    if (!windowScripts_) {
      webkit_user_content_manager_unregister_script_message_handler(manager, "fluxdo", nullptr);
      webkit_user_content_manager_remove_all_scripts(manager);
    }
    webkit_web_view_stop_loading(view);
  }
  while (!pending_.empty()) answer(pending_.begin()->first, nullptr);
  engine_.dropWindows(id_);
  popup_.reset();
  surface_.reset();
  g_clear_object(&cancel_);
}

void Page::handle(Call call) {
  std::string method = fl_method_call_get_name(call);
  auto args = fl_method_call_get_args(call);
  auto* view = web();
  if (!view || closed_) return success(call);
  if (method == "eval") {
    return webkit_web_view_evaluate_javascript(view, text(args), -1, nullptr, nullptr, cancel_,
                                               evaluated, g_object_ref(call));
  }
  if (method == "loadUrl") return navigate(view, call, args);
  if (method == "url") return success(call, str(webkit_web_view_get_uri(view)));
  if (method == "title") return success(call, str(webkit_web_view_get_title(view)));
  if (method == "userAgent")
    return success(call, str(webkit_settings_get_user_agent(webkit_web_view_get_settings(view))));
  if (method == "progress")
    return success(call, num(std::lround(100 * webkit_web_view_get_estimated_load_progress(view))));
  if (method == "canBack") return success(call, boolean(webkit_web_view_can_go_back(view)));
  if (method == "canForward") return success(call, boolean(webkit_web_view_can_go_forward(view)));
  if (method == "frameRevision") return success(call, num(surface_->revision()));
  if (method == "screenshot") return surface_->capture(args, call);

  if (method == "loadData")
    loadData(view, args);
  else if (method == "adopt") {
    if (!popup_) return error(call, "待接管窗口不存在");
    popup_->resume(true);
    popup_.reset();
  } else if (method == "active")
    surface_->active(flag(args));
  else if (method == "back")
    webkit_web_view_go_back(view);
  else if (method == "forward")
    webkit_web_view_go_forward(view);
  else if (method == "reload")
    webkit_web_view_reload(view);
  else if (method == "stop")
    webkit_web_view_stop_loading(view);
  else if (method == "mute" || method == "suspendMedia")
    webkit_web_view_set_is_muted(view, flag(args));
  else if (method == "find" || method == "findNext" || method == "clearFind") {
    auto* find = webkit_web_view_get_find_controller(view);
    if (method == "findNext") {
      if (findCount_ > 0)
        findIndex_ = (findIndex_ + (flag(args) ? 1 : -1) + findCount_) % findCount_;
      if (flag(args))
        webkit_find_controller_search_next(find);
      else
        webkit_find_controller_search_previous(find);
    } else {
      findIndex_ = findCount_ = 0;
      if (*text(args))
        webkit_find_controller_search(
            find, text(args),
            WEBKIT_FIND_OPTIONS_CASE_INSENSITIVE | WEBKIT_FIND_OPTIONS_WRAP_AROUND, G_MAXUINT);
      else
        webkit_find_controller_search_finish(find);
    }
  } else if (method == "bounds" || method == "pointer" || method == "wheel" || method == "key" ||
             method == "focus")
    surface_->input(method, args);
  else if (method != "lowMemory" && method != "pause") {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  success(call);
}
}  // namespace flux
