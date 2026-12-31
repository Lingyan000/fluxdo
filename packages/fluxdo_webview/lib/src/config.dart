part of '../fluxdo_webview.dart';

class URLRequest {
  const URLRequest({required this.url, this.headers, this.body, this.method});
  final Uri? url;
  final Map<String, String>? headers;
  final String? method;

  /// 存在正文时提交 POST。普通导航只传地址和请求头。
  final Uint8List? body;
  Map<String, Object?> toMap() => {
    'url': url?.toString(),
    'headers': headers,
    if (method != null) 'method': method,
    if (body != null) 'body': body,
  };
}

class WebViewDocument {
  const WebViewDocument({
    required this.data,
    this.baseUrl,
    this.historyUrl,
    this.mimeType = 'text/html',
    this.encoding = 'utf-8',
  });
  final String data;
  final Uri? baseUrl;
  final Uri? historyUrl;
  final String mimeType;
  final String encoding;
  Map<String, Object?> _encode() => {
    'data': data,
    'baseUrl': baseUrl?.toString(),
    'historyUrl': historyUrl?.toString(),
    'mimeType': mimeType,
    'encoding': encoding,
  };
}

enum UserScriptInjectionTime { start, end }

class UserScript {
  const UserScript({
    required this.source,
    required this.injectionTime,
    this.forMainFrameOnly = true,
  });
  final String source;
  final UserScriptInjectionTime injectionTime;
  final bool forMainFrameOnly;
  Map<String, Object> _encode() => {
    'source': source,
    'start': injectionTime == UserScriptInjectionTime.start,
    'main': forMainFrameOnly,
  };
}

/// 仅在创建网页时生效。回调相关的能力由 [WebViewConfig] 推导。
class WebViewOptions {
  WebViewOptions({
    this.userAgent,
    this.javaScriptHandlersOriginAllowList,
    this.javaScriptEnabled = true,
    this.javaScriptCanOpenWindowsAutomatically = false,
    this.javaScriptBridgeForMainFrameOnly = false,
    this.javaScriptHandlersForMainFrameOnly = false,
    this.isInspectable = false,
    this.supportZoom = true,
    this.transparentBackground = false,
    this.incognito = false,
    this.sharedCookiesEnabled = false,
    this.thirdPartyCookiesEnabled = true,
    this.blockNetworkImage = false,
    this.cacheEnabled = true,
    this.preferCache = false,
    this.mediaPlaybackRequiresUserGesture = true,
    this.allowsInlineMediaPlayback = false,
    this.iframeAllowFullscreen,
    this.disableContextMenu = false,
    this.verticalScrollBarEnabled = true,
    this.horizontalScrollBarEnabled = true,
    this.disableVerticalScroll = false,
    this.disableHorizontalScroll = false,
    this.supportMultipleWindows = false,
    this.allowsBackForwardNavigationGestures = false,
    this.useShouldInterceptRequest = false,
    this.useOnDownloadStart = true,
    this.allowMixedContent = false,
    this.disallowOverScroll = false,
    this.automaticInsets = true,
  });
  String? userAgent;
  Set<String>? javaScriptHandlersOriginAllowList;
  bool javaScriptEnabled;
  bool javaScriptCanOpenWindowsAutomatically;
  bool javaScriptBridgeForMainFrameOnly;
  bool javaScriptHandlersForMainFrameOnly;
  bool isInspectable;
  bool supportZoom;
  bool transparentBackground;
  bool incognito;
  bool sharedCookiesEnabled;
  bool thirdPartyCookiesEnabled;
  bool blockNetworkImage;
  bool cacheEnabled;
  bool preferCache;
  bool mediaPlaybackRequiresUserGesture;
  bool allowsInlineMediaPlayback;

  /// 只有直接承载 iframe 的页面才传入其全屏权限，普通网页遵循浏览器策略。
  bool? iframeAllowFullscreen;
  bool disableContextMenu;
  bool verticalScrollBarEnabled;
  bool horizontalScrollBarEnabled;
  bool disableVerticalScroll;
  bool disableHorizontalScroll;
  bool supportMultipleWindows;

  /// 仅浏览器页面启用系统网页的边缘前进和后退手势。
  bool allowsBackForwardNavigationGestures;
  bool useShouldInterceptRequest;
  bool useOnDownloadStart;
  bool allowMixedContent;
  bool disallowOverScroll;
  bool automaticInsets;

