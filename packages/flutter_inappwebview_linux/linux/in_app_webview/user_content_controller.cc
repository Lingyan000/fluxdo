// WPE WebKit User Content Controller implementation
//
// The WPE WebKit API for user content management is identical to WebKitGTK,
// so this implementation follows the same patterns.

#include "user_content_controller.h"

#include <jsc/jsc.h>

#include <algorithm>
#include <exception>
#include <nlohmann/json.hpp>

#include "../utils/log.h"

namespace flutter_inappwebview_plugin {

using json = nlohmann::json;

namespace {

constexpr const char* kSharedUccStateDataKey = "fluxdo-shared-user-content-state";

// 挂在共享 WebKitUserContentManager 上的桥接引用计数状态：
// 多窗口（related-view）共享同一 WebKitUserContentManager 时，共享 JS 桥名称、信号与插件脚本
// 由首个视图安装、所有共享视图共同持有计数，仅在最后一个共享视图析构时才统一注销与移除。
struct SharedUserContentManagerState {
  size_t controller_count = 0;
  std::vector<UserContentController*> active_controllers;

  // 共享 JS 桥密钥（首个注册视图写入，共享 manager 的子视图沿用同一密钥）
  std::string shared_bridge_secret;

  // 共享插件脚本：仅在最后一个共享控制器析构时才从 WebKit 移除并 unref
  bool shared_plugin_scripts_installed = false;
  std::vector<WebKitUserScript*> shared_plugin_scripts;

  // 共享消息处理器引用计数与信号 ID
  std::map<std::string, size_t> message_handler_refcounts;
  std::map<std::string, gulong> message_handler_signal_ids;

  std::map<std::string, size_t> reply_handler_refcounts;
  std::map<std::string, gulong> reply_handler_signal_ids;

