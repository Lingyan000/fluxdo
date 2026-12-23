import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart' show Dio;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'config/site_customization.dart';
import 'config/sites/linuxdo.dart';
import 'services/network/apple_user_agent.dart';
import 'services/network/client_hints.dart';
import 'services/webview_render_gone.dart';
import 'services/windows_webview_environment_service.dart';

/// 桌面端 Headless WebView UA 采样的最小可控抽象（用于测试注入与统一超时释放）。
typedef DesktopUaRunner = ({
  Future<void> Function() run,
  Future<String?> userAgentFuture,
  Future<void> Function() dispose,
});

typedef DesktopUaRunnerFactory = DesktopUaRunner Function();

/// 应用常量
class AppConstants {
  /// 当前站点自定义配置
  static final SiteCustomization siteCustomization = linuxdoCustomization;

  /// 是否启用 WebView Cookie 同步（启动时预热 WebView）
  /// 设为 false 时，不使用 WebView 同步，Cookie 由 Dio Set-Cookie 与本地存储维护
  static const bool enableWebViewCookieSync = false;

  /// 持久化缓存真实 WebView UA 的偏好键（配合平台与系统版本键自动失效刷新）。
  static const String cachedUserAgentPrefKey = 'cached_webview_user_agent_v1';
  static const String cachedUserAgentEnvKey =
      'cached_webview_user_agent_env_v1';
  static const String cachedSafariVersionPrefKey = 'cached_safari_version_v1';

  /// 缓存的 User-Agent
  static String? _cachedUserAgent;
  static Completer<String> _uaCompleter = Completer<String>();
  static bool _uaInitialized = false;
  static bool _uaFromValidCache = false;
  static Future<String?>? _backgroundRefreshFuture;

  /// 上一轮桌面端 UA 刷新超时后仍在原生层挂起的清理任务。
  /// 挂起期间阻止并发新建第二个原生实例，直到迟到的 `run()` 结束并精确释放 1 次。
  static Future<void>? _pendingNativeDesktopUaCleanup;

  /// UA 变化通知（首帧后后台校验发现系统或内核升级导致 UA 变化时触发）。
  static final ValueNotifier<String?> userAgentNotifier = ValueNotifier<String?>(
    null,
  );

  /// 弱引用登记需要同步默认 `User-Agent` header 的 Dio 实例，避免泄漏。
  static final List<WeakReference<Dio>> _registeredDios = [];

  @visibleForTesting
  static String Function()? debugEnvKeyProvider;

  @visibleForTesting
  static Future<String?> Function()? debugRuntimeUaFetcher;

  @visibleForTesting
  static Future<String?> Function()? debugSafariVersionReader;

  @visibleForTesting
  static Future<void> Function()? debugDesktopEnsureEnvironment;

  @visibleForTesting
  static DesktopUaRunnerFactory? debugDesktopUaRunnerFactory;

  @visibleForTesting
  static Duration debugWebViewUaTimeout = const Duration(seconds: 10);

  @visibleForTesting
  static bool get hasPendingDesktopUaCleanupForTesting =>
      _pendingNativeDesktopUaCleanup != null;

  /// Apple 平台 Safari 真实产品版本号（从 Safari Bundle 读取），
  /// 用于补齐 WKWebView 默认 UA 缺失的 `Version/x.y`。
  static String? _cachedSafariVersion;
  static String _safariReadStatus = 'not_read';
  static Map<String, dynamic> _nativeBrowserIdentity = {};

  static String? get verifiedSafariProductVersion =>
      iosSafariUserAgentVersion(_cachedSafariVersion);

  static Map<String, Object?> get browserIdentityDiagnostics => {
    ..._nativeBrowserIdentity,
    ...appleBrowserIdentityDiagnostics(
      userAgent: userAgent,
      safariProductVersion: _cachedSafariVersion,
      readStatus: _safariReadStatus,
    ),
  };

  /// 与 Apple 原生层通信的系统信息 channel。
  static const MethodChannel _systemInfoChannel = MethodChannel(
    'com.fluxdo/system_info',
  );

