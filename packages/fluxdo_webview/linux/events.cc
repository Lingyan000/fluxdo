#include "plugin.h"

namespace flux {
namespace {
Value headers(SoupMessageHeaders* values) {
  GVariantDict map;
  g_variant_dict_init(&map, nullptr);
  if (values)
    soup_message_headers_foreach(
        values,
        [](const char* key, const char* value, gpointer m) {
          g_variant_dict_insert_value(static_cast<GVariantDict*>(m), key, str(value).get());
        },
        &map);
  return own(g_variant_dict_end(&map));
}

Value request(WebKitNavigationAction* action) {
  auto* req = webkit_navigation_action_get_request(action);
  auto* frame = webkit_navigation_action_get_frame_name(action);
  bool main = !frame || !*frame || g_str_equal(frame, "_top") || g_str_equal(frame, "_self");
  return object({{"url", str(webkit_uri_request_get_uri(req))},
                 {"headers", headers(webkit_uri_request_get_http_headers(req))},
                 {"main", boolean(main)},
                 {"gesture", boolean(webkit_navigation_action_is_user_gesture(action))},
                 {"link", boolean(webkit_navigation_action_get_navigation_type(action) ==
                                  WEBKIT_NAVIGATION_TYPE_LINK_CLICKED)}});
}

void resolve(WebKitPolicyDecision* decision, bool allow, bool display) {
  if (!allow)
    webkit_policy_decision_ignore(decision);
  else if (display)
    webkit_policy_decision_use(decision);
  else
    webkit_policy_decision_download(decision);
}
}  // namespace

void Page::emit(const char* event, Value data) {
  if (!closed_) engine_.channel.send(id_, event, data);
}

// WebKit 会保留等待答复的页面。关闭、通道超时和正常返回共用同一个出口。
void Page::decide(const char* event, Value data, Decision done) {
  if (closed_) return done(nullptr);
  unsigned id = ++serial_;
  pending_.emplace(id, std::move(done));
  engine_.channel.send(
      id_, event, data,
      [weak = weak_from_this(), id](Value value, const char*) {
        if (auto page = weak.lock()) page->answer(id, value);
      },
      cancel_);
}

void Page::answer(unsigned id, Value value) {
  auto entry = pending_.extract(id);
  if (!entry.empty()) entry.mapped()(value);
}

gboolean Page::message(JSCValue* value, WebKitScriptMessageReply* reply) {
  if (!jsc_value_is_string(value)) return FALSE;
  g_autofree char* body = jsc_value_to_string(value);
  if (!body || (windowScripts_ && !g_str_has_prefix(body, windowToken_.c_str()))) return FALSE;
  if (document_.empty()) {
    webkit_script_message_reply_return_error_message(reply, "Invalid document");
    return TRUE;
  }
  auto data =
      object({{"url", str(document_.c_str())}, {"main", boolean(true)}, {"body", str(body)}});
  auto context = hold(jsc_value_get_context(value));
  webkit_script_message_reply_ref(reply);
  decide("message", data, [reply, context](Value result) {
    g_autoptr(JSCValue) value = is(result, G_VARIANT_TYPE_STRING)
                                    ? jsc_value_new_string(context.get(), text(result))
                                    : jsc_value_new_null(context.get());
    webkit_script_message_reply_return_value(reply, value);
    webkit_script_message_reply_unref(reply);
  });
  return TRUE;
}

gboolean Page::policy(WebKitPolicyDecision* decision, WebKitPolicyDecisionType type) {
  if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION && flag(options_, "navigation")) {
    auto* action = webkit_navigation_policy_decision_get_navigation_action(
        WEBKIT_NAVIGATION_POLICY_DECISION(decision));
    decide("navigate", request(action),
           [target = hold(decision)](Value result) { resolve(target.get(), flag(result), true); });
    return TRUE;
  }
  if (type != WEBKIT_POLICY_DECISION_TYPE_RESPONSE) return FALSE;
  auto* check = WEBKIT_RESPONSE_POLICY_DECISION(decision);
  auto* response = webkit_response_policy_decision_get_response(check);
  auto* url = webkit_uri_response_get_uri(response);
  auto* http = webkit_uri_response_get_http_headers(response);
  auto status = webkit_uri_response_get_status_code(response);
  bool main = webkit_response_policy_decision_is_main_frame_main_resource(check);
  bool display = webkit_response_policy_decision_is_mime_type_supported(check);
  if (status >= 400 && flag(options_, "httpError")) {
    emit("httpError", object({{"url", str(url)},
                              {"main", boolean(main)},
                              {"status", num(status)},
                              {"responseHeaders", headers(http)}}));
  }
  if (!flag(options_, "response")) return FALSE;
  auto args = object({{"url", str(url)},
                      {"main", boolean(main)},
                      {"status", num(status)},
                      {"length", num(webkit_uri_response_get_content_length(response))},
                      {"display", boolean(display)},
                      {"headers", headers(http)}});
  decide("response", args, [target = hold(decision), display](Value result) {
    resolve(target.get(), flag(result), display);
  });
  return TRUE;
}

