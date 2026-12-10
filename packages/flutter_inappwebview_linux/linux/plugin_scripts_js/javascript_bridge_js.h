#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_JAVASCRIPT_BRIDGE_JS_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_JAVASCRIPT_BRIDGE_JS_H_

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "../types/plugin_script.h"
#include "../utils/string.h"

namespace flutter_inappwebview_plugin {

// Forward declaration to avoid circular dependency
class WindowIdJS;

/**
 * JavaScript bridge for communication between web content and native code.
 *
 * This implementation matches iOS JavaScriptBridgeJS.swift for consistency.
 * It uses webkit.messageHandlers to communicate with native code and includes
 * support for multi-window scenarios via _windowId.
 */
class JavaScriptBridgeJS {
 public:
  static void set_JAVASCRIPT_BRIDGE_NAME(const std::string& bridgeName) {
    _JAVASCRIPT_BRIDGE_NAME = bridgeName;
  }

  static std::string get_JAVASCRIPT_BRIDGE_NAME() { return _JAVASCRIPT_BRIDGE_NAME; }

  inline static const std::string JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT_GROUP_NAME =
      "IN_APP_WEBVIEW_JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT";

  inline static const std::string VAR_JAVASCRIPT_BRIDGE_BRIDGE_SECRET =
      "$IN_APP_WEBVIEW_JAVASCRIPT_BRIDGE_BRIDGE_SECRET";

  /**
   * Returns the JavaScript variable name for the window ID.
   * Match iOS WindowIdJS: "window._flutter_inappwebview_windowId"
   */
  static std::string WINDOW_ID_VARIABLE_JS_SOURCE() {
    return "window._" + get_JAVASCRIPT_BRIDGE_NAME() + "_windowId";
  }

