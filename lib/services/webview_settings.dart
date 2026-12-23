import 'dart:async';
import 'dart:collection' show UnmodifiableListView;
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../constants.dart';
import 'app_logger.dart';
import 'eruda_settings_service.dart';
import 'log/log_writer.dart';
import 'network/doh/network_settings_service.dart';
import 'network/core/net_core_bindings.dart';
import 'webview_compat.dart';
import 'windows_webview_environment_service.dart';

/// WebView 配置工具类
/// 区分 Headless（后台同步）和 Visible（用户可见页面）两种场景
class WebViewSettings {
  WebViewSettings._();

  /// Windows 触摸板/滚轮 workaround（flutter_inappwebview_windows #2783）
  ///
  /// C++ 层 sendScroll 把 delta 乘以 6 后通过 SendMouseInput(WHEEL) 发给 WebView2，
  /// 但触摸板的小 delta（1~5px）乘以 6 仍远小于 WHEEL_DELTA(120)，被 WebView2 忽略。
  ///
  /// 方案：JS 完全接管滚动 ——
  /// 1. 注入 wheel 事件 preventDefault 阻止 C++ 层产生的重复原生滚动
  /// 2. Flutter Listener 捕获 PointerScrollEvent 后通过 JS 精确设置 scrollTop/scrollLeft
  static const _scrollFixJs = '''
(function(){
  if(window.__fluxdoScrollFix) return;
  window.__fluxdoScrollFix = true;
  window.addEventListener('wheel', function(e){ e.preventDefault(); }, {passive:false});
  function canScroll(el, axis) {
    if (!el || el === document) return false;
    var style = getComputedStyle(el);
    var overflow = axis === 'x' ? style.overflowX : style.overflowY;
    if (!/(auto|scroll|overlay)/.test(overflow)) return false;
    return axis === 'x'
      ? el.scrollWidth > el.clientWidth + 1
      : el.scrollHeight > el.clientHeight + 1;
  }
  function canMove(el, axis, delta) {
    if (!canScroll(el, axis)) return false;
    var current = axis === 'x' ? el.scrollLeft : el.scrollTop;
    var maximum = axis === 'x'
      ? el.scrollWidth - el.clientWidth
      : el.scrollHeight - el.clientHeight;
    return delta < 0 ? current > 0 : current < maximum - 1;
  }
  function findScroller(start, axis, delta) {
    var el = start;
    while (el && el !== document.documentElement && el !== document.body) {
      if (canMove(el, axis, delta)) return el;
      el = el.parentElement;
    }
    return document.scrollingElement || document.documentElement;
  }
  window.__fluxdoScroll = function(dx, dy, x, y) {
    var start = Number.isFinite(x) && Number.isFinite(y)
      ? document.elementFromPoint(x, y)
      : document.activeElement;
    if (dy) {
      var vertical = findScroller(start, 'y', dy);
      vertical.scrollTop += dy;
    }
    if (dx) {
      var horizontal = findScroller(start, 'x', dx);
      horizontal.scrollLeft += dx;
    }
  };
})();
''';

  /// 在 onLoadStop 中调用，为 Windows WebView 注入滚轮补丁
  static Future<void> injectScrollFix(InAppWebViewController controller) async {
    if (!Platform.isWindows) return;
    await controller.evaluateJavascript(source: _scrollFixJs);
  }

  /// 包裹 InAppWebView，在 Windows 上捕获滚轮事件并通过 JS 转发
  static Widget wrapWithScrollFix(
    Widget child, {
    required InAppWebViewController? Function() getController,
  }) {
    if (!Platform.isWindows) return child;
    return _JsonScrollListener(getController: getController, child: child);
  }

  /// 只有叶子证书通过当前核心 CA 的签名、有效期和主机名校验才额外信任。
  /// 缺少 DER、核心不可用或校验失败时，交回平台默认处理，绝不按 CN 放行。
  static Future<ServerTrustAuthResponse?> handleServerTrustAuthRequest(
    URLAuthenticationChallenge challenge,
  ) async {
    if (!NetworkSettingsService.instance.webViewUsesCoreMitm) return null;
    final der =
        challenge.protectionSpace.sslCertificate?.x509Certificate?.encoded;
    if (der == null ||
        !NetCoreBindings.instance.verifyWebViewCertificate(
          der,
          challenge.protectionSpace.host,
        )) {
      return null;
    }
    return ServerTrustAuthResponse(
      action: ServerTrustAuthResponseAction.PROCEED,
    );
  }