  /// 缓存的 Client Hints 请求头（仅安卓；iOS 的 Safari 内核不支持 Client Hints）
  static Map<String, String>? _cachedClientHints;

  /// 当前运行环境的平台与系统版本键；系统升级后自动失效旧 UA 缓存并触发刷新。
  static String currentUserAgentEnvKey() =>
      debugEnvKeyProvider?.call() ??
      '${Platform.operatingSystem}|${Platform.operatingSystemVersion}';

  /// 登记一个 Dio 实例，使其默认 headers 中的 `User-Agent` 与最新 UA 保持同步。
  static void registerDioForUserAgentSync(Dio dio) {
    _registeredDios.removeWhere((ref) => ref.target == null);
    if (!_registeredDios.any((ref) => identical(ref.target, dio))) {
      _registeredDios.add(WeakReference(dio));
    }
    if (_cachedUserAgent != null) {
      dio.options.headers['User-Agent'] = _cachedUserAgent;
    }
  }

  static void _syncRegisteredDioHeaders(String ua) {
    _registeredDios.removeWhere((ref) {
      final dio = ref.target;
      if (dio == null) return true;
      dio.options.headers['User-Agent'] = ua;
      return false;
    });
  }

  static void _applyResolvedUserAgent(String ua) {
    final changed = _cachedUserAgent != ua;
    _cachedUserAgent = ua;
    _initClientHints();
    if (!_uaCompleter.isCompleted) {
      _uaCompleter.complete(ua);
    }
    if (changed) {
      _syncRegisteredDioHeaders(ua);
      userAgentNotifier.value = ua;
    }
  }

  /// 冷启动首帧前极速同步初始化 UA（零 WebView 启动、零平台通道阻塞）。
  ///
  /// - 若持久化缓存命中且系统版本/平台键一致，立即采用缓存的真实 WebView UA；
  /// - 无缓存或系统版本升级导致键失效时，立即采用平台默认 UA 保障首帧零阻塞启动，
  ///   待首帧渲染完成后由 [refreshUserAgentInBackground] 后台校验刷新真实 UA。
  /// 返回值表示本次是否命中有效持久化缓存。
  static bool initUserAgentFromCache(SharedPreferences prefs) {
    final envKey = currentUserAgentEnvKey();
    final cachedEnv = prefs.getString(cachedUserAgentEnvKey);
    final cachedUa = prefs.getString(cachedUserAgentPrefKey);
    final envMatches = cachedEnv == envKey;

    if (envMatches && (Platform.isMacOS || Platform.isIOS)) {
      final cachedSafari = iosSafariUserAgentVersion(
        prefs.getString(cachedSafariVersionPrefKey),
      );
      if (cachedSafari != null) {
        _cachedSafariVersion = cachedSafari;
        _safariReadStatus = 'cached';
      }
    }

    _uaInitialized = true;
    if (envMatches && cachedUa != null && cachedUa.isNotEmpty) {
      _uaFromValidCache = true;
      _applyResolvedUserAgent(cachedUa);
      debugPrint('[AppConstants] 命中持久化缓存 UA: $_cachedUserAgent');
      return true;
    }

    _uaFromValidCache = false;
    _applyResolvedUserAgent(_buildDefaultUserAgent());
    debugPrint(
      '[AppConstants] UA 缓存${cachedUa == null ? '未命中' : '因系统版本变化失效'}，'
      '使用默认 UA 立即启动，待首帧后后台校验刷新: $_cachedUserAgent',
    );
    return false;
  }

  /// 初始化 User-Agent（兼容入口：优先秒读持久化缓存，绝不在首帧前阻塞冷启 WebView）。
  static Future<void> initUserAgent({SharedPreferences? prefs}) async {
    if (_uaInitialized) {
      await _uaCompleter.future;
      return;
    }
    SharedPreferences? resolvedPrefs = prefs;
    if (resolvedPrefs == null) {
      try {
        resolvedPrefs = await SharedPreferences.getInstance();
      } catch (e) {
        debugPrint('[AppConstants] 读取 SharedPreferences 失败，回退默认 UA: $e');
      }
    }
    if (resolvedPrefs != null) {
      initUserAgentFromCache(resolvedPrefs);
      return;
    }
    _uaInitialized = true;
    _uaFromValidCache = false;
    _applyResolvedUserAgent(_buildDefaultUserAgent());
  }