  /**
   * JavaScript source code for the bridge.
   * This code sets up window.flutter_inappwebview.callHandler() function
   * which communicates with native code via webkit.messageHandlers.
   *
   * Matches iOS JavaScriptBridgeJS.JAVASCRIPT_BRIDGE_JS_SOURCE()
   */
  static std::string JAVASCRIPT_BRIDGE_JS_SOURCE() {
    return R"JS(
window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS( = {};
window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS(._webMessageChannels = {};
(function(window) {
  var bridgeSecret = ')JS" +
           VAR_JAVASCRIPT_BRIDGE_BRIDGE_SECRET + R"JS(';
  // 从 bridgeSecret 单向派生握手标签，绝不在 postMessage 中暴露 bridgeSecret 原文或子串
  var _h1 = 0x811c9dc5, _h2 = 0x9e3779b9;
  for (var _hi = 0; _hi < bridgeSecret.length; _hi++) {
    var _hc = bridgeSecret.charCodeAt(_hi);
    _h1 = Math.imul(_h1 ^ _hc, 0x01000193) >>> 0;
    _h2 = Math.imul(_h2 ^ (_hc + _hi), 0x85ebca6b) >>> 0;
  }
  var widTag = '__flx_wid_' + _h1.toString(16) + '_' + _h2.toString(16);
  var widProp = '_)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS(_windowId';
  var _JSON_stringify;
  var _Array_slice;
  var _UserMessageHandler;
  var _postMessage;
  var _Promise = window.Promise;
  var _setTimeout = window.setTimeout;
  var _clearTimeout = window.clearTimeout;
  var _addEventListener = window.addEventListener;
  var _Object_defineProperty = window.Object && window.Object.defineProperty;
  var _isMainFrame = (window.top === window);

  try {
    _JSON_stringify = window.JSON.stringify;
    _Array_slice = window.Array.prototype.slice;
    _Array_slice.call = window.Function.prototype.call;
    _UserMessageHandler = window.webkit.messageHandlers['callHandler'];
    _postMessage = _UserMessageHandler.postMessage;
    _postMessage.call = window.Function.prototype.call;
  } catch (_) { return; }

  // 仅主 frame 允许读取自身 window[widProp]；子 frame 绝不信任当前 frame 可写的 window[widProp]，
  // 只能从同源 window.top 或经 e.source === window.top 的握手回复写入闭包私有 _localWid。
  var _localWid = (_isMainFrame && typeof window[widProp] === 'number') ? window[widProp] : undefined;
  var _widWaiters = [];
  var _pendingWidReqs = {};
  var _widReqSeq = 0;

  if (_isMainFrame) {
    // 拦截主 frame 上 _windowId 的后续赋值（initializeWindowIdJS），即时唤醒等待中的子 frame 握手请求
    if (typeof _Object_defineProperty === 'function') {
      try {
        _Object_defineProperty(window, widProp, {
          configurable: true,
          enumerable: true,
          get: function() { return _localWid; },
          set: function(v) {
            _localWid = v;
            if (typeof v === 'number' && _widWaiters.length > 0) {
              var waiters = _widWaiters;
              _widWaiters = [];
              for (var i = 0; i < waiters.length; i++) {
                try { waiters[i](v); } catch (_) {}
              }
            }
          }
        });
      } catch (_) {}
    }

    if (typeof _addEventListener === 'function') {
      _addEventListener.call(window, 'message', function(e) {
        try {
          var d = e && e.data;
          if (!d || typeof d !== 'object' || d.__flxWidReq !== widTag) { return; }
          if (typeof e.stopImmediatePropagation === 'function') {
            e.stopImmediatePropagation();
          }
          var src = e.source;
          var reqId = d.reqId;
          if (!src || typeof src.postMessage !== 'function') { return; }
          var sendReply = function(wid) {
            try {
              src.postMessage({ __flxWidRes: widTag, reqId: reqId, windowId: wid }, '*');
            } catch (_) {}
          };
          var curWid = (typeof _localWid === 'number') ? _localWid : window[widProp];
          if (typeof curWid === 'number') {
            sendReply(curWid);
          } else if (_widWaiters.length < 64) {
            _widWaiters.push(sendReply);
          }
        } catch (_) {}
      }, true);
    }
  } else {
    if (typeof _addEventListener === 'function') {
      _addEventListener.call(window, 'message', function(e) {
        try {
          if (e.source !== window.top) { return; }
          var d = e && e.data;
          if (!d || typeof d !== 'object' || d.__flxWidRes !== widTag) { return; }
          if (typeof e.stopImmediatePropagation === 'function') {
            e.stopImmediatePropagation();
          }
          if (typeof d.windowId === 'number') {
            _localWid = d.windowId;
          }
          var pending = _pendingWidReqs[d.reqId];
          if (pending) {
            delete _pendingWidReqs[d.reqId];
            if (pending.timer != null && typeof _clearTimeout === 'function') {
              _clearTimeout.call(window, pending.timer);
            }
            pending.resolve(_localWid);
          }
        } catch (_) {}
      }, true);
    }
  }

  var _resolveWindowIdForCall = function() {
    if (typeof _localWid === 'number') { return _localWid; }
    if (_isMainFrame) {
      if (typeof window[widProp] === 'number') {
        _localWid = window[widProp];
        return _localWid;
      }
      return undefined;
    }
    // 同源 iframe 零延迟直取顶层主 frame 的 _windowId（绝不读取子 frame 自身的 window[widProp]）
    try {
      var topWid = window.top && window.top[widProp];
      if (typeof topWid === 'number') {
        _localWid = topWid;
        return topWid;
      }
    } catch (_) {}

    // 跨域或嵌套 iframe：经不暴露 bridgeSecret 的派生标签向 window.top 异步握手查询 _windowId
    if (typeof _Promise !== 'function' || !window.top || typeof window.top.postMessage !== 'function') {
      return undefined;
    }
    return new _Promise(function(resolve) {
      var reqId = ++_widReqSeq;
      var timer = null;
      if (typeof _setTimeout === 'function') {
        timer = _setTimeout.call(window, function() {
          if (_pendingWidReqs[reqId]) {
            delete _pendingWidReqs[reqId];
            resolve(_localWid);
          }
        }, 200);
      }
      _pendingWidReqs[reqId] = { resolve: resolve, timer: timer };
      try {
        window.top.postMessage({ __flxWidReq: widTag, reqId: reqId }, '*');
      } catch (_) {
        if (_pendingWidReqs[reqId]) {
          delete _pendingWidReqs[reqId];
          if (timer != null && typeof _clearTimeout === 'function') {
            _clearTimeout.call(window, timer);
          }
          resolve(_localWid);
        }
      }
    });
  };

  window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS(.callHandler = function() {
    var handlerName = arguments[0];
    var argsJson = _JSON_stringify(_Array_slice.call(arguments, 1));
    var dispatch = function(wid) {
      return _postMessage.call(_UserMessageHandler, {
        'handlerName': handlerName,
        '_bridgeSecret': bridgeSecret,
        'args': argsJson,
        '_windowId': wid,
        '_isMainFrame': _isMainFrame
      });
    };
    var widOrPromise = _resolveWindowIdForCall();
    if (widOrPromise && typeof widOrPromise.then === 'function') {
      return widOrPromise.then(dispatch);
    }
    return dispatch(widOrPromise);
  };
})(window);
)JS";
  }

  /**
   * JavaScript to dispatch the platform ready event.
   */
  static std::string PLATFORM_READY_JS_SOURCE() {
    return R"JS(
(function() {
  if ((window.top == null || window.top === window) && 
      window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS( != null && 
      window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS(._platformReady == null) {
    window.dispatchEvent(new Event('flutterInAppWebViewPlatformReady'));
    window.)JS" +
           get_JAVASCRIPT_BRIDGE_NAME() + R"JS(._platformReady = true;
  }
})();
)JS";
  }

  /**
   * Creates a PluginScript for the JavaScript bridge.
   */
  static std::unique_ptr<PluginScript> JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT(
      const std::string& expectedBridgeSecret,
      const std::optional<std::vector<std::string>>& allowedOriginRules, bool forMainFrameOnly) {
    std::string source = JAVASCRIPT_BRIDGE_JS_SOURCE();
    // Replace the placeholder with the actual secret
    size_t pos = source.find(VAR_JAVASCRIPT_BRIDGE_BRIDGE_SECRET);
    if (pos != std::string::npos) {
      source.replace(pos, VAR_JAVASCRIPT_BRIDGE_BRIDGE_SECRET.length(), expectedBridgeSecret);
    }

    return std::make_unique<PluginScript>(
        JAVASCRIPT_BRIDGE_JS_PLUGIN_SCRIPT_GROUP_NAME, source,
        UserScriptInjectionTime::atDocumentStart, forMainFrameOnly, allowedOriginRules,
        nullptr,                                 // contentWorld
        true,                                    // requiredInAllContentWorlds
        std::vector<std::string>{"callHandler"}  // messageHandlerNames
    );
  }

 private:
  inline static std::string _JAVASCRIPT_BRIDGE_NAME = "flutter_inappwebview";
};

}  // namespace flutter_inappwebview_plugin

#endif  // FLUTTER_INAPPWEBVIEW_PLUGIN_JAVASCRIPT_BRIDGE_JS_H_
