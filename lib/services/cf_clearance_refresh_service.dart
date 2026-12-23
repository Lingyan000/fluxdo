import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../constants.dart';
import '../utils/frame_jank_monitor.dart';
import '../utils/scroll_busy_signal.dart';
import 'cf_challenge_logger.dart';
import 'cf_clearance_authority.dart';
import 'network/cookie/boundary_sync_service.dart';
import 'network/cookie/cookie_jar_service.dart';
import 'network/cookie/webview_cookie_priming.dart';
import 'webview_render_gone.dart';
import 'webview_settings.dart';
import 'windows_webview_environment_service.dart';

/// cf_clearance 自动续期服务。
///
/// 只维护一个轻量 Headless WebView，加载同源 Turnstile widget，让
/// Cloudflare 的 challenge-platform / rc 请求继续由 WebView 浏览器栈自己发送。
/// Dart 侧不代理、不重放 CF 请求，只在边界时机把 WebView 中新的
/// `.linux.do` cf_clearance 同步回 CookieJar。
class CfClearanceRefreshService {
  static final CfClearanceRefreshService _instance =
      CfClearanceRefreshService._internal();
  factory CfClearanceRefreshService() => _instance;
  CfClearanceRefreshService._internal();

  static const String _cookieName = 'cf_clearance';
  static const int _maxConsecutiveFailures = 3;
  static const Duration _initialTimeout = Duration(seconds: 45);

  /// cookie 兜底轮询间隔。同步的**主路径是事件驱动**(load_stop /
  /// turnstile_token / expired / error 信号即时触发 _syncAndCheckCookies),
  /// 轮询只兜"信号丢失"的漏。每次轮询是一趟平台主线程往返
  /// (CookieManager IPC),45s 一次 + health 每分钟又一次时,滚动中撞上
  /// 的概率不低(vsyncOverhead 型掉帧的来源之一);拉宽到 2 分钟后
  /// 8 分钟 stale 窗口内仍有 4 次检查机会,行为不变、平台线程流量 -75%。
  static const Duration _cookiePollInterval = Duration(minutes: 2);
  static const Duration _healthCheckInterval = Duration(minutes: 1);
  static const Duration _staleRefreshWindow = Duration(minutes: 8);
  static const Duration _restartDelay = Duration(seconds: 5);
  static const Duration _disposeGracePeriod = Duration(milliseconds: 150);

  /// 缓存的 sitekey（来自预热 HTML、登录 HTML 或 CF 403 响应体）。
  String? _sitekey;

  /// 持久 HeadlessWebView（保持 Turnstile widget 存活）。
  HeadlessInAppWebView? _headlessWebView;

  /// 当前 HeadlessWebView 对应的 controller。
  InAppWebViewController? _webViewController;

  bool _isRunning = false;
  bool _isDisposing = false;
  bool _shouldBeRunning = false;
  bool _isForeground = true;
  bool _pausedByLifecycle = false;
  bool _isSyncingCookies = false;

  /// 正在进行中的销毁 Future：供并发的 [stop] 调用等同一次销毁完成，
  /// 而不是各自提前返回、让调用方误以为 WebView 已经销毁干净。
  Future<void>? _disposingFuture;

  /// 按实例身份去重的单飞销毁表。
  ///
  /// 五端 `flutter_inappwebview` 的 `HeadlessInAppWebView.dispose()` 在 `await channel.invokeMethod('dispose')`
  /// 返回之后才把 `_running` 置 `false`；单飞表避免 `_disposeWebViewImpl` 与 `_createAndRunWebView`
  /// 早退路径并发对同一实例发出二次 dispose。
  final Map<HeadlessInAppWebView, Future<void>> _inFlightWebViewDisposes =
      Map<HeadlessInAppWebView, Future<void>>.identity();

  /// 按实例身份跟踪正在执行 `webView.run()` 的启动收尾 Future（内部已吞错，供销毁侧安全等待）。
  final Map<HeadlessInAppWebView, Future<void>> _inFlightWebViewRuns =
      Map<HeadlessInAppWebView, Future<void>>.identity();

  /// 记录已完成销毁或未启动回滚的实例（弱引用 Expando，不阻止 GC 回收）。
  final Expando<bool> _cleanedUpWebViews = Expando<bool>(
    'cfRefreshCleanedUpWebView',
  );

  /// 记录原生 `dispose()` 抛错、尚未确认清理干净的实例（按引用身份去重）。
  /// 只要集合非空，`stop()` 不得早退或伪装成功，启动/恢复入口亦不得创建第二个实例，
  /// 直至重试清理真正成功。
  final Set<HeadlessInAppWebView> _uncleanedWebViews =
      LinkedHashSet<HeadlessInAppWebView>.identity();

  /// 仅测试用：覆写 `Platform.isWindows` 判定，使 Windows 宿主机也能覆盖非 Windows 生命周期竞态。
  @visibleForTesting
  bool? debugIsWindowsOverride;

  bool get _isWindows => debugIsWindowsOverride ?? io.Platform.isWindows;

  int _generation = 0;
  int _consecutiveFailures = 0;

  String? _lastCookieValue;
  String? _lastWebViewCookieValue;
  /// 启动/重载前 WebView 中已存在的 cf_clearance 归一化值集合；
  /// 只有 Turnstile 运行后新出现的差集值才视为本轮现场铸造的新票，允许立即替换在位值，
  /// 已存在于 WebView 的历史残留仍交由 CfClearanceAuthority 拦截。
  Set<String> _knownWebViewValues = const {};

  /// 启动/重载前的 WebView 基线是否成功采集；读取失败时本代禁止晋升，防止误放旧残留。
  bool _baselineCaptured = false;
  DateTime? _lastCookieExpiresAt;
  DateTime? _runningStartedAt;
  DateTime? _lastSignalAt;
  DateTime? _lastTurnstileActivityAt;
  DateTime? _lastCookieAdvanceAt;

  Timer? _initialTimer;
  Timer? _cookiePollTimer;
  Timer? _healthTimer;
  Timer? _delayedRestartTimer;
  Timer? _delayedStopTimer;

  /// 滚动挂起状态机(仅 Android):500ms 检查一次滚动繁忙信号,
  /// 见 [_updateScrollPause]
  Timer? _scrollPauseTicker;
  bool _webViewPausedForScroll = false;

  /// 获取当前缓存的 sitekey。
  String? get sitekey => _sitekey;

  void setForeground(bool foreground) {
    _isForeground = foreground;
  }

  /// 更新 sitekey（由 PreloadedDataService 或 CfChallengeInterceptor 调用）。
  void updateSitekey(String sitekey) {
    if (sitekey.isEmpty) return;
    final changed = _sitekey != sitekey;
    _sitekey = sitekey;
    if (changed) {
      CfChallengeLogger.log(
        '[CfRefresh] sitekey 已更新: ${sitekey.substring(0, 8)}...',
      );
      if (_shouldBeRunning && !_isRunning && !_isDisposing) {
        _startWebView();
      }
    }
  }

  /// 从 HTML 中提取并更新 sitekey。
  void extractAndUpdateSitekey(String html) {
    final match = RegExp(r'data-sitekey="([0-9a-zA-Zx_-]+)"').firstMatch(html);
    if (match == null) return;
    final sitekey = match.group(1);
    if (sitekey != null && sitekey.isNotEmpty) {
      updateSitekey(sitekey);
    }
  }

