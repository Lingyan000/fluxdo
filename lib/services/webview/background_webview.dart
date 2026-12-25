import 'dart:async';

import 'package:fluxdo_webview/fluxdo_webview.dart';

/// 后台网页的统一入口。只传递实际使用的能力，避免给没有拦截器的页面
/// 安装导航或证书回调，改变平台的默认行为。
/// 设计依据: docs/shared-webview-runtime.md §页面所有权。
BackgroundWebView createBackgroundWebView({
  WebViewEnvironment? webViewEnvironment,
  WebViewOptions? initialSettings,
  URLRequest? initialUrlRequest,
  List<UserScript>? initialUserScripts,
  void Function(WebViewController)? onWebViewCreated,
  void Function(WebViewController, Uri?)? onLoadStop,
  void Function(WebViewController, String?)? onTitleChanged,
  WebViewEvent? onProcessTerminated,
  void Function(WebViewController, WebResourceRequest, WebResourceError)?
  onReceivedError,
  FutureOr<ServerTrustAuthResponse?> Function(
    WebViewController,
    ServerTrustChallenge,
  )?
  onReceivedServerTrustAuthRequest,
  FutureOr<NavigationActionPolicy?> Function(
    WebViewController,
    NavigationAction,
  )?
  shouldOverrideUrlLoading,
}) => WebViewPlatform.instance.background(
  WebViewConfig(
    webViewEnvironment: webViewEnvironment,
    initialSettings: initialSettings,
    initialUrlRequest: initialUrlRequest,
    initialUserScripts: initialUserScripts ?? const [],
    onWebViewCreated: onWebViewCreated,
    onLoadStop: onLoadStop,
    onTitleChanged: onTitleChanged,
    onProcessTerminated: onProcessTerminated,
    onReceivedError: onReceivedError,
    onReceivedServerTrustAuthRequest: onReceivedServerTrustAuthRequest,
    shouldOverrideUrlLoading: shouldOverrideUrlLoading,
  ),
);