  /// 首帧渲染完成后后台校验并刷新真实 WebView UA（single-flight 防并发）。
  ///
  /// 若获取到的真实 UA 与缓存或当前环境键不一致，则持久化新 UA 并同步更新
  /// [userAgent]、[clientHints]、[userAgentNotifier] 与已登记 Dio 的默认 headers。
  /// 异常与超时全部静默兜底，绝不留下未释放的 [HeadlessInAppWebView] 孤儿实例。
  static Future<String?> refreshUserAgentInBackground({
    SharedPreferences? prefs,
  }) {
    final existing = _backgroundRefreshFuture;
    if (existing != null) return existing;

    final task = _runBackgroundUserAgentRefresh(prefs: prefs);
    _backgroundRefreshFuture = task;
    task.whenComplete(() {
      if (identical(_backgroundRefreshFuture, task)) {
        _backgroundRefreshFuture = null;
      }
    });
    return task;
  }

  static Future<String?> _runBackgroundUserAgentRefresh({
    SharedPreferences? prefs,
  }) async {
    SharedPreferences? resolvedPrefs = prefs;
    if (resolvedPrefs == null) {
      try {
        resolvedPrefs = await SharedPreferences.getInstance();
      } catch (e) {
        debugPrint('[AppConstants] 后台刷新 UA 获取 SharedPreferences 失败: $e');
      }
    }

    final envKey = currentUserAgentEnvKey();
    String? freshUa;

    try {
      if (debugRuntimeUaFetcher != null) {
        final stopwatch = Stopwatch()..start();
        Duration remainingTimeout() {
          final remaining = debugWebViewUaTimeout - stopwatch.elapsed;
          return remaining.isNegative ? Duration.zero : remaining;
        }

        if (Platform.isMacOS || Platform.isIOS) {
          final Future<String?> safariFuture = () async {
            return await (debugSafariVersionReader?.call() ??
                _readSafariVersion());
          }();
          _cachedSafariVersion = await safariFuture.timeout(
            remainingTimeout(),
            onTimeout: () => _cachedSafariVersion,
          );
        }
        // 显式包装为 Future<String?>，防止 fetcher 仅 throw 推导为 Future<Never>
        // 导致 `.timeout(onTimeout: () => null)` 触发协变 TypeError 与未捕获异常。
        final Future<String?> rawFuture = () async {
          return await debugRuntimeUaFetcher!();
        }();
        final raw = await rawFuture.timeout(
          remainingTimeout(),
          onTimeout: () => null,
        );
        if (raw != null && raw.isNotEmpty) {
          freshUa = Platform.isWindows ? raw : _sanitizeUserAgent(raw);
        }
      } else if (Platform.isWindows ||
          debugDesktopEnsureEnvironment != null ||
          debugDesktopUaRunnerFactory != null) {
        final runtimeUa = await _getDesktopWebViewUserAgent();
        if (runtimeUa != null && runtimeUa.isNotEmpty) {
          freshUa = runtimeUa;
        }
      } else {
        final stopwatch = Stopwatch()..start();
        Duration remainingTimeout() {
          final remaining = debugWebViewUaTimeout - stopwatch.elapsed;
          return remaining.isNegative ? Duration.zero : remaining;
        }

        if (Platform.isMacOS || Platform.isIOS) {
          final Future<String?> safariFuture = () async {
            return await (debugSafariVersionReader?.call() ??
                _readSafariVersion());
          }();
          _cachedSafariVersion = await safariFuture.timeout(
            remainingTimeout(),
            onTimeout: () => _cachedSafariVersion,
          );
        }
        final Future<String?> webViewFuture = () async {
          return await InAppWebViewController.getDefaultUserAgent();
        }();
        final webViewUA = await webViewFuture.timeout(
          remainingTimeout(),
          onTimeout: () => null,
        );
        if (webViewUA != null && webViewUA.isNotEmpty) {
          freshUa = _sanitizeUserAgent(webViewUA);
        }
      }
    } catch (e) {
      debugPrint('[AppConstants] 后台校验刷新 WebView UA 失败（静默兜底）: $e');
      return null;
    }

    if (freshUa == null || freshUa.isEmpty) {
      return null;
    }

    if (resolvedPrefs != null) {
      final prevUa = resolvedPrefs.getString(cachedUserAgentPrefKey);
      final prevEnv = resolvedPrefs.getString(cachedUserAgentEnvKey);
      final prevSafari = resolvedPrefs.getString(cachedSafariVersionPrefKey);
      final safari = verifiedSafariProductVersion;
      if (prevUa != freshUa || prevEnv != envKey) {
        try {
          await resolvedPrefs.setString(cachedUserAgentPrefKey, freshUa);
          await resolvedPrefs.setString(cachedUserAgentEnvKey, envKey);
        } catch (e) {
          debugPrint('[AppConstants] 持久化缓存 UA 失败（忽略）: $e');
        }
      }
      if (safari != null && safari != prevSafari) {
        try {
          await resolvedPrefs.setString(cachedSafariVersionPrefKey, safari);
        } catch (e) {
          debugPrint('[AppConstants] 持久化 Safari 版本失败（忽略）: $e');
        }
      }
    }

    _uaInitialized = true;
    _uaFromValidCache = true;
    _applyResolvedUserAgent(freshUa);
    debugPrint('[AppConstants] 后台 UA 校验刷新完成: $_cachedUserAgent');
    return freshUa;
  }