  /// Headless WebView 配置（后台同步用，轻量）
  /// 用于 CsrfTokenService、WebViewHttpAdapter、会话 bootstrap 等
  static InAppWebViewSettings get headless => InAppWebViewSettings(
    javaScriptEnabled: true,
    sharedCookiesEnabled: true,
    userAgent: AppConstants.webViewUserAgentOverride,

    // 性能优化 - 不加载不必要的资源
    blockNetworkImage: true,
    loadsImagesAutomatically: false,
    mediaPlaybackRequiresUserGesture: true,
    allowsInlineMediaPlayback: false,

    // 缓存优化
    cacheEnabled: true,
    cacheMode: CacheMode.LOAD_CACHE_ELSE_NETWORK,

    // 禁用不需要的回调以减少开销
    useShouldOverrideUrlLoading: false,
    useShouldInterceptRequest: false,
    useOnLoadResource: false,
    useOnDownloadStart: false,
    // Android 渲染进程退出时由应用接管处理，避免系统连带终止整个 App（见 WebViewRenderGone）
    useOnRenderProcessGone: true,

    // 其他优化
    transparentBackground: true,
    disableContextMenu: true,
    verticalScrollBarEnabled: false,
    horizontalScrollBarEnabled: false,
    disableVerticalScroll: true,
    disableHorizontalScroll: true,
    supportZoom: false,

    // 安全相关
    thirdPartyCookiesEnabled: true,
  );

  /// Headless WebView 配置（CF/Turnstile 用）。
  ///
  /// CF 相关页面更看重浏览器环境接近默认行为，因此这里不禁图片、也不强制
  /// LOAD_CACHE_ELSE_NETWORK；资源占用主要交给 WebView2 memory target 处理。
  static InAppWebViewSettings get headlessCf => InAppWebViewSettings(
    javaScriptEnabled: true,
    sharedCookiesEnabled: true,
    userAgent: AppConstants.webViewUserAgentOverride,

    // 这些开关只影响 WebView 插件回调，不改变页面可见能力。
    useShouldOverrideUrlLoading: false,
    useShouldInterceptRequest: false,
    useOnLoadResource: false,
    useOnDownloadStart: false,
    useOnRenderProcessGone: true,

    transparentBackground: true,
    disableContextMenu: true,
    verticalScrollBarEnabled: false,
    horizontalScrollBarEnabled: false,
    disableVerticalScroll: true,
    disableHorizontalScroll: true,
    supportZoom: false,

    thirdPartyCookiesEnabled: true,
  );

  /// Windows WebView2 后台实例使用低内存目标。
  ///
  /// 该 API 只在支持 ICoreWebView2_19 的 Runtime 生效；旧 Runtime 会由插件
  /// native 层 no-op。这里异步 fire-and-forget，避免影响 WebView 创建流程。
  static void applyWindowsHeadlessMemoryTarget(
    InAppWebViewController controller,
  ) {
    if (!Platform.isWindows) return;
    unawaited(() async {
      try {
        await controller.setMemoryUsageTargetLevel(MemoryUsageTargetLevel.LOW);
      } catch (e) {
        debugPrint('[WebViewSettings] 设置 WebView2 低内存目标失败: $e');
      }
    }());
  }

  static const _reporter = 'assets/polyfill/error-reporter.js';
  static const _eruda = 'assets/polyfill/eruda.js';
  static final _emptyScripts = UnmodifiableListView<UserScript>(const []);
  static final _scripts = <String, UserScript>{};
  static final _loading = <String, Future<void>>{};
  static bool _listening = false;
  static WebViewCompat? _discourseCompat;
  static Future<WebViewCompat>? _resolving;

  static bool get _reportErrors => LogWriter.verboseEnabled;
  static bool get _useEruda => ErudaSettingsService.instance.enabled;

  static Iterable<String> _debugAssets(bool reportErrors) sync* {
    if (reportErrors && _reportErrors) yield _reporter;
    if (_useEruda) yield _eruda;
  }