  ~SharedUserContentManagerState() {
    for (WebKitUserScript* wkScript : shared_plugin_scripts) {
      if (wkScript != nullptr) {
        webkit_user_script_unref(wkScript);
      }
    }
    shared_plugin_scripts.clear();
  }
};

SharedUserContentManagerState* GetSharedState(WebKitUserContentManager* manager) {
  if (manager == nullptr || !WEBKIT_IS_USER_CONTENT_MANAGER(manager)) {
    return nullptr;
  }
  return static_cast<SharedUserContentManagerState*>(
      g_object_get_data(G_OBJECT(manager), kSharedUccStateDataKey));
}

SharedUserContentManagerState* GetOrCreateSharedState(WebKitUserContentManager* manager) {
  if (manager == nullptr || !WEBKIT_IS_USER_CONTENT_MANAGER(manager)) {
    return nullptr;
  }
  auto* state = GetSharedState(manager);
  if (state == nullptr) {
    state = new SharedUserContentManagerState();
    g_object_set_data_full(
        G_OBJECT(manager), kSharedUccStateDataKey, state,
        +[](gpointer data) { delete static_cast<SharedUserContentManagerState*>(data); });
  }
  return state;
}

}  // namespace

UserContentController::UserContentController(WebKitWebView* webview) : webview_(webview) {
  if (webview_ != nullptr) {
    content_manager_ = webkit_web_view_get_user_content_manager(webview_);
  }
  if (auto* sharedState = GetOrCreateSharedState(content_manager_); sharedState != nullptr) {
    sharedState->controller_count++;
    sharedState->active_controllers.push_back(this);
  }
}

UserContentController::~UserContentController() {
  // Check if webview is still valid - the content manager becomes invalid
  // when the webview is destroyed
  bool manager_valid = content_manager_ != nullptr && webview_ != nullptr &&
                       WEBKIT_IS_WEB_VIEW(webview_) &&
                       WEBKIT_IS_USER_CONTENT_MANAGER(content_manager_);

  auto* sharedState = manager_valid ? GetSharedState(content_manager_) : nullptr;

  if (sharedState != nullptr) {
    // 1. 先从活跃控制器列表摘除本实例，确保后续共享信号不再路由到本对象
    auto& active = sharedState->active_controllers;
    active.erase(std::remove(active.begin(), active.end(), this), active.end());

    // 2. 递减本实例参与的共享消息处理器引用计数；仅当引用计数归零时才断开信号并注销
    for (const auto& name : registered_message_handlers_) {
      auto rcIt = sharedState->message_handler_refcounts.find(name);
      if (rcIt != sharedState->message_handler_refcounts.end() && rcIt->second > 0) {
        rcIt->second--;
        if (rcIt->second == 0) {
          auto sigIt = sharedState->message_handler_signal_ids.find(name);
          if (sigIt != sharedState->message_handler_signal_ids.end()) {
            if (sigIt->second != 0) {
              g_signal_handler_disconnect(content_manager_, sigIt->second);
            }
            sharedState->message_handler_signal_ids.erase(sigIt);
          }
          webkit_user_content_manager_unregister_script_message_handler(content_manager_,
                                                                        name.c_str(), nullptr);
          sharedState->message_handler_refcounts.erase(rcIt);
        }
      }
    }

    for (const auto& name : registered_message_handlers_with_reply_) {
      auto rcIt = sharedState->reply_handler_refcounts.find(name);
      if (rcIt != sharedState->reply_handler_refcounts.end() && rcIt->second > 0) {
        rcIt->second--;
        if (rcIt->second == 0) {
          auto sigIt = sharedState->reply_handler_signal_ids.find(name);
          if (sigIt != sharedState->reply_handler_signal_ids.end()) {
            if (sigIt->second != 0) {
              g_signal_handler_disconnect(content_manager_, sigIt->second);
            }
            sharedState->reply_handler_signal_ids.erase(sigIt);
          }
          webkit_user_content_manager_unregister_script_message_handler(content_manager_,
                                                                        name.c_str(), nullptr);
          sharedState->reply_handler_refcounts.erase(rcIt);
        }
      }
    }
  }

  registered_message_handlers_.clear();
  registered_message_handlers_with_reply_.clear();
  script_message_with_reply_handlers_.clear();

  // 3. 按所有者仅移除本实例添加的普通用户脚本，绝不调用 remove_all_scripts
  removeOwnedUserScripts(manager_valid);

  // 4. 递减共享控制器计数；仅当最后一个共享本 manager 的控制器析构时才移除共享插件脚本
  if (sharedState != nullptr) {
    if (sharedState->controller_count > 0) {
      sharedState->controller_count--;
    }
    if (sharedState->controller_count == 0) {
      for (WebKitUserScript* wkScript : sharedState->shared_plugin_scripts) {
        if (wkScript != nullptr) {
          webkit_user_content_manager_remove_script(content_manager_, wkScript);
          webkit_user_script_unref(wkScript);
        }
      }
      sharedState->shared_plugin_scripts.clear();
      sharedState->shared_plugin_scripts_installed = false;
      sharedState->shared_bridge_secret.clear();
    }
  }

  document_start_scripts_.clear();
  document_end_scripts_.clear();
  plugin_scripts_.clear();
}

std::string UserContentController::getOrSetSharedBridgeSecret(const std::string& candidate) {
  auto* sharedState = GetOrCreateSharedState(content_manager_);
  if (sharedState == nullptr) {
    return candidate;
  }
  if (sharedState->shared_bridge_secret.empty()) {
    sharedState->shared_bridge_secret = candidate;
  }
  return sharedState->shared_bridge_secret;
}

bool UserContentController::hasSharedPluginScriptsInstalled() const {
  auto* sharedState = GetSharedState(content_manager_);
  return sharedState != nullptr && sharedState->shared_plugin_scripts_installed;
}

void UserContentController::markSharedPluginScriptsInstalled() {
  auto* sharedState = GetOrCreateSharedState(content_manager_);
  if (sharedState != nullptr) {
    sharedState->shared_plugin_scripts_installed = true;
  }
}

void UserContentController::removeOwnedUserScripts(bool managerValid) {
  for (WebKitUserScript* wkScript : owned_user_scripts_) {
    if (wkScript != nullptr) {
      if (managerValid && content_manager_ != nullptr) {
        webkit_user_content_manager_remove_script(content_manager_, wkScript);
      }
      webkit_user_script_unref(wkScript);
    }
  }
  owned_user_scripts_.clear();
}

void UserContentController::addUserScript(std::shared_ptr<UserScript> userScript) {
  if (userScript == nullptr || content_manager_ == nullptr) {
    return;
  }

  // Store in our list
  if (userScript->injectionTime == UserScriptInjectionTime::atDocumentStart) {
    document_start_scripts_.push_back(userScript);
  } else {
    document_end_scripts_.push_back(userScript);
  }

  // Create and add WebKit user script（保留一份引用用于按所有者精确移除）
  WebKitUserScript* wkScript = createWebKitUserScript(userScript);
  if (wkScript != nullptr) {
    webkit_user_content_manager_add_script(content_manager_, wkScript);
    owned_user_scripts_.push_back(wkScript);
  }
}

void UserContentController::removeUserScriptAt(size_t index,
                                               UserScriptInjectionTime injectionTime) {
  auto& scripts = injectionTime == UserScriptInjectionTime::atDocumentStart
                      ? document_start_scripts_
                      : document_end_scripts_;

  if (index < scripts.size()) {
    scripts.erase(scripts.begin() + index);
    rebuildScripts();
  }
}

void UserContentController::removeUserScriptsByGroupName(const std::string& groupName) {
  auto removeFromVector = [&groupName](std::vector<std::shared_ptr<UserScript>>& scripts) {
    scripts.erase(std::remove_if(scripts.begin(), scripts.end(),
                                 [&groupName](const std::shared_ptr<UserScript>& script) {
                                   return script->groupName.has_value() &&
                                          script->groupName.value() == groupName;
                                 }),
                  scripts.end());
  };

  removeFromVector(document_start_scripts_);
  removeFromVector(document_end_scripts_);
  rebuildScripts();
}

void UserContentController::removeAllUserScripts() {
  document_start_scripts_.clear();
  document_end_scripts_.clear();

  // 仅移除本实例添加的用户脚本，保留本实例插件脚本以及共享 content_manager 上其他视图的脚本
  bool managerValid =
      content_manager_ != nullptr && WEBKIT_IS_USER_CONTENT_MANAGER(content_manager_);
  removeOwnedUserScripts(managerValid);
}

const std::vector<std::shared_ptr<UserScript>>& UserContentController::getUserScripts(
    UserScriptInjectionTime injectionTime) const {
  if (injectionTime == UserScriptInjectionTime::atDocumentStart) {
    return document_start_scripts_;
  }
  return document_end_scripts_;
}

void UserContentController::setScriptMessageHandler(ScriptMessageHandler handler) {
  script_message_handler_ = handler;
}

void UserContentController::registerScriptMessageHandler(const std::string& name) {
  if (content_manager_ == nullptr) {
    return;
  }

  // Check if already registered by this controller
  for (const auto& existing : registered_message_handlers_) {
    if (existing == name) {
      return;
    }
  }

  auto* sharedState = GetOrCreateSharedState(content_manager_);
  if (sharedState == nullptr) {
    return;
  }

  size_t& refcount = sharedState->message_handler_refcounts[name];
  if (refcount == 0) {
    std::string signalName = "script-message-received::" + name;
    // 将信号绑定到挂在共享 content_manager_ 上的 sharedState，避免父视图先析构留下悬空 user_data
    gulong handlerId = g_signal_connect(
        content_manager_, signalName.c_str(), G_CALLBACK(onSharedScriptMessageReceived), sharedState);

    gboolean success = webkit_user_content_manager_register_script_message_handler(
        content_manager_, name.c_str(), nullptr);

    if (!success) {
      if (handlerId != 0) {
        g_signal_handler_disconnect(content_manager_, handlerId);
      }
      sharedState->message_handler_refcounts.erase(name);
      errorLog("UserContentController: Failed to register message handler " + name);
      return;
    }

    sharedState->message_handler_signal_ids[name] = handlerId;
  }

  refcount++;
  registered_message_handlers_.push_back(name);
}

void UserContentController::setScriptMessageWithReplyHandler(const std::string& name,
                                                             ScriptMessageWithReplyHandler handler) {
  script_message_with_reply_handlers_[name] = handler;
}

void UserContentController::registerScriptMessageHandlerWithReply(const std::string& name) {
  if (content_manager_ == nullptr) {
    return;
  }

  // Check if already registered by this controller
  for (const auto& existing : registered_message_handlers_with_reply_) {
    if (existing == name) {
      return;
    }
  }

  auto* sharedState = GetOrCreateSharedState(content_manager_);
  if (sharedState == nullptr) {
    return;
  }

  size_t& refcount = sharedState->reply_handler_refcounts[name];
  if (refcount == 0) {
    std::string signalName = "script-message-with-reply-received::" + name;
    // 将信号绑定到挂在共享 content_manager_ 上的 sharedState，仅在最后一个共享视图析构时才注销
    gulong handlerId = g_signal_connect(
        content_manager_, signalName.c_str(),
        G_CALLBACK(onSharedScriptMessageWithReplyReceived), sharedState);

    gboolean success = webkit_user_content_manager_register_script_message_handler_with_reply(
        content_manager_, name.c_str(), nullptr);

    if (!success) {
      if (handlerId != 0) {
        g_signal_handler_disconnect(content_manager_, handlerId);
      }
      sharedState->reply_handler_refcounts.erase(name);
      errorLog("UserContentController: Failed to register message handler with reply: " + name);
      return;
    }

    sharedState->reply_handler_signal_ids[name] = handlerId;
  }

  refcount++;
  registered_message_handlers_with_reply_.push_back(name);
}

void UserContentController::addPluginScript(std::unique_ptr<PluginScript> pluginScript) {
  if (pluginScript == nullptr || content_manager_ == nullptr) {
    return;
  }

  auto* sharedState = GetOrCreateSharedState(content_manager_);
  if (sharedState == nullptr) {
    return;
  }

  // Register any message handlers required by this script using with_reply API
  // The with_reply API allows proper Promise resolution in iframes
  for (const auto& handlerName : pluginScript->messageHandlerNames) {
    registerScriptMessageHandlerWithReply(handlerName);
  }

  // Create a UserScript from the PluginScript
  auto userScript = std::make_shared<UserScript>(
      pluginScript->groupName, pluginScript->source, pluginScript->injectionTime,
      pluginScript->forMainFrameOnly, pluginScript->allowedOriginRules,
      nullptr  // contentWorld
  );

  // 添加至共享插件脚本集合：仅当最后一个共享本 content_manager_ 的控制器析构时统一移除并 unref
  WebKitUserScript* wkScript = createWebKitUserScript(userScript);
  if (wkScript != nullptr) {
    webkit_user_content_manager_add_script(content_manager_, wkScript);
    sharedState->shared_plugin_scripts.push_back(wkScript);
  }

  plugin_scripts_.push_back(std::move(pluginScript));
}

void UserContentController::dispatchScriptMessage(const std::string& jsonBody,
                                                  JSCContext* jscContext) {
  if (script_message_handler_) {
    script_message_handler_("callHandler", jsonBody, jscContext);
  }
}

void UserContentController::onSharedScriptMessageReceived(WebKitUserContentManager* manager,
                                                          JSCValue* value, gpointer user_data) {
  (void)manager;
  auto* sharedState = static_cast<SharedUserContentManagerState*>(user_data);
  if (sharedState == nullptr || value == nullptr) {
    return;
  }

  try {
    // Get the JSCContext from the value - this is the context of the frame that sent the message
    JSCContext* jscContext = jsc_value_get_context(value);

    gchar* jsonStr = nullptr;
    if (jsc_value_is_object(value)) {
      if (jscContext != nullptr) {
        jsc_context_set_value(jscContext, "__inappwebview_temp_value", value);
        JSCValue* jsonResult =
            jsc_context_evaluate(jscContext, "JSON.stringify(__inappwebview_temp_value)", -1);
        if (jsonResult != nullptr && jsc_value_is_string(jsonResult)) {
          jsonStr = jsc_value_to_string(jsonResult);
        }
        if (jsonResult != nullptr) {
          g_object_unref(jsonResult);
        }
        JSCValue* deleteResult =
            jsc_context_evaluate(jscContext, "delete __inappwebview_temp_value", -1);
        if (deleteResult != nullptr) {
          g_object_unref(deleteResult);
        }
      }
    } else if (jsc_value_is_string(value)) {
      jsonStr = jsc_value_to_string(value);
    }

    if (jsonStr == nullptr) {
      return;
    }

    std::string jsonBody(jsonStr);
    g_free(jsonStr);

    // 仅当存在唯一存活控制器时直接路由；多控制器共享 manager 时必须凭 _windowId 精确匹配唯一来源
    std::vector<UserContentController*> candidates;
    for (UserContentController* controller : sharedState->active_controllers) {
      if (controller != nullptr && controller->script_message_handler_) {
        candidates.push_back(controller);
      }
    }
    if (candidates.size() == 1) {
      candidates[0]->dispatchScriptMessage(jsonBody, jscContext);
      return;
    }
    if (candidates.size() > 1) {
      std::optional<int64_t> msgWindowId;
      try {
        json body = json::parse(jsonBody);
        if (body.contains("_windowId") && body["_windowId"].is_number_integer()) {
          msgWindowId = body["_windowId"].get<int64_t>();
        }
      } catch (...) {
      }
      if (msgWindowId.has_value()) {
        UserContentController* matched = nullptr;
        size_t matchCount = 0;
        for (UserContentController* controller : candidates) {
          if (controller->owner_window_id_.has_value() &&
              controller->owner_window_id_.value() == msgWindowId.value()) {
            matched = controller;
            matchCount++;
          }
        }
        if (matchCount == 1 && matched != nullptr) {
          matched->dispatchScriptMessage(jsonBody, jscContext);
        }
      }
    }
  } catch (const std::exception& e) {
    g_warning("UserContentController: uncaught exception in script-message-received: %s",
              e.what() != nullptr ? e.what() : "unknown");
  } catch (...) {
    g_warning("UserContentController: uncaught unknown exception in script-message-received");
  }
}

WebKitUserScript* UserContentController::createWebKitUserScript(
    const std::shared_ptr<UserScript>& userScript) const {
  if (userScript == nullptr) {
    return nullptr;
  }

  WebKitUserScriptInjectionTime webkitTime =
      userScript->injectionTime == UserScriptInjectionTime::atDocumentStart
          ? WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START
          : WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_END;

  WebKitUserContentInjectedFrames frames = userScript->forMainFrameOnly
                                               ? WEBKIT_USER_CONTENT_INJECT_TOP_FRAME
                                               : WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES;

  return webkit_user_script_new(userScript->source.c_str(), frames, webkitTime,
                                nullptr,  // allow_list
                                nullptr   // block_list
  );
}

void UserContentController::rebuildScripts() {
  if (content_manager_ == nullptr || !WEBKIT_IS_USER_CONTENT_MANAGER(content_manager_)) {
    return;
  }

  // 仅移除并重建本实例的用户脚本，绝不调用 remove_all_scripts 影响本实例插件脚本或共享 manager 的父页面脚本
  removeOwnedUserScripts(true);

  for (const auto& script : document_start_scripts_) {
    WebKitUserScript* wkScript = createWebKitUserScript(script);
    if (wkScript != nullptr) {
      webkit_user_content_manager_add_script(content_manager_, wkScript);
      owned_user_scripts_.push_back(wkScript);
    }
  }
  for (const auto& script : document_end_scripts_) {
    WebKitUserScript* wkScript = createWebKitUserScript(script);
    if (wkScript != nullptr) {
      webkit_user_content_manager_add_script(content_manager_, wkScript);
      owned_user_scripts_.push_back(wkScript);
    }
  }
}

bool UserContentController::dispatchScriptMessageWithReply(const std::string& jsonBody,
                                                           WebKitScriptMessageReply* reply) {
  // 先仅解析 handlerName（仅忽略 JSON 解析错误，绝不吞掉已命中处理器自身抛出的异常，
  // 防止处理器的 RAII 守卫已结算 reply 后又跌落到 fallback 二次派发同一个 reply）。
  std::string handlerName;
  bool hasHandlerName = false;
  try {
    json body = json::parse(jsonBody);
    if (body.contains("handlerName") && body["handlerName"].is_string()) {
      handlerName = body["handlerName"].get<std::string>();
      hasHandlerName = true;
    }
  } catch (const std::exception&) {
    // Ignore parse errors, try fallback
  }

  if (hasHandlerName) {
    auto it = script_message_with_reply_handlers_.find(handlerName);
    if (it != script_message_with_reply_handlers_.end() && it->second) {
      return it->second(jsonBody, reply);
    }
  }

  // Fallback: If "callHandler" is registered, use it as the main handler
  auto callHandlerIt = script_message_with_reply_handlers_.find("callHandler");
  if (callHandlerIt != script_message_with_reply_handlers_.end() && callHandlerIt->second) {
    return callHandlerIt->second(jsonBody, reply);
  }

  return false;
}

gboolean UserContentController::onSharedScriptMessageWithReplyReceived(
    WebKitUserContentManager* manager,
    JSCValue* value,
    WebKitScriptMessageReply* reply,
    gpointer user_data) {
  (void)manager;
  auto* sharedState = static_cast<SharedUserContentManagerState*>(user_data);

  if (sharedState == nullptr || value == nullptr || reply == nullptr) {
    return FALSE;
  }

  bool dispatched = false;
  try {
    // Convert JSC value to JSON string
    gchar* jsonStr = nullptr;
    JSCContext* jscContext = jsc_value_get_context(value);

    if (jsc_value_is_object(value)) {
      if (jscContext != nullptr) {
        jsc_context_set_value(jscContext, "__inappwebview_temp_value", value);
        JSCValue* jsonResult =
            jsc_context_evaluate(jscContext, "JSON.stringify(__inappwebview_temp_value)", -1);
        if (jsonResult != nullptr && jsc_value_is_string(jsonResult)) {
          jsonStr = jsc_value_to_string(jsonResult);
        }
        if (jsonResult != nullptr) {
          g_object_unref(jsonResult);
        }
        JSCValue* deleteResult =
            jsc_context_evaluate(jscContext, "delete __inappwebview_temp_value", -1);
        if (deleteResult != nullptr) {
          g_object_unref(deleteResult);
        }
      }
    } else if (jsc_value_is_string(value)) {
      jsonStr = jsc_value_to_string(value);
    }

    if (jsonStr == nullptr) {
      return FALSE;
    }

    std::string jsonBody(jsonStr);
    g_free(jsonStr);

    // 共享桥精确路由：
    // 1. 仅当只有 1 个存活控制器时才直接路由给它；
    // 2. 若存在多个存活控制器且消息未携带可确认唯一来源的 _windowId，绝不退回发给首个控制器，
    //    直接以错误结算该借用 reply（绝不 unref）。
    std::vector<UserContentController*> candidates;
    for (UserContentController* controller : sharedState->active_controllers) {
      if (controller != nullptr && !controller->script_message_with_reply_handlers_.empty()) {
        candidates.push_back(controller);
      }
    }

    if (candidates.empty()) {
      webkit_script_message_reply_return_error_message(
          reply, "No active handler found for script message");
      return TRUE;
    }

    if (candidates.size() == 1) {
      dispatched = true;
      bool handled = candidates[0]->dispatchScriptMessageWithReply(jsonBody, reply);
      return handled ? TRUE : FALSE;
    }

    std::optional<int64_t> msgWindowId;
    try {
      json body = json::parse(jsonBody);
      if (body.contains("_windowId") && body["_windowId"].is_number_integer()) {
        msgWindowId = body["_windowId"].get<int64_t>();
      }
    } catch (...) {
    }

    if (!msgWindowId.has_value()) {
      webkit_script_message_reply_return_error_message(
          reply, "Ambiguous shared WebView message source: missing windowId");
      return TRUE;
    }

    UserContentController* matched = nullptr;
    size_t matchCount = 0;
    for (UserContentController* controller : candidates) {
      if (controller->owner_window_id_.has_value() &&
          controller->owner_window_id_.value() == msgWindowId.value()) {
        matched = controller;
        matchCount++;
      }
    }

    if (matchCount != 1 || matched == nullptr) {
      webkit_script_message_reply_return_error_message(
          reply, "Ambiguous shared WebView message source: unknown windowId");
      return TRUE;
    }

    dispatched = true;
    bool handled = matched->dispatchScriptMessageWithReply(jsonBody, reply);
    return handled ? TRUE : FALSE;
  } catch (const std::exception& e) {
    if (!dispatched) {
      webkit_script_message_reply_return_error_message(reply, "Internal bridge error");
    }
    g_warning("UserContentController: uncaught exception in script-message-with-reply-received: %s",
              e.what() != nullptr ? e.what() : "unknown");
    return TRUE;
  } catch (...) {
    if (!dispatched) {
      webkit_script_message_reply_return_error_message(reply, "Internal bridge error");
    }
    g_warning(
        "UserContentController: uncaught unknown exception in script-message-with-reply-received");
    return TRUE;
  }
}

}  // namespace flutter_inappwebview_plugin