  /// 当前是否已经从有效持久化缓存或真实 WebView 刷新确认过 UA。
  @visibleForTesting
  static bool get isUserAgentFromValidCacheForTesting => _uaFromValidCache;

  /// 仅供测试重置 UA 状态，避免用例间污染。
  @visibleForTesting
  static void resetUserAgentForTesting() {
    _cachedUserAgent = null;
    _uaCompleter = Completer<String>();
    _uaInitialized = false;
    _uaFromValidCache = false;
    _backgroundRefreshFuture = null;
    _pendingNativeDesktopUaCleanup = null;
    _cachedSafariVersion = null;
    _safariReadStatus = 'not_read';
    _nativeBrowserIdentity = {};
    _cachedClientHints = null;
    userAgentNotifier.value = null;
    _registeredDios.clear();
    debugEnvKeyProvider = null;
    debugRuntimeUaFetcher = null;
    debugSafariVersionReader = null;
    debugDesktopEnsureEnvironment = null;
    debugDesktopUaRunnerFactory = null;
    debugWebViewUaTimeout = const Duration(seconds: 10);
  }

  /// 核心首次启动时 Windows 若命中缓存则返回已确认真实 UA，否则由现有指纹采样核对模板。
  static String? get initializedUserAgent =>
      _uaFromValidCache ? _cachedUserAgent : null;

  static DesktopUaRunner _createDefaultDesktopUaRunner() {
    final completer = Completer<String?>();
    final headlessWebView = HeadlessInAppWebView(
      webViewEnvironment: WindowsWebViewEnvironmentService.instance.environment,
      initialSettings: WebViewRenderGone.enable(
        InAppWebViewSettings(
          javaScriptEnabled: false,
          isInspectable: false,
        ),
      ),
      onRenderProcessGone: WebViewRenderGone.onGone('ua_probe', () {
        if (!completer.isCompleted) completer.complete(null);
      }),
      onWebViewCreated: (controller) async {
        if (completer.isCompleted) return;
        try {
          final settings = await controller.getSettings();
          if (!completer.isCompleted) completer.complete(settings?.userAgent);
        } catch (e) {
          debugPrint('[AppConstants] 读取 WebView 原生 UA 设置失败: $e');
          if (!completer.isCompleted) completer.complete(null);
        }
      },
      onReceivedError: (controller, request, error) {
        if (!completer.isCompleted) {
          debugPrint(
            '[AppConstants] WebView UA 页面加载失败: ${error.description}',
          );
          completer.complete(null);
        }
      },
    );
    return (
      run: headlessWebView.run,
      userAgentFuture: completer.future,
      dispose: headlessWebView.dispose,
    );
  }