  // ---------------------------------------------------------------------------
  // 生命周期
  // ---------------------------------------------------------------------------

  /// 启动服务：创建持久轻量 WebView，加载 Turnstile。
  ///
  /// 对齐站点网页端的 Turnstile Pre-Clearance 行为：只要拿到 sitekey 且处于
  /// 前台即可启动（不要求已登录，也不要求已有 cf_clearance），从 0 静默铸造
  /// 并持续保活 cf_clearance；没有 sitekey 时不启动。
  void start() {
    // Windows 的常驻 Turnstile WebView 会让 Flutter 合成线程持续退化，
    // 最终卡死；按需 CF 验证仍由 CfChallengeService 负责。
    //
    // (2026-07-23 曾短暂解除过这个禁用，理由是 pause/resume 改为复用同一个
    // WebView、不再逐次销毁重建，"实测卡顿明显缓解"；但实机复现常驻 WebView
    // 在验证页反复收到 beforeunload/pagehide 导航事件、每次都被 fallback
    // 强行覆盖，导致连接被中途打断（"Indicates that the connection was
    // stopped"）、验证页卡死转圈——跟当初禁用它时描述的是同一类不稳定，
    // 复用 WebView 并没有根治，只是换了个故障形态。重新禁用。)
    if (_isWindows) return;

    _shouldBeRunning = true;
    _pausedByLifecycle = false;
    if (_isRunning && !_isDisposing) return;
    if (!_isForeground) {
      CfChallengeLogger.log('[CfRefresh] 当前处于后台，延后启动');
      return;
    }

    _generation++;
    _consecutiveFailures = 0;
    _cancelDelayedTimers();

    if (_isDisposing) {
      CfChallengeLogger.log('[CfRefresh] start 已排队，等待当前 WebView 完成销毁');
      return;
    }
    _startWebView();
  }

  /// 暂停：应用进后台时只停止维护任务，保留同一个 Headless WebView。
  ///
  /// Windows WebView2 的创建/销毁与主窗口共用平台消息线程。前后台切换如果
  /// 每次都 dispose/recreate，会放大原生生命周期竞态，甚至造成窗口无响应。
  void pause() {
    _isForeground = false;
    if (!_shouldBeRunning && !_isRunning && !_isDisposing) return;
    _pausedByLifecycle = true;
    _cancelDelayedTimers();
    _cancelRuntimeTimers();
    CfChallengeLogger.log('[CfRefresh] 暂停维护，保留现有 WebView');
  }

  /// 恢复：应用回前台后复用现有 WebView，只恢复计时器与 cookie 同步。
  void resume() {
    _isForeground = true;
    if (!_pausedByLifecycle && !_shouldBeRunning) return;
    _pausedByLifecycle = false;
    _shouldBeRunning = true;
    if (_isRunning && !_isDisposing) {
      final gen = _generation;
      CfChallengeLogger.log('[CfRefresh] 恢复，复用现有 WebView');
      _startTimers(gen, includeInitialTimeout: false);
      unawaited(_syncAndCheckCookies('lifecycle_resume', gen));
      return;
    }

    _generation++;
    _consecutiveFailures = 0;
    _cancelDelayedTimers();

    CfChallengeLogger.log('[CfRefresh] 恢复');
    if (_isDisposing) {
      CfChallengeLogger.log('[CfRefresh] resume 已排队，等待当前 WebView 完成销毁');
      return;
    }
    _startWebView();
  }

  /// 停止服务。返回的 Future 在真正需要"确保 WebView 已销毁完毕再继续"的
  /// 调用点（如 [CfChallengeService.showManualVerify] 起自己的验证 WebView
  /// 之前）应该 await；其余生命周期钩子等不关心时序的调用点可以不 await
  /// （fire-and-forget，跟之前行为一致）。
  ///
  /// 之前这里是同步方法内部 `unawaited(_disposeWebView(...))`：调用方拿不到
  /// 完成信号，紧接着立刻建自己的验证 WebView，两个 WebView 短暂共存，实测
  /// 会撞上 flutter_inappwebview_windows_plugin 的一处原生崩溃（0xc0000005）。
  Future<void> stop() async {
    _pausedByLifecycle = false;
    if (!_shouldBeRunning &&
        !_isRunning &&
        !_isDisposing &&
        _headlessWebView == null &&
        _webViewController == null &&
        _inFlightWebViewDisposes.isEmpty &&
        _inFlightWebViewRuns.isEmpty &&
        _uncleanedWebViews.isEmpty) {
      return;
    }

    if (_isDisposing && !_shouldBeRunning) {
      // 已有一次销毁在进行中：等待其及所有孤儿销毁彻底完成后再返回（如有失败向上抛出）。
      await _waitForAllInFlightCleanup(retryUncleaned: true);
      return;
    }

    _shouldBeRunning = false;
    _generation++;
    _consecutiveFailures = 0;
    _cancelDelayedTimers();

    Object? disposeError;
    StackTrace? disposeStackTrace;
    if (_isRunning ||
        _isDisposing ||
        _headlessWebView != null ||
        _webViewController != null) {
      try {
        await _disposeWebView(reason: 'stop');
      } catch (error, stackTrace) {
        disposeError = error;
        disposeStackTrace = stackTrace;
      }
    }
    // 若先前 pause()->run() 已进入孤儿销毁路径或存在上次失败残留实例，
    // 等待所有在途任务收尾并按需重试清理；任意清理失败时保留原始错误抛出，不伪装停止成功。
    try {
      await _waitForAllInFlightCleanup(retryUncleaned: disposeError == null);
    } catch (error, stackTrace) {
      disposeError ??= error;
      disposeStackTrace ??= stackTrace;
    }
    if (disposeError != null) {
      Error.throwWithStackTrace(disposeError, disposeStackTrace!);
    }
    CfChallengeLogger.log('[CfRefresh] 服务已停止');
  }

  /// 后台触发停止并记录销毁异常，供不等待销毁完成的调用方使用。
  ///
  /// 与 [stop] 的区别仅在于显式接管异步错误，避免 `unawaited(stop())` 在原生销毁失败时
  /// 将异常泄漏到 Zone；底层仍保留失败实例，等待后续 `await stop()` 或恢复流程重试清理。
  void stopInBackground({String reason = 'background'}) {
    unawaited(
      stop().catchError((Object e, StackTrace stackTrace) {
        CfChallengeLogger.log('[CfRefresh] 后台停止失败 ($reason): $e');
        debugPrint('[CfRefresh] 后台停止失败 ($reason): $e');
        debugPrintStack(
          label: '[CfRefresh] stopInBackground stack ($reason)',
          stackTrace: stackTrace,
        );
      }),
    );
  }

  // ---------------------------------------------------------------------------
  // WebView 管理
  // ---------------------------------------------------------------------------