void Page::download(WebKitDownload* download) {
  if (!flag(options_, "download")) return;
  auto data =
      object({{"url", str(webkit_uri_request_get_uri(webkit_download_get_request(download)))}});
  if (auto* response = webkit_download_get_response(download)) {
    put(data, "filename", str(webkit_uri_response_get_suggested_filename(response)));
    put(data, "mimeType", str(webkit_uri_response_get_mime_type(response)));
    put(data, "length", num(webkit_uri_response_get_content_length(response)));
  }
  emit("download", data);
}

WebKitWebView* Page::window(WebKitNavigationAction* action) {
  if (!flag(options_, "popup") || !flag(options_, "windows")) return nullptr;
  auto popup = std::make_unique<Popup>(id_, web());
  auto* child = popup->surface->web;
  // WebKit 同步索取子视图。暂停首次导航，等新宿主安装脚本并完成接管。
  g_signal_connect(child, "decide-policy",
                   G_CALLBACK(+[](WebKitWebView*, WebKitPolicyDecision* decision,
                                  WebKitPolicyDecisionType type, Popup* popup) -> gboolean {
                     if (type != WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION) return FALSE;
                     popup->resume(false);
                     popup->waiting = WEBKIT_POLICY_DECISION(g_object_ref(decision));
                     return TRUE;
                   }),
                   popup.get());
  int id = ++engine_.nextWindow;
  struct Expiry {
    Engine* engine;
    int id;
  };
  popup->expiry = g_timeout_add_seconds_full(
      G_PRIORITY_DEFAULT, 30,
      [](gpointer p) -> gboolean {
        auto* item = static_cast<Expiry*>(p);
        auto entry = item->engine->popups.extract(item->id);
        if (!entry.empty()) entry.mapped()->expiry = 0;
        return G_SOURCE_REMOVE;
      },
      new Expiry{&engine_, id}, [](gpointer p) { delete static_cast<Expiry*>(p); });
  auto args = request(action);
  put(args, "windowId", num(id));
  // GTK 4 提前映射关联视图时可能丢掉 window.open 的首次导航。
  // 等待 WebKit 完成子窗口初始化，期间首次策略请求仍由 Popup 暂存。
  popup->show = [this, id, args] {
    decide("popup", args, [this, id](Value result) {
      if (!flag(result)) engine_.popups.erase(id);
    });
  };
  g_signal_connect(child, "ready-to-show", G_CALLBACK(+[](WebKitWebView*, Popup* pending) {
                     if (auto show = std::exchange(pending->show, {})) show();
                   }),
                   popup.get());
  engine_.popups.emplace(id, std::move(popup));
  // create 信号已处理返回值的引用。额外持有一次会让每个弹出窗口残留。
  return child;
}

