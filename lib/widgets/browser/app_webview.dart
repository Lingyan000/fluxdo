import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

import '../../l10n/app_localizations.dart';
import '../../services/browser_tabs.dart';
import '../../services/webview_settings.dart';
import '../../services/windows_webview_environment_service.dart';

/// 前台页面共用浏览器环境和证书处理。普通视图随组件卸载，由插件释放。
/// 持久标签在申请创建时就登记所有权，收起时仅卸载，最终由标签关闭。
Widget buildAppWebView({
  Key? key,
  BrowserTabSession? tab,
  int? windowId,
  FindInteractionController? findInteractionController,
  Set<Factory<OneSequenceGestureRecognizer>>? gestureRecognizers,
  required WebViewOptions initialSettings,
  UnmodifiableListView<UserScript>? initialUserScripts,
  URLRequest? initialUrlRequest,
  WebViewDocument? initialData,
  required WebViewEvent onWebViewCreated,
  WebViewValueEvent<Uri?>? onLoadStart,
  WebViewValueEvent<Uri?>? onLoadStop,
  WebViewValueEvent<Uri?>? onPageCommitVisible,
  WebViewValueEvent<LoadedResource>? onLoadResource,
  WebViewValueEvent<String?>? onTitleChanged,
  WebViewValueEvent<int>? onProgressChanged,
  WebViewPairEvent<int, int>? onScrollChanged,
  WebViewPairEvent<Uri?, bool?>? onUpdateVisitedHistory,
  WebViewPairEvent<WebResourceRequest, WebResourceError>? onReceivedError,
  WebViewPairEvent<WebResourceRequest, WebResourceResponse>?
  onReceivedHttpError,
  WebViewEvent? onProcessTerminated,
  WebViewEvent? onEnterFullscreen,
  WebViewEvent? onExitFullscreen,
  WebViewEvent? onCloseWindow,
  WebViewDecision<CreateWindowAction, bool>? onCreateWindow,
  WebViewValueEvent<DownloadStartRequest>? onDownloadStarting,
  WebViewDecision<ServerTrustChallenge, ServerTrustAuthResponse>?
  onReceivedServerTrustAuthRequest,
  WebViewDecision<WebResourceRequest, WebResourceResponse>?
  shouldInterceptRequest,
  WebViewDecision<NavigationAction, NavigationActionPolicy>?
  shouldOverrideUrlLoading,
  WebViewDecision<NavigationResponse, NavigationResponseAction>?
  onNavigationResponse,
}) {
  final keepAlive = tab?.acquireWebView();
  final environment = WindowsWebViewEnvironmentService.instance.environment;
  return Builder(
    key: key,
    builder: (context) {
      // 有些标签在父页面仍挂载时就已移除。事件只交给本次挂载的接收方。
      bool active() => context.mounted && !(tab?.isClosed ?? false);

      WebViewEvent? event(WebViewEvent? callback) => callback == null
          ? null
          : (c) {
              if (active()) callback(c);
            };

      WebViewValueEvent<T>? value<T>(WebViewValueEvent<T>? callback) =>
          callback == null
          ? null
          : (c, v) {
              if (active()) callback(c, v);
            };

      WebViewPairEvent<T, U>? pair<T, U>(WebViewPairEvent<T, U>? callback) =>
          callback == null
          ? null
          : (c, a, b) {
              if (active()) callback(c, a, b);
            };

      WebViewDecision<T, R>? decision<T, R>(
        WebViewDecision<T, R>? callback, {
        R? fallback,
      }) => callback == null
          ? null
          : (c, v) => active() ? callback(c, v) : fallback;

      return WebView(
        config: WebViewConfig(
          keepAlive: keepAlive,
          windowId: windowId,
          findInteractionController: findInteractionController,
          gestureRecognizers: gestureRecognizers,
          webViewEnvironment: environment,
          dialogLabels: (confirm: t.common_confirm, cancel: t.common_cancel),
          initialSettings: initialSettings,
          initialUserScripts: initialUserScripts ?? const [],
          initialUrlRequest: initialUrlRequest,
          initialData: initialData,
          onWebViewCreated: event(onWebViewCreated),
          onLoadStart: value(onLoadStart),
          onLoadStop: value(onLoadStop),
          onPageCommitVisible: value(onPageCommitVisible),
          onLoadResource: value(onLoadResource),
          onTitleChanged: value(onTitleChanged),
          onProgressChanged: value(onProgressChanged),
          onScrollChanged: pair(onScrollChanged),
          onUpdateVisitedHistory: pair(onUpdateVisitedHistory),
          onReceivedError: pair(onReceivedError),
          onReceivedHttpError: pair(onReceivedHttpError),
          onProcessTerminated: event(onProcessTerminated),
          onEnterFullscreen: event(onEnterFullscreen),
          onExitFullscreen: event(onExitFullscreen),
          onCloseWindow: event(onCloseWindow),
          onCreateWindow: decision(onCreateWindow, fallback: false),
          onDownloadStarting: value(onDownloadStarting),
          onReceivedServerTrustAuthRequest:
              decision<ServerTrustChallenge, ServerTrustAuthResponse>(
                onReceivedServerTrustAuthRequest ??
                    (_, challenge) =>
                        WebViewSettings.handleServerTrustAuthRequest(challenge),
              ),
          shouldInterceptRequest: decision(shouldInterceptRequest),
          shouldOverrideUrlLoading: decision(
            shouldOverrideUrlLoading,
            fallback: NavigationActionPolicy.cancel,
          ),
          onNavigationResponse: decision(
            onNavigationResponse,
            fallback: NavigationResponseAction.cancel,
          ),
        ),
      );
    },
  );
}