  @visibleForTesting
  static Future<String> Function(String assetPath)? debugPolyfillAssetLoader;

  @visibleForTesting
  static Future<String?> Function()? debugWebViewVersionReader;

  @visibleForTesting
  static void resetPolyfillForTesting() {
    if (_listening) {
      AppLogger.verboseNotifier.removeListener(_refreshDebugScripts);
      ErudaSettingsService.instance.notifier.removeListener(
        _refreshDebugScripts,
      );
      _listening = false;
    }
    _scripts.clear();
    _loading.clear();
    _discourseCompat = null;
    _resolving = null;
    debugPolyfillAssetLoader = null;
    debugWebViewVersionReader = null;
  }

  // 尚未判断内核、必需资源读取失败都要等待。原生支持时空资源列表即就绪。
  static bool get _discourseReady =>
      _discourseCompat?.assets.every(_scripts.containsKey) ?? false;

  static bool isWebViewReady({
    bool discourse = false,
    bool reportErrors = true,
  }) {
    if (discourse && !_discourseReady) return false;
    if (!_debugAssets(reportErrors).every(_scripts.containsKey)) return false;
    final winEnv = WindowsWebViewEnvironmentService.instance;
    return !winEnv.isSupported || winEnv.environment != null;
  }

  /// Windows 的独立环境始终必需。调试脚本读取失败不阻塞页面。
  static Future<bool> ensureWebViewReady({
    bool discourse = false,
    bool reportErrors = true,
  }) async {
    final winEnv = WindowsWebViewEnvironmentService.instance;
    await Future.wait([
      preloadScripts(discourse: discourse, reportErrors: reportErrors),
      if (winEnv.isSupported) winEnv.initialize(),
    ]);
    return (!discourse || _discourseReady) &&
        (!winEnv.isSupported || winEnv.environment != null);
  }

  // 关闭时释放缓存，已挂载的 WebView 继续使用创建时的脚本。
  static void _refreshDebugScripts() {
    for (final path in [_reporter, _eruda]) {
      if (_debugAssets(true).contains(path)) {
        unawaited(_preload(path));
      } else {
        _scripts.remove(path);
        _loading.remove(path);
      }
    }
  }

  /// 启动预热只准备已开启的调试工具，完整论坛文档首次使用时才查询版本。
  static Future<void> preloadScripts({
    bool discourse = false,
    bool reportErrors = true,
  }) async {
    if (!_listening) {
      AppLogger.verboseNotifier.addListener(_refreshDebugScripts);
      ErudaSettingsService.instance.notifier.addListener(_refreshDebugScripts);
      _listening = true;
    }
    await Future.wait([
      if (discourse && !_discourseReady) _preloadDiscourse(),
      ..._debugAssets(reportErrors).map(_preload),
    ]);
  }

  static Future<void> _preloadDiscourse() async {
    final pending = _resolving ??= WebViewCompat.resolve(
      versionReader: debugWebViewVersionReader,
    );
    final compat = await pending;
    if (!identical(pending, _resolving)) return;
    _discourseCompat = compat;
    await Future.wait(compat.assets.map(_preload));
  }

  static Future<void> _preload(String path) {
    if (_scripts.containsKey(path)) return Future.value();
    return _loading.putIfAbsent(path, () {
      late final Future<void> task;
      task = _loadScriptAsset(path).then((script) {
        // 关闭后再次开启时，旧读取不能覆盖新任务或重新填入已释放的缓存。
        if (!identical(_loading[path], task)) return;
        _loading.remove(path);
        if (script != null) _scripts[path] = script;
      });
      return task;
    });
  }

