import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../../constants.dart';
import '../../auth_session.dart';
import '../../preloaded_html_parser.dart';
import '../cookie/app_cookie_manager.dart';
import '../cookie/boundary_sync_service.dart';
import '../cookie/cookie_jar_service.dart';
import '../cookie/csrf_session_trace.dart';
import '../cookie/session_cookie_sentinel.dart';
import '../cookie/webview_cookie_priming.dart';
import '../../windows_webview_environment_service.dart';
import '../webview/site_webview_runtime.dart';
import '../webview/shared_browser_resource.dart';
import 'adapter_log_metadata.dart';
import 'webview_response_codec.dart';
import 'webview_request_codec.dart';
import 'webview_operation_guard.dart';

/// WebView HTTP 适配器
///
/// 使用 InAppWebView 的 JS fetch() 发起 HTTP 请求。
/// 请求经过真正的 Chrome/WebKit 内核，TLS 指纹与浏览器完全一致，
/// 可绕过 Cloudflare Bot Management 等基于指纹的检测。
///
/// 全平台支持：Android (Chrome WebView)、iOS/macOS (WKWebView)、
/// Windows (WebView2)、Linux (WebKitGTK)。
class WebViewHttpAdapter implements HttpClientAdapter {
  WebViewHttpAdapter({SiteWebViewRuntime? runtime})
    : _runtime = runtime ?? SiteWebViewRuntime.instance;
  static const Set<String> _forbiddenBrowserHeaders = {
    'accept-charset',
    'accept-encoding',
    'access-control-request-headers',
    'access-control-request-method',
    'connection',
    'content-length',
    'cookie',
    'cookie2',
    'date',
    'dnt',
    'expect',
    'host',
    'keep-alive',
    'origin',
    'referer',
    'te',
    'trailer',
    'transfer-encoding',
    'upgrade',
    'upgrade-insecure-requests',
    'user-agent',
    'via',
  };
  @visibleForTesting
  static const String fetchCacheModeExtraKey = 'webViewFetchCacheMode';
  static const String resourceKindExtraKey = 'webViewResourceKind';
  static const String cookieModeExtraKey = 'webViewCookieMode';
  static const String decodedPreloadedExtraKey = '_decodedPreloadedData';
  static const String authBackSyncPendingExtraKey =
      '_webViewAuthBackSyncPending';
  static const String resourceKindImage = 'image';
  static const String resourceKindUpload = 'upload';
  static const String resourceKindHtml = 'html';
  static const String cookieModeReadOnly = 'readOnly';
  static const String cookieModeNone = 'none';
  static const Set<String> _supportedFetchCacheModes = {
    'default',
    'no-store',
    'reload',
    'no-cache',
    'force-cache',
    'only-if-cached',
  };
  @visibleForTesting
  static const String defaultApiFetchCacheMode = 'no-store';

  /// 轻量响应帧前缀（非 JSON 起始字节）：`\x1e<metaUtf16Len>:<metaJson><rawBody>`，
  /// 避免在 JS 侧对大文本/JSON 响应体做二次 `JSON.stringify` 转义及在 Dart 主线程二次 `jsonDecode`。
  static const String _framedResultPrefix = '\x1e';
  final _responseTransport = WebViewResponseTransport(
    isAndroid: Platform.isAndroid,
    supportsArrayBuffer: () => WebViewFeature.isFeatureSupported(
      WebViewFeature.WEB_MESSAGE_ARRAY_BUFFER,
    ),
  );
  final SiteWebViewRuntime _runtime;
  InAppWebViewController? _controller;
  Future<void>? _activeCriticalCookieSync;
  DateTime? _lastCriticalCookieSyncAt;
  final Map<String, Completer<String>> _pendingRequests = {};
  final _forceClosed = Completer<void>();
  /// 清理阶段（中止 JS fetch、释放请求体缓存）的单次等待上限，
  /// 避免平台回调永久挂起时阻塞独占/共享租约释放。
  static const Duration defaultCleanupTimeout = Duration(seconds: 2);

  @visibleForTesting
  Duration cleanupTimeout = defaultCleanupTimeout;

  bool _closed = false;