  Map<String, Object?> _encode() => {
    'userAgent': userAgent,
    'javascript': javaScriptEnabled,
    'scriptWindows': javaScriptCanOpenWindowsAutomatically,
    'mainFrameBridge': javaScriptBridgeForMainFrameOnly,
    'inspectable': isInspectable,
    'zoom': supportZoom,
    'transparent': transparentBackground,
    'incognito': incognito,
    'shareCookies': sharedCookiesEnabled,
    'thirdPartyCookies': thirdPartyCookiesEnabled,
    'blockImages': blockNetworkImage,
    'cache': cacheEnabled,
    'preferCache': preferCache,
    'mediaGesture': mediaPlaybackRequiresUserGesture,
    'inlineMedia': allowsInlineMediaPlayback,
    'elementFullscreen': iframeAllowFullscreen ?? true,
    'noMenu': disableContextMenu,
    'scrollbarY': verticalScrollBarEnabled,
    'scrollbarX': horizontalScrollBarEnabled,
    'lockY': disableVerticalScroll,
    'lockX': disableHorizontalScroll,
    'windows': supportMultipleWindows,
    'navigationGestures': allowsBackForwardNavigationGestures,
    'mixedContent': allowMixedContent,
    'noOverscroll': disallowOverScroll,
    'automaticInsets': automaticInsets,
  };
}

enum NavigationActionPolicy { allow, cancel }

enum NavigationResponseAction { allow, cancel }

enum NavigationType { link, other }

class NavigationAction {
  const NavigationAction({
    required this.request,
    required this.isForMainFrame,
    this.hasGesture,
    this.navigationType = NavigationType.other,
  });
  final URLRequest request;
  final bool isForMainFrame;
  final bool? hasGesture;
  final NavigationType navigationType;
}

class CreateWindowAction extends NavigationAction {
  const CreateWindowAction({
    required this.windowId,
    required super.request,
    required super.isForMainFrame,
    super.hasGesture,
  });
  final int windowId;
}

class URLResponse {
  const URLResponse({
    required this.url,
    this.headers,
    this.statusCode,
    this.expectedContentLength,
  });
  final Uri? url;
  final Map<String, String>? headers;
  final int? statusCode;
  final int? expectedContentLength;
}

class NavigationResponse {
  const NavigationResponse({
    required this.response,
    required this.isForMainFrame,
    this.canShowMIMEType = true,
  });
  final URLResponse response;
  final bool isForMainFrame;
  final bool canShowMIMEType;
}

class WebResourceRequest {
  const WebResourceRequest({
    required this.url,
    this.method = 'GET',
    this.headers,
    this.isForMainFrame = true,
  });
  final Uri url;
  final String? method;
  final Map<String, String>? headers;
  final bool? isForMainFrame;
}

class WebResourceResponse {
  const WebResourceResponse({
    this.data,
    this.contentType,
    this.contentEncoding,
    this.statusCode,
    this.reasonPhrase,
    this.headers,
  });
  final Uint8List? data;
  final String? contentType;
  final String? contentEncoding;
  final int? statusCode;
  final String? reasonPhrase;
  final Map<String, String>? headers;
  Map<String, Object?> _encode() => {
    'data': data,
    'mimeType': contentType,
    'encoding': contentEncoding,
    'status': statusCode,
    'reason': reasonPhrase,
    'headers': headers,
  };
}

enum WebResourceErrorType {
  cancelled,
  connectionAborted,
  hostLookup,
  timeout,
  certificate,
  unknown,
}

class WebResourceError {
  const WebResourceError({required this.type, required this.description});
  final WebResourceErrorType type;
  final String description;
}

class LoadedResource {
  const LoadedResource({required this.url, this.initiatorType});
  final Uri? url;
  final String? initiatorType;
}

class DownloadStartRequest {
  const DownloadStartRequest({
    required this.url,
    this.suggestedFilename,
    this.mimeType,
    this.contentLength,
  });
  final Uri url;
  final String? suggestedFilename;
  final String? mimeType;
  final int? contentLength;
}

/// 原生信任链校验失败时交给应用核对站点与 DER 证书。缺少证书不能放行。
class ServerTrustChallenge {
  const ServerTrustChallenge({required this.host, this.port, this.certificate});
  final String host;
  final int? port;
  final Uint8List? certificate;
}

enum ServerTrustAuthResponse { proceed, cancel }

enum CompressFormat { jpeg, png }

/// 原生视口的 RGBA 像素，尺寸单位为物理像素。
typedef WebViewPixels = ({Uint8List rgba, int width, int height});

class ScreenshotConfiguration {
  const ScreenshotConfiguration({
    this.rect,
    this.snapshotWidth,
    this.compressFormat = CompressFormat.png,
    this.quality = 90,
  });
  final Rect? rect;
  final double? snapshotWidth;
  final CompressFormat compressFormat;
  final int quality;

  Map<String, Object?> _encode() => {
    if (rect case final r?) ...{
      'x': r.left,
      'y': r.top,
      'width': r.width,
      'height': r.height,
    },
    'snapshotWidth': snapshotWidth,
    'jpeg': compressFormat == CompressFormat.jpeg,
    'quality': quality.clamp(0, 100),
  };
}