  static Future<String?> _getDesktopWebViewUserAgent() async {
    final timeout = debugWebViewUaTimeout;
    final stopwatch = Stopwatch()..start();

    Duration remainingTimeout() {
      final remaining = timeout - stopwatch.elapsed;
      return remaining.isNegative ? Duration.zero : remaining;
    }

    // 上一轮 run() 超时仍在原生层挂起时，等待其释放完毕再允许新建，绝不并发双建原生实例。
    final pendingCleanup = _pendingNativeDesktopUaCleanup;
    if (pendingCleanup != null) {
      var cleanupDone = false;
      await pendingCleanup
          .then((_) => cleanupDone = true)
          .timeout(remainingTimeout(), onTimeout: () => cleanupDone = false);
      if (!cleanupDone) {
        debugPrint('[AppConstants] 上一轮 Desktop WebView UA 清理未结束，本次跳过新建');
        return null;
      }
    }

    // 阶段 1：等待 Windows WebView2 Environment 就绪（纳入同一总超时预算）
    if (Platform.isWindows || debugDesktopEnsureEnvironment != null) {
      final ensureEnv =
          debugDesktopEnsureEnvironment ??
          WindowsWebViewEnvironmentService.instance.initialize;
      var envReady = false;
      try {
        final Future<void> envFuture = () async {
          await ensureEnv();
        }();
        await envFuture
            .then((_) => envReady = true)
            .timeout(remainingTimeout(), onTimeout: () => envReady = false);
      } catch (e) {
        debugPrint('[AppConstants] 等待 WebView Environment 失败: $e');
        return null;
      }
      if (!envReady) {
        debugPrint('[AppConstants] 等待 WebView Environment 超时');
        return null;
      }
    }

    // 阶段 2：创建单次原生会话，确保 run()、读取 UA 与 dispose() 共享同一总超时预算，
    // 且 dispose() 严格在 run() 结束后被精确调用一次（绝不提前 dispose，也不因 dispose 挂起卡死刷新）。
    final runner = (debugDesktopUaRunnerFactory ?? _createDefaultDesktopUaRunner)();
    Future<void>? disposeTask;
    Future<void> disposeOnce() {
      return disposeTask ??= () async {
        try {
          await runner.dispose();
        } catch (e) {
          debugPrint('[AppConstants] 释放 HeadlessInAppWebView 失败（忽略）: $e');
        }
      }();
    }

    Future<void> disposeBounded() async {
      final task = disposeOnce();
      var finished = false;
      final settled = task.then<void>(
        (_) => finished = true,
        onError: (Object _) => finished = true,
      );
      await settled.timeout(remainingTimeout(), onTimeout: () {});
      if (!finished) {
        debugPrint(
          '[AppConstants] HeadlessInAppWebView.dispose() 超时，挂入后台独占清理槽',
        );
        late final Future<void> cleanupTask;
        cleanupTask = settled.whenComplete(() {
          if (identical(_pendingNativeDesktopUaCleanup, cleanupTask)) {
            _pendingNativeDesktopUaCleanup = null;
          }
        });
        _pendingNativeDesktopUaCleanup = cleanupTask;
        unawaited(cleanupTask);
      }
    }

    final Future<void> runFuture = () async {
      await runner.run();
    }();
    var runFinished = false;
    var runFailed = false;
    final runSettled = runFuture.then<void>(
      (_) => runFinished = true,
      onError: (Object e, StackTrace _) {
        runFinished = true;
        runFailed = true;
        debugPrint('[AppConstants] 启动 HeadlessInAppWebView 获取 UA 失败: $e');
      },
    );

    await runSettled.timeout(remainingTimeout(), onTimeout: () {});
    if (!runFinished) {
      debugPrint('[AppConstants] 启动 HeadlessInAppWebView.run() 超时，等待迟到结束后释放');
      late final Future<void> cleanupTask;
      cleanupTask = runSettled.whenComplete(() async {
        await disposeOnce();
        if (identical(_pendingNativeDesktopUaCleanup, cleanupTask)) {
          _pendingNativeDesktopUaCleanup = null;
        }
      });
      _pendingNativeDesktopUaCleanup = cleanupTask;
      unawaited(cleanupTask);
      return null;
    }

    try {
      if (runFailed) return null;
      final Future<String?> uaFuture = () async {
        return await runner.userAgentFuture;
      }();
      return await uaFuture.timeout(
        remainingTimeout(),
        onTimeout: () {
          debugPrint('[AppConstants] 获取 Desktop WebView UA 超时');
          return null;
        },
      );
    } catch (e) {
      debugPrint('[AppConstants] 获取 Desktop WebView UA 失败: $e');
      return null;
    } finally {
      await disposeBounded();
    }
  }