  /// 预热也走租约，初始化由运行时合并，适配器不拥有原生实例。
  Future<void> initialize() async {
    if (_closed) throw StateError('WebView adapter closed');
    final lease = await _runtime.acquire(cancelled: _forceClosed.future);
    lease.release();
    if (_closed) throw StateError('WebView adapter closed');
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    setRequestAdapterLogName(options, 'webview');
    if (_closed) throw StateError('WebView adapter closed');
    final generation = AuthSession().generation;
    options.extra.putIfAbsent('_sessionGeneration', () => generation);
    final cancelSignal = _RequestCancelSignal([
      _forceClosed.future,
      _runtime.interrupted,
      AuthSession().cancelToken.whenCancel.then<void>((_) {}),
      if (options.cancelToken != null)
        options.cancelToken!.whenCancel.then<void>((_) {}),
      ?cancelFuture,
    ]);
    final cancelled = cancelSignal.future;
    cancelFuture = cancelled;
    BrowserResourceLease<SiteWebView>? lease;
    Future<void>? streamDone;
    void Function()? releaseAuthBackSyncWindow;
    var htmlFetchDispatched = false;
    var htmlAuthStateSettled = false;
    RequestOptions? activeCancelOptions = options;

    final totalWatch = Stopwatch()..start();
    Duration? cookiePrepElapsed;
    Duration? jsEvalElapsed;
    Duration? browserWaitElapsed;
    Duration? cookieBackSyncElapsed;
    String? bodyRequestId;
    var hasBrowserTask = false;
    var hasStreamedBody = false;
    var streamBodyPortConfirmed = false;
    var hasUploadDiagnostics = false;

    final url = options.uri.toString();
    final method = options.method.toUpperCase();
    final requestUri = Uri.parse(url);
    final baseUri = Uri.parse(AppConstants.baseUrl);
    final shouldSyncAppCookies = _shouldSyncAppCookies(requestUri, baseUri);
    final cookieMode = _resolveCookieMode(options, shouldSyncAppCookies);
    final syncAppCookies = cookieMode == _WebViewCookieMode.sync;
    final prepareAppCookies = cookieMode != _WebViewCookieMode.none;
    final wantsBinaryStream =
        options.responseType == ResponseType.stream ||
        options.responseType == ResponseType.bytes;
    // 首页 HTML 请求（resourceKindHtml）可能由服务端轮换 _t / _forum_session，
    // 必须持有独占租约并在 fetch→回写 期间暂停外部正向认证 priming，
    // 防止并发请求用 jar 中的旧值覆盖浏览器刚收到的新会话。
    final isHtmlSyncRequest =
        syncAppCookies &&
        options.extra[resourceKindExtraKey] == resourceKindHtml;

    try {
      lease = await _runtime.acquire(
        exclusive: isHtmlSyncRequest,
        cancelled: cancelled,
      );
      final siteView = lease.value;
      if (siteView.isRenderGone) {
        lease.invalidate(failWaiters: false);
        throw _renderGoneError(options);
      }
      _controller = siteView.controller;
      _throwIfSessionExpired(options);
      if (_forceClosed.isCompleted) throw StateError('WebView adapter closed');

      final requestId = _runtime.nextRequestId();

      if (prepareAppCookies) {
        // v0.4.0: 取代 RawSetCookieQueue.flush + _repair + _syncCookiesFromJar
        // 1. Priming: 已就绪时走 isPrimed 短路；未就绪/失效时核对并复用最新快照
        // 2. sweepAll: 复用本次快照（或节流窗口内短路），避免每请求重复全量扫描
        // 3. mark as path B: 让 onResponse 走路径 B 处理 (跳过 jar 写入,
        //    sweep 反向同步)
        final cookiePrepWatch = Stopwatch()..start();
        CookiePrimingResult? primingResult;
        try {
          if (isHtmlSyncRequest) {
            releaseAuthBackSyncWindow = await WebViewCookiePriming.instance
                .primeAndEnterAuthBackSyncWindow(url, cancelFuture: cancelled);
          } else {
            primingResult = await WebViewCookiePriming.instance.primeForRequest(
              url,
              cancelFuture: cancelled,
            );
          }
        } on WebViewPrimingCancelledException {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.cancel,
            error: 'WebView request canceled',
          );
        }
        if (syncAppCookies) {
          final sweepFuture = SessionCookieSentinel.instance.sweepAll(
            url,
            force: primingResult == null || !primingResult.shortCircuited,
            prefetchedSnapshot: primingResult?.snapshot,
          );
          unawaited(sweepFuture.then<void>((_) {}, onError: (Object _) {}));
          await _awaitWithCancel(
            sweepFuture,
            cancelFuture: cancelled,
            cancelError: () => DioException(
              requestOptions: options,
              type: DioExceptionType.cancel,
              error: 'WebView request canceled',
            ),
          );
        }
        cookiePrepWatch.stop();
        cookiePrepElapsed = cookiePrepWatch.elapsed;
        if (syncAppCookies) {
          AppCookieManager.markAsWebViewAdapter(options);
        }
      } else if (isHtmlSyncRequest) {
        releaseAuthBackSyncWindow = WebViewCookiePriming.instance
            .enterAuthBackSyncWindow();
      }

      // 非应用站点的备选路径：通过 CookieManager 写入 cookie
      final cookieHeader = options.headers['Cookie']?.toString();
      if (cookieMode == _WebViewCookieMode.none &&
          cookieHeader != null &&
          cookieHeader.isNotEmpty) {
        await _syncCookiesViaCookieManager(url, cookieHeader);
      }

      // 构建 headers（移除 Cookie，由 WebView 自动处理）
      final csrfTrace = options.extra[CsrfSessionTrace.extraKey];
      if (csrfTrace is Map) {
        try {
          final cookies = await _resolveCookieManager()
              .getCookies(url: WebUri(url))
              .timeout(const Duration(seconds: 1));
          CsrfSessionTrace.captureBrowserCookies(
            options,
            cookies.map((cookie) => MapEntry(cookie.name, cookie.value)),
          );
        } catch (_) {
          // 诊断读取失败不影响业务请求，不把插件异常或凭据写入日志。
          csrfTrace['browserCookieSnapshotAvailable'] = false;
        }
      }
      final headersMap = _buildBrowserSafeHeaders(options.headers);
      final fetchCacheMode = resolveFetchCacheMode(options);
      if (fetchCacheMode != null) {
        _setNetworkLogField(options, 'webViewCacheMode', fetchCacheMode);
      }

      // 构建 body
      final bodyGuard = WebViewOperationGuard(
        timeout:
            options.sendTimeout ??
            options.receiveTimeout ??
            const Duration(seconds: 30),
        timeoutError: DioException(
          requestOptions: options,
          type: DioExceptionType.sendTimeout,
          error: '上传准备超时',
        ),
        cancel: cancelFuture,
        cancelError: DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
          error: '上传已取消',
        ),
      );
      late final _RequestBodyPlan bodyPlan;
      bodyRequestId = requestId;
      try {
        bodyPlan = await bodyGuard.run(
          () => _buildRequestBodyPlan(
            options,
            requestStream,
            method: method,
            requestId: requestId,
            requestUri: requestUri,
            guard: bodyGuard,
            onStreamBridgeRegistered: () => hasStreamedBody = true,
            onStreamBridgeConfirmed: () => streamBodyPortConfirmed = true,
          ),
        );
      } finally {
        bodyGuard.dispose();
      }
      final bodyScript = bodyPlan.script;
      if (bodyPlan.usesStreamBridge) {
        hasStreamedBody = true;
      }
      _throwIfSessionExpired(options);
      if (cancelSignal.isCancelled) {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
        );
      }

      if (wantsBinaryStream) {
        hasBrowserTask = true;
        final response = await _fetchBinaryStreamResponse(
          options,
          requestId: requestId,
          method: method,
          url: url,
          headersMap: headersMap,
          bodyScript: bodyScript,
          fetchCacheMode: fetchCacheMode,
          prepareAppCookies: prepareAppCookies,
          cancelFuture: cancelFuture,
          renderGoneFuture: siteView.renderGone,
          isRenderGone: () => siteView.isRenderGone,
          totalWatch: totalWatch,
          cookiePrepElapsed: cookiePrepElapsed,
          retainUntil: (done) => streamDone = done,
        );
        return response;
      }

      final completer = Completer<String>();
      _pendingRequests[requestId] = completer;
      unawaited(completer.future.then<void>((_) {}, onError: (Object _) {}));
      _runtime.registerResponse(requestId, (result) {
        final pending = _pendingRequests.remove(requestId);
        if (pending != null && !pending.isCompleted) pending.complete(result);
      });
      final traceUpload =
          options.extra[resourceKindExtraKey] == resourceKindUpload;
      final uploadDiagnosticsScript = traceUpload
          ? buildUploadDiagnosticsScript(requestId)
          : 'const uploadTrace = function() {};';

      final script =
          '''
      (async function() {
        const requestId = ${jsonEncode(requestId)};
        $uploadDiagnosticsScript
        try {
          window.__fluxdoFetchAborters = window.__fluxdoFetchAborters || {};
          window.__fluxdoAbortFetch = window.__fluxdoAbortFetch || function(id) {
            const controller = window.__fluxdoFetchAborters && window.__fluxdoFetchAborters[id];
            if (controller) {
              controller.abort();
              delete window.__fluxdoFetchAborters[id];
            }
          };

          const controller = new AbortController();
          window.__fluxdoFetchAborters[requestId] = controller;

          const fetchOptions = {
            method: ${jsonEncode(method)},
            headers: ${jsonEncode(headersMap)},
            credentials: 'include',
            signal: controller.signal${fetchCacheMode != null ? ",\n            cache: ${jsonEncode(fetchCacheMode)}" : ''}
          };
          $bodyScript

          uploadTrace('fetch_started', fetchOptions.body ? fetchOptions.body.size : null);
          const response = await fetch(${jsonEncode(url)}, fetchOptions);
          uploadTrace('response_headers', response.status);

          const bodyData = await response.text();
          uploadTrace('response_body');

          const headersObj = {};
          response.headers.forEach((v, k) => headersObj[k] = v);

          const meta = JSON.stringify({
            ok: true,
            status: response.status,
            statusText: response.statusText,
            headers: headersObj
          });
          const result = '\\x1e' + meta.length + ':' + meta + bodyData;

          uploadTrace('result_dispatch');
          await window.flutter_inappwebview.callHandler('fetchResult', {
            requestId: requestId,
            result: result
          });
        } catch (e) {
          uploadTrace('javascript_error');
          try {
            await window.flutter_inappwebview.callHandler('fetchResult', {
              requestId: requestId,
              result: JSON.stringify({ok: false, error: e.toString()})
            });
          } catch (_) {
            uploadTrace('result_bridge_error');
          }
        } finally {
          if (window.__fluxdoFetchAborters) {
            delete window.__fluxdoFetchAborters[requestId];
          }
        }
      })();
    ''';

      debugPrint('[WebViewAdapter] Fetching: $method $url (id: $requestId)');

      final cancelFutureForRequest = cancelFuture;
      final renderGoneFuture = siteView.renderGone;
      {
        unawaited(
          cancelFutureForRequest.then<void>((_) async {
            final pending = _pendingRequests.remove(requestId);
            final cancelOptions = activeCancelOptions;
            if (pending != null && !pending.isCompleted && cancelOptions != null) {
              pending.completeError(
                DioException(
                  requestOptions: cancelOptions,
                  type: DioExceptionType.cancel,
                  error: 'WebView request canceled',
                ),
              );
            }
            if (cancelOptions != null && !siteView.isRenderGone) {
              await _abortWebViewFetch(requestId);
            }
          }, onError: (_) {}),
        );
        unawaited(
          renderGoneFuture.then<void>((_) {
            final pending = _pendingRequests.remove(requestId);
            final cancelOptions = activeCancelOptions;
            if (pending != null && !pending.isCompleted && cancelOptions != null) {
              pending.completeError(_renderGoneError(cancelOptions));
            }
          }, onError: (_) {}),
        );
      }

      hasBrowserTask = true;
      if (traceUpload) {
        hasUploadDiagnostics = true;
      }

      // 超时从 RequestOptions 读取，默认 30 秒
      final timeout =
          options.receiveTimeout ??
          options.connectTimeout ??
          const Duration(seconds: 30);

      try {
        final jsEvalWatch = Stopwatch()..start();
        if (isHtmlSyncRequest) {
          // 若当前 CookieJar 已持有有效登录态 _t，则一旦首页 fetch 进入浏览器
          // 网络栈，服务端响应头即可能轮换并作废 Jar 中旧 _t；提前标记回写待确认，
          // 避免在响应正文接收期间外层总时限先到期时回退原生栈静默降级为匿名页。
          var hasAuthTokenInJar = false;
          try {
            final jar = CookieJarService();
            if (jar.isInitialized) {
              final token = await jar.getCanonicalCookie('_t');
              hasAuthTokenInJar =
                  token != null &&
                  token.value.isNotEmpty &&
                  !token.isExpired;
            }
          } catch (_) {}
          if (hasAuthTokenInJar) {
            options.extra[authBackSyncPendingExtraKey] = true;
          }
          htmlFetchDispatched = true;
        }
        final evalFuture = _controller!.evaluateJavascript(source: script);
        unawaited(evalFuture.then<void>((_) {}, onError: (Object _) {}));
        await _awaitWithCancelAndTimeout(
          evalFuture,
          cancelFuture: Future.any<void>([
            cancelFutureForRequest,
            renderGoneFuture,
          ]),
          timeout: timeout,
          cancelError: () => siteView.isRenderGone
              ? _renderGoneError(options)
              : DioException(
                  requestOptions: options,
                  type: DioExceptionType.cancel,
                  error: 'WebView request canceled',
                ),
          timeoutError: () => DioException(
            requestOptions: options,
            type: DioExceptionType.receiveTimeout,
            error: 'WebView request timeout',
          ),
        );
        jsEvalWatch.stop();
        jsEvalElapsed = jsEvalWatch.elapsed;
      } catch (_) {
        _pendingRequests.remove(requestId);
        rethrow;
      }

      final browserWaitWatch = Stopwatch()..start();
      final resultStr = await completer.future.timeout(
        timeout,
        onTimeout: () {
          _pendingRequests.remove(requestId);
          unawaited(_abortWebViewFetch(requestId));
          throw DioException(
            requestOptions: options,
            error: 'WebView request timeout',
            type: DioExceptionType.receiveTimeout,
          );
        },
      );
      browserWaitWatch.stop();
      browserWaitElapsed = browserWaitWatch.elapsed;

      final responseData = parseFetchResult(resultStr);

      if (responseData['ok'] != true) {
        throw DioException(
          requestOptions: options,
          error: responseData['error']?.toString() ?? 'Unknown error',
          type: DioExceptionType.unknown,
        );
      }

      final statusCode = responseData['status'] as int? ?? 200;
      final bodyContent = responseData['body'] as String? ?? '';

      final responseHeaders = <String, List<String>>{};

      if (responseData['headers'] is Map) {
        (responseData['headers'] as Map).forEach((key, value) {
          responseHeaders[key.toString()] = [value.toString()];
        });
      }

      _throwIfSessionExpired(options);
      if (cancelSignal.isCancelled ||
          (options.cancelToken?.isCancelled ?? false)) {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
        );
      }

      _invalidatePrimingIfAuthSignal(
        prepareAppCookies,
        statusCode,
        responseHeaders,
      );

      if (syncAppCookies) {
        bool trustsWebViewSession;
        if (statusCode >= 200 &&
            statusCode < 400 &&
            !_hasNonEmptyResponseHeader(
              responseHeaders,
              'discourse-logged-out',
            )) {
          if (_hasRequestHeaderValue(
            options.headers,
            'Discourse-Logged-In',
            'true',
          )) {
            trustsWebViewSession = true;
          } else if (options.extra[resourceKindExtraKey] == resourceKindHtml) {
            if (isHtmlSyncRequest) {
              // 首页 2xx/3xx HTML 已到达浏览器，先标记回写待确认；
              // 避免在 isolate 解析期间外层总时限到期而误触发原生匿名回退。
              options.extra[authBackSyncPendingExtraKey] = true;
            }
            final decodedPreloaded = await PreloadedHtmlParser.parseHtmlInIsolate(
              bodyContent,
            );
            _throwIfSessionExpired(options);
            if (cancelSignal.isCancelled ||
                (options.cancelToken?.isCancelled ?? false)) {
              if (isHtmlSyncRequest) {
                WebViewCookiePriming.instance
                    .blockAuthForwardSyncUntilBackSynced(generation);
              }
              throw DioException(
                requestOptions: options,
                type: DioExceptionType.cancel,
              );
            }
            if (decodedPreloaded != null) {
              options.extra[decodedPreloadedExtraKey] = decodedPreloaded;
            }
            trustsWebViewSession = PreloadedHtmlParser.hasCurrentUser(
              decodedPreloaded,
            );
            if (!trustsWebViewSession) {
              options.extra.remove(authBackSyncPendingExtraKey);
            }
          } else {
            trustsWebViewSession = false;
          }
        } else {
          trustsWebViewSession = false;
        }
        // 成功的 WebView 登录态请求本身就是服务端认可 session 的证明。
        // 失败/登出信号路径仍只同步非登录态 cookie，避免旧 _t 回灌。
        final requireAuthBackSync = isHtmlSyncRequest && trustsWebViewSession;
        if (requireAuthBackSync) {
          // 在进入回写前即标记本请求已收到登录态首页响应：即使外层 DeadlineDio
          // 总时限抢在 Cookie 读取超时前抛出 CallDeadlineExceeded，启动协调器也
          // 能识别该阶段并拒绝回退原生栈，避免携带 Jar 旧凭据降级为匿名启动。
          options.extra[authBackSyncPendingExtraKey] = true;
        }
        final cookieBackSyncWatch = Stopwatch()..start();
        final backSyncFuture = _syncCriticalCookiesBackToJar(
          url,
          force: trustsWebViewSession || (method != 'GET' && method != 'HEAD'),
          requestGeneration: options.extra['_sessionGeneration'] as int?,
          isCancelled: () =>
              cancelSignal.isCancelled ||
              (options.cancelToken?.isCancelled ?? false),
          cancelFuture: cancelled,
          excludeCookieNames: trustsWebViewSession
              ? null
              : CookieJarService.authCookieNames,
          trustAuthCookies: trustsWebViewSession,
          throwOnError: requireAuthBackSync,
          requireAuthCookies: requireAuthBackSync,
        );
        unawaited(backSyncFuture.then<void>((_) {}, onError: (Object _) {}));
        try {
          await Future.any<void>([backSyncFuture, cancelled]);
        } catch (syncError) {
          if (requireAuthBackSync) {
            WebViewCookiePriming.instance.blockAuthForwardSyncUntilBackSynced(
              generation,
            );
            // 响应已到达浏览器，不能伪装成传输层 receiveTimeout 触发多次重试或原生匿名回退。
            throw DioException(
              requestOptions: options,
              type: DioExceptionType.unknown,
              error: WebViewAuthCookieBackSyncException(
                '登录态首页响应后回写浏览器认证 Cookie 失败',
                syncError,
              ),
            );
          }
          rethrow;
        }
        if (requireAuthBackSync &&
            (cancelSignal.isCancelled ||
                (options.cancelToken?.isCancelled ?? false))) {
          WebViewCookiePriming.instance.blockAuthForwardSyncUntilBackSynced(
            generation,
          );
        }
        cookieBackSyncWatch.stop();
        cookieBackSyncElapsed = cookieBackSyncWatch.elapsed;
      }

      _throwIfSessionExpired(options);
      if (cancelSignal.isCancelled ||
          (options.cancelToken?.isCancelled ?? false)) {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
        );
      }
      if (isHtmlSyncRequest) {
        htmlAuthStateSettled = true;
      }

      totalWatch.stop();
      _recordTimings(
        options,
        total: totalWatch.elapsed,
        cookiePrep: cookiePrepElapsed,
        jsEval: jsEvalElapsed,
        browserWait: browserWaitElapsed,
        cookieBackSync: cookieBackSyncElapsed,
      );

      debugPrint(
        '[WebViewAdapter] Response: $statusCode ('
        'total=${totalWatch.elapsedMilliseconds}ms, '
        'browser=${browserWaitElapsed.inMilliseconds}ms)',
      );

      return ResponseBody.fromString(
        bodyContent,
        statusCode,
        headers: responseHeaders,
      );
    } catch (error) {
      // 失败也保留已完成阶段，不记录文件名、正文、Cookie 或 JS 错误原文。
      _setNetworkLogField(
        options,
        'webViewErrorType',
        error is DioException ? error.type.name : error.runtimeType.toString(),
      );
      if (bodyRequestId != null &&
          lease?.value.isRenderGone != true &&
          options.extra[resourceKindExtraKey] == resourceKindUpload) {
        await _collectUploadDiagnostics(options, bodyRequestId);
      }
      _recordTimings(
        options,
        total: totalWatch.elapsed,
        cookiePrep: cookiePrepElapsed,
        jsEval: jsEvalElapsed,
        browserWait: browserWaitElapsed,
        cookieBackSync: cookieBackSyncElapsed,
      );
      rethrow;
    } finally {
      activeCancelOptions = null;
      // 一旦首页 JS fetch 已派发但在确认回写前因取消/超时/异常退出，服务端可能
      // 已在响应头轮换浏览器认证 Cookie；必须在放开屏障前阻断正向回灌，防止后续
      // prime / sweepAll 用 Jar 旧值覆盖浏览器新值。
      if (isHtmlSyncRequest && htmlFetchDispatched && !htmlAuthStateSettled) {
        WebViewCookiePriming.instance.blockAuthForwardSyncUntilBackSynced(
          generation,
        );
      }
      releaseAuthBackSyncWindow?.call();
      final acquired = lease;
      final id = bodyRequestId;
      Future<void> release() async {
        try {
          if (id != null) {
            _runtime.removeResponse(id);
            _pendingRequests.remove(id);
            if (acquired?.value.isRenderGone == true) {
              // 渲染进程已退出，跳过失效实例上的 JS 清理，直接淘汰等待重建。
              acquired?.invalidate(failWaiters: false);
            } else if (hasBrowserTask ||
                hasStreamedBody ||
                hasUploadDiagnostics) {
              // 合并请求收尾清理为单次 JS IPC，先终止浏览器任务并释放缓存，再允许独占任务导航；
              // 清理超时或流式端口未确认即退出时淘汰当前无响应实例，但保留排队请求
              // （failWaiters: false），待析构重建后在新实例上继续派发。
              final cleaned = await _cleanupWebViewRequest(
                id,
                clearBody: hasStreamedBody,
                clearDiagnostics: hasUploadDiagnostics,
              );
              if (!cleaned || (hasStreamedBody && !streamBodyPortConfirmed)) {
                acquired?.invalidate(failWaiters: false);
              }
            }
          }
        } finally {
          cancelSignal.dispose();
          acquired?.release();
        }
      }

      final done = streamDone;
      if (done == null) {
        await release();
      } else {
        unawaited(done.then((_) => release()));
      }
    }
  }

  DioException _renderGoneError(RequestOptions options) => DioException(
    requestOptions: options,
    type: DioExceptionType.unknown,
    error: StateError('WebView render process gone'),
  );

  Future<ResponseBody> _fetchBinaryStreamResponse(
    RequestOptions options, {
    required String requestId,
    required String method,
    required String url,
    required Map<String, String> headersMap,
    required String bodyScript,
    required String? fetchCacheMode,
    required bool prepareAppCookies,
    required Future<void>? cancelFuture,
    required Future<void> renderGoneFuture,
    required bool Function() isRenderGone,
    required Stopwatch totalWatch,
    required Duration? cookiePrepElapsed,
    required void Function(Future<void>) retainUntil,
  }) async {
    // 与 AndroidX 接收消息时使用同一能力判断，在建立传输前决定编码。
    final useBase64 = await _responseTransport.usesBase64();
    final bridge = await _createBinaryResponseBridge(
      options,
      requestId: requestId,
    );
    retainUntil(bridge.done);
    _setNetworkLogField(
      options,
      'webViewBinaryTransport',
      useBase64 ? 'base64' : 'arrayBuffer',
    );
    final senderScript = WebViewResponseCodec.buildSenderScript(
      useBase64: useBase64,
    );
    final script =
        '''
      (async function() {
        const requestId = ${jsonEncode(requestId)};
        let responsePort = null;
        try {
          responsePort = await window.__fluxdoTakeBinaryResponsePort(requestId);

          window.__fluxdoFetchAborters = window.__fluxdoFetchAborters || {};
          window.__fluxdoAbortFetch = window.__fluxdoAbortFetch || function(id) {
            const controller = window.__fluxdoFetchAborters && window.__fluxdoFetchAborters[id];
            if (controller) {
              controller.abort();
              delete window.__fluxdoFetchAborters[id];
            }
          };

          const controller = new AbortController();
          window.__fluxdoFetchAborters[requestId] = controller;

          const fetchOptions = {
            method: ${jsonEncode(method)},
            headers: ${jsonEncode(headersMap)},
            credentials: 'include',
            signal: controller.signal${fetchCacheMode != null ? ",\n            cache: ${jsonEncode(fetchCacheMode)}" : ''}
          };
          $bodyScript

          const response = await fetch(${jsonEncode(url)}, fetchOptions);
          const headersObj = {};
          response.headers.forEach((v, k) => headersObj[k] = v);

          responsePort.postMessage(JSON.stringify({
            kind: 'headers',
            requestId: requestId,
            status: response.status,
            statusText: response.statusText,
            headers: headersObj
          }));

          $senderScript

          if (response.body && response.body.getReader) {
            const reader = response.body.getReader();
            while (true) {
              const chunk = await reader.read();
              if (chunk.done) break;
              const value = chunk.value;
              if (!value || value.byteLength === 0) continue;
              let buffer = value.buffer;
              if (value.byteOffset !== 0 || value.byteLength !== buffer.byteLength) {
                buffer = value.slice().buffer;
              } else {
                buffer = buffer.slice(0);
              }
              sendBuffer(buffer);
            }
          } else {
            sendBuffer(await response.arrayBuffer());
          }

          responsePort.postMessage(JSON.stringify({
            kind: 'complete',
            requestId: requestId
          }));
        } catch (e) {
          const payload = JSON.stringify({
            kind: 'error',
            requestId: requestId,
            error: e && e.name === 'AbortError'
              ? 'WebView request canceled'
              : String(e)
          });
          if (responsePort) {
            responsePort.postMessage(payload);
          } else {
            window.flutter_inappwebview.callHandler('fetchResult', {
              requestId: requestId,
              result: JSON.stringify({ok: false, error: String(e)})
            });
          }
        } finally {
          if (window.__fluxdoFetchAborters) {
            delete window.__fluxdoFetchAborters[requestId];
          }
        }
      })();
    ''';

    debugPrint(
      '[WebViewAdapter] Fetching binary stream: $method $url (id: $requestId)',
    );

    final cancelFutureForRequest = cancelFuture;
    if (cancelFutureForRequest != null) {
      unawaited(
        cancelFutureForRequest.then<void>((_) async {
          bridge.completeError(
            DioException(
              requestOptions: options,
              type: DioExceptionType.cancel,
              error: 'WebView request canceled',
            ),
          );
          if (!isRenderGone()) {
            await _abortWebViewFetch(requestId);
          }
        }, onError: (_) {}),
      );
    }
    unawaited(
      renderGoneFuture.then<void>((_) {
        bridge.completeError(_renderGoneError(options));
      }, onError: (_) {}),
    );

    final timeout =
        options.receiveTimeout ??
        options.connectTimeout ??
        const Duration(seconds: 30);
    final headerWatch = Stopwatch()..start();
    Duration? jsEvalElapsed;
    try {
      final jsEvalWatch = Stopwatch()..start();
      final evalFuture = _controller!.evaluateJavascript(source: script);
      unawaited(evalFuture.then<void>((_) {}, onError: (Object _) {}));
      await _awaitWithCancelAndTimeout(
        evalFuture,
        cancelFuture: Future.any<void>([
          ?cancelFutureForRequest,
          renderGoneFuture,
        ]),
        timeout: timeout,
        cancelError: () => isRenderGone()
            ? _renderGoneError(options)
            : DioException(
                requestOptions: options,
                type: DioExceptionType.cancel,
                error: 'WebView request canceled',
              ),
        timeoutError: () => DioException(
          requestOptions: options,
          type: DioExceptionType.receiveTimeout,
          error: 'WebView request timeout',
        ),
      );
      jsEvalWatch.stop();
      jsEvalElapsed = jsEvalWatch.elapsed;
    } catch (e) {
      bridge.completeError(e);
      rethrow;
    }

    final headers = await bridge.headersCompleter.future.timeout(
      timeout,
      onTimeout: () {
        unawaited(_abortWebViewFetch(requestId));
        final error = DioException(
          requestOptions: options,
          error: 'WebView binary response header timeout',
          type: DioExceptionType.receiveTimeout,
        );
        bridge.completeError(error);
        throw error;
      },
    );
    headerWatch.stop();
    totalWatch.stop();

    // 二进制流/bytes 及 readOnly 站内资源拿到响应头后同样校验鉴权失效信号，
    // 确保浏览器丢凭据时触发 priming 失效而不向 jar 回写响应 Cookie。
    _invalidatePrimingIfAuthSignal(
      prepareAppCookies,
      headers.statusCode,
      headers.headers,
    );

    _recordTimings(
      options,
      total: totalWatch.elapsed,
      cookiePrep: cookiePrepElapsed,
      jsEval: jsEvalElapsed,
      browserWait: headerWatch.elapsed,
    );
    _setNetworkLogField(options, 'webViewBinaryStream', true);

    bridge.done.whenComplete(() {
      _setNetworkLogField(options, 'webViewBinaryBytes', bridge.bytesReceived);
      _setNetworkLogField(
        options,
        'webViewBinaryChunks',
        bridge.chunksReceived,
      );
      debugPrint(
        '[WebViewAdapter] Binary stream complete: '
        '$method $url (id: $requestId, status=${headers.statusCode}, '
        'bytes=${bridge.bytesReceived}, chunks=${bridge.chunksReceived})',
      );
    });

    return ResponseBody(
      bridge.stream,
      headers.statusCode,
      headers: headers.headers,
      statusMessage: headers.statusMessage,
    );
  }

  Future<WebViewBinaryResponseBridge> _createBinaryResponseBridge(
    RequestOptions options, {
    required String requestId,
  }) async {
    final controller = _controller;
    if (controller == null) {
      throw DioException(
        requestOptions: options,
        error: 'WebView controller not available',
        type: DioExceptionType.unknown,
      );
    }

    await _installBinaryResponseBridge(controller);

    final channel = await controller.createWebMessageChannel();
    if (channel == null) {
      throw DioException(
        requestOptions: options,
        error: 'WebView binary response channel unavailable',
        type: DioExceptionType.unknown,
      );
    }

    late final WebViewBinaryResponseBridge bridge;
    bridge = WebViewBinaryResponseBridge(
      requestOptions: options,
      channel: channel,
      onCancel: () async {
        await _abortWebViewFetch(requestId);
      },
    );

    final readyCompleter = Completer<void>();
    try {
      final port = channel.port1;
      await port.setWebMessageCallback((message) async {
        final payload = message?.data;
        final bytes = _binaryMessageBytes(payload);
        if (bytes != null) {
          bridge.addBytes(bytes);
          return;
        }

        if (payload is! String || payload.isEmpty) {
          return;
        }
        try {
          final decoded = jsonDecode(payload);
          if (decoded is! Map) return;
          final kind = decoded['kind']?.toString();
          if (kind == 'chunk') {
            bridge.addBytes(WebViewResponseCodec.decodeChunk(decoded)!);
          } else if (kind == 'ready') {
            if (!readyCompleter.isCompleted) readyCompleter.complete();
          } else if (kind == 'headers') {
            bridge.completeHeaders(
              WebViewBinaryResponseHeaders.fromJson(decoded),
            );
          } else if (kind == 'complete') {
            bridge.complete();
          } else if (kind == 'error') {
            bridge.completeError(
              DioException(
                requestOptions: options,
                type: DioExceptionType.unknown,
                error: decoded['error']?.toString() ?? 'WebView binary error',
              ),
            );
          }
        } catch (e) {
          bridge.completeError(e);
        }
      });

      await controller.postWebMessage(
        message: WebMessage(
          data: '__fluxdo:binary-response:$requestId',
          ports: [channel.port2],
        ),
        targetOrigin: WebUri(Uri.parse(AppConstants.baseUrl).origin),
      );

      await readyCompleter.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          bridge.completeError(
            TimeoutException(
              'WebView binary response port setup timeout for $requestId',
            ),
          );
          throw TimeoutException(
            'WebView binary response port setup timeout for $requestId',
          );
        },
      );

      return bridge;
    } catch (e) {
      bridge.completeError(e);
      rethrow;
    }
  }

  Future<void> _installBinaryResponseBridge(
    InAppWebViewController controller,
  ) async {
    await controller.evaluateJavascript(
      source: '''
        (function() {
          if (window.__fluxdoBinaryResponseBridgeInstalled) return;
          window.__fluxdoBinaryResponseBridgeInstalled = true;
          window.__fluxdoBinaryResponsePorts = new Map();
          window.__fluxdoBinaryResponseWaiters = new Map();

          window.__fluxdoTakeBinaryResponsePort = function(requestId) {
            var existing = window.__fluxdoBinaryResponsePorts.get(requestId);
            if (existing) {
              window.__fluxdoBinaryResponsePorts.delete(requestId);
              return Promise.resolve(existing);
            }
            return new Promise(function(resolve, reject) {
              var timer = setTimeout(function() {
                window.__fluxdoBinaryResponseWaiters.delete(requestId);
                reject(new Error('Binary response port timeout for ' + requestId));
              }, 5000);
              window.__fluxdoBinaryResponseWaiters.set(requestId, function(port) {
                clearTimeout(timer);
                resolve(port);
              });
            });
          };

          window.addEventListener('message', function(event) {
            if (typeof event.data !== 'string' ||
                !event.data.startsWith('__fluxdo:binary-response:')) {
              return;
            }

            var requestId = event.data.substring('__fluxdo:binary-response:'.length);
            var port = event.ports && event.ports[0];
            if (!port) return;
            if (port.start) port.start();

            var waiter = window.__fluxdoBinaryResponseWaiters.get(requestId);
            if (waiter) {
              window.__fluxdoBinaryResponseWaiters.delete(requestId);
              waiter(port);
            } else {
              window.__fluxdoBinaryResponsePorts.set(requestId, port);
            }
            port.postMessage(JSON.stringify({ kind: 'ready', requestId: requestId }));
          });
        })();
      ''',
    );
  }

  Uint8List? _binaryMessageBytes(Object? payload) {
    if (payload is Uint8List) {
      return payload;
    }
    if (payload is ByteBuffer) {
      return payload.asUint8List();
    }
    if (payload is List<int>) {
      return Uint8List.fromList(payload);
    }
    return null;
  }

  void _recordTimings(
    RequestOptions options, {
    required Duration total,
    Duration? cookiePrep,
    Duration? jsEval,
    Duration? browserWait,
    Duration? cookieBackSync,
  }) {
    _setNetworkLogField(options, 'webViewTotalMs', total.inMilliseconds);
    if (cookiePrep != null) {
      _setNetworkLogField(
        options,
        'webViewCookiePrepMs',
        cookiePrep.inMilliseconds,
      );
    }
    if (jsEval != null) {
      _setNetworkLogField(options, 'webViewJsEvalMs', jsEval.inMilliseconds);
    }
    if (browserWait != null) {
      _setNetworkLogField(
        options,
        'webViewBrowserWaitMs',
        browserWait.inMilliseconds,
      );
    }
    if (cookieBackSync != null) {
      _setNetworkLogField(
        options,
        'webViewCookieBackSyncMs',
        cookieBackSync.inMilliseconds,
      );
    }
  }

  @override
  void close({bool force = false}) {
    _closed = true;
    // 每个请求只监听所属适配器的取消信号，不能销毁其他调用者的实例。
    if (force && !_forceClosed.isCompleted) _forceClosed.complete();
  }

  bool _shouldSyncAppCookies(Uri requestUri, Uri baseUri) {
    final requestHost = requestUri.host;
    final baseHost = baseUri.host;
    if (requestHost.isEmpty || baseHost.isEmpty) {
      return false;
    }
    return requestHost == baseHost || requestHost.endsWith('.$baseHost');
  }

  _WebViewCookieMode _resolveCookieMode(
    RequestOptions options,
    bool shouldSyncAppCookies,
  ) {
    final explicitMode = options.extra[cookieModeExtraKey]?.toString();
    if (explicitMode == cookieModeNone) {
      return _WebViewCookieMode.none;
    }
    if (explicitMode == cookieModeReadOnly) {
      return shouldSyncAppCookies
          ? _WebViewCookieMode.readOnly
          : _WebViewCookieMode.none;
    }
    return shouldSyncAppCookies
        ? _WebViewCookieMode.sync
        : _WebViewCookieMode.none;
  }

  @visibleForTesting
  static bool trustsWebViewSessionFromResponseForTesting(
    RequestOptions options,
    int statusCode,
    Map<String, List<String>> responseHeaders, {
    String? bodyContent,
  }) {
    if (statusCode < 200 || statusCode >= 400) return false;
    if (_hasNonEmptyResponseHeader(responseHeaders, 'discourse-logged-out')) {
      return false;
    }
    if (_hasRequestHeaderValue(
      options.headers,
      'Discourse-Logged-In',
      'true',
    )) {
      return true;
    }
    if (options.extra[resourceKindExtraKey] == resourceKindHtml &&
        bodyContent != null) {
      return PreloadedHtmlParser.hasCurrentUser(
        PreloadedHtmlParser.parseHtml(bodyContent),
      );
    }
    return false;
  }

  static bool _hasRequestHeaderValue(
    Map<String, dynamic> headers,
    String name,
    String expectedValue,
  ) {
    final normalized = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() != normalized) continue;
      return entry.value?.toString().toLowerCase() ==
          expectedValue.toLowerCase();
    }
    return false;
  }

  void _invalidatePrimingIfAuthSignal(
    bool prepareAppCookies,
    int statusCode,
    Map<String, List<String>> responseHeaders,
  ) {
    if (!prepareAppCookies) return;
    if (statusCode == 401 ||
        statusCode == 403 ||
        _hasNonEmptyResponseHeader(responseHeaders, 'discourse-logged-out')) {
      WebViewCookiePriming.instance.invalidate();
    }
  }

  static bool _hasNonEmptyResponseHeader(
    Map<String, List<String>> responseHeaders,
    String name,
  ) {
    final normalized = name.toLowerCase();
    for (final entry in responseHeaders.entries) {
      if (entry.key.toLowerCase() != normalized) continue;
      return entry.value.any((value) => value.trim().isNotEmpty);
    }
    return false;
  }

  /// 通过全平台 CookieManager API 写入 cookie
  Future<void> _syncCookiesViaCookieManager(
    String url,
    String cookieHeader,
  ) async {
    try {
      final cookieManager = _resolveCookieManager();
      final webUri = WebUri(url);
      final cookies = cookieHeader.split('; ');
      for (final cookie in cookies) {
        final parts = cookie.split('=');
        if (parts.length >= 2) {
          final name = parts[0].trim();
          final value = parts.sublist(1).join('=').trim();
          await cookieManager.setCookie(url: webUri, name: name, value: value);
        }
      }
    } catch (e) {
      debugPrint('[WebViewAdapter] Failed to sync cookies: $e');
    }
  }

  Future<_RequestBodyPlan> _buildRequestBodyPlan(
    RequestOptions options,
    Stream<Uint8List>? requestStream, {
    required String method,
    required String requestId,
    required Uri requestUri,
    required WebViewOperationGuard guard,
    required VoidCallback onStreamBridgeRegistered,
    required VoidCallback onStreamBridgeConfirmed,
  }) async {
    if (method == 'GET' || method == 'HEAD') {
      return const _RequestBodyPlan(script: '');
    }

    final directBodyScript = await _buildDirectBodyScript(options);
    if (directBodyScript != null) {
      return _RequestBodyPlan(script: directBodyScript);
    }

    final streamedBodyScript = await _buildStreamedBodyScript(
      options,
      requestStream,
      requestId: requestId,
      requestUri: requestUri,
      guard: guard,
      onStreamBridgeRegistered: onStreamBridgeRegistered,
      onStreamBridgeConfirmed: onStreamBridgeConfirmed,
    );
    if (streamedBodyScript != null) {
      return _RequestBodyPlan(
        script: streamedBodyScript,
        usesStreamBridge: true,
      );
    }

    final requestBytes = await _readRequestBytes(requestStream, guard);
    if (requestBytes != null && requestBytes.isNotEmpty) {
      final bodyBase64 = base64Encode(requestBytes);
      return _RequestBodyPlan(
        script:
            '''
          const bodyBytes = Uint8Array.from(
            atob(${jsonEncode(bodyBase64)}),
            (char) => char.charCodeAt(0)
          );
          const contentTypeHeader = Object.entries(fetchOptions.headers).find(
            ([key]) => key.toLowerCase() === 'content-type'
          );
          const contentType = contentTypeHeader ? String(contentTypeHeader[1] ?? '') : '';
          if (
            /application\\/x-www-form-urlencoded/i.test(contentType) ||
            /application\\/json/i.test(contentType) ||
            /^text\\//i.test(contentType)
          ) {
            fetchOptions.body = new TextDecoder().decode(bodyBytes);
          } else {
            fetchOptions.body = contentType
              ? new Blob([bodyBytes], { type: contentType })
              : new Blob([bodyBytes]);
          }
      ''',
      );
    }

    if (options.data == null) {
      return const _RequestBodyPlan(script: '');
    }

    return _RequestBodyPlan(
      script: "fetchOptions.body = ${jsonEncode(options.data.toString())};",
    );
  }

  Future<String?> _buildStreamedBodyScript(
    RequestOptions options,
    Stream<Uint8List>? requestStream, {
    required String requestId,
    required Uri requestUri,
    required WebViewOperationGuard guard,
    required VoidCallback onStreamBridgeRegistered,
    required VoidCallback onStreamBridgeConfirmed,
  }) async {
    if (requestStream == null) {
      return null;
    }

    final controller = _controller;
    if (controller == null) {
      return null;
    }

    WebMessageChannel? channel;
    var transferStarted = false;
    var bridgeRegistered = false;

    try {
      await guard.run(() => _installRequestBodyBridge(controller));

      channel = await guard.run(() async {
        final created = await controller.createWebMessageChannel();
        if (guard.isStopped) {
          if (created != null) _disposeMessageChannel(created);
        }
        channel = created;
        return created;
      });
      if (channel == null) {
        return null;
      }

      final port = channel!.port1;
      final readyCompleter = Completer<void>();
      final completeCompleter = Completer<void>();
      final errorCompleter = Completer<String>();

      await guard.run(
        () => port.setWebMessageCallback((message) async {
          final payload = message?.data;
          if (payload is! String || payload.isEmpty) return;
          try {
            final decoded = jsonDecode(payload);
            if (decoded is! Map) return;
            final kind = decoded['kind']?.toString();
            if (kind == 'ready' && !readyCompleter.isCompleted) {
              readyCompleter.complete();
            } else if (kind == 'complete' && !completeCompleter.isCompleted) {
              completeCompleter.complete();
            } else if (kind == 'error' && !errorCompleter.isCompleted) {
              final error = decoded['error']?.toString() ?? 'unknown';
              errorCompleter.complete(error);
              guard.stop(StateError(error));
            }
          } catch (_) {}
        }),
      );

      final origin = requestUri.origin;
      // 一旦准备向浏览器注册请求体端口即登记清理责任，确保超时/取消时外层 finally
      // 在持有租约期间 await 清理完毕，失败时使租约失效不复用。
      bridgeRegistered = true;
      onStreamBridgeRegistered();
      await guard.run(
        () => controller.postWebMessage(
          message: WebMessage(
            data: '__fluxdo:body:$requestId',
            ports: [channel!.port2],
          ),
          targetOrigin: WebUri(origin),
        ),
      );

      await guard.run(
        () => _awaitRequestBodyPortReady(
          readyCompleter,
          errorCompleter,
          requestId: requestId,
        ),
      );
      onStreamBridgeConfirmed();

      // 上传与下载复用同一原生能力查询，必须在消费流之前决定编码。
      final useBase64 = await guard.run(_responseTransport.usesBase64);
      _setNetworkLogField(
        options,
        'webViewUploadTransport',
        useBase64 ? 'base64' : 'arrayBuffer',
      );
      _setNetworkLogField(options, 'webViewUploadPhase', 'transfer');
      transferStarted = true;
      await WebViewRequestCodec.pipe(
        requestStream,
        useBase64: useBase64,
        guard: guard,
        send: (payload) => port.postMessage(
          WebMessage(
            data: payload,
            type: payload is String
                ? WebMessageType.STRING
                : WebMessageType.ARRAY_BUFFER,
          ),
        ),
      );

      await guard.run(
        () => _postRequestBodyControlMessage(port, {
          'kind': 'complete',
          'requestId': requestId,
        }),
      );

      await guard.run(
        () => _awaitRequestBodyTransferComplete(
          completeCompleter,
          errorCompleter,
          requestId: requestId,
        ),
      );

      _setNetworkLogField(options, 'webViewUploadPhase', 'complete');
      return 'fetchOptions.body = window.__fluxdoTakeRequestBody(${jsonEncode(requestId)});';
    } catch (e) {
      _setNetworkLogField(
        options,
        'webViewUploadPhase',
        transferStarted ? 'transfer_failed' : 'bridge_fallback',
      );
      _setNetworkLogField(
        options,
        'webViewUploadErrorType',
        e.runtimeType.toString(),
      );
      if (e is DioException &&
          (e.type == DioExceptionType.cancel ||
              e.type == DioExceptionType.sendTimeout)) {
        // 清理责任已通过 onStreamBridgeRegistered 交由持有租约的外层 finally await 完成。
        rethrow;
      }
      if (!transferStarted) {
        if (bridgeRegistered) {
          await _clearRequestBody(requestId);
        }
        debugPrint(
          '[WebViewAdapter] Stream bridge unavailable, fallback to base64: $e',
        );
        return null;
      }
      rethrow;
    } finally {
      if (channel != null) _disposeMessageChannel(channel!);
    }
  }

  /// 页面内保存有限诊断字段；不依赖可能失效的 fetchResult 桥回传。
  @visibleForTesting
  static String buildUploadDiagnosticsScript(String requestId) =>
      '''
    window.__fluxdoUploadDiagnostics = window.__fluxdoUploadDiagnostics || {};
    const uploadDiagnostic = {phase: 'script_started'};
    window.__fluxdoUploadDiagnostics[${jsonEncode(requestId)}] = uploadDiagnostic;
    const uploadTrace = function(phase, value) {
      uploadDiagnostic.phase = phase;
      if (phase === 'fetch_started' && typeof value === 'number') {
        uploadDiagnostic.bodyBytes = value;
      }
      if (phase === 'response_headers') uploadDiagnostic.status = value;
    };
  ''';

  Future<void> _collectUploadDiagnostics(
    RequestOptions options,
    String requestId,
  ) async {
    try {
      final raw = await _controller
          ?.evaluateJavascript(
            source:
                'JSON.stringify(window.__fluxdoUploadDiagnostics && '
                'window.__fluxdoUploadDiagnostics[${jsonEncode(requestId)}] || null)',
          )
          .timeout(const Duration(seconds: 1));
      final decoded = raw is String ? jsonDecode(raw) : raw;
      if (decoded is! Map) return;
      final phase = decoded['phase'];
      if (phase is String &&
          const {
            'script_started',
            'fetch_started',
            'response_headers',
            'response_body',
            'result_dispatch',
            'javascript_error',
            'result_bridge_error',
          }.contains(phase)) {
        _setNetworkLogField(options, 'webViewFetchPhase', phase);
      }
      for (final field in ['bodyBytes', 'status']) {
        final value = decoded[field];
        if (value is num) {
          _setNetworkLogField(
            options,
            field == 'status' ? 'webViewResponseStatus' : 'webViewUploadBytes',
            value,
          );
        }
      }
    } catch (_) {
      _setNetworkLogField(options, 'webViewDiagnosticsUnavailable', true);
    }
  }

  Future<bool> _clearRequestBody(String requestId) async {
    final controller = _controller;
    if (controller == null) return true;
    try {
      final future = controller.evaluateJavascript(
        source:
            'window.__fluxdoDiscardRequestBody && window.__fluxdoDiscardRequestBody(${jsonEncode(requestId)});'
            'if (window.__fluxdoUploadDiagnostics) delete window.__fluxdoUploadDiagnostics[${jsonEncode(requestId)}];',
      );
      unawaited(future.then<void>((_) {}, onError: (Object _) {}));
      await future.timeout(cleanupTimeout);
      return true;
    } catch (_) {
      // WebView 销毁或回调超时时返回 false，由上层失效并释放租约，不覆盖原请求错误。
      return false;
    }
  }

  Future<String?> _buildDirectBodyScript(RequestOptions options) async {
    final data = options.data;
    if (data == null || data is FormData) {
      return null;
    }
    if (data is Uint8List || data is List<int>) {
      return null;
    }

    final bodyText = await Transformer.defaultTransformRequest(
      options,
      (object) => jsonEncode(object),
    );
    return "fetchOptions.body = ${jsonEncode(bodyText)};";
  }

  /// 仅测试用：返回请求体桥安装脚本以验证有界已取消墓碑集对迟到端口的拦截逻辑。
  @visibleForTesting
  static String get requestBodyBridgeInstallScriptForTesting =>
      _buildRequestBodyBridgeInstallScript();

  static String _buildRequestBodyBridgeInstallScript() =>
      '''
        (function() {
          if (window.__fluxdoRequestBodyBridgeInstalled) return;
          window.__fluxdoRequestBodyBridgeInstalled = true;
          window.__fluxdoRequestBodyTransfers = new Map();
          window.__fluxdoDiscardedRequestBodies = new Set();
          var maxDiscardedRequestBodies = 64;

          window.__fluxdoDiscardRequestBody = function(requestId) {
            var state = window.__fluxdoRequestBodyTransfers.get(requestId);
            if (state) {
              state.discarded = true;
              state.chunks = [];
              state.body = null;
              if (state.port) state.port.close();
              window.__fluxdoRequestBodyTransfers.delete(requestId);
              return;
            }
            window.__fluxdoDiscardedRequestBodies.delete(requestId);
            window.__fluxdoDiscardedRequestBodies.add(requestId);
            while (window.__fluxdoDiscardedRequestBodies.size > maxDiscardedRequestBodies) {
              var oldest = window.__fluxdoDiscardedRequestBodies.values().next().value;
              window.__fluxdoDiscardedRequestBodies.delete(oldest);
            }
          };

          function ensureState(requestId) {
            var state = window.__fluxdoRequestBodyTransfers.get(requestId);
            if (!state) {
              state = {
                chunks: [],
                body: null
              };
              window.__fluxdoRequestBodyTransfers.set(requestId, state);
            }
            return state;
          }

          window.__fluxdoTakeRequestBody = function(requestId) {
            var state = window.__fluxdoRequestBodyTransfers.get(requestId);
            if (!state || state.body === null) {
              throw new Error('Request body not ready for request ' + requestId);
            }
            var body = state.body;
            window.__fluxdoRequestBodyTransfers.delete(requestId);
            return body;
          };

          window.addEventListener('message', function(event) {
            if (typeof event.data !== 'string' || !event.data.startsWith('__fluxdo:body:')) {
              return;
            }

            var requestId = event.data.substring('__fluxdo:body:'.length);
            var port = event.ports && event.ports[0];
            if (!port) return;

            if (window.__fluxdoDiscardedRequestBodies.has(requestId)) {
              window.__fluxdoDiscardedRequestBodies.delete(requestId);
              if (port.close) port.close();
              return;
            }

            var state = ensureState(requestId);
            state.chunks = [];
            state.body = null;
            state.port = port;

            port.onmessage = function(portEvent) {
              try {
                if (state.discarded) return;
                var payload = portEvent.data;
                if (typeof payload === 'string') {
                  var message = JSON.parse(payload);
                  switch (message.kind) {
                    ${WebViewRequestCodec.receiverScript}
                    case 'complete':
                      state.body = new Blob(state.chunks);
                      state.chunks = [];
                      port.postMessage(JSON.stringify({ kind: 'complete', requestId: requestId }));
                      break;
                  }
                  return;
                }

                if (payload instanceof ArrayBuffer) {
                  state.chunks.push(payload);
                  return;
                }

                if (ArrayBuffer.isView(payload)) {
                  state.chunks.push(payload.buffer.slice(
                    payload.byteOffset,
                    payload.byteOffset + payload.byteLength
                  ));
                }
              } catch (error) {
                state.chunks = [];
                state.body = null;
                port.postMessage(JSON.stringify({
                  kind: 'error',
                  requestId: requestId,
                  error: String(error)
                }));
              }
            };

            if (port.start) {
              port.start();
            }
            port.postMessage(JSON.stringify({ kind: 'ready', requestId: requestId }));
          });
        })();
      ''';

  Future<void> _installRequestBodyBridge(
    InAppWebViewController controller,
  ) async {
    await controller.evaluateJavascript(
      source: _buildRequestBodyBridgeInstallScript(),
    );
  }

  Future<void> _postRequestBodyControlMessage(
    WebMessagePort port,
    Map<String, dynamic> payload,
  ) {
    return port.postMessage(WebMessage(data: jsonEncode(payload)));
  }

  Future<void> _awaitRequestBodyPortReady(
    Completer<void> readyCompleter,
    Completer<String> errorCompleter, {
    required String requestId,
  }) async {
    await Future.any([
      readyCompleter.future,
      errorCompleter.future.then<void>((error) {
        throw StateError(
          'Request body port setup failed for request $requestId: $error',
        );
      }),
    ]).timeout(
      const Duration(seconds: 5),
      onTimeout: () => throw TimeoutException(
        'Request body port setup timeout for request $requestId',
      ),
    );
  }

  Future<void> _awaitRequestBodyTransferComplete(
    Completer<void> completeCompleter,
    Completer<String> errorCompleter, {
    required String requestId,
  }) async {
    await Future.any([
      completeCompleter.future,
      errorCompleter.future.then<void>((error) {
        throw StateError(
          'Request body transfer failed for request $requestId: $error',
        );
      }),
    ]).timeout(
      const Duration(seconds: 30),
      onTimeout: () => throw TimeoutException(
        'Request body transfer timeout for request $requestId',
      ),
    );
  }

  @visibleForTesting
  static String? resolveFetchCacheMode(RequestOptions options) {
    final requestedMode = options.extra[fetchCacheModeExtraKey]
        ?.toString()
        .trim()
        .toLowerCase();
    if (requestedMode != null && requestedMode.isNotEmpty) {
      if (_supportedFetchCacheModes.contains(requestedMode)) {
        return requestedMode;
      }
      debugPrint(
        '[WebViewAdapter] Ignore unsupported fetch cache mode: $requestedMode',
      );
    }

    final method = options.method.toUpperCase();
    if (method == 'GET' || method == 'HEAD') {
      return defaultApiFetchCacheMode;
    }
    return null;
  }

  Future<Uint8List?> _readRequestBytes(
    Stream<Uint8List>? requestStream,
    WebViewOperationGuard guard,
  ) async {
    if (requestStream == null) return null;

    final builder = BytesBuilder(copy: false);
    await WebViewRequestCodec.pipe(
      requestStream,
      useBase64: false,
      guard: guard,
      send: (payload) async {
        builder.add(payload as Uint8List);
      },
    );
    return builder.isEmpty ? null : builder.takeBytes();
  }

  @visibleForTesting
  static Map<String, String> buildBrowserSafeHeadersForTesting(
    Map<String, dynamic> headers,
  ) => _buildBrowserSafeHeaders(headers);

  static Map<String, String> _buildBrowserSafeHeaders(
    Map<String, dynamic> headers,
  ) {
    final headersMap = <String, String>{};
    final droppedHeaders = <String>[];

    headers.forEach((key, value) {
      if (value == null) return;
      if (_isForbiddenBrowserHeader(key)) {
        droppedHeaders.add(key);
        return;
      }
      final headerValue = _headerValueToString(value);
      if (headerValue == null || headerValue.isEmpty) {
        return;
      }
      headersMap[key] = headerValue;
    });

    if (droppedHeaders.isNotEmpty) {
      debugPrint(
        '[WebViewAdapter] Dropped browser-managed headers: '
        '${droppedHeaders.join(', ')}',
      );
    }

    return headersMap;
  }

  static bool _isForbiddenBrowserHeader(String key) {
    final normalized = key.trim().toLowerCase();
    if (_forbiddenBrowserHeaders.contains(normalized)) {
      return true;
    }
    return normalized.startsWith('sec-') || normalized.startsWith('proxy-');
  }

  static String? _headerValueToString(Object? value) {
    if (value == null) return null;
    if (value is Iterable) {
      return value
          .where((e) => e != null)
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .join(', ');
    }
    return value.toString().trim();
  }

  void _setNetworkLogField(RequestOptions options, String key, Object? value) =>
      setNetworkLogField(options, key, value);

  @visibleForTesting
  static void setNetworkLogField(
    RequestOptions options,
    String key,
    Object? value,
  ) {
    final currentFields = options.extra['_networkLogFields'];
    // Map<String, String> 也能通过 Map<String, dynamic> 类型检查，但
    // 写入整数会抛 TypeError；调用方还可能传只读映射，统一复制后追加。
    final mergedFields = <String, dynamic>{};
    if (currentFields is Map) {
      currentFields.forEach((fieldKey, fieldValue) {
        if (fieldKey is String) {
          mergedFields[fieldKey] = fieldValue;
        }
      });
    }
    mergedFields[key] = value;
    options.extra['_networkLogFields'] = mergedFields;
  }

  CookieManager _resolveCookieManager() {
    return Platform.isWindows
        ? WindowsWebViewEnvironmentService.instance.cookieManager
        : CookieManager.instance();
  }

  Future<T> _awaitWithCancel<T>(
    Future<T> pending, {
    required Future<void> cancelFuture,
    required Object Function() cancelError,
  }) {
    Completer<T>? active = Completer<T>();
    Object Function()? activeCancelError = cancelError;
    final future = active.future;
    void finishValue(T value) {
      final completer = active;
      active = null;
      activeCancelError = null;
      if (completer != null && !completer.isCompleted) {
        completer.complete(value);
      }
    }

    void finishError(Object error, StackTrace stackTrace) {
      final completer = active;
      active = null;
      activeCancelError = null;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }

    void finishCancelled() {
      final completer = active;
      final buildError = activeCancelError;
      active = null;
      activeCancelError = null;
      if (completer != null && !completer.isCompleted && buildError != null) {
        completer.completeError(buildError());
      }
    }

    pending.then(finishValue, onError: finishError);
    cancelFuture.then<void>(
      (_) => finishCancelled(),
      onError: (Object _) => finishCancelled(),
    );
    return future;
  }

  Future<T> _awaitWithCancelAndTimeout<T>(
    Future<T> pending, {
    required Future<void> cancelFuture,
    required Duration timeout,
    required Object Function() cancelError,
    required Object Function() timeoutError,
  }) {
    Completer<T>? active = Completer<T>();
    Object Function()? activeCancelError = cancelError;
    Object Function()? activeTimeoutError = timeoutError;
    final future = active.future;
    Timer? timer;
    void finishValue(T value) {
      timer?.cancel();
      timer = null;
      final completer = active;
      active = null;
      activeCancelError = null;
      activeTimeoutError = null;
      if (completer != null && !completer.isCompleted) {
        completer.complete(value);
      }
    }

    void finishError(Object error, [StackTrace? stackTrace]) {
      timer?.cancel();
      timer = null;
      final completer = active;
      active = null;
      activeCancelError = null;
      activeTimeoutError = null;
      if (completer != null && !completer.isCompleted) {
        if (stackTrace != null) {
          completer.completeError(error, stackTrace);
        } else {
          completer.completeError(error);
        }
      }
    }

    timer = Timer(timeout, () {
      final buildError = activeTimeoutError;
      if (buildError != null) finishError(buildError());
    });
    pending.then(finishValue, onError: finishError);
    cancelFuture.then<void>(
      (_) {
        final buildError = activeCancelError;
        if (buildError != null) finishError(buildError());
      },
      onError: (Object _) {
        final buildError = activeCancelError;
        if (buildError != null) finishError(buildError());
      },
    );
    return future;
  }

  /// 解析 JS `fetchResult` 回调负载：
  /// - 轻量帧格式 `\x1e<metaLen>:<metaJson><rawBody>` 仅反序列化极小元数据，
  ///   原始响应正文直接按偏移切片，消除对同一 JSON 负载的二次 encode/decode；
  /// - 完整向后兼容旧版纯 JSON 整包格式。
  @visibleForTesting
  static Map<String, dynamic> parseFetchResult(String resultStr) {
    if (resultStr.startsWith(_framedResultPrefix)) {
      final colon = resultStr.indexOf(':', 1);
      if (colon <= 1) {
        throw const FormatException('Invalid framed WebView fetch result');
      }
      final metaLength = int.parse(resultStr.substring(1, colon));
      final metaStart = colon + 1;
      final metaEnd = metaStart + metaLength;
      if (metaLength < 0 || metaEnd > resultStr.length) {
        throw const FormatException('Truncated framed WebView fetch result');
      }
      final decoded = jsonDecode(resultStr.substring(metaStart, metaEnd));
      if (decoded is! Map) {
        throw const FormatException(
          'WebView fetch result metadata must be a JSON object',
        );
      }
      final meta = Map<String, dynamic>.from(decoded);
      meta['body'] = resultStr.substring(metaEnd);
      return meta;
    }
    final decoded = jsonDecode(resultStr);
    if (decoded is! Map) {
      throw const FormatException('WebView fetch result must be a JSON object');
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// 生成单次合并收尾清理脚本：同时终止在途 fetch 并按需清理请求体与上传诊断。
  @visibleForTesting
  static String buildCleanupScript(
    String requestId, {
    bool clearBody = false,
    bool clearDiagnostics = false,
  }) {
    final encodedId = jsonEncode(requestId);
    final buffer = StringBuffer(
      'if (window.__fluxdoAbortFetch) window.__fluxdoAbortFetch($encodedId);',
    );
    if (clearBody) {
      buffer.write(
        'if (window.__fluxdoDiscardRequestBody) window.__fluxdoDiscardRequestBody($encodedId);',
      );
    }
    if (clearDiagnostics) {
      buffer.write(
        'if (window.__fluxdoUploadDiagnostics) delete window.__fluxdoUploadDiagnostics[$encodedId];',
      );
    }
    return buffer.toString();
  }

  Future<bool> _cleanupWebViewRequest(
    String requestId, {
    required bool clearBody,
    required bool clearDiagnostics,
  }) async {
    final controller = _controller;
    if (controller == null) return false;
    try {
      final future = controller.evaluateJavascript(
        source: buildCleanupScript(
          requestId,
          clearBody: clearBody,
          clearDiagnostics: clearDiagnostics,
        ),
      );
      unawaited(future.then<void>((_) {}, onError: (Object _) {}));
      await future.timeout(cleanupTimeout);
      return true;
    } catch (e) {
      debugPrint('[WebViewAdapter] Cleanup request failed: $e');
      return false;
    }
  }

  Future<bool> _abortWebViewFetch(String requestId) async {
    final controller = _controller;
    if (controller == null) return false;
    try {
      final future = controller.evaluateJavascript(
        source:
            'if (window.__fluxdoAbortFetch) window.__fluxdoAbortFetch(${jsonEncode(requestId)});',
      );
      unawaited(future.then<void>((_) {}, onError: (Object _) {}));
      await future.timeout(cleanupTimeout);
      return true;
    } catch (e) {
      debugPrint('[WebViewAdapter] Abort fetch failed: $e');
      return false;
    }
  }

  void _throwIfSessionExpired(RequestOptions options) {
    final requestGeneration = options.extra['_sessionGeneration'] as int?;
    if (requestGeneration != null &&
        !AuthSession().isValid(requestGeneration)) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
        error:
            '会话已过期 (gen=$requestGeneration, current=${AuthSession().generation})',
      );
    }
  }

  Future<void> _syncCriticalCookiesBackToJar(
    String currentUrl, {
    bool force = false,
    int? requestGeneration,
    bool Function()? isCancelled,
    Future<void>? cancelFuture,
    Set<String>? excludeCookieNames,
    bool trustAuthCookies = false,
    bool throwOnError = false,
    bool requireAuthCookies = false,
  }) async {
    final controller = _controller;
    if (controller == null) {
      if (requireAuthCookies && throwOnError) {
        throw StateError('WebView controller 不可用，无法回写认证 Cookie');
      }
      return;
    }
    if (isCancelled?.call() ?? false) return;

    if (!force) {
      final lastSyncAt = _lastCriticalCookieSyncAt;
      if (lastSyncAt != null &&
          DateTime.now().difference(lastSyncAt) <
              const Duration(milliseconds: 800)) {
        final active = _activeCriticalCookieSync;
        if (active != null) {
          await active;
        }
        return;
      }
    }

    final active = _activeCriticalCookieSync;
    if (active != null) {
      try {
        await active;
      } catch (_) {
        if (!force) rethrow;
      }
      if (!force || (isCancelled?.call() ?? false)) return;
    }

    final future = BoundarySyncService.instance.syncFromWebView(
      currentUrl: currentUrl,
      controller: controller,
      cookieNames: CookieJarService.criticalCookieNames,
      excludeCookieNames: excludeCookieNames,
      requestGeneration: requestGeneration,
      isCancelled: isCancelled,
      cancelFuture: cancelFuture,
      trustAuthCookies: trustAuthCookies,
      throwOnError: throwOnError,
      requireAuthCookies: requireAuthCookies,
    );

    late final Future<void> tracked;
    tracked = future.whenComplete(() {
      _lastCriticalCookieSyncAt = DateTime.now();
      if (identical(_activeCriticalCookieSync, tracked)) {
        _activeCriticalCookieSync = null;
      }
    });
    _activeCriticalCookieSync = tracked;

    await tracked;
  }
}