  void _startWebView() {
    if (_isRunning || _isDisposing || !_shouldBeRunning || !_isForeground) {
      return;
    }

    final sitekey = _sitekey;
    if (sitekey == null || sitekey.isEmpty) {
      CfChallengeLogger.log('[CfRefresh] 无 sitekey，跳过启动');
      return;
    }

    final gen = _generation;
    unawaited(() async {
      // 若前代实例仍在销毁/启动收尾或上次清理失败，先等待并重试清理；
      // 未确认清理干净前绝不创建第二个实例，也不向 Zone 泄漏未捕获异常。
      try {
        await _waitForAllInFlightCleanup(retryUncleaned: true);
      } catch (e) {
        CfChallengeLogger.log('[CfRefresh] 前代 WebView 清理未完成，暂不创建新实例: $e');
        return;
      }
      if (gen != _generation ||
          _isDisposing ||
          _isRunning ||
          !_shouldBeRunning ||
          !_isForeground ||
          _uncleanedWebViews.isNotEmpty) {
        return;
      }

      final baseline = await _readClearanceSnapshot();
      if (gen != _generation ||
          _isDisposing ||
          _isRunning ||
          !_shouldBeRunning ||
          !_isForeground ||
          _uncleanedWebViews.isNotEmpty) {
        return;
      }

      if (baseline != null) {
        _rememberCookieSnapshot(baseline, markAdvanced: false);
        _lastWebViewCookieValue = baseline.value;
      } else {
        _lastCookieValue = null;
        _lastWebViewCookieValue = null;
        _lastCookieExpiresAt = null;
      }
      _runningStartedAt = DateTime.now();
      _lastTurnstileActivityAt = null;
      _lastCookieAdvanceAt = _runningStartedAt;
      await _createAndRunWebView(sitekey, gen);
    }());
  }

  Future<void> _createAndRunWebView(String sitekey, int gen) async {
    if (!_canStartGeneration(gen)) return;

    try {
      WebViewCookiePriming.instance.invalidate();
      await WebViewCookiePriming.instance.prime(AppConstants.baseUrl);
    } catch (e) {
      debugPrint('[CfRefresh] WebView cookie priming 失败，继续启动: $e');
      CfChallengeLogger.log('[CfRefresh] WebView cookie priming 失败，继续启动: $e');
    }
    if (!_canStartGeneration(gen)) return;

    if (_inFlightWebViewDisposes.isNotEmpty ||
        _inFlightWebViewRuns.isNotEmpty ||
        _uncleanedWebViews.isNotEmpty) {
      try {
        await _waitForAllInFlightCleanup(retryUncleaned: true);
      } catch (e) {
        CfChallengeLogger.log('[CfRefresh] 创建前等待旧 WebView 清理失败，取消本次启动: $e');
        return;
      }
      if (!_canStartGeneration(gen)) return;
    }

    final originLoadCompleter = Completer<void>();
    var renderGone = false;
    final html = _buildTurnstileHtml(sitekey);
    late final HeadlessInAppWebView webView;
    webView = HeadlessInAppWebView(
      webViewEnvironment: _isWindows
          ? WindowsWebViewEnvironmentService.instance.environment
          : null,
      initialSettings: WebViewSettings.headlessCf,
      initialUserScripts: WebViewSettings.initialScripts(),
      onReceivedServerTrustAuthRequest: (_, challenge) =>
          WebViewSettings.handleServerTrustAuthRequest(challenge),
      // 渲染进程退出后实例不可复用：停止定时器、清空控制器，按既有失败退避重建
      // （连续失败达上限后自动停止，避免弱机型反复崩死）。
      onRenderProcessGone: WebViewRenderGone.onGone(
        'cf_clearance_refresh',
        () {
          renderGone = true;
          if (!originLoadCompleter.isCompleted) {
            originLoadCompleter.complete();
          }
          if (!_isActiveWebView(gen, webView)) return;
          _cancelRuntimeTimers();
          _webViewController = null;
          _recordFailure('render_process_gone', gen: gen, restart: true);
        },
      ),
      onWebViewCreated: (controller) {
        if (!_isActiveWebView(gen, webView)) {
          CfChallengeLogger.log(
            '[CfRefresh] 忽略过期 WebView 创建回调: gen=$gen current=$_generation',
          );
          return;
        }
        _webViewController = controller;
        WebViewSettings.applyWindowsHeadlessMemoryTarget(controller);
        WebViewSettings.registerJsErrorReporter(controller);
        _registerJavaScriptHandlers(controller, gen);
      },
      onLoadStop: (_, url) {
        if (!originLoadCompleter.isCompleted) {
          originLoadCompleter.complete();
        }
        if (_isActiveWebView(gen, webView)) {
          _lastSignalAt = DateTime.now();
          unawaited(_syncAndCheckCookies('load_stop', gen));
          debugPrint('[CfRefresh] WebView load stop: $url');
        }
      },
      onReceivedError: (_, request, error) {
        debugPrint(
          '[CfRefresh] WebView 错误: url=${request.url}, ${error.description}',
        );
      },
    );

    _headlessWebView = webView;
    _isRunning = true;

    try {
      CfChallengeLogger.log('[CfRefresh] 启动 Turnstile WebView');
      // WebView 创建/加载在平台主线程执行重活,与掉帧时间轴对齐归因
      FrameJankMonitor.logEvent('WEBVIEW', 'CfRefresh run() 开始');

      final runFuture = webView.run();
      // 供 _disposeSingleWebView / stop() 等待启动收尾，异常仍由下方 `await runFuture` 处理。
      final settledRunFuture = runFuture.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      _inFlightWebViewRuns[webView] = settledRunFuture;
      try {
        await runFuture;
      } finally {
        if (identical(_inFlightWebViewRuns[webView], settledRunFuture)) {
          _inFlightWebViewRuns.remove(webView);
        }
      }
      FrameJankMonitor.logEvent('WEBVIEW', 'CfRefresh run() 完成');
      // 五端 HeadlessInAppWebView.dispose() 在 run() 返回前（!_running）会静默 no-op；
      // 若在 run() 期间发生 stop()/restart/pause()，此处必须主动销毁已创建的原生实例，
      // 防止刚启动完成的 Headless WebView 永久孤儿化。
      if (!_isActiveWebView(gen, webView)) {
        await _disposeOrphanedWebView(webView, reason: 'stale_after_run');
        return;
      }

      final controller = webView.webViewController;
      if (controller == null) {
        throw StateError('Headless WebView controller is null');
      }

      _baselineCaptured = false;
      final baseline = await _readKnownWebViewBaseline(
        controller,
        incumbentCookieValue: _lastCookieValue,
      );
      if (!_isActiveWebView(gen, webView)) {
        await _disposeOrphanedWebView(webView, reason: 'stale_after_baseline');
        return;
      }
      _knownWebViewValues = baseline.knownValues;
      _baselineCaptured = baseline.captured;

      if (_isWindows) {
        await controller.loadUrl(
          urlRequest: URLRequest(url: WebUri(_windowsBootstrapUrl)),
        );
        if (!_isActiveWebView(gen, webView)) {
          await _disposeOrphanedWebView(
            webView,
            reason: 'stale_after_bootstrap_load',
          );
          return;
        }
        try {
          await originLoadCompleter.future.timeout(const Duration(seconds: 8));
        } on TimeoutException {
          debugPrint('[CfRefresh] Windows origin bootstrap load timeout');
        }
        if (!_isActiveWebView(gen, webView)) {
          await _disposeOrphanedWebView(
            webView,
            reason: 'stale_after_bootstrap_wait',
          );
          return;
        }
        await _writeTurnstileHtml(controller, html);
      } else {
        await controller.loadData(
          data: html,
          baseUrl: WebUri(AppConstants.baseUrl),
          mimeType: 'text/html',
          encoding: 'utf-8',
        );
      }

      if (!_isActiveWebView(gen, webView)) {
        await _disposeOrphanedWebView(webView, reason: 'stale_after_load');
        return;
      }
      if (renderGone) return;
      _startTimers(gen);
    } catch (e, stackTrace) {
      debugPrint('[CfRefresh] WebView 启动失败: $e');
      debugPrintStack(label: '[CfRefresh] start stack', stackTrace: stackTrace);
      CfChallengeLogger.log('[CfRefresh] WebView 启动失败: $e');
      await _disposeOrphanedWebView(webView, reason: 'start_failed');
      if (!renderGone && gen == _generation && _shouldBeRunning) {
        _recordFailure('start_failed', gen: gen, restart: true);
      }
    }
  }