gboolean Page::trust(const char* uri, GTlsCertificate* certificate) {
  if (!flag(options_, "trust") || !certificate) return FALSE;
  g_autoptr(GUri) parsed = g_uri_parse(uri, G_URI_FLAGS_NONE, nullptr);
  if (!parsed || !g_uri_get_host(parsed)) return FALSE;
  g_autoptr(GByteArray) der = nullptr;
  g_object_get(certificate, "certificate", &der, nullptr);
  if (!der || !der->len) return FALSE;
  std::string host = g_uri_get_host(parsed);
  int port = g_uri_get_port(parsed);
  auto data = object({{"host", str(host.c_str())},
                      {"port", num(port > 0 ? port : 443)},
                      {"certificate", bytes(der->data, der->len)}});
  decide("trust", data,
         [this, host, cert = hold(certificate), url = std::string(uri),
          issued = navigation_](Value result) {
           if (closed_ || issued != navigation_) return;
           if (!g_str_equal(text(result), "proceed")) {
             emit("error", object({{"url", str(url.c_str())},
                                   {"main", boolean(true)},
                                   {"type", str("certificate")},
                                   {"description", str("TLS certificate rejected")}}));
             return;
           }
           webkit_network_session_allow_tls_certificate_for_host(
               webkit_web_view_get_network_session(web()), cert.get(), host.c_str());
           webkit_web_view_load_uri(web(), url.c_str());
         });
  return TRUE;
}

void Page::eventError(const char* uri, GError* cause) {
  const char* type = "unknown";
  if (g_error_matches(cause, WEBKIT_NETWORK_ERROR, WEBKIT_NETWORK_ERROR_CANCELLED) ||
      g_error_matches(cause, WEBKIT_POLICY_ERROR,
                      WEBKIT_POLICY_ERROR_FRAME_LOAD_INTERRUPTED_BY_POLICY_CHANGE))
    type = "cancelled";
  else if (cause->domain == G_TLS_ERROR)
    type = "certificate";
  else if (cause->domain == G_RESOLVER_ERROR)
    type = "hostLookup";
  else if (g_error_matches(cause, G_IO_ERROR, G_IO_ERROR_TIMED_OUT))
    type = "timeout";
  else if (g_error_matches(cause, WEBKIT_NETWORK_ERROR, WEBKIT_NETWORK_ERROR_TRANSPORT))
    type = "connectionAborted";
  emit("error", object({{"url", str(uri)},
                        {"main", boolean(true)},
                        {"type", str(type)},
                        {"description", str(cause->message)}}));
}

void Page::matches() {
  emit("found",
       object({{"index", num(findIndex_)}, {"count", num(findCount_)}, {"done", boolean(true)}}));
}

// 由 Flutter 所在的 GTK 3 窗口显示原生对话框，网页进程中不运行嵌套事件循环。
gboolean Page::dialog(WebKitScriptDialog* request) {
  auto type = webkit_script_dialog_get_dialog_type(request);
  bool prompt = type == WEBKIT_SCRIPT_DIALOG_PROMPT;
  auto data = object(
      {{"message", str(webkit_script_dialog_get_message(request))},
       {"url", str(webkit_web_view_get_uri(web()))},
       {"alert", boolean(type == WEBKIT_SCRIPT_DIALOG_ALERT)},
       {"prompt", boolean(prompt)},
       {"initial", str(prompt ? webkit_script_dialog_prompt_get_default_text(request) : "")}});
  webkit_script_dialog_ref(request);
  decide("dialog", data, [request, type](Value value) {
    if (type == WEBKIT_SCRIPT_DIALOG_PROMPT && is(value, G_VARIANT_TYPE_STRING))
      webkit_script_dialog_prompt_set_text(request, text(value));
    if (type == WEBKIT_SCRIPT_DIALOG_CONFIRM || type == WEBKIT_SCRIPT_DIALOG_BEFORE_UNLOAD_CONFIRM)
      webkit_script_dialog_confirm_set_confirmed(request, flag(value));
    webkit_script_dialog_close(request);
    webkit_script_dialog_unref(request);
  });
  return TRUE;
}

gboolean Page::chooseFiles(WebKitFileChooserRequest* request) {
  std::vector<Value> types;
  for (auto p = webkit_file_chooser_request_get_mime_types(request); p && *p; ++p)
    types.push_back(str(*p));
  auto data =
      object({{"multiple", boolean(webkit_file_chooser_request_get_select_multiple(request))},
              {"types", array(types)},
              {"confirm", get(options_, "confirmLabel")},
              {"cancel", get(options_, "cancelLabel")}});
  decide("files", data, [request = hold(request)](Value value) {
    if (!count(value)) return webkit_file_chooser_request_cancel(request.get());
    std::vector<const char*> paths;
    for (size_t i = 0; i < count(value); ++i) paths.push_back(text(at(value, i)));
    paths.push_back(nullptr);
    webkit_file_chooser_request_select_files(request.get(), paths.data());
  });
  return TRUE;
}