/// 单次请求的轻量取消桥接器：在请求结束 [dispose] 时立即断开长生命周期取消源
/// （适配器关闭、运行时中断、会话取消）与本请求下游回调的强引用链，
/// 使已完成的 `RequestOptions` 与响应对象能被即时回收。
class _RequestCancelSignal {
  _RequestCancelSignal(List<Future<void>> sources) {
    for (final source in sources) {
      unawaited(
        source.then<void>(
          (_) => _trigger(),
          onError: (Object _) => _trigger(),
        ),
      );
    }
  }

  Completer<void>? _completer = Completer<void>();
  bool _cancelled = false;

  bool get isCancelled => _cancelled;
  Future<void> get future => _completer?.future ?? Future<void>.value();

  void _trigger() {
    if (_cancelled) return;
    _cancelled = true;
    final completer = _completer;
    _completer = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void dispose() {
    _completer = null;
  }
}

/// WebView 已收到登录态响应，但将浏览器认证 Cookie 回写到 CookieJar 失败。
///
/// 此时服务端可能已轮换会话，不能按传输层超时继续自动重试或回退原生通道，
/// 否则原生通道携带 Jar 旧凭据会把启动流程静默降级为匿名状态。
class WebViewAuthCookieBackSyncException implements Exception {
  const WebViewAuthCookieBackSyncException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => cause == null
      ? 'WebViewAuthCookieBackSyncException: $message'
      : 'WebViewAuthCookieBackSyncException: $message ($cause)';
}

class _RequestBodyPlan {
  const _RequestBodyPlan({required this.script, this.usesStreamBridge = false});