class JavaScriptHandlerFunctionData {
  const JavaScriptHandlerFunctionData({
    required this.args,
    required this.isMainFrame,
    required this.origin,
    required this.requestUrl,
  });
  final List<dynamic> args;
  final bool isMainFrame;
  final Uri origin;
  final Uri requestUrl;
}

class CallAsyncJavaScriptResult {
  const CallAsyncJavaScriptResult({this.value, this.error});
  final dynamic value;
  final String? error;
}

typedef WebViewEvent = void Function(WebViewController);
typedef WebViewValueEvent<T> = void Function(WebViewController, T);
typedef WebViewPairEvent<T, U> = void Function(WebViewController, T, U);
typedef WebViewDecision<T, R> = FutureOr<R?> Function(WebViewController, T);

/// 视图与后台会话共用的初始配置。只在 Dart 端保留当前挂载者的事件。
class WebViewConfig {
  WebViewConfig({
    WebViewOptions? initialSettings,
    this.initialUserScripts = const [],
    this.keepAlive,
    this.windowId,
    this.findInteractionController,
    this.gestureRecognizers,
    this.webViewEnvironment,
    this.dialogLabels,
    this.initialUrlRequest,
    this.initialData,
    this.onWebViewCreated,
    this.onLoadStart,
    this.onLoadStop,
    this.onPageCommitVisible,
    this.onLoadResource,
    this.onTitleChanged,
    this.onProgressChanged,
    this.onScrollChanged,
    this.onUpdateVisitedHistory,
    this.onReceivedError,
    this.onReceivedHttpError,
    this.onProcessTerminated,
    this.onEnterFullscreen,
    this.onExitFullscreen,
    this.onCloseWindow,
    this.onCreateWindow,
    this.onDownloadStarting,
    this.onReceivedServerTrustAuthRequest,
    this.shouldInterceptRequest,
    this.shouldOverrideUrlLoading,
    this.onNavigationResponse,
    this.onConsoleMessage,
  }) : initialSettings = initialSettings ?? WebViewOptions(),
       assert(initialData == null || initialUrlRequest == null);
  final WebViewOptions initialSettings;
  final List<UserScript> initialUserScripts;
  final WebViewKeepAlive? keepAlive;
  final int? windowId;
  final FindInteractionController? findInteractionController;
  final Set<Factory<OneSequenceGestureRecognizer>>? gestureRecognizers;
  final WebViewEnvironment? webViewEnvironment;
  final ({String confirm, String cancel})? dialogLabels;
  final URLRequest? initialUrlRequest;
  final WebViewDocument? initialData;
  final WebViewEvent? onWebViewCreated;
  final WebViewValueEvent<Uri?>? onLoadStart;
  final WebViewValueEvent<Uri?>? onLoadStop;
  final WebViewValueEvent<Uri?>? onPageCommitVisible;
  final WebViewValueEvent<LoadedResource>? onLoadResource;
  final WebViewValueEvent<String?>? onTitleChanged;
  final WebViewValueEvent<int>? onProgressChanged;
  final WebViewPairEvent<int, int>? onScrollChanged;
  final WebViewPairEvent<Uri?, bool?>? onUpdateVisitedHistory;
  final WebViewPairEvent<WebResourceRequest, WebResourceError>? onReceivedError;
  final WebViewPairEvent<WebResourceRequest, WebResourceResponse>?
  onReceivedHttpError;
  final WebViewEvent? onProcessTerminated;
  final WebViewEvent? onEnterFullscreen;
  final WebViewEvent? onExitFullscreen;
  final WebViewEvent? onCloseWindow;
  final WebViewDecision<CreateWindowAction, bool>? onCreateWindow;
  final WebViewValueEvent<DownloadStartRequest>? onDownloadStarting;
  final WebViewDecision<ServerTrustChallenge, ServerTrustAuthResponse>?
  onReceivedServerTrustAuthRequest;
  final WebViewDecision<WebResourceRequest, WebResourceResponse>?
  shouldInterceptRequest;
  final WebViewDecision<NavigationAction, NavigationActionPolicy>?
  shouldOverrideUrlLoading;
  final WebViewDecision<NavigationResponse, NavigationResponseAction>?
  onNavigationResponse;
  final WebViewValueEvent<String>? onConsoleMessage;

  Map<String, Object?> get _options => {
    ...initialSettings._encode(),
    if (dialogLabels case final labels?) ...{
      'confirmLabel': labels.confirm,
      'cancelLabel': labels.cancel,
    },
    'navigation': shouldOverrideUrlLoading != null,
    'response': onNavigationResponse != null,
    'httpError': onReceivedHttpError != null,
    'intercept':
        initialSettings.useShouldInterceptRequest &&
        shouldInterceptRequest != null,
    'download':
        initialSettings.useOnDownloadStart && onDownloadStarting != null,
    'popup': onCreateWindow != null,
    'trust': onReceivedServerTrustAuthRequest != null,
    'scroll': onScrollChanged != null,
  };
}