  static Future<UserScript?> _loadScriptAsset(String path) async {
    try {
      final loader = debugPolyfillAssetLoader;
      var source = loader != null
          ? await loader(path)
          : await rootBundle.loadString(path, cache: false);
      if (source.isEmpty) throw StateError('WebView 脚本为空');
      if (_discourseCompat?.assets.contains(path) ?? false) {
        // UserScript 在同一个 WebView 的每次导航都会执行，按文档重新核对源。
        final origin = jsonEncode(Uri.parse(AppConstants.baseUrl).origin);
        source =
            'if (window === window.top && location.origin === $origin) {\n$source\n}';
      }
      return UserScript(
        source: source,
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        // es-module-shims 会创建大量临时子帧，禁止在其中重复执行脚本。
        forMainFrameOnly: true,
      );
    } catch (e) {
      debugPrint('[WebViewSettings] 加载脚本失败: $path, $e');
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': 'error',
        'type': 'webview',
        'event': 'compat_polyfill_load_failed',
        'message': '加载 WebView 脚本失败',
        'asset': path,
        'error': e.toString(),
      });
      return null;
    }
  }

  /// 探针先读取原生能力。登录跳转外部身份提供方后，论坛补丁不得继续生效。
  static UnmodifiableListView<UserScript> initialScripts({
    bool discourse = false,
    bool reportErrors = true,
  }) {
    if (discourse && !_discourseReady) {
      throw StateError('Discourse 文档所需的脚本尚未准备好');
    }
    final compat = discourse ? _discourseCompat! : WebViewCompat.native;
    final reporter = reportErrors && _reportErrors ? _scripts[_reporter] : null;
    final eruda = _useEruda ? _scripts[_eruda] : null;
    if (compat == WebViewCompat.native && reporter == null && eruda == null) {
      return _emptyScripts;
    }
    return UnmodifiableListView([
      ?reporter,
      for (final path in compat.assets) _scripts[path]!,
      ?eruda,
    ]);
  }

  /// 注册 JS 错误 / lifecycle 回传 handler，把 WebView 内的事件落到 LogWriter。
  /// 在 `onWebViewCreated` 拿到 controller 后调用一次。
  ///
  /// JS 侧通过 `flutter_inappwebview.callHandler('onWebViewJsError', payload)` 发，
  /// 按 `source` 字段路由（统一 debug 级，仅开发者模式落盘）：
  /// - `lifecycle` → event=boot 阶段名，带原生能力自检 probes/missing
  /// - `console.error` → 能突破跨域 sanitization 拿到 Discourse 自家 stack
  /// - `window.error` / `unhandledrejection` → uncaught 兜底（跨域时 sanitized）
  ///
  /// 这些都是 WebView 诊断信息：日常浏览、贴内嵌入(iframe)、外链页面的 JS 报错
  /// 与 app 自身无关，常态全部丢弃；排查老设备白屏/兼容性时开开发者模式即可收集。
  static void registerJsErrorReporter(InAppWebViewController controller) {
    if (!_reportErrors || !_scripts.containsKey(_reporter)) return;
    controller.addJavaScriptHandler(
      handlerName: 'onWebViewJsError',
      callback: (args) {
        // 非开发者模式直接丢弃，省去 Map 构造与跨进程数据落盘
        if (!LogWriter.verboseEnabled) return null;
        if (args.isEmpty) return null;
        try {
          final raw = args[0];
          if (raw is! Map) return null;
          final data = Map<String, dynamic>.from(raw);
          final source = data['source']?.toString() ?? 'unknown';

          if (source == 'lifecycle') {
            // 把 message 用作 event 名,日志里能直接看到 boot 阶段:
            //   webview_capabilities         - 原生能力探针
            //   discourse_boot_dom           - DOMContentLoaded
            //   discourse_boot_load          - window load
            //   discourse_boot_init          - Discourse dispatchEvent(discourse-init)
            //   discourse_boot_ready         - Ember ready,#d-splash 被移除
            //   discourse_boot_status_30s    - 30 秒兜底,看 stages 字段哪一步没到
            final msg = data['message']?.toString() ?? 'webview_capabilities';
            LogWriter.instance.write({
              'timestamp': DateTime.now().toIso8601String(),
              'level': 'debug',
              'type': 'webview_compat',
              'event': msg,
              'message': msg,
              'probes': data['probes'],
              'missing': data['missing'],
              'stage': data['stage'],
              'stages': data['stages'],
              'extra': data['extra'],
              'hasSplash': data['hasSplash'],
              'pageUrl': data['url'],
              'pageUa': data['ua'],
              'platform': Platform.operatingSystem,
              'platformVersion': Platform.operatingSystemVersion,
            });
          } else {
            LogWriter.instance.write({
              'timestamp': DateTime.now().toIso8601String(),
              'level': 'debug',
              'type': 'webview_js',
              'event': 'js_runtime_error',
              'message': data['message']?.toString() ?? 'unknown',
              'jsSource': source,
              'jsFilename': data['filename'],
              'jsLineno': data['lineno'],
              'jsColno': data['colno'],
              'jsStack': data['stack'],
              'jsEventType': data['eventType'],
              'jsTargetTag': data['targetTag'],
              'jsTargetSrc': data['targetSrc'],
              'pageUrl': data['url'],
              'pageUa': data['ua'],
              'platform': Platform.operatingSystem,
              'platformVersion': Platform.operatingSystemVersion,
            });
          }
        } catch (_) {}
        return null;
      },
    );
  }

  /// 可见 WebView 配置（登录页、CF 手动验证等，完整功能）
  /// 用于 WebViewLoginPage、CF 手动验证页面等
  static InAppWebViewSettings get visible => InAppWebViewSettings(
    javaScriptEnabled: true,
    sharedCookiesEnabled: true,
    domStorageEnabled: true,
    userAgent: AppConstants.webViewUserAgentOverride,
    isInspectable: true,

    // 保持完整功能
    blockNetworkImage: false,
    mediaPlaybackRequiresUserGesture: false,
    allowsInlineMediaPlayback: true,

    // 缓存
    cacheEnabled: true,

    // 保持默认回调（可能需要）
    useShouldOverrideUrlLoading: false,

    // 启用下载拦截
    useOnDownloadStart: true,
    useOnRenderProcessGone: true,

    // 安全相关
    thirdPartyCookiesEnabled: true,
  );
}