  final String script;
  final bool usesStreamBridge;
}

enum _WebViewCookieMode { sync, readOnly, none }

class WebViewBinaryResponseHeaders {
  const WebViewBinaryResponseHeaders({
    required this.statusCode,
    required this.headers,
    this.statusMessage,
  });

  factory WebViewBinaryResponseHeaders.fromJson(Map<dynamic, dynamic> json) {
    final headers = <String, List<String>>{};
    final rawHeaders = json['headers'];
    if (rawHeaders is Map) {
      rawHeaders.forEach((key, value) {
        headers[key.toString()] = [value.toString()];
      });
    }
    return WebViewBinaryResponseHeaders(
      statusCode: json['status'] as int? ?? 200,
      statusMessage: json['statusText']?.toString(),
      headers: headers,
    );
  }

  final int statusCode;
  final String? statusMessage;
  final Map<String, List<String>> headers;
}

/// 原生端口与 Dart MethodChannel 需要分别释放；清理不能阻塞请求结束。
void _disposeMessageChannel(WebMessageChannel channel) {
  for (final port in [channel.port1, channel.port2]) {
    unawaited(
      port
          .close()
          .timeout(const Duration(seconds: 1))
          .catchError((Object _) {}),
    );
  }
  channel.dispose();
}

@visibleForTesting
class WebViewBinaryResponseBridge {
  WebViewBinaryResponseBridge({
    required this.requestOptions,
    required this.channel,
    required Future<void> Function() onCancel,
  }) : _streamController = StreamController<Uint8List>() {
    _armIdleTimeout();
    // 提前挂错误观察者，但保留原 Future 的错误供调用方 await。
    unawaited(
      headersCompleter.future.then<void>((_) {}, onError: (Object _) {}),
    );
    _streamController.onCancel = () async {
      if (_closed) return;
      try {
        await onCancel();
      } finally {
        complete();
      }
    };
  }