void Page::listen() {
  auto* view = web();
  auto on = [this](auto* sender, const char* event, auto callback) {
    g_signal_connect(sender, event, G_CALLBACK(+callback), this);
  };
  on(webkit_web_view_get_user_content_manager(view), "script-message-with-reply-received::fluxdo",
     [](WebKitUserContentManager*, JSCValue* value, WebKitScriptMessageReply* reply,
        Page* self) -> gboolean { return self->message(value, reply); });
  on(view, "load-changed", [](WebKitWebView* web, WebKitLoadEvent step, Page* self) {
    auto* uri = webkit_web_view_get_uri(web);
    switch (step) {
      case WEBKIT_LOAD_STARTED:
        ++self->navigation_;
        self->document_.clear();
        self->emit("start", str(uri));
        break;
      case WEBKIT_LOAD_COMMITTED:
        self->document_ = string(uri);
        self->inject(true);
        self->emit("commit", str(uri));
        break;
      case WEBKIT_LOAD_FINISHED:
        if (!self->document_.empty()) self->inject(false);
        self->emit("stop", str(uri));
        break;
      case WEBKIT_LOAD_REDIRECTED:
        break;
    }
  });
  on(view, "notify::title", [](WebKitWebView* web, GParamSpec*, Page* self) {
    self->emit("title", str(webkit_web_view_get_title(web)));
  });
  on(view, "notify::uri", [](WebKitWebView* web, GParamSpec*, Page* self) {
    self->emit("history", object({{"url", str(webkit_web_view_get_uri(web))}}));
  });
  on(view, "notify::estimated-load-progress", [](WebKitWebView* web, GParamSpec*, Page* self) {
    self->emit("progress",
               num(std::lround(webkit_web_view_get_estimated_load_progress(web) * 100)));
  });
  on(view, "decide-policy",
     [](WebKitWebView*, WebKitPolicyDecision* d, WebKitPolicyDecisionType t, Page* self) {
       return self->policy(d, t);
     });
  on(view, "load-failed",
     [](WebKitWebView*, WebKitLoadEvent, const char* uri, GError* error, Page* self) -> gboolean {
       self->eventError(uri, error);
       return TRUE;
     });
  on(view, "load-failed-with-tls-errors",
     [](WebKitWebView*, const char* uri, GTlsCertificate* cert, GTlsCertificateFlags, Page* self) {
       return self->trust(uri, cert);
     });
  if (flag(options_, "noMenu")) {
    on(view, "context-menu",
       [](WebKitWebView*, WebKitContextMenu*, WebKitHitTestResult*, Page*) -> gboolean {
         return TRUE;
       });
  }
  on(view, "permission-request",
     [](WebKitWebView*, WebKitPermissionRequest* request, Page*) -> gboolean {
       webkit_permission_request_deny(request);
       return TRUE;
     });
  on(view, "script-dialog",
     [](WebKitWebView*, WebKitScriptDialog* request, Page* self) { return self->dialog(request); });
  on(view, "run-file-chooser", [](WebKitWebView*, WebKitFileChooserRequest* request, Page* self) {
    return self->chooseFiles(request);
  });
  on(view, "create", [](WebKitWebView*, WebKitNavigationAction* action, Page* self) {
    return self->window(action);
  });
  on(view, "close", [](WebKitWebView*, Page* self) { self->emit("closed"); });
  on(view, "web-process-terminated",
     [](WebKitWebView*, WebKitWebProcessTerminationReason, Page* self) {
       self->emit("dismiss");
       ++self->navigation_;
       self->document_.clear();
       self->emit("terminated");
     });
  auto* find = webkit_web_view_get_find_controller(view);
  on(find, "found-text", [](WebKitFindController*, guint count, Page* self) {
    if (count <= G_MAXINT) self->findCount_ = count;
    self->matches();
  });
  on(find, "failed-to-find-text", [](WebKitFindController*, Page* self) {
    self->findCount_ = self->findIndex_ = 0;
    self->matches();
  });
}
}  // namespace flux
