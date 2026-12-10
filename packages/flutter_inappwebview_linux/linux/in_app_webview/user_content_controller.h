#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_USER_CONTENT_CONTROLLER_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_USER_CONTENT_CONTROLLER_H_

// WPE WebKit User Content Controller
//
// Manages user scripts and plugin scripts for a WebKitWebView.
// This is analogous to WKUserContentController in WKWebView.

#include <wpe/webkit.h>

#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "../types/plugin_script.h"
#include "../types/user_script.h"

#include <jsc/jsc.h>

namespace flutter_inappwebview_plugin {

// Script message handler callback type
// Third parameter is the JSCContext* of the frame that sent the message (for iframe support)
using ScriptMessageHandler = std::function<void(const std::string&, const std::string&, JSCContext*)>;

// Script message handler with reply callback type
// Receives the message body (JSON string) and a WebKitScriptMessageReply* for async reply
// The reply object must be ref'd if the callback wants to respond asynchronously
// Returns true if the message was handled and reply is pending (async), false for sync handling
using ScriptMessageWithReplyHandler = std::function<bool(const std::string&, WebKitScriptMessageReply*)>;

class UserContentController {
 public:
  explicit UserContentController(WebKitWebView* webview);
  ~UserContentController();

  // User script management
  void addUserScript(std::shared_ptr<UserScript> userScript);
  void removeUserScriptAt(size_t index, UserScriptInjectionTime injectionTime);
  void removeUserScriptsByGroupName(const std::string& groupName);
  void removeAllUserScripts();

  // Plugin script management (for internal scripts like JS bridge)
  void addPluginScript(std::unique_ptr<PluginScript> pluginScript);

  // Script message handler (standard - no reply capability)
  void setScriptMessageHandler(ScriptMessageHandler handler);
  void registerScriptMessageHandler(const std::string& name);
  
  // Script message handler with reply (for async responses to JavaScript)
  // Used by color/date pickers to respond to the exact frame that sent the message
  void setScriptMessageWithReplyHandler(const std::string& name, ScriptMessageWithReplyHandler handler);
  void registerScriptMessageHandlerWithReply(const std::string& name);

  // 共享 WebKitUserContentManager 桥接协调接口：
  // 同一 manager 下的父/子视图共享同一 JS 桥密钥与一套插件脚本，仅在最后一个视图析构时卸载
  void setOwnerWindowId(int64_t windowId) { owner_window_id_ = windowId; }
  std::optional<int64_t> ownerWindowId() const { return owner_window_id_; }
  std::string getOrSetSharedBridgeSecret(const std::string& candidate);
  bool hasSharedPluginScriptsInstalled() const;
  void markSharedPluginScriptsInstalled();

  // Get all user scripts
  const std::vector<std::shared_ptr<UserScript>>& getUserScripts(
      UserScriptInjectionTime injectionTime) const;

 private:
  WebKitWebView* webview_ = nullptr;
  WebKitUserContentManager* content_manager_ = nullptr;
  std::optional<int64_t> owner_window_id_;

  std::vector<std::shared_ptr<UserScript>> document_start_scripts_;
  std::vector<std::shared_ptr<UserScript>> document_end_scripts_;
  std::vector<std::unique_ptr<PluginScript>> plugin_scripts_;
  // 仅追踪本实例添加到 content_manager_ 的普通用户脚本，析构/重建绝不影响其他视图脚本
  std::vector<WebKitUserScript*> owned_user_scripts_;
  // 记录本实例参与引用计数的消息处理器名称（析构时递减共享计数，归零才注销与断信号）
  std::vector<std::string> registered_message_handlers_;
  std::vector<std::string> registered_message_handlers_with_reply_;

  ScriptMessageHandler script_message_handler_;
  std::map<std::string, ScriptMessageWithReplyHandler> script_message_with_reply_handlers_;

  // Helper to convert UserScript to WebKitUserScript
  WebKitUserScript* createWebKitUserScript(const std::shared_ptr<UserScript>& userScript) const;

  // 仅移除本实例添加的用户脚本，不调用 remove_all_scripts
  void removeOwnedUserScripts(bool managerValid);

  // Rebuild all scripts (called after add/remove)
  void rebuildScripts();

  // 供共享 manager 信号转发调用的实例级处理方法
  void dispatchScriptMessage(const std::string& jsonBody, JSCContext* jscContext);
  bool dispatchScriptMessageWithReply(const std::string& jsonBody, WebKitScriptMessageReply* reply);

  // 绑定在共享 WebKitUserContentManager 状态上的静态信号回调（避免父视图先析构导致悬空 user_data）
  static void onSharedScriptMessageReceived(WebKitUserContentManager* manager, JSCValue* value,
                                            gpointer user_data);
  static gboolean onSharedScriptMessageWithReplyReceived(WebKitUserContentManager* manager,
                                                         JSCValue* value,
                                                         WebKitScriptMessageReply* reply,
                                                         gpointer user_data);
};

}  // namespace flutter_inappwebview_plugin

#endif  // FLUTTER_INAPPWEBVIEW_PLUGIN_USER_CONTENT_CONTROLLER_H_