/// Windows 滚轮/触摸板事件转发 widget
class _JsonScrollListener extends StatefulWidget {
  const _JsonScrollListener({required this.getController, required this.child});

  final InAppWebViewController? Function() getController;
  final Widget child;

  @override
  State<_JsonScrollListener> createState() => _JsonScrollListenerState();
}

class _JsonScrollListenerState extends State<_JsonScrollListener> {
  double _pendingDx = 0;
  double _pendingDy = 0;
  Offset _lastPosition = Offset.zero;
  int? _frameCallbackId;
  bool _inFlight = false;

  @override
  void dispose() {
    final callbackId = _frameCallbackId;
    if (callbackId != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(callbackId);
    }
    super.dispose();
  }

  void _queueScroll(double dx, double dy, Offset position) {
    if (dx == 0 && dy == 0) return;
    _pendingDx += dx;
    _pendingDy += dy;
    _lastPosition = position;
    _scheduleFlush();
  }

  void _scheduleFlush() {
    if (_frameCallbackId != null || _inFlight || !mounted) return;
    _frameCallbackId = SchedulerBinding.instance.scheduleFrameCallback((_) {
      _frameCallbackId = null;
      _flushScroll();
    });
  }

  Future<void> _flushScroll() async {
    final controller = widget.getController();
    if (controller == null || (_pendingDx == 0 && _pendingDy == 0)) return;

    final dx = _pendingDx;
    final dy = _pendingDy;
    final position = _lastPosition;
    _pendingDx = 0;
    _pendingDy = 0;
    _inFlight = true;
    try {
      final args = jsonEncode([dx, dy, position.dx, position.dy]);
      await controller.evaluateJavascript(
        source: 'window.__fluxdoScroll?.apply(null, $args)',
      );
    } catch (_) {
      // 页面导航/销毁窗口期允许丢弃本次滚动，下一次输入会重新注入并转发。
    } finally {
      _inFlight = false;
      if (_pendingDx != 0 || _pendingDy != 0) _scheduleFlush();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      // 鼠标滚轮
      onPointerSignal: (event) {
        if (event is PointerScrollEvent) {
          _queueScroll(
            event.scrollDelta.dx,
            event.scrollDelta.dy,
            event.localPosition,
          );
        }
      },
      // 精确触摸板（Precision Touchpad）
      onPointerPanZoomUpdate: (event) {
        _queueScroll(
          -event.panDelta.dx,
          -event.panDelta.dy,
          event.localPosition,
        );
      },
      child: widget.child,
    );
  }
}