  /// 初始化 User-Agent Client Hints 请求头
  ///
  /// 由实际发送的 UA 推导，与真实浏览器一致：只发三个低熵头，品牌与 UA 对应。
  /// iOS 的 UA 不含 Chrome 内核标识，推导结果为 null（Safari 不发 Client Hints）。
  /// 桌面端暂不发送，WebView2 的品牌列表未实测，留给网络核心按采样模板处理。
  static void _initClientHints() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    _cachedClientHints = ClientHints.fromUserAgent(_cachedUserAgent!);
    debugPrint('[AppConstants] Client Hints: $_cachedClientHints');
  }

  /// 获取缓存的 Client Hints 请求头（可能为 null）
  static Map<String, String>? get clientHints => _cachedClientHints;

  /// 清理 WebView UA，使其看起来像普通浏览器，以通过 Google OAuth 检测
  ///
  /// Android: 移除 "; wv" 标识及变体
  /// iOS: 补充缺失的 Version/x.x 和 Safari/xxx 字段
  /// macOS: 移除可能的嵌入式 WebView 标记
  static String _sanitizeUserAgent(String ua) {
    var sanitized = ua;

    if (Platform.isAndroid) {
      // Android WebView UA 有两个暴露身份的特征，需要同时移除：
      // 1. "; wv" — 括号内的 WebView 标识
      // 2. "Version/4.0" — WebView 遗留的静态标识符（值永远是 4.0，
      //    真实 Chrome 不包含此 token，引擎版本在 Chrome/xxx 中）
      // 参考 DuckDuckGo Android 浏览器的做法（UserAgentProvider.kt）

      // 移除 wv 标识的各种变体
      // 常见格式: "; wv)"  ";wv)"  "; wv;"  "wv; " 等
      sanitized = sanitized.replaceAll(RegExp(r'[;\s]*\bwv\b[;\s]*(?=\))'), '');
      // 移除 "Version/x.x"（尾随空格可选，避免产生双空格）
      sanitized = sanitized.replaceAll(RegExp(r'Version/[^ ]+ *'), '');
    }

    if (Platform.isIOS) {
      sanitized = completeIosUserAgent(
        sanitized,
        safariProductVersion: _cachedSafariVersion,
      );
    }

    if (Platform.isMacOS) {
      // macOS WKWebView 默认 UA 形如:
      //   "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"
      // 缺少真实 Safari 那段 "Version/x.y Safari/605.1.15"，CF 会判为半截 UA → 403。
      // 这里按真实 Safari 模板补齐：Apple 自 2017 起冻结了 OS 段和 WebKit/Safari 数字，
      // 唯一会动的是 Version/，所以从本机 Safari.app 读到什么就填什么。
      sanitized = sanitized.replaceAll(RegExp(r'\s*Electron/[\d.]+'), '');
      if (!sanitized.contains('Safari/')) {
        // 从原始 UA 抓 AppleWebKit 版本号，真 Safari 里 Safari/<num> 永远等于 AppleWebKit/<num>
        final webKitMatch = RegExp(r'AppleWebKit/([^\s]+)')
            .firstMatch(sanitized);
        final webKitVersion = webKitMatch?.group(1) ?? '605.1.15';
        final safariVersion = _cachedSafariVersion ?? '18.5';
        sanitized = '$sanitized Version/$safariVersion Safari/$webKitVersion';
      }
    }

    return sanitized;
  }

  /// 直接读取 Safari 产品版本，不使用持久化的 UA 或默认版本。
  static Future<String?> readSafariProductVersion() =>
      _systemInfoChannel.invokeMethod<String>('getSafariVersion');

  /// 从原生层读取本机 Safari 的版本号 (CFBundleShortVersionString)。
  /// 用于补齐 Apple WKWebView 默认 UA 缺失的 Version/x.y 段。
  /// 读不到时返回 null，由 sanitize / fallback 处使用保守默认值。
  static Future<String?> _readSafariVersion() async {
    try {
      if (Platform.isIOS) {
        try {
          _nativeBrowserIdentity = await _systemInfoChannel
              .invokeMapMethod<String, dynamic>('getBrowserIdentity') ?? {};
        } on MissingPluginException {
          // 兼容尚未重编译的宿主；仍使用原有版本接口，不推导未知版本。
        } catch (_) {
          _nativeBrowserIdentity = {'native_metadata_status': 'channel_error'};
        }
      }
      final version = await readSafariProductVersion();
      final verified = iosSafariUserAgentVersion(version);
      if (verified == null) {
        _safariReadStatus = version == null || version.isEmpty
            ? 'metadata_unavailable' : 'metadata_invalid';
        debugPrint('[AppConstants] Safari 产品版本不可读，使用既有 UA 兼容回退');
        return null;
      }
      debugPrint('[AppConstants] Safari product version: $version');
      _safariReadStatus = 'read';
      return verified;
    } catch (e) {
      _safariReadStatus = 'channel_error';
      debugPrint('[AppConstants] 读取 Safari 产品版本失败: $e');
      return null;
    }
  }

  /// 异步获取 User-Agent
  static Future<String> getUserAgent() async {
    if (_cachedUserAgent != null) return _cachedUserAgent!;
    if (!_uaInitialized) await initUserAgent();
    return _uaCompleter.future;
  }

  /// 同步获取 User-Agent（需确保已初始化，否则返回默认值）
  static String get userAgent => _cachedUserAgent ?? _buildDefaultUserAgent();

  /// WebView 内核层面的 UA 覆写。
  ///
  /// Windows 不再强行覆写 WebView UA，让底层 WebView2
  /// 使用自己的原生默认值，避免验证页基于 UA/能力特征出现不一致。
  static String? get webViewUserAgentOverride {
    // Windows/Linux 桌面端不覆写 WebView UA，让底层引擎使用原生默认值，
    // 避免 UA 与引擎能力指纹不一致被 CF 等检测到
    if (Platform.isWindows || Platform.isLinux) {
      return null;
    }
    return userAgent;
  }

  /// 构建默认 User-Agent（降级方案）
  /// 版本号对齐 Chrome 131 (2024.11)，避免过旧被 Cloudflare 等拦截
  static String _buildDefaultUserAgent() {
    if (Platform.isAndroid) {
      return 'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
    }
    if (Platform.isIOS) {
      return 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) '
          'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 '
          'Mobile/15E148 Safari/604.1';
    }
    if (Platform.isWindows) {
      return 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
    }
    if (Platform.isMacOS) {
      // macOS 底层是 WKWebView (WebKit)，使用 Safari 风格的 UA 与引擎匹配。
      // Apple 自 2017 起冻结了 OS 段 (10_15_7) 和 WebKit/Safari 数字 (605.1.15)，
      // Version/ 跟真实 Safari 走；这里是降级路径，读不到时给一个保守值。
      final safariVersion = _cachedSafariVersion ?? '18.5';
      return 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
          'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/$safariVersion '
          'Safari/605.1.15';
    }
    return 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  }

  /// linux.do 域名
  static const String baseUrl = 'https://linux.do';

  /// 请求首页时是否跳过 X-CSRF-Token（用于预热）
  static const bool skipCsrfForHomeRequest = true;
}