  void _registerJavaScriptHandlers(InAppWebViewController controller, int gen) {
    controller.addJavaScriptHandler(
      handlerName: 'onCfRefreshSignal',
      callback: (args) {
        if (!_canHandleGeneration(gen)) return null;
        _handleRefreshSignal(args, gen);
        return null;
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'onTurnstileToken',
      callback: (args) {
        if (!_canHandleGeneration(gen)) return null;
        final now = DateTime.now();
        _lastSignalAt = now;
        _lastTurnstileActivityAt = now;
        _cancelInitialTimer();
        _consecutiveFailures = 0;
        _staleReloads = 0;
        final tokenLength = _readInt(args, 'length');
        CfChallengeLogger.log(
          '[CfRefresh] Turnstile token 回调 len=$tokenLength',
        );
        unawaited(_syncAndCheckCookies('turnstile_token', gen));
        return null;
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'onTurnstileExpired',
      callback: (_) {
        if (!_canHandleGeneration(gen)) return null;
        _lastSignalAt = DateTime.now();
        CfChallengeLogger.log('[CfRefresh] Turnstile token 已过期，等待自动刷新');
        unawaited(_syncAndCheckCookies('turnstile_expired', gen));
        return null;
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'onTurnstileError',
      callback: (args) {
        if (!_canHandleGeneration(gen)) return null;
        _lastSignalAt = DateTime.now();
        final error = args.isNotEmpty ? args.first?.toString() : 'unknown';
        CfChallengeLogger.log('[CfRefresh] Turnstile 错误: $error');
        unawaited(_syncAndCheckCookies('turnstile_error', gen));
        _recordFailure('turnstile_error:$error', gen: gen, restart: true);
        return null;
      },
    );
  }

  void _handleRefreshSignal(List<dynamic> args, int gen) {
    final data = _readMap(args);
    final type = data['type']?.toString() ?? 'unknown';
    _lastSignalAt = DateTime.now();

    if (type == 'api_ready' || type.endsWith(':start')) {
      _cancelInitialTimer();
    }
  }

  Future<void> _writeTurnstileHtml(
    InAppWebViewController controller,
    String html,
  ) async {
    final encodedHtml = jsonEncode(html);
    await controller.evaluateJavascript(
      source:
          '''
document.open();
document.write($encodedHtml);
document.close();
''',
    );
  }

  /// stale_refresh 的轻量恢复:**原地重载** Turnstile 页面,不销毁重建
  /// WebView 实例。
  ///
  /// 旧路径(dispose → priming 逐 cookie 三段式 → HeadlessInAppWebView.run
  /// → loadData)每一步都是平台主线程的重活,滚动中撞上 = vsyncOverhead
  /// 型掉帧(诊断实测 ov 50~97ms)。重载只有一次 loadData/loadUrl 调用,
  /// 平台线程占用降一个量级;cookie 环境未变,无需重新 priming。
  ///
  /// 连续多次重载仍无 cookie 更新(说明不是页面卡死而是环境问题)才
  /// 退回完全重建,由 [_recordFailure] 的既有退避逻辑接管。
  static const int _maxReloadsBeforeRestart = 2;
  int _staleReloads = 0;

  Future<void> _reloadTurnstile(String reason, {required int gen}) async {
    if (!_canHandleGeneration(gen)) return;
    final webView = _headlessWebView;
    final controller = _webViewController;
    final sitekey = _sitekey;
    if (webView == null ||
        controller == null ||
        sitekey == null ||
        sitekey.isEmpty) {
      _scheduleRestart(reason, gen: gen);
      return;
    }
    if (_staleReloads >= _maxReloadsBeforeRestart) {
      CfChallengeLogger.log('[CfRefresh] 原地重载 $_staleReloads 次仍无更新,退回完全重建');
      _staleReloads = 0;
      _scheduleRestart(reason, gen: gen);
      return;
    }
    _staleReloads++;
    FrameJankMonitor.logEvent('WEBVIEW', 'CfRefresh reload($reason)');

    try {
      _baselineCaptured = false;
      final baseline = await _readKnownWebViewBaseline(
        controller,
        incumbentCookieValue: _lastCookieValue,
      );
      if (!_isActiveWebView(gen, webView)) return;
      _knownWebViewValues = baseline.knownValues;
      _baselineCaptured = baseline.captured;

      final html = _buildTurnstileHtml(sitekey);
      if (_isWindows) {
        await _writeTurnstileHtml(controller, html);
      } else {
        await controller.loadData(
          data: html,
          baseUrl: WebUri(AppConstants.baseUrl),
          mimeType: 'text/html',
          encoding: 'utf-8',
        );
      }
      if (!_isActiveWebView(gen, webView)) return;
      // 重载视为一次活动,把 stale 窗口锚点前移,避免下个 health tick
      // 立即再次触发
      _lastCookieAdvanceAt = DateTime.now();
    } catch (e) {
      CfChallengeLogger.log('[CfRefresh] 原地重载失败,退回完全重建: $e');
      _staleReloads = 0;
      _scheduleRestart(reason, gen: gen);
    }
  }

  void _removeJavaScriptHandlers(InAppWebViewController controller) {
    controller.removeJavaScriptHandler(handlerName: 'onCfRefreshSignal');
    controller.removeJavaScriptHandler(handlerName: 'onTurnstileToken');
    controller.removeJavaScriptHandler(handlerName: 'onTurnstileExpired');
    controller.removeJavaScriptHandler(handlerName: 'onTurnstileError');
  }

  /// 回滚未进入 running 态的 [HeadlessInAppWebView]：
  ///
  /// 五端 `flutter_inappwebview` 均在 `run()` 内部先 `_init()` 创建 controller 并向
  /// `BinaryMessenger` 注册 headless 与 controller 两条 `MethodChannel` 处理器，再
  /// `invokeMethod('run')`。当平台 `run` 抛错时 `_running` 仍为 `false`，插件自身的
  /// `webView.dispose()` 会直接跳过，此处显式清理 controller 并解绑平台通道处理器，
  /// 防止旧实例随通道回调永久滞留内存。
  void _rollbackUnstartedWebView(
    HeadlessInAppWebView webView, {
    required String reason,
  }) {
    try {
      final controller = webView.webViewController;
      if (controller != null) {
        _removeJavaScriptHandlers(controller);
        controller.dispose();
      }
    } catch (e) {
      CfChallengeLogger.log(
        '[CfRefresh] 回滚未启动 WebView controller 异常 ($reason): $e',
      );
    }

    final id = webView.id;
    if (id.isNotEmpty) {
      try {
        MethodChannel(
          'com.pichillilorenzo/flutter_headless_inappwebview_$id',
        ).setMethodCallHandler(null);
        MethodChannel(
          'com.pichillilorenzo/flutter_inappwebview_$id',
        ).setMethodCallHandler(null);
      } catch (e) {
        CfChallengeLogger.log(
          '[CfRefresh] 解绑未启动 WebView 通道处理器异常 ($reason): $e',
        );
      }
    }
  }

  /// 对单个 [HeadlessInAppWebView] 执行按引用去重的单飞销毁或未启动回滚。
  ///
  /// 若该实例仍在 `run()` 启动中，会先等待其启动收尾，再按最终运行态执行
  /// `webView.dispose()` 或 `_rollbackUnstartedWebView()`，保证 `await stop()`
  /// 返回前旧实例已彻底收尾且绝不二次 dispose。
  Future<void> _disposeSingleWebView(
    HeadlessInAppWebView webView, {
    required String reason,
  }) {
    final existing = _inFlightWebViewDisposes[webView];
    if (existing != null) return existing;
    if (_cleanedUpWebViews[webView] == true) return Future.value();

    final future = () async {
      final pendingRun = _inFlightWebViewRuns[webView];
      if (pendingRun != null) {
        await pendingRun;
      }

      if (webView.isRunning()) {
        try {
          final controller = webView.webViewController;
          if (controller != null) {
            _removeJavaScriptHandlers(controller);
          }
        } catch (e) {
          CfChallengeLogger.log('[CfRefresh] 移除 JS handlers 异常 ($reason): $e');
        }
        try {
          await webView.dispose();
        } catch (e) {
          // 原生销毁失败时不得标记为已清理，保留到 _uncleanedWebViews 供后续重试并上抛异常。
          _uncleanedWebViews.add(webView);
          CfChallengeLogger.log('[CfRefresh] WebView dispose 异常 ($reason): $e');
          rethrow;
        }
      } else {
        _rollbackUnstartedWebView(webView, reason: reason);
      }
      _uncleanedWebViews.remove(webView);
      _cleanedUpWebViews[webView] = true;
    }();
    _inFlightWebViewDisposes[webView] = future;
    // 在同一个微任务中直接移除登记表并吸收错误，既不向 Zone 泄漏未捕获异常，
    // 也保留返回给调用方的 future 的原始错误语义。
    void clearInFlightDispose() {
      if (identical(_inFlightWebViewDisposes[webView], future)) {
        _inFlightWebViewDisposes.remove(webView);
      }
    }

    unawaited(
      future.then<void>(
        (_) => clearInFlightDispose(),
        onError: (Object _, StackTrace _) => clearInFlightDispose(),
      ),
    );
    return future;
  }

  /// 等待所有在途销毁与启动收尾 Future 全部 settle；必要时对未确认清理的实例重试销毁。
  ///
  /// 绝不中途抛弃仍在途的其余 Future；若任意清理失败或最终仍有未清理实例，
  /// 向上抛出错误，确保 `stop()` 不伪装成功、启动入口不建第二个实例。
  Future<void> _waitForAllInFlightCleanup({bool retryUncleaned = false}) async {
    Object? firstError;
    StackTrace? firstStackTrace;

    Future<void> settleAll(List<Future<void>> futures) async {
      await Future.wait(
        futures.map(
          (future) => future.then<void>(
            (_) {},
            onError: (Object error, StackTrace stackTrace) {
              if (firstError == null) {
                firstError = error;
                firstStackTrace = stackTrace;
              }
            },
          ),
        ),
      );
    }

    while (true) {
      final pending = <Future<void>>[
        ?_disposingFuture,
        ..._inFlightWebViewDisposes.values,
        ..._inFlightWebViewRuns.values,
      ];
      if (pending.isEmpty) break;
      await settleAll(pending);
    }

    if (retryUncleaned && firstError == null && _uncleanedWebViews.isNotEmpty) {
      final snapshot = _uncleanedWebViews.toList(growable: false);
      for (final webView in snapshot) {
        try {
          await _disposeSingleWebView(webView, reason: 'retry_cleanup');
        } catch (error, stackTrace) {
          firstError ??= error;
          firstStackTrace ??= stackTrace;
        }
      }
      while (true) {
        final pending = <Future<void>>[
          ?_disposingFuture,
          ..._inFlightWebViewDisposes.values,
          ..._inFlightWebViewRuns.values,
        ];
        if (pending.isEmpty) break;
        await settleAll(pending);
      }
    }

    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }
    if (_uncleanedWebViews.isNotEmpty) {
      throw StateError(
        '存在 ${_uncleanedWebViews.length} 个未确认销毁的 Headless WebView',
      );
    }
  }

  /// 销毁因代际失效、切后台或启动失败而早退的 WebView 实例。
  ///
  /// 仅当 `_headlessWebView` 仍指向当前 [webView] 时才清空服务运行态引用，
  /// 防止旧代际早退误杀已经接管的新代际实例；同时确保该半成品 [webView] 一定被释放。
  Future<void> _disposeOrphanedWebView(
    HeadlessInAppWebView webView, {
    required String reason,
  }) async {
    if (identical(_headlessWebView, webView)) {
      _isRunning = false;
      _headlessWebView = null;
      _webViewController = null;
      _baselineCaptured = false;
      _cancelRuntimeTimers();
    }
    try {
      await _disposeSingleWebView(webView, reason: reason);
    } catch (e) {
      // 失败已保留在 _inFlightWebViewDisposes[webView] 与 _uncleanedWebViews 供
      // stop() / 下次启动重试处理；此处捕获避免后台启动任务向 Zone 泄漏未捕获异常。
      CfChallengeLogger.log('[CfRefresh] 孤儿 WebView 销毁失败 ($reason): $e');
    }
  }

  Future<void> _disposeWebView({required String reason}) {
    if (_isDisposing) {
      CfChallengeLogger.log('[CfRefresh] 忽略重复 dispose 请求: $reason');
      return _disposingFuture ?? Future.value();
    }
    final future = _disposeWebViewImpl(reason);
    _disposingFuture = future;
    void clearDisposingFuture() {
      if (identical(_disposingFuture, future)) _disposingFuture = null;
    }

    unawaited(
      future.then<void>(
        (_) => clearDisposingFuture(),
        onError: (Object _, StackTrace _) => clearDisposingFuture(),
      ),
    );
    return future;
  }

  Future<void> _disposeWebViewImpl(String reason) async {
    _isDisposing = true;
    _isRunning = false;
    _isSyncingCookies = false;
    _baselineCaptured = false;
    _cancelRuntimeTimers();

    final wv = _headlessWebView;
    final controller = _webViewController;
    _headlessWebView = null;
    _webViewController = null;

    CfChallengeLogger.log(
      '[CfRefresh] disposing begin: reason=$reason, gen=$_generation',
    );

    try {
      if (controller != null) {
        _removeJavaScriptHandlers(controller);
      }
    } catch (e) {
      CfChallengeLogger.log('[CfRefresh] 移除 JS handlers 异常: $e');
    }

    try {
      if (controller != null || wv != null) {
        await Future.delayed(_disposeGracePeriod);
      }
      if (wv != null) {
        await _disposeSingleWebView(wv, reason: reason);
      }
    } finally {
      _isDisposing = false;
    }
    FrameJankMonitor.logEvent('WEBVIEW', 'CfRefresh dispose: $reason');

    CfChallengeLogger.log(
      '[CfRefresh] disposing end: reason=$reason, shouldRun=$_shouldBeRunning',
    );

    if (_shouldBeRunning && !_isRunning && _isForeground) {
      CfChallengeLogger.log('[CfRefresh] dispose 后按期望状态重启 WebView');
      _startWebView();
    }
  }

  // ---------------------------------------------------------------------------
  // Cookie 同步与健康检查
  // ---------------------------------------------------------------------------

  void _startTimers(int gen, {bool includeInitialTimeout = true}) {
    _cancelRuntimeTimers();

    if (includeInitialTimeout) {
      _initialTimer = Timer(_initialTimeout, () {
        if (!_canHandleGeneration(gen)) return;
        CfChallengeLogger.log('[CfRefresh] Turnstile 初始运行超时，准备重建');
        unawaited(_syncAndCheckCookies('initial_timeout', gen));
        _recordFailure('initial_timeout', gen: gen, restart: true);
      });
    }

    _cookiePollTimer = Timer.periodic(_cookiePollInterval, (_) {
      if (!_canHandleGeneration(gen)) {
        _cookiePollTimer?.cancel();
        return;
      }
      // 滚动中让路:cookie 同步是一趟平台主线程 IPC,与 vsync 分发
      // 同线程;这是兜底轮询,顺延一轮无影响
      if (ScrollBusySignal.isBusy) return;
      unawaited(_syncAndCheckCookies('poll', gen));
    });

    _healthTimer = Timer.periodic(_healthCheckInterval, (_) async {
      if (!_canHandleGeneration(gen)) {
        _healthTimer?.cancel();
        return;
      }
      // 滚动中让路(同 poll:stale 判定顺延一轮无影响)
      if (ScrollBusySignal.isBusy) return;
      // 平时不做 WebView cookie 同步(那是一趟平台主线程 IPC,主路径
      // 已由 JS 信号事件驱动 + 2min 兜底轮询覆盖);只在逼近 stale 窗口
      // 时同步一次拿最新状态,确认真 stale 才重载。
      final anchor = _latestActivityAnchor();
      if (anchor == null) return;
      var idle = DateTime.now().difference(anchor);
      if (idle < _staleRefreshWindow) return;

      await _syncAndCheckCookies('health', gen);
      if (!_canHandleGeneration(gen)) return;

      final freshAnchor = _latestActivityAnchor();
      if (freshAnchor == null) return;
      idle = DateTime.now().difference(freshAnchor);
      if (idle >= _staleRefreshWindow) {
        final lastSignalAgo = _lastSignalAt == null
            ? 'never'
            : '${DateTime.now().difference(_lastSignalAt!).inSeconds}s';
        CfChallengeLogger.log(
          '[CfRefresh] 长时间未观察到 Turnstile 活动或 cf_clearance 更新，原地重载 '
          '(idle=${idle.inSeconds}s, lastSignalAgo=$lastSignalAgo)',
        );
        unawaited(_reloadTurnstile('stale_refresh', gen: gen));
      }
    });

    // 滚动窗口内把 headless WebView 挂起(Android onPause:暂停 JS 定时
    // 器与渲染,不销毁实例):Turnstile 是活网页,常驻 JS 把平台主线程
    // 烧到 60%+ 单核(生产 CPU 采样),而 vsync 分发/触摸事件与其同
    // 线程。滚动繁忙即挂起、静默 ~1s 后恢复,JS 信号与刷新逻辑 resume
    // 后自然补上。初始 Turnstile 运行期(_initialTimer 未清)只恢复不
    // 挂起,避免把首次验证拖到超时误判重建。
    if (io.Platform.isAndroid) {
      _scrollPauseTicker = Timer.periodic(
        const Duration(milliseconds: 500),
        (_) {
          if (!_canHandleGeneration(gen)) {
            _scrollPauseTicker?.cancel();
            return;
          }
          unawaited(_updateScrollPause());
        },
      );
    }
  }

  /// 滚动繁忙 ↔ 静默的 WebView 挂起切换(仅 Android,由
  /// [_scrollPauseTicker] 驱动)。pause/resume 是单实例 onPause/onResume,
  /// 一次轻量平台调用;失败时复位标记,避免卡死在挂起态。
  Future<void> _updateScrollPause() async {
    final controller = _webViewController;
    if (controller == null) return;
    final wantPause = ScrollBusySignal.isBusy && _initialTimer == null;
    if (wantPause == _webViewPausedForScroll) return;
    try {
      if (wantPause) {
        _webViewPausedForScroll = true;
        await controller.pause();
      } else {
        _webViewPausedForScroll = false;
        await controller.resume();
      }
    } catch (e) {
      _webViewPausedForScroll = false;
      CfChallengeLogger.log('[CfRefresh] 滚动挂起/恢复失败: $e');
    }
  }

  /// 纯读取指定 [controller] 的 cf_clearance 基线快照，不直接修改共享字段。
  ///
  /// 调用方须在 `await` 返回并确认当前代际与实例仍有效后再提交共享状态，
  /// 防止旧 WebView 的基线读取晚返回覆盖新实例基线。
  Future<({Set<String> knownValues, bool captured})> _readKnownWebViewBaseline(
    InAppWebViewController controller, {
    required String? incumbentCookieValue,
  }) async {
    final known = <String>{
      if (incumbentCookieValue != null && incumbentCookieValue.isNotEmpty)
        CookieValueCodec.decode(incumbentCookieValue),
    };
    try {
      final existing = await BoundarySyncService.instance
          .readCookieValuesFromWebView(
            name: _cookieName,
            currentUrl: AppConstants.baseUrl,
            controller: controller,
          );
      for (final value in existing) {
        if (value.isNotEmpty) {
          known.add(CookieValueCodec.decode(value));
        }
      }
      return (knownValues: known, captured: true);
    } catch (e) {
      CfChallengeLogger.log(
        '[CfRefresh] 记录基线 WebView cf_clearance 失败，本代禁用新票晋升: $e',
      );
      return (knownValues: known, captured: false);
    }
  }

  /// 从当前 WebView 快照中识别本轮 Turnstile 现场新铸造的唯一 cf_clearance。
  /// 仅返回不在 [_knownWebViewValues] 中的差集，且仅当差集唯一时才视为可立即晋升。
  @visibleForTesting
  static String? pickFreshlyMintedClearance({
    required Set<String> knownValues,
    required Set<String> currentWebViewValues,
  }) {
    final fresh = <String>[];
    final seenNormalized = <String>{};
    for (final raw in currentWebViewValues) {
      if (raw.isEmpty) continue;
      final normalized = CookieValueCodec.decode(raw);
      if (knownValues.contains(normalized)) continue;
      if (seenNormalized.add(normalized)) {
        fresh.add(raw);
      }
    }
    return fresh.length == 1 ? fresh.single : null;
  }

  Future<bool> _syncAndCheckCookies(String reason, int gen) async {
    if (!_canHandleGeneration(gen) || _isSyncingCookies) return false;
    final controller = _webViewController;
    if (controller == null) return false;

    _isSyncingCookies = true;
    try {
      String? freshlyMinted;
      final canPromoteFreshMint =
          _baselineCaptured &&
          (reason == 'turnstile_token' ||
              (reason == 'poll' && _lastTurnstileActivityAt != null));
      if (canPromoteFreshMint &&
          !await CfClearanceAuthority.instance
              .isIncumbentChallengeProtected()) {
        if (!_canHandleGeneration(gen)) return false;
        try {
          final currentWebViewValues = await BoundarySyncService.instance
              .readCookieValuesFromWebView(
                name: _cookieName,
                currentUrl: AppConstants.baseUrl,
                controller: controller,
              );
          if (!_canHandleGeneration(gen)) return false;
          freshlyMinted = pickFreshlyMintedClearance(
            knownValues: _knownWebViewValues,
            currentWebViewValues: currentWebViewValues,
          );
        } catch (e) {
          if (reason != 'poll') {
            CfChallengeLogger.log(
              '[CfRefresh] 读取 Turnstile 新铸 cf_clearance 失败，回退常规同步: $e',
            );
          }
        }
      }

      await BoundarySyncService.instance.syncFromWebView(
        currentUrl: AppConstants.baseUrl,
        controller: controller,
        cookieNames: const {_cookieName},
        trusted: true,
        acceptValues: freshlyMinted == null
            ? null
            : {_cookieName: freshlyMinted},
      );

      if (!_canHandleGeneration(gen)) return false;
      if (freshlyMinted != null) {
        _knownWebViewValues = {
          ..._knownWebViewValues,
          CookieValueCodec.decode(freshlyMinted),
        };
      }
      final snapshot = await _readClearanceSnapshot();
      var advanced = false;
      if (snapshot != null) {
        advanced = _isCookieAdvanced(snapshot);
        _rememberCookieSnapshot(snapshot, markAdvanced: advanced);
        if (advanced) {
          _lastWebViewCookieValue = snapshot.value;
          _knownWebViewValues = {
            ..._knownWebViewValues,
            CookieValueCodec.decode(snapshot.value),
          };
        }
      }

      // jar 在位值健康时 CfClearanceAuthority 会跳过异值覆盖，不能把这误判
      // 成 Turnstile 停摆：顺带核对 WebView 侧是否已经铸出新值。
      var webViewAdvanced = false;
      if (!advanced) {
        try {
          final webViewValues = await BoundarySyncService.instance
              .readCookieValuesFromWebView(
                name: _cookieName,
                currentUrl: AppConstants.baseUrl,
                controller: controller,
              );
          if (!_canHandleGeneration(gen)) return false;
          if (webViewValues.isNotEmpty) {
            final latestWebView = webViewValues.first;
            if (_lastWebViewCookieValue == null ||
                !webViewValues.contains(_lastWebViewCookieValue)) {
              _lastWebViewCookieValue = latestWebView;
              _lastCookieAdvanceAt = DateTime.now();
              webViewAdvanced = true;
            }
          }
        } catch (e) {
          if (reason != 'poll' && reason != 'health') {
            CfChallengeLogger.log(
              '[CfRefresh] 读取 WebView cf_clearance 活跃状态失败: $e',
            );
          }
        }
      }

      if (snapshot == null && !webViewAdvanced) {
        if (reason != 'poll' && reason != 'health') {
          CfChallengeLogger.log('[CfRefresh] 同步后未找到 cf_clearance: $reason');
        }
        return false;
      }

      if (advanced || webViewAdvanced) {
        _cancelInitialTimer();
        _consecutiveFailures = 0;
        _staleReloads = 0;
        CfChallengeLogger.log(
          advanced
              ? '[CfRefresh] cf_clearance 已更新: reason=$reason '
                    'expires=${snapshot?.expiresAt?.toIso8601String() ?? '-'}'
              : '[CfRefresh] WebView 侧 cf_clearance 已更新（jar 在位值保持）: '
                    'reason=$reason',
        );
      } else if (reason != 'poll' && reason != 'health') {
        CfChallengeLogger.log(
          '[CfRefresh] cf_clearance 未变化: reason=$reason '
          'expires=${snapshot?.expiresAt?.toIso8601String() ?? '-'}',
        );
      }
      return advanced || webViewAdvanced;
    } catch (e) {
      if (reason != 'poll' && reason != 'health') {
        CfChallengeLogger.log('[CfRefresh] cookie 同步失败: reason=$reason $e');
      }
      return false;
    } finally {
      _isSyncingCookies = false;
    }
  }

  Future<_ClearanceSnapshot?> _readClearanceSnapshot() async {
    final cookie = await CookieJarService().getCanonicalCookie(_cookieName);
    if (cookie == null || cookie.value.isEmpty) return null;
    if (!CookieJarService.matchesAppHost(cookie.domain)) return null;
    final expiresAt = cookie.expiresAt?.toLocal();
    if (expiresAt != null && !expiresAt.isAfter(DateTime.now())) {
      return null;
    }
    return _ClearanceSnapshot(
      value: cookie.value,
      expiresAt: expiresAt,
      domain: cookie.domain,
    );
  }

  DateTime? _latestActivityAnchor() {
    DateTime? latest = _runningStartedAt;
    for (final candidate in [_lastCookieAdvanceAt, _lastTurnstileActivityAt]) {
      if (candidate == null) continue;
      if (latest == null || candidate.isAfter(latest)) {
        latest = candidate;
      }
    }
    return latest;
  }

  /// 是否应视作 Turnstile 活跃推进：从无到有铸出首枚，或值/有效期推进。
  @visibleForTesting
  static bool isClearanceSnapshotAdvanced({
    required String? previousValue,
    required DateTime? previousExpires,
    required String currentValue,
    required DateTime? currentExpires,
  }) {
    if (currentValue.isEmpty) return false;
    if (previousValue == null || currentValue != previousValue) {
      return true;
    }
    if (previousExpires != null &&
        currentExpires != null &&
        currentExpires.isAfter(
          previousExpires.add(const Duration(seconds: 30)),
        )) {
      return true;
    }
    if (previousExpires == null && currentExpires != null) {
      return true;
    }
    return false;
  }

  bool _isCookieAdvanced(_ClearanceSnapshot snapshot) =>
      isClearanceSnapshotAdvanced(
        previousValue: _lastCookieValue,
        previousExpires: _lastCookieExpiresAt,
        currentValue: snapshot.value,
        currentExpires: snapshot.expiresAt,
      );

  /// 仅测试用：判断是否处于运行态或期望运行态。
  @visibleForTesting
  bool get isRunningForTest => _isRunning;

  @visibleForTesting
  bool get shouldBeRunningForTest => _shouldBeRunning;

  @visibleForTesting
  DateTime? get latestActivityAnchorForTest => _latestActivityAnchor();

  @visibleForTesting
  Set<String> get knownWebViewValuesForTest =>
      Set.unmodifiable(_knownWebViewValues);

  @visibleForTesting
  bool get baselineCapturedForTest => _baselineCaptured;

  @visibleForTesting
  Future<void> resetForTest() async {
    try {
      await stop();
    } finally {
      _uncleanedWebViews.clear();
    }
    debugIsWindowsOverride = null;
    _sitekey = null;
    _isForeground = true;
    _lastCookieValue = null;
    _lastWebViewCookieValue = null;
    _knownWebViewValues = const {};
    _baselineCaptured = false;
    _lastCookieExpiresAt = null;
    _runningStartedAt = null;
    _lastSignalAt = null;
    _lastTurnstileActivityAt = null;
    _lastCookieAdvanceAt = null;
    _staleReloads = 0;
  }

  void _rememberCookieSnapshot(
    _ClearanceSnapshot snapshot, {
    required bool markAdvanced,
  }) {
    _lastCookieValue = snapshot.value;
    _lastCookieExpiresAt = snapshot.expiresAt;
    if (markAdvanced) {
      _lastCookieAdvanceAt = DateTime.now();
    }
  }

  void _recordFailure(
    String reason, {
    required int gen,
    required bool restart,
  }) {
    if (gen != _generation || !_shouldBeRunning) return;

    _consecutiveFailures++;
    if (_consecutiveFailures >= _maxConsecutiveFailures) {
      CfChallengeLogger.log(
        '[CfRefresh] 连续失败 $_consecutiveFailures 次，停止自动续期: $reason',
      );
      _scheduleStop(reason, gen: gen);
      return;
    }

    if (restart) {
      _scheduleRestart(reason, gen: gen);
    }
  }

  // ---------------------------------------------------------------------------
  // 调度工具
  // ---------------------------------------------------------------------------

  bool _canStartGeneration(int gen) {
    return gen == _generation &&
        !_isRunning &&
        !_isDisposing &&
        _shouldBeRunning &&
        _isForeground &&
        _uncleanedWebViews.isEmpty;
  }

  bool _canHandleGeneration(int gen) {
    return gen == _generation && _isRunning && !_isDisposing && _isForeground;
  }

  bool _isActiveWebView(int gen, HeadlessInAppWebView webView) {
    return _canHandleGeneration(gen) && identical(_headlessWebView, webView);
  }

  void _scheduleRestart(String reason, {required int gen}) {
    _delayedRestartTimer?.cancel();
    _delayedRestartTimer = Timer(_restartDelay, () {
      if (gen != _generation ||
          !_shouldBeRunning ||
          _isDisposing ||
          !_isForeground) {
        CfChallengeLogger.log(
          '[CfRefresh] 取消延迟 restart: reason=$reason, gen=$gen '
          'current=$_generation running=$_isRunning disposing=$_isDisposing',
        );
        return;
      }
      CfChallengeLogger.log('[CfRefresh] 执行延迟 restart: $reason');
      if (_isRunning) {
        _generation++;
        unawaited(
          _disposeWebView(reason: 'restart:$reason').catchError((Object e) {
            CfChallengeLogger.log('[CfRefresh] 延迟 restart 销毁失败: $e');
          }),
        );
      } else {
        _startWebView();
      }
    });
  }

  void _scheduleStop(String reason, {required int gen}) {
    _delayedStopTimer?.cancel();
    _delayedStopTimer = Timer(_disposeGracePeriod, () {
      if (gen != _generation || _isDisposing || !_isRunning) {
        CfChallengeLogger.log(
          '[CfRefresh] 取消延迟 stop: reason=$reason, gen=$gen '
          'current=$_generation running=$_isRunning disposing=$_isDisposing',
        );
        return;
      }
      CfChallengeLogger.log('[CfRefresh] 执行延迟 stop: $reason');
      unawaited(
        stop().catchError((Object e) {
          CfChallengeLogger.log('[CfRefresh] 延迟 stop 失败: $e');
        }),
      );
    });
  }

  void _cancelInitialTimer() {
    _initialTimer?.cancel();
    _initialTimer = null;
  }

  void _cancelRuntimeTimers() {
    _initialTimer?.cancel();
    _initialTimer = null;
    _cookiePollTimer?.cancel();
    _cookiePollTimer = null;
    _healthTimer?.cancel();
    _healthTimer = null;
    _scrollPauseTicker?.cancel();
    _scrollPauseTicker = null;
    // 旧实例的挂起态随销毁消失;新实例从 resumed 起步
    _webViewPausedForScroll = false;
  }

  void _cancelDelayedTimers() {
    _delayedRestartTimer?.cancel();
    _delayedRestartTimer = null;
    _delayedStopTimer?.cancel();
    _delayedStopTimer = null;
  }

  Map<String, dynamic> _readMap(List<dynamic> args) {
    if (args.isEmpty || args.first is! Map) return const {};
    return Map<String, dynamic>.from(args.first as Map);
  }

  int _readInt(List<dynamic> args, String key) {
    final value = _readMap(args)[key];
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  String get _windowsBootstrapUrl => '${AppConstants.baseUrl}/robots.txt';

  // ---------------------------------------------------------------------------
  // HTML 模板
  // ---------------------------------------------------------------------------

  String _buildTurnstileHtml(String sitekey) {
    final encodedSitekey = jsonEncode(sitekey);
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <style>
    html, body {
      margin: 0;
      padding: 0;
      width: 320px;
      min-height: 100px;
      background: transparent;
      overflow: hidden;
    }
    #turnstile-container {
      width: 300px;
      min-height: 65px;
    }
  </style>
  <script>
    (function() {
      if (window.__fluxdoCfRefreshInstalled) return;
      window.__fluxdoCfRefreshInstalled = true;

      function call(name, payload) {
        try {
          window.flutter_inappwebview.callHandler(name, payload || {});
        } catch (_) {}
      }

      function signal(type, detail) {
        detail = detail || {};
        detail.type = type;
        detail.href = location.href;
        detail.ts = Date.now();
        call('onCfRefreshSignal', detail);
      }

      window.__fluxdoTurnstileReady = function() {
        signal('api_ready');
        try {
          if (!window.turnstile || typeof window.turnstile.render !== 'function') {
            call('onTurnstileError', 'turnstile api missing');
            return;
          }
          window.__fluxdoTurnstileWidgetId = window.turnstile.render(
            '#turnstile-container',
            {
              sitekey: $encodedSitekey,
              appearance: 'interaction-only',
              'refresh-expired': 'auto',
              'refresh-timeout': 'auto',
              callback: function(token) {
                signal('token', { length: token ? token.length : 0 });
                call('onTurnstileToken', { length: token ? token.length : 0 });
              },
              'expired-callback': function() {
                signal('expired');
                call('onTurnstileExpired', {});
              },
              'timeout-callback': function() {
                signal('timeout');
                call('onTurnstileError', 'timeout');
              },
              'error-callback': function(error) {
                signal('error', { error: String(error || 'unknown') });
                call('onTurnstileError', String(error || 'unknown'));
              },
              'unsupported-callback': function() {
                signal('unsupported');
                call('onTurnstileError', 'unsupported');
              }
            }
          );
          signal('rendered');
        } catch (e) {
          call('onTurnstileError', String(e && e.message ? e.message : e));
        }
      };
    })();
  </script>
  <script src="https://challenges.cloudflare.com/turnstile/v0/api.js?onload=__fluxdoTurnstileReady" async defer></script>
</head>
<body>
  <div id="turnstile-container"></div>
</body>
</html>
''';
  }
}

class _ClearanceSnapshot {
  const _ClearanceSnapshot({
    required this.value,
    required this.expiresAt,
    required this.domain,
  });

  final String value;
  final DateTime? expiresAt;
  final String? domain;
}