  final RequestOptions requestOptions;
  final WebMessageChannel channel;
  final StreamController<Uint8List> _streamController;
  final headersCompleter = Completer<WebViewBinaryResponseHeaders>();
  final _doneCompleter = Completer<void>();

  int bytesReceived = 0;
  int chunksReceived = 0;
  /// 清理阶段（中止 JS fetch、释放请求体缓存）的单次等待上限，
  /// 避免平台回调永久挂起时阻塞独占/共享租约释放。
  static const Duration defaultCleanupTimeout = Duration(seconds: 2);

  @visibleForTesting
  Duration cleanupTimeout = defaultCleanupTimeout;

  bool _closed = false;
  Timer? _idleTimer;

  void _armIdleTimeout() {
    _idleTimer?.cancel();
    final configured = requestOptions.receiveTimeout;
    final timeout = configured != null && configured > Duration.zero
        ? configured
        : const Duration(seconds: 30);
    _idleTimer = Timer(timeout, () {
      completeError(
        DioException(
          requestOptions: requestOptions,
          type: DioExceptionType.receiveTimeout,
          error: 'WebView binary response idle timeout',
        ),
      );
    });
  }

  Stream<Uint8List> get stream => _streamController.stream;
  Future<void> get done => _doneCompleter.future;

  void completeHeaders(WebViewBinaryResponseHeaders headers) {
    if (_closed) return;
    _armIdleTimeout();
    if (!headersCompleter.isCompleted) {
      headersCompleter.complete(headers);
    }
  }

  void addBytes(Uint8List bytes) {
    if (_closed || bytes.isEmpty) return;
    _armIdleTimeout();
    bytesReceived += bytes.length;
    chunksReceived++;
    _streamController.add(bytes);
  }

  void complete() {
    if (_closed) return;
    _closed = true;
    _idleTimer?.cancel();
    _streamController.close();
    _disposeMessageChannel(channel);
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  void completeError(Object error) {
    if (!headersCompleter.isCompleted) {
      headersCompleter.completeError(error);
    }
    if (!_closed) {
      _closed = true;
      _idleTimer?.cancel();
      _streamController.addError(error);
      _streamController.close();
      _disposeMessageChannel(channel);
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }
}
